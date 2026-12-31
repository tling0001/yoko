#include <dlfcn.h>
#import <QuartzCore/QuartzCore.h>
#import "yoko_ios/shell/yk_icons.h"
#include "yoko_ios/shell/yk_ui_internal.h"

#import "yoko_ios/shell/yk_browser.h"
#import "yoko_ios/shell/yk_browser_parts.h"
#import "yoko_ios/shell/yk_strings.h"

UIEdgeInsets YKSafeInsets(UIView *view) {
    UIEdgeInsets insets = UIEdgeInsetsZero;
    if ([view respondsToSelector:NSSelectorFromString(@"safeAreaInsets")]) {
        id value = [view valueForKey:@"safeAreaInsets"];
        if ([value isKindOfClass:[NSValue class]])
            insets = [value UIEdgeInsetsValue];
    } else if (view.window && ![UIApplication sharedApplication].statusBarHidden) {
        CGRect frame = [view convertRect:[UIApplication sharedApplication].statusBarFrame fromView:nil];
        // a form sheet can sit entirely below the status bar
        CGRect overlap = CGRectIntersection(view.bounds, frame);
        if (!CGRectIsEmpty(overlap) && CGRectGetMinY(overlap) == CGRectGetMinY(view.bounds))
            insets.top = CGRectGetHeight(overlap);
    }
    return insets;
}

@implementation YKSearchField

// iOS can shrink accessory views to the glyph's intrinsic size
- (CGRect)leftViewRectForBounds:(CGRect)bounds {
    return CGRectMake(0, 0, 44, bounds.size.height);
}

- (CGRect)rightViewRectForBounds:(CGRect)bounds {
    return CGRectMake(bounds.size.width - 44, 0, 44, bounds.size.height);
}

- (CGRect)textRectForBounds:(CGRect)bounds {
    CGFloat left = 44;
    CGFloat right = self.rightViewMode == UITextFieldViewModeAlways ? 44 : 12;
    return CGRectMake(left, 0, MAX(0, bounds.size.width - left - right), bounds.size.height);
}

- (CGRect)editingRectForBounds:(CGRect)bounds {
    CGFloat right = self.rightView || self.clearButtonMode != UITextFieldViewModeNever ? 44 : 12;
    return CGRectMake(44, 0, MAX(0, bounds.size.width - 44 - right), bounds.size.height);
}

- (CGRect)placeholderRectForBounds:(CGRect)bounds {
    return self.isEditing ? [self editingRectForBounds:bounds] : [self textRectForBounds:bounds];
}

// iOS 5 has no attributedPlaceholder
- (void)drawPlaceholderInRect:(CGRect)rect {
    CGFloat alpha = self.keyboardAppearance == UIKeyboardAppearanceAlert ? 1 : 0.70;
    [[self.textColor colorWithAlphaComponent:alpha] set];
    rect.origin.y += floor((rect.size.height - self.font.lineHeight) / 2);
    [self.placeholder drawInRect:rect withFont:self.font lineBreakMode:NSLineBreakByTruncatingTail
                       alignment:NSTextAlignmentLeft];
}

@end

@interface YKNavigationController : UINavigationController
@end

@implementation YKNavigationController

// iOS 6 form sheets otherwise keep the keyboard when search resigns focus
- (BOOL)disablesAutomaticKeyboardDismissal {
    return NO;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return [self.topViewController supportedInterfaceOrientations];
}

- (UIViewController *)childViewControllerForStatusBarStyle {
    return self.topViewController;
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return [self.topViewController shouldAutorotateToInterfaceOrientation:orientation];
}

@end

UINavigationController *YKInNavigation(UIViewController *root, YKTheme *theme) {
    UINavigationController *navigation =
        [[[YKNavigationController alloc] initWithRootViewController:root] autorelease];
    navigation.navigationBarHidden = YES;
    navigation.view.backgroundColor = theme.background;
    return navigation;
}

@implementation YKScreenController {
    UINavigationBar *_bar;
    UIButton *_back;
    UILabel *_heading;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return [self.browser supportedInterfaceOrientations];
}

