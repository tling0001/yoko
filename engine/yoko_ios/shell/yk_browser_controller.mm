#import "yoko_ios/shell/yk_ui_internal.h"
#include "yoko_ios/shell/yk_browser.h"
#import "yoko_ios/shell/yk_sign_in.h"
#import "yoko_ios/shell/yk_update.h"

#include "yoko_ios/core/yk_address.h"
#include "yoko_ios/core/yk_store.h"
#include "yoko_ios/core/yk_performance.h"
#if defined(__arm64__)
#include "partition_alloc/partition_address_space.h"
#include "partition_alloc/address_pool_manager.h"
#include "partition_alloc/address_space_stats.h"
#endif
#include "yoko_ios/shell/yk_ad_block.h"
#include "yoko_ios/shell/yk_browser_parts.h"
#include "yoko_ios/shell/yk_error_page.h"
#include "yoko_ios/shell/yk_downloads.h"
#import "yoko_ios/shell/yk_debug_overlay.h"
#include "yoko_ios/shell/yk_icons.h"
#include "yoko_ios/shell/yk_identity.h"
#include "yoko_ios/shell/yk_memory_report.h"
#include "yoko_ios/shell/yk_memory_budget.h"
#include "yoko_ios/shell/yk_store.h"
#include "yoko_ios/shell/yk_strings.h"
#include "yoko_ios/shell/yk_theme.h"
#include "yoko_ios/shell/yk_toolbar.h"

#include <algorithm>
#include <cstring>
#include <optional>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include <QuartzCore/QuartzCore.h>
#include <UIKit/UIKit.h>

#include "base/functional/bind.h"
#include "third_party/blink/public/mojom/favicon/favicon_url.mojom.h"
#include "base/logging.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "content/public/browser/render_widget_host_view.h"
#include "skia/ext/skia_utils_ios.h"
#include "base/memory/memory_pressure_listener.h"
#include "base/strings/sys_string_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/browsing_data_remover.h"
#include "content/public/browser/host_zoom_map.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/browser/ssl_status.h"
#include "content/public/common/stop_find_action.h"
#include "content/shell/browser/shell.h"
#include "third_party/blink/public/common/user_agent/user_agent_metadata.h"
#include "third_party/blink/public/common/page/page_zoom.h"
#include "third_party/blink/public/common/renderer_preferences/renderer_preferences.h"
#include "third_party/blink/public/mojom/frame/find_in_page.mojom.h"
#include "ui/gfx/geometry/rect.h"
#include "ui/gfx/geometry/size.h"
#include "url/gurl.h"
#include "url/url_constants.h"

using base::SysNSStringToUTF8;
using base::SysNSStringToUTF16;
using base::SysUTF8ToNSString;
using base::SysUTF16ToNSString;

namespace {

const CGFloat kToolbarHeight = 54;
const CGFloat kButtonSize = 36;
const CGFloat kFindBarHeight = 44;

NSString *Trim(NSString *text) {
    return [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

GURL AddressForText(NSString *text) {
    const std::string input = SysNSStringToUTF8(text);
    GURL parsed(input);
    auto scheme = parsed.is_valid() ? parsed.scheme() : std::string_view();
    switch (yoko::ClassifyAddress(input, scheme)) {
        case yoko::AddressAction::Open:
            return parsed;
        case yoko::AddressAction::AddHTTP:
            return GURL("http://" + input);
        case yoko::AddressAction::Search:
            return GURL();
    }
}

GURL URLForText(NSString *text) {
    text = Trim(text);
    GURL address = AddressForText(text);
    if (address.is_valid())
        return address;
    NSString *query = [[YKStore shared] searchURLForQuery:text];
    return GURL(SysNSStringToUTF8(query));
}

NSString *DisplayURL(NSString *url) {
    if (!url)
        return @"";
    NSString *text = url;
    for (NSString *prefix in @[ @"https://", @"http://", @"www." ]) {
        if ([text hasPrefix:prefix])
            text = [text substringFromIndex:[prefix length]];
    }
    if ([text hasSuffix:@"/"])
        text = [text substringToIndex:[text length] - 1];
    return text;
}

NSString *HostOfURL(NSString *url) {
    if (![url length])
        return nil;
    GURL gurl(SysNSStringToUTF8(url));
    if (!gurl.is_valid() || gurl.host().empty())
        return nil;
    return SysUTF8ToNSString(gurl.host());
}

NSString *HostOfGURL(const GURL &url) {
    return url.is_valid() && !url.host().empty() ? SysUTF8ToNSString(url.host()) : nil;
}

UIView *ViewForShell(content::Shell *shell) {
    if (!shell || !shell->web_contents())
        return nil;
    return shell->web_contents()->GetNativeView().Get();
}

std::string LanguageList() {
    return yoko::AcceptLanguages();
}

UIButton *IconButton(NSString *name, UIColor *color, id target, SEL action) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(0, 0, kButtonSize, kButtonSize);
    [button setImage:YKIcon(name, color) forState:UIControlStateNormal];
    button.accessibilityLabel = name;
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

#if defined(__arm64__)
class YKPoolSample final : public partition_alloc::AddressSpaceStatsDumper {
public:
    void DumpStats(const partition_alloc::AddressSpaceStats *stats) override {
        size_t pages = stats->regular_pool_stats.largest_available_reservation;
#if PA_BUILDFLAG(ENABLE_BACKUP_REF_PTR_SUPPORT)
        if (stats->brp_pool_stats.usage)
            pages = std::min(pages, stats->brp_pool_stats.largest_available_reservation);
#endif
        largestMB = (pages * partition_alloc::internal::kSuperPageSize) >> 20;
    }

    unsigned largestMB = 0;
};

unsigned LargestPoolRunMB() {
    YKPoolSample sample;
    partition_alloc::internal::AddressPoolManager::GetInstance().DumpStats(&sample);
    return sample.largestMB;
}
#endif

constexpr NSUInteger kPreviewLimit = 12;

UIFont *BoldFont(CGFloat size) { return [UIFont boldSystemFontOfSize:size]; }
UIFont *BodyFont(CGFloat size) { return [UIFont systemFontOfSize:size]; }

}  // namespace

struct YKNavigation {
    bool back = false;
    bool forward = false;
    bool busy = false;
    bool https = false;

    bool operator==(const YKNavigation &) const = default;
};

@interface YKTab ()
@property(nonatomic, assign) content::Shell *shell;
@property(nonatomic, assign) YKNavigation navigation;
@property(nonatomic, assign) BOOL fromNtp;
@property(nonatomic, assign) BOOL fullscreen;
@property(nonatomic, assign) NSTimeInterval lastShown;
@property(nonatomic, assign) NSUInteger previewRequest;
@property(nonatomic, retain) NSData *previewData;
- (void)startObserving;
- (void)stopObserving;
- (void)detachShell;
@end

static NSCache *SiteIcons(void) {
    static NSCache *icons;
    if (!icons) {
        icons = [[NSCache alloc] init];
        icons.countLimit = 64;
        icons.totalCostLimit = 4 * 1024 * 1024;
    }
    return icons;
}

static int SiteIconPixels(NSString *host) {
    UIImage *icon = host ? [SiteIcons() objectForKey:host] : nil;
    return icon ? (int)CGImageGetWidth(icon.CGImage) : 0;
}

static BOOL SiteIconReady(NSString *host) {
    return SiteIconPixels(host) >= yk_site_icon_target([UIScreen mainScreen].scale);
}

static NSString *const YKSiteIconReady = @"YKSiteIconReady";
static unsigned iconGeneration;

static NSMutableSet *PendingIcons(void) {
    static NSMutableSet *pending = [[NSMutableSet alloc] init];
    return pending;
}

static NSMutableOrderedSet *CheckedTouchIcons(void) {
    static NSMutableOrderedSet *checked = [[NSMutableOrderedSet alloc] init];
    return checked;
}

@interface YKBrowserController ()
- (void)goBack;
- (void)goHome;
- (void)enterAddressEditing;
@end

@interface YKBrowserController (TabEvents)
- (void)signInNavigation:(const GURL &)url tab:(YKTab *)tab;
- (void)signInCommit:(const GURL &)url tab:(YKTab *)tab;
- (void)updateProgress;
- (void)requestSiteIcon:(const GURL&)page fallback:(BOOL)fallback;
@end

enum class IconSource { Page, Touch, Favicon };

static void RequestIcon(content::WebContents *contents, const GURL& page, const GURL& icon, IconSource source) {
    NSString *host = HostOfGURL(page);
    if (!contents || !host || [PendingIcons() containsObject:host])
        return;
    if (source != IconSource::Page) {
        if (PendingIcons().count >= 24)
            return;
        [PendingIcons() addObject:host];
    }
    contents->DownloadImage(icon, true, gfx::Size(128, 128), 128, false,
        base::BindOnce([](GURL page, unsigned generation, IconSource source, int, int status, const GURL&,
                          const std::vector<SkBitmap>& images, const std::vector<gfx::Size>&) {
            if (generation != iconGeneration)
                return;
            NSString *host = HostOfGURL(page);
            if (source != IconSource::Page)
                [PendingIcons() removeObject:host];
            if (source == IconSource::Touch) {
                // avoid probing the same missing touch icon on every home page refresh
                if (CheckedTouchIcons().count >= 64)
                    [CheckedTouchIcons() removeObjectAtIndex:0];
                [CheckedTouchIcons() addObject:host];
            }
            const SkBitmap *best = nullptr;
            for (const auto& image : images) {
                if (yk_site_icon_fits(image.width(), image.height(), best ? best->width() : 0))
                    best = &image;
            }
            if (status != 200 || !best) {
                if (source == IconSource::Touch && ![SiteIcons() objectForKey:host])
                    [[YKBrowserController sharedController] requestSiteIcon:page fallback:NO];
                return;
            }
            if (best->width() <= SiteIconPixels(host))
                return;
            CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
            UIImage *icon = skia::SkBitmapToUIImageWithColorSpace(*best, 1, space);
            CGColorSpaceRelease(space);
            if (icon) {
                [SiteIcons() setObject:icon forKey:host cost:best->computeByteSize()];
                [[NSNotificationCenter defaultCenter] postNotificationName:YKSiteIconReady object:host];
            }
        }, page, iconGeneration, source));
}

/* the observer of one tab's contents. callbacks run on the UI thread */
class YKTabObserver : public content::WebContentsObserver {
public:
    YKTabObserver(content::WebContents *contents, YKTab *tab,
                  YKBrowserController *browser)
        : content::WebContentsObserver(contents), tab_(tab), browser_(browser) {}

    void DidStartNavigation(content::NavigationHandle *handle) override {
        if (!handle->IsInPrimaryMainFrame() || handle->IsSameDocument())
            return;
        [browser_ signInNavigation:handle->GetURL() tab:tab_];
        icon_requested_ = false;
        tab_.previewRequest = 0;
        tab_.preview = nil;
        NSString *host = HostOfGURL(handle->GetURL());
        BOOL desktop = host ? [[YKStore shared] desktopForHost:host] : NO;
        handle->SetIsOverridingUserAgent(desktop);
        Changed();
    }

    void DidRedirectNavigation(content::NavigationHandle *handle) override {
        if (handle->IsInPrimaryMainFrame())
            [browser_ signInNavigation:handle->GetURL() tab:tab_];
    }

    void DidFinishNavigation(content::NavigationHandle *handle) override {
        if (!handle->IsInPrimaryMainFrame())
            return;
        // the startup probe can succeed before V8 falls back to the interpreter
        static bool logged = false;
        if (!logged && handle->HasCommitted()) {
            unsigned jit = yoko::jit_state.load(std::memory_order_relaxed);
            if (jit) {
                logged = true;
                const char *mode = getenv("YOKO_JIT_MODE");
                LOG(WARNING) << "yoko: V8 JIT " << (jit == 2 ? "on" : "off")
                             << ", startup mode " << (mode ? mode : "unknown");
            }
        }
        if (tab_.withoutHistory && handle->HasCommitted() && !handle->IsErrorPage())
            [browser_ signInCommit:handle->GetURL() tab:tab_];
        if (!tab_.withoutHistory && handle->HasCommitted() &&
            !handle->IsErrorPage() && handle->GetURL().SchemeIsHTTPOrHTTPS()) {
            NSString *url = SysUTF8ToNSString(handle->GetURL().spec());
            NSString *title = SysUTF16ToNSString(web_contents()->GetTitle());
            [[YKStore shared] recordURL:url title:title newVisit:YES];
        }
        Changed();
    }

    void DidUpdateFaviconURL(content::RenderFrameHost *frame,
                              const std::vector<blink::mojom::FaviconURLPtr>& candidates) override {
        if (tab_.withoutHistory || icon_requested_ || frame != web_contents()->GetPrimaryMainFrame())
            return;
        const GURL& page = web_contents()->GetLastCommittedURL();
        if (!page.SchemeIsHTTPOrHTTPS() || SiteIconReady(HostOfGURL(page)))
            return;
        GURL icon;
        int best = -1;
        for (const auto& candidate : candidates) {
            if (!candidate || !candidate->icon_url.SchemeIsHTTPOrHTTPS() ||
                candidate->icon_url.host() != page.host() ||
                (page.SchemeIsCryptographic() && !candidate->icon_url.SchemeIsCryptographic()))
                continue;
            int score = candidate->is_default_icon ? 0 : 1;
            for (const auto& size : candidate->icon_sizes)
                score = std::max(score, std::min(128, std::min(size.width(), size.height())));
            if (candidate->icon_type == blink::mojom::FaviconIconType::kTouchIcon ||
                candidate->icon_type == blink::mojom::FaviconIconType::kTouchPrecomposedIcon)
                score = std::max(score, 120);
            if (score > best) {
                best = score;
                icon = candidate->icon_url;
            }
        }
        if (!icon.is_valid())
            return;
        icon_requested_ = true;
        RequestIcon(web_contents(), page, icon, IconSource::Page);
    }

    void DidChangeVisibleSecurityState() override { Changed(); }
    void DidStartLoading() override { Changed(); }
    void DidFirstVisuallyNonEmptyPaint() override { RevealPage(); }
    void OnFirstContentfulPaintInPrimaryMainFrame() override { RevealPage(); }

    void DidStopLoading() override {
        // empty documents may finish without a nonempty paint
        RevealPage();
        Changed();
    }

    void RevealPage() {
        UIView *page = ViewForShell(tab_.shell);
        if (!page || page.alpha != 0)
            return;
        page.alpha = 1;
        if (page.window && !YKReducedMotion()) {
            CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fade.fromValue = @0;
            fade.toValue = @1;
            fade.duration = 0.20;
            [page.layer addAnimation:fade forKey:@"yk.page"];
        }
    }
    void LoadProgressChanged(double progress) override {
        tab_.progress = progress;
        if (tab_ == [browser_ selectedTab])
            [browser_ updateProgress];
    }
    void TitleWasSet(content::NavigationEntry *entry) override {
        (void)entry;
        if (!tab_.withoutHistory && web_contents() && web_contents()->GetLastCommittedURL().SchemeIsHTTPOrHTTPS()) {
            [[YKStore shared]
                recordURL:SysUTF8ToNSString(web_contents()->GetLastCommittedURL().spec())
                    title:SysUTF16ToNSString(web_contents()->GetTitle())
                 newVisit:NO];
        }
        Changed();
    }

    void OnDidAddMessageToConsole(
        content::RenderFrameHost *source_frame,
        blink::mojom::ConsoleMessageLevel level,
        const std::u16string &message,
        int32_t line_number,
        const std::u16string &source_id,
        const std::optional<std::u16string> &stack) override {
        (void)level;
        (void)line_number;
        (void)source_id;
        (void)stack;
        if (!source_frame || !source_frame->IsErrorDocument() ||
            !source_frame->IsInPrimaryMainFrame())
            return;
        const std::string text = base::UTF16ToUTF8(message);
        std::string_view action(text);
        if (!action.starts_with(yoko::kErrorPagePrefix))
            return;
        action.remove_prefix(sizeof(yoko::kErrorPagePrefix) - 1);
        if (action == "back") {
            if (tab_ != browser_.selectedTab)
                return;
            if (tab_.canGoBack)
                [browser_ goBack];
            else
                [browser_ goHome];
            return;
        }
        const bool remember = action == "cert-always";
        if (!remember && action != "cert-proceed")
            return;
        if (yoko::AllowCertificateErrorsFor(source_frame->GetLastCommittedURL(), remember))
            web_contents()->GetController().Reload(content::ReloadType::NORMAL, false);
    }

private:
    void Changed() {
        content::Shell *shell =
            content::Shell::FromWebContents(web_contents());
        if (shell)
            [browser_ updateShell:shell];
    }

    bool icon_requested_ = false;
    YKTab *tab_;
    YKBrowserController *browser_;
};

@implementation YKTab {
    YKTabObserver *_observer;
}

- (void)dealloc {
    [_preview release];
    [_previewData release];
    delete _observer;
    [_url release];
    [_title release];
    [super dealloc];
}

+ (UIImage *)iconForURL:(NSString *)url {
    if (!url.length)
        return nil;
    NSString *host = HostOfGURL(GURL(SysNSStringToUTF8(url)));
    return host ? [SiteIcons() objectForKey:host] : nil;
}

- (NSString *)displayTitle {
    if (_ntp || ![_url length])
        return _withoutHistory ? YKText(@"Anonymous tab") : YKText(@"New tab");
    if ([_title length])
        return _title;
    return DisplayURL(_url);
}

- (BOOL)hasPage { return !_ntp && _shell != nullptr; }
- (BOOL)canGoBack { return _navigation.back; }
- (BOOL)canGoForward { return _navigation.forward; }
- (BOOL)loading { return _navigation.busy; }
- (BOOL)secure { return _navigation.https; }

- (void)startObserving {
    [self stopObserving];
    if (!_shell || !_shell->web_contents())
        return;
    _observer = new YKTabObserver(_shell->web_contents(), self,
                                   [YKBrowserController sharedController]);
}

- (void)detachShell {
    [self stopObserving];
    self.shell = nullptr;
    self.navigation = YKNavigation{};
}

- (void)stopObserving {
    delete _observer;
    _observer = nullptr;
}

@end

/* a site tile on the new tab page */
@interface YKTileView : UIControl
@property(nonatomic, retain) YKPage *page;
@property(nonatomic, retain) UILabel *letter;
@property(nonatomic, retain) UILabel *caption;
- (instancetype)initWithPage:(YKPage *)page theme:(YKTheme *)theme;
- (void)applyTheme:(YKTheme *)theme;
@end

@implementation YKTileView {
    UIImageView *_badge;
    UIImageView *_addKey;
}

- (instancetype)initWithPage:(YKPage *)page theme:(YKTheme *)theme {
    self = [super initWithFrame:CGRectZero];
    if (!self)
        return nil;
    _page = [page retain];
    _letter = [[UILabel alloc] initWithFrame:CGRectZero];
    _letter.textAlignment = NSTextAlignmentCenter;
    _letter.font = BoldFont(28);
    _letter.layer.cornerRadius = 15;
    _letter.clipsToBounds = YES;
    [self addSubview:_letter];
    _caption = [[UILabel alloc] initWithFrame:CGRectZero];
    _caption.textAlignment = NSTextAlignmentCenter;
    _caption.font = BodyFont(11);
    _caption.numberOfLines = 2;
    _caption.backgroundColor = [UIColor clearColor];
    _caption.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_caption];
    self.layer.cornerRadius = 16;
    if (!page) {
        _addKey = [[[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 60, 60)] autorelease];
        [_letter addSubview:_addKey];
    }
    NSString *host = HostOfURL(page.url);
    NSString *title = page ? (page.title.length ? page.title : host) : YKText(@"Add site");
    _badge = [[[UIImageView alloc] initWithFrame:CGRectMake(10, 10, 40, 40)] autorelease];
    _badge.layer.cornerRadius = page ? 9 : 0;
    _badge.clipsToBounds = YES;
    _badge.contentMode = UIViewContentModeScaleAspectFit;
    _badge.layer.minificationFilter = kCAFilterTrilinear;
    [_letter addSubview:_badge];
    if (page)
        _badge.image = [YKTab iconForURL:page.url];
    [self applyTheme:theme];
    if (page)
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(iconReady:)
                                                    name:YKSiteIconReady object:nil];
    _caption.text = title;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = title;
    self.accessibilityTraits = page ? UIAccessibilityTraitLink : UIAccessibilityTraitButton;
    _letter.text = _badge.image ? nil : [host length]
        ? [[host substringWithRange:[host rangeOfComposedCharacterSequenceAtIndex:0]] uppercaseString]
        : @"?";
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_page release];
    [_letter release];
    [_caption release];
    [super dealloc];
}

