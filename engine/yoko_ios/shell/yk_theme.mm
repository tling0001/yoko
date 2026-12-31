#include "yoko_ios/shell/yk_theme.h"
#import "yoko_ios/shell/yk_icons.h"
#import <QuartzCore/QuartzCore.h>

NSString *const YKThemeDidChangeNotification = @"YKThemeDidChangeNotification";

@implementation YKTheme {
    YKThemeStyle _style;
    BOOL _dark;
    UIImage *_key;
    UIImage *_bar;
    UIImage *_roundKey;
    UIImage *_addSiteKey;
    UIImage *_searchField;
    UIColor *_pinstripes;
    UIImage *_field;
    UIColor *_background;
    UIColor *_surface;
    UIColor *_surfaceHigh;
    UIColor *_text;
    UIColor *_secondaryText;
    UIColor *_accent;
    UIColor *_accentText;
    UIColor *_divider;
    UIColor *_danger;
    UIColor *_scrim;
}

static UIColor *YKColor(unsigned value) {
    return [UIColor colorWithRed:((value >> 16) & 0xff) / 255.0
                           green:((value >> 8) & 0xff) / 255.0
                            blue:(value & 0xff) / 255.0
                           alpha:1.0];
}

static UIColor *YKPinstripes(BOOL dark) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(7, 1), YES, 1);
    if (!UIGraphicsGetCurrentContext()) {
        UIGraphicsEndImageContext();
        return nil;
    }
    [YKColor(dark ? 0x232323 : 0xc6ceda) setFill];
    UIRectFill(CGRectMake(0, 0, 7, 1));
    [YKColor(dark ? 0x262626 : 0xc9d1dc) setFill];
    UIRectFill(CGRectMake(0, 0, 3, 1));
    UIImage *tile = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return tile ? [UIColor colorWithPatternImage:tile] : nil;
}

static UIImage *YKDarkSearchWell(void) {
    CGRect bounds = CGRectMake(0, 0, 33, 33);
    UIGraphicsBeginImageContextWithOptions(bounds.size, NO, 0);
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) {
        UIGraphicsEndImageContext();
        return nil;
    }
    [[UIColor colorWithWhite:1 alpha:0.24] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:10] fill];
    [YKColor(0x030406) setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 33, 32) cornerRadius:10] fill];
    UIBezierPath *inside = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(1, 1, 31, 30) cornerRadius:9];
    [inside addClip];
    CGFloat shades[] = {0, 0.12, 0.46, 0.49, 1};
    NSArray *colors = @[(id)YKColor(0x030406).CGColor, (id)YKColor(0x34373c).CGColor,
            (id)YKColor(0x1d2025).CGColor, (id)YKColor(0x0b0c0f).CGColor, (id)YKColor(0x17191d).CGColor];
    CGGradientRef gradient = CGGradientCreateWithColors(NULL, (CFArrayRef)colors, shades);
    if (!gradient) {
        [[UIColor blackColor] setFill];
        [inside fill];
    } else {
        CGContextDrawLinearGradient(context, gradient, CGPointZero, CGPointMake(0, 31), 0);
        CGGradientRelease(gradient);
    }
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [image stretchableImageWithLeftCapWidth:16 topCapHeight:16];
}

enum YKGlossShape { YKGlossBar, YKGlossKey, YKGlossRound, YKGlossAddSite };

static UIImage *YKGloss(BOOL dark, YKGlossShape shape) {
    BOOL bar = shape == YKGlossBar;
    BOOL circle = shape == YKGlossRound || shape == YKGlossAddSite;
    CGFloat edge = shape == YKGlossAddSite ? 60 : 44;
    CGRect bounds = CGRectMake(0, 0, edge, edge);
    if (bar)
        bounds.size.width = 1;
    else if (shape == YKGlossKey)
        bounds.size = CGSizeMake(24, 40);
    // sample the curved rim above screen resolution, including on 1x displays
    UIGraphicsBeginImageContextWithOptions(bounds.size, NO, circle ? 4 : 0);
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) {
        UIGraphicsEndImageContext();
        return nil;
    }
    UIBezierPath *path = nil;
    if (circle) {
        path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(bounds, 3, 3)];
        CGContextSaveGState(context);
        CGContextSetShadowWithColor(context, CGSizeMake(0, 1), 2, [UIColor colorWithWhite:0 alpha:0.35].CGColor);
        [YKColor(dark ? 0x101317 : 0x8693a2) setFill];
        [path fill];
        CGContextRestoreGState(context);
    } else if (!bar) {
        path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, 0.5, 0.5) cornerRadius:7];
    }
    CGContextSaveGState(context);
    if (!bar)
        [path addClip];
    NSArray *colors = dark ? @[YKColor(0x747e8c), YKColor(0x515966), YKColor(0x363d47), YKColor(0x454c56)]
                           : @[YKColor(0xffffff), YKColor(0xf4f6f9), YKColor(0xd3dae3), YKColor(0xe1e6ed)];
    CGFloat stops[] = {0, 0.49, 0.51, 1};
    NSMutableArray *shades = [NSMutableArray arrayWithCapacity:4];
    for (UIColor *color in colors)
        [shades addObject:(id)color.CGColor];
    CGGradientRef gradient = CGGradientCreateWithColors(NULL, (CFArrayRef)shades, stops);
    if (gradient) {
        CGContextDrawLinearGradient(context, gradient, CGPointZero, CGPointMake(0, bounds.size.height), 0);
        CGGradientRelease(gradient);
    } else {
        [[colors objectAtIndex:1] setFill];
        [path fill];
    }
    CGContextRestoreGState(context);
    if (!bar) {
        [YKColor(dark ? 0x101317 : 0x8693a2) setStroke];
        path.lineWidth = circle ? 1 : 2;
        [path stroke];
    }
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (circle && image) {
        UIGraphicsBeginImageContextWithOptions(bounds.size, NO, 0);
        CGContextRef output = UIGraphicsGetCurrentContext();
        if (output) {
            CGContextSetInterpolationQuality(output, kCGInterpolationHigh);
            [image drawInRect:bounds];
            image = UIGraphicsGetImageFromCurrentImageContext() ?: image;
        }
        UIGraphicsEndImageContext();
    }
    return shape == YKGlossKey ? [image stretchableImageWithLeftCapWidth:11 topCapHeight:20] : image;
}