// iOS 5 asks the presented controller separately and defaults to portrait
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)orientation {
    return [self.browser shouldAutorotateToInterfaceOrientation:orientation];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _content = [[[UIView alloc] initWithFrame:self.view.bounds] autorelease];
    [self.view addSubview:_content];
    _back = [UIButton buttonWithType:UIButtonTypeCustom];
    _back.layer.cornerRadius = 22;
    [_back addTarget:self action:@selector(doneTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_back];
    _heading = [[[UILabel alloc] init] autorelease];
    _heading.font = [UIFont boldSystemFontOfSize:20];
    _heading.adjustsFontSizeToFitWidth = YES;
    _heading.backgroundColor = [UIColor clearColor];
    [self.view addSubview:_heading];
    _actionButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _actionButton.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    _actionButton.titleLabel.adjustsFontSizeToFitWidth = YES;
    _actionButton.layer.cornerRadius = 20;
    _actionButton.hidden = YES;
    [self.view addSubview:_actionButton];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(themeChanged:)
                                                 name:YKThemeDidChangeNotification object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect area = UIEdgeInsetsInsetRect(self.view.bounds, YKSafeInsets(self.view));
    if (self.theme.isClassic) {
        _bar.frame = CGRectMake(area.origin.x, area.origin.y, area.size.width, 44);
        _actionButton.frame = CGRectMake(CGRectGetMaxX(area) - 92, area.origin.y + 6, 84, 32);
        _content.frame = CGRectMake(area.origin.x, area.origin.y + 44, area.size.width, MAX(0, area.size.height - 44));
        return;
    }
    CGFloat x = area.origin.x + 12;
    CGFloat y = area.origin.y + 6;
    CGFloat action = _actionButton.hidden ? 0 : MIN(112, area.size.width * 0.31);
    _back.frame = CGRectMake(x, y, 44, 44);
    _heading.frame = CGRectMake(x + 56, y, MAX(0, area.size.width - 88 - action), 44);
    _actionButton.frame = CGRectMake(CGRectGetMaxX(area) - 12 - action, y + 2, action, 40);
    _content.frame = CGRectMake(area.origin.x, y + 50, area.size.width, MAX(0, area.size.height - 56));
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return [self.browser preferredStatusBarStyle];
}

- (YKTheme *)theme {
    return _browser.theme;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applyTheme];
}

- (void)themeChanged:(NSNotification *)notification {
    [self applyTheme];
}

- (void)applyTheme {
    YKTheme *theme = self.theme;
    self.view.backgroundColor = theme.background;
    if ([self respondsToSelector:@selector(setNeedsStatusBarAppearanceUpdate)])
        [self setNeedsStatusBarAppearanceUpdate];
    if (theme.isClassic && !_bar) {
        _bar = [[[UINavigationBar alloc] initWithFrame:CGRectZero] autorelease];
        _bar.translucent = NO;
        UINavigationItem *item = [[[UINavigationItem alloc] initWithTitle:self.title] autorelease];
        [_bar pushNavigationItem:item animated:NO];
        [self.view insertSubview:_bar belowSubview:_actionButton];
    }
    _bar.hidden = !theme.isClassic;
    _heading.hidden = _back.hidden = theme.isClassic;
    if (theme.isClassic) {
        _bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        _bar.topItem.title = self.title;
        _bar.topItem.leftBarButtonItem = [[[UIBarButtonItem alloc] initWithTitle:YKText(@"Back")
            style:UIBarButtonItemStyleBordered target:self action:@selector(doneTapped)] autorelease];
        // iOS 7 dropped the shaded background from the system bar
        BOOL custom = theme.isDark || [_bar respondsToSelector:@selector(setBarTintColor:)];
        [_bar setBackgroundImage:custom ? theme.barImage : nil forBarMetrics:UIBarMetricsDefault];
    }
    [self.view setNeedsLayout];
    _heading.text = self.title;
    _heading.textColor = theme.text;
    _back.accessibilityLabel = YKText(@"Back");
    [_back setImage:YKIcon(@"back", theme.text) forState:UIControlStateNormal];
    _back.backgroundColor = theme.surfaceHigh;
    [theme styleKey:_actionButton radius:20];
    _actionButton.backgroundColor = theme.isClassic ? [UIColor clearColor] : theme.surfaceHigh;
    [_actionButton setTitleColor:theme.accent forState:UIControlStateNormal];
    [_actionButton setTitleColor:theme.secondaryText forState:UIControlStateDisabled];
}

