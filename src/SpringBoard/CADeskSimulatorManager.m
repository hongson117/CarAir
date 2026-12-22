#import "CADeskSimulatorManager.h"
#import "CACarPlayManager.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CAWazeBubbleView.h"
#import "CAPrefs.h"
#import "CALogger.h"
#import "CARootPath.h"
#include <notify.h>
#include <dlfcn.h>

@interface CAPassthroughWindow : UIWindow
@end

@implementation CAPassthroughWindow
- (BOOL)_canShowWhileLocked {
    return YES;
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}
@end

@interface CADeskSimulatorWindow : UIWindow
@end

@implementation CADeskSimulatorWindow
- (BOOL)_canShowWhileLocked {
    return YES;
}
@end

@interface CADeskHostViewController : UIViewController
@end

@implementation CADeskHostViewController
- (BOOL)_canShowWhileLocked {
    return YES;
}
@end

@interface CADeskSimulatorManager ()
@property (nonatomic, assign, readwrite, getter=isPresentingSimulator) BOOL presentingSimulator;
@property (nonatomic, strong, readwrite) CASplitWorkspaceViewController *deskWorkspace;
@property (nonatomic, strong) UIWindow *simulatorWindow;
@property (nonatomic, strong) UIView *landscapeStage;
@property (nonatomic, strong) UIView *dockStrip;
@property (nonatomic, strong) UILabel *clockLabel;
@property (nonatomic, strong) UIButton *dockSplitButton;
@property (nonatomic, strong) NSTimer *clockTimer;
@property (nonatomic, strong) CAWazeBubbleView *deskWazeBubble;
@property (nonatomic, assign) BOOL wirelessCompactMode;

@property (nonatomic, strong) CAPassthroughWindow *floatingPillWindow;
@property (nonatomic, strong) UIControl *floatingPillButton;
@end

@implementation CADeskSimulatorManager

+ (instancetype)shared {
    static CADeskSimulatorManager *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[CADeskSimulatorManager alloc] init];
    });
    return inst;
}

- (UIWindowScene *)activeMainWindowScene {
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)sc;
            if (ws.screen == [UIScreen mainScreen]) {
                return ws;
            }
        }
    }
    return nil;
}

- (void)start {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        [self registerControlNotifications];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handlePrefsChanged)
                                                     name:kCAPrefsChangedNotification
                                                   object:nil];
        [self updateFloatingPillVisibility];
        if ([CAPrefs shared].deskSimulatorEnabled) {
            [[CAPrefs shared] updateValue:@NO forKey:@"deskSimulatorEnabled"];
        }
    });
}

- (void)registerControlNotifications {
    __weak typeof(self) weakSelf = self;
    int t1 = 0, t2 = 0, t3 = 0, t4 = 0, t5 = 0, t6 = 0, t7 = 0, t8 = 0, t9 = 0, t10 = 0, t11 = 0;

    notify_register_dispatch("com.carair.desk.on", &t1, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf presentSimulator];
    });
    notify_register_dispatch("com.carair.desk.off", &t2, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf dismissSimulator];
    });
    notify_register_dispatch("com.carair.desk.toggle", &t3, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf toggleSimulator];
    });
    notify_register_dispatch("com.carair.wireless.sim.on", &t10, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf setWirelessViewportModeEnabled:YES];
    });
    notify_register_dispatch("com.carair.wireless.sim.off", &t11, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf setWirelessViewportModeEnabled:NO];
    });
    notify_register_dispatch("com.carair.split.open", &t4, dispatch_get_main_queue(), ^(__unused int t) {
        if (!weakSelf.isPresentingSimulator) [weakSelf presentSimulator];
        [weakSelf.deskWorkspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID
                                                  right:[CAPrefs shared].rightBundleID];
    });
    notify_register_dispatch("com.carair.split.close", &t5, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf.deskWorkspace showHomeGrid];
    });
    notify_register_dispatch("com.carair.split.swap", &t6, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf.deskWorkspace swapSplitPanes];
        [[CACarPlayManager shared].carWorkspace swapSplitPanes];
    });
    notify_register_dispatch("com.carair.split.ratio", &t7, dispatch_get_main_queue(), ^(__unused int t) {
        [[CAPrefs shared] reload];
        CGFloat r = [CAPrefs shared].splitRatio;
        [weakSelf.deskWorkspace applySplitRatio:r animated:YES];
        [[CACarPlayManager shared].carWorkspace applySplitRatio:r animated:YES];
    });
    notify_register_dispatch("com.carair.screenshot", &t8, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf captureScreenshot];
    });
    notify_register_dispatch("com.carair.bubble.style", &t9, dispatch_get_main_queue(), ^(__unused int t) {
        [[CAPrefs shared] reload];
        [weakSelf.deskWazeBubble refreshAppearanceAndPositionInSuperviewAnimated:YES];
    });
}

