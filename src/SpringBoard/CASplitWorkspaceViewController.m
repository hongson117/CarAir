#import "CASplitWorkspaceViewController.h"
#import "CASceneHostView.h"
#import "CAAppLauncher.h"
#import "CAPrefs.h"
#import "CALogger.h"

@interface CASplitWorkspaceViewController ()
@property (nonatomic, assign, readwrite) CAWorkspaceMode mode;
@property (nonatomic, copy, readwrite) NSString *activeSingleBundleID;
@property (nonatomic, copy, readwrite) NSString *leftBundleID;
@property (nonatomic, copy, readwrite) NSString *rightBundleID;
@property (nonatomic, assign, readwrite) CGFloat splitRatio;

// Home Grid
@property (nonatomic, strong) UIView *homeGridContainer;
@property (nonatomic, strong) UIScrollView *homeGridScroll;

// Scene Host Panes
@property (nonatomic, strong) CASceneHostView *leftPane;
@property (nonatomic, strong) CASceneHostView *rightPane;

// Divider & Controls
@property (nonatomic, strong) UIView *dividerTouchBar;
@property (nonatomic, strong) UIView *dividerLine;
@property (nonatomic, strong) UIView *controlPill;
@property (nonatomic, strong) UIButton *swapButton;
@property (nonatomic, strong) UIButton *ratioButton;
@property (nonatomic, strong) UIButton *pickerButton;
@property (nonatomic, assign) CGFloat panStartRatio;

// Inline App Picker Modal
@property (nonatomic, strong) UIView *pickerBackdrop;
@property (nonatomic, assign) BOOL pickingRightSide;
@end

@implementation CASplitWorkspaceViewController

- (BOOL)_canShowWhileLocked {
    return YES;
}

- (NSString *)preferredMapBundleID {
    NSString *prefRight = [CAPrefs shared].rightBundleID;
    if (prefRight.length && [[CAAppLauncher shared] isAppInstalled:prefRight]) {
        return prefRight;
    }
    if ([[CAAppLauncher shared] isAppInstalled:@"com.waze.iphone"]) return @"com.waze.iphone";
    if ([[CAAppLauncher shared] isAppInstalled:@"com.google.Maps"]) return @"com.google.Maps";
    return @"com.apple.Maps";
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.05 green:0.05 blue:0.07 alpha:1.0];
    self.view.clipsToBounds = YES;

    _splitRatio = [CAPrefs shared].splitRatio;
    _leftBundleID = [CAPrefs shared].leftBundleID;
    _rightBundleID = [self preferredMapBundleID];

    [self buildHomeGridUI];
    [self buildScenePanesUI];
    [self showHomeGrid];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handlePrefsChanged)
                                                 name:kCAPrefsChangedNotification
                                               object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self teardownAllHostedScenesAndRestore:YES];
}

- (void)setTargetDisplayConfiguration:(FBSDisplayConfiguration *)targetDisplayConfiguration {
    _targetDisplayConfiguration = targetDisplayConfiguration;
    self.leftPane.targetDisplayConfiguration = targetDisplayConfiguration;
    self.rightPane.targetDisplayConfiguration = targetDisplayConfiguration;
}

- (void)handlePrefsChanged {
    CGFloat newRatio = [CAPrefs shared].splitRatio;
    BOOL ratioChanged = (fabs(newRatio - self.splitRatio) > 0.005);
    self.splitRatio = newRatio;
    [self reloadHomeGridIcons];
    if (self.mode == CAWorkspaceModeSplitScreen || self.mode == CAWorkspaceModeSingleApp) {
        if (ratioChanged) {
            [self layoutWorkspaceAnimated:YES];
        } else {
            [self.leftPane refreshSceneGeometryForce:YES];
            [self.rightPane refreshSceneGeometryForce:YES];
        }
    }
}

#pragma mark - Clean OEM Home Grid (Zero Clutter Banners)

- (void)buildHomeGridUI {
    _homeGridContainer = [[UIView alloc] initWithFrame:self.view.bounds];
    _homeGridContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _homeGridContainer.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:1.0];

    _homeGridScroll = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    _homeGridScroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _homeGridScroll.showsHorizontalScrollIndicator = NO;
    _homeGridScroll.showsVerticalScrollIndicator = NO;
    _homeGridScroll.alwaysBounceVertical = YES;

    [_homeGridContainer addSubview:_homeGridScroll];
    [self.view addSubview:_homeGridContainer];

    [self reloadHomeGridIcons];
}