- (void)closeSettings:(void (^)(void))completion {
    [self.navigationController.view endEditing:YES];
    if (self.theme.isClassic || self.navigationController.modalPresentationStyle == UIModalPresentationFormSheet) {
        [self dismissViewControllerAnimated:!YKReducedMotion() completion:completion];
        return;
    }
    YKSettingsTransition(self.view.window, NO, NO);
    [self dismissViewControllerAnimated:NO completion:completion];
}

- (void)doneTapped {
    if (self.navigationController.isBeingDismissed)
        return;
    if (_settingsMotion && !self.theme.isClassic) {
        if (self.navigationController.viewControllers.count > 1) {
            YKSettingsTransition(self.navigationController.view, NO, YES);
            [self.navigationController popViewControllerAnimated:NO];
        } else {
            [self closeSettings:nil];
        }
        return;
    }
    if (self.navigationController.viewControllers.count > 1)
        [self.navigationController popViewControllerAnimated:!YKReducedMotion()];
    else
        [self dismissViewControllerAnimated:!YKReducedMotion() completion:nil];
}

@end

@interface YKListTable : UITableView
@end

@implementation YKListTable

- (BOOL)touchesShouldCancelInContentView:(UIView *)view {
    // iOS 6 otherwise leaves vertical drags with the control under the finger
    if ([view isKindOfClass:[UIControl class]] && ![view isKindOfClass:[UITextField class]])
        return YES;
    return [super touchesShouldCancelInContentView:view];
}

@end

@implementation YKTableController {
    UILabel *_emptyLabel;
    UITableViewStyle _style;
}

- (instancetype)initWithBrowser:(YKBrowserController *)browser style:(UITableViewStyle)style {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        self.browser = browser;
        _style = style;
    }
    return self;
}

- (void)dealloc {
    _tableView.delegate = nil;
    _tableView.dataSource = nil;
    [_emptyLabel release];
    [super dealloc];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _tableView = [[[YKListTable alloc] initWithFrame:self.content.bounds style:_style] autorelease];
    _tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _tableView.backgroundView = nil;
    _tableView.dataSource = (id<UITableViewDataSource>)self;
    _tableView.delegate = self;
    [self.content addSubview:_tableView];
    self.tableView.backgroundColor = [self theme].background;
    self.tableView.separatorColor = [self theme].divider;
    self.tableView.tableFooterView = [[[UIView alloc] initWithFrame:CGRectZero] autorelease];
    if ([self.tableView respondsToSelector:@selector(setSeparatorInset:)])
        self.tableView.separatorInset = UIEdgeInsetsZero;
}

- (void)applyTheme {
    [super applyTheme];
    YKTheme *theme = [self theme];
    self.tableView.backgroundColor = _style == UITableViewStyleGrouped ? theme.pageBackground : theme.background;
    self.tableView.separatorColor = theme.divider;
    if (_emptyLabel) {
        _emptyLabel.textColor = theme.secondaryText;
        _emptyLabel.backgroundColor = self.tableView.backgroundColor;
    }
    [self.tableView reloadData];
}

- (void)setEmptyText:(NSString *)text {
    if (!_emptyLabel) {
        _emptyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _emptyLabel.textAlignment = NSTextAlignmentCenter;
        _emptyLabel.numberOfLines = 2;
        _emptyLabel.font = [UIFont systemFontOfSize:14];
        self.tableView.backgroundView = _emptyLabel;
    }
    _emptyLabel.text = text;
    _emptyLabel.textColor = [self theme].secondaryText;
    _emptyLabel.backgroundColor = self.tableView.backgroundColor;
    // the label also paints the table behind grouped rows on iOS 6
    _emptyLabel.userInteractionEnabled = NO;
}

@end

BOOL YKReducedMotion(void) {
    // ios 5 and 6 have no reduce motion preference
    static BOOL (*reduce)(void) = (BOOL (*)(void))dlsym(RTLD_DEFAULT, "UIAccessibilityIsReduceMotionEnabled");
    return reduce && reduce();
}

