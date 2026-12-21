#import "CACarPlayManager.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CAWazeBubbleView.h"
#import "CADeskSimulatorManager.h"
#import "CAPrefs.h"
#import "CALogger.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <unistd.h>

@interface CACarPlayRootHostVC : UIViewController
@end

@implementation CACarPlayRootHostVC
- (BOOL)_canShowWhileLocked {
    return YES;
}
@end

static BOOL CARootWindowCanShowWhileLocked(__unused id self, __unused SEL _cmd) {
    return YES;
}

static Class CAEnsureCarPlayRootSceneWindowClass(void) {
    static Class sWinCls = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class base = NSClassFromString(@"UIRootSceneWindow") ?: [UIWindow class];
        Class sub = objc_allocateClassPair(base, "CACarPlayRootSceneWindow", 0);
        if (sub) {
            class_addMethod(sub, @selector(_canShowWhileLocked), (IMP)CARootWindowCanShowWhileLocked, "B@:");
            objc_registerClassPair(sub);
            sWinCls = sub;
        } else {
            sWinCls = NSClassFromString(@"CACarPlayRootSceneWindow") ?: base;
        }
    });
    return sWinCls;
}

@interface CACarPlayManager ()
@property (nonatomic, strong, readwrite) CASplitWorkspaceViewController *carWorkspace;
@property (nonatomic, assign, readwrite, getter=isOverlayVisible) BOOL overlayVisible;
@property (nonatomic, assign, readwrite) BOOL isConnectedToExternalCarPlay;
@property (nonatomic, assign, readwrite) BOOL isWirelessSession;
@property (nonatomic, assign, readwrite) BOOL isDockOnRight;
@property (nonatomic, assign, readwrite) CGRect currentContentFrame;
@property (nonatomic, assign, readwrite) CGSize currentFullScreenSize;
@property (nonatomic, copy) NSString *currentScreenID;

// Real External CarPlay Display Windows (mounted directly on external CADisplay inside SpringBoard!)
@property (nonatomic, strong) FBSDisplayConfiguration *externalCarDisplayConfig;
@property (nonatomic, copy) NSString *mountedCarDisplayKey;
@property (nonatomic, strong) UIWindow *carWorkspaceWindow;
@property (nonatomic, strong) UIWindow *carBubbleWindow;
@property (nonatomic, strong) CAWazeBubbleView *carWazeBubble;
@property (nonatomic, strong) UILabel *hudLabel;

// Off-screen holder window placed at (-3000, -3000) outside the iPhone's [0..414, 0..736] display bounds
// so _UIScenePresentationView keeps GPU IOSurface hosting=YES for USB PC Head-Unit streaming while 0 pixels touch the iPhone screen!
@property (nonatomic, strong) UIWindow *offscreenHeadUnitWindow;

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

- (instancetype)init {
    self = [super init];
    if (self) {
        _currentContentFrame = CGRectMake(58, 0, 742, 480);
        _currentFullScreenSize = CGSizeMake(800, 480);
    }
    return self;
}

- (void)start {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW);
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleCarPlayConnectionNotification:)
                                                     name:@"CarPlayIsConnectedDidChange"
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handlePrefsChanged)
                                                     name:kCAPrefsChangedNotification
                                                   object:nil];
        // Query CarPlay.app on SpringBoard startup in case CarPlay was already connected across an sbreload!
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self sendUDPToCarPlayApp:@"SB_QUERY_ATTACH"];
        });
    });
}

- (void)sendUDPToCarPlayApp:(NSString *)packet {
    if (!packet.length) return;
    static int sFD = -1;
    static struct sockaddr_in sAddr;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sFD = socket(AF_INET, SOCK_DGRAM, 0);
        if (sFD >= 0) {
            int one = 1;
            ioctl(sFD, FIONBIO, &one);
            setsockopt(sFD, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
            memset(&sAddr, 0, sizeof(sAddr));
            sAddr.sin_family = AF_INET;
            sAddr.sin_port = htons(49723);
            sAddr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        }
    });
    if (sFD < 0) return;
    NSData *d = [packet dataUsingEncoding:NSUTF8StringEncoding];
    sendto(sFD, d.bytes, d.length, MSG_DONTWAIT, (const struct sockaddr *)&sAddr, sizeof(sAddr));
}