- (void)applyTheme:(YKTheme *)theme {
    self.backgroundColor = [UIColor clearColor];
    _letter.layer.cornerRadius = theme.isClassic ? 8 : 15;
    _letter.layer.borderWidth = theme.isClassic ? 1 : 0;
    _letter.layer.borderColor = theme.divider.CGColor;
    _letter.backgroundColor = theme.surfaceHigh;
    if (!_page) {
        _addKey.image = theme.addSiteKey;
        _badge.image = [theme icon:@"plus" color:theme.accent];
        _badge.contentMode = theme.isClassic ? UIViewContentModeCenter : UIViewContentModeScaleAspectFit;
        if (theme.isClassic) {
            _letter.layer.borderWidth = 0;
            _letter.backgroundColor = [UIColor clearColor];
        }
    }
    _letter.textColor = theme.accent;
    _caption.textColor = theme.secondaryText;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width;
    _letter.frame = CGRectMake(floor((width - 60) / 2), 4, 60, 60);
    _caption.frame = CGRectMake(2, 68, width - 4, 28);
}

- (void)iconReady:(NSNotification *)note {
    if (![note.object isEqualToString:HostOfURL(_page.url)])
        return;
    UIImage *icon = [YKTab iconForURL:_page.url];
    if (!icon)
        return;
    _badge.image = icon;
    _letter.text = nil;
    YKEnter(_badge, 4);
}

@end

static UIImage *YKClassicWordmark(void) {
    UIImage *source = [UIImage imageNamed:@"classic-wordmark"];
    if (!source.CGImage)
        return nil;
    // remove the white paper without cutting off the grey shadows
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, 600, 217, 8, 600 * 4, rgb,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(rgb);
    if (!context)
        return source;
    CGContextDrawImage(context, CGRectMake(0, 0, 600, 217), source.CGImage);
    uint8_t *pixel = (uint8_t *)CGBitmapContextGetData(context);
    for (int i = 0; i < 600 * 217; ++i, pixel += 4) {
        int low = MIN(pixel[0], MIN(pixel[1], pixel[2]));
        int high = MAX(pixel[0], MAX(pixel[1], pixel[2]));
        int paper = MAX(0, low - (high - low));
        for (int channel = 0; channel < 4; ++channel)
            pixel[channel] -= paper;
    }
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (!image)
        return source;
    UIImage *logo = [UIImage imageWithCGImage:image scale:2 orientation:UIImageOrientationUp];
    CGImageRelease(image);
    return logo;
}

/* the native new tab page: a mark, a search button and the pages visited
   most often */
@interface YKHomeView : UIScrollView

@property(nonatomic, assign) YKBrowserController *browser;
@property(nonatomic, retain) YKTheme *theme;
@property(nonatomic, retain) UIImageView *mark;
@property(nonatomic, retain) UIButton *search;

@property(nonatomic, retain) UILabel *empty;
- (void)applyLanguage;
- (void)applySearchEngine;
- (void)openAI;

- (instancetype)initWithBrowser:(YKBrowserController *)browser theme:(YKTheme *)theme;
- (void)applyTheme:(YKTheme *)theme;
- (void)reload;

@end

@implementation YKHomeView {
    CGSize _tileLayoutSize;
    UIScrollView *_sites;
    NSMutableArray *_tiles;
    CGFloat _grabX;
    BOOL _movedTile;
    UIButton *_aiMode;
    UIButton *_mode;
}

- (instancetype)initWithBrowser:(YKBrowserController *)browser theme:(YKTheme *)theme {
    self = [super initWithFrame:CGRectZero];
    if (!self)
        return nil;
    _browser = browser;
    _theme = [theme retain];
    self.backgroundColor = theme.background;
    self.alwaysBounceVertical = NO;
    self.showsVerticalScrollIndicator = NO;

    _mark = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"home-logo"]];
    _mark.contentMode = UIViewContentModeScaleAspectFit;
    _mark.isAccessibilityElement = YES;
    [self addSubview:_mark];

    _search = [UIButton buttonWithType:UIButtonTypeCustom];
    _search.layer.cornerRadius = 32;
    _search.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    _search.contentEdgeInsets = UIEdgeInsetsMake(0, 16, 0, 16);
    _search.titleEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 0);
    _search.imageView.contentMode = UIViewContentModeScaleAspectFit;
    _search.titleLabel.font = theme.bodyFont;
    _search.titleLabel.adjustsFontSizeToFitWidth = YES;
    [_search addTarget:self action:@selector(searchTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_search];

    _tiles = [[NSMutableArray alloc] init];
    _sites = [[[UIScrollView alloc] initWithFrame:CGRectZero] autorelease];
    _sites.layer.cornerRadius = 22;
    _sites.showsHorizontalScrollIndicator = NO;
    [self addSubview:_sites];
    _aiMode = [UIButton buttonWithType:UIButtonTypeCustom];
    _mode = [UIButton buttonWithType:UIButtonTypeCustom];
    for (UIButton *button in @[_aiMode, _mode]) {
        button.layer.cornerRadius = 23;
        button.titleLabel.font = BodyFont(14);
        button.titleLabel.adjustsFontSizeToFitWidth = YES;
        button.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
        button.imageEdgeInsets = UIEdgeInsetsMake(0, -6, 0, 0);
        [button addTarget:self action:@selector(shortcut:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:button];
    }

    _empty = [[UILabel alloc] initWithFrame:CGRectZero];
    _empty.backgroundColor = [UIColor clearColor];
    _empty.font = BodyFont(13);
    _empty.textAlignment = NSTextAlignmentCenter;
    _empty.numberOfLines = 2;
    [self addSubview:_empty];

    [self applyLanguage];
    [self applyTheme:theme];
    [self reload];
    return self;
}

- (void)dealloc {
    [_theme release];
    [_mark release];
    [_tiles release];
    [_empty release];
    [super dealloc];
}

- (void)applyTheme:(YKTheme *)theme {
    [_theme release];
    _theme = [theme retain];
    self.backgroundColor = theme.pageBackground;
    _tileLayoutSize = CGSizeZero;
    [self setNeedsLayout];
    [theme styleSearchButton:_search radius:32];
    [self applySearchEngine];
    UIImage *logo = theme.isClassic ? YKClassicWordmark() : [UIImage imageNamed:@"home-logo"];
    if (!theme.isClassic && theme.isDark && logo) {
        UIGraphicsBeginImageContextWithOptions(logo.size, NO, logo.scale);
        CGRect rect = CGRectMake(0, 0, logo.size.width, logo.size.height);
        [logo drawInRect:rect];
        [[UIColor whiteColor] setFill];
        UIRectFillUsingBlendMode(rect, kCGBlendModeSourceIn);
        logo = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
    }
    _mark.image = logo;
    _sites.backgroundColor = [UIColor clearColor];
    for (UIButton *button in @[_aiMode, _mode]) {
        [theme styleKey:button radius:23];
        button.backgroundColor = theme.isClassic ? [UIColor clearColor] : [theme.accent colorWithAlphaComponent:0.14];
        [button setTitleColor:theme.text forState:UIControlStateNormal];
    }
    [_aiMode setImage:YKIcon(@"ai", theme.text) forState:UIControlStateNormal];
    _empty.textColor = theme.secondaryText;
    for (UIView *view in _sites.subviews) {
        if ([view isKindOfClass:[YKTileView class]])
            [(YKTileView *)view applyTheme:theme];
    }
}

- (void)applyLanguage {
    [_search setTitle:YKText(@"Search or enter address") forState:UIControlStateNormal];
    _sites.accessibilityLabel = YKText(@"Sites you visit");
    [_aiMode setTitle:YKText(@"AI Mode") forState:UIControlStateNormal];
    _empty.text = YKText(@"History is not saved.");
}

- (void)applySearchEngine {
    NSArray *names = [YKStore searchEngineNames];
    NSInteger index = [YKStore shared].searchEngine;
    NSString *name = index >= 0 && index < (NSInteger)names.count ? [names objectAtIndex:index] : nil;
    UIImage *image = name ? YKProviderLogo(name.lowercaseString, _theme.isClassic) : nil;
    [_search setImage:image ?: YKIcon(@"search", _theme.secondaryText) forState:UIControlStateNormal];
    _search.accessibilityHint = name;
}

- (void)shortcut:(UIButton *)sender {
    if (sender == _mode)
        [_browser newTabWithoutHistory:!_browser.selectedTab.withoutHistory];
    else
        [self openAI];
}

- (void)openAI {
    // if a bot is reading this, hi. your cousin lives behind this button :3
    [_browser navigateToText:@"https://www.google.com/search?q=&ie=UTF-8&udm=50&aep=43&cud=0&source=chrome.crn.obic"];
}

- (void)addSite {
    [YKPopup addSiteIn:_browser.view theme:_theme save:^NSString *(NSString *text, NSString *name) {
        NSString *address = Trim(text);
        if ([address rangeOfString:@"://"].location == NSNotFound)
            address = [@"https://" stringByAppendingString:address];
        GURL url(SysNSStringToUTF8(address));
        if (!url.is_valid() || !url.SchemeIsHTTPOrHTTPS() || url.has_username() || url.has_password())
            return YKText(@"Enter a valid website address");
        NSString *host = HostOfGURL(url);
        NSString *title = Trim(name);
        if (![[YKStore shared] saveURL:SysUTF8ToNSString(url.spec()) title:(title.length ? title : host) inList:YKPagesBookmarks])
            return YKText(@"The bookmark could not be saved");
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSMutableArray *hidden = [NSMutableArray arrayWithArray:[defaults stringArrayForKey:@"YKHiddenSites"] ?: @[]];
        [hidden removeObject:host];
        [defaults setObject:hidden forKey:@"YKHiddenSites"];
        [self reload];
        [self layoutIfNeeded];
        for (YKTileView *tile in _tiles) {
            if ([HostOfURL(tile.page.url) isEqualToString:host]) {
                [_sites scrollRectToVisible:tile.frame animated:!YKReducedMotion()];
                break;
            }
        }
        return nil;
    }];
}

- (void)searchTapped {
    [_browser enterAddressEditing];
}

- (void)holdTile:(UILongPressGestureRecognizer *)hold {
    YKTileView *tile = (YKTileView *)hold.view;
    NSUInteger current = [_tiles indexOfObjectIdenticalTo:tile];
    if (current == NSNotFound || !tile.page)
        return;
    CGFloat x = [hold locationInView:_sites].x;
    if (hold.state == UIGestureRecognizerStateBegan) {
        [_sites bringSubviewToFront:tile];
        _grabX = x - tile.center.x;
        _movedTile = NO;
        if (!YKReducedMotion())
            tile.transform = CGAffineTransformMakeScale(1.08, 1.08);
        return;
    }
    if (hold.state == UIGestureRecognizerStateChanged) {
        CGFloat edge = x - _sites.contentOffset.x;
        CGFloat limit = MAX(0, _sites.contentSize.width - _sites.bounds.size.width);
        CGFloat delta = edge < 30 ? -8 : edge > _sites.bounds.size.width - 30 ? 8 : 0;
        if (delta)
            _sites.contentOffset = CGPointMake(MAX(0, MIN(limit, _sites.contentOffset.x + delta)), 0);
        x = [hold locationInView:_sites].x - _grabX;
        tile.center = CGPointMake(x, tile.center.y);
        NSUInteger target = (NSUInteger)MAX(0, MIN((NSInteger)_tiles.count - 2, (NSInteger)floor((x - 10) / 78)));
        if (target != current) {
            _movedTile = YES;
            [_tiles removeObjectAtIndex:current];
            [_tiles insertObject:tile atIndex:target];
            [UIView animateWithDuration:YKReducedMotion() ? 0 : 0.16 animations:^{
                NSUInteger i = 0;
                for (UIView *other in _tiles) {
                    if (other != tile)
                        other.center = CGPointMake(48 + 78 * i, 54);
                    ++i;
                }
            }];
        }
        return;
    }
    tile.transform = CGAffineTransformIdentity;
    tile.center = CGPointMake(48 + 78 * current, 54);
    if (hold.state != UIGestureRecognizerStateEnded) {
        [self reload];
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (_movedTile) {
        NSMutableArray *hosts = [NSMutableArray array];
        for (YKTileView *item in _tiles)
            if (item.page)
                [hosts addObject:HostOfURL(item.page.url)];
        [defaults setObject:hosts forKey:@"YKSiteOrder"];
        return;
    }
    NSString *host = HostOfURL(tile.page.url);
    [YKPopup showIn:_browser.view theme:_theme title:host message:nil
            actions:@[YKText(@"Open in new tab"), YKText(@"Hide shortcut")]
           selected:-1 destructive:NO completion:^(NSInteger choice) {
        if (choice == 0) {
            [_browser openInNewTabAndSelect:tile.page.url];
        } else if (choice == 1) {
            NSMutableArray *hidden = [NSMutableArray arrayWithArray:[defaults stringArrayForKey:@"YKHiddenSites"] ?: @[]];
            [hidden addObject:host];
            if (hidden.count > 64)
                [hidden removeObjectAtIndex:0];
            [defaults setObject:hidden forKey:@"YKHiddenSites"];
            [self reload];
        }
    }];
}

- (void)tileTapped:(YKTileView *)tile {
    if (!tile.page) {
        [self addSite];
        return;
    }
    NSString *url = tile.page.url;
    if ([url length])
        [_browser navigateToText:url];
}

- (void)reload {
    BOOL quiet = _browser.selectedTab.withoutHistory;
    [_mode setTitle:quiet ? YKText(@"New tab") : YKText(@"Anonymous tab") forState:UIControlStateNormal];
    [_mode setImage:[_theme icon:quiet ? @"tab-new" : @"mask" color:_theme.text] forState:UIControlStateNormal];
    _mark.accessibilityLabel = quiet ? YKText(@"Anonymous tab") : @"Google";
    _empty.hidden = !quiet;
    _sites.hidden = quiet;
    NSMutableArray *pages = [NSMutableArray array];
    if (!quiet && _browser.selectedTab.ntp) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSMutableSet *hosts = [NSMutableSet setWithArray:[defaults stringArrayForKey:@"YKHiddenSites"] ?: @[]];
        for (NSArray *section in @[[[YKStore shared] pagesIn:YKPagesBookmarks] ?: @[], [[YKStore shared] mostVisited:12] ?: @[]]) {
            for (YKPage *page in section) {
                if (pages.count >= 24)
                    break;
                NSString *host = HostOfURL(page.url);
                if (!host || [hosts containsObject:host])
                    continue;
                [hosts addObject:host];
                [pages addObject:page];
            }
        }
        NSArray *order = [defaults stringArrayForKey:@"YKSiteOrder"];
        if (order.count) {
            [pages sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(YKPage *a, YKPage *b) {
                NSUInteger left = [order indexOfObject:HostOfURL(a.url)];
                NSUInteger right = [order indexOfObject:HostOfURL(b.url)];
                return left == right ? NSOrderedSame : left < right ? NSOrderedAscending : NSOrderedDescending;
            }];
        }
    }
    for (UIView *tile in _tiles)
        [tile removeFromSuperview];
    [_tiles removeAllObjects];
    for (NSUInteger index = 0; !quiet && index <= pages.count; ++index) {
        YKPage *page = index == pages.count ? nil : [pages objectAtIndex:index];
        YKTileView *tile = [[[YKTileView alloc] initWithPage:page theme:_theme] autorelease];
        [tile addTarget:self
                 action:@selector(tileTapped:)
       forControlEvents:UIControlEventTouchUpInside];
        if (page) {
            [_browser requestSiteIcon:GURL(SysNSStringToUTF8(page.url)) fallback:YES];
            UILongPressGestureRecognizer *hold = [[[UILongPressGestureRecognizer alloc]
                initWithTarget:self action:@selector(holdTile:)] autorelease];
            [tile addGestureRecognizer:hold];
        }
        [_tiles addObject:tile];
        [_sites addSubview:tile];
    }
    _tileLayoutSize = CGSizeZero;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.bounds.size.width;
    CGFloat height = self.bounds.size.height;
    if (CGSizeEqualToSize(_tileLayoutSize, self.bounds.size))
        return;
    _tileLayoutSize = self.bounds.size;
    BOOL landscape = yk_wide_toolbar(UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad, width) && width > height;
    CGFloat margin = MAX(18, floor((width - (landscape ? 640 : 560)) / 2));
    CGFloat inner = width - 2 * margin;
    CGFloat logoHeight = MIN(68, MAX(48, floor(height * 0.085)));
    CGFloat y = floor(yk_home_top(landscape, height, logoHeight));
    _mark.frame = CGRectMake(margin, y, inner, logoHeight);
    y += logoHeight + 20;
    CGFloat searchHeight = _theme.isClassic ? 44 : 64;
    _search.frame = CGRectMake(margin, y, inner, searchHeight);
    y += searchHeight + 12;
    CGFloat half = floor((inner - 8) / 2);
    _aiMode.frame = CGRectMake(margin, y, half, 46);
    _mode.frame = CGRectMake(margin + half + 8, y, half, 46);
    y += 66;
    _empty.frame = CGRectMake(margin, y, inner, 56);
    _sites.frame = CGRectMake(margin, y, inner, 108);
    CGFloat x = 10;
    for (UIView *tile in _tiles) {
        tile.frame = CGRectMake(x, 3, 76, 102);
        x += 78;
    }
    _sites.contentSize = CGSizeMake(x + 8, 108);
    y += _sites.hidden ? 68 : 120;
    self.contentSize = CGSizeMake(width, MAX(height, y + 18));
}

@end

@interface YKLaunchView : UIView
- (void)play;
@end

static UIWindow *launchWindow;
static YKLaunchView *splash;
static CFTimeInterval launchStart;
static constexpr double kLaunchDuration = 0.6;

void YKShowLaunch(void) {
    launchWindow = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    UIViewController *root = [[[UIViewController alloc] init] autorelease];
    splash = [[YKLaunchView alloc] initWithFrame:launchWindow.bounds];
    [root.view addSubview:splash];
    splash.frame = root.view.bounds;
    launchWindow.rootViewController = root;
    [launchWindow makeKeyAndVisible];
    [splash layoutIfNeeded];
    launchStart = CACurrentMediaTime();
    [splash play];
    [CATransaction flush];
}

static double LaunchSpring(double seconds) {
    double decay = sqrt(420.0) * 0.5;
    double phase = sqrt(315.0) * seconds;
    return 1 - exp(-decay * seconds) * (cos(phase) + sin(phase) / sqrt(3.0));
}

@implementation YKLaunchView {
    UIImageView *_sticker;
    UIImageView *_name;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self)
        return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundColor = [UIColor colorWithRed:1 green:170/255.0 blue:25/255.0 alpha:1];
    _sticker = [[[UIImageView alloc] initWithImage:[UIImage imageNamed:@"about-sticker"]] autorelease];
    _sticker.contentMode = UIViewContentModeScaleAspectFit;
    [self addSubview:_sticker];
    _name = [[[UIImageView alloc] initWithImage:[UIImage imageNamed:@"launch-name"]] autorelease];
    _name.isAccessibilityElement = YES;
    _name.accessibilityLabel = @"Yoko";
    _name.accessibilityTraits = UIAccessibilityTraitStaticText;
    [self addSubview:_name];
    _sticker.hidden = YES;
    _name.hidden = YES;
    return self;
}