- (void)reloadHomeGridIcons {
    if (!self.homeGridScroll) return;
    for (UIView *sub in self.homeGridScroll.subviews) {
        [sub removeFromSuperview];
    }

    NSArray<CAAppEntry *> *apps = [[CAAppLauncher shared] bridgedAppEntries];
    CGFloat w = MAX(self.view.bounds.size.width, 520.0);
    CGFloat h = MAX(self.view.bounds.size.height, 320.0);
    NSInteger cols = (w >= 640.0) ? 5 : 4;
    CGFloat cellW = floor((w - 28.0) / cols);
    CGFloat cellH = MAX(110.0, floor((h - 24.0) * 0.48));

    for (NSUInteger i = 0; i < apps.count; i++) {
        CAAppEntry *entry = apps[i];
        NSInteger row = (NSInteger)(i / cols);
        NSInteger col = (NSInteger)(i % cols);

        UIControl *tile = [[UIControl alloc] initWithFrame:CGRectMake(14.0 + col * cellW, 14.0 + row * cellH, cellW, cellH)];
        tile.accessibilityIdentifier = entry.bundleID;
        [tile addTarget:self action:@selector(handleHomeAppTileTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake((cellW - 60.0) * 0.5, 10.0, 60.0, 60.0)];
        iv.image = entry.icon;
        iv.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1.0];
        iv.layer.cornerRadius = 14.0;
        iv.clipsToBounds = YES;
        iv.userInteractionEnabled = NO;

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(4.0, 75.0, cellW - 8.0, 20.0)];
        lbl.text = entry.displayName;
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.userInteractionEnabled = NO;

        [tile addSubview:iv];
        [tile addSubview:lbl];
        [self.homeGridScroll addSubview:tile];
    }

    NSInteger totalRows = (NSInteger)((apps.count + cols - 1) / cols);
    self.homeGridScroll.contentSize = CGSizeMake(w, MAX(totalRows * cellH + 20.0, h));
}

- (void)handleQuickSplitTapped {
    [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:[self preferredMapBundleID]];
}

- (void)handleHomeAppTileTapped:(UIControl *)sender {
    NSString *bid = sender.accessibilityIdentifier;
    if (bid.length) {
        [self openSingleApp:bid];
    }
}

#pragma mark - Split & Single Panes

- (void)buildScenePanesUI {
    _leftPane = [[CASceneHostView alloc] initWithFrame:CGRectZero];
    _leftPane.targetDisplayConfiguration = self.targetDisplayConfiguration;
    _leftPane.hidden = YES;

    _rightPane = [[CASceneHostView alloc] initWithFrame:CGRectZero];
    _rightPane.targetDisplayConfiguration = self.targetDisplayConfiguration;
    _rightPane.hidden = YES;

    _dividerTouchBar = [[UIView alloc] initWithFrame:CGRectZero];
    _dividerTouchBar.backgroundColor = [UIColor clearColor];
    _dividerTouchBar.hidden = YES;

    // Minimal OEM / VF8 / iPadOS vertical grab handle capsule (drag to resize, double-tap to swap Left <-> Right)
    _dividerLine = [[UIView alloc] initWithFrame:CGRectZero];
    _dividerLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.42];
    _dividerLine.layer.cornerRadius = 2.0;
    [_dividerTouchBar addSubview:_dividerLine];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDividerPan:)];
    [_dividerTouchBar addGestureRecognizer:pan];

    UITapGestureRecognizer *dblTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(swapSplitPanes)];
    dblTap.numberOfTapsRequired = 2;
    [_dividerTouchBar addGestureRecognizer:dblTap];

    _controlPill = [[UIView alloc] initWithFrame:CGRectZero];
    _controlPill.hidden = YES;

    [self.view addSubview:_leftPane];
    [self.view addSubview:_rightPane];
    [self.view addSubview:_dividerTouchBar];
}

- (UIButton *)makePillButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightBold];
    btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    btn.layer.cornerRadius = 15.0;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self reloadHomeGridIcons];
    [self layoutWorkspaceAnimated:NO];
}

