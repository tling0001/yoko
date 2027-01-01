#import "yoko_ios/shell/yk_debug_overlay.h"

#import <QuartzCore/QuartzCore.h>
#include <mach/mach.h>

#include "base/command_line.h"
#include "yoko_ios/core/yk_performance.h"
#include "net/base/network_activity_monitor.h"
#import "yoko_ios/shell/yk_browser.h"
#import "yoko_ios/shell/yk_strings.h"
#include "yoko_ios/shell/yk_toolbar.h"

static NSString *YKCPUUsage(void) {
    thread_array_t threads = nullptr;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS)
        return @"?";
    double usage = 0;
    for (mach_msg_type_number_t i = 0; i < count; ++i) {
        thread_basic_info_data_t info = {};
        mach_msg_type_number_t size = THREAD_BASIC_INFO_COUNT;
        if (thread_info(threads[i], THREAD_BASIC_INFO, (thread_info_t)&info, &size) == KERN_SUCCESS &&
            !(info.flags & TH_FLAGS_IDLE))
            usage += info.cpu_usage * 100.0 / TH_USAGE_SCALE;
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(thread_t));
    return [NSString stringWithFormat:@"%.0f%%  %u threads", usage, count];
}

@implementation YKDebugOverlay {
    CADisplayLink *_link;
    UILabel *_stats;
    UILabel *_site;
    CFTimeInterval _start;
    NSUInteger _frames;
    CFTimeInterval _lastFrame;
    double _longest;
    uint64_t _received;
    CGRect _area;
    CGPoint _position;
    CGPoint _grab;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self)
        return nil;
    self.layer.cornerRadius = 14;
    self.backgroundColor = [UIColor colorWithWhite:0.035 alpha:0.86];
    self.clipsToBounds = YES;
    _stats = [[[UILabel alloc] initWithFrame:CGRectMake(10, 5, 218, 174)] autorelease];
    _site = [[[UILabel alloc] initWithFrame:CGRectMake(10, 179, 218, 16)] autorelease];
    for (UILabel *label in @[_stats, _site]) {
        label.font = [UIFont fontWithName:@"JetBrainsMono-Regular" size:11] ?: [UIFont fontWithName:@"Courier" size:11];
        label.backgroundColor = [UIColor clearColor];
        label.textColor = [UIColor whiteColor];
        [self addSubview:label];
    }
    _site.textColor = [UIColor colorWithRed:0.62 green:0.84 blue:1 alpha:1];
    _stats.numberOfLines = 10;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    _position = CGPointMake([defaults doubleForKey:@"YKDebugX"], [defaults doubleForKey:@"YKDebugY"]);
    [self addGestureRecognizer:[[[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                        action:@selector(drag:)] autorelease]];
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    // the run loop retains both the display link and its target
    [_link invalidate];
    _link = nil;
    yoko::measuring.store(self.window != nil, std::memory_order_relaxed);
    if (!self.window)
        return;
    yoko::collections.exchange(0, std::memory_order_relaxed);
    for (auto &value : yoko::micros)
        value.exchange(0, std::memory_order_relaxed);
    yoko::video_frames.exchange(0, std::memory_order_relaxed);
    yoko::video_drops.exchange(0, std::memory_order_relaxed);
    _start = CACurrentMediaTime();
    _lastFrame = 0;
    _received = net::activity_monitor::GetBytesReceived();
    _frames = 0;
    _longest = 0;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(frame:)];
    [_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

- (void)frame:(CADisplayLink *)link {
    CFTimeInterval now = link.timestamp;
    double elapsed = now - _start;
    if (_lastFrame)
        _longest = MAX(_longest, now - _lastFrame);
    _lastFrame = now;
    ++_frames;
    if (elapsed < 0.75)
        return;
    uint64_t bytes = net::activity_monitor::GetBytesReceived();
    double rate = bytes >= _received ? (bytes - _received) / elapsed / 1024 : 0;
    mach_task_basic_info_data_t info = {};
    mach_msg_type_number_t size = MACH_TASK_BASIC_INFO_COUNT;
    NSString *memory = @"?";
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &size) == KERN_SUCCESS)
        memory = [NSString stringWithFormat:@"%.1f MB  VM %.0f MB", info.resident_size / 1048576.0,
                  info.virtual_size / 1048576.0];
    const auto *command = base::CommandLine::ForCurrentProcess();
    unsigned jit = yoko::jit_state.load(std::memory_order_relaxed);
    unsigned gc = yoko::collections.exchange(0, std::memory_order_relaxed);
    unsigned video = yoko::video_frames.exchange(0, std::memory_order_relaxed);
    unsigned drops = yoko::video_drops.exchange(0, std::memory_order_relaxed);
    unsigned times[yoko::PhaseCount];
    for (unsigned i = 0; i < yoko::PhaseCount; ++i)
        times[i] = yoko::micros[i].exchange(0, std::memory_order_relaxed);
    YKBrowserController *browser = [YKBrowserController sharedController];
    YKTab *tab = browser.selectedTab;
    NSProcessInfo *process = [NSProcessInfo processInfo];
    NSString *load = tab.loading ? [NSString stringWithFormat:@"loading %.0f%%", tab.progress * 100] : @"idle";
    const char *mode = getenv("YOKO_JIT_MODE");
    _stats.text = [NSString stringWithFormat:
        @"iOS %@  %@  %lu cores\n"
         "UI FPS %3.0f  max gap %.0f ms\n"
         "CPU %@\n"
         "RSS %@\n"
         "RAM %.0f MB  tabs %lu\n"
         "RX  %.1f KB/s  %.1f MB total\n"
         "GPU %@  JIT %s\n"
         "SP%u ML%u TF%u RE%u\n"
         "GC %u/%.0f CSS %.0f LY %.0f ms\n"
         "Video %.0f/s drop %u  %@",
        [UIDevice currentDevice].systemVersion, sizeof(void *) == 8 ? @"arm64" : @"armv7",
        (unsigned long)process.processorCount, _frames / elapsed, _longest * 1000,
        YKCPUUsage(), memory, process.physicalMemory / 1048576.0, (unsigned long)browser.tabs.count,
        rate, bytes / 1048576.0, command->HasSwitch("disable-gpu") ? @"off" : @"auto",
        jit == 2 ? (mode ?: "on") : (jit == 1 ? "off" : "pending"),
        yoko::compiled[yoko::Baseline].load(std::memory_order_relaxed),
        yoko::compiled[yoko::Maglev].load(std::memory_order_relaxed),
        yoko::compiled[yoko::TurboFan].load(std::memory_order_relaxed),
        yoko::compiled[yoko::RegExp].load(std::memory_order_relaxed),
        gc, times[yoko::Collection] / 1000.0, times[yoko::Style] / 1000.0,
        times[yoko::Layout] / 1000.0, video / elapsed, drops, load];
    _longest = 0;
    _site.text = tab.ntp ? YKText(@"New tab") : [NSURL URLWithString:tab.url ?: @""].host;
    _frames = 0;
    _received = bytes;
    _start = now;
}

- (void)placeInBounds:(CGRect)bounds {
    _area = CGRectInset(bounds, 6, 6);
    CGFloat width = MIN(238, MAX(0, _area.size.width));
    CGFloat height = MIN(202, MAX(0, _area.size.height));
    self.frame = CGRectMake(_area.origin.x + round(yk_overlay_position(_position.x, _area.size.width - width)),
                            _area.origin.y + round(yk_overlay_position(_position.y, _area.size.height - height)),
                            width, height);
}

- (void)drag:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan)
        _grab = self.frame.origin;
    CGPoint delta = [pan translationInView:self.superview];
    CGFloat dx = MAX(1, _area.size.width - self.bounds.size.width);
    CGFloat dy = MAX(1, _area.size.height - self.bounds.size.height);
    _position.x = MIN(1, MAX(0, (_grab.x + delta.x - _area.origin.x) / dx));
    _position.y = MIN(1, MAX(0, (_grab.y + delta.y - _area.origin.y) / dy));
    [self placeInBounds:CGRectInset(_area, -6, -6)];
    if (pan.state == UIGestureRecognizerStateEnded) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setDouble:_position.x forKey:@"YKDebugX"];
        [defaults setDouble:_position.y forKey:@"YKDebugY"];
    }
}

@end
