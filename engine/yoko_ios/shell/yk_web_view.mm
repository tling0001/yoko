#import "yoko_ios/YKWebView.h"
#import "yoko_ios/shell/yk_browser.h"

#include "base/base64.h"
#include "net/base/net_errors.h"
#include "base/apple/bundle_locations.h"
#include "content/public/browser/devtools_agent_host.h"
#include "content/public/browser/devtools_agent_host_client.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents_observer.h"
#include <memory>
#include <utility>

#include "base/at_exit.h"
#include "base/command_line.h"
#include "base/no_destructor.h"
#include "base/strings/sys_string_conversions.h"
#include "content/public/app/content_main.h"
#include "content/public/app/content_main_runner.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/web_contents.h"
#include "content/shell/app/shell_main_delegate.h"
#include "content/shell/browser/shell.h"
#include "ui/base/page_transition_types.h"
#include "ui/gfx/native_ui_types.h"
#include "url/gurl.h"
#include "yoko_ios/shell/yk_startup.h"

namespace {

content::BrowserContext *context;

int StartContent(int argc, const char **argv) {
    // ios keeps the renderer threads alive until the host process exits
    static base::NoDestructor<base::AtExitManager> exit_manager;
    (void)exit_manager;
    if (!base::CommandLine::Init(argc, argv))
        return 1;
    static base::NoDestructor<content::ShellMainDelegate> delegate;
    content::ContentMainParams params(delegate.get());
    params.argc = argc;
    params.argv = argv;
    static auto *runner = content::ContentMainRunner::Create().release();
    int result = content::RunContentProcess(std::move(params), runner);
    if (result != 0 || content::Shell::windows().empty())
        return 1;
    auto *blank = content::Shell::windows().front()->web_contents();
    blank->WasHidden();
    context = blank->GetBrowserContext();
    return context ? 0 : 1;
}

class PageClient final : public content::WebContentsObserver,
                         public content::DevToolsAgentHostClient {
public:
    PageClient(content::WebContents *page, YKWebView *view)
        : WebContentsObserver(page), view_(view) {}

    ~PageClient() override {
        if (agent_)
            agent_->DetachClient(this);
    }

    bool Send(NSString *method, NSString *key, NSString *script) {
        if (!script.length)
            return false;
        if (!agent_) {
            auto agent = content::DevToolsAgentHost::GetOrCreateFor(web_contents());
            if (!agent || !agent->AttachClient(this))
                return false;
            agent_ = agent;
        }
        NSDictionary *command = @{@"id": @(++sequence_), @"method": method,
                                  @"params": @{key: script}};
        NSData *json = [NSJSONSerialization dataWithJSONObject:command options:0 error:NULL];
        if (!json)
            return false;
        agent_->DispatchProtocolMessage(this, base::span<const uint8_t>(
            static_cast<const uint8_t *>(json.bytes), json.length));
        return true;
    }

    void DispatchProtocolMessage(content::DevToolsAgentHost *,
                                 base::span<const uint8_t> bytes) override {
        NSData *data = [NSData dataWithBytes:bytes.data() length:bytes.size()];
        NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if ([reply objectForKey:@"error"])
            [view_.delegate yokoViewFailed:view_];
    }

    void AgentHostClosed(content::DevToolsAgentHost *) override {
        agent_.reset();
    }

    void DidStartLoading() override { failed_ = false; }

    void DidFailLoad(content::RenderFrameHost *frame, const GURL &, int code) override {
        if (frame == web_contents()->GetPrimaryMainFrame() && code != net::ERR_ABORTED) {
            failed_ = true;
            [view_.delegate yokoViewFailed:view_];
        }
    }

    void DidStopLoading() override {
        if (failed_)
            return;
        const GURL &url = web_contents()->GetVisibleURL();
        if (url.SchemeIsHTTPOrHTTPS())
            [view_.delegate yokoView:view_
                         finishedURL:[NSURL URLWithString:base::SysUTF8ToNSString(url.spec())]
                               title:base::SysUTF16ToNSString(web_contents()->GetTitle())];
    }

    void OnDidAddMessageToConsole(content::RenderFrameHost *frame,
        blink::mojom::ConsoleMessageLevel, const std::u16string &message,
        int32_t, const std::u16string &, const std::optional<std::u16string> &) override {
        if (frame != web_contents()->GetPrimaryMainFrame() ||
            !frame->GetLastCommittedURL().SchemeIs("https") ||
            message.size() > 32768 || !message.starts_with(u"yoko:"))
            return;
        [view_.delegate yokoView:view_ receivedMessage:base::SysUTF16ToNSString(message.substr(5))
                     fromURL:[NSURL URLWithString:base::SysUTF8ToNSString(frame->GetLastCommittedURL().spec())]];
    }

private:
    YKWebView *view_;
    scoped_refptr<content::DevToolsAgentHost> agent_;
    int sequence_ = 0;
    bool failed_ = false;
};

}  // namespace