- (void)syncDeskBubbleVisibility {
    if (!self.deskWazeBubble) return;
    NSInteger mode = self.deskWorkspace ? (NSInteger)self.deskWorkspace.mode : 0;
    NSString *singleBid = self.deskWorkspace ? self.deskWorkspace.activeSingleBundleID : nil;
    BOOL cinemaFull = (self.deskWorkspace && self.deskWorkspace.mode == CAWorkspaceModeSingleApp && self.deskWorkspace.isCinemaFullscreenActive);
    BOOL vis = [[CAPrefs shared] shouldShowBubbleForOverlayVisible:YES workspaceMode:mode singleBundleID:singleBid];
    if (cinemaFull && [CAPrefs shared].bubbleDisplayMode == 1) {
        vis = NO;
    }
    self.deskWazeBubble.suppressedByWorkspaceMode = !vis;
    self.deskWazeBubble.hidden = !vis;
    if (vis) {
        [self.deskWazeBubble refreshAppearanceAndPositionInSuperviewAnimated:NO];
        [self.deskWazeBubble.superview bringSubviewToFront:self.deskWazeBubble];
    }
    [[CAIPCBridge shared] setGPSFallbackActive:vis];
}

- (void)handlePrefsChanged {
    [self updateFloatingPillVisibility];
    [self syncDeskBubbleVisibility];
    if (![CAPrefs shared].enabled && self.isPresentingSimulator) {
        [self dismissSimulator];
    }
}

#pragma mark - Branded 3D Floating Quick-Launch Pill on iPhone Screen

- (void)updateFloatingPillVisibility {
    BOOL shouldShow = [CAPrefs shared].enabled && [CAPrefs shared].showFloatingDeskButton && !self.isPresentingSimulator;
    if (!shouldShow) {
        self.floatingPillWindow.hidden = YES;
        return;
    }

    if (!self.floatingPillWindow) {
        UIWindowScene *ws = [self activeMainWindowScene];
        CGRect screenBounds = [UIScreen mainScreen].bounds;
        self.floatingPillWindow = ws
            ? [[CAPassthroughWindow alloc] initWithWindowScene:ws]
            : [[CAPassthroughWindow alloc] initWithFrame:screenBounds];
        self.floatingPillWindow.frame = screenBounds;
        self.floatingPillWindow.windowLevel = UIWindowLevelStatusBar + 35.0;
        self.floatingPillWindow.backgroundColor = [UIColor clearColor];

        UIViewController *rootVC = [[CADeskHostViewController alloc] init];
        rootVC.view.backgroundColor = [UIColor clearColor];
        self.floatingPillWindow.rootViewController = rootVC;

        UIControl *pill = [[UIControl alloc] initWithFrame:CGRectMake(screenBounds.size.width - 106.0, screenBounds.size.height - 96.0, 96.0, 36.0)];
        pill.backgroundColor = [UIColor colorWithRed:0.07 green:0.16 blue:0.14 alpha:0.94];
        pill.layer.cornerRadius = 18.0;
        pill.layer.borderWidth = 1.2;
        pill.layer.borderColor = [UIColor colorWithRed:0.22 green:0.88 blue:0.62 alpha:0.55].CGColor;
        pill.layer.shadowColor = [UIColor blackColor].CGColor;
        pill.layer.shadowOpacity = 0.30;
        pill.layer.shadowRadius = 6.0;
        pill.layer.shadowOffset = CGSizeMake(0, 2);
        [pill addTarget:self action:@selector(presentSimulator) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *logoView = [[UIImageView alloc] initWithFrame:CGRectMake(6.0, 6.0, 24.0, 24.0)];
        logoView.image = [[CAAppLauncher shared] carAirBrandIcon];
        logoView.contentMode = UIViewContentModeScaleAspectFit;
        logoView.layer.cornerRadius = 6.0;
        logoView.clipsToBounds = YES;
        logoView.userInteractionEnabled = NO;
        [pill addSubview:logoView];

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(34.0, 0, 56.0, 36.0)];
        lbl.text = @"CarAir";
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightHeavy];
        lbl.userInteractionEnabled = NO;
        [pill addSubview:lbl];

        UIPanGestureRecognizer *drag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleFloatingPillPan:)];
        [pill addGestureRecognizer:drag];

        [rootVC.view addSubview:pill];
        self.floatingPillButton = pill;
    }
    self.floatingPillWindow.hidden = NO;
}