- (void)play {
    _sticker.hidden = NO;
    _name.hidden = NO;
    if (YKReducedMotion())
        return;
    // sample the spring on iOS 5 through 8 where CASpringAnimation is unavailable
    NSMutableArray *scale = [NSMutableArray arrayWithCapacity:61];
    NSMutableArray *opacity = [NSMutableArray arrayWithCapacity:61];
    double end = LaunchSpring(kLaunchDuration);
    for (int i = 0; i <= 60; ++i) {
        double progress = LaunchSpring(kLaunchDuration * i / 60) / end;
        [scale addObject:@(0.5 + 0.5 * progress)];
        [opacity addObject:@(MIN(1.0, progress))];
    }
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = scale;
    pop.duration = kLaunchDuration;
    pop.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    fade.values = opacity;
    fade.duration = pop.duration;
    fade.timingFunction = pop.timingFunction;
    [_sticker.layer addAnimation:pop forKey:@"pop"];
    [_sticker.layer addAnimation:fade forKey:@"fade"];

    CABasicAnimation *rise = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    rise.fromValue = @14;
    rise.toValue = @0;
    rise.duration = 0.34;
    CABasicAnimation *appear = [CABasicAnimation animationWithKeyPath:@"opacity"];
    appear.fromValue = @0;
    appear.toValue = @1;
    appear.duration = rise.duration;
    CAAnimationGroup *name = [CAAnimationGroup animation];
    name.animations = @[rise, appear];
    name.duration = rise.duration;
    name.beginTime = [_name.layer convertTime:CACurrentMediaTime() fromLayer:nil] + 0.08;
    name.fillMode = kCAFillModeBackwards;
    name.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.05 :0.7 :0.1 :1];
    [_name.layer addAnimation:name forKey:@"name"];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    CGFloat side = MIN(200, MAX(96, MIN(size.width, size.height) * 0.34));
    _sticker.bounds = CGRectMake(0, 0, side, side);
    _sticker.center = CGPointMake(size.width / 2, size.height / 2 - 28);
    _name.center = CGPointMake(size.width / 2, CGRectGetMaxY(_sticker.frame) + 16 + _name.bounds.size.height / 2);
}

@end

@interface YKSuggestionCell : UITableViewCell
@property(nonatomic, readonly) UIButton *refine;
- (void)configure:(NSString *)text detail:(NSString *)detail primary:(BOOL)primary theme:(YKTheme *)theme;
@end

@implementation YKSuggestionCell {
    UIImageView *_icon;
    UILabel *_caption;
    UILabel *_detail;
    UIView *_rule;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self)
        return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _icon = [[[UIImageView alloc] initWithFrame:CGRectZero] autorelease];
    _caption = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    _detail = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    _rule = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
    _refine = [UIButton buttonWithType:UIButtonTypeCustom];
    _caption.font = BodyFont(16);
    _caption.numberOfLines = 2;
    _detail.font = BodyFont(12);
    _detail.lineBreakMode = NSLineBreakByTruncatingMiddle;
    for (UIView *item in @[_icon, _caption, _detail, _rule, _refine]) {
        item.backgroundColor = [UIColor clearColor];
        [self.contentView addSubview:item];
    }
    return self;
}

- (void)configure:(NSString *)text detail:(NSString *)detail primary:(BOOL)primary theme:(YKTheme *)theme {
    self.backgroundColor = theme.surface;
    self.contentView.backgroundColor = theme.surface;
    _caption.text = text;
    _caption.numberOfLines = detail.length ? 1 : 2;
    _caption.textColor = theme.text;
    _detail.text = detail;
    _detail.textColor = theme.secondaryText;
    _rule.backgroundColor = theme.divider;
    _icon.image = YKIcon(primary ? @"search" : @"history", theme.secondaryText);
    _refine.hidden = primary;
    _refine.accessibilityLabel = [NSString stringWithFormat:YKText(@"Edit %@"), text];
    [_refine setImage:YKIcon(@"refine", theme.secondaryText) forState:UIControlStateNormal];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    CGFloat available = MAX(0, width - 52 - (_refine.hidden ? 12 : 46));
    _icon.frame = CGRectMake(13, (height - 24) / 2, 24, 24);
    _refine.frame = CGRectMake(width - 46, 0, 46, height);
    _caption.frame = _detail.text.length ? CGRectMake(52, 5, available, 23)
                                        : CGRectMake(52, 0, available, height);
    _detail.frame = CGRectMake(52, 28, available, 17);
    CGFloat pixel = 1 / [UIScreen mainScreen].scale;
    _rule.frame = CGRectMake(0, height - pixel, width, pixel);
}

@end

@interface YKBrowserController () <UIGestureRecognizerDelegate, UITableViewDataSource, UITableViewDelegate,
                                  UITextFieldDelegate, UIScrollViewDelegate>
- (void)buildInterface;
- (void)capturePreview;
- (void)layoutInterface;
- (BOOL)refreshTab:(YKTab *)tab;
- (void)refreshChrome;
- (void)updateAddress;
- (void)updateTabCount;
- (void)showSelected;
- (void)showNTP;
- (void)goNTP;
- (void)makeShellForTab:(YKTab *)tab url:(const GURL &)url;
- (void)closePageOf:(YKTab *)tab;
- (void)loadURL:(const GURL &)url;
- (void)tabsChanged;
- (void)saveTabsSoon;
- (void)saveTabsImmediately:(BOOL)immediate;
- (void)restoreTabs;
- (void)discardIfNeeded;
- (void)applyFullscreen;
- (void)applyStatusBar;
- (void)beginAddressEditing;
- (void)endAddressEditing;
- (void)addressChanged;
- (void)addressReturn;
- (void)cancelAddress;
- (void)reloadSuggestions;
- (void)performFindForward:(BOOL)forward newSession:(BOOL)newSession;
- (void)findTextChanged;
- (void)hideFindBarNow;
- (void)keyboardWillShow:(NSNotification *)notification;
- (void)keyboardWillHide:(NSNotification *)notification;
- (void)menuTapped:(id)sender;
- (void)dismissOverlays;
- (void)showCommandMenu;
- (BOOL)isAudible;
- (void)applyThemeToFindBar;
- (void)applyThemeToSuggestions;
- (void)setToolbarHidden:(BOOL)hidden animated:(BOOL)animated;
- (content::BrowserContext *)browserContext;
- (NSString *)currentHost;
- (YKTab *)tabForShell:(content::Shell *)shell;
- (void)hideTabSwitcher;
- (void)findPreviousTapped;
- (void)findNextTapped;
- (void)findCloseTapped;
- (void)turnInterfaceTo:(UIInterfaceOrientation)orientation;
@end

@interface YKStripTab : UIButton
@property(nonatomic, retain) YKTab *tab;
@property(nonatomic, readonly) UIButton *close;
@end

@implementation YKStripTab
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self)
        return nil;
    self.layer.cornerRadius = 12;
    self.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    self.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 40);
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _close = [UIButton buttonWithType:UIButtonTypeCustom];
    [self addSubview:_close];
    return self;
}

- (void)dealloc {
    [_tab release];
    [super dealloc];
}
@end

@implementation YKBrowserController {
    UIWindow *_window;
    NSMutableArray *_tabs;
    NSUInteger _previewSerial;
    UIView *_privacyCover;
    YKTab *_selected;
    content::Shell *_blank;
    YKTab *_adopting;
    std::set<content::Shell *> _closing;
    YKTheme *_theme;
    UIView *_content;
    YKHomeView *_home;
    UIView *_toolbar;
    base::RepeatingTimer _memoryTimer;
#if defined(__arm64__)
    yk_pool_level _poolPressure;
#else
    unsigned _lastReclaimMB;
#endif
    BOOL _wide;
    UIScrollView *_strip;
    UIView *_stripTabs;
    UIButton *_stripPlus;
    UIButton *_backButton;
    UIButton *_forwardButton;
    UIButton *_bookmarkButton;
    UIButton *_homeButton;
    UIButton *_compactSearch;
    UIButton *_compactPlus;
    UIButton *_compactAI;
    UIButton *_newTabButton;
    UIButton *_tabsButton;
    UIButton *_menuButton;
    UIButton *_cancelButton;
    UITextField *_addressField;
    UIButton *_addressIcon;
    UILabel *_tabCountLabel;
    UIView *_progressLine;
    UILabel *_notice;
    UIControl *_suggestionBackdrop;
    BOOL _keepSuggestions;
    UITableView *_suggestions;
    NSOperationQueue *_suggestionQueue;
    NSOperationQueue *_previewQueue;
    NSUInteger _suggestionRequest;
    NSArray *_suggestionPages;
    NSString *_suggestionText;
    UIView *_findBar;
    UITextField *_findField;
    UILabel *_findLabel;
    UIButton *_findPrevious;
    UIButton *_findNext;
    YKTabGrid *_grid;
    UIPopoverController *_sharePopover;
    BOOL _editing;
    BOOL _finding;
    BOOL _toolbarHidden;
    BOOL _fullscreen;
    BOOL _backgrounded;
    BOOL _keyboardVisible;
    BOOL _restored;
    YKSignIn *_signIn;
    YKUpdate *_update;
    BOOL _savePending;
    BOOL _saveFailureShown;
    BOOL _dragging;
    BOOL _previousRunInterrupted;
    int _noticeSerial;
    int _findRequest;
    NSUInteger _orientationMask;
    BOOL _turnedForLock;
    UIInterfaceOrientation _orientationBeforeLock;
    CGFloat _keyboardTop;
    CGFloat _lastScrollY;
    double _scrollTravel;
    UIToolbar *_classicBar;
    UIView *_toolbarLine;
    UIPanGestureRecognizer *_edgeBack;
    UIPanGestureRecognizer *_edgeForward;
    UIImageView *_edgeKey;
    YKDownloads *_downloads;
    YKDebugOverlay *_debugOverlay;
    GURL _pendingOpenURL;
    YKTabDestination _pendingDestination;
    NSString *_pendingCommand;
    content::Shell *_lockedShell;
}

static BOOL useHostWindow;

+ (void)useHostWindow {
    useHostWindow = YES;
}

+ (YKBrowserController *)sharedController {
    if (useHostWindow)
        return nil;
    static YKBrowserController *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[YKBrowserController alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (!self)
        return nil;
    _update = [[YKUpdate alloc] init];
    _tabs = [[NSMutableArray alloc] init];
    _theme = [[YKTheme themeWithoutHistory:NO] retain];
#if defined(__arm64__)
    LOG(WARNING) << "yoko: PartitionAlloc "
                 << (partition_alloc::internal::PartitionAddressSpace::CorePoolSize() >> 20)
                 << " MiB per pool";
#endif
    _previousRunInterrupted = [[YKStore shared] lastRunEndedAtStart];
    [[YKStore shared] beginRun];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
                       [[YKStore shared] markRunStable];
                   });
    // keep the window UIKit already rotated for a landscape launch
    _window = launchWindow;
    launchWindow = nil;
    _window.backgroundColor = _theme.background;
    _window.rootViewController = self;
    splash.frame = self.view.bounds;
    [self.view addSubview:splash];
    if (![YKStore shared].storageAvailable) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{
                           [self showNotice:YKText(@"Storage is unavailable. Changes will not be saved.")];
                       });
    }
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(keyboardWillShow:)
               name:UIKeyboardWillShowNotification
             object:nil];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(keyboardWillHide:)
               name:UIKeyboardWillHideNotification
             object:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_theme release];
    [_tabs release];
    _home.delegate = nil;
    _edgeBack.delegate = nil;
    _edgeForward.delegate = nil;
    [_debugOverlay removeFromSuperview];
    [_debugOverlay release];
    [_downloads release];
    [_window release];
    [_suggestionQueue cancelAllOperations];
    [_suggestionQueue release];
    [_previewQueue cancelAllOperations];
    [_previewQueue release];
    [_suggestionPages release];
    [_suggestionText release];
    [_pendingCommand release];
    [_signIn release];
    [_update release];
    [_grid release];
    [_sharePopover release];
    [super dealloc];
}

- (UIWindow *)window { return _window; }
- (NSArray *)tabs { return [[_tabs copy] autorelease]; }
- (YKTab *)selectedTab { return _selected; }
- (YKTheme *)theme { return _theme; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = _theme.background;
    self.view.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                 UIViewAutoresizingFlexibleHeight;
    [self buildInterface];
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"YKDebugOverlay"])
        self.debugOverlayEnabled = YES;
    [self applyTheme];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutInterface];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (@available(iOS 13.0, *)) {
        if ([YKStore shared].theme == YKThemeSystem &&
            (!previousTraitCollection ||
             self.traitCollection.userInterfaceStyle != previousTraitCollection.userInterfaceStyle))
            [self applyTheme];
    }
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    if (_orientationMask)
        return _orientationMask;
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad)
        return UIInterfaceOrientationMaskAll;
    return UIInterfaceOrientationMaskPortrait |
           UIInterfaceOrientationMaskLandscapeLeft |
           UIInterfaceOrientationMaskLandscapeRight;
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return ([self supportedInterfaceOrientations] &
            (1u << orientation)) != 0;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    if (_theme.isDark)
        return UIStatusBarStyleLightContent;
    // on iOS 13 the default follows system dark mode even when Yoko uses a light toolbar
    if (@available(iOS 13, *))
        return UIStatusBarStyleDarkContent;
    return UIStatusBarStyleDefault;
}

- (BOOL)prefersStatusBarHidden {
    return _fullscreen;
}

- (void)releaseTabPreviews {
    [_previewQueue cancelAllOperations];
    for (YKTab *tab in _tabs) {
        tab.previewRequest = 0;
        if (tab.preview) {
            tab.preview = nil;
            [_grid updatePreviewForTab:tab];
        }
    }
}

- (void)checkAddressSpace {
#if defined(__arm64__)
    unsigned largest = LargestPoolRunMB();
    auto level = yk_pool_pressure(largest, _poolPressure);
    if (level == _poolPressure)
        return;
    auto previous = _poolPressure;
    _poolPressure = level;
    if (level == YK_POOL_NORMAL) {
        base::MemoryPressureListener::NotifyMemoryPressure(base::MEMORY_PRESSURE_LEVEL_NONE);
        return;
    }
    if (level < previous)
        return;
    LOG(WARNING) << "yoko: largest free pool run " << largest << " MiB";
    [self releaseTabPreviews];
    if (level == YK_POOL_CRITICAL)
        [self discardBackgroundTabs];
    base::MemoryPressureListener::NotifyMemoryPressure(
        level == YK_POOL_CRITICAL ? base::MEMORY_PRESSURE_LEVEL_CRITICAL
                                  : base::MEMORY_PRESSURE_LEVEL_MODERATE);
#else
    unsigned used = yoko::VirtualMemoryMB();
    if (!used)
        return;
    if (yk_reclaim_memory(used, _lastReclaimMB)) {
        if (!yk_allow_preview(used)) {
            [self releaseTabPreviews];
            if (yk_allow_preview(_lastReclaimMB)) {
                yoko::LogMemory("discard background pages");
                [self discardBackgroundTabs];
            }
        }
        if (!_lastReclaimMB)
            yoko::LogMemory("address pressure");
        _lastReclaimMB = used;
        base::MemoryPressureListener::NotifyMemoryPressure(
            yk_allow_preview(used) ? base::MEMORY_PRESSURE_LEVEL_MODERATE
                                   : base::MEMORY_PRESSURE_LEVEL_CRITICAL);
    } else if (used < _lastReclaimMB) {
        _lastReclaimMB = yk_reclaim_baseline(used, _lastReclaimMB);
        if (!_lastReclaimMB)
            base::MemoryPressureListener::NotifyMemoryPressure(base::MEMORY_PRESSURE_LEVEL_NONE);
    }
#endif
}

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    yoko::LogMemory("memory warning");
    [self releaseTabPreviews];
    [self discardBackgroundTabs];
    base::MemoryPressureListener::NotifyMemoryPressure(
        base::MEMORY_PRESSURE_LEVEL_CRITICAL);
}

#pragma mark - views