void YKSettingsTransition(UIView *host, BOOL opening, BOOL nested) {
    if (!host || YKReducedMotion())
        return;
    // iOS 5 has no transitioning delegate for modal presentations
    CATransition *transition = [CATransition animation];
    transition.type = nested ? kCATransitionPush : (opening ? kCATransitionMoveIn : kCATransitionReveal);
    transition.subtype = nested ? (opening ? kCATransitionFromRight : kCATransitionFromLeft)
                                : (opening ? kCATransitionFromTop : kCATransitionFromBottom);
    transition.duration = opening ? 0.32 : 0.24;
    transition.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.05 :0.7 :0.1 :1];
    [host.layer addAnimation:transition forKey:@"yk.settings"];
}

void YKEnter(UIView *view, CGFloat offset) {
    if (YKReducedMotion())
        return;
    CABasicAnimation *motion = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    motion.fromValue = @(offset);
    motion.toValue = @0;
    motion.duration = 0.32;
    motion.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.05 :0.7 :0.1 :1];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0;
    fade.toValue = @(view.alpha);
    fade.duration = 0.20;
    [view.layer addAnimation:fade forKey:@"yk.fade"];
    [view.layer addAnimation:motion forKey:@"yk.enter"];
}

@implementation YKToggle {
    UISwitch *_native;
    UIView *_track;
    UIView *_thumb;
    YKTheme *_theme;
}

- (instancetype)initWithTheme:(YKTheme *)theme {
    self = [super initWithFrame:CGRectMake(0, 0, 52, 44)];
    if (!self)
        return nil;
    _theme = [theme retain];
    if (theme.isClassic) {
        _native = [[[UISwitch alloc] initWithFrame:CGRectZero] autorelease];
        [_native sizeToFit];
        self.frame = _native.bounds;
        [_native addTarget:self action:@selector(nativeChanged) forControlEvents:UIControlEventValueChanged];
        [self addSubview:_native];
        return self;
    }
    _track = [[UIView alloc] initWithFrame:CGRectMake(0, 6, 52, 32)];
    _track.userInteractionEnabled = NO;
    _track.layer.cornerRadius = 16;
    _track.layer.borderColor = theme.secondaryText.CGColor;
    [self addSubview:_track];
    _thumb = [[UIView alloc] initWithFrame:CGRectZero];
    _thumb.userInteractionEnabled = NO;
    [_track addSubview:_thumb];
    self.isAccessibilityElement = YES;
    [self addTarget:self action:@selector(flip) forControlEvents:UIControlEventTouchUpInside];
    return self;
}

- (void)dealloc {
    [_theme release];
    [_thumb release];
    [_track release];
    [super dealloc];
}

- (void)nativeChanged {
    _on = _native.on;
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

- (void)setAccessibilityLabel:(NSString *)label {
    [super setAccessibilityLabel:label];
    _native.accessibilityLabel = label;
}

- (void)setOn:(BOOL)on {
    _on = on;
    if (_native) {
        _native.on = on;
        return;
    }
    _track.backgroundColor = on ? _theme.accent : _theme.surfaceHigh;
    _track.layer.borderWidth = on ? 0 : 2;
    _thumb.backgroundColor = on ? _theme.accentText : _theme.secondaryText;
    _thumb.layer.cornerRadius = 12;
    _thumb.bounds = CGRectMake(0, 0, 24, 24);
    _thumb.center = CGPointMake(on ? 36 : 16, 16);
    _thumb.transform = on ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.75, 0.75);
    self.accessibilityValue = on ? YKText(@"On") : YKText(@"Off");
    self.accessibilityTraits = UIAccessibilityTraitButton | (on ? UIAccessibilityTraitSelected : 0);
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    if (_native) {
        _native.enabled = enabled;
        return;
    }
    self.alpha = enabled ? 1 : 0.4;
    if (!enabled)
        self.accessibilityTraits |= UIAccessibilityTraitNotEnabled;
}

- (void)flip {
    [UIView animateWithDuration:YKReducedMotion() ? 0 : 0.18
                          delay:0 options:UIViewAnimationOptionBeginFromCurrentState |
                                          UIViewAnimationOptionAllowUserInteraction
                     animations:^{ self.on = !_on; } completion:nil];
    [self sendActionsForControlEvents:UIControlEventValueChanged];
}

@end