@implementation YKWebView {
    std::unique_ptr<content::WebContents> _page;
    std::unique_ptr<PageClient> _client;
}

+ (BOOL)startEngine {
    return [self startEngineWithBundle:[NSBundle mainBundle]];
}

+ (BOOL)startEngineWithBundle:(NSBundle *)bundle {
    if (![NSThread isMainThread])
        return NO;
    static BOOL started;
    if (started)
        return context != nullptr;

    if (![bundle pathForResource:@"content_shell" ofType:@"pak"] ||
        ![bundle pathForResource:@"icudtl" ofType:@"dat"])
        return NO;
    base::apple::SetOverrideFrameworkBundle(bundle);
    started = YES;
    [YKBrowserController useHostWindow];
    char name[] = "yoko";
    char *arguments[] = {name, nullptr};
    return YokoRun(1, arguments, true, StartContent) == 0;
}

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self)
        return nil;
    if (![NSThread isMainThread] || !context) {
        [self release];
        return nil;
    }
    content::WebContents::CreateParams params(context);
    params.initially_hidden = true;
    _page = content::WebContents::Create(params);
    UIView *view = _page ? _page->GetNativeView().Get() : nil;
    if (!view) {
        [self release];
        return nil;
    }
    _client = std::make_unique<PageClient>(_page.get(), self);
    // Remove the default blue tap flash from web pages without changing page controls.
    [_client.get() Send:@"Page.addScriptToEvaluateOnNewDocument" key:@"source"
        script:@"(function(){var css='html,html *{-webkit-tap-highlight-color:transparent!important}';function add(){var root=document.head||document.documentElement;if(!root)return false;var style=document.createElement('style');style.textContent=css;root.appendChild(style);return true;}if(!add()){var observer=new MutationObserver(function(){if(add())observer.disconnect();});observer.observe(document,{childList:true,subtree:true});}})();"];
    view.frame = self.bounds;
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:view];
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!_page)
        return;
    if (self.window)
        _page->WasShown();
    else
        _page->WasHidden();
}

- (void)dealloc {
    _client.reset();
    if (_page) {
        [_page->GetNativeView().Get() removeFromSuperview];
        _page.reset();
    }
    [super dealloc];
}

- (BOOL)loadHTML:(NSData *)html baseURL:(NSURL *)url {
    if (!html.length || html.length > 1024 * 1024 || !url)
        return NO;
    GURL address(base::SysNSStringToUTF8(url.absoluteString));
    if (!address.is_valid() || !address.SchemeIsHTTPOrHTTPS())
        return NO;
    auto bytes = base::span<const uint8_t>(static_cast<const uint8_t *>(html.bytes), html.length);
    GURL data("data:text/html;charset=utf-8;base64," + base::Base64Encode(bytes));
    content::NavigationController::LoadURLParams params(data);
    params.load_type = content::NavigationController::LOAD_TYPE_DATA;
    params.base_url_for_data_url = address;
    params.virtual_url_for_special_cases = address;
    return !!_page->GetController().LoadURLWithParams(params);
}

- (BOOL)loadURL:(NSURL *)url {
    if (!_page || !url)
        return NO;
    GURL address(base::SysNSStringToUTF8(url.absoluteString));
    if (!address.is_valid() || !address.SchemeIsHTTPOrHTTPS())
        return NO;
    content::NavigationController::LoadURLParams params(address);
    params.transition_type = ui::PAGE_TRANSITION_TYPED;
    return !!_page->GetController().LoadURLWithParams(params);
}

- (BOOL)addDocumentScript:(NSString *)script {
    return _client->Send(@"Page.addScriptToEvaluateOnNewDocument", @"source", script);
}

- (BOOL)evaluateScript:(NSString *)script {
    return _client->Send(@"Runtime.evaluate", @"expression", script);
}

- (BOOL)canGoBack {
    return _page && _page->GetController().CanGoBack();
}

- (BOOL)canGoForward {
    return _page && _page->GetController().CanGoForward();
}

- (void)goBack {
    if ([self canGoBack])
        _page->GetController().GoBack();
}

- (void)goForward {
    if ([self canGoForward])
        _page->GetController().GoForward();
}

- (void)reload {
    if (_page)
        _page->GetController().Reload(content::ReloadType::NORMAL, false);
}

- (void)stopLoading {
    if (_page)
        _page->Stop();
}

@end