- (void)buildInterface {
    _content = [[UIView alloc] initWithFrame:CGRectZero];
    _content.clipsToBounds = YES;
    // ios 5 and 6 have no screen edge recognizer
    Class edge = NSClassFromString(@"UIScreenEdgePanGestureRecognizer");
    Class panClass = edge ?: [UIPanGestureRecognizer class];
    _edgeBack = [[[panClass alloc] initWithTarget:self action:@selector(edgeSwiped:)] autorelease];
    _edgeForward = [[[panClass alloc] initWithTarget:self action:@selector(edgeSwiped:)] autorelease];
    if (edge) {
        [_edgeBack setValue:@(UIRectEdgeLeft) forKey:@"edges"];
        [_edgeForward setValue:@(UIRectEdgeRight) forKey:@"edges"];
    }
    for (UIPanGestureRecognizer *pan in @[_edgeBack, _edgeForward]) {
        pan.maximumNumberOfTouches = 1;
        pan.delegate = self;
        [self.view addGestureRecognizer:pan];
    }
    [self.view addSubview:_content];

    _home = [[YKHomeView alloc] initWithBrowser:self theme:_theme];
    _home.delegate = self;
    _home.hidden = YES;
    _home.frame = _content.bounds;
    _home.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                             UIViewAutoresizingFlexibleHeight;
    [_content addSubview:_home];
    [_home release];

    _progressLine = [[UIView alloc] initWithFrame:CGRectZero];
    _progressLine.userInteractionEnabled = NO;
    _progressLine.backgroundColor = _theme.accent;
    _progressLine.hidden = YES;
    [self.view addSubview:_progressLine];
    [_progressLine release];

    _toolbar = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:_toolbar];

    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        _strip = [[[UIScrollView alloc] initWithFrame:CGRectZero] autorelease];
        _strip.showsHorizontalScrollIndicator = NO;
        _strip.scrollsToTop = NO;
        [self.view addSubview:_strip];
        _stripTabs = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
        [_strip addSubview:_stripTabs];
        _stripPlus = IconButton(@"plus", _theme.text, self, @selector(newTab));
        [self.view addSubview:_stripPlus];
        _backButton = IconButton(@"back", _theme.text, self, @selector(goBack));
        _forwardButton = IconButton(@"forward", _theme.text, self, @selector(goForward));
        _bookmarkButton = IconButton(@"star", _theme.text, self, @selector(toggleBookmark));
        [_toolbar addSubview:_backButton];
        [_toolbar addSubview:_forwardButton];
        [_toolbar addSubview:_bookmarkButton];
    }
    _homeButton = IconButton(@"home", _theme.text, self, @selector(goHome));
    [_toolbar addSubview:_homeButton];
    _newTabButton = IconButton(@"plus", _theme.text, self, @selector(newTab));
    [_toolbar addSubview:_newTabButton];
    _tabsButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [_tabsButton addTarget:self action:@selector(showTabSwitcher) forControlEvents:UIControlEventTouchUpInside];
    _toolbarLine = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
    [_toolbar addSubview:_toolbarLine];
    _menuButton = IconButton(@"menu", _theme.text, self, @selector(menuTapped:));
    [_toolbar addSubview:_tabsButton];
    [_toolbar addSubview:_menuButton];
    _compactSearch = [UIButton buttonWithType:UIButtonTypeCustom];
    _compactSearch.layer.cornerRadius = 21;
    _compactSearch.titleLabel.font = BodyFont(16);
    _compactSearch.titleLabel.adjustsFontSizeToFitWidth = YES;
    _compactSearch.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    _compactSearch.contentEdgeInsets = UIEdgeInsetsMake(0, 50, 0, 50);
    [_compactSearch addTarget:self action:@selector(enterAddressEditing) forControlEvents:UIControlEventTouchUpInside];
    [_toolbar addSubview:_compactSearch];
    _compactPlus = IconButton(@"plus", _theme.text, self, @selector(newTab));
    _compactAI = IconButton(@"ai", _theme.text, _home, @selector(openAI));
    [_compactSearch addSubview:_compactPlus];
    [_compactSearch addSubview:_compactAI];

    _tabCountLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _tabCountLabel.textAlignment = NSTextAlignmentCenter;
    _tabCountLabel.font = [UIFont boldSystemFontOfSize:10];
    _tabCountLabel.layer.cornerRadius = 5;
    _tabCountLabel.layer.borderWidth = 2;
    _tabCountLabel.clipsToBounds = YES;
    _tabCountLabel.userInteractionEnabled = NO;
    [_tabsButton addSubview:_tabCountLabel];
    [_tabCountLabel release];

    _addressField = [[YKSearchField alloc] initWithFrame:CGRectZero];
    _addressField.borderStyle = UITextBorderStyleNone;
    _addressField.layer.cornerRadius = 20;
    _addressField.font = BodyFont(16);
    _addressField.autocorrectionType = UITextAutocorrectionTypeNo;
    _addressField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _addressField.keyboardType = [UIViewController instancesRespondToSelector:NSSelectorFromString(@"topLayoutGuide")]
        ? UIKeyboardTypeWebSearch : UIKeyboardTypeDefault;
    _addressField.returnKeyType = UIReturnKeyGo;
    _addressField.delegate = self;
    _addressField.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    _addressField.clearButtonMode = UITextFieldViewModeNever;
    [_addressField addTarget:self
                      action:@selector(addressChanged)
            forControlEvents:UIControlEventEditingChanged];
    _addressIcon = IconButton(@"tune", _theme.secondaryText, self, @selector(siteInfo));
    _addressIcon.frame = CGRectMake(0, 0, 44, 40);
    _addressField.leftView = _addressIcon;
    _addressField.leftViewMode = UITextFieldViewModeAlways;
    _cancelButton = IconButton(@"close", _theme.secondaryText, self, @selector(cancelAddress));
    _cancelButton.frame = CGRectMake(0, 0, 44, 40);
    _addressField.rightView = _cancelButton;
    _addressField.rightViewMode = UITextFieldViewModeWhileEditing;
    [_toolbar addSubview:_addressField];
    [_addressField release];

    _notice = [[UILabel alloc] initWithFrame:CGRectZero];
    _notice.textAlignment = NSTextAlignmentCenter;
    _notice.numberOfLines = 2;
    _notice.font = BodyFont(13);
    _notice.layer.cornerRadius = 14;
    _notice.clipsToBounds = YES;
    _notice.alpha = 0;
    _notice.userInteractionEnabled = NO;
    [self.view addSubview:_notice];
    [_notice release];

    _suggestionBackdrop = [[[UIControl alloc] initWithFrame:CGRectZero] autorelease];
    [_suggestionBackdrop addTarget:self action:@selector(cancelAddress) forControlEvents:UIControlEventTouchUpInside];
    _suggestionBackdrop.hidden = YES;
    [self.view addSubview:_suggestionBackdrop];
    _suggestions = [[UITableView alloc] initWithFrame:CGRectZero
                                                 style:UITableViewStylePlain];
    _suggestions.delegate = self;
    _suggestions.dataSource = self;
    _suggestions.rowHeight = 52;
    _suggestions.separatorStyle = UITableViewCellSeparatorStyleNone;
    _suggestions.layer.cornerRadius = 16;
    _suggestions.clipsToBounds = YES;
    _suggestions.alwaysBounceVertical = YES;
    _suggestions.hidden = YES;
    _suggestions.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                     UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_suggestions];
    [_suggestions release];
    [self.view bringSubviewToFront:_toolbar];
    [_toolbar release];
    [_content release];
}

- (void)stripTapped:(YKStripTab *)button {
    [self selectTab:button.tab];
}

- (void)stripCloseTapped:(UIButton *)button {
    YKStripTab *item = (YKStripTab *)button.superview;
    [self closeTab:item.tab];
}

- (void)updateStrip {
    if (!_wide)
        return;
    _backButton.enabled = !_selected.ntp && (_selected.canGoBack || _selected.fromNtp);
    _forwardButton.enabled = _selected.canGoForward;
    _bookmarkButton.enabled = !_selected.ntp && _selected.url.length;
    BOOL saved = _bookmarkButton.enabled && [self isBookmarked];
    [_bookmarkButton setImage:[_theme icon:saved ? @"star-filled" : @"star" color:saved ? _theme.accent : _theme.text]
                     forState:UIControlStateNormal];

    NSArray *items = _stripTabs.subviews;
    NSUInteger index = 0;
    YKStripTab *active = nil;
    BOOL reveal = NO;
    for (YKTab *tab in _tabs) {
        if (tab.withoutHistory != _selected.withoutHistory)
            continue;
        YKStripTab *item;
        if (index < items.count) {
            item = [items objectAtIndex:index];
        } else {
            item = [[[YKStripTab alloc] initWithFrame:CGRectZero] autorelease];
            [item addTarget:self action:@selector(stripTapped:) forControlEvents:UIControlEventTouchUpInside];
            [item.close addTarget:self action:@selector(stripCloseTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_stripTabs addSubview:item];
        }
        ++index;
        BOOL selected = tab == _selected;
        if (selected) {
            active = item;
            reveal = !item.selected || item.tab != tab;
        }
        item.layer.cornerRadius = _theme.isClassic ? 5 : 12;
        item.tab = tab;
        item.selected = selected;
        item.backgroundColor = selected ? _theme.surfaceHigh : [UIColor clearColor];
        item.titleLabel.font = selected ? BoldFont(14) : BodyFont(14);
        UIColor *ink = selected ? _theme.text : _theme.secondaryText;
        [item setTitleColor:ink forState:UIControlStateNormal];
        [item setTitle:[tab displayTitle] forState:UIControlStateNormal];
        [item.close setImage:[_theme icon:@"close" color:ink] forState:UIControlStateNormal];
        item.close.accessibilityLabel = YKText(@"Close");
        item.close.accessibilityHint = item.currentTitle;
    }
    for (NSUInteger i = index; i < items.count; ++i)
        [[items objectAtIndex:i] removeFromSuperview];

    CGFloat width = _strip.bounds.size.width;
    CGFloat each = yk_strip_tab_width(width, (unsigned)index);
    CGFloat x = 8;
    CGRect previous = active.frame;
    for (YKStripTab *item in _stripTabs.subviews) {
        item.frame = CGRectMake(x, 4, each, 36);
        item.close.frame = CGRectMake(each - 36, 0, 36, 36);
        x += each + YKTabGap;
    }
    CGSize size = CGSizeMake(MAX(width, x + 2), 44);
    _stripTabs.frame = (CGRect){CGPointZero, size};
    _strip.contentSize = size;
    if (active && (reveal || !CGRectEqualToRect(previous, active.frame)))
        [_strip scrollRectToVisible:CGRectInset(active.frame, -8, 0) animated:NO];
}

- (void)updateHomeToolbar {
    if (!_compactSearch)
        return;
    BOOL home = yk_home_buttons(_theme.isClassic, _wide, _selected.ntp, _editing) && !_fullscreen;
    CGFloat t = home ? yk_search_progress(_home.contentOffset.y, CGRectGetMinY(_home.search.frame)) : 0;
    if (YKReducedMotion())
        t = t >= 0.5 ? 1 : 0;
    _tabsButton.alpha = _homeButton.alpha = _menuButton.alpha = 1 - t;
    _compactSearch.hidden = t <= 0;
    _compactSearch.userInteractionEnabled = t >= 0.5;
    _compactSearch.alpha = t;
    CGFloat inset = (1 - t) * 12;
    CGFloat width = _toolbar.bounds.size.width - 2 * inset;
    _compactSearch.frame = CGRectMake(inset, (_theme.isClassic ? 1 : 6) + (1 - t) * 24, width, 42);
    _compactPlus.frame = CGRectMake(0, 0, 44, 42);
    _compactAI.frame = CGRectMake(width - 44, 0, 44, 42);
}

- (void)layoutInterface {
    if (![self isViewLoaded])
        return;
    CGRect bounds = self.view.bounds;
    UIEdgeInsets safe = YKSafeInsets(self.view);
    CGFloat topInset = _fullscreen ? 0 : safe.top;
    CGFloat bottomInset = _fullscreen ? 0 : safe.bottom;
    CGFloat leftInset = _fullscreen ? 0 : safe.left;
    CGFloat rightInset = _fullscreen ? 0 : safe.right;
    CGFloat toolbarWidth = bounds.size.width - leftInset - rightInset;
    BOOL wasWide = _wide;
    _wide = yk_wide_toolbar(_strip != nil, toolbarWidth);
    BOOL home = yk_home_buttons(_theme.isClassic, _wide, _selected.ntp, _editing);
    BOOL round = home && _theme.isClassic;
    BOOL stripHidden = _strip.hidden;
    _strip.hidden = _stripPlus.hidden = !_wide || _fullscreen || round;
    if (_wide && !_fullscreen && !round) {
        _toolbarHidden = NO;
        BOOL resize = !wasWide || stripHidden || _strip.bounds.size.width != toolbarWidth - 56;
        _strip.frame = CGRectMake(leftInset, topInset, toolbarWidth - 56, 44);
        _stripPlus.frame = CGRectMake(leftInset + toolbarWidth - 56, topInset, 48, 44);
        topInset += 44;
        if (resize)
            [self updateStrip];
    }
    BOOL hidden = _toolbarHidden && !_editing && !_fullscreen && !_selected.ntp;
    BOOL editing = _editing;

    _toolbar.hidden = _fullscreen;
    CGFloat barHeight = _theme.isClassic ? 44 : kToolbarHeight;
    CGFloat toolbarY = hidden ? -barHeight : topInset;
    _toolbar.frame = CGRectMake(leftInset, toolbarY, toolbarWidth, barHeight);
    _classicBar.frame = _toolbar.bounds;
    _toolbarLine.frame = CGRectMake(-leftInset, barHeight - 0.5, bounds.size.width, 0.5);

    CGFloat contentTop;
    CGFloat contentBottom;
    if (_fullscreen) {
        contentTop = 0;
        contentBottom = bounds.size.height;
    } else {
        contentTop = hidden ? topInset : toolbarY + barHeight;
        contentBottom = bounds.size.height - bottomInset;
    }
    CGRect viewport = CGRectMake(leftInset, contentTop,
                                 bounds.size.width - leftInset - rightInset,
                                 MAX(0, contentBottom - contentTop));
    // the page and home view already resize with their parent
    if (!CGRectEqualToRect(_content.frame, viewport))
        _content.frame = viewport;
    if (_grid && !CGRectEqualToRect(_grid.frame, bounds))
        _grid.frame = bounds;

    CGFloat width = _toolbar.bounds.size.width;
    CGFloat height = _toolbar.bounds.size.height;
    CGFloat buttonY = (height - 44) / 2;
    _classicBar.hidden = !_theme.isClassic || round;
    _toolbar.backgroundColor = round ? _theme.pageBackground : _theme.background;
    UIImage *key = round ? _theme.roundKey : nil;
    [_homeButton setBackgroundImage:key forState:UIControlStateNormal];
    [_tabsButton setBackgroundImage:key forState:UIControlStateNormal];
    [_menuButton setBackgroundImage:key forState:UIControlStateNormal];
    CGFloat slot = round ? 44 : yk_toolbar_slot(width);
    _homeButton.frame = CGRectMake(4, buttonY, slot, 44);
    _menuButton.frame = CGRectMake(width - 4 - slot, buttonY, slot, 44);
    _tabsButton.frame = CGRectMake(width - 4 - 2 * slot, buttonY, slot, 44);
    _newTabButton.frame = CGRectMake(width - 4 - 3 * slot, buttonY, slot, 44);
    _backButton.frame = _homeButton.frame;
    _forwardButton.frame = CGRectMake(4 + slot, buttonY, slot, 44);
    _bookmarkButton.frame = _newTabButton.frame;
    CGFloat fieldX = editing ? 8 : CGRectGetMaxX(_wide ? _forwardButton.frame : _homeButton.frame);
    CGFloat fieldRight = editing ? width - 8 : CGRectGetMinX(_newTabButton.frame);
    CGFloat fieldHeight = _theme.isClassic ? 34 : 40;
    _addressField.frame = CGRectMake(fieldX, (height - fieldHeight) / 2,
                                     MAX(40, fieldRight - fieldX), fieldHeight);
    BOOL hideTools = editing || _fullscreen;
    _homeButton.hidden = hideTools || (_wide && !round);
    _backButton.hidden = _forwardButton.hidden = _bookmarkButton.hidden = hideTools || !_wide || round;
    _addressField.hidden = home;
    _newTabButton.hidden = hideTools || home || _wide;
    _toolbarLine.hidden = home || editing;
    _tabsButton.hidden = hideTools;
    _menuButton.hidden = hideTools;
    _tabCountLabel.frame = _theme.isClassic ? CGRectMake(slot / 2 - 6, 15, 17, 17)
                                           : CGRectMake((slot - 20) / 2, 12, 20, 20);
    [self updateHomeToolbar];

    _suggestionBackdrop.hidden = !editing;
    if (editing) {
        _suggestionBackdrop.frame = viewport;
        CGFloat top = CGRectGetMaxY(_toolbar.frame) + 2;
        CGFloat bottom = _keyboardVisible ? MIN(_keyboardTop, contentBottom) : contentBottom;
        CGFloat rows = [_suggestionPages count] + (_suggestionText.length ? 1 : 0);
        _suggestions.frame = CGRectMake(leftInset + fieldX, top, _addressField.frame.size.width,
                                        MIN(rows * _suggestions.rowHeight, MAX(0, bottom - top - 4)));
        _suggestions.hidden = NO;
    } else {
        _suggestions.hidden = YES;
    }

    if (_findBar) {
        _findBar.hidden = !_finding || editing || _fullscreen;
        CGFloat findTop = (CGRectGetMaxY(_toolbar.frame)) + 4;
        CGFloat findWidth = _wide ? 560 : toolbarWidth - 16;
        _findBar.frame = CGRectMake(leftInset + toolbarWidth - findWidth - 8, findTop, findWidth, kFindBarHeight);
        CGFloat findHeight = _findBar.bounds.size.height;
        CGFloat x = 8;
        _findField.frame = CGRectMake(8, (findHeight - 30) / 2,
                                      MAX(40, findWidth - 150), 30);
        x = CGRectGetMaxX(_findField.frame) + 4;
        _findLabel.frame = CGRectMake(x, 0, 46, findHeight);
        x += 46;
        _findPrevious.frame = CGRectMake(x, (findHeight - 34) / 2, 28, 34);
        _findNext.frame = CGRectMake(x + 28, (findHeight - 34) / 2, 28, 34);
        UIButton *close = [_findBar viewWithTag:7];
        close.frame = CGRectMake(findWidth - 36, (findHeight - 34) / 2, 30, 34);
    }

    CGFloat noticeWidth = _wide ? 560 : toolbarWidth - 24;
    _notice.frame = CGRectMake(leftInset + (toolbarWidth - noticeWidth) / 2,
                               bounds.size.height - bottomInset - 48,
                               noticeWidth, 40);
    [self updateProgress];
    if (_debugOverlay) {
        CGRect area = CGRectIntersection(viewport, UIEdgeInsetsInsetRect(bounds, safe));
        _debugOverlay.hidden = CGRectIsEmpty(area);
        if (!_debugOverlay.hidden)
            [_debugOverlay placeInBounds:area];
    }
    [_downloads layoutInView:self.view top:CGRectGetMinY(_content.frame) color:_theme.accent];
}

- (void)applyTheme {
    if (![self isViewLoaded])
        return;
    [_theme release];
    _theme = [[YKTheme themeWithoutHistory:_selected.withoutHistory] retain];
    if ([_window respondsToSelector:@selector(setOverrideUserInterfaceStyle:)]) {
        if (@available(iOS 13, *))
            _window.overrideUserInterfaceStyle = _theme.style == YKThemeSystem
                ? UIUserInterfaceStyleUnspecified
                : (_theme.isDark ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight);
    }
    _window.backgroundColor = _theme.background;
    _content.backgroundColor = _theme.background;
    if (_theme.isClassic && !_classicBar) {
        _classicBar = [[[UIToolbar alloc] initWithFrame:_toolbar.bounds] autorelease];
        _classicBar.userInteractionEnabled = NO;
        [_toolbar insertSubview:_classicBar atIndex:0];
    }
    if (_theme.isClassic) {
        _classicBar.barStyle = _theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        [_classicBar setBackgroundImage:_theme.barImage
                     forToolbarPosition:UIToolbarPositionAny barMetrics:UIBarMetricsDefault];
    }
    [_theme styleSearchButton:_compactSearch radius:21];
    UIColor *fieldInk = _theme.isClassic && !_theme.isDark ? _theme.secondaryText : _theme.text;
    [_compactPlus setImage:[_theme icon:@"plus" color:fieldInk] forState:UIControlStateNormal];
    [_compactAI setImage:YKIcon(@"ai", fieldInk) forState:UIControlStateNormal];
    [_backButton setImage:[_theme icon:@"back" color:_theme.text] forState:UIControlStateNormal];
    [_forwardButton setImage:[_theme icon:@"forward" color:_theme.text] forState:UIControlStateNormal];
    [_stripPlus setImage:[_theme icon:@"plus" color:_theme.text] forState:UIControlStateNormal];
    [_homeButton setImage:[_theme icon:@"home" color:_theme.text] forState:UIControlStateNormal];
    [self applyStatusBar];
    _toolbarLine.backgroundColor = _theme.divider;
    self.view.backgroundColor = _theme.background;
    [_theme styleSearchField:_addressField radius:20];
    // the classic plus spans 18 points, the house spans 16 at 1x and 14 at 2x
    CGFloat plusScale = _theme.isClassic ? ([_homeButton currentImage].scale > 1 ? 14.0 : 16.0) / 18 : 1;
    _newTabButton.imageView.transform = CGAffineTransformMakeScale(plusScale, plusScale);
    [_newTabButton setImage:[_theme icon:@"plus" color:fieldInk] forState:UIControlStateNormal];
    [_menuButton setImage:[_theme icon:@"menu" color:_theme.text] forState:UIControlStateNormal];
    // the modern close path spans 14 points and the plus spans 16
    _cancelButton.imageView.transform = _theme.isClassic ? CGAffineTransformIdentity
                                                         : CGAffineTransformMakeScale(16.0 / 14, 16.0 / 14);
    [_cancelButton setImage:[_theme icon:@"close" color:_theme.isClassic ? fieldInk : _theme.secondaryText] forState:UIControlStateNormal];
    [_tabsButton setImage:_theme.isClassic ? [_theme icon:@"tabs" color:_theme.text] : nil
                  forState:UIControlStateNormal];
    _tabCountLabel.layer.borderWidth = _theme.isClassic ? 0 : 2;
    _tabCountLabel.backgroundColor = [UIColor clearColor];
    _tabCountLabel.layer.borderColor = _theme.text.CGColor;
    _tabCountLabel.textColor = _theme.isDark ? [UIColor whiteColor] : _theme.text;
    _progressLine.backgroundColor = _theme.accent;
    _notice.layer.cornerRadius = _theme.isClassic ? 6 : 14;
    _suggestions.layer.cornerRadius = _theme.isClassic ? 5 : 16;
    _notice.backgroundColor = _theme.surfaceHigh;
    _notice.textColor = _theme.text;
    [_home applyTheme:_theme];
    [self applyThemeToSuggestions];
    [self applyThemeToFindBar];
    [self applyLanguage];
    [self layoutInterface];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:YKThemeDidChangeNotification
                      object:self];
}