- (void)layoutWorkspaceAnimated:(BOOL)animated {
    CGRect b = self.view.bounds;
    if (b.size.width < 50 || b.size.height < 50) return;

    void (^applyFrames)(void) = ^{
        self.homeGridContainer.frame = b;

        if (self.mode == CAWorkspaceModeSingleApp) {
            self.leftPane.frame = CGRectInset(b, 2.0, 2.0);
        } else if (self.mode == CAWorkspaceModeSplitScreen) {
            CGFloat pad = 3.0;
            CGFloat gap = 10.0;
            CGFloat usableW = b.size.width - (pad * 2.0) - gap;
            CGFloat leftW = floor(usableW * self.splitRatio);
            CGFloat rightW = usableW - leftW;
            CGFloat h = b.size.height - (pad * 2.0);

            self.leftPane.frame = CGRectMake(pad, pad, leftW, h);
            CGFloat divX = pad + leftW;
            self.dividerTouchBar.frame = CGRectMake(divX - 8.0, 0, gap + 16.0, b.size.height);
            self.dividerLine.frame = CGRectMake((self.dividerTouchBar.bounds.size.width - 4.0) * 0.5,
                                                (b.size.height - 46.0) * 0.5, 4.0, 46.0);
            self.rightPane.frame = CGRectMake(divX + gap, pad, rightW, h);
        }
    };

    if (animated) {
        [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:0.3 options:UIViewAnimationOptionCurveEaseInOut animations:applyFrames completion:^(__unused BOOL finished) {
            [self.leftPane refreshSceneGeometryForce:YES];
            [self.rightPane refreshSceneGeometryForce:YES];
        }];
    } else {
        applyFrames();
    }
}

#pragma mark - Mode Switching

- (void)showHomeGrid {
    [self dismissInlinePicker];
    self.mode = CAWorkspaceModeHomeGrid;
    self.homeGridContainer.hidden = NO;
    self.leftPane.hidden = YES;
    self.rightPane.hidden = YES;
    self.dividerTouchBar.hidden = YES;
    self.controlPill.hidden = YES;
    [self reloadHomeGridIcons];
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
}

- (void)openSingleApp:(NSString *)bundleID {
    if (!bundleID.length) return;
    [self dismissInlinePicker];

    if (self.rightPane.hostedScene && ![self.rightPane.bundleID isEqualToString:bundleID]) {
        [self.rightPane teardownHostedSceneAndRestore:YES];
    } else if ([self.rightPane.bundleID isEqualToString:bundleID]) {
        CASceneHostView *tmp = self.leftPane;
        self.leftPane = self.rightPane;
        self.rightPane = tmp;
        [self.rightPane teardownHostedSceneAndRestore:YES];
    }

    self.activeSingleBundleID = bundleID;
    self.mode = CAWorkspaceModeSingleApp;
    self.homeGridContainer.hidden = YES;
    self.leftPane.hidden = NO;
    self.rightPane.hidden = YES;
    self.dividerTouchBar.hidden = YES;
    self.controlPill.hidden = YES;

    [self layoutWorkspaceAnimated:NO];
    [self.leftPane loadAppWithBundleID:bundleID];

    CALogInfo(@"SPLIT", @"Opened single bridged app: %@", bundleID);
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
}

- (void)openSplitScreenWithLeft:(NSString *)leftBundleID right:(NSString *)rightBundleID {
    NSString *lBid = leftBundleID.length ? leftBundleID : [CAPrefs shared].leftBundleID;
    NSString *rBid = rightBundleID.length ? rightBundleID : [self preferredMapBundleID];
    if (![[CAAppLauncher shared] isAppInstalled:rBid]) {
        rBid = [self preferredMapBundleID];
    }
    if ([lBid isEqualToString:rBid]) {
        rBid = [lBid isEqualToString:@"com.google.ios.youtube"] ? [self preferredMapBundleID] : @"com.google.ios.youtube";
    }

    [self dismissInlinePicker];
    self.leftBundleID = lBid;
    self.rightBundleID = rBid;
    self.splitRatio = [CAPrefs shared].splitRatio;
    self.mode = CAWorkspaceModeSplitScreen;

    self.homeGridContainer.hidden = YES;
    self.leftPane.hidden = NO;
    self.rightPane.hidden = NO;
    self.dividerTouchBar.hidden = NO;
    self.controlPill.hidden = YES;
    [self.view bringSubviewToFront:self.dividerTouchBar];

    [self layoutWorkspaceAnimated:NO];
    [self.leftPane loadAppWithBundleID:lBid];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.mode == CAWorkspaceModeSplitScreen) {
            [self.rightPane loadAppWithBundleID:rBid];
        }
    });

    CALogInfo(@"SPLIT", @"Opened Split-Screen: Left=%@ | Right=%@ (ratio=%.2f)", lBid, rBid, self.splitRatio);
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
}

