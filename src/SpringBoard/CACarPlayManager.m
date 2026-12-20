#import "CACarPlayManager.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CAWazeBubbleView.h"
#import "CADeskSimulatorManager.h"
#import "CAPrefs.h"
#import "CALogger.h"

static const NSInteger kCADockSplitButtonTag = 0xCA517;

@interface CACarPlayManager ()
@property (nonatomic, weak, readwrite) DBDashboard *activeDashboard;
@property (nonatomic, strong, readwrite) CASplitWorkspaceViewController *carWorkspace;
@property (nonatomic, assign, readwrite, getter=isOverlayVisible) BOOL overlayVisible;
@property (nonatomic, assign, readwrite) BOOL isWirelessSession;
@property (nonatomic, weak) UIButton *activeDockSplitButton;
@property (nonatomic, strong) UILabel *hudLabel;
@property (nonatomic, strong) CAWazeBubbleView *carWazeBubble;

// Wireless CarPlay Wi-Fi Drop Grace & Auto-Resume Snapshot
@property (nonatomic, strong) NSTimer *wirelessGraceTimer;
@property (nonatomic, assign) NSTimeInterval savedSnapshotAt;
@property (nonatomic, assign) BOOL savedOverlayVisible;
@property (nonatomic, assign) CAWorkspaceMode savedMode;
@property (nonatomic, copy) NSString *savedSingleBundleID;
@property (nonatomic, copy) NSString *savedLeftBundleID;
@property (nonatomic, copy) NSString *savedRightBundleID;
@end

@implementation CACarPlayManager

+ (instancetype)shared {
    static CACarPlayManager *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[CACarPlayManager alloc] init];
    });
    return inst;
}

- (void)cancelWirelessGraceTimer {
    if (self.wirelessGraceTimer) {
        [self.wirelessGraceTimer invalidate];
        self.wirelessGraceTimer = nil;
    }
}

- (void)snapshotActiveSessionForWirelessResume {
    if (!self.carWorkspace) return;
    self.savedSnapshotAt = [[NSDate date] timeIntervalSince1970];
    self.savedOverlayVisible = self.overlayVisible;
    self.savedMode = self.carWorkspace.mode;
    self.savedSingleBundleID = self.carWorkspace.activeSingleBundleID;
    self.savedLeftBundleID = self.carWorkspace.leftBundleID;
    self.savedRightBundleID = self.carWorkspace.rightBundleID;
}