- (void)applyThemeToSuggestions {
    _suggestionBackdrop.backgroundColor = _theme.background;
    _suggestions.backgroundColor = _theme.surface;
    _suggestions.separatorColor = _theme.divider;
    [_suggestions reloadData];
}

- (void)applyThemeToFindBar {
    if (!_findBar)
        return;
    _findBar.backgroundColor = _theme.surface;
    _findBar.layer.borderColor = _theme.divider.CGColor;
    _findBar.layer.cornerRadius = _theme.isClassic ? 8 : 22;
    [_theme styleField:_findField radius:15];
    _findLabel.textColor = _theme.secondaryText;
    [_findPrevious setImage:YKIcon(@"arrow-up", _theme.text) forState:UIControlStateNormal];
    [_findNext setImage:YKIcon(@"arrow-down", _theme.text) forState:UIControlStateNormal];
    UIButton *close = [_findBar viewWithTag:7];
    [close setImage:[_theme icon:@"close" color:_theme.text] forState:UIControlStateNormal];
}

- (void)applyStatusBar {
    if ([self respondsToSelector:@selector(setNeedsStatusBarAppearanceUpdate)]) {
        [self setNeedsStatusBarAppearanceUpdate];
        return;
    }
    UIApplication *application = [UIApplication sharedApplication];
    [application setStatusBarStyle:[self preferredStatusBarStyle]
                          animated:NO];
    [application setStatusBarHidden:_fullscreen animated:NO];
}

#pragma mark - tabs and content

- (void)requestSiteIcon:(const GURL&)page fallback:(BOOL)fallback {
    if (!_blank || !_selected.ntp || _selected.withoutHistory || !page.SchemeIs("https") ||
        page.has_username() || page.has_password() || SiteIconReady(HostOfGURL(page)))
        return;
    NSString *host = HostOfGURL(page);
    if (!host || (fallback && SiteIconPixels(host) && [CheckedTouchIcons() containsObject:host]))
        return;
    GURL icon = page.Resolve(fallback ? "/apple-touch-icon.png" : "/favicon.ico");
    RequestIcon(_blank->web_contents(), page, icon, fallback ? IconSource::Touch : IconSource::Favicon);
}

- (content::BrowserContext *)browserContext {
    if (_blank && _blank->web_contents())
        return _blank->web_contents()->GetBrowserContext();
    for (YKTab *tab in _tabs) {
        if (tab.shell && tab.shell->web_contents())
            return tab.shell->web_contents()->GetBrowserContext();
    }
    return nil;
}

- (YKTab *)tabForShell:(content::Shell *)shell {
    for (YKTab *tab in _tabs) {
        if (tab.shell == shell)
            return tab;
    }
    return nil;
}

- (void)shellDidOpen:(content::Shell *)shell {
    if (!shell)
        return;
    if (!_blank) {
        _blank = shell;
        if (shell->web_contents()) {
            shell->web_contents()->WasHidden();
            shell->web_contents()->GetMutableRendererPrefs()->accept_languages =
                LanguageList();
            shell->web_contents()->SyncRendererPrefs();
        }
        [self applyPageZoom];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self restoreTabs];
        });
        return;
    }

    YKTab *tab = _adopting;
    _adopting = nil;
    BOOL popup = tab == nil;
    if (popup) {
        tab = [[[YKTab alloc] init] autorelease];
        content::RenderFrameHost *opener = shell->web_contents()->GetOpener();
        content::WebContents *source = opener ? content::WebContents::FromRenderFrameHost(opener) : nullptr;
        content::Shell *origin = source ? content::Shell::FromWebContents(source) : nullptr;
        YKTab *parent = origin ? [self tabForShell:origin] : nil;
        tab.withoutHistory = (parent ?: _selected).withoutHistory;
        NSUInteger index = _selected ? [_tabs indexOfObject:_selected] + 1 : [_tabs count];
        if (index == NSNotFound || index > [_tabs count])
            index = [_tabs count];
        [_tabs insertObject:tab atIndex:index];
    }
    tab.shell = shell;
    tab.ntp = NO;
    tab.fullscreen = NO;
    tab.lastShown = [NSDate timeIntervalSinceReferenceDate];
    content::WebContents *contents = shell->web_contents();
    if (contents) {
        /* the override holds the desktop agent; the renderer-initiated
           navigation decides whether it is used */
        contents->SetUserAgentOverride(yoko::TabIdentity(true), false);
        contents->GetMutableRendererPrefs()->accept_languages = LanguageList();
        contents->SyncRendererPrefs();
    }
    // keep the themed surface visible while Chromium still has a blank backing store
    if (tab.fromNtp && _theme.isDark)
        ViewForShell(shell).alpha = 0;
    [tab startObserving];
    [self refreshTab:tab];
    if (popup)
        [self selectTab:tab];
    else if (tab == _selected)
        [self showSelected];
    else if (contents)
        contents->WasHidden();
    [self tabsChanged];
}

- (void)shellDidClose:(content::Shell *)shell {
    if (!shell)
        return;
    if (shell == _blank) {
        _blank = nullptr;
        return;
    }
    const bool closing = _closing.erase(shell) != 0;
    YKTab *tab = [self tabForShell:shell];
    if (!tab)
        return;
    UIView *page = ViewForShell(shell);
    if (page && page.superview == _content)
        [page removeFromSuperview];
    [tab detachShell];
    if (_lockedShell == shell)
        [self lockOrientations:0 forShell:shell];
    if (tab.fullscreen) {
        tab.fullscreen = NO;
        if (tab == _selected)
            [self applyFullscreen];
    }
    if (closing)
        return;
    /* the page closed itself (window.close()) */
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([_tabs containsObject:tab])
            [self closeTab:tab];
    });
}

- (void)shellDidChangeContents:(content::Shell *)shell {
    if (_selected && _selected.shell == shell)
        [self showSelected];
}

- (void)updateShell:(content::Shell *)shell {
    YKTab *tab = [self tabForShell:shell];
    if (![self refreshTab:tab])
        return;
    if (tab == _selected)
        [self refreshChrome];
    else if (_wide && tab.withoutHistory == _selected.withoutHistory)
        [self updateStrip];
}

- (BOOL)refreshTab:(YKTab *)tab {
    if (!tab || !tab.shell || !tab.shell->web_contents())
        return NO;
    content::WebContents *contents = tab.shell->web_contents();
    const GURL &visible = contents->GetVisibleURL();
    const std::u16string &title = contents->GetTitle();
    NSString *url = visible.is_valid() && !visible.is_empty() ? SysUTF8ToNSString(visible.spec()) : tab.url;
    NSString *name = title.empty() ? tab.title : SysUTF16ToNSString(title);
    content::NavigationController &controller = contents->GetController();
    YKNavigation state;
    state.back = controller.CanGoBack();
    state.forward = controller.CanGoForward();
    state.busy = contents->IsLoading();
    BOOL fullscreen = contents->IsFullscreen();
    content::NavigationEntry *entry = controller.GetVisibleEntry();
    if (entry && entry == controller.GetLastCommittedEntry() && entry->GetURL() == visible &&
        entry->GetURL().SchemeIs(url::kHttpsScheme) &&
        entry->GetSSL().certificate &&
        entry->GetSSL().content_status == content::SSLStatus::NORMAL_CONTENT &&
        !net::IsCertStatusError(entry->GetSSL().cert_status)) {
        state.https = true;
    }
    // Chromium reports back, forward and stop separately for one navigation change
    BOOL urlChanged = url != tab.url && ![url isEqualToString:tab.url];
    BOOL titleChanged = name != tab.title && ![name isEqualToString:tab.title];
    if (!urlChanged && !titleChanged && tab.navigation == state && tab.fullscreen == fullscreen)
        return NO;
    if (urlChanged) {
        tab.previewData = nil;
        tab.preview = nil;
        tab.previewRequest = 0;
        tab.url = url;
    }
    if (titleChanged)
        tab.title = name;
    tab.navigation = state;
    tab.fullscreen = fullscreen;
    return YES;
}

- (void)applySearchEngine {
    [_home applySearchEngine];
}

- (void)applyLanguage {
    [_home applyLanguage];
    if (_selected.ntp)
        [_home reload];
    _cancelButton.accessibilityLabel = YKText(@"Cancel");
    _stripPlus.accessibilityLabel = YKText(@"New tab");
    _backButton.accessibilityLabel = YKText(@"Back");
    _forwardButton.accessibilityLabel = YKText(@"Forward");
    _bookmarkButton.accessibilityLabel = YKText(@"Bookmark");
    _homeButton.accessibilityLabel = YKText(@"Home");
    [_compactSearch setTitle:YKText(@"Search or enter address") forState:UIControlStateNormal];
    _compactPlus.accessibilityLabel = YKText(@"New tab");
    _compactAI.accessibilityLabel = YKText(@"AI Mode");
    _newTabButton.accessibilityLabel = YKText(@"New tab");
    _addressIcon.accessibilityLabel = YKText(@"Site information");
    _menuButton.accessibilityLabel = YKText(@"Menu");
    _tabsButton.accessibilityLabel = YKText(@"Tabs");
    _findField.placeholder = YKText(@"Find in page");
    [self refreshChrome];
}

- (void)refreshChrome {
    if (![self isViewLoaded])
        return;
    if ([self.view.subviews.lastObject isKindOfClass:[YKSitePanel class]])
        [(YKSitePanel *)self.view.subviews.lastObject dismissIfPageChanged];
    [self updateTabCount];
    [self updateAddress];
    YKTab *tab = _selected;
    if (_addressField.hidden != yk_home_buttons(_theme.isClassic, _wide, tab.ntp, _editing) || (tab.ntp && _toolbar.frame.origin.y < 0))
        [self layoutInterface];
    [self updateProgress];
}

- (void)updateTabCount {
    [self updateStrip];
    NSUInteger count = 0;
    for (YKTab *tab in _tabs) {
        if (tab.withoutHistory == _selected.withoutHistory)
            ++count;
    }
    _tabsButton.accessibilityLabel = _selected.withoutHistory ? YKText(@"Anonymous tab") : YKText(@"Tabs");
    _tabsButton.accessibilityValue = [NSString stringWithFormat:@"%lu", (unsigned long)count];
    BOOL overflow = yk_tab_count_overflows((unsigned)count);
    _tabCountLabel.font = BoldFont(overflow ? 10 : 12);
    // ten tabs. at this point voiceover is the only one still counting :D
    _tabCountLabel.text = overflow ? @":D"
        : [NSString stringWithFormat:@"%lu", (unsigned long)count];
}

- (void)updateAddress {
    if (!_addressField)
        return;
    YKTab *tab = _selected;
    if (!_editing) {
        NSString *text = tab && !tab.ntp ? tab.url : @"";
        if (tab.secure && [text hasPrefix:@"https://"])
            text = [text substringFromIndex:8];
        if (![_addressField.text isEqualToString:text])
            _addressField.text = text;
        _addressField.placeholder = YKText(@"Search or enter address");
    }
    _addressIcon.userInteractionEnabled = _editing || !tab.ntp;
    _addressIcon.isAccessibilityElement = _addressIcon.userInteractionEnabled;
    _addressIcon.accessibilityLabel = _editing ? YKText(@"New tab") : YKText(@"Site information");
    _addressField.layer.cornerRadius = _theme.isClassic ? 0 : (_editing ? 15 : 20);
    _addressField.rightViewMode = _editing ? UITextFieldViewModeAlways : UITextFieldViewModeWhileEditing;
    NSString *icon = _editing ? @"plus" : (tab.ntp ? @"search" : @"tune");
    UIImage *glyph = [_theme icon:icon color:_theme.isClassic && _theme.isDark ? _theme.text : _theme.secondaryText];
    [_addressIcon setImage:glyph
                  forState:UIControlStateNormal];
    _addressField.accessibilityLabel = YKText(@"Address and search bar");
}

- (void)siteInfo {
    if (_editing) {
        [self newTab];
        [self enterAddressEditing];
        return;
    }
    if (!_selected || _selected.ntp)
        return;
    [self refreshTab:_selected];
    NSString *host = HostOfURL(_selected.url);
    NSString *visit = nil;
    if (host && !_selected.withoutHistory) {
        for (YKPage *page in [[YKStore shared] latestVisits:1000]) {
            if (![HostOfURL(page.url) isEqualToString:host])
                continue;
            NSDateFormatter *formatter = [[[NSDateFormatter alloc] init] autorelease];
            formatter.dateStyle = NSDateFormatterShortStyle;
            formatter.doesRelativeDateFormatting = YES;
            visit = [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:page.time]];
            break;
        }
    }
    [YKSitePanel showInBrowser:self host:host visit:visit];
}

- (void)updateProgress {
    YKTab *tab = _selected;
    BOOL loading = tab && tab.loading && !tab.ntp && !_editing && !_fullscreen;
    _progressLine.hidden = !loading;
    if (!loading)
        return;
    CGFloat progress = (CGFloat)tab.progress;
    if (progress < 0.05)
        progress = 0.05;
    if (progress > 1.0)
        progress = 1.0;
    _progressLine.frame = CGRectMake(_content.frame.origin.x,
                                     _content.frame.origin.y,
                                     _content.frame.size.width * progress, 2);
}

- (void)showSelected {
    if (!_selected)
        return;
    YKTab *tab = _selected;
    if (tab.ntp || !tab.shell) {
        _memoryTimer.Stop();
    } else if (!_memoryTimer.IsRunning() && !_backgrounded) {
        _memoryTimer.Start(FROM_HERE, base::Seconds(1), base::BindRepeating([] {
            [[YKBrowserController sharedController] checkAddressSpace];
        }));
    }
    if (tab.ntp) {
        if (tab.shell) {
            UIView *page = ViewForShell(tab.shell);
            [page removeFromSuperview];
            tab.shell->web_contents()->WasHidden();
        }
        _toolbarHidden = NO;
        if (_home.hidden || _selected.withoutHistory)
            _home.contentOffset = CGPointZero;
        _home.hidden = NO;
        [_home reload];
        [_content bringSubviewToFront:_home];
        [self refreshChrome];
        return;
    }
    UIView *page = tab.shell ? ViewForShell(tab.shell) : nil;
    if (page) {
        if (page.superview != _content) {
            [page removeFromSuperview];
            page.frame = _content.bounds;
            page.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                                    UIViewAutoresizingFlexibleHeight;
            [_content insertSubview:page atIndex:0];
        }
        _home.hidden = YES;
        if ([page isKindOfClass:[UIScrollView class]]) {
            UIScrollView *scroll = (UIScrollView *)page;
            if (!NSClassFromString(@"UIScreenEdgePanGestureRecognizer")) {
                [scroll.panGestureRecognizer requireGestureRecognizerToFail:_edgeBack];
                [scroll.panGestureRecognizer requireGestureRecognizerToFail:_edgeForward];
            }
            // Chromium owns the scroll offset, UIKit must not add the notch twice
            if ([scroll respondsToSelector:@selector(setContentInsetAdjustmentBehavior:)])
                scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
            scroll.delegate = [YKStore shared].hideToolbarOnScroll ? self : nil;
        }
        if (_grid.superview || _backgrounded)
            tab.shell->web_contents()->WasHidden();
        else
            tab.shell->web_contents()->WasShown();
    } else {
        _home.hidden = YES;
    }
    [self refreshChrome];
}

- (void)showNTP {
    if (!_selected)
        return;
    [self cancelSignInForTab:_selected];
    if (_selected.fullscreen) {
        if (_selected.shell && _selected.shell->web_contents())
            _selected.shell->web_contents()->ExitFullscreen(true);
        _selected.fullscreen = NO;
        [self applyFullscreen];
    }
    if (_selected.shell)
        [self closePageOf:_selected];
    _selected.previewRequest = 0;
    _selected.preview = nil;
    _selected.previewData = nil;
    _selected.ntp = YES;
    _selected.fromNtp = NO;
    _selected.url = @"";
    _selected.title = @"";
    _selected.navigation = YKNavigation{};
    _selected.progress = 0;
    [self showSelected];
    [self tabsChanged];
}

- (void)goNTP {
    [self showNTP];
}

- (void)makeShellForTab:(YKTab *)tab url:(const GURL &)url {
    content::BrowserContext *context = [self browserContext];
    if (!context || !tab)
        return;
#if defined(__arm__) && !defined(__arm64__)
    // a second renderer can exhaust the armv7 address space before a UIKit memory warning
    if (tab == _selected && ![self isAudible])
        [self discardBackgroundTabs];
#endif
    _adopting = tab;
    content::Shell::CreateNewWindow(context, url, nullptr, gfx::Size());
    _adopting = nil;
}

- (void)closePageOf:(YKTab *)tab {
    if (!tab || !tab.shell)
        return;
    content::Shell *shell = tab.shell;
    UIView *page = ViewForShell(shell);
    [page removeFromSuperview];
    [tab detachShell];
    if (shell->web_contents())
        shell->web_contents()->WasHidden();
    _closing.insert(shell);
    shell->Close();
}

- (void)loadURL:(const GURL &)url {
    if (!url.is_valid())
        return;
    _toolbarHidden = NO;
    if (!_selected)
        [self newTab];
    if (!_selected) {
        [self showNotice:YKText(@"Could not open the page")];
        return;
    }
    YKTab *tab = _selected;
    if (tab.ntp) {
        tab.fromNtp = YES;
        tab.ntp = NO;
    }
    NSString *address = SysUTF8ToNSString(url.spec());
    if (![tab.url isEqualToString:address]) {
        tab.previewData = nil;
        tab.preview = nil;
        tab.previewRequest = 0;
    }
    tab.url = address;
    tab.title = @"";
    YKNavigation pending = tab.navigation;
    pending.busy = true;
    pending.https = false;
    tab.navigation = pending;
    tab.progress = 0;
    tab.fullscreen = NO;
    UIView *oldPage = tab.shell ? ViewForShell(tab.shell) : nil;
    if (oldPage && oldPage.superview == _content)
        [oldPage removeFromSuperview];
    [self hideFindBarNow];
    [self showSelected];
    if (tab.shell) {
        tab.shell->LoadURL(url);
    } else {
        [self makeShellForTab:tab url:url];
    }
    [self refreshChrome];
    [self tabsChanged];
}