- (void)handleFloatingPillPan:(UIPanGestureRecognizer *)pan {
    UIView *v = pan.view;
    if (!v || !v.superview) return;
    CGPoint delta = [pan translationInView:v.superview];
    CGPoint c = CGPointMake(v.center.x + delta.x, v.center.y + delta.y);
    CGRect sb = v.superview.bounds;
    c.x = MAX(50.0, MIN(sb.size.width - 50.0, c.x));
    c.y = MAX(44.0, MIN(sb.size.height - 44.0, c.y));
    v.center = c;
    [pan setTranslation:CGPointZero inView:v.superview];
}

#pragma mark - 16:9 Landscape CarPlay Desk Simulator

- (void)toggleSimulator {
    if (self.isPresentingSimulator) {
        [self dismissSimulator];
    } else {
        [self presentSimulator];
    }
}

- (void)wakeScreenIfNeeded {
    Class blCls = NSClassFromString(@"SBBacklightController");
    if (blCls && [blCls respondsToSelector:@selector(sharedInstance)]) {
        SBBacklightController *bl = [blCls sharedInstance];
        if ([bl respondsToSelector:@selector(turnOnScreenFullyWithBacklightSource:)]) {
            [bl turnOnScreenFullyWithBacklightSource:1];
        }
    }
    Class lsCls = NSClassFromString(@"SBLockScreenManager");
    if (lsCls && [lsCls respondsToSelector:@selector(sharedInstance)]) {
        SBLockScreenManager *ls = [lsCls sharedInstance];
        if ([ls respondsToSelector:@selector(isUILocked)] && [ls isUILocked]) {
            if ([ls respondsToSelector:@selector(unlockUIFromSource:withOptions:)]) {
                [ls unlockUIFromSource:1 withOptions:nil];
            }
        }
    }
}

