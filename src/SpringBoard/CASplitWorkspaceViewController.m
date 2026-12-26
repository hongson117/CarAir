#import "CASplitWorkspaceViewController.h"
#import "CASceneHostView.h"
#import "CACinemaControlBarView.h"
#import "CAOnCarKeyboardView.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CAPrefs.h"
#import "CALogger.h"

@interface CASplitWorkspaceViewController ()
@property (nonatomic, assign, readwrite) CAWorkspaceMode mode;
@property (nonatomic, copy, readwrite) NSString *activeSingleBundleID;
@property (nonatomic, copy, readwrite) NSString *leftBundleID;
@property (nonatomic, copy, readwrite) NSString *rightBundleID;
@property (nonatomic, assign, readwrite) CGFloat splitRatio;
@property (nonatomic, assign, readwrite, getter=isOnCarKeyboardVisible) BOOL onCarKeyboardVisible;
@property (nonatomic, assign, readwrite, getter=isCinemaFullscreenActive) BOOL cinemaFullscreenActive;
@property (nonatomic, assign, readwrite) NSInteger cinemaZoomMode;
@property (nonatomic, strong, readwrite) CACinemaControlBarView *cinemaControlBar;
@property (nonatomic, strong) UIButton *enterCinemaPillButton;

// Home Grid
@property (nonatomic, strong) UIView *homeGridContainer;
@property (nonatomic, strong) UIScrollView *homeGridScroll;

// Scene Host Panes
@property (nonatomic, strong) CASceneHostView *leftPane;
@property (nonatomic, strong) CASceneHostView *rightPane;

// Minimal Divider Seam (drag to resize 25%–75%, double-tap to swap, long-press for Map/App Quick Sheet)
@property (nonatomic, strong) UIView *dividerTouchBar;
@property (nonatomic, strong) UIView *dividerLine;
@property (nonatomic, assign) CGFloat panStartRatio;

// Inline Quick Map & App Picker Sheet (0 = Cinema Full 1-Screen, 1 = Left Pane, 2 = Right Map Pane)
@property (nonatomic, strong) UIView *pickerBackdrop;
@property (nonatomic, assign) NSInteger pickerTargetSlot;

// On-Car Touch Keyboard (Avangelista/CarTube inspired)
@property (nonatomic, strong) CAOnCarKeyboardView *onCarKeyboard;
@property (nonatomic, copy) NSString *keyboardTargetBundleID;
@end

@implementation CASplitWorkspaceViewController

- (BOOL)_canShowWhileLocked {
    return YES;
}

- (NSString *)preferredMapBundleID {
    NSString *prefMap = [CAPrefs shared].preferredMapBundleID;
    if (prefMap.length && [[CAAppLauncher shared] isAppInstalled:prefMap]) {
        return prefMap;
    }
    NSString *prefRight = [CAPrefs shared].rightBundleID;
    if (prefRight.length && [[CAAppLauncher shared] isAppInstalled:prefRight] &&
        [CAPrefs isNavigationBundleID:prefRight]) {
        return prefRight;
    }
    if ([[CAAppLauncher shared] isAppInstalled:@"com.waze.iphone"]) return @"com.waze.iphone";
    if ([[CAAppLauncher shared] isAppInstalled:@"com.google.Maps"]) return @"com.google.Maps";
    return @"com.apple.Maps";
}

- (void)closeOtherRunningNavigationAppsExcept:(NSString *)activeMapBid {
    if (!activeMapBid.length || [CAPrefs shared].wazeKeepAliveBackground) return;
    // Only auto-close heavy third-party map apps (NEVER kill com.apple.Maps because CarPlay.app runs it natively!)
    NSArray<NSString *> *knownMaps = @[@"com.waze.iphone", @"com.google.Maps"];
    for (NSString *otherMap in knownMaps) {
        if (![otherMap isEqualToString:activeMapBid] &&
            ![self isBundleIDCurrentlyVisible:otherMap] &&
            [[CAAppLauncher shared] isProcessRunningForBundleID:otherMap]) {
            CALogInfo(@"SPLIT", @"Closing previous background navigation app %@ because user switched to %@", otherMap, activeMapBid);
            [[CAAppLauncher shared] closeAppCompletely:otherMap];
        }
    }
}

- (void)selectAndApplyPreferredMapBundleID:(NSString *)mapBundleID {
    if (!mapBundleID.length || ![[CAAppLauncher shared] isAppInstalled:mapBundleID]) return;
    [self dismissInlinePicker];
    NSString *prevLeft = self.leftBundleID;
    NSString *prevRight = self.rightBundleID;
    NSString *prevSingle = self.activeSingleBundleID;

    [[CAPrefs shared] selectPreferredMapBundleID:mapBundleID];
    [[CAIPCBridge shared] syncActiveMapBundleID:mapBundleID];

    if (self.mode == CAWorkspaceModeSplitScreen) {
        if ([CAPrefs isNavigationBundleID:self.leftBundleID] && ![CAPrefs isNavigationBundleID:self.rightBundleID]) {
            self.leftBundleID = mapBundleID;
            [self.leftPane loadAppWithBundleID:mapBundleID];
        } else {
            self.rightBundleID = mapBundleID;
            if ([self.leftBundleID isEqualToString:mapBundleID]) {
                self.leftBundleID = @"com.google.ios.youtube";
                [self.leftPane loadAppWithBundleID:self.leftBundleID];
            }
            [self.rightPane loadAppWithBundleID:mapBundleID];
        }
        [[CAPrefs shared] saveLastActiveSplitLeft:self.leftBundleID right:self.rightBundleID];
    } else if (self.mode == CAWorkspaceModeSingleApp && [CAPrefs isNavigationBundleID:self.activeSingleBundleID]) {
        [self openSingleApp:mapBundleID];
    } else {
        self.rightBundleID = mapBundleID;
    }

    // Immediately close any previous map app (e.g. Waze when switching to Google Maps, or vice-versa)
    // because navigation apps hold UIBackgroundModes=location and otherwise keep GPS/voice/CPU active!
    [self closeOtherRunningNavigationAppsExcept:mapBundleID];
    NSMutableSet<NSString *> *oldMaps = [NSMutableSet set];
    if (prevLeft.length && [CAPrefs isNavigationBundleID:prevLeft]) [oldMaps addObject:prevLeft];
    if (prevRight.length && [CAPrefs isNavigationBundleID:prevRight]) [oldMaps addObject:prevRight];
    if (prevSingle.length && [CAPrefs isNavigationBundleID:prevSingle]) [oldMaps addObject:prevSingle];
    for (NSString *otherMap in oldMaps) {
        if (![otherMap isEqualToString:mapBundleID] && ![self isBundleIDCurrentlyVisible:otherMap]) {
            if ([CAPrefs shared].wazeKeepAliveBackground) {
                [[CAAppLauncher shared] suspendBackgroundedApp:otherMap];
            } else {
                [[CAAppLauncher shared] closeAppCompletely:otherMap];
            }
        }
    }

    if ([CAPrefs shared].wazeKeepAliveBackground) {
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:YES forBundleID:mapBundleID];
    }

    CALogInfo(@"SPLIT", @"Selected preferred Map app -> %@ (mode=%ld, Left=%@, Right=%@)",
              mapBundleID, (long)self.mode, self.leftBundleID, self.rightBundleID);
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.05 green:0.05 blue:0.07 alpha:1.0];
    self.view.clipsToBounds = YES;

    _splitRatio = [CAPrefs shared].splitRatio;
    _leftBundleID = [CAPrefs shared].leftBundleID;
    _rightBundleID = [[CAAppLauncher shared] isAppInstalled:[CAPrefs shared].rightBundleID]
        ? [CAPrefs shared].rightBundleID : [self preferredMapBundleID];
    _pickerTargetSlot = 2;
    _cinemaZoomMode = [CAPrefs shared].defaultCinemaZoomMode;

    [self buildHomeGridUI];
    [self buildScenePanesUI];
    [self buildCinemaControlBarUI];
    [self buildOnCarKeyboardUI];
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

    NSString *newLeft = [CAPrefs shared].leftBundleID;
    NSString *newRight = [CAPrefs shared].rightBundleID;

    [self reloadHomeGridIcons];
    if (self.mode == CAWorkspaceModeSplitScreen) {
        BOOL appsChanged = NO;
        if (newLeft.length && ![newLeft isEqualToString:self.leftBundleID] && [[CAAppLauncher shared] isAppInstalled:newLeft]) {
            self.leftBundleID = newLeft;
            [self.leftPane loadAppWithBundleID:newLeft];
            appsChanged = YES;
        }
        if (newRight.length && ![newRight isEqualToString:self.rightBundleID] && [[CAAppLauncher shared] isAppInstalled:newRight]) {
            self.rightBundleID = newRight;
            [self.rightPane loadAppWithBundleID:newRight];
            appsChanged = YES;
        }
        if (ratioChanged) {
            [self layoutWorkspaceAnimated:YES];
        } else if (!appsChanged) {
            [self.leftPane refreshSceneGeometryForce:YES];
            [self.rightPane refreshSceneGeometryForce:YES];
        }
    } else if (self.mode == CAWorkspaceModeSingleApp) {
        [self.leftPane refreshSceneGeometryForce:YES];
    }
    if (![CAPrefs shared].onCarKeyboardEnabled && self.onCarKeyboardVisible) {
        [self hideOnCarKeyboardForBundleID:nil];
    }
}