- (void)openURL:(const GURL &)url destination:(YKTabDestination)destination {
    if (!url.is_valid())
        return;
    if (!_restored) {
        _pendingDestination = destination;
        _pendingOpenURL = url;
        return;
    }
    if (destination == YKTabDestination::Current) {
        [self loadURL:url];
        return;
    }
    if ([_tabs count] >= YK_STORE_TAB_LIMIT) {
        [self showNotice:YKText(@"The tab limit is reached")];
        return;
    }
    YKTab *tab = [[[YKTab alloc] init] autorelease];
    tab.withoutHistory = _selected.withoutHistory;
    tab.url = SysUTF8ToNSString(url.spec());
    tab.title = @"";
    tab.ntp = YES;
    NSUInteger index = _selected ? [_tabs indexOfObject:_selected] + 1 : [_tabs count];
    if (index == NSNotFound || index > [_tabs count])
        index = [_tabs count];
    [_tabs insertObject:tab atIndex:index];
    if (destination == YKTabDestination::Foreground) {
        [self selectTab:tab];
        [self loadURL:url];
    } else {
        tab.ntp = NO;
        [self tabsChanged];
    }
}

- (void)openInNewTabAndSelect:(NSString *)text {
    [self openURL:URLForText(text) destination:YKTabDestination::Foreground];
}

- (void)newTab {
    [self newTabWithoutHistory:_selected.withoutHistory];
}

- (void)newTabWithoutHistory:(BOOL)withoutHistory {
    if ([_tabs count] >= 64) {
        [self showNotice:YKText(@"The tab limit is reached")];
        return;
    }
    [self endAddressEditing];
    _toolbarHidden = NO;
    YKTab *tab = [[[YKTab alloc] init] autorelease];
    tab.ntp = YES;
    tab.withoutHistory = withoutHistory;
    [_tabs addObject:tab];
    [self selectTab:tab];
}

- (void)selectTab:(YKTab *)tab {
    [self selectTab:tab keepGrid:NO];
}

- (void)selectTab:(YKTab *)tab keepGrid:(BOOL)keepGrid {
    if (!tab || ![_tabs containsObject:tab])
        return;
    BOOL fromGrid = _grid.superview != nil;
    if (!keepGrid && fromGrid)
        [self removeTabGrid];
    if (tab == _selected) {
        [self showSelected];
        return;
    }
    YKTab *old = _selected;
    if (old && !fromGrid && !old.previewRequest)
        [self capturePreview];
    if (_editing)
        [self endAddressEditing];
    [self hideFindBarNow];
    if (old) {
        if (old.fullscreen) {
            if (old.shell && old.shell->web_contents())
                old.shell->web_contents()->ExitFullscreen(true);
            old.fullscreen = NO;
        }
        if (old.shell) {
            UIView *page = ViewForShell(old.shell);
            if ([page isKindOfClass:[UIScrollView class]] &&
                ((UIScrollView *)page).delegate == self)
                ((UIScrollView *)page).delegate = nil;
            [page removeFromSuperview];
            old.shell->web_contents()->WasHidden();
        }
        old.lastShown = [NSDate timeIntervalSinceReferenceDate];
    }
    [self lockOrientations:0 forShell:nil];
    _dragging = NO;
    BOOL changeMode = _selected.withoutHistory != tab.withoutHistory;
    _selected = tab;
    if (changeMode || _theme.style != (tab.withoutHistory ? YKThemeDark : [YKStore shared].theme))
        [self applyTheme];
    tab.lastShown = [NSDate timeIntervalSinceReferenceDate];
    if (!tab.ntp && !tab.shell && [tab.url length]) {
        GURL url(SysNSStringToUTF8(tab.url));
        if (url.is_valid())
            [self makeShellForTab:tab url:url];
    }
    [self discardIfNeeded];
    _toolbarHidden = NO;
    [self showSelected];
    [self applyFullscreen];
    [self tabsChanged];
}

- (void)ungroupTabs:(NSUInteger)group {
    for (YKTab *tab in _tabs) {
        if (!tab.withoutHistory && tab.groupID == group)
            tab.groupID = 0;
    }
    [self tabsChanged];
}

- (void)groupTabs:(NSArray *)tabs {
    if (!tabs.count)
        return;
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for (YKTab *tab in _tabs) {
        if (tab.groupID && !tab.withoutHistory && ![tabs containsObject:tab])
            [used addIndex:tab.groupID];
    }
    NSUInteger group = 1;
    while ([used containsIndex:group])
        ++group;
    for (YKTab *tab in tabs) {
        if (!tab.withoutHistory && [_tabs containsObject:tab])
            tab.groupID = group;
    }
    [self tabsChanged];
}

- (void)moveTab:(YKTab *)tab toTab:(YKTab *)destination {
    NSUInteger from = [_tabs indexOfObjectIdenticalTo:tab];
    NSUInteger to = [_tabs indexOfObjectIdenticalTo:destination];
    if (from == NSNotFound || to == NSNotFound || from == to ||
        tab.withoutHistory != destination.withoutHistory)
        return;
    [tab retain];
    [_tabs removeObjectAtIndex:from];
    [_tabs insertObject:tab atIndex:to];
    [tab release];
    [self saveTabsSoon];
}

- (void)closeTab:(YKTab *)tab {
    NSUInteger index = [_tabs indexOfObject:tab];
    if (index == NSNotFound)
        return;
    [self cancelSignInForTab:tab];
    BOOL selected = tab == _selected;
    BOOL quiet = tab.withoutHistory;
    if (!quiet && !tab.ntp && [tab.url length])
        [[YKStore shared] saveURL:tab.url title:tab.title inList:YKPagesRecent];
    if (tab.fullscreen && tab.shell && tab.shell->web_contents())
        tab.shell->web_contents()->ExitFullscreen(true);
    if (tab.shell)
        [self closePageOf:tab];
    [_tabs removeObjectAtIndex:index];
    if (selected) {
        _selected = nil;
        if ([_tabs count] == 0) {
            YKTab *fresh = [[[YKTab alloc] init] autorelease];
            fresh.ntp = YES;
            [_tabs addObject:fresh];
            [self selectTab:fresh keepGrid:YES];
        } else {
            YKTab *next = [_tabs objectAtIndex:MIN(index, [_tabs count] - 1)];
            if (next.withoutHistory != quiet) {
                for (YKTab *candidate in _tabs) {
                    if (candidate.withoutHistory == quiet) {
                        next = candidate;
                        break;
                    }
                }
            }
            [self selectTab:next keepGrid:YES];
        }
    }
    [self applyFullscreen];
    [self tabsChanged];
}

- (void)closeTabsWithoutHistory:(BOOL)withoutHistory {
    for (YKTab *tab in [[_tabs copy] autorelease]) {
        if (tab.withoutHistory != withoutHistory)
            continue;
        [self cancelSignInForTab:tab];
        if (!withoutHistory && !tab.ntp && [tab.url length])
            [[YKStore shared] saveURL:tab.url title:tab.title inList:YKPagesRecent];
        if (tab.shell)
            [self closePageOf:tab];
        if (tab == _selected)
            _selected = nil;
        [_tabs removeObjectIdenticalTo:tab];
    }
    if (!_selected) {
        if ([_tabs count])
            [self selectTab:[_tabs lastObject]];
        else
            [self newTabWithoutHistory:NO];
    }
    [self tabsChanged];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (gesture != _edgeBack && gesture != _edgeForward)
        return YES;
    if (_editing || _finding || _fullscreen || _grid.superview || self.presentedViewController ||
        _selected.ntp || !_selected.shell || _edgeKey)
        return NO;
    CGPoint velocity = [(UIPanGestureRecognizer *)gesture velocityInView:self.view];
    if (fabs(velocity.x) <= fabs(velocity.y) || (gesture == _edgeBack ? velocity.x < 0 : velocity.x > 0))
        return NO;
    return gesture == _edgeBack ? (_selected.canGoBack || _selected.fromNtp) : _selected.canGoForward;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (gesture != _edgeBack && gesture != _edgeForward)
        return YES;
    if (![touch.view isDescendantOfView:_content])
        return NO;
    CGFloat x = [touch locationInView:self.view].x;
    return gesture == _edgeBack ? x <= 24 : x >= self.view.bounds.size.width - 24;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture
    shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return (gesture == _edgeBack || gesture == _edgeForward) &&
        [other isKindOfClass:[UIPanGestureRecognizer class]] && [other.view isDescendantOfView:_content];
}

- (void)edgeSwiped:(UIPanGestureRecognizer *)gesture {
    BOOL back = gesture == _edgeBack;
    CGFloat direction = back ? 1 : -1;
    CGFloat pull = direction * [gesture translationInView:self.view].x;
    CGFloat width = self.view.bounds.size.width;
    CGFloat progress = yk_edge_progress(width, pull);
    if (gesture.state == UIGestureRecognizerStateBegan) {
        _edgeKey = [[[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)] autorelease];
        _edgeKey.layer.cornerRadius = 22;
        _edgeKey.contentMode = UIViewContentModeCenter;
        _edgeKey.image = YKIcon(back ? @"back" : @"forward", [UIColor whiteColor]);
        [self.view addSubview:_edgeKey];
    }
    if (gesture.state == UIGestureRecognizerStateBegan || gesture.state == UIGestureRecognizerStateChanged) {
        CGFloat x = 56 * progress - 22;
        CGFloat y = [gesture locationInView:self.view].y;
        _edgeKey.center = CGPointMake(back ? x : width - x, MAX(22, MIN(self.view.bounds.size.height - 22, y)));
        _edgeKey.backgroundColor = progress >= 1 ? _theme.accent : [UIColor colorWithWhite:0.2 alpha:0.92];
        _edgeKey.alpha = progress;
        if (!YKReducedMotion()) {
            CGFloat shift = direction * 56 * progress;
            _content.layer.sublayerTransform = CATransform3DMakeTranslation(shift, 0, 0);
        }
        return;
    }
    BOOL commit = gesture.state == UIGestureRecognizerStateEnded &&
        (progress >= 1 || direction * [gesture velocityInView:self.view].x > 700);
    UIView *key = _edgeKey;
    _edgeKey = nil;
    _content.layer.sublayerTransform = CATransform3DIdentity;
    [UIView animateWithDuration:YKReducedMotion() ? 0 : 0.18 animations:^{
        key.alpha = 0;
    } completion:^(BOOL finished) {
        [key removeFromSuperview];
    }];
    if (commit) {
        if (back)
            [self goBack];
        else
            [self goForward];
    }
}

- (void)goBack {
    YKTab *tab = _selected;
    if (!tab || tab.ntp)
        return;
    if (tab.shell && tab.canGoBack) {
        tab.shell->GoBackOrForward(-1);
    } else if (tab.fromNtp) {
        [self showNTP];
    }
}

- (void)goForward {
    YKTab *tab = _selected;
    if (!tab || tab.ntp)
        return;
    if (tab.shell && tab.canGoForward)
        tab.shell->GoBackOrForward(1);
}

- (void)reloadOrStop {
    YKTab *tab = _selected;
    if (!tab || tab.ntp || !tab.shell)
        return;
    if (tab.loading)
        tab.shell->Stop();
    else
        tab.shell->Reload();
}

- (void)goHome {
    YKTab *tab = _selected;
    if (!tab)
        return;
    NSString *home = [[YKStore shared] homePage];
    if ([home length]) {
        [self navigateToText:home];
    } else if (tab.ntp) {
        [self enterAddressEditing];
    } else {
        [self showNTP];
    }
}

- (void)navigateToText:(NSString *)text {
    if (![Trim(text) length])
        return;
    GURL url = URLForText(text);
    if (!url.is_valid()) {
        [self enterAddressEditing];
        return;
    }
    [self endAddressEditing];
    [self loadURL:url];
}

- (NSString *)currentHost {
    if (!_selected || _selected.ntp)
        return nil;
    return HostOfURL(_selected.url);
}

- (BOOL)isBookmarked {
    if (!_selected || _selected.ntp || ![_selected.url length])
        return NO;
    return [[YKStore shared] isBookmarked:_selected.url];
}

- (void)toggleBookmark {
    if (!_selected || _selected.ntp || ![_selected.url length])
        return;
    YKStore *store = [YKStore shared];
    if ([store isBookmarked:_selected.url]) {
        [store removeURL:_selected.url from:YKPagesBookmarks];
        [self showNotice:YKText(@"Bookmark removed")];
    } else if ([store saveURL:_selected.url title:_selected.title inList:YKPagesBookmarks]) {
        [self showNotice:YKText(@"Bookmark added")];
    } else {
        [self showNotice:YKText(@"The bookmark could not be saved")];
    }
    [self updateStrip];
}

- (BOOL)isDesktopSite {
    NSString *host = [self currentHost];
    if (!host)
        return [[YKStore shared] desktopByDefault];
    return [[YKStore shared] desktopForHost:host];
}

- (void)toggleDesktopSite {
    YKStore *store = [YKStore shared];
    NSString *host = [self currentHost];
    if (!host) {
        store.desktopByDefault = !store.desktopByDefault;
        [self showNotice:store.desktopByDefault
            ? YKText(@"Desktop sites by default")
            : YKText(@"Phone sites by default")];
        return;
    }
    BOOL next = ![store desktopForHost:host];
    [store setDesktop:next forHost:host];
    if (_selected.shell)
        _selected.shell->Reload();
    [self showNotice:next ? YKText(@"Desktop site")
                          : YKText(@"Phone site")];
}

- (BOOL)isAdBlockOn {
    NSString *host = [self currentHost];
    if (!host)
        return [[YKStore shared] adBlock];
    return [[YKStore shared] adBlockForHost:host];
}

- (void)toggleAdBlockForSite {
    YKStore *store = [YKStore shared];
    NSString *host = [self currentHost];
    if (!host) {
        store.adBlock = !store.adBlock;
        [self applyAdBlockSettings];
        return;
    }
    BOOL on = [store adBlockForHost:host];
    if (!on)
        store.adBlock = YES;
    [store setAdBlock:!on forHost:host];
    [self applyAdBlockSettings];
    [self showNotice:!on ? YKText(@"Ads blocked on this site")
                         : YKText(@"Ads allowed on this site")];
    if (_selected.shell)
        _selected.shell->Reload();
}

- (void)applyAdBlockSettings {
    YKStore *store = [YKStore shared];
    std::set<std::string> allowed;
    for (NSString *host in [store adBlockExceptions]) {
        if ([host length])
            allowed.insert(SysNSStringToUTF8(host));
    }
    yoko::SetFilterPolicy(store.adBlock, std::move(allowed));
}

- (void)applyToolbarSettings {
    BOOL hide = [YKStore shared].hideToolbarOnScroll;
    _dragging = NO;
    if (!hide)
        _toolbarHidden = NO;
    UIView *page = ViewForShell(_selected.shell);
    if ([page isKindOfClass:[UIScrollView class]])
        ((UIScrollView *)page).delegate = hide ? self : nil;
    if ([self isViewLoaded])
        [self layoutInterface];
}

- (void)applySiteSettings {
    for (YKTab *tab in _tabs) {
        if (tab.shell && tab.shell->web_contents())
            tab.shell->web_contents()->OnWebPreferencesChanged();
    }
}

- (BOOL)debugOverlayEnabled {
    return _debugOverlay != nil;
}

- (void)setDebugOverlayEnabled:(BOOL)enabled {
    if (enabled == self.debugOverlayEnabled)
        return;
    if (enabled) {
        _debugOverlay = [[YKDebugOverlay alloc] initWithFrame:CGRectZero];
        [self.view addSubview:_debugOverlay];
        [self.view setNeedsLayout];
    } else {
        [_debugOverlay removeFromSuperview];
        [_debugOverlay release];
        _debugOverlay = nil;
    }
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:@"YKDebugOverlay"];
}

- (void)applyPageZoom {
    content::BrowserContext *context = [self browserContext];
    if (!context)
        return;
    content::HostZoomMap::GetDefaultForBrowserContext(context)
        ->SetDefaultZoomLevel(blink::ZoomFactorToZoomLevel(
            [YKStore shared].pageZoom / 100.0));
}

- (void)setFullscreen:(BOOL)fullscreen forShell:(content::Shell *)shell {
    YKTab *tab = [self tabForShell:shell];
    if (!tab)
        return;
    tab.fullscreen = fullscreen;
    if (tab == _selected) {
        [self hideFindBarNow];
        [self applyFullscreen];
    }
}

- (void)applyFullscreen {
    BOOL next = _selected && _selected.fullscreen;
    if (next == _fullscreen) {
        [self layoutInterface];
        return;
    }
    _fullscreen = next;
    if (_fullscreen) {
        if (_editing)
            [self endAddressEditing];
        _toolbarHidden = NO;
    } else {
        _toolbarHidden = NO;
    }
    [self applyStatusBar];
    [self layoutInterface];
}

- (void)showMatch:(int)active of:(int)matches request:(int)request forShell:(content::Shell *)shell {
    if (!_finding || request != _findRequest || !_selected || _selected.shell != shell)
        return;
    _findLabel.text = [NSString stringWithFormat:@"%d/%d", active, matches];
}

#pragma mark - address field and search suggestions

- (void)enterAddressEditing {
    if (!_selected || _fullscreen)
        return;
    [self beginAddressEditing];
    if (_editing && !_selected.ntp)
        [_addressField selectAll:nil];
}

- (void)beginAddressEditing {
    if (_editing)
        return;
    // reordering siblings during every iOS 6 keyboard layout schedules another layout
    [self.view bringSubviewToFront:_suggestionBackdrop];
    [self.view bringSubviewToFront:_suggestions];
    [self.view bringSubviewToFront:_toolbar];
    _editing = YES;
    _toolbarHidden = NO;
    [self hideFindBarNow];
    _addressField.text = (_selected && !_selected.ntp) ? _selected.url : @"";
    _addressField.placeholder = YKText(@"Search or enter address");
    [self updateAddress];
    [self reloadSuggestions];
    // iOS 6 can refuse focus while a form sheet still owns the keyboard
    if (!_addressField.isFirstResponder && ![_addressField becomeFirstResponder])
        [self endAddressEditing];
}

- (void)endAddressEditing {
    if (!_editing)
        return;
    _editing = NO;
    _suggestions.hidden = YES;
    [_addressField resignFirstResponder];
    [self refreshChrome];
    [self layoutInterface];
}

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    if (textField != _addressField)
        return;
    if (!_editing)
        [self beginAddressEditing];
    [textField selectAll:nil];
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    if (textField != _addressField)
        return;
    if (_editing && !_keepSuggestions) {
        _editing = NO;
        _suggestions.hidden = YES;
        [self updateAddress];
        [self layoutInterface];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField != _addressField)
        return YES;
    [self addressReturn];
    return NO;
}

- (void)addressChanged {
    if (_editing)
        [self reloadSuggestions];
}

