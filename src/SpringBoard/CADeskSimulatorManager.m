#import "CADeskSimulatorManager.h"
#import "CAAppLauncher.h"
#import "CAPrefs.h"
#import "CALogger.h"
#include <roothide.h>
#include <notify.h>
#include <dlfcn.h>

// Passthrough window so the tiny floating "CarAir" launch pill never blocks normal iPhone touches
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

@property (nonatomic, strong) CAPassthroughWindow *floatingPillWindow;
@property (nonatomic, strong) UIButton *floatingPillButton;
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
        // Reset deskSimulatorEnabled on fresh SpringBoard boot so user is never trapped in simulator at boot
        if ([CAPrefs shared].deskSimulatorEnabled) {
            [[CAPrefs shared] updateValue:@NO forKey:@"deskSimulatorEnabled"];
        }
    });
}

- (void)registerControlNotifications {
    __weak typeof(self) weakSelf = self;
    int t1 = 0, t2 = 0, t3 = 0, t4 = 0, t5 = 0, t6 = 0, t7 = 0, t8 = 0;

    notify_register_dispatch("com.carair.desk.on", &t1, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf presentSimulator];
    });
    notify_register_dispatch("com.carair.desk.off", &t2, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf dismissSimulator];
    });
    notify_register_dispatch("com.carair.desk.toggle", &t3, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf toggleSimulator];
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
    });
    notify_register_dispatch("com.carair.split.ratio", &t7, dispatch_get_main_queue(), ^(__unused int t) {
        [[CAPrefs shared] reload];
        [weakSelf.deskWorkspace applySplitRatio:[CAPrefs shared].splitRatio animated:YES];
    });
    notify_register_dispatch("com.carair.screenshot", &t8, dispatch_get_main_queue(), ^(__unused int t) {
        [weakSelf captureScreenshot];
    });
}

- (void)handlePrefsChanged {
    [self updateFloatingPillVisibility];
    if (![CAPrefs shared].enabled && self.isPresentingSimulator) {
        [self dismissSimulator];
    }
}