- (void)broadcastStateToCarPlayApp {
    BOOL isSplit = self.overlayVisible && self.carWorkspace && (self.carWorkspace.mode == CAWorkspaceModeSplitScreen);
    NSString *pkt = [NSString stringWithFormat:@"SB_STATE|visible=%d|split=%d|mode=%ld",
                     self.overlayVisible ? 1 : 0,
                     isSplit ? 1 : 0,
                     (long)(self.carWorkspace ? self.carWorkspace.mode : 0)];
    [self sendUDPToCarPlayApp:pkt];
}

- (void)handlePrefsChanged {
    if (self.carWazeBubble) {
        [self.carWazeBubble refreshAppearanceAndPositionInSuperviewAnimated:YES];
    }
    [self updateDiagnosticHUD];
    if (![CAPrefs shared].enabled) {
        [self handleCarPlayDetach];
    }
}

- (void)handleCarPlayConnectionNotification:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    NSNumber *connected = info[@"CarPlayIsConnectedDidChange_IsConnected"];
    CALogInfo(@"CARPLAY", @"SpringBoard received CarPlayIsConnectedDidChange: isConnected=%@", connected);
    if (connected != nil && !connected.boolValue) {
        if (![self.currentScreenID isEqualToString:@"HEADUNIT_USB_SIM"]) {
            [self handleCarPlayDetach];
        }
    } else {
        [self sendUDPToCarPlayApp:@"SB_QUERY_ATTACH"];
    }
}

#pragma mark - Resolve Real External CarPlay FBSDisplayConfiguration Inside SpringBoard (Verified iOS 16)

- (FBSDisplayConfiguration *)resolveExternalCarPlayDisplayConfigurationWithHint:(NSString *)hintScreenID
                                                                    resolvedKey:(NSString **)outKey {
    if ([hintScreenID isEqualToString:@"HEADUNIT_USB_SIM"]) {
        return nil;
    }

    NSString *targetUID = hintScreenID.length ? hintScreenID : nil;
    Class avExtCls = NSClassFromString(@"AVExternalDevice");
    if (!targetUID.length && avExtCls && [avExtCls respondsToSelector:@selector(currentCarPlayExternalDevice)]) {
        AVExternalDevice *ext = [avExtCls currentCarPlayExternalDevice];
        if (ext && [ext respondsToSelector:@selector(screenIDs)]) {
            targetUID = [[ext screenIDs] firstObject];
        }
    }

    // Tier 1: Authoritative FBDisplayManager connectedIdentities where [identity isCarDisplay] == YES
    // (returns stable canonical FBSDisplayConfiguration & FBSDisplayIdentity so UIRootSceneWindow never thrashes!)
    FBDisplayManager *fbm = [NSClassFromString(@"FBDisplayManager") sharedInstance];
    if (fbm && [fbm respondsToSelector:@selector(connectedIdentities)] &&
        [fbm respondsToSelector:@selector(configurationForIdentity:)]) {
        FBSDisplayConfiguration *fallbackCarCfg = nil;
        for (FBSDisplayIdentity *ident in [fbm connectedIdentities]) {
            if ([ident respondsToSelector:@selector(isCarDisplay)] && [ident isCarDisplay]) {
                FBSDisplayConfiguration *cfg = [fbm configurationForIdentity:ident];
                if (!cfg) continue;
                NSString *hw = [cfg respondsToSelector:@selector(hardwareIdentifier)] ? [cfg hardwareIdentifier] : nil;
                if (targetUID.length && hw.length && [hw isEqualToString:targetUID]) {
                    if (outKey) *outKey = hw;
                    return cfg;
                }
                if (!fallbackCarCfg) fallbackCarCfg = cfg;
            }
        }
        if (fallbackCarCfg) {
            NSString *hw = [fallbackCarCfg respondsToSelector:@selector(hardwareIdentifier)] ? [fallbackCarCfg hardwareIdentifier] : nil;
            if (outKey) *outKey = hw.length ? hw : (targetUID ?: @"carDisplay");
            return fallbackCarCfg;
        }
    }

    // Tier 2: CarBridge CBSpringBoard16 method — [CADisplay displays] matching targetUID
    Class caDispCls = NSClassFromString(@"CADisplay");
    Class fbsCfgCls = NSClassFromString(@"FBSDisplayConfiguration");
    CADisplay *mainCAD = (caDispCls && [caDispCls respondsToSelector:@selector(mainDisplay)]) ? [caDispCls mainDisplay] : nil;

    if (caDispCls && fbsCfgCls && [caDispCls respondsToSelector:@selector(displays)] &&
        [fbsCfgCls instancesRespondToSelector:@selector(initWithCADisplay:isMainDisplay:)]) {
        NSArray<CADisplay *> *allDisplays = [caDispCls displays];
        if (targetUID.length) {
            for (CADisplay *cad in allDisplays) {
                if ([cad respondsToSelector:@selector(uniqueId)] && [[cad uniqueId] isEqualToString:targetUID]) {
                    if (self.externalCarDisplayConfig && [self.mountedCarDisplayKey isEqualToString:targetUID]) {
                        if (outKey) *outKey = targetUID;
                        return self.externalCarDisplayConfig;
                    }
                    FBSDisplayConfiguration *cfg = [[fbsCfgCls alloc] initWithCADisplay:cad isMainDisplay:NO];
                    if (cfg) {
                        if (outKey) *outKey = targetUID;
                        return cfg;
                    }
                }
            }
        }
        // Tier 3: Any external non-main CADisplay when CarPlay.app explicitly sent CP_ATTACH
        for (CADisplay *cad in allDisplays) {
            if (mainCAD && cad.displayId == mainCAD.displayId) continue;
            if (cad.bounds.size.width >= 400 && cad.bounds.size.height >= 240) {
                NSString *k = ([cad respondsToSelector:@selector(uniqueId)] && [cad uniqueId].length)
                    ? [cad uniqueId] : [NSString stringWithFormat:@"cad-%u", cad.displayId];
                if (self.externalCarDisplayConfig && [self.mountedCarDisplayKey isEqualToString:k]) {
                    if (outKey) *outKey = k;
                    return self.externalCarDisplayConfig;
                }
                FBSDisplayConfiguration *cfg = [[fbsCfgCls alloc] initWithCADisplay:cad isMainDisplay:NO];
                if (cfg) {
                    if (outKey) *outKey = k;
                    return cfg;
                }
            }
        }
    }
    return nil;
}