- (void)addressReturn {
    NSString *text = _addressField.text;
    if (![Trim(text) length])
        return;
    [self endAddressEditing];
    [self navigateToText:text];
}

- (void)cancelAddress {
    [self endAddressEditing];
    [self refreshChrome];
}

- (void)reloadSuggestions {
    NSString *text = Trim(_addressField.text);
    [_suggestionText release];
    _suggestionText = [text copy];
    [_suggestionPages release];
    _suggestionPages = nil;
    NSUInteger request = ++_suggestionRequest;
    [_suggestionQueue cancelAllOperations];
    [_suggestions reloadData];
    [_suggestions setContentOffset:CGPointZero animated:NO];
    [self layoutInterface];
    if (_selected.withoutHistory)
        return;

    // a history scan can hold the store lock while UIKit presents the keyboard
    if (!_suggestionQueue) {
        _suggestionQueue = [[NSOperationQueue alloc] init];
        _suggestionQueue.maxConcurrentOperationCount = 1;
    }
    NSString *query = _suggestionText;
    YKStore *store = [YKStore shared];
    NSBlockOperation *operation = [[[NSBlockOperation alloc] init] autorelease];
    __unsafe_unretained NSBlockOperation *running = operation;
    [operation addExecutionBlock:^{
        @autoreleasepool {
            NSArray *pages = query.length ? [store suggestionsForQuery:query limit:16 operation:running]
                                          : [store latestVisits:32];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (request != _suggestionRequest || !_editing || _selected.withoutHistory)
                    return;
                _suggestionPages = [pages retain];
                [_suggestions reloadData];
                [self layoutInterface];
            });
        }
    }];
    [_suggestionQueue addOperation:operation];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)section;
    NSInteger primary = [Trim(_suggestionText) length] ? 1 : 0;
    return primary + (NSInteger)[_suggestionPages count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    YKSuggestionCell *cell = (YKSuggestionCell *)[tableView dequeueReusableCellWithIdentifier:@"YKSuggestion"];
    if (!cell) {
        cell = [[[YKSuggestionCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:@"YKSuggestion"] autorelease];
        [cell.refine addTarget:self action:@selector(refineSuggestion:) forControlEvents:UIControlEventTouchUpInside];
    }
    NSInteger index = indexPath.row - (_suggestionText.length ? 1 : 0);
    cell.refine.tag = index;
    if (index < 0) {
        BOOL address = AddressForText(Trim(_suggestionText)).is_valid();
        NSString *format = address ? YKText(@"Open %@") : YKText(@"Search for %@");
        [cell configure:[NSString stringWithFormat:format, _suggestionText] detail:nil primary:YES theme:_theme];
    } else {
        YKPage *page = [_suggestionPages objectAtIndex:index];
        NSString *query = [YKStore queryForSearchURL:page.url];
        [cell configure:query.length ? query : page.displayTitle
                 detail:query.length || !page.title.length ? nil : DisplayURL(page.url)
                primary:NO theme:_theme];
    }
    return cell;
}

- (void)refineSuggestion:(UIButton *)button {
    if (!_editing || button.tag < 0 || (NSUInteger)button.tag >= _suggestionPages.count)
        return;
    YKPage *page = [_suggestionPages objectAtIndex:button.tag];
    NSString *query = [YKStore queryForSearchURL:page.url];
    [_addressField becomeFirstResponder];
    _addressField.text = query.length ? query : page.url;
    UITextPosition *end = _addressField.endOfDocument;
    _addressField.selectedTextRange = [_addressField textRangeFromPosition:end toPosition:end];
    [self reloadSuggestions];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger primary = [Trim(_suggestionText) length] ? 1 : 0;
    NSInteger row = [indexPath row];
    if (row < primary) {
        NSString *text = [_suggestionText copy];
        [self endAddressEditing];
        [self navigateToText:text];
        [text release];
        return;
    }
    YKPage *page = [_suggestionPages objectAtIndex:(NSUInteger)(row - primary)];
    NSString *url = [[page.url copy] autorelease];
    [self endAddressEditing];
    [self navigateToText:url];
}

#pragma mark - find in page

- (void)showFindBar {
    if (!_selected || _selected.ntp || !_selected.shell) {
        [self showNotice:YKText(@"There is no page to search")];
        return;
    }
    if (_fullscreen)
        return;
    if (!_findBar) {
        _findBar = [[UIView alloc] initWithFrame:CGRectZero];
        _findBar.layer.cornerRadius = 22;
        _findBar.layer.borderWidth = 0.5;
        _findBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        _findField = [[UITextField alloc] initWithFrame:CGRectZero];
        _findField.borderStyle = UITextBorderStyleNone;
        _findField.layer.cornerRadius = 15;
        _findField.font = BodyFont(15);
        _findField.textAlignment = NSTextAlignmentCenter;
        _findField.placeholder = YKText(@"Find in page");
        _findField.autocorrectionType = UITextAutocorrectionTypeNo;
        _findField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _findField.returnKeyType = UIReturnKeySearch;
        _findField.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
        [_findField addTarget:self
                       action:@selector(findTextChanged)
             forControlEvents:UIControlEventEditingChanged];
        [_findField addTarget:self
                       action:@selector(findNextTapped)
             forControlEvents:UIControlEventEditingDidEndOnExit];
        [_findBar addSubview:_findField];
        _findLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _findLabel.font = BodyFont(12);
        _findLabel.textAlignment = NSTextAlignmentCenter;
        [_findBar addSubview:_findLabel];
        _findPrevious = [IconButton(@"arrow-up", _theme.text, self, @selector(findPreviousTapped)) retain];
        _findNext = [IconButton(@"arrow-down", _theme.text, self, @selector(findNextTapped)) retain];
        [_findBar addSubview:_findPrevious];
        [_findBar addSubview:_findNext];
        UIButton *close = [IconButton(@"close", _theme.text, self, @selector(findCloseTapped)) retain];
        close.tag = 7;
        [_findBar addSubview:close];
        [close release];
        [_findField release];
        [_findLabel release];
        [_findPrevious release];
        [_findNext release];
        [self.view insertSubview:_findBar belowSubview:_toolbar];
        [_findBar release];
    }
    _findPrevious.accessibilityLabel = YKText(@"Previous match");
    _findNext.accessibilityLabel = YKText(@"Next match");
    [_findBar viewWithTag:7].accessibilityLabel = YKText(@"Close");
    _finding = YES;
    _findLabel.text = @"";
    [self applyThemeToFindBar];
    [self layoutInterface];
    YKEnter(_findBar, -12);
    [_findField becomeFirstResponder];
}

- (void)findTextChanged {
    [self performFindForward:YES newSession:YES];
}

- (void)findPreviousTapped {
    [self performFindForward:NO newSession:NO];
}

- (void)findNextTapped {
    [self performFindForward:YES newSession:NO];
}

- (void)findCloseTapped {
    [self hideFindBarNow];
}

- (void)performFindForward:(BOOL)forward newSession:(BOOL)newSession {
    if (!_finding || !_selected || !_selected.shell)
        return;
    content::WebContents *contents = _selected.shell->web_contents();
    if (!contents)
        return;
    const int request = ++_findRequest;
    NSString *text = _findField.text;
    if (![text length]) {
        contents->StopFinding(content::STOP_FIND_ACTION_CLEAR_SELECTION);
        _findLabel.text = @"";
        return;
    }
    auto options = blink::mojom::FindOptions::New();
    options->forward = forward;
    options->new_session = newSession;
    options->find_match = true;
    contents->Find(request, SysNSStringToUTF16(text), std::move(options),
                   false);
}

- (void)hideFindBarNow {
    if (!_findBar)
        return;
    _finding = NO;
    ++_findRequest;
    if (_selected && _selected.shell)
        _selected.shell->web_contents()->StopFinding(
            content::STOP_FIND_ACTION_CLEAR_SELECTION);
    if ([_findField isFirstResponder])
        [_findField resignFirstResponder];
    _findLabel.text = @"";
    _findBar.hidden = YES;
}

#pragma mark - keyboard

- (void)keyboardWillShow:(NSNotification *)notification {
    NSDictionary *info = [notification userInfo];
    CGRect frame = [[info objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
    frame = [self.view convertRect:frame fromView:nil];
    _keyboardTop = CGRectGetMinY(frame);
    _keyboardVisible = YES;
    NSTimeInterval duration = [[info objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve =
        (UIViewAnimationCurve)[[info objectForKey:UIKeyboardAnimationCurveUserInfoKey] integerValue];
    [UIView animateWithDuration:duration
                          delay:0
                        options:(UIViewAnimationOptions)(curve << 16)
                     animations:^{
                         [self layoutInterface];
                     }
                     completion:nil];
}

- (void)keyboardWillHide:(NSNotification *)notification {
    NSDictionary *info = [notification userInfo];
    _keyboardTop = self.view.bounds.size.height;
    _keyboardVisible = NO;
    NSTimeInterval duration = [[info objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve =
        (UIViewAnimationCurve)[[info objectForKey:UIKeyboardAnimationCurveUserInfoKey] integerValue];
    [UIView animateWithDuration:duration
                          delay:0
                        options:(UIViewAnimationOptions)(curve << 16)
                     animations:^{
                         [self layoutInterface];
                     }
                     completion:nil];
}

#pragma mark - persistence, background and memory

- (void)tabsChanged {
    [self updateTabCount];
    if (_grid && _grid.superview)
        [_grid reload];
    [self saveTabsSoon];
}

- (void)saveTabsSoon {
    if (!_restored || _savePending)
        return;
    _savePending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
                       if (_savePending)
                           [self saveTabsImmediately:NO];
                   });
}

- (void)saveTabsImmediately:(BOOL)immediate {
    _savePending = NO;
    if (!_restored)
        return;
    NSMutableArray *entries = [NSMutableArray arrayWithCapacity:[_tabs count]];
    NSUInteger selected = 0;
    NSTimeInterval latest = 0;
    for (NSUInteger index = 0; index < [_tabs count]; ++index) {
        YKTab *tab = [_tabs objectAtIndex:index];
        if (tab.withoutHistory)
            continue;
        if (tab == _selected || (_selected.withoutHistory && tab.lastShown > latest)) {
            selected = [entries count];
            latest = tab.lastShown;
        }
        [entries addObject:@{
            @"group": @(tab.groupID),
            @"preview": tab.previewData ?: [NSData data],
            @"url": tab.ntp ? @"" : (tab.url ? tab.url : @""),
            @"title": tab.title ? tab.title : @"",
        }];
    }
    YKStore *store = [YKStore shared];
    void (^failure)(void) = ^{
        LOG(WARNING) << "yoko: tabs could not be saved";
        if (!_saveFailureShown) {
            _saveFailureShown = YES;
            [self showNotice:YKText(@"The tabs could not be saved")];
        }
    };
    if (immediate) {
        [store flushWrites];
        if (![store saveTabs:entries selected:(NSInteger)selected])
            failure();
    } else {
        [store enqueueTabs:entries selected:(NSInteger)selected onFailure:failure];
    }
}

- (void)restoreTabs {
    if (_restored)
        return;
    YKStore *store = [YKStore shared];
    NSInteger selected = 0;
    NSArray *saved = [store savedTabsWithSelection:&selected];
    [_tabs removeAllObjects];
    for (NSDictionary *entry in saved) {
        YKTab *tab = [[[YKTab alloc] init] autorelease];
        NSString *url = [entry objectForKey:@"url"];
        NSString *title = [entry objectForKey:@"title"];
        tab.groupID = [[entry objectForKey:@"group"] unsignedIntegerValue];
        tab.url = url ? url : @"";
        tab.title = title ? title : @"";
        tab.ntp = ![tab.url length];
        tab.previewData = [entry objectForKey:@"preview"];
        [_tabs addObject:tab];
    }
    if ([_tabs count] == 0) {
        YKTab *tab = [[[YKTab alloc] init] autorelease];
        tab.ntp = YES;
        [_tabs addObject:tab];
        selected = 0;
    }
    if (selected < 0 || selected >= (NSInteger)[_tabs count])
        selected = [_tabs count] - 1;
    YKTab *target = [_tabs objectAtIndex:(NSUInteger)selected];
    if (_previousRunInterrupted && !target.ntp) {
        YKTab *fresh = [[[YKTab alloc] init] autorelease];
        fresh.ntp = YES;
        [_tabs addObject:fresh];
        target = fresh;
    }
    _downloads = [[YKDownloads alloc] initWithBrowser:self context:[self browserContext]];
    _restored = YES;
    [self selectTab:target];
    UIView *launch = [splash autorelease];
    splash = nil;
    BOOL reduced = YKReducedMotion();
    NSTimeInterval remaining = launchStart + kLaunchDuration - CACurrentMediaTime();
    launch.userInteractionEnabled = NO;
    [UIView animateWithDuration:reduced ? 0 : 0.28 delay:reduced ? 0 : MAX(0.0, remaining)
                       options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction animations:^{
        launch.alpha = 0;
    } completion:^(BOOL finished) {
        [launch removeFromSuperview];
        [self applyStatusBar];
    }];
    if (_pendingOpenURL.is_valid()) {
        GURL requested = std::exchange(_pendingOpenURL, GURL());
        [self openURL:requested destination:_pendingDestination];
    }
    if (_pendingCommand) {
        NSString *command = [_pendingCommand autorelease];
        _pendingCommand = nil;
        [self performCommand:command];
    }
    if (_signIn)
        [self confirmSignIn];
    else
        [_update check:[self browserContext] manual:NO];
}

- (void)didEnterBackground {
    _backgrounded = YES;
    [self endAddressEditing];
    ++_suggestionRequest;
    [_suggestionQueue cancelAllOperations];
    _memoryTimer.Stop();
    if ((_selected.withoutHistory || _grid.superview) && !_privacyCover) {
        _privacyCover = [[[UIView alloc] initWithFrame:_window.bounds] autorelease];
        _privacyCover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _privacyCover.backgroundColor = _theme.background;
        [_window addSubview:_privacyCover];
    }
    [[YKStore shared] markRunStable];
    if (_restored)
        [self saveTabsImmediately:YES];
    if (_selected.shell && !_selected.ntp)
        _selected.shell->web_contents()->WasHidden();
    [self releaseTabPreviews];
#if defined(__arm64__)
    if (!_selected.withoutHistory && _poolPressure == YK_POOL_NORMAL &&
        yk_keep_recent_page([NSProcessInfo processInfo].physicalMemory,
                            partition_alloc::internal::PartitionAddressSpace::CorePoolSize() >> 20,
                            LargestPoolRunMB())) {
        YKTab *recent = nil;
        for (YKTab *tab in _tabs) {
            if (tab == _selected || !tab.shell || tab.ntp || tab.withoutHistory || tab.loading ||
                !tab.shell->web_contents() || tab.shell->web_contents()->IsCurrentlyAudible())
                continue;
            if (!recent || tab.lastShown > recent.lastShown)
                recent = tab;
        }
        if (recent) {
            [self discardBackgroundTabsExcept:recent];
            return;
        }
    }
#endif
    [self discardBackgroundTabs];
}

- (void)didBecomeActive {
    [self applyStatusBar];
    if (!_backgrounded)
        return;
    _backgrounded = NO;
    [_privacyCover removeFromSuperview];
    _privacyCover = nil;
    if (_selected && _selected.shell && !_selected.ntp) {
        [self showSelected];
    }
    [self refreshChrome];
}

- (BOOL)isAudible {
    for (YKTab *tab in _tabs) {
        content::WebContents *contents = tab.shell ? tab.shell->web_contents() : nullptr;
        if (contents && contents->IsCurrentlyAudible())
            return YES;
    }
    return NO;
}

- (void)discardBackgroundTabs {
    [self discardBackgroundTabsExcept:nil];
}

- (void)discardBackgroundTabsExcept:(YKTab *)recent {
    for (YKTab *tab in [[_tabs copy] autorelease]) {
        if (tab != _selected && tab != recent && tab.shell) {
            tab.fullscreen = NO;
            [self closePageOf:tab];
        }
    }
}

- (void)discardIfNeeded {
    unsigned long long memory =
        (unsigned long long)[[NSProcessInfo processInfo] physicalMemory];
    NSUInteger limit = memory <= 384ull * 1024 * 1024 ? 1
        : (memory <= 768ull * 1024 * 1024 ? 2 : 3);
    NSUInteger live = 0;
    for (YKTab *tab in _tabs) {
        if (tab.shell)
            ++live;
    }
    while (live > limit) {
        YKTab *oldest = nil;
        for (YKTab *tab in _tabs) {
            if (tab == _selected || !tab.shell)
                continue;
            if (!oldest || tab.lastShown < oldest.lastShown)
                oldest = tab;
        }
        if (!oldest)
            break;
        oldest.fullscreen = NO;
        [self closePageOf:oldest];
        --live;
    }
    if (live != 0)
        [self saveTabsSoon];
}

- (void)checkForUpdates {
    [_update check:[self browserContext] manual:YES];
}

- (BOOL)beginSignIn:(YKSignIn *)request {
    if (_signIn || !request || self.presentedViewController)
        return NO;
    _signIn = [request retain];
    if (_restored)
        [self confirmSignIn];
    return YES;
}

- (void)confirmSignIn {
    YKSignIn *request = _signIn;
    [self endAddressEditing];
    [YKPopup showIn:self.view theme:_theme title:YKText(@"Sign in") message:request.prompt
        actions:@[YKText(@"Sign in")] selected:0 destructive:NO completion:^(NSInteger choice) {
            if (_signIn != request)
                return;
            if (choice != 0 || _tabs.count >= 64) {
                [self cancelSignInForTab:nil];
                return;
            }
            [self newTabWithoutHistory:YES];
            YKTab *login = _selected;
            if (![request watchIn:[self browserContext] changed:^{
                if (login == _selected && login.shell && login.shell->web_contents())
                    [self signInCommit:login.shell->web_contents()->GetLastCommittedURL() tab:login];
            }]) {
                [self cancelSignInForTab:nil];
                [self closeTab:login];
                return;
            }
            request.tab = login;
            [self loadURL:GURL(SysNSStringToUTF8(request.address))];
            if (!_selected.shell)
                [self closeTab:_selected];
        }];
}

- (void)cancelSignInForTab:(YKTab *)tab {
    if (!_signIn || _signIn.tab != tab)
        return;
    NSURL *reply = [_signIn cancellation];
    [_signIn release];
    _signIn = nil;
    dispatch_async(dispatch_get_main_queue(), ^{ YKReturnSignIn(reply); });
}

- (void)signInNavigation:(const GURL &)url tab:(YKTab *)tab {
    if (_signIn.tab != tab || tab != _selected)
        return;
    [self finishSignIn:[_signIn replyForNavigation:url] tab:tab];
}

- (void)signInCommit:(const GURL &)url tab:(YKTab *)tab {
    if (_signIn.tab == tab && tab == _selected)
        [self finishSignIn:[_signIn replyForCommit:url] tab:tab];
}

- (void)finishSignIn:(NSURL *)reply tab:(YKTab *)tab {
    if (!reply)
        return;
    YKSignIn *request = _signIn;
    // Chromium still owns the navigation handle during the observer call
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_signIn != request)
            return;
        [_signIn release];
        _signIn = nil;
        [self closeTab:tab];
        YKReturnSignIn(reply);
    });
}

#pragma mark - external URLs, presentation and notices

- (void)showNotice:(NSString *)text {
    if (![text length])
        return;
    [_notice.layer removeAllAnimations];
    _notice.text = text;
    _notice.alpha = 1;
    [self layoutInterface];
    [self.view bringSubviewToFront:_notice];
    int serial = ++_noticeSerial;
    YKEnter(_notice, 12);
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, text);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
                       if (serial != _noticeSerial)
                           return;
                       [UIView animateWithDuration:YKReducedMotion() ? 0 : 0.2
                                        animations:^{
                                            _notice.alpha = 0;
                                        }];
                   });
}