#pragma mark - Floating Quick-Launch Pill on iPhone Screen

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

        UIButton *pill = [UIButton buttonWithType:UIButtonTypeSystem];
        pill.frame = CGRectMake(screenBounds.size.width - 96.0, 118.0, 88.0, 34.0);
        [pill setTitle:@"◫ CarAir" forState:UIControlStateNormal];
        [pill setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        pill.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
        pill.backgroundColor = [UIColor colorWithRed:0.09 green:0.56 blue:0.32 alpha:0.92];
        pill.layer.cornerRadius = 17.0;
        pill.layer.borderWidth = 1.0;
        pill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.3].CGColor;
        [pill addTarget:self action:@selector(presentSimulator) forControlEvents:UIControlEventTouchUpInside];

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
    c.x = MAX(46.0, MIN(sb.size.width - 46.0, c.x));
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

    CGRect portraitBounds = [UIScreen mainScreen].bounds; // 414 x 736 on iPhone 8 Plus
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

    // Landscape 16:9 CarPlay Head-Unit Stage rotated +90 deg onto iPhone 8 Plus display
    UIView *stage = [[UIView alloc] initWithFrame:CGRectMake(0, 0, landW, landH)];
    stage.center = CGPointMake(CGRectGetMidX(portraitBounds), CGRectGetMidY(portraitBounds));
    stage.transform = CGAffineTransformMakeRotation((CGFloat)M_PI_2);
    stage.backgroundColor = [UIColor blackColor];
    stage.clipsToBounds = YES;
    [hostVC.view addSubview:stage];
    self.landscapeStage = stage;

    CGFloat dockW = 58.0;
    CGFloat contentW = landW - dockW;

    // Mount our unified CASplitWorkspaceViewController in the CarPlay content area
    CASplitWorkspaceViewController *workspace = [[CASplitWorkspaceViewController alloc] init];
    workspace.delegate = self;
    workspace.targetDisplayConfiguration = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
    [hostVC addChildViewController:workspace];
    workspace.view.frame = CGRectMake(0, 0, contentW, landH);
    [stage addSubview:workspace.view];
    [workspace didMoveToParentViewController:hostVC];
    self.deskWorkspace = workspace;

    // Build realistic right-hand CarPlay Dock strip (matching reference video!)
    UIView *dock = [[UIView alloc] initWithFrame:CGRectMake(contentW, 0, dockW, landH)];
    dock.backgroundColor = [UIColor colorWithRed:0.11 green:0.12 blue:0.15 alpha:0.98];
    UIView *sep = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1.0, landH)];
    sep.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    [dock addSubview:sep];

    // Clock & signal header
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

    // Quick Dock Icons (YouTube & Google Maps)
    NSArray<NSString *> *quickDockBids = @[
        [CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube",
        [CAPrefs shared].rightBundleID ?: @"com.google.Maps"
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

    // Green Split-Screen Dock Button (just above Home button, matching reference video!)
    UIButton *splitBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    splitBtn.frame = CGRectMake((dockW - 42.0) * 0.5, landH - 148.0, 42.0, 40.0);
    [splitBtn setTitle:@"◫" forState:UIControlStateNormal];
    [splitBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    splitBtn.titleLabel.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
    splitBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.65 blue:0.36 alpha:1.0];
    splitBtn.layer.cornerRadius = 10.0;
    [splitBtn addTarget:self action:@selector(handleDockSplitTapped) forControlEvents:UIControlEventTouchUpInside];
    [dock addSubview:splitBtn];
    self.dockSplitButton = splitBtn;

    // CarPlay Home Grid Button
    UIButton *homeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    homeBtn.frame = CGRectMake((dockW - 42.0) * 0.5, landH - 98.0, 42.0, 40.0);
    [homeBtn setTitle:@"⊞" forState:UIControlStateNormal];
    [homeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    homeBtn.titleLabel.font = [UIFont systemFontOfSize:21.0 weight:UIFontWeightSemibold];
    homeBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    homeBtn.layer.cornerRadius = 10.0;
    [homeBtn addTarget:self action:@selector(handleDockHomeTapped) forControlEvents:UIControlEventTouchUpInside];
    [dock addSubview:homeBtn];

    // Exit Simulator Button (return to normal iPhone)
    UIButton *exitBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    exitBtn.frame = CGRectMake((dockW - 42.0) * 0.5, landH - 48.0, 42.0, 36.0);
    [exitBtn setTitle:@"✕" forState:UIControlStateNormal];
    [exitBtn setTitleColor:[UIColor colorWithRed:1.0 green:0.38 blue:0.35 alpha:1.0] forState:UIControlStateNormal];
    exitBtn.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightBold];
    exitBtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    exitBtn.layer.cornerRadius = 9.0;
    [exitBtn addTarget:self action:@selector(dismissSimulator) forControlEvents:UIControlEventTouchUpInside];
    [dock addSubview:exitBtn];

    [stage addSubview:dock];
    self.dockStrip = dock;

    win.hidden = NO;
    [win makeKeyAndVisible];
    self.simulatorWindow = win;

    // Auto-launch Split-Screen YouTube + Google Maps immediately on opening simulator!
    [workspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID
                                 right:[CAPrefs shared].rightBundleID];

    CALog(@"Presented 16:9 CarAir Desk Simulator (stage=%.0fx%.0f).", landW, landH);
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

- (void)handleDockHomeTapped {
    [self.deskWorkspace showHomeGrid];
}

- (void)splitWorkspaceDidUpdateState:(CASplitWorkspaceViewController *)workspace {
    BOOL isSplit = (workspace.mode == CAWorkspaceModeSplitScreen);
    self.dockSplitButton.backgroundColor = isSplit
        ? [UIColor colorWithRed:0.12 green:0.72 blue:0.38 alpha:1.0]
        : [UIColor colorWithWhite:1.0 alpha:0.16];
}

- (void)dismissSimulator {
    if (!self.isPresentingSimulator) return;
    [self.clockTimer invalidate];
    self.clockTimer = nil;

    [self.deskWorkspace teardownAllHostedScenesAndRestore:YES];
    self.deskWorkspace = nil;

    self.simulatorWindow.hidden = YES;
    self.simulatorWindow.rootViewController = nil;
    self.simulatorWindow = nil;
    self.landscapeStage = nil;
    self.dockStrip = nil;

    self.presentingSimulator = NO;
    [[CAPrefs shared] updateValue:@NO forKey:@"deskSimulatorEnabled"];
    [self updateFloatingPillVisibility];
    CALog(@"Dismissed CarAir Desk Simulator and restored hosted scenes to iPhone.");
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
            NSString *outPath = jbroot(@"/var/mobile/Library/Logs/CarAir_Screen.png");
            NSData *png = UIImagePNGRepresentation(img);
            BOOL ok = [png writeToFile:outPath atomically:YES];
            CALog(@"Captured screenshot: %@ (ok=%d, size=%lu bytes, %.0fx%.0f)",
                  outPath, ok, (unsigned long)png.length, img.size.width, img.size.height);
        } else {
            CALog(@"captureScreenshot: failed to obtain UIImage");
        }
    }
}

@end