#pragma mark - Mount Workspace & Floating Waze Bubble onto Real CarPlay External Display (or Off-Screen USB Head-Unit)

- (void)ensureWorkspaceAndMountingWithContentFrame:(CGRect)contentFrame
                                    fullScreenSize:(CGSize)fullSize
                                         dockRight:(BOOL)dockRight
                                          wireless:(BOOL)wireless
                                          screenID:(NSString *)screenID {
    if (![CAPrefs shared].enabled) return;
    [self cancelWirelessGraceTimer];

    if (fullSize.width < 200 || fullSize.height < 180) {
        fullSize = CGSizeMake(800, 480);
    }
    if (contentFrame.size.width < 150 || contentFrame.size.height < 150) {
        contentFrame = dockRight
            ? CGRectMake(0, 0, fullSize.width - 58.0, fullSize.height)
            : CGRectMake(58.0, 0, fullSize.width - 58.0, fullSize.height);
    }

    self.currentContentFrame = contentFrame;
    self.currentFullScreenSize = fullSize;
    self.isDockOnRight = dockRight;
    self.isWirelessSession = wireless;
    self.currentScreenID = screenID ?: @"";

    FBSDisplayConfiguration *phoneDispCfg = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
    BOOL isNewWorkspace = (self.carWorkspace == nil);
    if (!self.carWorkspace) {
        CASplitWorkspaceViewController *ws = [[CASplitWorkspaceViewController alloc] init];
        ws.delegate = self;
        ws.targetDisplayConfiguration = phoneDispCfg;
        self.carWorkspace = ws;
    } else {
        self.carWorkspace.targetDisplayConfiguration = phoneDispCfg;
    }

    NSString *resolvedKey = nil;
    FBSDisplayConfiguration *carDispCfg = [self resolveExternalCarPlayDisplayConfigurationWithHint:screenID
                                                                                       resolvedKey:&resolvedKey];
    if (carDispCfg) {
        self.isConnectedToExternalCarPlay = YES;
        CGRect dispBounds = carDispCfg.bounds;
        if (dispBounds.size.width > 200 && dispBounds.size.height > 180) {
            fullSize = dispBounds.size;
            self.currentFullScreenSize = fullSize;
        }
        if (!resolvedKey.length) resolvedKey = screenID.length ? screenID : @"carDisplay";

        // Compute visible CarPlay ViewArea (supports VinFast VF8 partial split-card mode {{194.7, 21.3}, {436.7, 322.0}}
        // as well as fullscreen mode {{0, 0}, {640, 360}}) so Floating Waze Bubble is never clipped off-card!
        CGFloat dockEst = (contentFrame.size.height < 400.0) ? 45.0 : 58.0;
        CGRect visRect = contentFrame;
        if (dockRight) {
            visRect.size.width = MIN(fullSize.width - visRect.origin.x, visRect.size.width + dockEst);
        } else {
            CGFloat dx = MIN(visRect.origin.x, dockEst);
            visRect.origin.x -= dx;
            visRect.size.width += dx;
        }

        BOOL needRecreateWindows = (!self.carWorkspaceWindow ||
                                    !self.mountedCarDisplayKey.length ||
                                    ![self.mountedCarDisplayKey isEqualToString:resolvedKey]);
        self.externalCarDisplayConfig = carDispCfg;
        self.mountedCarDisplayKey = resolvedKey;

        if (needRecreateWindows) {
            [self teardownCarDisplayWindowsOnly];
            Class rootWinCls = CAEnsureCarPlayRootSceneWindowClass();

            // 1. Workspace UIRootSceneWindow — strictly sized to contentFrame (EXCLUDING 58pt CarPlay Dock!)
            // so backboardd ALWAYS delivers Dock touches directly to com.apple.CarPlayApp!
            UIWindow *wsWin = [(UIRootSceneWindow *)[rootWinCls alloc] initWithDisplayConfiguration:carDispCfg];
            wsWin.backgroundColor = [UIColor clearColor];
            wsWin.windowLevel = UIWindowLevelNormal + 25.0;
            wsWin.layer.masksToBounds = YES;
            CACarPlayRootHostVC *wsHostVC = [[CACarPlayRootHostVC alloc] init];
            wsHostVC.view.backgroundColor = [UIColor clearColor];
            wsWin.rootViewController = wsHostVC;

            [self.carWorkspace willMoveToParentViewController:nil];
            [self.carWorkspace.view removeFromSuperview];
            [self.carWorkspace removeFromParentViewController];

            [wsHostVC addChildViewController:self.carWorkspace];
            self.carWorkspace.view.frame = CGRectMake(0, 0, contentFrame.size.width, contentFrame.size.height);
            self.carWorkspace.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [wsHostVC.view addSubview:self.carWorkspace.view];
            [self.carWorkspace didMoveToParentViewController:wsHostVC];

            wsWin.frame = contentFrame;
            wsWin.hidden = !self.overlayVisible;
            self.carWorkspaceWindow = wsWin;

            // 2. Tight Floating Waze Bubble UIRootSceneWindow — sized ONLY to the pill rect (e.g. 140x56pt)
            // so touches outside the pill pass straight through backboardd to CarPlay.app or carWorkspaceWindow!
            UIWindow *bubWin = [(UIRootSceneWindow *)[rootWinCls alloc] initWithDisplayConfiguration:carDispCfg];
            bubWin.backgroundColor = [UIColor clearColor];
            bubWin.windowLevel = UIWindowLevelNormal + 65.0;
            CACarPlayRootHostVC *bubHostVC = [[CACarPlayRootHostVC alloc] init];
            bubHostVC.view.backgroundColor = [UIColor clearColor];
            bubWin.rootViewController = bubHostVC;

            CAWazeBubbleView *bubble = [[CAWazeBubbleView alloc] initWithFrame:CGRectMake(0, 0, 132, 48)];
            bubble.dockOnRightEdge = dockRight;
            bubble.hostTightWindow = bubWin;
            bubble.externalScreenSize = fullSize;
            bubble.externalVisibleRect = visRect;
            __weak typeof(self) weakSelf = self;
            bubble.onSingleTap = ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || !strongSelf.carWorkspace) return;
                if (!strongSelf.overlayVisible) {
                    strongSelf.overlayVisible = YES;
                    strongSelf.carWorkspaceWindow.hidden = NO;
                }
                [strongSelf.carWorkspace focusOrSplitWithWazeApp];
                [strongSelf snapshotActiveSessionForWirelessResume];
                [strongSelf broadcastStateToCarPlayApp];
            };
            [bubHostVC.view addSubview:bubble];
            self.carWazeBubble = bubble;
            self.carBubbleWindow = bubWin;
            [bubble refreshAppearanceAndPositionInSuperviewAnimated:NO];

            CALogInfo(@"CARPLAY", @"Mounted UIRootSceneWindow onto REAL CarPlay display [%@]: disp=%@ contentFrame=%@ dockRight=%d screenID=%@",
                      wireless ? @"WIRELESS AirPlay2" : @"USB WIRED",
                      NSStringFromCGSize(fullSize),
                      NSStringFromCGRect(contentFrame),
                      dockRight,
                      screenID ?: @"auto");
        } else {
            self.carWorkspaceWindow.frame = contentFrame;
            self.carWorkspace.view.frame = CGRectMake(0, 0, contentFrame.size.width, contentFrame.size.height);
            self.carWorkspaceWindow.hidden = !self.overlayVisible;
            if (self.carWazeBubble) {
                self.carWazeBubble.dockOnRightEdge = dockRight;
                self.carWazeBubble.externalScreenSize = fullSize;
                self.carWazeBubble.externalVisibleRect = visRect;
                [self.carWazeBubble refreshAppearanceAndPositionInSuperviewAnimated:NO];
            }
        }
    } else {
        // Off-screen USB PC Head-Unit Simulator mode: mount inside a non-interactive off-screen UIWindow at (-3000, -3000)
        // so _UIScenePresentationView has a valid UIWindow (keeping Metal/OpenGL GPU IOSurface layers live at 60fps!)
        // while ZERO pixels or touches ever touch the visible iPhone screen!
        self.isConnectedToExternalCarPlay = [screenID isEqualToString:@"HEADUNIT_USB_SIM"];
        if (!self.offscreenHeadUnitWindow) {
            UIWindowScene *mainWS = nil;
            for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
                if ([sc isKindOfClass:[UIWindowScene class]] && ((UIWindowScene *)sc).screen == [UIScreen mainScreen]) {
                    mainWS = (UIWindowScene *)sc;
                    break;
                }
            }
            UIWindow *offWin = mainWS
                ? [[UIWindow alloc] initWithWindowScene:mainWS]
                : [[UIWindow alloc] initWithFrame:CGRectMake(-3000.0, -3000.0, contentFrame.size.width, contentFrame.size.height)];
            offWin.windowLevel = UIWindowLevelNormal - 100.0;
            offWin.userInteractionEnabled = NO;
            offWin.clipsToBounds = YES;
            CACarPlayRootHostVC *offVC = [[CACarPlayRootHostVC alloc] init];
            offWin.rootViewController = offVC;
            offWin.hidden = NO;
            self.offscreenHeadUnitWindow = offWin;
        }
        self.offscreenHeadUnitWindow.frame = CGRectMake(-3000.0, -3000.0, contentFrame.size.width, contentFrame.size.height);
        UIViewController *offVC = self.offscreenHeadUnitWindow.rootViewController;
        if (self.carWorkspace.parentViewController != offVC) {
            [self.carWorkspace willMoveToParentViewController:nil];
            [self.carWorkspace.view removeFromSuperview];
            [self.carWorkspace removeFromParentViewController];
            [offVC addChildViewController:self.carWorkspace];
            [offVC.view addSubview:self.carWorkspace.view];
            [self.carWorkspace didMoveToParentViewController:offVC];
        }
        self.carWorkspace.view.frame = CGRectMake(0, 0, contentFrame.size.width, contentFrame.size.height);
        [self.carWorkspace.view setNeedsLayout];
        [self.carWorkspace.view layoutIfNeeded];
    }

    // Wireless CarPlay Auto-Resume within 90s of a transient Wi-Fi drop
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (isNewWorkspace && [CAPrefs shared].wirelessAutoResume &&
        self.savedOverlayVisible && (now - self.savedSnapshotAt) <= 90.0) {
        self.overlayVisible = YES;
        if (self.carWorkspaceWindow) self.carWorkspaceWindow.hidden = NO;
        if (self.savedMode == CAWorkspaceModeSplitScreen) {
            CALogInfo(@"CARPLAY", @"[WIRELESS RESUME] Auto-restoring Split-Screen %@ + %@",
                      self.savedLeftBundleID, self.savedRightBundleID);
            [self.carWorkspace openSplitScreenWithLeft:self.savedLeftBundleID right:self.savedRightBundleID];
        } else if (self.savedMode == CAWorkspaceModeSingleApp && self.savedSingleBundleID.length) {
            CALogInfo(@"CARPLAY", @"[WIRELESS RESUME] Auto-restoring Single-App %@", self.savedSingleBundleID);
            [self.carWorkspace openSingleApp:self.savedSingleBundleID];
        }
    }

    [self updateDiagnosticHUD];
    [self broadcastStateToCarPlayApp];

    [[CAIPCBridge shared] setGPSFallbackActive:YES];
    if ([CAPrefs shared].wazeBubbleEnabled && [CAPrefs shared].wazeKeepAliveBackground) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.carWorkspace != nil) {
                [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:YES forBundleID:@"com.waze.iphone"];
            }
        });
    }
}