- (void)attachToDashboard:(DBDashboard *)dashboard {
    if (!dashboard || ![CAPrefs shared].enabled) return;
    [self cancelWirelessGraceTimer];
    self.activeDashboard = dashboard;

    DBEnvironmentConfiguration *env = [dashboard respondsToSelector:@selector(environmentConfiguration)]
        ? [dashboard environmentConfiguration] : nil;
    BOOL wireless = (env && [env respondsToSelector:@selector(isConnectedWirelessly)])
        ? [env isConnectedWirelessly] : NO;
    BOOL rhd = (env && [env respondsToSelector:@selector(isRightHandDrive)])
        ? [env isRightHandDrive] : NO;
    NSUInteger sbEdge = (env && [env respondsToSelector:@selector(currentStatusBarEdge)])
        ? [env currentStatusBarEdge] : 0;
    NSUInteger affordances = (env && [env respondsToSelector:@selector(interactionAffordances)])
        ? [env interactionAffordances] : 0;
    NSString *vehID = (env && [env respondsToSelector:@selector(vehicleID)])
        ? [env vehicleID] : @"unknown";
    CGRect viewArea = (env && [env respondsToSelector:@selector(currentViewAreaFrame)])
        ? [env currentViewAreaFrame] : CGRectZero;
    CGRect safeArea = (env && [env respondsToSelector:@selector(currentSafeViewAreaFrame)])
        ? [env currentSafeViewAreaFrame] : CGRectZero;

    self.isWirelessSession = wireless;

    DBDashboardRootViewController *rootVC = [dashboard respondsToSelector:@selector(rootViewController)]
        ? [dashboard rootViewController] : nil;
    UIScreen *carScreen = [dashboard respondsToSelector:@selector(screen)] ? [dashboard screen] : nil;
    if (!carScreen && env && [env respondsToSelector:@selector(screen)]) {
        carScreen = [env screen];
    }
    UIEdgeInsets sbInsets = [dashboard respondsToSelector:@selector(statusBarInsets)]
        ? [dashboard statusBarInsets] : UIEdgeInsetsZero;

    CALogInfo(@"CARPLAY", @"Dashboard attached [%@]: rootVC=%@ screen=%@ scale=%.2f viewArea=%@ safeArea=%@ insets=%@ edge=%lu rhd=%d affordances=0x%lx vehicle=%@",
              wireless ? @"WIRELESS AirPlay2" : @"USB WIRED",
              rootVC ? NSStringFromClass([rootVC class]) : @"nil",
              carScreen ? NSStringFromCGRect(carScreen.bounds) : @"nil",
              carScreen ? carScreen.scale : 0.0,
              NSStringFromCGRect(viewArea),
              NSStringFromCGRect(safeArea),
              NSStringFromUIEdgeInsets(sbInsets),
              (unsigned long)sbEdge,
              rhd,
              (unsigned long)affordances,
              vehID ?: @"nil");

    if (!rootVC || !rootVC.view) {
        CALogWarn(@"CARPLAY", @"attachToDashboard called before rootVC.view was ready — will complete on layout.");
        return;
    }

    // CRITICAL FOR WIRELESS & WIRED CARPLAY:
    // Always keep hosted app scenes bound to iPhone mainConfiguration (UIUserInterfaceIdiomPhone) so UIKit never flips
    // phone apps (YouTube, Waze Mod) into UIUserInterfaceIdiomCarPlay, while UIScenePresentationManager hardware-composites
    // their IOSurface GPU layers directly onto the Wireless CarPlay AirPlay 2 stream!
    FBSDisplayConfiguration *phoneDispCfg = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];

    BOOL isNewWorkspace = (self.carWorkspace == nil);
    if (!self.carWorkspace) {
        CASplitWorkspaceViewController *ws = [[CASplitWorkspaceViewController alloc] init];
        ws.delegate = self;
        self.carWorkspace = ws;
    }
    self.carWorkspace.targetDisplayConfiguration = phoneDispCfg;

    if (self.carWorkspace.parentViewController != rootVC) {
        [self.carWorkspace willMoveToParentViewController:nil];
        [self.carWorkspace.view removeFromSuperview];
        [self.carWorkspace removeFromParentViewController];

        [rootVC addChildViewController:self.carWorkspace];
        [rootVC.view addSubview:self.carWorkspace.view];
        [self.carWorkspace didMoveToParentViewController:rootVC];
    }

    if (!self.carWazeBubble) {
        CAWazeBubbleView *bubble = [[CAWazeBubbleView alloc] initWithFrame:CGRectMake(0, 0, 132, 48)];
        __weak typeof(self) weakSelf = self;
        bubble.onSingleTap = ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.carWorkspace) return;
            if (!strongSelf.isOverlayVisible) {
                strongSelf.overlayVisible = YES;
                strongSelf.carWorkspace.view.hidden = NO;
                [strongSelf layoutCarWorkspaceForDashboard:strongSelf.activeDashboard];
            }
            [strongSelf.carWorkspace focusOrSplitWithWazeApp];
            [strongSelf updateDockButtonAppearance];
        };
        self.carWazeBubble = bubble;
    }
    if (self.carWazeBubble.superview != rootVC.view) {
        [self.carWazeBubble removeFromSuperview];
        [rootVC.view addSubview:self.carWazeBubble];
    }

    // Auto-resume previous Split-Screen / Single-App state if Wireless CarPlay reconnected after a transient Wi-Fi drop!
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (isNewWorkspace && [CAPrefs shared].wirelessAutoResume &&
        self.savedOverlayVisible && (now - self.savedSnapshotAt) <= 90.0) {
        self.overlayVisible = YES;
        self.carWorkspace.view.hidden = NO;
        [self layoutCarWorkspaceForDashboard:dashboard];
        if (self.savedMode == CAWorkspaceModeSplitScreen) {
            CALogInfo(@"CARPLAY", @"[WIRELESS RESUME] Restoring Split-Screen %@ + %@ after wireless reconnect!",
                      self.savedLeftBundleID, self.savedRightBundleID);
            [self.carWorkspace openSplitScreenWithLeft:self.savedLeftBundleID right:self.savedRightBundleID];
        } else if (self.savedMode == CAWorkspaceModeSingleApp && self.savedSingleBundleID.length) {
            CALogInfo(@"CARPLAY", @"[WIRELESS RESUME] Restoring single app %@ after wireless reconnect!", self.savedSingleBundleID);
            [self.carWorkspace openSingleApp:self.savedSingleBundleID];
        }
    }

    self.carWorkspace.view.hidden = !self.overlayVisible;
    [self layoutCarWorkspaceForDashboard:dashboard];

    if ([dashboard respondsToSelector:@selector(statusBarViewController)] && [dashboard statusBarViewController]) {
        [self attachDockSplitButtonToStatusBarVC:[dashboard statusBarViewController]];
    }

    [[CAIPCBridge shared] setGPSFallbackActive:YES];
    if ([CAPrefs shared].wazeBubbleEnabled && [CAPrefs shared].wazeKeepAliveBackground) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.activeDashboard != nil) {
                [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:YES forBundleID:@"com.waze.iphone"];
            }
        });
    }
}