- (void)focusOrSplitWithWazeApp {
    NSString *wazeBid = [[CAAppLauncher shared] isAppInstalled:@"com.waze.iphone"]
        ? @"com.waze.iphone" : [self preferredMapBundleID];

    if (self.mode == CAWorkspaceModeHomeGrid) {
        [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:wazeBid];
        return;
    }
    if (self.mode == CAWorkspaceModeSingleApp) {
        if ([self.activeSingleBundleID isEqualToString:wazeBid]) {
            [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:wazeBid];
        } else {
            [self openSplitScreenWithLeft:(self.activeSingleBundleID ?: [CAPrefs shared].leftBundleID) right:wazeBid];
        }
        return;
    }
    // Currently in SplitScreen: if Waze isn't on screen yet, put Waze in right pane; otherwise expand Waze full-screen
    if (![self.leftBundleID isEqualToString:wazeBid] && ![self.rightBundleID isEqualToString:wazeBid]) {
        self.rightBundleID = wazeBid;
        [self.rightPane loadAppWithBundleID:wazeBid];
    } else {
        [self openSingleApp:wazeBid];
    }
}

- (void)toggleSplitScreen {
    if (self.mode == CAWorkspaceModeSplitScreen) {
        if (self.leftBundleID.length) {
            [self openSingleApp:self.leftBundleID];
        } else {
            [self showHomeGrid];
        }
    } else if (self.mode == CAWorkspaceModeSingleApp && self.activeSingleBundleID.length) {
        NSString *lBid = self.activeSingleBundleID;
        NSString *rBid = [self preferredMapBundleID];
        if ([lBid isEqualToString:rBid]) {
            rBid = [CAPrefs shared].leftBundleID;
        }
        if ([lBid isEqualToString:rBid]) {
            rBid = @"com.google.ios.youtube";
        }
        [self openSplitScreenWithLeft:lBid right:rBid];
    } else {
        [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:[self preferredMapBundleID]];
    }
}

#pragma mark - Split Controls (Swap, Ratio, Drag, Inline App Picker)

- (void)swapSplitPanes {
    if (self.mode != CAWorkspaceModeSplitScreen) return;
    CASceneHostView *tmpPane = self.leftPane;
    self.leftPane = self.rightPane;
    self.rightPane = tmpPane;

    NSString *tmpID = self.leftBundleID;
    self.leftBundleID = self.rightBundleID;
    self.rightBundleID = tmpID;

    [self layoutWorkspaceAnimated:YES];
    CALogInfo(@"SPLIT", @"Swapped Split-Screen panes: Left=%@ <-> Right=%@", self.leftBundleID, self.rightBundleID);
}

- (void)cycleSplitRatio {
    if (self.mode != CAWorkspaceModeSplitScreen) return;
    CGFloat r = self.splitRatio;
    CGFloat next = 0.50;
    if (fabs(r - 0.50) < 0.04) next = 0.60;
    else if (fabs(r - 0.60) < 0.04) next = 0.70;
    else if (fabs(r - 0.70) < 0.04) next = 0.40;
    else next = 0.50;
    [self applySplitRatio:next animated:YES];
}

- (void)applySplitRatio:(CGFloat)ratio animated:(BOOL)animated {
    if (ratio < 0.25) ratio = 0.25;
    if (ratio > 0.75) ratio = 0.75;
    self.splitRatio = ratio;
    [[CAPrefs shared] updateValue:@(ratio) forKey:@"splitRatio"];
    [self layoutWorkspaceAnimated:animated];
    CALogInfo(@"SPLIT", @"Updated Split-Screen ratio: %.2f", ratio);
}

- (void)handleDividerPan:(UIPanGestureRecognizer *)pan {
    if (self.mode != CAWorkspaceModeSplitScreen) return;
    CGFloat totalW = MAX(self.view.bounds.size.width, 1.0);
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.panStartRatio = self.splitRatio;
        self.dividerLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.85];
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint delta = [pan translationInView:self.view];
        CGFloat candidate = self.panStartRatio + (delta.x / totalW);
        if (candidate < 0.25) candidate = 0.25;
        if (candidate > 0.75) candidate = 0.75;
        self.splitRatio = candidate;
        [self layoutWorkspaceAnimated:NO];
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        self.dividerLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.42];
        [[CAPrefs shared] updateValue:@(self.splitRatio) forKey:@"splitRatio"];
        [self.leftPane refreshSceneGeometryForce:YES];
        [self.rightPane refreshSceneGeometryForce:YES];
    }
}

#pragma mark - Inline App Switcher Sheet on CarPlay Screen