- (void)presentSimulator {
    if (self.isPresentingSimulator) return;
    [self wakeScreenIfNeeded];
    self.presentingSimulator = YES;
    [self updateFloatingPillVisibility];

    CGRect portraitBounds = [UIScreen mainScreen].bounds;
    CGFloat landW = MAX(portraitBounds.size.width, portraitBounds.size.height); // 736
    CGFloat landH = MIN(portraitBounds.size.width, portraitBounds.size.height); // 414

    UIWindowScene *ws = [self activeMainWindowScene];
    UIWindow *win = ws
        ? [[CADeskSimulatorWindow alloc] initWithWindowScene:ws]
        : [[CADeskSimulatorWindow alloc] initWithFrame:portraitBounds];
    win.frame = portraitBounds;
    win.windowLevel = UIWindowLevelAlert + 250.0;
    win.backgroundColor = [UIColor blackColor];

    UIViewController *hostVC = [[CADeskHostViewController alloc] init];
    hostVC.view.backgroundColor = [UIColor blackColor];
    win.rootViewController = hostVC;

    UIView *stage = [[UIView alloc] initWithFrame:CGRectMake(0, 0, landW, landH)];
    stage.center = CGPointMake(CGRectGetMidX(portraitBounds), CGRectGetMidY(portraitBounds));
    stage.transform = CGAffineTransformMakeRotation((CGFloat)M_PI_2);
    stage.backgroundColor = [UIColor blackColor];
    stage.clipsToBounds = YES;
    [hostVC.view addSubview:stage];
    self.landscapeStage = stage;

    CGFloat dockW = 58.0;
    CGFloat contentW = landW - dockW;

    CASplitWorkspaceViewController *workspace = [[CASplitWorkspaceViewController alloc] init];
    workspace.delegate = self;
    workspace.targetDisplayConfiguration = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
    [hostVC addChildViewController:workspace];
    workspace.view.frame = CGRectMake(0, 0, contentW, landH);
    [stage addSubview:workspace.view];
    [workspace didMoveToParentViewController:hostVC];
    self.deskWorkspace = workspace;

    // Right-hand CarPlay Dock strip
    UIView *dock = [[UIView alloc] initWithFrame:CGRectMake(contentW, 0, dockW, landH)];
    dock.backgroundColor = [UIColor colorWithRed:0.11 green:0.12 blue:0.15 alpha:0.98];
    UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1.0, landH)];
    sep.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    sep.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    [dock addSubview:sep];

    UILabel *clock = [[UILabel alloc] initWithFrame:CGRectMake(2, 10, dockW - 4, 20)];
    clock.textColor = [UIColor whiteColor];
    clock.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    clock.textAlignment = NSTextAlignmentCenter;
    [dock addSubview:clock];
    self.clockLabel = clock;
    [self updateClockText];

    self.clockTimer = [NSTimer scheduledTimerWithTimeInterval:15.0
                                                       target:self
                                                     selector:@selector(updateClockText)
                                                     userInfo:nil
                                                      repeats:YES];

    NSString *rightDockBid = [workspace preferredMapBundleID];
    NSArray<NSString *> *quickDockBids = @[
        [CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube",
        rightDockBid
    ];
    for (NSUInteger i = 0; i < quickDockBids.count; i++) {
        NSString *bid = quickDockBids[i];
        UIButton *appBtn = [UIButton buttonWithType:UIButtonTypeCustom];
        appBtn.frame = CGRectMake((dockW - 40.0) * 0.5, 48.0 + i * 52.0, 40.0, 40.0);
        UIImage *icon = [[CAAppLauncher shared] iconForBundleID:bid];
        if (icon) [appBtn setImage:icon forState:UIControlStateNormal];
        appBtn.layer.cornerRadius = 10.0;
        appBtn.clipsToBounds = YES;
        appBtn.accessibilityIdentifier = bid;
        [appBtn addTarget:self action:@selector(handleDockQuickAppTapped:) forControlEvents:UIControlEventTouchUpInside];
        [dock addSubview:appBtn];
    }

    UIButton *splitBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    splitBtn.frame = CGRectMake((dockW - 42.0) * 0.5, landH - 148.0, 42.0, 40.0);
    splitBtn.autoresizingMask = UIViewAutoresizingFlexibleTopMargin;
    [splitBtn setTitle:@"◫" forState:UIControlStateNormal];
    [splitBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    splitBtn.titleLabel.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
    splitBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.65 blue:0.36 alpha:1.0];
    splitBtn.layer.cornerRadius = 10.0;
    [splitBtn addTarget:self action:@selector(handleDockSplitTapped) forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *splitLP = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleDockSplitLongPressed:)];
    splitLP.minimumPressDuration = 0.75;
    [splitBtn addGestureRecognizer:splitLP];
    [dock addSubview:splitBtn];
    self.dockSplitButton = splitBtn;

    UIButton *homeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    homeBtn.frame = CGRectMake((dockW - 42.0) * 0.5, landH - 98.0, 42.0, 40.0);
    homeBtn.autoresizingMask = UIViewAutoresizingFlexibleTopMargin;
    [homeBtn setTitle:@"⊞" forState:UIControlStateNormal];
    [homeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    homeBtn.titleLabel.font = [UIFont systemFontOfSize:21.0 weight:UIFontWeightSemibold];
    homeBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    homeBtn.layer.cornerRadius = 10.0;
    [homeBtn addTarget:self action:@selector(handleDockHomeTapped) forControlEvents:UIControlEventTouchUpInside];
    [dock addSubview:homeBtn];

    UIButton *exitBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    exitBtn.frame = CGRectMake((dockW - 42.0) * 0.5, landH - 48.0, 42.0, 36.0);
    exitBtn.autoresizingMask = UIViewAutoresizingFlexibleTopMargin;
    [exitBtn setTitle:@"✕" forState:UIControlStateNormal];
    [exitBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.38 blue:0.35 alpha:1.0] forState:UIControlStateNormal];
    exitBtn.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightBold];
    exitBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    exitBtn.layer.cornerRadius = 9.0;
    [exitBtn addTarget:self action:@selector(dismissSimulator) forControlEvents:UIControlEventTouchUpInside];
    [dock addSubview:exitBtn];

    [stage addSubview:dock];
    self.dockStrip = dock;

    // Mount Floating Waze Speed/Limit/Turn Bubble right on top of the 16:9 stage!
    CAWazeBubbleView *bubble = [[CAWazeBubbleView alloc] initWithFrame:CGRectMake(0, 0, 134, 50)];
    bubble.dockOnRightEdge = YES;
    __weak typeof(self) weakSelf = self;
    bubble.onSingleTap = ^{
        [weakSelf.deskWorkspace presentInlineAppPickerMenu];
    };
    [stage addSubview:bubble];
    self.deskWazeBubble = bubble;
    [bubble refreshAppearanceAndPositionInSuperviewAnimated:NO];

    win.hidden = NO;
    [win makeKeyAndVisible];
    self.simulatorWindow = win;

    // Mirror active CarPlay workspace mode (or persisted lastWorkspaceMode) instead of always forcing 2-Screen Split!
    CASplitWorkspaceViewController *carWS = [CACarPlayManager shared].carWorkspace;
    if (carWS && [CACarPlayManager shared].isConnectedToExternalCarPlay && [CACarPlayManager shared].isOverlayVisible) {
        if (carWS.mode == CAWorkspaceModeSingleApp && carWS.activeSingleBundleID.length) {
            [workspace openSingleApp:carWS.activeSingleBundleID];
        } else {
            [workspace openSplitScreenWithLeft:(carWS.leftBundleID ?: [CAPrefs shared].leftBundleID)
                                         right:(carWS.rightBundleID ?: [CAPrefs shared].rightBundleID)];
        }
    } else if ([CAPrefs shared].restoreLastLayout && [CAPrefs shared].lastWorkspaceMode == 1) {
        [workspace openSingleApp:([CAPrefs shared].lastSingleBundleID ?: [CAPrefs shared].leftBundleID)];
    } else {
        [workspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID
                                     right:[CAPrefs shared].rightBundleID];
    }
    [self syncDeskBubbleVisibility];

    if ([CAPrefs shared].wazeKeepAliveBackground) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.isPresentingSimulator && self.deskWorkspace) {
                [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:YES forBundleID:[self.deskWorkspace preferredMapBundleID]];
            }
        });
    }

    CALogInfo(@"CARPLAY", @"Presented 16:9 CarAir Desk Simulator (stage=%.0fx%.0f, wazeBubble=%d).",
              landW, landH, [CAPrefs shared].wazeBubbleEnabled);
}