+ (YKTheme *)themeWithoutHistory:(BOOL)quiet {
    YKTheme *theme = [[[YKTheme alloc] init] autorelease];
    if (!theme)
        return nil;
    YKThemeStyle style = quiet ? YKThemeDark : [YKStore shared].theme;
    BOOL dark = style == YKThemeDark || style == YKThemeBlack;
    if (style == YKThemeSystem) {
        if (@available(iOS 13.0, *))
            dark = [UIScreen mainScreen].traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
        else
            dark = NO;
    }
    theme->_style = style;
    theme->_dark = dark;
    theme->_classic = [YKStore shared].isClassic;
    if (theme.isClassic) {
        BOOL dark = theme.isDark;
        theme->_background = [YKColor(dark ? 0x24272c : 0xd6dbe2) retain];
        theme->_surface = [YKColor(dark ? 0x353940 : 0xffffff) retain];
        theme->_surfaceHigh = [YKColor(dark ? 0x424750 : 0xebedf1) retain];
        theme->_text = [YKColor(dark ? 0xf4f6fb : 0x151a22) retain];
        theme->_secondaryText = [YKColor(dark ? 0xc4cedb : 0x475975) retain];
        theme->_accent = [YKColor(dark ? 0xaacdf9 : 0x305f98) retain];
        theme->_accentText = [YKColor(dark ? 0x162637 : 0xffffff) retain];
        theme->_divider = [YKColor(dark ? 0x181b20 : 0x9ca6b4) retain];
        theme->_danger = [YKColor(dark ? 0xff9890 : 0xaf2421) retain];
        theme->_scrim = [[UIColor colorWithWhite:0 alpha:0.52] retain];
        UIImage *field = [UIImage imageNamed:dark ? @"classic-field-dark" : @"classic-field"];
        theme->_field = [[field stretchableImageWithLeftCapWidth:15 topCapHeight:16] retain];
        theme->_key = [YKGloss(dark, YKGlossKey) retain];
        theme->_roundKey = [YKGloss(dark, YKGlossRound) retain];
        theme->_addSiteKey = [YKGloss(dark, YKGlossAddSite) retain];
        theme->_pinstripes = [YKPinstripes(dark) retain];
        theme->_searchField = [(dark ? YKDarkSearchWell() : theme->_field) retain];
        theme->_bar = [(dark ? YKGloss(YES, YKGlossBar) : [UIImage imageNamed:@"classic-bar"]) retain];
    } else if (!theme->_dark) {
        theme->_background = [YKColor(0xf8fafd) retain];
        theme->_surface = [YKColor(0xffffff) retain];
        theme->_surfaceHigh = [YKColor(0xe9eef6) retain];
        theme->_text = [YKColor(0x1f1f1f) retain];
        theme->_secondaryText = [YKColor(0x444746) retain];
        theme->_accent = [YKColor(0x0b57d0) retain];
        theme->_accentText = [YKColor(0xffffff) retain];
        theme->_divider = [YKColor(0xd3d7de) retain];
        theme->_danger = [YKColor(0xb3261e) retain];
        theme->_scrim = [[UIColor colorWithWhite:0.0 alpha:0.32] retain];
    } else {
        theme->_background = [YKColor(style == YKThemeBlack ? 0x000000 : 0x1f1f21) retain];
        theme->_surface = [YKColor(style == YKThemeBlack ? 0x0c0c0e : 0x292a2d) retain];
        theme->_surfaceHigh = [YKColor(style == YKThemeBlack ? 0x1a1a1e : 0x444548) retain];
        theme->_text = [YKColor(0xe3e3e3) retain];
        theme->_secondaryText = [YKColor(0xc4c7c5) retain];
        theme->_accent = [YKColor(0xa8c7fa) retain];
        theme->_accentText = [YKColor(0x062e6f) retain];
        theme->_divider = [YKColor(0x55575b) retain];
        theme->_danger = [YKColor(0xf2b8b5) retain];
        theme->_scrim = [[UIColor colorWithWhite:0.0 alpha:0.56] retain];
    }
    return theme;
}