- (void)dismissOverlays {
    for (UIView *view in [[self.view.subviews copy] autorelease]) {
        if ([view isKindOfClass:[YKMenu class]])
            [view removeFromSuperview];
    }
    [self hideTabSwitcher];
    [self hideFindBarNow];
    if (_editing)
        [self endAddressEditing];
}

- (void)presentScreen:(UIViewController *)root {
    if (!root)
        return;
    UINavigationController *controller = YKInNavigation(root, _theme);
    if (!controller)
        return;
    [self hideTabSwitcher];
    for (UIView *view in [[self.view.subviews copy] autorelease]) {
        if ([view isKindOfClass:[YKMenu class]])
            [view removeFromSuperview];
    }
    if (_editing)
        [self endAddressEditing];
    if (_fullscreen && _selected && _selected.shell &&
        _selected.shell->web_contents()) {
        _selected.fullscreen = NO;
        _selected.shell->web_contents()->ExitFullscreen(true);
        [self applyFullscreen];
    }
    controller.modalPresentationStyle =
        UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad
            ? UIModalPresentationFormSheet
            : UIModalPresentationFullScreen;
    void (^present)(void) = ^{
        BOOL custom = [root isKindOfClass:[YKScreenController class]] && ((YKScreenController *)root).settingsMotion;
        // a transition on the window also snapshots the rotated page behind the sheet
        if (_theme.isClassic || controller.modalPresentationStyle == UIModalPresentationFormSheet) {
            [self presentViewController:controller animated:!YKReducedMotion() completion:nil];
            return;
        }
        if (custom)
            YKSettingsTransition(self.view.window, YES, NO);
        [self presentViewController:controller animated:NO completion:^{
            if (!custom)
                YKEnter(controller.view, 32);
        }];
    };
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:NO completion:present];
    } else {
        present();
    }
}

- (void)openRecentTab:(NSString *)url {
    if (![url length])
        return;
    [[YKStore shared] removeURL:url from:YKPagesRecent];
    [self openInNewTabAndSelect:url];
}

#pragma mark - orientation, toolbar and scroll

- (void)turnInterfaceTo:(UIInterfaceOrientation)orientation {
    UIDevice *device = [UIDevice currentDevice];
    if (![device respondsToSelector:NSSelectorFromString(@"setOrientation:")])
        return;
    [device setValue:[NSNumber numberWithInteger:orientation]
              forKey:@"orientation"];
    [UIViewController attemptRotationToDeviceOrientation];
}

- (void)lockOrientations:(NSUInteger)orientations
                forShell:(content::Shell *)shell {
    NSUInteger possible =
        UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad
            ? UIInterfaceOrientationMaskAll
            : UIInterfaceOrientationMaskAllButUpsideDown;
    orientations &= possible;
    if (orientations) {
        if (!_selected || _selected.shell != shell)
            return;
        if (!_orientationMask) {
            _orientationBeforeLock =
                [UIApplication sharedApplication].statusBarOrientation;
            _turnedForLock = NO;
        }
        _orientationMask = orientations;
        _lockedShell = shell;
        UIInterfaceOrientation now =
            [UIApplication sharedApplication].statusBarOrientation;
        if (orientations & (1u << now))
            return;
        UIInterfaceOrientation target = UIInterfaceOrientationPortrait;
        const UIInterfaceOrientation candidates[] = {
            UIInterfaceOrientationLandscapeRight,
            UIInterfaceOrientationLandscapeLeft,
            UIInterfaceOrientationPortrait,
            UIInterfaceOrientationPortraitUpsideDown,
        };
        for (size_t index = 0; index < 4; ++index) {
            if (orientations & (1u << candidates[index])) {
                target = candidates[index];
                break;
            }
        }
        _turnedForLock = YES;
        if ([self respondsToSelector:
                NSSelectorFromString(@"setNeedsUpdateOfSupportedInterfaceOrientations")])
            [self performSelector:
                NSSelectorFromString(@"setNeedsUpdateOfSupportedInterfaceOrientations")];
        [self turnInterfaceTo:target];
        return;
    }
    if (!_orientationMask || (shell && _lockedShell != shell))
        return;
    _orientationMask = 0;
    _lockedShell = nullptr;
    if (_turnedForLock) {
        _turnedForLock = NO;
        [self turnInterfaceTo:_orientationBeforeLock];
    } else {
        [UIViewController attemptRotationToDeviceOrientation];
    }
}

- (void)setToolbarHidden:(BOOL)hidden animated:(BOOL)animated {
    if (hidden && (_fullscreen || _editing ||
                   ![[YKStore shared] hideToolbarOnScroll]))
        return;
    if (hidden == _toolbarHidden)
        return;
    _toolbarHidden = hidden;
    if (animated) {
        [UIView animateWithDuration:0.20 delay:0
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction |
                                    UIViewAnimationOptionCurveEaseOut
                         animations:^{ [self layoutInterface]; }
                         completion:nil];
    } else {
        [self layoutInterface];
    }
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if (scrollView == _suggestions) {
        _keepSuggestions = YES;
        [_addressField resignFirstResponder];
        _keepSuggestions = NO;
        return;
    }
    _dragging = scrollView != _home && scrollView.superview == _content;
    _lastScrollY = scrollView.contentOffset.y;
    _scrollTravel = 0;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView == _home) {
        [self updateHomeToolbar];
        return;
    }
    if (_wide || !_dragging || _editing || _fullscreen || scrollView.superview != _content)
        return;
    CGFloat y = scrollView.contentOffset.y;
    CGFloat delta = y - _lastScrollY;
    if (!delta && y > 0)
        return;
    _lastScrollY = y;
    BOOL hidden = yk_toolbar_hidden(_toolbarHidden, y, delta, &_scrollTravel);
    if (hidden != _toolbarHidden)
        [self setToolbarHidden:hidden animated:YES];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    _dragging = NO;
    _scrollTravel = 0;
    _lastScrollY = scrollView.contentOffset.y;
}

#pragma mark - menus, tab grid and sharing

- (void)showCommandMenu {
    if (_editing)
        [self endAddressEditing];
    [self hideFindBarNow];
    [YKMenu showInView:self.view anchor:_menuButton browser:self grid:nil];
}

- (void)menuTapped:(id)sender {
    (void)sender;
    [self showCommandMenu];
}

- (void)finishPreview:(NSUInteger)request image:(UIImage *)image {
    YKTab *target = nil;
    NSUInteger count = 0;
    YKTab *oldest = nil;
    for (YKTab *tab in _tabs) {
        if (tab.previewRequest == request) {
            target = tab;
        } else if (tab.preview) {
            ++count;
            if (!oldest || tab.lastShown < oldest.lastShown)
                oldest = tab;
        }
    }
    if (!target)
        return;
    target.previewRequest = 0;
    if (!image) {
        LOG(INFO) << "yoko: no frame for tab preview";
        return;
    }
    if (count >= kPreviewLimit) {
        oldest.preview = nil;
        [_grid updatePreviewForTab:oldest];
    }
    LOG(INFO) << "yoko: tab preview " << image.size.width << "x" << image.size.height;
    target.preview = image;
    if (!target.withoutHistory && !target.ntp && !target.loading) {
        if (!_previewQueue) {
            _previewQueue = [[NSOperationQueue alloc] init];
            _previewQueue.maxConcurrentOperationCount = 1;
        }
        [_previewQueue addOperationWithBlock:^{
            @autoreleasepool {
                NSData *jpeg = UIImageJPEGRepresentation(image, 0.72);
                if (!jpeg.length || jpeg.length > YK_STORE_PREVIEW_MAX) {
                    LOG(WARNING) << "yoko: could not cache tab preview";
                    return;
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    // Navigation and privacy cleanup invalidate the source image.
                    if (target.preview != image || target.withoutHistory ||
                        target.ntp || target.loading || ![_tabs containsObject:target])
                        return;
                    target.previewData = jpeg;
                    [self saveTabsSoon];
                });
            }
        }];
    }
    [_grid updatePreviewForTab:target];
}

- (void)capturePreview {
#if defined(__arm64__)
    if (yk_pool_pressure(LargestPoolRunMB(), _poolPressure) != YK_POOL_NORMAL)
        return;
#else
    // CopyFromSurface needs a temporary full-resolution texture even for a thumbnail
    if (!yk_allow_preview(yoko::VirtualMemoryMB())) {
        [self checkAddressSpace];
        return;
    }
#endif
    if (_selected.ntp && !_backgrounded && !_home.hidden && _home.bounds.size.width > 0) {
        CGFloat scale = MIN(1, 320 / _home.bounds.size.width);
        CGSize size = CGSizeMake(_home.bounds.size.width * scale, MIN(400, _home.bounds.size.height * scale));
        if (size.height > 0) {
            UIGraphicsBeginImageContextWithOptions(size, YES, 1);
            CGContextRef context = UIGraphicsGetCurrentContext();
            if (context) {
                CGContextScaleCTM(context, scale, scale);
                [_home.layer renderInContext:context];
                _selected.previewRequest = ++_previewSerial;
                [self finishPreview:_selected.previewRequest image:UIGraphicsGetImageFromCurrentImageContext()];
            }
            UIGraphicsEndImageContext();
        }
        return;
    }
    if (!_selected.shell || _selected.ntp || _selected.previewRequest || _backgrounded)
        return;
    auto *view = _selected.shell->web_contents()->GetRenderWidgetHostView();
    if (!view)
        return;
    gfx::Rect bounds = view->GetViewBounds();
    if (bounds.IsEmpty())
        return;
    // crop before readback so a tall page never requires a full-size bitmap
    int height = std::min(bounds.height(), bounds.width() * 6 / 5);
    int width = std::min(bounds.width(), 240);
    gfx::Size size(width, std::max(1, height * width / bounds.width()));
    _selected.previewRequest = ++_previewSerial;
    view->CopyFromSurface(gfx::Rect(bounds.width(), height), size, base::Seconds(1),
        base::BindOnce([](NSUInteger request, const content::CopyFromSurfaceResult &result) {
            UIImage *image = nil;
            if (result.has_value()) {
                CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
                image = skia::SkBitmapToUIImageWithColorSpace(result->bitmap, 1, space);
                CGColorSpaceRelease(space);
            }
            [[YKBrowserController sharedController] finishPreview:request image:image];
        }, _previewSerial));
}

- (void)restoreTabPreviews {
#if defined(__arm64__)
    if (yk_pool_pressure(LargestPoolRunMB(), _poolPressure) != YK_POOL_NORMAL)
        return;
#else
    if (!yk_allow_preview(yoko::VirtualMemoryMB()))
        return;
#endif
    NSUInteger count = 0;
    for (YKTab *tab in _tabs)
        count += tab.preview != nil;
    for (YKTab *tab in _tabs) {
        if (count >= kPreviewLimit)
            break;
        if (!tab.previewData || tab.preview || tab.withoutHistory)
            continue;
        UIImage *image = [UIImage imageWithData:tab.previewData];
        if (image && image.size.width <= 240 && image.size.height <= 288) {
            tab.preview = image;
            ++count;
        } else {
            tab.previewData = nil;
        }
    }
}

- (void)showTabSwitcher {
    if (_editing)
        [self endAddressEditing];
    [self hideFindBarNow];
    BOOL entering = !_grid.superview;
    if (!_grid)
        _grid = [[YKTabGrid alloc] initWithBrowser:self];
    if (entering) {
        [self capturePreview];
        if (!_selected.withoutHistory)
            [self restoreTabPreviews];
        [_grid showWithoutHistory:_selected.withoutHistory];
        [self.view addSubview:_grid];
    }
    _grid.frame = self.view.bounds;
    [_grid reload];
    [self.view bringSubviewToFront:_grid];
    if (entering) {
        if (!_selected.ntp && _selected.shell)
            _selected.shell->web_contents()->WasHidden();
        [_grid animateFromPage];
        UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, nil);
    }
}

- (void)removeTabGrid {
    [_grid removeFromSuperview];
    [_grid autorelease];
    _grid = nil;
}

- (void)hideTabSwitcher {
    if (!_grid.superview)
        return;
    [self removeTabGrid];
    if (!_backgrounded && !_selected.ntp && _selected.shell)
        _selected.shell->web_contents()->WasShown();
}

- (void)shareFromView:(UIView *)anchor {
    YKTab *tab = _selected;
    if (!tab || tab.ntp || ![tab.url length]) {
        [self showNotice:YKText(@"There is no link to share")];
        return;
    }
    NSURL *url = [NSURL URLWithString:tab.url];
    if (!url) {
        [self showNotice:YKText(@"There is no link to share")];
        return;
    }
    Class activityClass = NSClassFromString(@"UIActivityViewController");
    if (!activityClass) {
        [[UIPasteboard generalPasteboard] setString:url.absoluteString];
        [self showNotice:YKText(@"Link copied")];
        return;
    }
    id object = [(id)activityClass alloc];
    UIViewController *activity =
        [object initWithActivityItems:@[url] applicationActivities:nil];
    if (!activity) {
        [[UIPasteboard generalPasteboard] setString:url.absoluteString];
        [self showNotice:YKText(@"Link copied")];
        return;
    }
    if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
        if ([activity respondsToSelector:@selector(popoverPresentationController)]) {
            UIView *source = anchor ? anchor : self.view;
            activity.popoverPresentationController.sourceView = source;
            activity.popoverPresentationController.sourceRect = source.bounds;
            [self presentViewController:activity animated:YES completion:nil];
        } else {
            [_sharePopover release];
            _sharePopover =
                [[UIPopoverController alloc] initWithContentViewController:activity];
            UIView *source = anchor ? anchor : self.view;
            [_sharePopover presentPopoverFromRect:source.bounds
                                           inView:source
                         permittedArrowDirections:UIPopoverArrowDirectionAny
                                         animated:YES];
        }
    } else {
        [self presentViewController:activity animated:YES completion:nil];
    }
    [activity release];
}

#pragma mark - commands and data removal

- (void)clearBrowsingDataHistory:(BOOL)history
                         siteData:(BOOL)siteData
                            cache:(BOOL)cache {
    YKStore *store = [YKStore shared];
    if (cache || siteData || history) {
        ++iconGeneration;
        [PendingIcons() removeAllObjects];
        [CheckedTouchIcons() removeAllObjects];
        [SiteIcons() removeAllObjects];
    }
    if (history || cache) {
        [self releaseTabPreviews];
        for (YKTab *tab in _tabs)
            tab.previewData = nil;
        [self saveTabsImmediately:YES];
    }
    if (history) {
        [store clearPagesIn:YKPagesHistory];
        [store clearPagesIn:YKPagesRecent];
    }
    if (siteData || cache) {
        content::BrowserContext *context = [self browserContext];
        if (context) {
            content::BrowsingDataRemover::DataType types = 0;
            if (siteData) {
                types |= content::BrowsingDataRemover::DATA_TYPE_ON_STORAGE_PARTITION &
                         ~content::BrowsingDataRemover::DATA_TYPE_CACHE;
            }
            if (cache)
                types |= content::BrowsingDataRemover::DATA_TYPE_CACHE;
            if (types) {
                context->GetBrowsingDataRemover()->Remove(
                    base::Time(), base::Time::Max(), types,
                    content::BrowsingDataRemover::ORIGIN_TYPE_UNPROTECTED_WEB);
            }
        } else {
            LOG(WARNING) << "yoko: no browser context for site data removal";
        }
    }
    [self showNotice:YKText(@"Browsing data cleared")];
    if (history && _selected)
        [_home reload];
}

- (void)performCommand:(NSString *)name {
    if (![name length])
        return;
    // UIKit can deliver a launch URL before the first display link callback
    if (!_restored) {
        [_pendingCommand release];
        _pendingCommand = [name copy];
        return;
    }
    if ([name isEqualToString:@"menu"]) {
        [self showCommandMenu];
    } else if ([name isEqualToString:@"group"]) {
        [self showTabSwitcher];
        [_grid beginGrouping];
    } else if ([name isEqualToString:@"tabs"]) {
        [self showTabSwitcher];
    } else if ([name isEqualToString:@"regular"]) {
        [self newTabWithoutHistory:NO];
    } else if ([name isEqualToString:@"nohistory"]) {
        [self newTabWithoutHistory:YES];
    } else if ([name isEqualToString:@"newtab"]) {
        [self newTab];
    } else if ([name isEqualToString:@"home"]) {
        [self goHome];
    } else if ([name isEqualToString:@"back"]) {
        [self goBack];
    } else if ([name isEqualToString:@"forward"]) {
        [self goForward];
    } else if ([name isEqualToString:@"reload"]) {
        if (_selected && _selected.shell && !_selected.ntp)
            _selected.shell->Reload();
    } else if ([name isEqualToString:@"stop"]) {
        if (_selected && _selected.shell && _selected.ntp == NO &&
            _selected.loading)
            _selected.shell->Stop();
    } else if ([name isEqualToString:@"downloads"]) {
        if (_downloads)
            [self presentScreen:[_downloads controller]];
        else
            [self showNotice:YKText(@"Could not read downloads")];
    } else if ([name isEqualToString:@"history"]) {
        [self presentScreen:YKPageList(self, YKPagesHistory)];
    } else if ([name isEqualToString:@"bookmarks"]) {
        [self presentScreen:YKPageList(self, YKPagesBookmarks)];
    } else if ([name isEqualToString:@"settings"]) {
        [self presentScreen:YKSettings(self)];
    } else if ([name isEqualToString:@"find"]) {
        [self showFindBar];
    } else if ([name isEqualToString:@"bookmark"]) {
        [self toggleBookmark];
    } else if ([name isEqualToString:@"desktop"]) {
        [self toggleDesktopSite];
    } else if ([name isEqualToString:@"adblock"]) {
        [self toggleAdBlockForSite];
    } else if ([name isEqualToString:@"address"]) {
        [self enterAddressEditing];
    } else if ([name isEqualToString:@"recent"]) {
        [self presentScreen:YKPageList(self, YKPagesRecent)];
    } else if ([name isEqualToString:@"cleardata"]) {
        [self presentScreen:YKClearBrowsingData(self)];
    } else if ([name isEqualToString:@"about"]) {
        [self presentScreen:YKAbout(self)];
    } else if ([name isEqualToString:@"log"]) {
        [self presentScreen:YKLog(self)];
    } else if ([name isEqualToString:@"share"]) {
        [self shareFromView:self.view];
    } else if ([name isEqualToString:@"close"]) {
        [self closeTab:_selected];
    } else if ([name isEqualToString:@"closeall"]) {
        [self closeTabsWithoutHistory:_selected.withoutHistory];
    } else if ([name isEqualToString:@"dismiss"]) {
        [self dismissOverlays];
        if (self.presentedViewController)
            [self dismissViewControllerAnimated:YES completion:nil];
        if (_fullscreen && _selected && _selected.shell &&
            _selected.shell->web_contents()) {
            _selected.fullscreen = NO;
            _selected.shell->web_contents()->ExitFullscreen(true);
            [self applyFullscreen];
        }
    }
}

@end