#pragma mark - Clean OEM Home Grid (5-Column Widescreen Ready)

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
    CGFloat w = MAX(self.view.bounds.size.width, 360.0);
    CGFloat h = MAX(self.view.bounds.size.height, 260.0);
    NSInteger cols = ([CAPrefs shared].carPlayFiveColumnGrid && w >= 380.0) ? 5 : 4;
    CGFloat cellW = floor((w - 20.0) / cols);
    CGFloat cellH = MAX(92.0, floor((h - 16.0) * 0.48));
    CGFloat iconSide = MIN(56.0, MAX(44.0, cellH - 36.0));

    for (NSUInteger i = 0; i < apps.count; i++) {
        CAAppEntry *entry = apps[i];
        NSInteger row = (NSInteger)(i / cols);
        NSInteger col = (NSInteger)(i % cols);

        UIControl *tile = [[UIControl alloc] initWithFrame:CGRectMake(10.0 + col * cellW, 10.0 + row * cellH, cellW, cellH)];
        tile.accessibilityIdentifier = entry.bundleID;
        [tile addTarget:self action:@selector(handleHomeAppTileTapped:) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleHomeAppTileLongPressed:)];
        lp.minimumPressDuration = 0.85;
        [tile addGestureRecognizer:lp];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake((cellW - iconSide) * 0.5, 8.0, iconSide, iconSide)];
        iv.image = entry.icon;
        iv.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1.0];
        iv.layer.cornerRadius = round(iconSide * 0.23);
        iv.clipsToBounds = YES;
        iv.userInteractionEnabled = NO;

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(3.0, 12.0 + iconSide, cellW - 6.0, 18.0)];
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
    self.homeGridScroll.contentSize = CGSizeMake(w, MAX(totalRows * cellH + 16.0, h));
}

- (void)handleHomeAppTileTapped:(UIControl *)sender {
    NSString *bid = sender.accessibilityIdentifier;
    if (bid.length) {
        [self openSingleApp:bid];
    }
}

- (void)handleHomeAppTileLongPressed:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    NSString *bid = gr.view.accessibilityIdentifier;
    if (!bid.length) return;
    if ([CAPrefs isNavigationBundleID:bid]) {
        [self selectAndApplyPreferredMapBundleID:bid];
        [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:bid];
    } else {
        [self openSplitScreenWithLeft:bid right:[self preferredMapBundleID]];
    }
}

#pragma mark - Split & Single Panes + Long-Press Divider Quick Sheet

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
    _dividerLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    _dividerLine.layer.cornerRadius = 2.5;
    [_dividerTouchBar addSubview:_dividerLine];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDividerPan:)];
    [_dividerTouchBar addGestureRecognizer:pan];

    UITapGestureRecognizer *dblTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(swapSplitPanes)];
    dblTap.numberOfTapsRequired = 2;
    [_dividerTouchBar addGestureRecognizer:dblTap];

    UITapGestureRecognizer *singleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(presentInlineAppPickerMenu)];
    singleTap.numberOfTapsRequired = 1;
    [singleTap requireGestureRecognizerToFail:dblTap];
    [_dividerTouchBar addGestureRecognizer:singleTap];

    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleDividerLongPress:)];
    longPress.minimumPressDuration = 0.75;
    [_dividerTouchBar addGestureRecognizer:longPress];

    [self.view addSubview:_leftPane];
    [self.view addSubview:_rightPane];
    [self.view addSubview:_dividerTouchBar];
}

- (void)handleDividerLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan) {
        [self presentInlineAppPickerMenu];
    }
}

#pragma mark - 1-Screen Cinema Full-Max Mode & Movie Playback Control Bar