- (void)dealloc {
    [_pinstripes release];
    [_searchField release];
    [_addSiteKey release];
    [_roundKey release];
    [_bar release];
    [_key release];
    [_field release];
    [_background release];
    [_surface release];
    [_surfaceHigh release];
    [_text release];
    [_secondaryText release];
    [_accent release];
    [_accentText release];
    [_divider release];
    [_danger release];
    [_scrim release];
    [super dealloc];
}

- (UIImage *)icon:(NSString *)name color:(UIColor *)color {
    return _classic ? YKClassicIcon(name, color, _dark) : YKIcon(name, color);
}

- (UIColor *)pageBackground { return _pinstripes ?: _background; }
- (UIImage *)addSiteKey { return _addSiteKey; }
- (UIImage *)roundKey { return _roundKey; }
- (UIImage *)barImage { return _bar; }

- (void)styleSearchField:(UITextField *)field radius:(CGFloat)radius {
    if (!_classic) {
        [self styleField:field radius:radius];
        return;
    }
    field.background = _searchField;
    field.backgroundColor = _searchField ? [UIColor clearColor] : _surface;
    field.textColor = _dark ? [UIColor whiteColor] : _text;
    field.layer.cornerRadius = 0;
    field.keyboardAppearance = _dark ? UIKeyboardAppearanceAlert : UIKeyboardAppearanceDefault;
    if ([field respondsToSelector:@selector(setTintColor:)])
        field.tintColor = _dark ? [UIColor whiteColor] : _accent;
}

- (void)styleSearchButton:(UIButton *)button radius:(CGFloat)radius {
    button.layer.cornerRadius = _classic ? 0 : radius;
    button.adjustsImageWhenHighlighted = NO;
    [button setBackgroundImage:_searchField forState:UIControlStateNormal];
    [button setBackgroundImage:_searchField forState:UIControlStateHighlighted];
    button.backgroundColor = _classic ? (_searchField ? [UIColor clearColor] : _surface) : _surfaceHigh;
    button.titleLabel.shadowOffset = CGSizeMake(0, _dark ? -1 : 1);
    UIColor *shadow = _dark ? [UIColor blackColor] : [UIColor whiteColor];
    [button setTitleShadowColor:_classic ? shadow : nil forState:UIControlStateNormal];
    UIColor *titleColor = _classic ? _text : _secondaryText;
    [button setTitleColor:titleColor forState:UIControlStateNormal];
    [button setTitleColor:titleColor forState:UIControlStateHighlighted];
}

- (void)styleField:(UITextField *)field radius:(CGFloat)radius {
    field.background = _field;
    field.backgroundColor = _classic ? (_field ? [UIColor clearColor] : [UIColor whiteColor]) : _surfaceHigh;
    field.textColor = _classic ? YKColor(0x22272d) : _text;
    if ([field respondsToSelector:@selector(setTintColor:)])
        field.tintColor = _classic ? YKColor(0x305f98) : _accent;
    field.layer.cornerRadius = _classic ? 0 : radius;
    field.keyboardAppearance = _classic && _dark ? UIKeyboardAppearanceAlert : UIKeyboardAppearanceDefault;
}

- (void)styleKey:(UIButton *)button radius:(CGFloat)radius {
    button.layer.cornerRadius = _classic ? 7 : radius;
    [button setBackgroundImage:_key forState:UIControlStateNormal];
    [button setBackgroundImage:_key forState:UIControlStateHighlighted];
    button.adjustsImageWhenHighlighted = NO;
    button.titleLabel.shadowOffset = CGSizeMake(0, _dark ? -1 : 1);
    [button setTitleShadowColor:_classic ? (_dark ? [UIColor blackColor] : [UIColor whiteColor]) : nil
                       forState:UIControlStateNormal];
}

- (YKThemeStyle)style { return _style; }
- (BOOL)isDark { return _dark; }
- (UIColor *)background { return _background; }
- (UIColor *)surface { return _surface; }
- (UIColor *)surfaceHigh { return _surfaceHigh; }
- (UIColor *)text { return _text; }
- (UIColor *)secondaryText { return _secondaryText; }
- (UIColor *)accent { return _accent; }
- (UIColor *)accentText { return _accentText; }
- (UIColor *)divider { return _divider; }
- (UIColor *)danger { return _danger; }
- (UIColor *)scrim { return _scrim; }

- (UIFont *)titleFont { return [UIFont boldSystemFontOfSize:28]; }
- (UIFont *)bodyFont { return [UIFont systemFontOfSize:16]; }
- (UIFont *)smallFont { return [UIFont systemFontOfSize:12]; }
- (UIFont *)monoFont { return [UIFont fontWithName:@"JetBrainsMono-Regular" size:12] ?: [UIFont systemFontOfSize:12]; }

@end