- (void)layoutCarWorkspaceForDashboard:(DBDashboard *)dashboard {
    DBDashboard *dash = dashboard ?: self.activeDashboard;
    if (!dash) return;
    if (!self.carWorkspace || !self.carWorkspace.view.superview) {
        // Retry attach if rootViewController just finished loading asynchronously on Wireless CarPlay
        DBDashboardRootViewController *rvc = [dash respondsToSelector:@selector(rootViewController)] ? [dash rootViewController] : nil;
        if (rvc && rvc.isViewLoaded && rvc.view) {
            [self attachToDashboard:dash];
        }
        return;
    }

    CGRect totalBounds = self.carWorkspace.view.superview.bounds;
    UIEdgeInsets insets = [dash respondsToSelector:@selector(statusBarInsets)]
        ? [dash statusBarInsets] : UIEdgeInsetsZero;

    if (UIEdgeInsetsEqualToEdgeInsets(insets, UIEdgeInsetsZero) &&
        [dash respondsToSelector:@selector(statusBarViewController)]) {
        DBRootStatusBarViewController *sbVC = [dash statusBarViewController];
        if (sbVC && sbVC.isViewLoaded && sbVC.view.window) {
            CGRect sbFrame = sbVC.view.frame;
            if (sbFrame.size.width > 0 && sbFrame.size.width < totalBounds.size.width * 0.25) {
                if (sbFrame.origin.x <= 2.0) {
                    insets.left = sbFrame.size.width;
                } else {
                    insets.right = sbFrame.size.width;
                }
            } else if (sbFrame.size.height > 0 && sbFrame.size.height < totalBounds.size.height * 0.25) {
                if (sbFrame.origin.y <= 2.0) {
                    insets.top = sbFrame.size.height;
                } else {
                    insets.bottom = sbFrame.size.height;
                }
            }
        }
    }

    // Fallback #2: check DBEnvironmentConfiguration.currentViewAreaSafeAreaInsets for wireless dongles with custom overscan
    if (UIEdgeInsetsEqualToEdgeInsets(insets, UIEdgeInsetsZero) &&
        [dash respondsToSelector:@selector(environmentConfiguration)]) {
        DBEnvironmentConfiguration *env = [dash environmentConfiguration];
        if (env && [env respondsToSelector:@selector(currentViewAreaSafeAreaInsets)]) {
            UIEdgeInsets envInsets = [env currentViewAreaSafeAreaInsets];
            if (!UIEdgeInsetsEqualToEdgeInsets(envInsets, UIEdgeInsetsZero)) {
                insets = envInsets;
            }
        }
    }

    CGRect contentFrame = UIEdgeInsetsInsetRect(totalBounds, insets);
    if (contentFrame.size.width > 50 && contentFrame.size.height > 50) {
        self.carWorkspace.view.frame = contentFrame;
        [self.carWorkspace.view.superview bringSubviewToFront:self.carWorkspace.view];
    }

    if (self.carWazeBubble && self.carWazeBubble.superview) {
        BOOL dockRight = (insets.right > insets.left);
        if (insets.right == 0 && insets.left == 0 && [dash respondsToSelector:@selector(environmentConfiguration)]) {
            DBEnvironmentConfiguration *env = [dash environmentConfiguration];
            if (env && [env respondsToSelector:@selector(isRightHandDrive)]) {
                dockRight = [env isRightHandDrive];
            }
        }
        self.carWazeBubble.dockOnRightEdge = dockRight;
        [self.carWazeBubble refreshAppearanceAndPositionInSuperviewAnimated:NO];
        [self.carWazeBubble.superview bringSubviewToFront:self.carWazeBubble];
    }

    [self updateCarDiagnosticHUDInBounds:contentFrame];
}

