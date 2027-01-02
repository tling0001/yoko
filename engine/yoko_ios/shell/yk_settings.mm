#import "yoko_ios/shell/yk_strings.h"
#include "yoko_ios/shell/yk_browser_parts.h"

#import <stdlib.h>
#import <string.h>

#import "yoko_ios/shell/yk_browser.h"
#import "yoko_ios/shell/yk_icons.h"
#import "yoko_ios/shell/yk_app_icon.h"
#import "yoko_ios/shell/yk_store.h"
#import "yoko_ios/shell/yk_theme.h"
#import "yoko_ios/shell/yk_ui_internal.h"

#import <QuartzCore/QuartzCore.h>

#include "yoko_ios/shell/yk_toolbar.h"

static void YKFlagStar(CGContextRef ctx, CGFloat x, CGFloat y, CGFloat radius, CGFloat angle) {
    for (int i = 0; i < 10; ++i) {
        CGFloat r = i % 2 ? radius * 0.382f : radius;
        CGFloat a = angle + (CGFloat)i * (CGFloat)M_PI / 5;
        CGPoint point = CGPointMake(x + cosf(a) * r, y + sinf(a) * r);
        if (i == 0)
            CGContextMoveToPoint(ctx, point.x, point.y);
        else
            CGContextAddLineToPoint(ctx, point.x, point.y);
    }
    CGContextClosePath(ctx);
    CGContextFillPath(ctx);
}

static UIImage *YKLanguageFlag(NSInteger index, YKTheme *theme) {
    if (!index)
        return YKIcon(@"language", theme.accent);
    CGRect bounds = CGRectMake(0, 0, 30, 20);
    UIGraphicsBeginImageContextWithOptions(bounds.size, NO, 0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) {
        UIGraphicsEndImageContext();
        return YKIcon(@"language", theme.accent);
    }
    [[UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:3] addClip];
    [[UIColor whiteColor] setFill];
    UIRectFill(bounds);
    if (index == 1) {
        [[UIColor colorWithRed:0 green:0.224 blue:0.651 alpha:1] setFill];
        UIRectFill(CGRectMake(0, 7, 30, 7));
        [[UIColor colorWithRed:0.835 green:0.169 blue:0.118 alpha:1] setFill];
        UIRectFill(CGRectMake(0, 13, 30, 7));
    } else if (index == 2) {
        [[UIColor colorWithRed:0.004 green:0.13 blue:0.41 alpha:1] setFill];
        UIRectFill(bounds);
        UIColor *red = [UIColor colorWithRed:0.784 green:0.063 blue:0.18 alpha:1];
        for (int pass = 0; pass < 2; ++pass) {
            [(pass ? red : [UIColor whiteColor]) setStroke];
            CGContextSetLineWidth(ctx, pass ? 2 : 4);
            CGContextMoveToPoint(ctx, 0, 0);
            CGContextAddLineToPoint(ctx, 30, 20);
            CGContextMoveToPoint(ctx, 30, 0);
            CGContextAddLineToPoint(ctx, 0, 20);
            CGContextStrokePath(ctx);
        }
        [[UIColor whiteColor] setFill];
        UIRectFill(CGRectMake(11, 0, 8, 20));
        UIRectFill(CGRectMake(0, 6, 30, 8));
        [red setFill];
        UIRectFill(CGRectMake(13, 0, 4, 20));
        UIRectFill(CGRectMake(0, 8, 30, 4));
    } else if (index == 3) {
        [[UIColor colorWithRed:0.737 green:0 blue:0.176 alpha:1] setFill];
        CGContextFillEllipseInRect(ctx, CGRectMake(9, 4, 12, 12));
    } else {
        [[UIColor colorWithRed:0.87 green:0.16 blue:0.063 alpha:1] setFill];
        UIRectFill(bounds);
        [[UIColor colorWithRed:1 green:0.87 blue:0 alpha:1] setFill];
        YKFlagStar(ctx, 5, 5, 3, -M_PI_2);
        for (CGPoint p : {CGPointMake(10, 2), CGPointMake(12, 4), CGPointMake(12, 7), CGPointMake(10, 9)})
            YKFlagStar(ctx, p.x, p.y, 1, atan2(5 - p.y, 5 - p.x));
    }
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}

@interface YKZoomSlider : UIControl
@property(nonatomic, assign) NSInteger percent;
@property(nonatomic, retain) UIColor *accent;
@end

@implementation YKZoomSlider

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self)
        return nil;
    self.backgroundColor = [UIColor clearColor];
    self.contentMode = UIViewContentModeRedraw;
    self.isAccessibilityElement = YES;
    // some iOS 5 runtimes lack the exported adjustable trait
    self.accessibilityTraits = (UIAccessibilityTraits)(1 << 12);
    return self;
}

- (void)dealloc {
    [_accent release];
    [super dealloc];
}

- (void)setPercent:(NSInteger)percent {
    _percent = MAX(50, MIN(200, percent));
    self.accessibilityValue = [NSString stringWithFormat:@"%ld%%", (long)_percent];
    [self setNeedsDisplay];
}