- (void)presentInlineAppPickerMenu {
    [self dismissInlinePicker];

    UIView *backdrop = [[UIView alloc] initWithFrame:self.view.bounds];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.65];

    CGFloat cardW = MIN(self.view.bounds.size.width - 36.0, 480.0);
    CGFloat cardH = MIN(self.view.bounds.size.height - 28.0, 340.0);
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake((self.view.bounds.size.width - cardW) * 0.5,
                                                            (self.view.bounds.size.height - cardH) * 0.5,
                                                            cardW, cardH)];
    card.backgroundColor = [UIColor colorWithRed:0.11 green:0.12 blue:0.16 alpha:0.98];
    card.layer.cornerRadius = 16.0;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;

    UISegmentedControl *sideSeg = [[UISegmentedControl alloc] initWithItems:@[@"Đổi Khung Trái", @"Đổi Khung Phải"]];
    sideSeg.selectedSegmentIndex = self.pickingRightSide ? 1 : 0;
    sideSeg.frame = CGRectMake(14, 12, cardW - 90, 32);
    [sideSeg addTarget:self action:@selector(handlePickerSideChanged:) forControlEvents:UIControlEventValueChanged];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [closeBtn setTitle:@"Đóng" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    closeBtn.frame = CGRectMake(cardW - 70, 12, 58, 32);
    [closeBtn addTarget:self action:@selector(dismissInlinePicker) forControlEvents:UIControlEventTouchUpInside];

    UIScrollView *listScroll = [[UIScrollView alloc] initWithFrame:CGRectMake(10, 52, cardW - 20, cardH - 62)];
    NSArray<CAAppEntry *> *apps = [[CAAppLauncher shared] bridgedAppEntries];
    NSInteger cols = 4;
    CGFloat cellW = floor((cardW - 20.0) / cols);
    CGFloat cellH = 82.0;

    for (NSUInteger i = 0; i < apps.count; i++) {
        CAAppEntry *entry = apps[i];
        NSInteger r = (NSInteger)(i / cols);
        NSInteger c = (NSInteger)(i % cols);

        UIControl *tile = [[UIControl alloc] initWithFrame:CGRectMake(c * cellW, r * cellH, cellW, cellH)];
        tile.accessibilityIdentifier = entry.bundleID;
        [tile addTarget:self action:@selector(handleInlinePickerAppSelected:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake((cellW - 46) * 0.5, 4, 46, 46)];
        iv.image = entry.icon;
        iv.layer.cornerRadius = 11.0;
        iv.clipsToBounds = YES;
        iv.userInteractionEnabled = NO;

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(3, 53, cellW - 6, 20)];
        lbl.text = entry.displayName;
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.userInteractionEnabled = NO;

        [tile addSubview:iv];
        [tile addSubview:lbl];
        [listScroll addSubview:tile];
    }
    NSInteger rows = (NSInteger)((apps.count + cols - 1) / cols);
    listScroll.contentSize = CGSizeMake(cardW - 20, rows * cellH + 10);

    [card addSubview:sideSeg];
    [card addSubview:closeBtn];
    [card addSubview:listScroll];
    [backdrop addSubview:card];
    [self.view addSubview:backdrop];
    self.pickerBackdrop = backdrop;
}

- (void)handlePickerSideChanged:(UISegmentedControl *)seg {
    self.pickingRightSide = (seg.selectedSegmentIndex == 1);
}

- (void)handleInlinePickerAppSelected:(UIControl *)sender {
    NSString *bid = sender.accessibilityIdentifier;
    BOOL toRight = self.pickingRightSide;
    [self dismissInlinePicker];
    if (!bid.length) return;

    if (toRight) {
        if ([self.leftBundleID isEqualToString:bid]) {
            [self swapSplitPanes];
            return;
        }
        self.rightBundleID = bid;
        [self.rightPane loadAppWithBundleID:bid];
    } else {
        if ([self.rightBundleID isEqualToString:bid]) {
            [self swapSplitPanes];
            return;
        }
        self.leftBundleID = bid;
        [self.leftPane loadAppWithBundleID:bid];
    }
}

- (void)dismissInlinePicker {
    if (self.pickerBackdrop) {
        [self.pickerBackdrop removeFromSuperview];
        self.pickerBackdrop = nil;
    }
}

- (void)teardownAllHostedScenesAndRestore:(BOOL)restore {
    [self dismissInlinePicker];
    [self.leftPane teardownHostedSceneAndRestore:restore];
    [self.rightPane teardownHostedSceneAndRestore:restore];
    self.mode = CAWorkspaceModeHomeGrid;
}

@end