- (void)buildCinemaControlBarUI {
    CACinemaControlBarView *bar = [[CACinemaControlBarView alloc] initWithFrame:self.view.bounds];
    bar.hidden = YES;
    __weak typeof(self) weakSelf = self;
    bar.onTogglePlayPause = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [[CAIPCBridge shared] sendMediaCommand:@"MC_TOGGLE" toBundleID:strongSelf.activeSingleBundleID];
    };
    bar.onSkipSeconds = ^(NSInteger deltaSeconds) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [[CAIPCBridge shared] sendMediaCommand:[NSString stringWithFormat:@"MC_SKIP|%ld", (long)deltaSeconds]
                                    toBundleID:strongSelf.activeSingleBundleID];
    };
    bar.onSeekToSeconds = ^(double targetSeconds) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [[CAIPCBridge shared] sendMediaCommand:[NSString stringWithFormat:@"MC_SEEK|%.2f", targetSeconds]
                                    toBundleID:strongSelf.activeSingleBundleID];
    };
    bar.onPreviousTrack = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [[CAIPCBridge shared] sendMediaCommand:@"MC_PREV" toBundleID:strongSelf.activeSingleBundleID];
    };
    bar.onNextTrack = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [[CAIPCBridge shared] sendMediaCommand:@"MC_NEXT" toBundleID:strongSelf.activeSingleBundleID];
    };
    bar.onCycleZoomMode = ^{
        [weakSelf cycleCinemaZoomMode];
    };
    bar.onSelectCinemaApp = ^(NSString *bundleID) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !bundleID.length) return;
        [[CAPrefs shared] selectPreferredCinemaBundleID:bundleID];
        [strongSelf openCinemaFullscreenWithApp:bundleID];
    };
    bar.onOpenSplitScreen = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *mediaBid = strongSelf.activeSingleBundleID.length ? strongSelf.activeSingleBundleID : [CAPrefs shared].leftBundleID;
        if ([CAPrefs isNavigationBundleID:mediaBid]) mediaBid = @"com.google.ios.youtube";
        [strongSelf openSplitScreenWithLeft:mediaBid right:[strongSelf preferredMapBundleID]];
    };
    bar.onExitCinemaFullscreen = ^{
        [weakSelf setCinemaFullscreenActive:NO animated:YES];
    };
    bar.onGoCarPlayHome = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if ([strongSelf.delegate respondsToSelector:@selector(splitWorkspaceDidRequestMinimizeToCarHome:)]) {
            [strongSelf.delegate splitWorkspaceDidRequestMinimizeToCarHome:strongSelf];
        } else {
            [strongSelf showHomeGrid];
        }
    };
    [self.view addSubview:bar];
    self.cinemaControlBar = bar;

    // Quick floating entry pill when viewing any 1-pane app in normal non-cinema mode
    UIButton *pill = [UIButton buttonWithType:UIButtonTypeSystem];
    [pill setTitle:@"🎬 Full Phim" forState:UIControlStateNormal];
    [pill setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    pill.titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    pill.backgroundColor = [UIColor colorWithRed:0.06 green:0.08 blue:0.13 alpha:0.82];
    pill.layer.cornerRadius = 14.0;
    pill.layer.borderWidth = 1.0;
    pill.layer.borderColor = [UIColor colorWithRed:0.95 green:0.25 blue:0.30 alpha:0.75].CGColor;
    pill.hidden = YES;
    [pill addTarget:self action:@selector(handleEnterCinemaPillTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:pill];
    self.enterCinemaPillButton = pill;
}

- (void)handleEnterCinemaPillTapped {
    [self setCinemaFullscreenActive:YES animated:YES];
}

- (void)openCinemaFullscreenWithApp:(NSString *)bundleID {
    NSString *target = bundleID.length ? bundleID : ([CAPrefs shared].preferredCinemaBundleID ?: @"com.google.ios.youtube");
    if (![[CAAppLauncher shared] isAppInstalled:target]) {
        target = @"com.google.ios.youtube";
    }
    if (![[CAPrefs shared] isAppBridged:target]) {
        [[CAPrefs shared] setApp:target bridged:YES];
    }
    self.cinemaFullscreenActive = YES;
    [self openSingleApp:target];
    [self setCinemaFullscreenActive:YES animated:NO];
}

- (void)setCinemaFullscreenActive:(BOOL)active animated:(BOOL)animated {
    [self dismissInlinePicker];
    if (self.mode != CAWorkspaceModeSingleApp) {
        active = NO;
    }
    self.cinemaFullscreenActive = active;
    self.leftPane.cinemaLandscapeFullscreen = active;
    self.leftPane.iPadTwoColumnMode = (!active &&
                                       self.mode == CAWorkspaceModeSingleApp &&
                                       [CAPrefs shared].youtubeIpadLayoutOnSingleScreen &&
                                       [self.activeSingleBundleID isEqualToString:@"com.google.ios.youtube"]);
    self.leftPane.cinemaZoomMode = self.cinemaZoomMode;

    self.cinemaControlBar.hidden = !active;
    self.enterCinemaPillButton.hidden = YES;

    if (active) {
        [self.cinemaControlBar updateActiveBundleID:self.activeSingleBundleID zoomMode:self.cinemaZoomMode];
        [self.view bringSubviewToFront:self.cinemaControlBar];
        [self.cinemaControlBar revealControlsAndResetAutoHideTimer];
        if (self.activeSingleBundleID.length) {
            [[CAIPCBridge shared] sendKeyboardCommand:@"MC_QUERY" toBundleID:self.activeSingleBundleID];
        }
    }

    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
    [self layoutWorkspaceAnimated:animated];
    [self.leftPane refreshSceneGeometryForce:YES];
}

- (void)cycleCinemaZoomMode {
    self.cinemaZoomMode = (self.cinemaZoomMode + 1) % 4;
    [[CAPrefs shared] updateValue:@(self.cinemaZoomMode) forKey:@"defaultCinemaZoomMode"];
    self.leftPane.cinemaZoomMode = self.cinemaZoomMode;
    [self.cinemaControlBar updateActiveBundleID:self.activeSingleBundleID zoomMode:self.cinemaZoomMode];
    [self.leftPane refreshSceneGeometryForce:YES];
}

#pragma mark - On-Car Touch Keyboard (Avangelista/CarTube Inspired)

- (void)buildOnCarKeyboardUI {
    CAOnCarKeyboardView *kb = [[CAOnCarKeyboardView alloc] initWithFrame:CGRectZero];
    kb.hidden = YES;
    __weak typeof(self) weakSelf = self;
    kb.onInsertText = ^(NSString *text) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *bid = [strongSelf resolvedKeyboardTargetBundleID];
        if (bid.length) {
            [[CAIPCBridge shared] sendKeyboardCommand:[NSString stringWithFormat:@"KEY|%@", text] toBundleID:bid];
        }
    };
    kb.onBackspace = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *bid = [strongSelf resolvedKeyboardTargetBundleID];
        if (bid.length) {
            [[CAIPCBridge shared] sendKeyboardCommand:@"BS" toBundleID:bid];
        }
    };
    kb.onClear = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *bid = [strongSelf resolvedKeyboardTargetBundleID];
        if (bid.length) {
            [[CAIPCBridge shared] sendKeyboardCommand:@"CLR" toBundleID:bid];
        }
    };
    kb.onReturnKey = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *bid = [strongSelf resolvedKeyboardTargetBundleID];
        if (bid.length) {
            [[CAIPCBridge shared] sendKeyboardCommand:@"RET" toBundleID:bid];
        }
        [strongSelf hideOnCarKeyboardForBundleID:nil];
    };
    kb.onDismiss = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString *bid = [strongSelf resolvedKeyboardTargetBundleID];
        if (bid.length) {
            [[CAIPCBridge shared] sendKeyboardCommand:@"BLUR" toBundleID:bid];
        }
        [strongSelf hideOnCarKeyboardForBundleID:nil];
    };
    [self.view addSubview:kb];
    self.onCarKeyboard = kb;
}

- (NSString *)resolvedKeyboardTargetBundleID {
    if (self.keyboardTargetBundleID.length && [self isBundleIDCurrentlyVisible:self.keyboardTargetBundleID]) {
        return self.keyboardTargetBundleID;
    }
    if (self.mode == CAWorkspaceModeSingleApp && self.activeSingleBundleID.length) {
        return self.activeSingleBundleID;
    }
    if (self.mode == CAWorkspaceModeSplitScreen) {
        return self.leftBundleID.length ? self.leftBundleID : self.rightBundleID;
    }
    return nil;
}

- (BOOL)isBundleIDCurrentlyVisible:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    if (self.mode == CAWorkspaceModeSingleApp) {
        return [self.activeSingleBundleID isEqualToString:bundleID];
    }
    if (self.mode == CAWorkspaceModeSplitScreen) {
        return ([self.leftBundleID isEqualToString:bundleID] || [self.rightBundleID isEqualToString:bundleID]);
    }
    return NO;
}

- (void)showOnCarKeyboardForBundleID:(NSString *)bundleID previewText:(NSString *)previewText {
    if (![CAPrefs shared].onCarKeyboardEnabled) return;
    if (bundleID.length && ![self isBundleIDCurrentlyVisible:bundleID]) return;

    self.keyboardTargetBundleID = bundleID.length ? bundleID : [self resolvedKeyboardTargetBundleID];
    NSString *appName = [[CAAppLauncher shared] displayNameForBundleID:self.keyboardTargetBundleID];
    [self.onCarKeyboard updateTargetAppName:appName previewText:previewText];

    self.onCarKeyboardVisible = YES;
    self.onCarKeyboard.hidden = NO;
    [self.view bringSubviewToFront:self.onCarKeyboard];
    [self layoutOnCarKeyboardAnimated:YES];
}

- (void)updateOnCarKeyboardPreviewForBundleID:(NSString *)bundleID text:(NSString *)text {
    if (!self.onCarKeyboardVisible) return;
    if (bundleID.length && self.keyboardTargetBundleID.length && ![bundleID isEqualToString:self.keyboardTargetBundleID]) {
        return;
    }
    NSString *appName = [[CAAppLauncher shared] displayNameForBundleID:(bundleID ?: self.keyboardTargetBundleID)];
    [self.onCarKeyboard updateTargetAppName:appName previewText:text];
}

- (void)hideOnCarKeyboardForBundleID:(NSString *)bundleID {
    if (!self.onCarKeyboardVisible) return;
    if (bundleID.length && self.keyboardTargetBundleID.length && ![bundleID isEqualToString:self.keyboardTargetBundleID]) {
        return;
    }
    self.onCarKeyboardVisible = NO;
    [UIView animateWithDuration:0.18 animations:^{
        CGRect b = self.view.bounds;
        CGFloat kbH = MIN(164.0, MAX(124.0, floor(b.size.height * 0.46)));
        self.onCarKeyboard.frame = CGRectMake(6.0, b.size.height + 4.0, MAX(120.0, b.size.width - 12.0), kbH);
    } completion:^(__unused BOOL finished) {
        if (!self.onCarKeyboardVisible) {
            self.onCarKeyboard.hidden = YES;
        }
    }];
}

- (void)toggleManualOnCarKeyboard {
    if (self.onCarKeyboardVisible) {
        [self hideOnCarKeyboardForBundleID:nil];
    } else {
        NSString *target = [self resolvedKeyboardTargetBundleID];
        if (target.length) {
            BOOL origPref = [CAPrefs shared].onCarKeyboardEnabled;
            if (!origPref) {
                [[CAPrefs shared] updateValue:@YES forKey:@"onCarKeyboardEnabled"];
            }
            [self showOnCarKeyboardForBundleID:target previewText:@""];
            [[CAIPCBridge shared] sendKeyboardCommand:@"KB_FOCUS_SCAN" toBundleID:target];
        }
    }
}