- (void)adjust:(NSInteger)value {
    NSInteger previous = _percent;
    self.percent = value;
    if (_percent != previous)
        [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)accessibilityIncrement { [self adjust:_percent + 5]; }
- (void)accessibilityDecrement { [self adjust:_percent - 5]; }

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    self.highlighted = YES;
    return [self continueTrackingWithTouch:touch withEvent:event];
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    [self adjust:yk_zoom_percent([touch locationInView:self].x, self.bounds.size.width)];
    return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    self.highlighted = NO;
    [self setNeedsDisplay];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event {
    self.highlighted = NO;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGFloat width = self.bounds.size.width;
    CGFloat x = round(4 + (width - 8) * (_percent - 50) / 150.0);
    CGFloat y = CGRectGetMidY(self.bounds);
    UIColor *accent = self.accent;
    [[accent colorWithAlphaComponent:0.2] setFill];
    if (x + 8 < width)
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x + 8, y - 7, width - x - 8, 14)
                                    cornerRadius:7] fill];
    [accent setFill];
    if (x > 8)
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, y - 7, x - 8, 14) cornerRadius:7] fill];
    if (width - x > 20)
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(width - 9, y - 2, 4, 4)] fill];
    CGFloat half = self.highlighted ? 1 : 2;
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(x - half, y - 18, 2 * half, 36)
                                cornerRadius:half] fill];
}

@end

@interface YKSettingCell : UITableViewCell
@property(nonatomic, assign) UIRectCorner corners;
@property(nonatomic, assign) BOOL classic;
@property(nonatomic, readonly) UILabel *heading;
@property(nonatomic, readonly) UILabel *detail;
@property(nonatomic, readonly) UIImageView *badge;
@end

@implementation YKSettingCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self)
        return nil;
    // grouped cells on iOS 6 restore white backgrounds behind the stock labels and image
    self.backgroundView = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
    self.selectedBackgroundView = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
    self.backgroundColor = [UIColor clearColor];
    self.contentView.backgroundColor = [UIColor clearColor];
    if ([identifier isEqualToString:@"YKZoom"] || [identifier isEqualToString:@"YKAppIcons"])
        return self;
    _heading = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    _detail = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    _badge = [[[UIImageView alloc] initWithFrame:CGRectZero] autorelease];
    for (UILabel *label in @[_heading, _detail]) {
        label.backgroundColor = [UIColor clearColor];
        [self.contentView addSubview:label];
    }
    _heading.numberOfLines = 3;
    _detail.font = [UIFont systemFontOfSize:13];
    _badge.contentMode = UIViewContentModeCenter;
    _badge.layer.cornerRadius = 10;
    _badge.clipsToBounds = YES;
    [self.contentView addSubview:_badge];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.contentView.bounds.size.width;
    CGFloat height = self.contentView.bounds.size.height;
    if (_heading) {
        _badge.frame = CGRectMake(14, floor((height - 36) / 2), 36, 36);
        CGFloat textWidth = MAX(0, width - 74);
        CGFloat detail = _detail.text.length ? 21 : 0;
        CGFloat title = ceil([_heading sizeThatFits:CGSizeMake(textWidth, CGFLOAT_MAX)].height);
        title = MIN(title, height - detail - 8);
        CGFloat top = floor((height - title - detail) / 2);
        _heading.frame = CGRectMake(62, top, textWidth, title);
        _detail.frame = CGRectMake(62, top + title + 3, textWidth, MAX(0, detail - 3));
    }
    CGFloat radius = _classic ? 9 : 18;
    CGRect rect = CGRectInset(self.bounds, 0, _classic ? 0 : 1);
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:rect
                                             byRoundingCorners:_corners
                                                   cornerRadii:CGSizeMake(radius, radius)];
    CAShapeLayer *mask = (CAShapeLayer *)self.layer.mask;
    if (!mask) {
        mask = [CAShapeLayer layer];
        self.layer.mask = mask;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mask.frame = self.bounds;
    mask.path = path.CGPath;
    [CATransaction commit];
}

@end

static NSString *YKIconNote(void) {
    return YKAppIconCurrentMode() == YKAppIconUnavailable
        ? YKText(@"Requires iOS 10.3 or a writable app bundle with uicache.") : nil;
}

static CGFloat YKIconSide(void) {
    return kCFCoreFoundationVersionNumber < kCFCoreFoundationVersionNumber_iOS_7_0 ? 64 : 60;
}

@interface YKIconTilesCell : YKSettingCell
- (void)configure:(YKTheme *)theme target:(id)target action:(SEL)action;
@end