@implementation YKPopup {
    UILabel *_symbol;
    UIScrollView *_panel;
    UILabel *_heading;
    UILabel *_message;
    NSMutableArray *_buttons;
    void (^_completion)(NSInteger);
    NSInteger _selected;
    BOOL _positioned;
    UITextField *_address;
    UITextField *_name;
    CGRect _keyboard;
    NSString *(^_save)(NSString *, NSString *);
}

+ (instancetype)showIn:(UIView *)host theme:(YKTheme *)theme title:(NSString *)title
       message:(NSString *)message actions:(NSArray *)actions selected:(NSInteger)selected
   destructive:(BOOL)destructive completion:(void (^)(NSInteger))completion {
    return [self showIn:host theme:theme title:title message:message actions:actions selected:selected
     destructive:destructive completion:completion save:nil];
}

+ (void)addSiteIn:(UIView *)host theme:(YKTheme *)theme
             save:(NSString *(^)(NSString *, NSString *))save {
    [self showIn:host theme:theme title:YKText(@"Add site") message:nil actions:@[YKText(@"Add")]
        selected:-1 destructive:NO completion:nil save:save];
}

+ (instancetype)showIn:(UIView *)host theme:(YKTheme *)theme title:(NSString *)title
       message:(NSString *)message actions:(NSArray *)actions selected:(NSInteger)selected
   destructive:(BOOL)destructive completion:(void (^)(NSInteger))completion
          save:(NSString *(^)(NSString *, NSString *))save {
    YKPopup *popup = [[[self alloc] initWithFrame:host.bounds] autorelease];
    popup->_completion = [completion copy];
    popup->_selected = selected;
    popup.accessibilityViewIsModal = YES;
    popup.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    popup.backgroundColor = theme.scrim;
    [popup addTarget:popup action:@selector(cancel) forControlEvents:UIControlEventTouchUpInside];
    UIScrollView *panel = [[UIScrollView alloc] initWithFrame:CGRectZero];
    popup->_panel = panel;
    panel.backgroundColor = theme.surface;
    panel.layer.cornerRadius = theme.isClassic ? 10 : 26;
    if (theme.isClassic) {
        panel.layer.borderWidth = 1;
        panel.layer.borderColor = theme.divider.CGColor;
    }
    [popup addSubview:panel];
    popup->_heading = [[UILabel alloc] initWithFrame:CGRectZero];
    popup->_message = [[UILabel alloc] initWithFrame:CGRectZero];
    for (UILabel *label in @[ popup->_heading, popup->_message ]) {
        label.backgroundColor = [UIColor clearColor];
        label.numberOfLines = 0;
        [panel addSubview:label];
    }
    popup->_heading.text = title;
    popup->_heading.font = [UIFont boldSystemFontOfSize:21];
    popup->_heading.textColor = theme.text;
    popup->_message.text = message;
    popup->_message.font = theme.bodyFont;
    popup->_message.textColor = theme.secondaryText;
    if (save) {
        popup->_save = [save copy];
        popup->_message.textColor = theme.danger;
        popup->_address = [[[UITextField alloc] initWithFrame:CGRectZero] autorelease];
        popup->_name = [[[UITextField alloc] initWithFrame:CGRectZero] autorelease];
        popup->_address.keyboardType = UIKeyboardTypeURL;
        popup->_address.autocapitalizationType = UITextAutocapitalizationTypeNone;
        popup->_address.returnKeyType = UIReturnKeyNext;
        popup->_name.returnKeyType = UIReturnKeyDone;
        for (UITextField *field in @[popup->_address, popup->_name]) {
            field.delegate = popup;
            field.placeholder = field == popup->_address ? YKText(@"Site address") : YKText(@"Name");
            field.accessibilityLabel = field.placeholder;
            [theme styleField:field radius:12];
            field.font = theme.bodyFont;
            field.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
            field.autocorrectionType = UITextAutocorrectionTypeNo;
            field.clearButtonMode = UITextFieldViewModeWhileEditing;
            field.leftView = [[[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 1)] autorelease];
            field.leftViewMode = UITextFieldViewModeAlways;
            [panel addSubview:field];
        }
        [[NSNotificationCenter defaultCenter] addObserver:popup selector:@selector(keyboardChanged:)
                                                     name:UIKeyboardWillChangeFrameNotification object:nil];
    }
    popup->_buttons = [[NSMutableArray alloc] init];
    for (NSUInteger i = 0; i <= actions.count; ++i) {
        BOOL cancel = i == actions.count;
        BOOL checked = !cancel && (NSInteger)i == selected;
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.tag = cancel ? -1 : (NSInteger)i;
        button.titleLabel.font = theme.bodyFont;
        button.titleLabel.numberOfLines = 2;
        button.layer.cornerRadius = 17;
        button.backgroundColor = checked ? theme.accent : theme.surfaceHigh;
        UIColor *ink = checked ? theme.accentText : (cancel ? theme.accent : theme.text);
        UIColor *titleColor = destructive && !cancel ? theme.danger : ink;
        button.tintColor = ink;
        button.adjustsImageWhenHighlighted = NO;
        [button setTitleColor:titleColor forState:UIControlStateNormal];
        [button setTitleColor:titleColor forState:UIControlStateHighlighted];
        NSString *dismiss = actions.count ? YKText(@"Cancel") : YKText(@"Done");
        id action = cancel ? dismiss : [actions objectAtIndex:i];
        NSDictionary *item = [action isKindOfClass:[NSDictionary class]] ? action : nil;
        button.titleLabel.backgroundColor = [UIColor clearColor];
        [button setTitle:item ? [item objectForKey:@"title"] : action forState:UIControlStateNormal];
        if ([item objectForKey:@"hint"]) {
            button.alpha = 0.65;
            button.accessibilityHint = [item objectForKey:@"hint"];
        }
        if (item) {
            button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
            button.contentEdgeInsets = UIEdgeInsetsMake(0, 18, 0, 18);
            button.titleEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 0);
            UIImage *image = [item objectForKey:@"image"];
            if (!image && [item objectForKey:@"icon"])
                image = YKProviderLogo([item objectForKey:@"icon"], theme.isClassic);
            button.imageView.contentMode = UIViewContentModeScaleAspectFit;
            if ([image isKindOfClass:[UIImage class]]) {
                [button setImage:image forState:UIControlStateNormal];
                [button setImage:image forState:UIControlStateHighlighted];
            }
        }
        if (save) {
            button.layer.cornerRadius = 22;
            button.backgroundColor = cancel ? theme.surfaceHigh : theme.accent;
            [button setTitleColor:cancel ? theme.text : theme.accentText forState:UIControlStateNormal];
        }
        if (checked) {
            button.accessibilityTraits |= UIAccessibilityTraitSelected;
            if (!item) {
                [button setImage:YKIcon(@"check", ink) forState:UIControlStateNormal];
                button.imageEdgeInsets = UIEdgeInsetsMake(0, -12, 0, 0);
            }
        }
        if (theme.isClassic && !checked && !(save && !cancel)) {
            [theme styleKey:button radius:17];
            button.titleLabel.font = [UIFont boldSystemFontOfSize:16];
        } else if (theme.isClassic) {
            button.layer.cornerRadius = 7;
        }
        [button addTarget:popup action:@selector(choose:) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:button];
        [popup->_buttons addObject:button];
    }
    [host addSubview:popup];
    [popup setNeedsLayout];
    [popup layoutIfNeeded];
    if (!theme.isClassic)
        YKEnter(panel, 14);
    if (!YKReducedMotion()) {
        popup.alpha = 0;
        [UIView animateWithDuration:0.22 animations:^{ popup.alpha = 1; }];
    }
    [popup->_address becomeFirstResponder];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, title.length ? (id)popup->_heading : [popup->_buttons objectAtIndex:0]);
    return popup;
}