- (void)updateCarDiagnosticHUDInBounds:(CGRect)bounds {
    if (![CAPrefs shared].showDiagnosticHUD) {
        self.hudLabel.hidden = YES;
        return;
    }
    if (!self.hudLabel && self.carWorkspace.view) {
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, 300, 18)];
        lbl.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.65];
        lbl.textColor = [UIColor colorWithRed:0.35 green:1.0 blue:0.55 alpha:1.0];
        lbl.font = [UIFont monospacedDigitSystemFontOfSize:10.0 weight:UIFontWeightSemibold];
        lbl.layer.cornerRadius = 5.0;
        lbl.clipsToBounds = YES;
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.userInteractionEnabled = NO;
        [self.carWorkspace.view addSubview:lbl];
        self.hudLabel = lbl;
    }
    self.hudLabel.hidden = NO;
    self.hudLabel.text = [NSString stringWithFormat:@" CarAir v1.2 %@ %.0fx%.0f | Scale %.0f%% ",
                          self.isWirelessSession ? @"WIFI" : @"USB",
                          bounds.size.width, bounds.size.height, [CAPrefs shared].contentScale * 100.0];
    [self.carWorkspace.view bringSubviewToFront:self.hudLabel];
}

#pragma mark - CarPlay Dock Split-Screen Button

- (void)attachDockSplitButtonToStatusBarVC:(DBRootStatusBarViewController *)statusBarVC {
    if (!statusBarVC || !statusBarVC.isViewLoaded || ![CAPrefs shared].enabled) return;

    UIButton *existing = (UIButton *)[statusBarVC.view viewWithTag:kCADockSplitButtonTag];
    if (!existing) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = kCADockSplitButtonTag;
        [btn setTitle:@"◫" forState:UIControlStateNormal];
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBold];
        btn.backgroundColor = [UIColor colorWithRed:0.12 green:0.65 blue:0.36 alpha:0.95];
        btn.layer.cornerRadius = 9.0;
        [btn addTarget:self action:@selector(handleCarDockSplitButtonTapped) forControlEvents:UIControlEventTouchUpInside];
        [statusBarVC.view addSubview:btn];
        existing = btn;
        CALogInfo(@"CARPLAY", @"Injected Split-Screen button into DBRootStatusBarViewController (%@)",
                  NSStringFromCGRect(statusBarVC.view.bounds));
    }
    self.activeDockSplitButton = existing;
    [self layoutDockSplitButtonInStatusBarVC:statusBarVC];
}