@implementation YKIconTilesCell {
    UILabel *_title;
    UILabel *_note;
    UIButton *_tiles[2];
    UIView *_rings[2];
    UILabel *_labels[2];
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self)
        return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _title = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    _note = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
    _title.backgroundColor = _note.backgroundColor = [UIColor clearColor];
    _note.font = [UIFont systemFontOfSize:13];
    _note.numberOfLines = 0;
    [self.contentView addSubview:_title];
    [self.contentView addSubview:_note];
    CGFloat side = YKIconSide();
    CGFloat corner = side * (side == 64 ? 0.175 : 0.2237);
    for (NSInteger i = 0; i < 2; ++i) {
        UIButton *tile = [UIButton buttonWithType:UIButtonTypeCustom];
        _tiles[i] = tile;
        tile.tag = i;
        tile.frame = CGRectMake(18 - (88 - side) / 2 + i * 88, 44, 88, side + 46);
        [self.contentView addSubview:tile];
        CGRect frame = CGRectMake((88 - side) / 2, 0, side, side);
        UIView *ring = [[[UIView alloc] initWithFrame:CGRectInset(frame, -4, -4)] autorelease];
        _rings[i] = ring;
        ring.userInteractionEnabled = NO;
        ring.layer.cornerRadius = corner + 4;
        ring.layer.borderWidth = 3;
        [tile addSubview:ring];
        NSString *file = i ? @"Foxium-60@3x.png" : @"yoko-original-icons/Icon-60@3x.png";
        NSString *path = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:file];
        UIImageView *picture = [[[UIImageView alloc] initWithFrame:frame] autorelease];
        picture.image = [UIImage imageWithContentsOfFile:path];
        picture.layer.cornerRadius = corner;
        picture.clipsToBounds = YES;
        [tile addSubview:picture];
        UILabel *label = [[[UILabel alloc] initWithFrame:CGRectMake(0, side + 8, 88, 34)] autorelease];
        _labels[i] = label;
        label.backgroundColor = [UIColor clearColor];
        label.textAlignment = NSTextAlignmentCenter;
        label.font = [UIFont systemFontOfSize:12];
        label.text = i ? @"Foxium" : @"Yoko";
        tile.accessibilityLabel = label.text;
        [tile addSubview:label];
    }
    return self;
}

- (void)configure:(YKTheme *)theme target:(id)target action:(SEL)action {
    _title.font = theme.bodyFont;
    _title.text = YKText(@"App icon");
    _title.textColor = theme.text;
    _note.text = YKIconNote();
    _note.textColor = theme.secondaryText;
    NSInteger current = [YKAlternateIconName() isEqualToString:@"Foxium"] ? 1 : 0;
    for (NSInteger i = 0; i < 2; ++i) {
        _rings[i].layer.borderColor = theme.accent.CGColor;
        _rings[i].hidden = i != current;
        _labels[i].textColor = i == current ? theme.accent : theme.secondaryText;
        UIButton *tile = _tiles[i];
        tile.selected = i == current;
        tile.enabled = !_note.text.length;
        tile.alpha = tile.enabled ? 1 : 0.4;
        [tile removeTarget:nil action:action forControlEvents:UIControlEventTouchUpInside];
        [tile addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = MAX(0, self.contentView.bounds.size.width - 36);
    _title.frame = CGRectMake(18, 14, width, 22);
    CGFloat y = CGRectGetMaxY(_tiles[0].frame) + 4;
    _note.frame = CGRectMake(18, y, width, MAX(0, self.contentView.bounds.size.height - y - 8));
}

@end

@interface YKSettingsController : YKTableController <UITableViewDataSource>
@end

static CGPathRef YKThemeMask(CGRect bounds, CGPoint center, CGFloat radius) {
    UIBezierPath *path = [UIBezierPath bezierPathWithRect:bounds];
    [path appendPath:[UIBezierPath bezierPathWithOvalInRect:
        CGRectMake(center.x - radius, center.y - radius, radius * 2, radius * 2)]];
    return path.CGPath;
}

static void YKChangeAppearance(UIView *host, CGPoint center, void (^apply)(void)) {
    if (YKReducedMotion() || !host.window || CGRectIsEmpty(host.bounds)) {
        apply();
        return;
    }
    // cap the snapshot at one megapixel on a large sheet
    CGSize size = host.bounds.size;
    CGFloat scale = MIN([UIScreen mainScreen].scale, sqrt(1000000.0 / (size.width * size.height)));
    UIGraphicsBeginImageContextWithOptions(size, YES, scale);
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) {
        UIGraphicsEndImageContext();
        apply();
        return;
    }
    [host.layer renderInContext:context];
    UIImage *snapshot = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    apply();
    if (!snapshot)
        return;
    [host layoutIfNeeded];
    UIImageView *cover = [[[UIImageView alloc] initWithImage:snapshot] autorelease];
    cover.frame = host.bounds;
    cover.accessibilityElementsHidden = YES;
    cover.userInteractionEnabled = NO;
    [host addSubview:cover];
    CGFloat dx = MAX(center.x, size.width - center.x);
    CGFloat dy = MAX(center.y, size.height - center.y);
    CAShapeLayer *mask = [CAShapeLayer layer];
    mask.frame = cover.bounds;
    mask.fillRule = kCAFillRuleEvenOdd;
    mask.path = YKThemeMask(cover.bounds, center, hypot(dx, dy) + 2);
    cover.layer.mask = mask;
    CABasicAnimation *open = [CABasicAnimation animationWithKeyPath:@"path"];
    open.fromValue = (id)YKThemeMask(cover.bounds, center, 1);
    open.toValue = (id)mask.path;
    open.duration = 0.5;
    open.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.05 :0.7 :0.1 :1];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [cover removeFromSuperview]; }];
    [mask addAnimation:open forKey:@"yk.appearance"];
    [CATransaction commit];
}

@implementation YKSettingsController {
    YKSearchField *_filter;
    NSMutableArray *_sections;
    NSMutableArray *_headers;
    NSMutableArray *_switchRows;
    BOOL _changingIcon;
}