- (void)setMonospacedSymbol:(NSString *)symbol {
    if (!_symbol) {
        _symbol = [[[UILabel alloc] initWithFrame:CGRectZero] autorelease];
        _symbol.backgroundColor = [UIColor clearColor];
        _symbol.textAlignment = NSTextAlignmentCenter;
        _symbol.font = [UIFont fontWithName:@"JetBrainsMono-Regular" size:60] ?:
                       [UIFont fontWithName:@"Courier" size:60];
        _symbol.textColor = _heading.textColor;
        _symbol.isAccessibilityElement = NO;
        [_panel addSubview:_symbol];
    }
    _symbol.text = symbol;
    [self setNeedsLayout];
}

- (void)updateMessage:(NSString *)message {
    if ([_message.text isEqualToString:message])
        return;
    _message.text = message;
    [self setNeedsLayout];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _address.delegate = nil;
    _name.delegate = nil;
    [_save release];
    [_completion release];
    [_panel release];
    [_heading release];
    [_message release];
    [_buttons release];
    [super dealloc];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect area = UIEdgeInsetsInsetRect(self.bounds, YKSafeInsets(self));
    CGRect keyboard = [self convertRect:_keyboard fromView:nil];
    if (_save && CGRectIntersectsRect(area, keyboard))
        area.size.height = MAX(60, CGRectGetMinY(keyboard) - area.origin.y);
    CGFloat width = MIN(380, area.size.width - 32);
    CGFloat y = 12;
    if (_symbol) {
        _symbol.frame = CGRectMake(0, y, width, 80);
        y += 80;
    }
    for (UILabel *label in @[ _heading, _message ]) {
        if (!label.text.length) {
            label.frame = CGRectZero;
            continue;
        }
        CGFloat height = [label sizeThatFits:CGSizeMake(width - 48, CGFLOAT_MAX)].height;
        label.frame = CGRectMake(24, y + 8, width - 48, height);
        y += height + 16;
    }
    if (_save) {
        _address.frame = CGRectMake(20, y, width - 40, 44);
        _name.frame = CGRectOffset(_address.frame, 0, 52);
        y += 108;
        CGFloat half = floor((width - 48) / 2);
        for (UIButton *button in _buttons)
            button.frame = CGRectMake(button.tag < 0 ? 20 : 28 + half, y, half, 44);
        y += 56;
    } else {
        for (UIButton *button in _buttons) {
            if (button.tag < 0)
                y += 6;
            button.frame = CGRectMake(12, y, width - 24, 50);
            y += 54;
        }
    }
    CGFloat height = MIN(y + 8, area.size.height - (_save ? 12 : 48));
    _panel.frame = CGRectMake(CGRectGetMidX(area) - width / 2, CGRectGetMidY(area) - height / 2,
                              width, height);
    _panel.contentSize = CGSizeMake(width, y + 8);
    if (!_positioned && _selected >= 0 && _selected < (NSInteger)_buttons.count) {
        UIButton *choice = [_buttons objectAtIndex:_selected];
        [_panel scrollRectToVisible:choice.frame animated:NO];
        _positioned = YES;
    }
}