- (void)layoutOnCarKeyboardAnimated:(BOOL)animated {
    if (!self.onCarKeyboard) return;
    CGRect b = self.view.bounds;
    if (b.size.width < 120 || b.size.height < 120) return;
    CGFloat kbH = MIN(164.0, MAX(124.0, floor(b.size.height * 0.46)));
    CGRect visFrame = CGRectMake(6.0, b.size.height - kbH - 4.0, b.size.width - 12.0, kbH);
    if (!self.onCarKeyboardVisible) {
        self.onCarKeyboard.frame = CGRectMake(6.0, b.size.height + 4.0, b.size.width - 12.0, kbH);
        return;
    }
    if (animated) {
        [UIView animateWithDuration:0.20 animations:^{
            self.onCarKeyboard.frame = visFrame;
        }];
    } else {
        self.onCarKeyboard.frame = visFrame;
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self reloadHomeGridIcons];
    [self layoutWorkspaceAnimated:NO];
    [self layoutOnCarKeyboardAnimated:NO];
}

- (void)layoutWorkspaceAnimated:(BOOL)animated {
    CGRect b = self.view.bounds;
    if (b.size.width < 50 || b.size.height < 50) return;

    void (^applyFrames)(void) = ^{
        self.homeGridContainer.frame = b;

        if (self.mode == CAWorkspaceModeSingleApp) {
            self.leftPane.frame = self.cinemaFullscreenActive ? b : CGRectInset(b, 2.0, 2.0);
            if (self.cinemaControlBar) {
                [self.cinemaControlBar layoutWithinWorkspaceBounds:b];
            }
            if (self.enterCinemaPillButton) {
                self.enterCinemaPillButton.frame = CGRectMake(MAX(8.0, b.size.width - 106.0), 8.0, 98.0, 28.0);
            }
        } else if (self.mode == CAWorkspaceModeSplitScreen) {
            CGFloat pad = 3.0;
            CGFloat gap = 10.0;
            CGFloat usableW = b.size.width - (pad * 2.0) - gap;
            CGFloat effRatio = self.splitRatio;
            if (b.size.width < 450.0) {
                effRatio = MIN(0.65, MAX(0.35, effRatio));
            }
            CGFloat leftW = floor(usableW * effRatio);
            CGFloat rightW = usableW - leftW;
            CGFloat h = b.size.height - (pad * 2.0);

            self.leftPane.frame = CGRectMake(pad, pad, leftW, h);
            CGFloat divX = pad + leftW;
            self.dividerTouchBar.frame = CGRectMake(divX - 8.0, 0, gap + 16.0, b.size.height);
            self.dividerLine.frame = CGRectMake((self.dividerTouchBar.bounds.size.width - 5.0) * 0.5,
                                                (b.size.height - 52.0) * 0.5, 5.0, 52.0);
            self.rightPane.frame = CGRectMake(divX + gap, pad, rightW, h);
        }
        if (self.pickerBackdrop) {
            self.pickerBackdrop.frame = b;
        }
    };

    if (animated) {
        [UIView animateWithDuration:0.22 delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:0.3 options:UIViewAnimationOptionCurveEaseInOut animations:applyFrames completion:^(__unused BOOL finished) {
            [self.leftPane refreshSceneGeometryForce:YES];
            [self.rightPane refreshSceneGeometryForce:YES];
        }];
    } else {
        applyFrames();
        [self.leftPane refreshSceneGeometryForce:NO];
        [self.rightPane refreshSceneGeometryForce:NO];
    }
}

#pragma mark - Mode Switching

- (void)showHomeGrid {
    [self dismissInlinePicker];
    [self hideOnCarKeyboardForBundleID:nil];
    self.mode = CAWorkspaceModeHomeGrid;
    self.cinemaFullscreenActive = NO;
    self.leftPane.cinemaLandscapeFullscreen = NO;
    self.leftPane.iPadTwoColumnMode = NO;
    self.rightPane.iPadTwoColumnMode = NO;
    self.cinemaControlBar.hidden = YES;
    self.enterCinemaPillButton.hidden = YES;
    self.homeGridContainer.hidden = NO;
    self.leftPane.hidden = YES;
    self.rightPane.hidden = YES;
    self.dividerTouchBar.hidden = YES;
    [self reloadHomeGridIcons];
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
}

- (void)openSingleApp:(NSString *)bundleID {
    if (!bundleID.length) return;
    [self dismissInlinePicker];
    [self hideOnCarKeyboardForBundleID:nil];

    NSString *prevLeft = self.leftPane.bundleID ?: self.leftBundleID;
    NSString *prevRight = self.rightPane.bundleID ?: self.rightBundleID;

    if (![[CAPrefs shared] isAppBridged:bundleID]) {
        [[CAPrefs shared] setApp:bundleID bridged:YES];
    }
    if ([CAPrefs isNavigationBundleID:bundleID]) {
        [[CAPrefs shared] selectPreferredMapBundleID:bundleID];
        [[CAIPCBridge shared] syncActiveMapBundleID:bundleID];
    }

    if (self.rightPane.hostedScene && ![self.rightPane.bundleID isEqualToString:bundleID]) {
        [self.rightPane teardownHostedSceneAndRestore:YES];
    } else if ([self.rightPane.bundleID isEqualToString:bundleID]) {
        CASceneHostView *tmp = self.leftPane;
        self.leftPane = self.rightPane;
        self.rightPane = tmp;
        [self.rightPane teardownHostedSceneAndRestore:YES];
    }

    BOOL wantCinema = self.cinemaFullscreenActive;
    if (![self.activeSingleBundleID isEqualToString:bundleID] || self.mode != CAWorkspaceModeSingleApp) {
        BOOL isMediaCandidate = [CAPrefs isMediaOrCinemaCandidateBundleID:bundleID] ||
                                [bundleID isEqualToString:([CAPrefs shared].preferredCinemaBundleID ?: @"")];
        wantCinema = ([CAPrefs shared].autoCinemaFullscreenSingleApp && isMediaCandidate && ![CAPrefs isNavigationBundleID:bundleID]);
        if (self.cinemaFullscreenActive && ![CAPrefs isNavigationBundleID:bundleID]) {
            wantCinema = YES;
        }
    }

    self.activeSingleBundleID = bundleID;
    self.mode = CAWorkspaceModeSingleApp;
    [[CAPrefs shared] saveLastWorkspaceMode:1 singleBundleID:bundleID];
    self.cinemaFullscreenActive = wantCinema;
    self.leftPane.cinemaLandscapeFullscreen = wantCinema;
    self.leftPane.iPadTwoColumnMode = (!wantCinema &&
                                       [CAPrefs shared].youtubeIpadLayoutOnSingleScreen &&
                                       [bundleID isEqualToString:@"com.google.ios.youtube"]);
    self.rightPane.iPadTwoColumnMode = NO;
    self.leftPane.cinemaZoomMode = self.cinemaZoomMode;

    self.homeGridContainer.hidden = YES;
    self.leftPane.hidden = NO;
    self.rightPane.hidden = YES;
    self.dividerTouchBar.hidden = YES;
    self.cinemaControlBar.hidden = !wantCinema;
    self.enterCinemaPillButton.hidden = YES;

    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }

    [self layoutWorkspaceAnimated:NO];
    [self.leftPane loadAppWithBundleID:bundleID];

    if (wantCinema) {
        [self.cinemaControlBar updateActiveBundleID:bundleID zoomMode:self.cinemaZoomMode];
        [self.view bringSubviewToFront:self.cinemaControlBar];
        [self.cinemaControlBar revealControlsAndResetAutoHideTimer];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.mode == CAWorkspaceModeSingleApp && [self.activeSingleBundleID isEqualToString:bundleID]) {
                [[CAIPCBridge shared] sendKeyboardCommand:@"MC_QUERY" toBundleID:bundleID];
            }
        });
    } else {
        [self.view bringSubviewToFront:self.enterCinemaPillButton];
    }

    if (![CAPrefs shared].wazeKeepAliveBackground) {
        BOOL bubbleOff = ([CAPrefs shared].bubbleDisplayMode == 0);
        if ([CAPrefs isNavigationBundleID:bundleID]) {
            [self closeOtherRunningNavigationAppsExcept:bundleID];
        }
        if (prevRight.length && ![prevRight isEqualToString:bundleID]) {
            if (bubbleOff && [CAPrefs isNavigationBundleID:prevRight]) {
                [[CAAppLauncher shared] closeAppOnCarPlayDetach:prevRight];
            } else {
                [[CAAppLauncher shared] suspendBackgroundedApp:prevRight];
            }
        }
        if (prevLeft.length && ![prevLeft isEqualToString:bundleID]) {
            if (bubbleOff && [CAPrefs isNavigationBundleID:prevLeft]) {
                [[CAAppLauncher shared] closeAppOnCarPlayDetach:prevLeft];
            } else {
                [[CAAppLauncher shared] suspendBackgroundedApp:prevLeft];
            }
        }
    }

    CALogInfo(@"SPLIT", @"Opened single bridged app: %@ (wsBounds=%@ leftPane=%@)",
              bundleID, NSStringFromCGRect(self.view.bounds), NSStringFromCGRect(self.leftPane.frame));
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
}