- (instancetype)initWithBrowser:(YKBrowserController *)browser {
    self = [super initWithBrowser:browser style:UITableViewStyleGrouped];
    if (!self)
        return nil;
    self.settingsMotion = YES;
    self.title = YKText(@"Settings");
    return self;
}

- (void)dealloc {
    [_sections release];
    [_headers release];
    [_switchRows release];
    [super dealloc];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.backgroundView = nil;
    self.tableView.sectionFooterHeight = 1;
    self.tableView.delaysContentTouches = YES;
    self.tableView.canCancelContentTouches = YES;
    UIView *header = [[[UIView alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 64)] autorelease];
    _filter = [[[YKSearchField alloc] initWithFrame:CGRectInset(header.bounds, 16, 9)] autorelease];
    _filter.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _filter.font = [UIFont systemFontOfSize:16];
    _filter.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    _filter.clearButtonMode = UITextFieldViewModeWhileEditing;
    _filter.autocorrectionType = UITextAutocorrectionTypeNo;
    _filter.returnKeyType = UIReturnKeySearch;
    _filter.leftViewMode = UITextFieldViewModeAlways;
    _filter.leftView = [[[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)] autorelease];
    _filter.leftView.contentMode = UIViewContentModeCenter;
    [_filter addTarget:self action:@selector(reloadRows) forControlEvents:UIControlEventEditingChanged];
    [_filter addTarget:self action:@selector(endSearch) forControlEvents:UIControlEventEditingDidEndOnExit];
    [header addSubview:_filter];
    self.tableView.tableHeaderView = header;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadRows];
}

- (void)applyTheme {
    [super applyTheme];
    [self.theme styleSearchField:_filter radius:23];
    self.tableView.rowHeight = self.theme.isClassic ? 54 : 64;
    self.tableView.separatorStyle = self.theme.isClassic ? UITableViewCellSeparatorStyleSingleLine
                                                        : UITableViewCellSeparatorStyleNone;
    ((UIImageView *)_filter.leftView).image = [self.theme icon:@"search" color:self.theme.secondaryText];
}

- (void)endSearch {
    [_filter resignFirstResponder];
}

- (void)addSection:(NSString *)header {
    [_sections addObject:[NSMutableArray array]];
    [_headers addObject:header ? header : @""];
}

- (void)addRow:(NSDictionary *)row {
    [[_sections lastObject] addObject:row];
}

- (NSString *)searchEngineName {
    NSInteger engine = [YKStore shared].searchEngine;
    NSArray *names = [YKStore searchEngineNames];
    return (engine >= 0 && engine < (NSInteger)[names count])
        ? [names objectAtIndex:(NSUInteger)engine] : [names objectAtIndex:0];
}

- (NSString *)themeName {
    switch ([YKStore shared].theme) {
    case YKThemeSystem: return YKText(@"System");
    case YKThemeDark: return YKText(@"Dark");
    case YKThemeBlack: return YKText(@"Black");
    default: return YKText(@"Light");
    }
}

- (BOOL)jitAvailable {
    const char *mode = getenv("YOKO_JIT_MODE");
    return !(mode && strcmp(mode, "none") == 0);
}

- (void)addSwitch:(NSString *)key
            title:(NSString *)title
             icon:(NSString *)icon
               on:(BOOL)on
         disabled:(BOOL)disabled {
    NSMutableDictionary *row = [NSMutableDictionary dictionary];
    [row setObject:@"switch" forKey:@"kind"];
    [row setObject:key forKey:@"key"];
    [row setObject:title forKey:@"title"];
    [row setObject:icon forKey:@"icon"];
    [row setObject:[NSNumber numberWithBool:on] forKey:@"on"];
    [row setObject:[NSNumber numberWithBool:disabled] forKey:@"disabled"];
    [row setObject:[NSNumber numberWithInteger:(NSInteger)[_switchRows count]] forKey:@"tag"];
    [_switchRows addObject:row];
    [self addRow:row];
}

- (void)addChoice:(NSString *)key
            title:(NSString *)title
             icon:(NSString *)icon
            value:(NSString *)value {
    [self addRow:[NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"choice", @"kind", key, @"key", title, @"title", icon, @"icon",
        value ? value : @"", @"value", nil]];
}

- (void)addAction:(NSString *)action
            title:(NSString *)title
             icon:(NSString *)icon {
    [self addRow:[NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"action", @"kind", action, @"action", title, @"title", icon, @"icon", nil]];
}