- (void)updateDiagnosticHUD {
    if (![CAPrefs shared].showDiagnosticHUD || !self.carWorkspace.view) {
        self.hudLabel.hidden = YES;
        return;
    }
    if (!self.hudLabel) {
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(8, 6, 310, 18)];
        lbl.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.68];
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
    self.hudLabel.text = [NSString stringWithFormat:@" CarAir v2.0 %@ %.0fx%.0f | Scale %.0f%% ",
                          self.isWirelessSession ? @"WIFI" : @"USB",
                          self.currentContentFrame.size.width,
                          self.currentContentFrame.size.height,
                          [CAPrefs shared].contentScale * 100.0];
    [self.carWorkspace.view bringSubviewToFront:self.hudLabel];
}

#pragma mark - Cross-Process IPC Actions from com.apple.CarPlayApp

- (void)handleCarPlayAttachWithContentFrame:(CGRect)contentFrame
                             fullScreenSize:(CGSize)fullSize
                                  dockRight:(BOOL)dockRight
                                   wireless:(BOOL)wireless
                                   screenID:(NSString *)screenID {
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
}

- (void)handleCarPlayOpenBundleID:(NSString *)bundleID
                     contentFrame:(CGRect)contentFrame
                   fullScreenSize:(CGSize)fullSize
                        dockRight:(BOOL)dockRight
                         wireless:(BOOL)wireless
                         screenID:(NSString *)screenID {
    if (!bundleID.length) return;
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    if (!self.carWorkspace) return;

    self.overlayVisible = YES;
    if (self.carWorkspaceWindow) {
        self.carWorkspaceWindow.hidden = NO;
    }
    if (self.carWorkspace.mode == CAWorkspaceModeSplitScreen) {
        [self.carWorkspace openSplitScreenWithLeft:bundleID right:self.carWorkspace.rightBundleID];
    } else {
        [self.carWorkspace openSingleApp:bundleID];
    }
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)handleCarPlayToggleSplitWithContentFrame:(CGRect)contentFrame
                                  fullScreenSize:(CGSize)fullSize
                                       dockRight:(BOOL)dockRight
                                        wireless:(BOOL)wireless
                                        screenID:(NSString *)screenID {
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    if (!self.carWorkspace) return;

    if (!self.overlayVisible) {
        self.overlayVisible = YES;
        if (self.carWorkspaceWindow) self.carWorkspaceWindow.hidden = NO;
        [self.carWorkspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID
                                             right:[CAPrefs shared].rightBundleID];
    } else if (self.carWorkspace.mode == CAWorkspaceModeSplitScreen) {
        if (self.carWorkspace.leftBundleID.length) {
            [self.carWorkspace openSingleApp:self.carWorkspace.leftBundleID];
        } else {
            [self handleCarPlayHomeOrHide];
            return;
        }
    } else {
        [self.carWorkspace toggleSplitScreen];
    }
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)handleCarPlayHomeOrHide {
    if (!self.overlayVisible) return;
    self.overlayVisible = NO;
    if (self.carWorkspaceWindow) {
        self.carWorkspaceWindow.hidden = YES;
    }
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
    CALogInfo(@"CARPLAY", @"Hid CarAir workspace window to reveal native CarPlay.app Home (Waze Bubble remains live).");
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

- (void)handleCarPlayScreenUnavailable {
    [self snapshotActiveSessionForWirelessResume];
    if ([CAPrefs shared].wirelessAutoResume) {
        [self cancelWirelessGraceTimer];
        CALogWarn(@"CARPLAY", @"CarPlay screen unavailable (wireless=%d) — holding scenes alive for 60s Wi-Fi reconnect grace...",
                  self.isWirelessSession);
        self.wirelessGraceTimer = [NSTimer scheduledTimerWithTimeInterval:60.0
                                                                   target:self
                                                                 selector:@selector(handleWirelessGraceExpired)
                                                                 userInfo:nil
                                                                  repeats:NO];
        return;
    }
    [self handleCarPlayDetach];
}

- (void)handleWirelessGraceExpired {
    self.wirelessGraceTimer = nil;
    CALogInfo(@"CARPLAY", @"60s Wireless CarPlay grace window expired — detaching CarAir CarPlay session.");
    [self handleCarPlayDetach];
}

- (void)teardownCarDisplayWindowsOnly {
    if (self.carWazeBubble) {
        self.carWazeBubble.hostTightWindow = nil;
        [self.carWazeBubble removeFromSuperview];
        self.carWazeBubble = nil;
    }
    if (self.carBubbleWindow) {
        self.carBubbleWindow.hidden = YES;
        self.carBubbleWindow.rootViewController = nil;
        self.carBubbleWindow = nil;
    }
    if (self.carWorkspaceWindow) {
        self.carWorkspaceWindow.hidden = YES;
        self.carWorkspaceWindow.rootViewController = nil;
        self.carWorkspaceWindow = nil;
    }
    self.externalCarDisplayConfig = nil;
    self.mountedCarDisplayKey = nil;
}

- (void)handleCarPlayDetach {
    [self cancelWirelessGraceTimer];
    [self snapshotActiveSessionForWirelessResume];

    CALogInfo(@"CARPLAY", @"Detaching CarAir CarPlay session and restoring hosted phone scenes.");
    self.overlayVisible = NO;
    self.isConnectedToExternalCarPlay = NO;
    self.isWirelessSession = NO;
    self.currentScreenID = nil;

    if (![CADeskSimulatorManager shared].isPresentingSimulator) {
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:@"com.waze.iphone"];
        [[CAIPCBridge shared] setGPSFallbackActive:NO];
    }

    if (self.carWorkspace) {
        [self.carWorkspace teardownAllHostedScenesAndRestore:YES];
        [self.carWorkspace willMoveToParentViewController:nil];
        [self.carWorkspace.view removeFromSuperview];
        [self.carWorkspace removeFromParentViewController];
        self.carWorkspace = nil;
    }
    [self teardownCarDisplayWindowsOnly];
    if (self.offscreenHeadUnitWindow) {
        self.offscreenHeadUnitWindow.hidden = YES;
        self.offscreenHeadUnitWindow.rootViewController = nil;
        self.offscreenHeadUnitWindow = nil;
    }
    self.hudLabel = nil;
    [self broadcastStateToCarPlayApp];
}