- (void)layoutDockSplitButtonInStatusBarVC:(DBRootStatusBarViewController *)statusBarVC {
    if (!statusBarVC || !statusBarVC.isViewLoaded) return;
    UIButton *btn = (UIButton *)[statusBarVC.view viewWithTag:kCADockSplitButtonTag];
    if (!btn) return;

    CGRect sbBounds = statusBarVC.view.bounds;
    if (sbBounds.size.width < 20 || sbBounds.size.height < 20) return;

    UIView *homeBtn = [statusBarVC respondsToSelector:@selector(homeButton)] ? [statusBarVC homeButton] : nil;
    BOOL isVertical = (sbBounds.size.height >= sbBounds.size.width);

    if (isVertical) {
        CGFloat side = MIN(sbBounds.size.width - 10.0, 38.0);
        CGFloat x = floor((sbBounds.size.width - side) * 0.5);
        CGFloat y = sbBounds.size.height - side - 52.0;
        if (homeBtn && homeBtn.superview) {
            CGRect hf = [homeBtn.superview convertRect:homeBtn.frame toView:statusBarVC.view];
            if (hf.origin.y > side + 12.0) {
                y = hf.origin.y - side - 6.0;
            }
        }
        btn.frame = CGRectMake(x, y, side, side);
    } else {
        CGFloat side = MIN(sbBounds.size.height - 8.0, 36.0);
        CGFloat y = floor((sbBounds.size.height - side) * 0.5);
        CGFloat x = sbBounds.size.width - side - 54.0;
        if (homeBtn && homeBtn.superview) {
            CGRect hf = [homeBtn.superview convertRect:homeBtn.frame toView:statusBarVC.view];
            if (hf.origin.x > side + 12.0) {
                x = hf.origin.x - side - 8.0;
            }
        }
        btn.frame = CGRectMake(x, y, side, side);
    }
    [statusBarVC.view bringSubviewToFront:btn];
}

#pragma mark - Actions on Real CarPlay

- (void)openBridgedAppOnCarPlay:(NSString *)bundleID dashboard:(DBDashboard *)dashboard {
    if (!bundleID.length) return;
    if (dashboard && dashboard != self.activeDashboard) {
        [self attachToDashboard:dashboard];
    }
    if (!self.carWorkspace) return;

    self.overlayVisible = YES;
    self.carWorkspace.view.hidden = NO;
    [self layoutCarWorkspaceForDashboard:self.activeDashboard];

    if (self.carWorkspace.mode == CAWorkspaceModeSplitScreen) {
        [self.carWorkspace openSplitScreenWithLeft:bundleID right:self.carWorkspace.rightBundleID];
    } else {
        [self.carWorkspace openSingleApp:bundleID];
    }
    [self snapshotActiveSessionForWirelessResume];
    if (self.carWazeBubble) [self.carWazeBubble.superview bringSubviewToFront:self.carWazeBubble];
    [self updateDockButtonAppearance];
}

- (void)handleCarDockSplitButtonTapped {
    if (!self.carWorkspace && self.activeDashboard) {
        [self attachToDashboard:self.activeDashboard];
    }
    if (!self.carWorkspace) return;

    if (!self.overlayVisible) {
        self.overlayVisible = YES;
        self.carWorkspace.view.hidden = NO;
        [self layoutCarWorkspaceForDashboard:self.activeDashboard];
        [self.carWorkspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID
                                             right:[CAPrefs shared].rightBundleID];
    } else if (self.carWorkspace.mode == CAWorkspaceModeSplitScreen) {
        if (self.carWorkspace.leftBundleID.length) {
            [self.carWorkspace openSingleApp:self.carWorkspace.leftBundleID];
        } else {
            [self hideCarOverlayToNativeHome];
        }
    } else {
        [self.carWorkspace toggleSplitScreen];
    }
    [self snapshotActiveSessionForWirelessResume];
    if (self.carWazeBubble) [self.carWazeBubble.superview bringSubviewToFront:self.carWazeBubble];
    [self updateDockButtonAppearance];
}