- (void)openSplitScreenWithLeft:(NSString *)leftBundleID right:(NSString *)rightBundleID {
    NSString *lBid = leftBundleID.length ? leftBundleID : [CAPrefs shared].leftBundleID;
    NSString *rBid = rightBundleID.length ? rightBundleID : [self preferredMapBundleID];
    if (![[CAAppLauncher shared] isAppInstalled:lBid]) {
        lBid = @"com.google.ios.youtube";
    }
    if (![[CAAppLauncher shared] isAppInstalled:rBid]) {
        rBid = [self preferredMapBundleID];
    }
    if ([lBid isEqualToString:rBid]) {
        rBid = [lBid isEqualToString:@"com.google.ios.youtube"] ? [self preferredMapBundleID] : @"com.google.ios.youtube";
    }

    [self dismissInlinePicker];
    self.cinemaFullscreenActive = NO;
    self.leftPane.cinemaLandscapeFullscreen = NO;
    self.leftPane.iPadTwoColumnMode = NO;
    self.rightPane.iPadTwoColumnMode = NO;
    self.cinemaControlBar.hidden = YES;
    self.enterCinemaPillButton.hidden = YES;
    self.leftBundleID = lBid;
    self.rightBundleID = rBid;
    self.splitRatio = [CAPrefs shared].splitRatio;
    self.mode = CAWorkspaceModeSplitScreen;

    [[CAPrefs shared] saveLastActiveSplitLeft:lBid right:rBid];
    [[CAPrefs shared] saveLastWorkspaceMode:2 singleBundleID:nil];

    self.homeGridContainer.hidden = YES;
    self.leftPane.hidden = NO;
    self.rightPane.hidden = NO;
    self.dividerTouchBar.hidden = NO;
    [self.view bringSubviewToFront:self.dividerTouchBar];
    if (self.onCarKeyboardVisible) {
        [self.view bringSubviewToFront:self.onCarKeyboard];
    }

    // Stagger cold-launch of 2nd pane (e.g. Waze Swift Regex boot) when BOTH panes are cold-launching
    // so A11 CPU contention doesn't trigger iOS 16.95s scene-create watchdog (0x8BADF00D)!
    BOOL leftWarm = ([[CAAppLauncher shared] existingPhoneSceneForBundleID:lBid] != nil);
    BOOL rightWarm = ([[CAAppLauncher shared] existingPhoneSceneForBundleID:rBid] != nil);
    NSTimeInterval rightDelay = (!leftWarm && !rightWarm) ? 0.95 : 0.18;

    [self layoutWorkspaceAnimated:NO];
    [self.leftPane loadAppWithBundleID:lBid];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(rightDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.mode == CAWorkspaceModeSplitScreen) {
            [self.rightPane loadAppWithBundleID:rBid];
        }
    });
    if ([CAPrefs isNavigationBundleID:rBid] && ![CAPrefs isNavigationBundleID:lBid]) {
        [[CAIPCBridge shared] syncActiveMapBundleID:rBid];
        [self closeOtherRunningNavigationAppsExcept:rBid];
    } else if ([CAPrefs isNavigationBundleID:lBid] && ![CAPrefs isNavigationBundleID:rBid]) {
        [[CAIPCBridge shared] syncActiveMapBundleID:lBid];
        [self closeOtherRunningNavigationAppsExcept:lBid];
    }

    // Proactively evict idle background heavy apps (Facebook, Safari, etc.) to prevent Jetsam RAM thrashing in 2-Screen!
    NSMutableSet<NSString *> *keepSet = [NSMutableSet set];
    if (lBid.length) [keepSet addObject:lBid];
    if (rBid.length) [keepSet addObject:rBid];
    [[CAAppLauncher shared] evictIdleBackgroundBridgedAppsExcluding:keepSet];

    CALogInfo(@"SPLIT", @"Opened Split-Screen: Left=%@ (%@) | Right=%@ (%@) (ratio=%.2f, wsBounds=%@)",
              lBid, NSStringFromCGRect(self.leftPane.frame),
              rBid, NSStringFromCGRect(self.rightPane.frame),
              self.splitRatio, NSStringFromCGRect(self.view.bounds));
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
}

- (void)focusOrSplitWithPreferredMapApp {
    NSString *mapBid = [self preferredMapBundleID];

    if (self.mode == CAWorkspaceModeHomeGrid) {
        [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:mapBid];
        return;
    }
    if (self.mode == CAWorkspaceModeSingleApp) {
        if ([self.activeSingleBundleID isEqualToString:mapBid]) {
            [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:mapBid];
        } else {
            [self openSplitScreenWithLeft:(self.activeSingleBundleID ?: [CAPrefs shared].leftBundleID) right:mapBid];
        }
        return;
    }
    if (![self.leftBundleID isEqualToString:mapBid] && ![self.rightBundleID isEqualToString:mapBid]) {
        self.rightBundleID = mapBid;
        [self.rightPane loadAppWithBundleID:mapBid];
        [[CAPrefs shared] saveLastActiveSplitLeft:self.leftBundleID right:self.rightBundleID];
    } else {
        [self openSingleApp:mapBid];
    }
}

- (void)focusOrSplitWithWazeApp {
    [self focusOrSplitWithPreferredMapApp];
}

- (void)toggleSplitScreen {
    if (self.mode == CAWorkspaceModeSplitScreen) {
        if (self.leftBundleID.length) {
            [self openSingleApp:self.leftBundleID];
        } else {
            [self showHomeGrid];
        }
    } else if (self.mode == CAWorkspaceModeSingleApp && self.activeSingleBundleID.length) {
        NSString *cur = self.activeSingleBundleID;
        NSString *mapBid = [self preferredMapBundleID];
        if ([CAPrefs isNavigationBundleID:cur]) {
            NSString *mediaBid = [CAPrefs shared].leftBundleID;
            if ([mediaBid isEqualToString:cur] || [CAPrefs isNavigationBundleID:mediaBid]) {
                mediaBid = @"com.google.ios.youtube";
            }
            [self openSplitScreenWithLeft:mediaBid right:cur];
        } else {
            [self openSplitScreenWithLeft:cur right:mapBid];
        }
    } else {
        NSString *lBid = [CAPrefs shared].leftBundleID;
        NSString *rBid = [[CAAppLauncher shared] isAppInstalled:[CAPrefs shared].rightBundleID]
            ? [CAPrefs shared].rightBundleID : [self preferredMapBundleID];
        [self openSplitScreenWithLeft:lBid right:rBid];
    }
}

#pragma mark - Split Controls (Swap, Ratio, Drag, Quick Map & App Picker Sheet)