- (void)setWirelessViewportModeEnabled:(BOOL)enabled {
    if (enabled && !self.isPresentingSimulator) {
        [self presentSimulator];
    }
    if (!self.isPresentingSimulator || !self.landscapeStage || !self.deskWorkspace || !self.dockStrip) return;

    self.wirelessCompactMode = enabled;
    CGRect portraitBounds = [UIScreen mainScreen].bounds;
    CGFloat fullW = MAX(portraitBounds.size.width, portraitBounds.size.height);
    CGFloat fullH = MIN(portraitBounds.size.width, portraitBounds.size.height);

    // 1280x720 @ 2x Wireless CarPlay AirPlay 2 stream = 640x360 logical points
    CGFloat stageW = enabled ? MIN(640.0, fullW) : fullW;
    CGFloat stageH = enabled ? MIN(360.0, fullH) : fullH;
    CGFloat dockW = 58.0;
    CGFloat contentW = stageW - dockW;

    self.landscapeStage.transform = CGAffineTransformIdentity;
    self.landscapeStage.bounds = CGRectMake(0, 0, stageW, stageH);
    self.landscapeStage.center = CGPointMake(CGRectGetMidX(portraitBounds), CGRectGetMidY(portraitBounds));
    self.landscapeStage.transform = CGAffineTransformMakeRotation((CGFloat)M_PI_2);
    self.landscapeStage.layer.cornerRadius = enabled ? 14.0 : 0.0;
    self.landscapeStage.layer.borderWidth = enabled ? 1.2 : 0.0;
    self.landscapeStage.layer.borderColor = [UIColor colorWithRed:0.20 green:0.86 blue:0.60 alpha:0.55].CGColor;

    self.deskWorkspace.view.frame = CGRectMake(0, 0, contentW, stageH);
    self.dockStrip.frame = CGRectMake(contentW, 0, dockW, stageH);

    [self syncDeskBubbleVisibility];
    CALogInfo(@"CARPLAY", @"Desk Simulator Wireless AirPlay 2 viewport=%d (stage=%.0fx%.0f, content=%.0fx%.0f)",
              enabled, stageW, stageH, contentW, stageH);
}

- (void)updateClockText {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm";
    self.clockLabel.text = [df stringFromDate:[NSDate date]];
}

- (void)handleDockQuickAppTapped:(UIButton *)sender {
    NSString *bid = sender.accessibilityIdentifier;
    if (bid.length) {
        [self.deskWorkspace openSingleApp:bid];
    }
}