- (void)hideCarOverlayToNativeHome {
    if (!self.overlayVisible) return;
    self.overlayVisible = NO;
    self.carWorkspace.view.hidden = YES;
    [self snapshotActiveSessionForWirelessResume];
    if (self.carWazeBubble) [self.carWazeBubble.superview bringSubviewToFront:self.carWazeBubble];
    [self updateDockButtonAppearance];
    CALogInfo(@"CARPLAY", @"Minimized CarAir overlay to native CarPlay Home (Waze Floating Bubble stays visible).");
}

- (void)splitWorkspaceDidUpdateState:(__unused CASplitWorkspaceViewController *)workspace {
    [self snapshotActiveSessionForWirelessResume];
    [self updateDockButtonAppearance];
}

- (void)updateDockButtonAppearance {
    if (!self.activeDockSplitButton) return;
    BOOL splitActive = self.overlayVisible && (self.carWorkspace.mode == CAWorkspaceModeSplitScreen);
    self.activeDockSplitButton.backgroundColor = splitActive
        ? [UIColor colorWithRed:0.12 green:0.74 blue:0.38 alpha:1.0]
        : [UIColor colorWithWhite:1.0 alpha:0.20];
}

#pragma mark - Wireless CarPlay Transient Drop Grace & Clean Teardown

- (void)handleScreenUnavailableForDashboard:(DBDashboard *)dashboard {
    if (dashboard && self.activeDashboard && dashboard != self.activeDashboard) return;
    [self snapshotActiveSessionForWirelessResume];

    if ([CAPrefs shared].wirelessAutoResume) {
        [self cancelWirelessGraceTimer];
        CALogWarn(@"CARPLAY", @"CarPlay screen temporarily unavailable (wireless=%d) — holding scenes alive for 60s reconnect grace window...",
                  self.isWirelessSession);
        self.wirelessGraceTimer = [NSTimer scheduledTimerWithTimeInterval:60.0
                                                                   target:self
                                                                 selector:@selector(handleWirelessGraceExpired)
                                                                 userInfo:nil
                                                                  repeats:NO];
        return;
    }
    [self detachFromDashboard:dashboard];
}

- (void)handleWirelessGraceExpired {
    self.wirelessGraceTimer = nil;
    CALogInfo(@"CARPLAY", @"60s Wireless CarPlay reconnect grace expired — cleaning up CarPlay session and restoring scenes to iPhone.");
    [self detachFromDashboard:self.activeDashboard];
}

- (void)detachFromDashboard:(DBDashboard *)dashboard {
    if (dashboard && self.activeDashboard && dashboard != self.activeDashboard) {
        return;
    }
    [self cancelWirelessGraceTimer];
    [self snapshotActiveSessionForWirelessResume];

    CALogInfo(@"CARPLAY", @"Detaching CarAir from disconnected CarPlay session (wireless=%d) and restoring scenes.",
              self.isWirelessSession);
    self.overlayVisible = NO;
    if (![CADeskSimulatorManager shared].isPresentingSimulator) {
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:@"com.waze.iphone"];
        [[CAIPCBridge shared] setGPSFallbackActive:NO];
    }
    if (self.carWazeBubble) {
        [self.carWazeBubble removeFromSuperview];
        self.carWazeBubble = nil;
    }
    if (self.carWorkspace) {
        [self.carWorkspace teardownAllHostedScenesAndRestore:YES];
        [self.carWorkspace willMoveToParentViewController:nil];
        [self.carWorkspace.view removeFromSuperview];
        [self.carWorkspace removeFromParentViewController];
        self.carWorkspace = nil;
    }
    self.hudLabel = nil;
    self.activeDockSplitButton = nil;
    self.activeDashboard = nil;
    self.isWirelessSession = NO;
}

@end
