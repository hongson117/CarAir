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
    [self reloadHomeGridIcons];
    if (self.mode == CAWorkspaceModeSplitScreen || self.mode == CAWorkspaceModeSingleApp) {
        [self.leftPane refreshSceneGeometryForce:YES];
        [self.rightPane refreshSceneGeometryForce:YES];
    }
}

#pragma mark - Home Grid (Full CarBridge App Launcher with 3D CarAir Logo)

- (void)buildHomeGridUI {
    _homeGridContainer = [[UIView alloc] initWithFrame:self.view.bounds];
    _homeGridContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _homeGridContainer.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.10 alpha:1.0];

    UIImageView *brandLogo = [[UIImageView alloc] init];
    brandLogo.image = [[CAAppLauncher shared] carAirBrandIcon];
    brandLogo.contentMode = UIViewContentModeScaleAspectFit;
    brandLogo.layer.cornerRadius = 9.0;
    brandLogo.clipsToBounds = YES;
    brandLogo.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *quickSplitBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    quickSplitBtn.tag = 9001;
    [quickSplitBtn setTitle:@"◫  Chia Đôi Nhanh: YouTube + Waze" forState:UIControlStateNormal];
    [quickSplitBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    quickSplitBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    quickSplitBtn.backgroundColor = [UIColor colorWithRed:0.11 green:0.64 blue:0.36 alpha:0.95];
    quickSplitBtn.layer.cornerRadius = 11.0;
    quickSplitBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [quickSplitBtn addTarget:self action:@selector(handleQuickSplitTapped) forControlEvents:UIControlEventTouchUpInside];

    _homeGridScroll = [[UIScrollView alloc] init];
    _homeGridScroll.showsHorizontalScrollIndicator = YES;
    _homeGridScroll.showsVerticalScrollIndicator = YES;
    _homeGridScroll.alwaysBounceVertical = YES;
    _homeGridScroll.translatesAutoresizingMaskIntoConstraints = NO;

    [_homeGridContainer addSubview:brandLogo];
    [_homeGridContainer addSubview:quickSplitBtn];
    [_homeGridContainer addSubview:_homeGridScroll];
    [self.view addSubview:_homeGridContainer];

    [NSLayoutConstraint activateConstraints:@[
        [brandLogo.topAnchor constraintEqualToAnchor:_homeGridContainer.topAnchor constant:12],
        [brandLogo.leadingAnchor constraintEqualToAnchor:_homeGridContainer.leadingAnchor constant:16],
        [brandLogo.widthAnchor constraintEqualToConstant:38],
        [brandLogo.heightAnchor constraintEqualToConstant:38],

        [quickSplitBtn.topAnchor constraintEqualToAnchor:_homeGridContainer.topAnchor constant:12],
        [quickSplitBtn.leadingAnchor constraintEqualToAnchor:brandLogo.trailingAnchor constant:10],
        [quickSplitBtn.trailingAnchor constraintEqualToAnchor:_homeGridContainer.trailingAnchor constant:-16],
        [quickSplitBtn.heightAnchor constraintEqualToConstant:38],

        [_homeGridScroll.topAnchor constraintEqualToAnchor:quickSplitBtn.bottomAnchor constant:10],
        [_homeGridScroll.leadingAnchor constraintEqualToAnchor:_homeGridContainer.leadingAnchor],
        [_homeGridScroll.trailingAnchor constraintEqualToAnchor:_homeGridContainer.trailingAnchor],
        [_homeGridScroll.bottomAnchor constraintEqualToAnchor:_homeGridContainer.bottomAnchor]
    ]];

    [self reloadHomeGridIcons];
}