- (void)splitWorkspaceDidUpdateState:(__unused CASplitWorkspaceViewController *)workspace {
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

#pragma mark - Legacy In-Process Compatibility Stubs

- (void)attachToDashboard:(__unused DBDashboard *)dashboard {}
- (void)handleScreenUnavailableForDashboard:(__unused DBDashboard *)dashboard { [self handleCarPlayScreenUnavailable]; }
- (void)detachFromDashboard:(__unused DBDashboard *)dashboard { [self handleCarPlayDetach]; }
- (void)layoutCarWorkspaceForDashboard:(__unused DBDashboard *)dashboard {}
- (void)attachDockSplitButtonToStatusBarVC:(__unused DBRootStatusBarViewController *)statusBarVC {}
- (void)layoutDockSplitButtonInStatusBarVC:(__unused DBRootStatusBarViewController *)statusBarVC {}
- (void)openBridgedAppOnCarPlay:(NSString *)bundleID dashboard:(__unused DBDashboard *)dashboard {
    [self handleCarPlayOpenBundleID:bundleID
                       contentFrame:self.currentContentFrame
                     fullScreenSize:self.currentFullScreenSize
                          dockRight:self.isDockOnRight
                           wireless:self.isWirelessSession
                           screenID:self.currentScreenID];
}
- (void)handleCarDockSplitButtonTapped {
    [self handleCarPlayToggleSplitWithContentFrame:self.currentContentFrame
                                    fullScreenSize:self.currentFullScreenSize
                                         dockRight:self.isDockOnRight
                                          wireless:self.isWirelessSession
                                          screenID:self.currentScreenID];
}
- (void)hideCarOverlayToNativeHome {
    [self handleCarPlayHomeOrHide];
}

@end