- (void)keyboardChanged:(NSNotification *)note {
    _keyboard = [[note.userInfo objectForKey:UIKeyboardFrameEndUserInfoKey] CGRectValue];
    NSTimeInterval duration = [[note.userInfo objectForKey:UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    [self setNeedsLayout];
    [UIView animateWithDuration:YKReducedMotion() ? 0 : duration delay:0
                       options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self layoutIfNeeded];
        UITextField *field = _name.isFirstResponder ? _name : _address;
        [_panel scrollRectToVisible:field.frame animated:NO];
    } completion:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)field {
    if (field == _address)
        [_name becomeFirstResponder];
    else
        [self choose:[_buttons objectAtIndex:0]];
    return NO;
}

- (void)choose:(UIButton *)sender {
    if (!self.enabled)
        return;
    if (_save && sender && sender.tag == 0) {
        NSString *error = _save(_address.text, _name.text);
        if (error) {
            _message.text = error;
            [self setNeedsLayout];
            [self layoutIfNeeded];
            [_panel scrollRectToVisible:CGRectUnion(_message.frame, _address.frame) animated:NO];
            UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, error);
            return;
        }
    }
    self.enabled = NO;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self endEditing:YES];
    _panel.userInteractionEnabled = NO;
    NSInteger index = sender ? sender.tag : -1;
    [UIView animateWithDuration:YKReducedMotion() ? 0 : 0.20 delay:0
                       options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn
                    animations:^{
        self.alpha = 0;
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
        if (_completion)
            _completion(index);
        UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, nil);
    }];
}

- (void)cancel {
    [self choose:nil];
}

- (BOOL)accessibilityPerformEscape {
    [self cancel];
    return YES;
}

@end