- (void)handleDockSplitTapped {
    [self.deskWorkspace toggleSplitScreen];
}

- (void)handleDockSplitLongPressed:(UILongPressGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan) {
        [self.deskWorkspace presentInlineAppPickerMenu];
    }
}

- (void)handleDockHomeTapped {
    [self.deskWorkspace showHomeGrid];
}

- (void)splitWorkspaceDidUpdateState:(CASplitWorkspaceViewController *)workspace {
    BOOL isSplit = (workspace.mode == CAWorkspaceModeSplitScreen);
    self.dockSplitButton.backgroundColor = isSplit
        ? [UIColor colorWithRed:0.12 green:0.72 blue:0.38 alpha:1.0]
        : [UIColor colorWithWhite:1.0 alpha:0.16];

    if (self.landscapeStage && self.deskWorkspace && self.dockStrip) {
        CGFloat stageW = self.landscapeStage.bounds.size.width;
        CGFloat stageH = self.landscapeStage.bounds.size.height;
        CGFloat dockW = 58.0;
        BOOL cinemaFull = (workspace.mode == CAWorkspaceModeSingleApp && workspace.isCinemaFullscreenActive);
        self.dockStrip.hidden = cinemaFull;
        CGRect targetWsFrame = cinemaFull ? CGRectMake(0, 0, stageW, stageH) : CGRectMake(0, 0, stageW - dockW, stageH);
        if (!CGRectEqualToRect(self.deskWorkspace.view.frame, targetWsFrame)) {
            self.deskWorkspace.view.frame = targetWsFrame;
        }
    }
    [self syncDeskBubbleVisibility];
}

- (void)splitWorkspaceDidRequestMinimizeToCarHome:(CASplitWorkspaceViewController *)workspace {
    [workspace showHomeGrid];
}

- (void)dismissSimulator {
    if (!self.isPresentingSimulator) return;
    [self.clockTimer invalidate];
    self.clockTimer = nil;

    if (![CACarPlayManager shared].carWorkspace) {
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:@"com.waze.iphone"];
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:@"com.google.Maps"];
        [[CAIPCBridge shared] setGPSFallbackActive:NO];
    }

    [self.deskWazeBubble removeFromSuperview];
    self.deskWazeBubble = nil;

    CASplitWorkspaceViewController *closingWS = self.deskWorkspace;
    BOOL carActive = ([CACarPlayManager shared].isConnectedToExternalCarPlay &&
                      [CACarPlayManager shared].carWorkspace != nil);
    [self.deskWorkspace teardownAllHostedScenesAndRestore:!carActive];
    self.deskWorkspace = nil;

    self.simulatorWindow.hidden = YES;
    self.simulatorWindow.rootViewController = nil;
    self.simulatorWindow = nil;
    self.landscapeStage = nil;
    self.dockStrip = nil;
    self.wirelessCompactMode = NO;

    self.presentingSimulator = NO;
    [[CAPrefs shared] updateValue:@NO forKey:@"deskSimulatorEnabled"];
    [self updateFloatingPillVisibility];
    if (carActive && closingWS) {
        [[CACarPlayManager shared] applyWorkspaceStateFromDeskSimulator:closingWS];
    }
    CALogInfo(@"CARPLAY", @"Dismissed CarAir Desk Simulator (syncedToCar=%d).", carActive);
}

#pragma mark - Hardware Compositor Screenshot Capture

- (void)captureScreenshot {
    @autoreleasepool {
        [self wakeScreenIfNeeded];
        UIImage *img = nil;
        UIImage *(*createScreenImg)(void) = (UIImage *(*)(void))dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
        if (createScreenImg) {
            img = createScreenImg();
        }
        if (!img && self.simulatorWindow) {
            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:self.simulatorWindow.bounds];
            img = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
                [self.simulatorWindow drawViewHierarchyInRect:self.simulatorWindow.bounds afterScreenUpdates:NO];
            }];
        }
        if (img) {
            NSString *outPath = CAJBPath(@"/var/mobile/Library/Logs/CarAir_Screen.png");
            NSData *png = UIImagePNGRepresentation(img);
            BOOL ok = [png writeToFile:outPath atomically:YES];
            CALogInfo(@"CORE", @"Captured screenshot: %@ (ok=%d, size=%lu bytes, %.0fx%.0f)",
                      outPath, ok, (unsigned long)png.length, img.size.width, img.size.height);
        } else {
            CALogError(@"CORE", @"captureScreenshot: failed to obtain UIImage");
        }
    }
}

@end