- (void)reloadHomeGridIcons {
    if (!self.homeGridScroll) return;
    for (UIView *sub in self.homeGridScroll.subviews) {
        [sub removeFromSuperview];
    }

    NSString *leftName = [[CAAppLauncher shared] displayNameForBundleID:[CAPrefs shared].leftBundleID];
    NSString *rightName = [[CAAppLauncher shared] displayNameForBundleID:[self preferredMapBundleID]];
    UIButton *quickBtn = [self.homeGridContainer viewWithTag:9001];
    if ([quickBtn isKindOfClass:[UIButton class]]) {
        [quickBtn setTitle:[NSString stringWithFormat:@"◫  Chia Đôi Nhanh: %@ + %@", leftName, rightName]
                  forState:UIControlStateNormal];
    }

    NSArray<CAAppEntry *> *apps = [[CAAppLauncher shared] bridgedAppEntries];
    CGFloat w = MAX(self.view.bounds.size.width, 520.0);
    NSInteger cols = (w >= 640.0) ? 5 : 4;
    CGFloat cellW = floor((w - 24.0) / cols);
    CGFloat cellH = 92.0;

    for (NSUInteger i = 0; i < apps.count; i++) {
        CAAppEntry *entry = apps[i];
        NSInteger row = (NSInteger)(i / cols);
        NSInteger col = (NSInteger)(i % cols);

        UIControl *tile = [[UIControl alloc] initWithFrame:CGRectMake(12.0 + col * cellW, 6.0 + row * cellH, cellW, cellH)];
        tile.accessibilityIdentifier = entry.bundleID;
        [tile addTarget:self action:@selector(handleHomeAppTileTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake((cellW - 54.0) * 0.5, 6.0, 54.0, 54.0)];
        iv.image = entry.icon;
        iv.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1.0];
        iv.layer.cornerRadius = 13.0;
        iv.clipsToBounds = YES;
        iv.userInteractionEnabled = NO;

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(4.0, 63.0, cellW - 8.0, 22.0)];
        lbl.text = entry.displayName;
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.userInteractionEnabled = NO;

        [tile addSubview:iv];
        [tile addSubview:lbl];
        [self.homeGridScroll addSubview:tile];
    }

    NSInteger totalRows = (NSInteger)((apps.count + cols - 1) / cols);
    self.homeGridScroll.contentSize = CGSizeMake(w, MAX(totalRows * cellH + 20.0, 200.0));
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

    _dividerLine = [[UIView alloc] initWithFrame:CGRectZero];
    _dividerLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    _dividerLine.layer.cornerRadius = 1.5;
    [_dividerTouchBar addSubview:_dividerLine];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDividerPan:)];
    [_dividerTouchBar addGestureRecognizer:pan];

    // Floating compact control pill centered on divider
    _controlPill = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 38, 128)];
    _controlPill.backgroundColor = [UIColor colorWithRed:0.10 green:0.11 blue:0.14 alpha:0.90];
    _controlPill.layer.cornerRadius = 19.0;
    _controlPill.layer.borderWidth = 1.0;
    _controlPill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    _controlPill.hidden = YES;

    _swapButton = [self makePillButtonWithTitle:@"⇄" action:@selector(swapSplitPanes)];
    _ratioButton = [self makePillButtonWithTitle:@"50" action:@selector(cycleSplitRatio)];
    _ratioButton.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightBold];
    _pickerButton = [self makePillButtonWithTitle:@"⊞" action:@selector(presentInlineAppPickerMenu)];

    _swapButton.frame = CGRectMake(3, 6, 32, 34);
    _ratioButton.frame = CGRectMake(3, 47, 32, 34);
    _pickerButton.frame = CGRectMake(3, 88, 32, 34);

    [_controlPill addSubview:_swapButton];
    [_controlPill addSubview:_ratioButton];
    [_controlPill addSubview:_pickerButton];

    [self.view addSubview:_leftPane];
    [self.view addSubview:_rightPane];
    [self.view addSubview:_dividerTouchBar];
    [self.view addSubview:_controlPill];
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
            self.dividerTouchBar.frame = CGRectMake(divX - 6.0, 0, gap + 12.0, b.size.height);
            self.dividerLine.frame = CGRectMake((self.dividerTouchBar.bounds.size.width - 3.0) * 0.5,
                                                (b.size.height - 54.0) * 0.5, 3.0, 54.0);
            self.rightPane.frame = CGRectMake(divX + gap, pad, rightW, h);

            self.controlPill.center = CGPointMake(divX + gap * 0.5, b.size.height * 0.5);
            int pct = (int)round(self.splitRatio * 100.0);
            [self.ratioButton setTitle:[NSString stringWithFormat:@"%d", pct] forState:UIControlStateNormal];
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
    self.controlPill.hidden = NO;
    [self.view bringSubviewToFront:self.dividerTouchBar];
    [self.view bringSubviewToFront:self.controlPill];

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
    if (ratio < 0.28) ratio = 0.28;
    if (ratio > 0.72) ratio = 0.72;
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
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint delta = [pan translationInView:self.view];
        CGFloat candidate = self.panStartRatio + (delta.x / totalW);
        if (candidate < 0.30) candidate = 0.30;
        if (candidate > 0.70) candidate = 0.70;
        self.splitRatio = candidate;
        [self layoutWorkspaceAnimated:NO];
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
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