- (void)reloadRows {
    [_sections release];
    [_headers release];
    [_switchRows release];
    _sections = [[NSMutableArray alloc] init];
    _headers = [[NSMutableArray alloc] init];
    _switchRows = [[NSMutableArray alloc] init];

    YKStore *store = [YKStore shared];
    [self addSection:YKText(@"Basics")];
    [self addChoice:@"language" title:YKText(@"Language") icon:@"language"
              value:[YKLanguageNames() objectAtIndex:YKLanguageIndex()]];
    [self addChoice:@"searchEngine"
              title:YKText(@"Search engine")
               icon:@"search"
              value:[self searchEngineName]];
    [self addSection:YKText(@"Appearance")];
    [self addChoice:@"design" title:YKText(@"Design") icon:@"image"
              value:store.isClassic ? YKText(@"Classic") : YKText(@"Modern")];
    BOOL quiet = self.browser.selectedTab.withoutHistory;
    if (!quiet)
        [self addChoice:@"theme" title:YKText(@"Theme") icon:@"palette" value:[self themeName]];
    [self addSwitch:@"hideToolbar"
              title:YKText(@"Hide the address bar while scrolling")
               icon:@"arrow-down"
                 on:store.hideToolbarOnScroll
           disabled:NO];
    [self addRow:@{@"kind": @"zoom", @"title": YKText(@"Page zoom")}];

    [self addRow:@{@"kind": @"icons", @"title": YKText(@"App icon"), @"value": @"Yoko Foxium"}];

    [self addSection:YKText(@"Site settings")];
    [self addSwitch:@"adblock"
              title:YKText(@"Block ads and trackers")
               icon:@"shield"
                 on:store.adBlock
           disabled:NO];
    [self addSwitch:@"popups"
              title:YKText(@"Block pop-ups")
               icon:@"tab-new"
                 on:store.blockPopups
           disabled:NO];
    [self addSwitch:@"javascript"
              title:YKText(@"JavaScript")
               icon:@"code"
                 on:store.javascriptEnabled
           disabled:NO];
    [self addSwitch:@"desktopDefault"
              title:YKText(@"Desktop site by default")
               icon:@"desktop"
                 on:store.desktopByDefault
           disabled:NO];

    [self addSection:YKText(@"Privacy")];
    [self addAction:@"cleardata"
              title:YKText(@"Clear browsing data")
               icon:@"delete"];
    [self addAction:@"certificates"
              title:YKText(@"Certificate exceptions")
               icon:@"lock"];

    BOOL jitAvailable = [self jitAvailable];
    [self addSection:YKText(@"Developer settings")];
    [self addSwitch:@"debugOverlay" title:YKText(@"Debug overlay") icon:@"terminal"
                 on:self.browser.debugOverlayEnabled disabled:NO];
    [self addSwitch:@"jit"
              title:YKText(@"JavaScript JIT")
               icon:@"bolt"
                 on:jitAvailable && [store engineFeatureEnabled:YKEngineJIT]
           disabled:!jitAvailable];
    [self addSwitch:@"gpu"
              title:YKText(@"Hardware graphics")
               icon:@"hardware"
                 on:[store engineFeatureEnabled:YKEngineGraphics]
           disabled:NO];
    [self addAction:@"log"
              title:YKText(@"Log")
               icon:@"terminal"];

    [self addSection:YKText(@"About")];
    [self addAction:@"update" title:YKText(@"Check for updates") icon:@"reload"];
    [self addAction:@"about"
              title:YKText(@"About Yoko")
               icon:@"info"];

    _filter.placeholder = YKText(@"Search settings");
    NSString *query = [_filter.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (query.length) {
        for (NSInteger i = (NSInteger)_sections.count - 1; i >= 0; --i) {
            NSMutableArray *rows = [_sections objectAtIndex:i];
            for (NSDictionary *row in [[rows copy] autorelease]) {
                NSString *line = [NSString stringWithFormat:@"%@ %@ %@", [_headers objectAtIndex:i],
                                  [row objectForKey:@"title"], [row objectForKey:@"value"] ?: @""];
                if ([line rangeOfString:query options:NSCaseInsensitiveSearch].location == NSNotFound)
                    [rows removeObjectIdenticalTo:row];
            }
            if (!rows.count) {
                [_headers removeObjectAtIndex:i];
                [_sections removeObjectAtIndex:i];
            }
        }
    }
    [self setEmptyText:_sections.count ? nil : YKText(@"No results")];
    self.navigationController.view.backgroundColor = self.theme.background;
    self.tableView.indicatorStyle = self.theme.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleBlack;
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)[_sections count];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    return (NSInteger)[[_sections objectAtIndex:(NSUInteger)section] count];
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 46;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    UIView *header = [[[UIView alloc] initWithFrame:CGRectMake(0, 0, tableView.bounds.size.width, 46)] autorelease];
    UILabel *label = [[[UILabel alloc] initWithFrame:CGRectInset(header.bounds, 22, 0)] autorelease];
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    label.backgroundColor = [UIColor clearColor];
    label.text = [_headers objectAtIndex:section];
    label.font = [UIFont boldSystemFontOfSize:15];
    label.textColor = self.theme.secondaryText;
    if (self.theme.isClassic) {
        label.shadowOffset = CGSizeMake(0, self.theme.isDark ? -1 : 1);
        label.shadowColor = self.theme.isDark ? [UIColor blackColor] : [UIColor whiteColor];
    }
    [header addSubview:label];
    return header;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = [[_sections objectAtIndex:indexPath.section] objectAtIndex:indexPath.row];
    BOOL zoom = [[row objectForKey:@"kind"] isEqualToString:@"zoom"];
    BOOL icons = [[row objectForKey:@"kind"] isEqualToString:@"icons"];
    NSString *identifier = icons ? @"YKAppIcons" : zoom ? @"YKZoom" : @"YKSetting";
    YKSettingCell *cell = (YKSettingCell *)[tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        Class cellClass = icons ? [YKIconTilesCell class] : [YKSettingCell class];
        cell = [[[cellClass alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:identifier] autorelease];
    }
    NSString *kind = [row objectForKey:@"kind"];
    NSString *icon = [row objectForKey:@"icon"];
    YKTheme *theme = [self theme];
    UIRectCorner corners = (UIRectCorner)0;
    if (indexPath.row == 0)
        corners |= UIRectCornerTopLeft | UIRectCornerTopRight;
    if (indexPath.row + 1 == [tableView numberOfRowsInSection:indexPath.section])
        corners |= UIRectCornerBottomLeft | UIRectCornerBottomRight;
    cell.classic = theme.isClassic;
    cell.corners = corners;
    [cell setNeedsLayout];
    cell.backgroundView.backgroundColor = theme.surface;
    cell.selectedBackgroundView.backgroundColor = theme.divider;
    if (icons) {
        [(YKIconTilesCell *)cell configure:theme target:self action:@selector(chooseIcon:)];
        return cell;
    }
    if (zoom) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        for (UIView *view in [[cell.contentView.subviews copy] autorelease]) {
            if (view.tag > 0)
                [view removeFromSuperview];
        }
        CGFloat width = cell.contentView.bounds.size.width;
        UILabel *title = [[[UILabel alloc] initWithFrame:CGRectMake(18, 6, width - 112, 40)] autorelease];
        title.tag = 1;
        title.backgroundColor = [UIColor clearColor];
        title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        title.font = theme.bodyFont;
        title.adjustsFontSizeToFitWidth = YES;
        title.textColor = theme.text;
        title.text = [row objectForKey:@"title"];
        [cell.contentView addSubview:title];
        UIButton *reset = [UIButton buttonWithType:UIButtonTypeCustom];
        reset.tag = 2;
        reset.backgroundColor = [theme.accent colorWithAlphaComponent:0.12];
        [theme styleKey:reset radius:16];
        reset.titleLabel.font = [UIFont boldSystemFontOfSize:14];
        reset.imageEdgeInsets = UIEdgeInsetsMake(0, -4, 0, 4);
        reset.frame = CGRectMake(width - 92, 4, 84, 44);
        reset.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
        [reset setTitleColor:theme.accent forState:UIControlStateNormal];
        [reset setTitle:[NSString stringWithFormat:@"%ld%%", (long)[YKStore shared].pageZoom]
               forState:UIControlStateNormal];
        [reset setImage:YKIcon(@"reload", theme.accent) forState:UIControlStateNormal];
        [reset addTarget:self action:@selector(resetZoom:) forControlEvents:UIControlEventTouchUpInside];
        [cell.contentView addSubview:reset];
        CGRect frame = CGRectMake(18, 46, width - 36, 44);
        if (theme.isClassic) {
            UISlider *slider = [[[UISlider alloc] initWithFrame:frame] autorelease];
            slider.tag = 3;
            slider.minimumValue = 50;
            slider.maximumValue = 200;
            slider.value = [YKStore shared].pageZoom;
            slider.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            slider.accessibilityLabel = title.text;
            [slider addTarget:self action:@selector(zoomChanged:) forControlEvents:UIControlEventValueChanged];
            [cell.contentView addSubview:slider];
            return cell;
        }
        YKZoomSlider *slider = [[[YKZoomSlider alloc] initWithFrame:frame] autorelease];
        slider.tag = 3;
        slider.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        slider.percent = [YKStore shared].pageZoom;
        slider.accent = theme.accent;
        slider.accessibilityLabel = title.text;
        [slider addTarget:self action:@selector(zoomChanged:) forControlEvents:UIControlEventValueChanged];
        [cell.contentView addSubview:slider];
        return cell;
    }
    cell.heading.text = [row objectForKey:@"title"];
    cell.heading.textColor = theme.text;
    cell.heading.font = theme.isClassic ? [UIFont boldSystemFontOfSize:15] : theme.bodyFont;
    cell.detail.text = [row objectForKey:@"value"];
    cell.detail.textColor = theme.secondaryText;
    cell.accessibilityLabel = cell.heading.text;
    cell.accessibilityValue = cell.detail.text;
    BOOL language = [[row objectForKey:@"key"] isEqualToString:@"language"];
    cell.badge.image = language ? YKLanguageFlag(YKLanguageIndex(), theme) : [theme icon:icon color:theme.accent];
    cell.badge.backgroundColor = theme.surfaceHigh;
    cell.badge.layer.cornerRadius = theme.isClassic ? 6 : 10;
    if ([kind isEqualToString:@"switch"]) {
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        YKToggle *toggle = [[YKToggle alloc] initWithTheme:[self theme]];
        toggle.accessibilityLabel = cell.heading.text;
        toggle.on = [[row objectForKey:@"on"] boolValue];
        toggle.enabled = ![[row objectForKey:@"disabled"] boolValue];
        toggle.tag = [[row objectForKey:@"tag"] integerValue];
        [toggle addTarget:self
                   action:@selector(switchChanged:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        [toggle release];
    } else {
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleGray;
    }
    return cell;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)path {
    NSDictionary *row = [[_sections objectAtIndex:path.section] objectAtIndex:path.row];
    NSString *kind = [row objectForKey:@"kind"];
    if ([kind isEqualToString:@"icons"]) {
        NSString *note = YKIconNote();
        CGFloat width = MAX(80, tableView.bounds.size.width - 74);
        CGFloat height = [note sizeWithFont:[UIFont systemFontOfSize:13]
                         constrainedToSize:CGSizeMake(width, CGFLOAT_MAX)
                             lineBreakMode:NSLineBreakByWordWrapping].height;
        return 44 + YKIconSide() + 46 + 12 + (note.length ? ceil(height) + 12 : 0);
    }
    if ([kind isEqualToString:@"zoom"])
        return 96;
    CGFloat accessory = [kind isEqualToString:@"switch"] ? (self.theme.isClassic ? 100 : 72) : 34;
    CGFloat width = MAX(80, tableView.bounds.size.width - 74 - 40 - accessory);
    UIFont *font = self.theme.isClassic ? [UIFont boldSystemFontOfSize:15] : self.theme.bodyFont;
    CGFloat height = [[row objectForKey:@"title"] sizeWithFont:font
                                             constrainedToSize:CGSizeMake(width, CGFLOAT_MAX)
                                                 lineBreakMode:NSLineBreakByWordWrapping].height;
    return MAX(tableView.rowHeight, ceil(height) + ([row objectForKey:@"value"] ? 41 : 20));
}

- (void)changeIcon:(NSString *)name rewrite:(BOOL)rewrite {
    if (_changingIcon)
        return;
    _changingIcon = YES;
    void (^finished)(NSError *) = ^(NSError *error) {
        _changingIcon = NO;
        [self.tableView reloadData];
        if (!error)
            return;
        NSLog(@"yoko: icon change failed: %@", error);
        if (!rewrite && YKAppIconCanRewrite()) {
            [self confirmIcon:name];
            return;
        }
        [YKPopup showIn:self.view theme:self.theme title:YKText(@"Could not change the app icon")
            message:error.localizedDescription actions:@[] selected:-1 destructive:NO completion:nil];
    };
    if (rewrite)
        YKRewriteAppIcon(name, finished);
    else
        YKSetAlternateIcon(name, finished);
}

- (void)confirmIcon:(NSString *)name {
    [YKPopup showIn:self.view theme:self.theme title:YKText(@"Change app icon?")
        message:YKText(@"SpringBoard will restart and Yoko will close.")
        actions:@[YKText(@"Change")] selected:-1 destructive:NO completion:^(NSInteger choice) {
            if (choice == 0)
                [self changeIcon:name rewrite:YES];
        }];
}

- (void)chooseIcon:(UIButton *)sender {
    if (_changingIcon || sender.selected)
        return;
    NSString *name = sender.tag ? @"Foxium" : nil;
    if (YKAppIconCurrentMode() == YKAppIconRewrite)
        [self confirmIcon:name];
    else
        [self changeIcon:name rewrite:NO];
}

- (void)resetZoom:(UIButton *)button {
    UIControl *slider = (UIControl *)[button.superview viewWithTag:3];
    if ([slider isKindOfClass:[UISlider class]])
        ((UISlider *)slider).value = 100;
    else
        ((YKZoomSlider *)slider).percent = 100;
    [slider sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)zoomChanged:(UIControl *)slider {
    NSInteger percent;
    if ([slider isKindOfClass:[UISlider class]]) {
        UISlider *native = (UISlider *)slider;
        percent = 5 * lroundf(native.value / 5);
        native.value = percent;
    } else {
        percent = ((YKZoomSlider *)slider).percent;
    }
    if ([YKStore shared].pageZoom == percent)
        return;
    [YKStore shared].pageZoom = percent;
    UIButton *reset = (UIButton *)[slider.superview viewWithTag:2];
    [reset setTitle:[NSString stringWithFormat:@"%ld%%", (long)percent] forState:UIControlStateNormal];
    [self.browser applyPageZoom];
}

- (void)switchChanged:(YKToggle *)toggle {
    NSInteger tag = toggle.tag;
    if (tag < 0 || tag >= (NSInteger)[_switchRows count])
        return;
    NSMutableDictionary *row = [_switchRows objectAtIndex:tag];
    NSString *key = [row objectForKey:@"key"];
    BOOL on = toggle.on;
    YKStore *store = [YKStore shared];
    if ([key isEqualToString:@"debugOverlay"]) {
        self.browser.debugOverlayEnabled = on;
    } else if ([key isEqualToString:@"adblock"]) {
        store.adBlock = on;
        [self.browser applyAdBlockSettings];
        [self.browser performCommand:@"reload"];
    } else if ([key isEqualToString:@"popups"]) {
        store.blockPopups = on;
        [self.browser applySiteSettings];
    } else if ([key isEqualToString:@"javascript"]) {
        store.javascriptEnabled = on;
        [self.browser applySiteSettings];
    } else if ([key isEqualToString:@"desktopDefault"]) {
        store.desktopByDefault = on;
    } else if ([key isEqualToString:@"hideToolbar"]) {
        store.hideToolbarOnScroll = on;
        [self.browser applyToolbarSettings];
    } else if ([key isEqualToString:@"jit"] || [key isEqualToString:@"gpu"]) {
        YKEngineFeature feature = [key isEqualToString:@"jit"] ? YKEngineJIT : YKEngineGraphics;
        if (![store setEngineFeature:feature enabled:on]) {
            toggle.on = [[row objectForKey:@"on"] boolValue];
            [YKPopup showIn:self.navigationController.view theme:self.theme
                      title:YKText(@"Could not save settings") message:nil
                    actions:@[] selected:-1 destructive:NO completion:nil];
            return;
        }
    }
    [row setObject:@(on) forKey:@"on"];
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = [[_sections objectAtIndex:(NSUInteger)[indexPath section]]
        objectAtIndex:(NSUInteger)[indexPath row]];
    NSString *kind = [row objectForKey:@"kind"];
    if ([kind isEqualToString:@"switch"] || [kind isEqualToString:@"icons"])
        return;
    if ([kind isEqualToString:@"action"]) {
        NSString *action = [row objectForKey:@"action"];
        if ([action isEqualToString:@"cleardata"]) {
            [self.browser presentScreen:YKClearBrowsingData(self.browser)];
        } else if ([action isEqualToString:@"certificates"]) {
            [self.navigationController pushViewController:YKCertificates(self.browser) animated:YES];
        } else if ([action isEqualToString:@"update"]) {
            YKBrowserController *browser = self.browser;
            [self closeSettings:^{ [browser checkForUpdates]; }];
        } else if ([action isEqualToString:@"about"]) {
            if (!self.theme.isClassic)
                YKSettingsTransition(self.navigationController.view, YES, YES);
            [self.navigationController pushViewController:YKAbout(self.browser)
                                               animated:self.theme.isClassic && !YKReducedMotion()];
        } else if ([action isEqualToString:@"log"]) {
            [self.navigationController pushViewController:YKLog(self.browser) animated:YES];
        }
        return;
    }
    NSString *key = [row objectForKey:@"key"];
    YKStore *store = [YKStore shared];
    if ([kind isEqualToString:@"choice"]) {
        NSArray *choices = nil;
        NSInteger selected = 0;
        if ([key isEqualToString:@"language"]) {
            NSMutableArray *languages = [NSMutableArray array];
            for (NSString *name in YKLanguageNames()) {
                UIImage *flag = YKLanguageFlag(languages.count, self.theme);
                [languages addObject:@{@"title": name, @"image": flag ?: [NSNull null]}];
            }
            choices = languages;
            selected = YKLanguageIndex();
        } else if ([key isEqualToString:@"searchEngine"]) {
            NSMutableArray *providers = [NSMutableArray array];
            for (NSString *name in [YKStore searchEngineNames])
                [providers addObject:@{@"title": name, @"icon": name.lowercaseString}];
            choices = providers;
            selected = store.searchEngine;
        } else if ([key isEqualToString:@"design"]) {
            id classic = YKText(@"Classic");
            if (![YKStore classicAvailable])
                classic = @{@"title": classic, @"image": YKIcon(@"lock", self.theme.secondaryText) ?: [NSNull null],
                            @"hint": YKText(@"Classic design is available on iOS 5 and later.")};
            choices = @[YKText(@"Modern"), classic];
            selected = store.isClassic ? 1 : 0;
        } else if ([key isEqualToString:@"theme"]) {
            choices = store.isClassic
                ? @[YKText(@"Light"), YKText(@"Dark")]
                : @[YKText(@"System"), YKText(@"Light"), YKText(@"Dark"), YKText(@"Black")];
            selected = store.isClassic ? store.theme : (store.theme == YKThemeSystem ? 0 : store.theme + 1);
        }
        if (!choices)
            return;
        CGRect rect = [tableView rectForRowAtIndexPath:indexPath];
        CGPoint origin = [tableView convertPoint:CGPointMake(42, CGRectGetMidY(rect)) toView:self.view];
        [YKPopup showIn:self.navigationController.view theme:self.theme
                  title:[row objectForKey:@"title"] message:nil actions:choices
               selected:selected destructive:NO completion:^(NSInteger value) {
            if (value < 0)
                return;
            if ([key isEqualToString:@"language"]) {
                YKSetLanguage(value);
                self.title = YKText(@"Settings");
                [self applyTheme];
                [self.browser applyLanguage];
            } else if ([key isEqualToString:@"searchEngine"]) {
                store.searchEngine = value;
                [self.browser applySearchEngine];
            } else {
                BOOL design = [key isEqualToString:@"design"];
                if (design && value == 1 && ![YKStore classicAvailable]) {
                    [YKPopup showIn:self.navigationController.view theme:self.theme title:YKText(@"Classic")
                        message:YKText(@"Classic design is available on iOS 5 and later.") actions:@[]
                        selected:-1 destructive:NO completion:nil];
                    return;
                }
                if (value == selected || (!design && self.browser.selectedTab.withoutHistory))
                    return;
                YKChangeAppearance(self.view, origin, ^{
                    if (design)
                        store.classic = value == 1;
                    else
                        store.theme = store.isClassic ? (YKThemeStyle)value
                                                      : (value == 0 ? YKThemeSystem : (YKThemeStyle)(value - 1));
                    [self.browser applyTheme];
                    [self reloadRows];
                });
                [self.browser applySiteSettings];
                return;
            }
            [self reloadRows];
        }];
    }
}

@end

UIViewController *YKSettings(YKBrowserController *browser) {
    return [[[YKSettingsController alloc] initWithBrowser:browser] autorelease];
}