- (void)swapSplitPanes {
    if (self.mode != CAWorkspaceModeSplitScreen) return;
    CASceneHostView *tmpPane = self.leftPane;
    self.leftPane = self.rightPane;
    self.rightPane = tmpPane;

    NSString *tmpID = self.leftBundleID;
    self.leftBundleID = self.rightBundleID;
    self.rightBundleID = tmpID;

    [[CAPrefs shared] saveLastActiveSplitLeft:self.leftBundleID right:self.rightBundleID];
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
        self.dividerLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.45];
        [[CAPrefs shared] updateValue:@(self.splitRatio) forKey:@"splitRatio"];
        [self.leftPane refreshSceneGeometryForce:YES];
        [self.rightPane refreshSceneGeometryForce:YES];
    }
}

#pragma mark - Quick Map (Waze / Google Maps) & App Switcher Sheet on CarPlay Screen

- (UIButton *)makeQuickActionPillWithTitle:(NSString *)title
                                    active:(BOOL)active
                                    action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
    b.backgroundColor = active
        ? [UIColor colorWithRed:0.12 green:0.68 blue:0.42 alpha:0.96]
        : [UIColor colorWithWhite:1.0 alpha:0.12];
    b.layer.cornerRadius = 8.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = active
        ? [UIColor colorWithRed:0.35 green:0.98 blue:0.70 alpha:0.85].CGColor
        : [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)presentInlineAppPickerMenu {
    [self dismissInlinePicker];

    CGRect vb = self.view.bounds;
    if (vb.size.width < 120 || vb.size.height < 120) return;

    UIControl *backdrop = [[UIControl alloc] initWithFrame:vb];
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.66];
    [backdrop addTarget:self action:@selector(dismissInlinePicker) forControlEvents:UIControlEventTouchUpInside];

    CGFloat cardW = MIN(vb.size.width - 16.0, 474.0);
    CGFloat cardH = MIN(vb.size.height - 10.0, 320.0);
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake((vb.size.width - cardW) * 0.5,
                                                            (vb.size.height - cardH) * 0.5,
                                                            cardW, cardH)];
    card.backgroundColor = [UIColor colorWithRed:0.09 green:0.11 blue:0.15 alpha:0.98];
    card.layer.cornerRadius = 15.0;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;

    // Row 1: [▢ Về 1 Màn / ◫ Chia 2 Màn] [🎬 Full] [🗺 Waze] [📍 G.Maps] [⇄ Đảo] [Đóng]
    NSString *curMap = [self preferredMapBundleID];
    BOOL isWaze = [curMap isEqualToString:@"com.waze.iphone"];
    BOOL isGMaps = [curMap isEqualToString:@"com.google.Maps"];
    BOOL isSplitNow = (self.mode == CAWorkspaceModeSplitScreen);

    CGFloat topY = 7.0;
    CGFloat gap = 4.0;
    CGFloat closeW = 44.0;
    CGFloat availPillsW = cardW - 18.0 - closeW - gap * 5.0;
    CGFloat modeBtnW = floor(availPillsW * 0.25);
    CGFloat fullBtnW = floor(availPillsW * 0.17);
    CGFloat mapBtnW  = floor(availPillsW * 0.21);
    CGFloat swapBtnW = availPillsW - modeBtnW - fullBtnW - mapBtnW * 2.0;

    UIButton *modeToggleBtn = [self makeQuickActionPillWithTitle:(isSplitNow ? @"▢ Về 1 Màn" : @"◫ Chia 2 Màn")
                                                          active:YES
                                                          action:@selector(handleQuickToggleModeFromSheet)];
    modeToggleBtn.frame = CGRectMake(9.0, topY, modeBtnW, 27.0);

    UIButton *cinemaBtn = [self makeQuickActionPillWithTitle:@"🎬 Full"
                                                      active:self.cinemaFullscreenActive
                                                      action:@selector(handleQuickOpenCinemaFromSheet)];
    cinemaBtn.frame = CGRectMake(CGRectGetMaxX(modeToggleBtn.frame) + gap, topY, fullBtnW, 27.0);

    UIButton *wazeBtn = [self makeQuickActionPillWithTitle:@"🗺 Waze" active:isWaze action:@selector(handleQuickPickWaze)];
    wazeBtn.frame = CGRectMake(CGRectGetMaxX(cinemaBtn.frame) + gap, topY, mapBtnW, 27.0);

    UIButton *gmapsBtn = [self makeQuickActionPillWithTitle:@"📍 G.Maps" active:isGMaps action:@selector(handleQuickPickGoogleMaps)];
    gmapsBtn.frame = CGRectMake(CGRectGetMaxX(wazeBtn.frame) + gap, topY, mapBtnW, 27.0);

    UIButton *swapBtn = [self makeQuickActionPillWithTitle:@"⇄ Đảo" active:NO action:@selector(handleQuickSwapFromSheet)];
    swapBtn.frame = CGRectMake(CGRectGetMaxX(gmapsBtn.frame) + gap, topY, swapBtnW, 27.0);

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [closeBtn setTitle:@"Đóng" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.42 blue:0.40 alpha:1.0] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
    closeBtn.frame = CGRectMake(cardW - 9.0 - closeW, topY, closeW, 27.0);
    [closeBtn addTarget:self action:@selector(dismissInlinePicker) forControlEvents:UIControlEventTouchUpInside];

    // Row 2: [50:50] [60:40] [⌨ Phím] [🫧 Bong bóng] [⏹ Tắt Map]
    NSInteger bMode = [CAPrefs shared].bubbleDisplayMode;
    NSString *bubTitle = (bMode == 0) ? @"🫧 B.Bóng: TẮT" : @"🫧 B.Bóng: BẬT";
    CGFloat row2Y = 38.0;
    CGFloat r2Avail = cardW - 18.0 - gap * 4.0;
    CGFloat r50W  = floor(r2Avail * 0.14);
    CGFloat r60W  = floor(r2Avail * 0.14);
    CGFloat kbW   = floor(r2Avail * 0.16);
    CGFloat bubW  = floor(r2Avail * 0.30);
    CGFloat killW = r2Avail - r50W - r60W - kbW - bubW;

    UIButton *ratio50Btn = [self makeQuickActionPillWithTitle:@"50:50"
                                                       active:(fabs(self.splitRatio - 0.50) < 0.04)
                                                       action:@selector(handleQuickRatio50FromSheet)];
    ratio50Btn.frame = CGRectMake(9.0, row2Y, r50W, 26.0);

    UIButton *ratio60Btn = [self makeQuickActionPillWithTitle:@"60:40"
                                                       active:(fabs(self.splitRatio - 0.60) < 0.06)
                                                       action:@selector(handleQuickRatio60FromSheet)];
    ratio60Btn.frame = CGRectMake(CGRectGetMaxX(ratio50Btn.frame) + gap, row2Y, r60W, 26.0);

    UIButton *kbBtn = [self makeQuickActionPillWithTitle:@"⌨ Phím"
                                                  active:self.onCarKeyboardVisible
                                                  action:@selector(handleQuickKeyboardFromSheet)];
    kbBtn.frame = CGRectMake(CGRectGetMaxX(ratio60Btn.frame) + gap, row2Y, kbW, 26.0);

    UIButton *bubbleToggleBtn = [self makeQuickActionPillWithTitle:bubTitle
                                                            active:(bMode != 0)
                                                            action:@selector(handleQuickToggleBubbleModeFromSheet)];
    bubbleToggleBtn.frame = CGRectMake(CGRectGetMaxX(kbBtn.frame) + gap, row2Y, bubW, 26.0);

    BOOL wazeRunning = [[CAAppLauncher shared] isProcessRunningForBundleID:@"com.waze.iphone"];
    BOOL gmapsRunning = [[CAAppLauncher shared] isProcessRunningForBundleID:@"com.google.Maps"];
    NSString *killTitle = wazeRunning ? @"⏹ Tắt Waze"
                        : (gmapsRunning ? @"⏹ Tắt G.Maps" : @"⏹ Đóng Map");
    UIButton *killMapBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [killMapBtn setTitle:killTitle forState:UIControlStateNormal];
    [killMapBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.55 blue:0.52 alpha:1.0] forState:UIControlStateNormal];
    killMapBtn.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
    killMapBtn.backgroundColor = [UIColor colorWithRed:0.35 green:0.08 blue:0.10 alpha:0.85];
    killMapBtn.layer.cornerRadius = 8.0;
    killMapBtn.layer.borderWidth = 1.0;
    killMapBtn.layer.borderColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.34 alpha:0.48].CGColor;
    killMapBtn.frame = CGRectMake(CGRectGetMaxX(bubbleToggleBtn.frame) + gap, row2Y, killW, 26.0);
    [killMapBtn addTarget:self action:@selector(handleQuickKillMapFromSheet) forControlEvents:UIControlEventTouchUpInside];

    // Row 3: 4 Direct App-Assignment Tabs right on CarPlay Screen (zero need to touch iPhone!)
    UISegmentedControl *sideSeg = [[UISegmentedControl alloc] initWithItems:@[
        @"1 Màn",
        @"Màn 1 (Trái)",
        @"Màn 2 (Phải)",
        @"🎬 Full Phim"
    ]];
    if (@available(iOS 13.0, *)) {
        sideSeg.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        sideSeg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        sideSeg.selectedSegmentTintColor = [UIColor colorWithRed:0.12 green:0.65 blue:0.40 alpha:1.0];
    }
    [sideSeg setTitleTextAttributes:@{
        NSForegroundColorAttributeName : [UIColor colorWithWhite:0.92 alpha:1.0],
        NSFontAttributeName : [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold]
    } forState:UIControlStateNormal];
    [sideSeg setTitleTextAttributes:@{
        NSForegroundColorAttributeName : [UIColor whiteColor],
        NSFontAttributeName : [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy]
    } forState:UIControlStateSelected];
    NSInteger defaultSlot = (self.mode == CAWorkspaceModeSingleApp) ? 0 : self.pickerTargetSlot;
    if (self.mode == CAWorkspaceModeSplitScreen && (defaultSlot != 1 && defaultSlot != 2)) {
        defaultSlot = 1;
    }
    if (defaultSlot < 0 || defaultSlot > 3) defaultSlot = 0;
    self.pickerTargetSlot = defaultSlot;
    sideSeg.selectedSegmentIndex = defaultSlot;
    sideSeg.frame = CGRectMake(9.0, 69.0, cardW - 18.0, 27.0);
    [sideSeg addTarget:self action:@selector(handlePickerSideChanged:) forControlEvents:UIControlEventValueChanged];

    UIScrollView *listScroll = [[UIScrollView alloc] initWithFrame:CGRectMake(8.0, 101.0, cardW - 16.0, cardH - 107.0)];
    NSMutableArray<CAAppEntry *> *apps = [NSMutableArray arrayWithArray:[[CAAppLauncher shared] bridgedAppEntries]];
    // Also surface any newly installed movie/sport app (TorrPlayer, Aces, IPTV, VLC, SenPlayer...) automatically!
    NSMutableSet<NSString *> *seenBids = [NSMutableSet set];
    for (CAAppEntry *e in apps) { if (e.bundleID.length) [seenBids addObject:e.bundleID]; }
    for (CAAppEntry *e in [[CAAppLauncher shared] allAvailableApps]) {
        if (!e.bundleID.length || [seenBids containsObject:e.bundleID]) continue;
        NSString *lowName = (e.displayName ?: @"").lowercaseString;
        if ([CAPrefs isMediaOrCinemaCandidateBundleID:e.bundleID] ||
            [lowName containsString:@"torr"] ||
            [lowName containsString:@"ace"] ||
            [lowName containsString:@"sport"] ||
            [lowName containsString:@"iptv"]) {
            [apps addObject:e];
            [seenBids addObject:e.bundleID];
        }
    }
    NSInteger cols = 4;
    CGFloat cellW = floor((cardW - 16.0) / cols);
    CGFloat cellH = 74.0;

    for (NSUInteger i = 0; i < apps.count; i++) {
        CAAppEntry *entry = apps[i];
        NSInteger r = (NSInteger)(i / cols);
        NSInteger c = (NSInteger)(i % cols);

        UIControl *tile = [[UIControl alloc] initWithFrame:CGRectMake(c * cellW, r * cellH, cellW, cellH)];
        tile.accessibilityIdentifier = entry.bundleID;
        [tile addTarget:self action:@selector(handleInlinePickerAppSelected:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake((cellW - 42.0) * 0.5, 4.0, 42.0, 42.0)];
        iv.image = entry.icon;
        iv.layer.cornerRadius = 10.0;
        iv.clipsToBounds = YES;
        iv.userInteractionEnabled = NO;

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(2.0, 48.0, cellW - 4.0, 18.0)];
        lbl.text = entry.displayName;
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.userInteractionEnabled = NO;

        [tile addSubview:iv];
        [tile addSubview:lbl];
        [listScroll addSubview:tile];
    }
    NSInteger rows = (NSInteger)((apps.count + cols - 1) / cols);
    listScroll.contentSize = CGSizeMake(cardW - 16.0, rows * cellH + 8.0);

    [card addSubview:modeToggleBtn];
    [card addSubview:cinemaBtn];
    [card addSubview:wazeBtn];
    [card addSubview:gmapsBtn];
    [card addSubview:swapBtn];
    [card addSubview:closeBtn];
    [card addSubview:ratio50Btn];
    [card addSubview:ratio60Btn];
    [card addSubview:kbBtn];
    [card addSubview:bubbleToggleBtn];
    [card addSubview:killMapBtn];
    [card addSubview:sideSeg];
    [card addSubview:listScroll];
    [backdrop addSubview:card];
    [self.view addSubview:backdrop];
    self.pickerBackdrop = backdrop;
}

- (void)handleQuickToggleModeFromSheet {
    [self dismissInlinePicker];
    [self toggleSplitScreen];
}

- (void)handleQuickRatio50FromSheet {
    [self dismissInlinePicker];
    if (self.mode != CAWorkspaceModeSplitScreen) {
        [self toggleSplitScreen];
    }
    [self applySplitRatio:0.50 animated:YES];
}

- (void)handleQuickRatio60FromSheet {
    [self dismissInlinePicker];
    if (self.mode != CAWorkspaceModeSplitScreen) {
        [self toggleSplitScreen];
    }
    [self applySplitRatio:0.60 animated:YES];
}

- (void)handleQuickToggleBubbleModeFromSheet {
    NSInteger cur = [CAPrefs shared].bubbleDisplayMode;
    // Toggle directly between Smart Auto (1-pane show, 2-pane hide) <-> Off, or from Always -> Off
    NSInteger next = (cur == 0) ? 1 : 0;
    [[CAPrefs shared] updateValue:@(next) forKey:@"bubbleDisplayMode"];
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
    [self presentInlineAppPickerMenu];
}

- (void)handleQuickKillMapFromSheet {
    [self dismissInlinePicker];
    [self closeMapOrRightAppFromUserAction];
}

- (void)closeMapOrRightAppFromUserAction {
    if (self.mode == CAWorkspaceModeSplitScreen) {
        BOOL rightIsMap = [CAPrefs isNavigationBundleID:self.rightBundleID];
        BOOL leftIsMap = [CAPrefs isNavigationBundleID:self.leftBundleID];
        if (rightIsMap || !leftIsMap) {
            NSString *closingBid = self.rightBundleID;
            NSString *keepBid = self.leftBundleID.length ? self.leftBundleID : @"com.google.ios.youtube";
            [self.rightPane teardownHostedSceneAndRestore:NO];
            if (closingBid.length) {
                [[CAAppLauncher shared] closeAppCompletely:closingBid];
            }
            if ([[CAAppLauncher shared] isProcessRunningForBundleID:@"com.waze.iphone"] &&
                ![keepBid isEqualToString:@"com.waze.iphone"]) {
                [[CAAppLauncher shared] closeAppCompletely:@"com.waze.iphone"];
            }
            [self openSingleApp:keepBid];
            return;
        } else {
            NSString *closingBid = self.leftBundleID;
            NSString *keepBid = self.rightBundleID.length ? self.rightBundleID : @"com.google.ios.youtube";
            [self.leftPane teardownHostedSceneAndRestore:NO];
            if (closingBid.length) {
                [[CAAppLauncher shared] closeAppCompletely:closingBid];
            }
            [self openSingleApp:keepBid];
            return;
        }
    } else if (self.mode == CAWorkspaceModeSingleApp && [CAPrefs isNavigationBundleID:self.activeSingleBundleID]) {
        NSString *closingBid = self.activeSingleBundleID;
        [self.leftPane showClosedPlaceholderForBundleID:closingBid];
        [[CAAppLauncher shared] closeAppCompletely:closingBid];
        return;
    }

    // Even when in 1-pane YouTube or Home Grid, ensure background Waze / Google Maps processes are cleanly shut down
    if ([[CAAppLauncher shared] isProcessRunningForBundleID:@"com.waze.iphone"]) {
        [[CAAppLauncher shared] closeAppCompletely:@"com.waze.iphone"];
    }
    if ([[CAAppLauncher shared] isProcessRunningForBundleID:@"com.google.Maps"]) {
        [[CAAppLauncher shared] closeAppCompletely:@"com.google.Maps"];
    }
    if ([self.delegate respondsToSelector:@selector(splitWorkspaceDidUpdateState:)]) {
        [self.delegate splitWorkspaceDidUpdateState:self];
    }
}

- (void)refreshHostedPresentersAfterScreenReturn {
    if (self.mode == CAWorkspaceModeSingleApp) {
        [self.leftPane refreshPresenterAfterScreenReturn];
    } else if (self.mode == CAWorkspaceModeSplitScreen) {
        [self.leftPane refreshPresenterAfterScreenReturn];
        [self.rightPane refreshPresenterAfterScreenReturn];
    }
}

- (NSArray<NSString *> *)currentlyVisibleMediaBundleIDs {
    NSMutableArray<NSString *> *res = [NSMutableArray array];
    if (self.mode == CAWorkspaceModeSingleApp && self.activeSingleBundleID.length) {
        if (![CAPrefs isNavigationBundleID:self.activeSingleBundleID]) {
            [res addObject:self.activeSingleBundleID];
        }
    } else if (self.mode == CAWorkspaceModeSplitScreen) {
        if (self.leftBundleID.length && ![CAPrefs isNavigationBundleID:self.leftBundleID]) {
            [res addObject:self.leftBundleID];
        }
        if (self.rightBundleID.length && ![CAPrefs isNavigationBundleID:self.rightBundleID] &&
            ![res containsObject:self.rightBundleID]) {
            [res addObject:self.rightBundleID];
        }
    }
    return res;
}

- (void)handleQuickPickWaze {
    [self dismissInlinePicker];
    if (self.mode != CAWorkspaceModeSplitScreen) {
        [[CAPrefs shared] selectPreferredMapBundleID:@"com.waze.iphone"];
        [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:@"com.waze.iphone"];
    } else {
        [self selectAndApplyPreferredMapBundleID:@"com.waze.iphone"];
    }
}

- (void)handleQuickPickGoogleMaps {
    [self dismissInlinePicker];
    if (self.mode != CAWorkspaceModeSplitScreen) {
        [[CAPrefs shared] selectPreferredMapBundleID:@"com.google.Maps"];
        [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:@"com.google.Maps"];
    } else {
        [self selectAndApplyPreferredMapBundleID:@"com.google.Maps"];
    }
}

- (void)handleQuickSwapFromSheet {
    [self dismissInlinePicker];
    if (self.mode == CAWorkspaceModeSplitScreen) {
        [self swapSplitPanes];
    }
}

- (void)handleQuickKeyboardFromSheet {
    [self dismissInlinePicker];
    [self toggleManualOnCarKeyboard];
}

- (void)handleQuickOpenCinemaFromSheet {
    [self dismissInlinePicker];
    NSString *target = nil;
    if (self.mode == CAWorkspaceModeSingleApp && self.activeSingleBundleID.length &&
        ![CAPrefs isNavigationBundleID:self.activeSingleBundleID]) {
        target = self.activeSingleBundleID;
    } else if (self.mode == CAWorkspaceModeSplitScreen && self.leftBundleID.length &&
               ![CAPrefs isNavigationBundleID:self.leftBundleID]) {
        target = self.leftBundleID;
    } else {
        target = [CAPrefs shared].preferredCinemaBundleID ?: @"com.google.ios.youtube";
    }
    [self openCinemaFullscreenWithApp:target];
}

- (void)handlePickerSideChanged:(UISegmentedControl *)seg {
    self.pickerTargetSlot = seg.selectedSegmentIndex;
}

- (void)handleInlinePickerAppSelected:(UIControl *)sender {
    NSString *bid = sender.accessibilityIdentifier;
    NSInteger slot = self.pickerTargetSlot;
    [self dismissInlinePicker];
    if (!bid.length) return;

    if (![[CAPrefs shared] isAppBridged:bid]) {
        [[CAPrefs shared] setApp:bid bridged:YES];
    }

    // Slot 0: Open chosen app in normal 1-Screen (keeping Left CarPlay Toolbar visible!)
    if (slot == 0) {
        if (self.cinemaFullscreenActive) {
            [self setCinemaFullscreenActive:NO animated:NO];
        }
        [self openSingleApp:bid];
        if (self.cinemaFullscreenActive) {
            [self setCinemaFullscreenActive:NO animated:NO];
        }
        return;
    }
    // Slot 3: Open ANY chosen app (YouTube, TorrPlayer, Aces, IPTV, Safari...) directly in Full-Screen!
    if (slot == 3) {
        [[CAPrefs shared] selectPreferredCinemaBundleID:bid];
        [self openCinemaFullscreenWithApp:bid];
        return;
    }

    BOOL toRight = (slot == 2);

    if (self.mode != CAWorkspaceModeSplitScreen) {
        if (toRight) {
            if ([CAPrefs isNavigationBundleID:bid]) {
                [[CAPrefs shared] selectPreferredMapBundleID:bid];
            }
            [self openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:bid];
        } else {
            [self openSplitScreenWithLeft:bid right:[self preferredMapBundleID]];
        }
        return;
    }

    if (toRight) {
        if ([self.leftBundleID isEqualToString:bid]) {
            [self swapSplitPanes];
            return;
        }
        if ([CAPrefs isNavigationBundleID:bid]) {
            [[CAPrefs shared] selectPreferredMapBundleID:bid];
            [[CAIPCBridge shared] syncActiveMapBundleID:bid];
            [self closeOtherRunningNavigationAppsExcept:bid];
        }
        self.rightBundleID = bid;
        [self.rightPane loadAppWithBundleID:bid];
    } else {
        if ([self.rightBundleID isEqualToString:bid]) {
            [self swapSplitPanes];
            return;
        }
        if ([CAPrefs isNavigationBundleID:bid] && ![CAPrefs isNavigationBundleID:self.rightBundleID]) {
            [[CAPrefs shared] selectPreferredMapBundleID:bid];
            [[CAIPCBridge shared] syncActiveMapBundleID:bid];
            [self closeOtherRunningNavigationAppsExcept:bid];
        }
        self.leftBundleID = bid;
        [self.leftPane loadAppWithBundleID:bid];
    }
    [[CAPrefs shared] saveLastActiveSplitLeft:self.leftBundleID right:self.rightBundleID];
}

- (void)dismissInlinePicker {
    if (self.pickerBackdrop) {
        [self.pickerBackdrop removeFromSuperview];
        self.pickerBackdrop = nil;
    }
}

- (BOOL)isYouTubeIPadLayoutCurrentlyActive {
    return (self.mode == CAWorkspaceModeSingleApp && self.leftPane && self.leftPane.iPadTwoColumnMode);
}

- (void)refreshYouTubeIPadLayoutFromPrefs {
    BOOL wantIPad = (self.mode == CAWorkspaceModeSingleApp &&
                     !self.cinemaFullscreenActive &&
                     [CAPrefs shared].youtubeIpadLayoutOnSingleScreen &&
                     [self.activeSingleBundleID isEqualToString:@"com.google.ios.youtube"]);
    self.leftPane.iPadTwoColumnMode = wantIPad;
    self.rightPane.iPadTwoColumnMode = NO;
}

- (void)teardownAllHostedScenesAndRestore:(BOOL)restore {
    [self dismissInlinePicker];
    [self hideOnCarKeyboardForBundleID:nil];
    [self.leftPane teardownHostedSceneAndRestore:restore];
    [self.rightPane teardownHostedSceneAndRestore:restore];
    self.mode = CAWorkspaceModeHomeGrid;
}

@end
