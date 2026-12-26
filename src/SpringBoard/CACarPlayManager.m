#import "CACarPlayManager.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CAWazeBubbleView.h"
#import "CADeskSimulatorManager.h"
#import "CAPrefs.h"
#import "CALogger.h"
#import "CARootPath.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <notify.h>
#include <signal.h>
#include <math.h>
#include <unistd.h>

static BOOL CARootWindowCanShowWhileLocked(__unused id self, __unused SEL _cmd) {
    return YES;
}

static UIView *CARootWindowHitTest(UIWindow *self, SEL _cmd, CGPoint point, UIEvent *event) {
    struct objc_super sup = {
        .receiver = self,
        .super_class = class_getSuperclass(object_getClass(self))
    };
    UIView *hit = ((UIView *(*)(struct objc_super *, SEL, CGPoint, UIEvent *))objc_msgSendSuper)(&sup, _cmd, point, event);
    if (hit == self || (self.rootViewController && hit == self.rootViewController.view)) {
        return nil;
    }
    return hit;
}

static Class CAEnsureCarPlayRootSceneWindowClass(void) {
    static Class sWinCls = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class base = NSClassFromString(@"UIRootSceneWindow") ?: [UIWindow class];
        Class sub = objc_allocateClassPair(base, "CACarPlayRootSceneWindow", 0);
        if (sub) {
            class_addMethod(sub, @selector(_canShowWhileLocked), (IMP)CARootWindowCanShowWhileLocked, "B@:");
            class_addMethod(sub, @selector(hitTest:withEvent:), (IMP)CARootWindowHitTest, "@@:{CGPoint=dd}@");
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
@property (nonatomic, assign, readwrite) CGRect currentFullScreenFrame;
@property (nonatomic, assign, readwrite) CGSize currentFullScreenSize;
@property (nonatomic, copy) NSString *currentScreenID;
@property (nonatomic, copy) NSString *verifiedCarPlayProcessVersion;
@property (nonatomic, assign) int verifiedCarPlayProcessPID;
@property (nonatomic, assign) BOOL userAllowedAppleMusicThisSession;
@property (nonatomic, assign) int carPlayActiveNotifyToken;
@property (nonatomic, assign) int appleMusicAllowedNotifyToken;

// Single Full-Display UIRootSceneWindow on External CADisplay (CBSpringBoard16 Proven Architecture!)
// Never mutates UIRootSceneWindow.frame and never assigns rootViewController (preventing 0x0 bounds collapse!).
@property (nonatomic, strong) FBSDisplayConfiguration *externalCarDisplayConfig;
@property (nonatomic, copy) NSString *mountedCarDisplayKey;
@property (nonatomic, strong) UIWindow *carRootWindow;
@property (nonatomic, strong) CAWazeBubbleView *carWazeBubble;
@property (nonatomic, copy) NSString *activeKeepAliveMapBid;

// Off-screen holder window at (-3000, -3000) for USB PC Head-Unit streaming when no car is attached
@property (nonatomic, strong) UIWindow *offscreenHeadUnitWindow;

// Auto-Dim Phone Brightness State (SplitCarPlay / SidePlay2 inspired)
@property (nonatomic, strong) NSTimer *autoDimTimer;
@property (nonatomic, assign) CGFloat savedPhoneBrightness;
@property (nonatomic, assign) BOOL didAutoDimPhone;

// Boot Crash-Loop Safeguard Flag
@property (nonatomic, assign) BOOL bootAutoOpenSuppressed;

// Wireless CarPlay Wi-Fi Drop Grace, VF8 360 Camera Screen-Return & Media Auto-Resume Snapshot
@property (nonatomic, strong) NSTimer *wirelessGraceTimer;
@property (nonatomic, assign) BOOL carScreenTemporarilyUnavailable;
@property (nonatomic, assign) NSTimeInterval carScreenUnavailableSince;
@property (nonatomic, assign) BOOL shouldAutoResumeMediaOnScreenReturn;
@property (nonatomic, strong) NSMutableSet<NSString *> *mediaBundlesToResumeOnReturn;
@property (nonatomic, strong) NSMutableSet<NSString *> *navAppsUsedInCarPlaySession;
@property (nonatomic, assign) BOOL nowPlayingIsCurrentlyPlaying;
@property (nonatomic, assign) NSTimeInterval lastConfirmedMediaPlayingAt;
@property (nonatomic, assign) NSTimeInterval lastMediaTransitionedToPausedAt;
@property (nonatomic, assign) int lastConfirmedMediaPlayingPID;
@property (nonatomic, copy) NSString *lastConfirmedMediaPlayingBid;
@property (nonatomic, assign) NSTimeInterval lastCameraResumeAttemptAt;
@property (nonatomic, copy) NSArray<NSString *> *lastCameraResumeTargets;
@property (nonatomic, assign) NSUInteger telemetryBootstrapGen;
@property (nonatomic, assign) BOOL detachedDueToScreenUnavailable;
@property (nonatomic, strong) NSTimer *parkedNavIdleTimer;
@property (nonatomic, assign) NSTimeInterval lastNavMovingAt;
@property (nonatomic, assign) NSTimeInterval savedSnapshotAt;
@property (nonatomic, assign) BOOL savedOverlayVisible;
@property (nonatomic, assign) CAWorkspaceMode savedMode;
@property (nonatomic, copy) NSString *savedSingleBundleID;
@property (nonatomic, copy) NSString *savedLeftBundleID;
@property (nonatomic, copy) NSString *savedRightBundleID;
@property (nonatomic, strong) NSSet<NSString *> *threadSafeVisibleBundleIDs;
@property (atomic, assign) BOOL threadSafeOverlayCovering;
@property (nonatomic, strong) NSMutableSet<NSString *> *frozenBackgroundNavBids;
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

+ (NSString *)sessionGuardPath {
    return CAJBPath(@"/var/mobile/Library/Preferences/com.carair.session_guard.plist");
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _currentContentFrame = CGRectMake(58, 0, 742, 480);
        _currentFullScreenFrame = CGRectMake(0, 0, 800, 480);
        _currentFullScreenSize = CGSizeMake(800, 480);
        _savedPhoneBrightness = -1.0;
        _mediaBundlesToResumeOnReturn = [NSMutableSet set];
        _navAppsUsedInCarPlaySession = [NSMutableSet set];
        _frozenBackgroundNavBids = [NSMutableSet set];
        _threadSafeVisibleBundleIDs = [NSSet set];
        _carPlayActiveNotifyToken = -1;
        _appleMusicAllowedNotifyToken = -1;
    }
    return self;
}

- (BOOL)hasActiveCarPlayOrHeadUnitSession {
    return (self.carRootWindow != nil || (self.overlayVisible && self.offscreenHeadUnitWindow != nil));
}

- (BOOL)shouldUnblankRenderPipelineWhileLocked {
    // Only keep mainDisplay's background GPU render queue unblanked when CarAir is ACTIVELY projecting
    // a visible app onto the car screen (NOT on CarPlay Home, camera borrow, or parked/disconnected!).
    return (self.overlayVisible &&
            !self.carScreenTemporarilyUnavailable &&
            [self hasActiveCarPlayOrHeadUnitSession]);
}

- (void)reblankDisplayPipelineIfLockedAndIdle {
    if ([self shouldUnblankRenderPipelineWhileLocked]) return;
    static void (*sSetBlankedFn)(int) = NULL;
    static float (*sGetBacklightFn)(void) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_NOW);
        sSetBlankedFn = (void (*)(int))dlsym(RTLD_DEFAULT, "BKSDisplayServicesSetScreenBlanked");
        sGetBacklightFn = (float (*)(void))dlsym(RTLD_DEFAULT, "BKSHIDServicesGetBacklightFactor");
    });
    if (!sSetBlankedFn) return;
    Class lsCls = NSClassFromString(@"SBLockScreenManager");
    BOOL isLocked = (lsCls && [lsCls respondsToSelector:@selector(sharedInstance)])
        ? [[lsCls sharedInstance] isUILocked] : NO;
    float bl = sGetBacklightFn ? sGetBacklightFn() : 1.0f;
    if (isLocked && bl < 0.05f) {
        sSetBlankedFn(1);
        CALogInfo(@"CARPLAY", @"[LOCK-GPU] Re-blanked mainDisplay GPU pipeline while iPhone locked & CarAir idle (deep sleep 0 mW).");
    }
}

- (void)unblankDisplayPipelineIfLockedAndActive {
    if (![CAPrefs shared].enabled || ![CAPrefs shared].keepAliveWhenLocked) return;
    if (![self shouldUnblankRenderPipelineWhileLocked]) return;
    static void (*sSetBlankedFn)(int) = NULL;
    static float (*sGetBacklightFn)(void) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_NOW);
        sSetBlankedFn = (void (*)(int))dlsym(RTLD_DEFAULT, "BKSDisplayServicesSetScreenBlanked");
        sGetBacklightFn = (float (*)(void))dlsym(RTLD_DEFAULT, "BKSHIDServicesGetBacklightFactor");
    });
    if (!sSetBlankedFn) return;
    Class lsCls = NSClassFromString(@"SBLockScreenManager");
    BOOL isLocked = (lsCls && [lsCls respondsToSelector:@selector(sharedInstance)])
        ? [[lsCls sharedInstance] isUILocked] : NO;
    float bl = sGetBacklightFn ? sGetBacklightFn() : 1.0f;
    if (isLocked && bl < 0.05f) {
        sSetBlankedFn(0);
    }
}

- (void)refreshThreadSafeHostedSnapshot {
    NSMutableSet<NSString *> *vis = [NSMutableSet set];
    if (self.overlayVisible && self.carWorkspace && !self.carScreenTemporarilyUnavailable) {
        if (self.carWorkspace.mode == CAWorkspaceModeSingleApp && self.carWorkspace.activeSingleBundleID.length) {
            [vis addObject:self.carWorkspace.activeSingleBundleID];
        } else if (self.carWorkspace.mode == CAWorkspaceModeSplitScreen) {
            if (self.carWorkspace.leftBundleID.length) [vis addObject:self.carWorkspace.leftBundleID];
            if (self.carWorkspace.rightBundleID.length) [vis addObject:self.carWorkspace.rightBundleID];
        }
    }
    @synchronized (self) {
        self.threadSafeVisibleBundleIDs = [vis copy];
    }
    self.threadSafeOverlayCovering = (self.isConnectedToExternalCarPlay &&
                                      self.overlayVisible &&
                                      !self.carScreenTemporarilyUnavailable);
}

- (BOOL)isBundleIDHostedInCarAirThreadSafe:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    @synchronized (self) {
        return [self.threadSafeVisibleBundleIDs containsObject:bundleID];
    }
}

- (BOOL)shouldFreezeNavBundleIDThreadSafe:(NSString *)bundleID {
    if (!bundleID.length || ![CAPrefs isNavigationBundleID:bundleID]) return NO;
    if (!self.threadSafeOverlayCovering) return NO;
    if ([self isBundleIDHostedInCarAirThreadSafe:bundleID]) return NO;
    if ([CAPrefs shared].bubbleDisplayMode != 0 || [CAPrefs shared].wazeKeepAliveBackground) {
        NSString *prefMap = [CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone";
        if ([bundleID isEqualToString:prefMap]) return NO;
    }
    return YES;
}

- (void)syncBackgroundMapFreezeState {
    [self refreshThreadSafeHostedSnapshot];
    if (!self.isConnectedToExternalCarPlay) return;

    NSMutableOrderedSet<NSString *> *navBids = [NSMutableOrderedSet orderedSetWithArray:@[
        @"com.apple.Maps",
        @"com.waze.iphone",
        @"com.google.Maps"
    ]];
    NSString *prefMap = [CAPrefs shared].preferredMapBundleID;
    if (prefMap.length && [CAPrefs isNavigationBundleID:prefMap]) {
        [navBids addObject:prefMap];
    }

    BOOL covering = (self.overlayVisible && !self.carScreenTemporarilyUnavailable);
    BOOL bubbleActive = ([CAPrefs shared].bubbleDisplayMode != 0 && [self shouldShowCarBubbleNow]);
    NSString *desiredBubbleMap = self.activeKeepAliveMapBid.length ? self.activeKeepAliveMapBid : (prefMap ?: @"com.waze.iphone");

    for (NSString *bid in navBids) {
        BOOL visibleInCarAir = (covering && self.carWorkspace && [self.carWorkspace isBundleIDCurrentlyVisible:bid]);
        if (visibleInCarAir) {
            [self.frozenBackgroundNavBids removeObject:bid];
            [[CAIPCBridge shared] sendKeyboardCommand:@"CARAIR_HOSTED|1" toBundleID:bid];
            [[CAIPCBridge shared] sendKeyboardCommand:@"MAP_FREEZE|0" toBundleID:bid];
            continue;
        }

        if (covering && (bubbleActive || [CAPrefs shared].wazeKeepAliveBackground) && [bid isEqualToString:desiredBubbleMap]) {
            [self.frozenBackgroundNavBids removeObject:bid];
            [[CAIPCBridge shared] sendKeyboardCommand:@"CARAIR_HOSTED|0" toBundleID:bid];
            [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|1" toBundleID:bid];
            continue;
        }

        BOOL frontOnUnlockedPhone = [[CAAppLauncher shared] isBundleIDFrontmostOnUnlockedPhone:bid];
        if (!covering || frontOnUnlockedPhone) {
            if ([self.frozenBackgroundNavBids containsObject:bid]) {
                [self.frozenBackgroundNavBids removeObject:bid];
                [[CAIPCBridge shared] sendKeyboardCommand:@"MAP_FREEZE|0" toBundleID:bid];
            }
            continue;
        }

        // CarAir overlay is actively covering CarPlay (e.g. 1-Screen YouTube or 2-Screen YouTube+Waze)
        // and this nav app (especially CarPlay Dashboard's hidden com.apple.Maps!) is occluded underneath:
        // Deep-freeze its Metal/GL CADisplayLink (0 FPS / 0% GPU) and background CLLocationManager (0% GPS)!
        [[CAIPCBridge shared] sendKeyboardCommand:@"CARAIR_HOSTED|0" toBundleID:bid];
        [[CAIPCBridge shared] sendKeyboardCommand:@"MAP_FREEZE|1" toBundleID:bid];
        if (![self.frozenBackgroundNavBids containsObject:bid]) {
            [self.frozenBackgroundNavBids addObject:bid];
            if ([[CAAppLauncher shared] isProcessRunningForBundleID:bid]) {
                CALogInfo(@"POWER", @"[MAP-FREEZE] Froze occluded background nav app %@ (0 FPS Metal + 0%% GPS) while CarAir overlay is active.", bid);
            }
        }
    }
}

- (void)updateCurrentFullScreenFrame:(CGRect)fullFrame {
    if (fullFrame.size.width >= 200.0 && fullFrame.size.height >= 160.0) {
        self.currentFullScreenFrame = fullFrame;
    }
}

- (void)noteCarPlayProcessVersion:(NSString *)version pid:(int)pid {
    if (!version.length) return;
    self.verifiedCarPlayProcessVersion = version;
    self.verifiedCarPlayProcessPID = pid;
    CALogInfo(@"CARPLAY", @"Verified com.apple.CarPlayApp live dylib version=%@ (pid=%d).", version, pid);
}

- (void)ensureFreshCarPlayProcessOnUpgradeIfNeeded {
    NSString * const kExpectedVer = @"2.5.1";
    Class pmCls = NSClassFromString(@"FBProcessManager");
    if (!pmCls || ![pmCls respondsToSelector:@selector(sharedInstance)]) return;
    NSArray<FBProcess *> *procs = [[pmCls sharedInstance] processesForBundleIdentifier:@"com.apple.CarPlayApp"];
    if (!procs.count) return;

    for (FBProcess *p in procs) {
        if (!p.isRunning || p.pid <= 1) continue;
        if ([self.verifiedCarPlayProcessVersion isEqualToString:kExpectedVer] &&
            self.verifiedCarPlayProcessPID == p.pid) {
            return;
        }
        CALogWarn(@"BOOT", @"[UPGRADE-SYNC] Restarting stale com.apple.CarPlayApp (pid=%d, reportedVer=%@ -> expected=%@) so updated CarAirCarPlay.dylib loads immediately!",
                  p.pid, self.verifiedCarPlayProcessVersion ?: @"<old>", kExpectedVer);
        int stalePid = p.pid;
        kill(stalePid, SIGTERM);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (kill(stalePid, 0) == 0) {
                kill(stalePid, SIGKILL);
            }
        });
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ([self resolveExternalCarPlayCADisplayWithHint:nil resolvedKey:nil] != nil) {
            SEL launchSel = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
            if ([[UIApplication sharedApplication] respondsToSelector:launchSel]) {
                ((BOOL (*)(id, SEL, id, BOOL))objc_msgSend)([UIApplication sharedApplication], launchSel, @"com.apple.CarPlayApp", NO);
            }
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self sendUDPToCarPlayApp:@"SB_QUERY_ATTACH"];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self sendUDPToCarPlayApp:@"SB_QUERY_ATTACH"];
        });
    });
}

- (void)syncAppleMusicGuardDarwinState {
    if (self.carPlayActiveNotifyToken == -1) {
        notify_register_check("com.carair.carplay.active", &_carPlayActiveNotifyToken);
    }
    if (self.appleMusicAllowedNotifyToken == -1) {
        notify_register_check("com.carair.music.allowed", &_appleMusicAllowedNotifyToken);
    }
    if (self.carPlayActiveNotifyToken != -1) {
        notify_set_state(self.carPlayActiveNotifyToken, self.isConnectedToExternalCarPlay ? 1 : 0);
        notify_post("com.carair.carplay.active");
    }
    if (self.appleMusicAllowedNotifyToken != -1) {
        notify_set_state(self.appleMusicAllowedNotifyToken, self.userAllowedAppleMusicThisSession ? 1 : 0);
        notify_post("com.carair.music.allowed");
    }
}

- (void)noteUserExplicitlyOpenedAppleMusic {
    self.userAllowedAppleMusicThisSession = YES;
    [self syncAppleMusicGuardDarwinState];
    CALogInfo(@"AUDIO", @"User explicitly opened com.apple.Music on CarPlay — allowing Apple Music playback for this session.");
}

- (NSString *)bundleIdentifierForRunningPID:(int)pid {
    if (pid <= 1) return nil;
    Class pmCls = NSClassFromString(@"FBProcessManager");
    if (!pmCls || ![pmCls respondsToSelector:@selector(sharedInstance)]) return nil;
    id pm = [pmCls sharedInstance];
    SEL procForPIDSel = NSSelectorFromString(@"processForPID:");
    if ([pm respondsToSelector:procForPIDSel]) {
        FBProcess *p = ((id (*)(id, SEL, int))objc_msgSend)(pm, procForPIDSel, pid);
        if (p && p.bundleIdentifier.length) return p.bundleIdentifier;
    }
    if ([pm respondsToSelector:@selector(allProcesses)]) {
        NSArray<FBProcess *> *all = [pm performSelector:@selector(allProcesses)];
        for (FBProcess *p in all) {
            if (p.pid == pid && p.bundleIdentifier.length) return p.bundleIdentifier;
        }
    }
    return nil;
}

- (void)noteClientMediaPlaybackTelemetryActive:(NSString *)bundleID isPlaying:(BOOL)isPlaying {
    if (!bundleID.length || [bundleID isEqualToString:@"com.apple.Music"]) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (isPlaying) {
        self.nowPlayingIsCurrentlyPlaying = YES;
        self.lastConfirmedMediaPlayingAt = now;
        self.lastConfirmedMediaPlayingBid = bundleID;
    } else if (self.nowPlayingIsCurrentlyPlaying &&
               (!self.lastConfirmedMediaPlayingBid.length || [self.lastConfirmedMediaPlayingBid isEqualToString:bundleID])) {
        self.nowPlayingIsCurrentlyPlaying = NO;
        self.lastMediaTransitionedToPausedAt = now;
    }
}

- (void)handleNowPlayingStateChanged {
    static void (*sMRGetAppPIDFn)(dispatch_queue_t, void (^)(int)) = NULL;
    static void (*sMRGetStateFn)(dispatch_queue_t, void (^)(unsigned int)) = NULL;
    static Boolean (*sMRSendCmdFn)(unsigned int, CFDictionaryRef) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        sMRGetAppPIDFn = (void (*)(dispatch_queue_t, void (^)(int)))dlsym(RTLD_DEFAULT, "MRMediaRemoteGetNowPlayingApplicationPID");
        sMRGetStateFn = (void (*)(dispatch_queue_t, void (^)(unsigned int)))dlsym(RTLD_DEFAULT, "MRMediaRemoteGetNowPlayingApplicationPlaybackState");
        sMRSendCmdFn = (Boolean (*)(unsigned int, CFDictionaryRef))dlsym(RTLD_DEFAULT, "MRMediaRemoteSendCommand");
    });
    if (!sMRGetAppPIDFn) return;

    sMRGetAppPIDFn(dispatch_get_main_queue(), ^(int npPid) {
        if (npPid <= 1) return;
        NSString *npBid = [self bundleIdentifierForRunningPID:npPid];

        // 1. Strict Apple Music auto-play guard on CarPlay
        if (self.isConnectedToExternalCarPlay && !self.userAllowedAppleMusicThisSession &&
            [npBid isEqualToString:@"com.apple.Music"] && sMRSendCmdFn) {
            sMRSendCmdFn(1 /* kMRPause */, NULL);
            CALogInfo(@"AUDIO", @"[MUSIC-GUARD] Suppressed unsolicited CarPlay auto-play from com.apple.Music (pid=%d).", npPid);
            return;
        }

        // 2. Track live Playing -> Paused transitions for bridged media apps (YouTube, VidHub, Safari, etc.)
        //    so VF8 360° camera borrows that pause audio 300-500ms BEFORE CP_UNAVAILABLE STILL auto-resume cleanly!
        if (!sMRGetStateFn || [npBid isEqualToString:@"com.apple.Music"]) return;
        sMRGetStateFn(dispatch_get_main_queue(), ^(unsigned int state) {
            NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
            if (state == 1 /* kMRPlaybackStatePlaying */) {
                self.nowPlayingIsCurrentlyPlaying = YES;
                self.lastConfirmedMediaPlayingAt = now;
                self.lastConfirmedMediaPlayingPID = npPid;
                if (npBid.length) {
                    self.lastConfirmedMediaPlayingBid = npBid;
                }
            } else if (self.nowPlayingIsCurrentlyPlaying) {
                self.nowPlayingIsCurrentlyPlaying = NO;
                self.lastMediaTransitionedToPausedAt = now;
            }
        });
    });
}

- (void)suppressUnsolicitedAppleMusicIfNeeded {
    [self handleNowPlayingStateChanged];
}

- (void)handleSystemMemoryWarning {
    if (![self hasActiveCarPlayOrHeadUnitSession]) return;
    NSMutableSet<NSString *> *keep = [NSMutableSet set];
    if (self.carWorkspace) {
        if (self.carWorkspace.activeSingleBundleID.length) [keep addObject:self.carWorkspace.activeSingleBundleID];
        if (self.carWorkspace.leftBundleID.length) [keep addObject:self.carWorkspace.leftBundleID];
        if (self.carWorkspace.rightBundleID.length) [keep addObject:self.carWorkspace.rightBundleID];
    }
    if (self.activeKeepAliveMapBid.length) [keep addObject:self.activeKeepAliveMapBid];
    [[CAAppLauncher shared] evictIdleBackgroundBridgedAppsExcluding:keep];
}

- (void)start {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW);
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        void (*mrRegFn)(dispatch_queue_t) = (void (*)(dispatch_queue_t))dlsym(RTLD_DEFAULT, "MRMediaRemoteRegisterForNowPlayingNotifications");
        if (mrRegFn) {
            mrRegFn(dispatch_get_main_queue());
        }
        [self evaluateBootCrashLoopSafeguard];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleCarPlayConnectionNotification:)
                                                     name:@"CarPlayIsConnectedDidChange"
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handlePrefsChanged)
                                                     name:kCAPrefsChangedNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleNowPlayingStateChanged)
                                                     name:@"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleNowPlayingStateChanged)
                                                     name:@"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleSystemMemoryWarning)
                                                     name:UIApplicationDidReceiveMemoryWarningNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleWazeTelemetryForIdleCheck:)
                                                     name:kCAWazeTelemetryDidUpdateNotification
                                                   object:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self sendUDPToCarPlayApp:@"SB_QUERY_ATTACH"];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self ensureFreshCarPlayProcessOnUpgradeIfNeeded];
        });
    });
}

- (void)evaluateBootCrashLoopSafeguard {
    NSString *p = [CACarPlayManager sessionGuardPath];
    NSDictionary *guard = [NSDictionary dictionaryWithContentsOfFile:p];
    if ([guard[@"active"] boolValue]) {
        NSTimeInterval ts = [guard[@"mountedAt"] doubleValue];
        NSTimeInterval age = [[NSDate date] timeIntervalSince1970] - ts;
        if (age >= 0 && age < 25.0) {
            self.bootAutoOpenSuppressed = YES;
            CALogWarn(@"BOOT", @"[SAFEGUARD] SpringBoard restarted %.1fs after CarPlay mount — suppressing auto-open for 1 session to prevent respring loop.", age);
        }
        [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    }
}

- (void)markCarPlaySessionGuardActive:(BOOL)active {
    NSString *p = [CACarPlayManager sessionGuardPath];
    if (active) {
        NSDictionary *d = @{ @"active" : @YES, @"mountedAt" : @([[NSDate date] timeIntervalSince1970]) };
        [d writeToFile:p atomically:YES];
    } else {
        [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    }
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
    BOOL isFull  = [self isCinemaFullMaxCurrentlyActive];
    NSString *pkt = [NSString stringWithFormat:@"SB_STATE|visible=%d|split=%d|mode=%ld|full=%d",
                     self.overlayVisible ? 1 : 0,
                     isSplit ? 1 : 0,
                     (long)(self.carWorkspace ? self.carWorkspace.mode : 0),
                     isFull ? 1 : 0];
    [self sendUDPToCarPlayApp:pkt];
}

- (BOOL)isCinemaFullMaxCurrentlyActive {
    return (self.overlayVisible &&
            self.carWorkspace != nil &&
            self.carWorkspace.mode == CAWorkspaceModeSingleApp &&
            self.carWorkspace.isCinemaFullscreenActive);
}

- (CGRect)effectiveCarWorkspaceFrame {
    if ([self isCinemaFullMaxCurrentlyActive]) {
        // Default Normal Full-Screen: covers Left CarPlay OEM toolbar cleanly at normal scale,
        // using exact visible CarPlay viewArea frame (e.g. {{194.7, 21.3}, {436.7, 322.0}} on VinFast VF8)
        // so top-left '← Trở về' button is NEVER hidden behind VF8's left speedometer panel!
        CGRect ff = self.currentFullScreenFrame;
        if (ff.size.width < 200.0 || ff.size.height < 160.0) {
            ff = CGRectMake(0.0, 0.0, self.currentFullScreenSize.width, self.currentFullScreenSize.height);
        }
        if (self.carRootWindow && self.carRootWindow.bounds.size.width > 200.0) {
            CGRect clipped = CGRectIntersection(ff, self.carRootWindow.bounds);
            if (!CGRectIsNull(clipped) && clipped.size.width >= 180.0 && clipped.size.height >= 150.0) {
                ff = clipped;
            }
        }
        return ff;
    }
    return self.currentContentFrame;
}

- (BOOL)shouldShowCarBubbleNow {
    if ([self isCinemaFullMaxCurrentlyActive] && [CAPrefs shared].bubbleDisplayMode == 1) {
        // Auto-hide Floating Speed Bubble in Full-Max Cinema Theater Mode so movie video is 100% unobstructed!
        return NO;
    }
    NSInteger wsMode = self.carWorkspace ? (NSInteger)self.carWorkspace.mode : 0;
    NSString *singleBid = self.carWorkspace ? self.carWorkspace.activeSingleBundleID : nil;
    return [[CAPrefs shared] shouldShowBubbleForOverlayVisible:self.overlayVisible
                                                 workspaceMode:wsMode
                                                singleBundleID:singleBid];
}

- (void)syncCarRootWindowVisibility {
    BOOL bubbleVis = [self shouldShowCarBubbleNow];
    BOOL cinemaFull = [self isCinemaFullMaxCurrentlyActive];

    if (self.carWorkspace && self.carWorkspace.view) {
        self.carWorkspace.view.hidden = !self.overlayVisible;
        if (self.carRootWindow && self.carWorkspace.view.superview == self.carRootWindow) {
            CGRect targetFrame = [self effectiveCarWorkspaceFrame];
            self.carWorkspace.view.layer.cornerRadius = cinemaFull ? 0.0 : 10.0;
            if (!CGRectEqualToRect(self.carWorkspace.view.frame, targetFrame)) {
                self.carWorkspace.view.frame = targetFrame;
                [self.carWorkspace.view setNeedsLayout];
                [self.carWorkspace.view layoutIfNeeded];
            }
        } else if (self.offscreenHeadUnitWindow && self.carWorkspace.view.superview == self.offscreenHeadUnitWindow) {
            CGRect targetFrame = cinemaFull
                ? CGRectMake(0.0, 0.0, self.currentFullScreenSize.width, self.currentFullScreenSize.height)
                : CGRectMake(0.0, 0.0, self.currentContentFrame.size.width, self.currentContentFrame.size.height);
            self.offscreenHeadUnitWindow.frame = CGRectMake(-3000.0, -3000.0, targetFrame.size.width, targetFrame.size.height);
            self.carWorkspace.view.layer.cornerRadius = 0.0;
            if (!CGRectEqualToRect(self.carWorkspace.view.frame, targetFrame)) {
                self.carWorkspace.view.frame = targetFrame;
                [self.carWorkspace.view setNeedsLayout];
                [self.carWorkspace.view layoutIfNeeded];
            }
        }
    }
    if (self.carWazeBubble) {
        self.carWazeBubble.suppressedByWorkspaceMode = !bubbleVis;
        self.carWazeBubble.hidden = !bubbleVis;
        if (bubbleVis && self.carRootWindow) {
            [self.carRootWindow bringSubviewToFront:self.carWazeBubble];
        }
    }
    if (self.carRootWindow) {
        self.carRootWindow.hidden = !(self.overlayVisible || bubbleVis);
    }
    if (![CADeskSimulatorManager shared].isPresentingSimulator) {
        [[CAIPCBridge shared] setGPSFallbackActive:(self.isConnectedToExternalCarPlay && bubbleVis)];
    }
    [self syncBackgroundMapFreezeState];
    [self updateAutoDimPhoneState];
    if (self.overlayVisible) {
        [self unblankDisplayPipelineIfLockedAndActive];
    }
}

- (void)handleWazeTelemetryForIdleCheck:(NSNotification *)note {
    CAWazeTelemetryState *st = note.userInfo[@"state"] ?: [CAIPCBridge shared].latestTelemetry;
    if (st && (st.speedKmh >= 3 || st.isNavigating)) {
        self.lastNavMovingAt = [[NSDate date] timeIntervalSince1970];
    }
}

- (void)updateParkedNavIdleTimer {
    [self.parkedNavIdleTimer invalidate];
    self.parkedNavIdleTimer = nil;

    if (!self.isConnectedToExternalCarPlay || [CAPrefs shared].wazeKeepAliveBackground) return;
    // Only monitor parked idle drain when a nav app is running in background (not visibly displayed in a pane)
    BOOL navVisible = NO;
    if (self.overlayVisible && self.carWorkspace) {
        if (self.carWorkspace.mode == CAWorkspaceModeSingleApp &&
            [CAPrefs isNavigationBundleID:self.carWorkspace.activeSingleBundleID]) {
            navVisible = YES;
        } else if (self.carWorkspace.mode == CAWorkspaceModeSplitScreen &&
                   ([CAPrefs isNavigationBundleID:self.carWorkspace.leftBundleID] ||
                    [CAPrefs isNavigationBundleID:self.carWorkspace.rightBundleID])) {
            navVisible = YES;
        }
    }
    if (navVisible) return;

    if (self.lastNavMovingAt <= 0.0) {
        self.lastNavMovingAt = [[NSDate date] timeIntervalSince1970];
    }
    self.parkedNavIdleTimer = [NSTimer scheduledTimerWithTimeInterval:30.0
                                                               target:self
                                                             selector:@selector(checkParkedBackgroundNavIdle)
                                                             userInfo:nil
                                                              repeats:YES];
}

- (void)checkParkedBackgroundNavIdle {
    if (!self.isConnectedToExternalCarPlay || [CAPrefs shared].wazeKeepAliveBackground) {
        [self.parkedNavIdleTimer invalidate];
        self.parkedNavIdleTimer = nil;
        return;
    }
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    CAWazeTelemetryState *st = [CAIPCBridge shared].latestTelemetry;
    if (st && (st.speedKmh >= 3 || st.isNavigating)) {
        self.lastNavMovingAt = now;
        return;
    }
    // If vehicle is parked (0 km/h, not navigating) for >= 180s while map is NOT visible on screen, stop background Waze/Maps!
    if ((now - self.lastNavMovingAt) < 180.0) return;

    NSArray<NSString *> *knownMaps = @[@"com.waze.iphone", @"com.google.Maps"];
    for (NSString *mapBid in knownMaps) {
        BOOL visibleNow = (self.overlayVisible && self.carWorkspace && [self.carWorkspace isBundleIDCurrentlyVisible:mapBid]);
        if (!visibleNow && [[CAAppLauncher shared] isProcessRunningForBundleID:mapBid]) {
            CALogInfo(@"WAZE", @"[PARKED-SLEEP] Vehicle stationary (0 km/h) for %.0fs with %@ hidden in background — closing to save battery.",
                      (now - self.lastNavMovingAt), mapBid);
            [[CAAppLauncher shared] closeAppOnCarPlayDetach:mapBid];
        }
    }
}

- (void)handlePrefsChanged {
    NSString *prefMap = [CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone";
    [[CAIPCBridge shared] syncActiveMapBundleID:prefMap];
    if (![CAPrefs shared].wazeKeepAliveBackground) {
        NSArray<NSString *> *knownMaps = @[@"com.waze.iphone", @"com.google.Maps"];
        BOOL bubbleOff = ([CAPrefs shared].bubbleDisplayMode == 0);
        for (NSString *mapBid in knownMaps) {
            BOOL visibleNow = (self.overlayVisible && self.carWorkspace && [self.carWorkspace isBundleIDCurrentlyVisible:mapBid]);
            if (!visibleNow && [[CAAppLauncher shared] isProcessRunningForBundleID:mapBid]) {
                if (bubbleOff || ![mapBid isEqualToString:prefMap]) {
                    [[CAAppLauncher shared] closeAppOnCarPlayDetach:mapBid];
                }
            }
        }
    }
    [self syncCarRootWindowVisibility];
    if (self.carWorkspace) {
        [self.carWorkspace refreshYouTubeIPadLayoutFromPrefs];
    }
    if (self.carWazeBubble && !self.carWazeBubble.hidden) {
        [self.carWazeBubble refreshAppearanceAndPositionInSuperviewAnimated:NO];
    }
    [self syncMapBackgroundKeepAlive];
    [self updateAutoDimPhoneState];
    if (![CAPrefs shared].enabled) {
        [self handleCarPlayDetach];
    }
}

- (void)syncMapBackgroundKeepAlive {
    self.telemetryBootstrapGen++;
    NSUInteger gen = self.telemetryBootstrapGen;
    NSString *desiredMap = (self.carWorkspace ? [self.carWorkspace preferredMapBundleID] : [CAPrefs shared].preferredMapBundleID);

    BOOL shouldKeep = [CAPrefs shared].enabled && [CAPrefs shared].wazeKeepAliveBackground &&
                      self.overlayVisible && (self.carWorkspace != nil);

    if (self.activeKeepAliveMapBid.length &&
        (!shouldKeep || ![self.activeKeepAliveMapBid isEqualToString:desiredMap])) {
        [[CAAppLauncher shared] setHeadlessBubbleGPSActive:NO forMapBundleID:self.activeKeepAliveMapBid];
        self.activeKeepAliveMapBid = nil;
    }
    if (shouldKeep && desiredMap.length) {
        self.activeKeepAliveMapBid = desiredMap;
        [[CAAppLauncher shared] setHeadlessBubbleGPSActive:YES forMapBundleID:desiredMap];
        return;
    }

    // 1-Screen Floating Speed Bubble GPS Telemetry Provider (0-FPS / 0%-GPU Map Freeze):
    // Strictly disabled whenever Floating Bubble is OFF (default bubbleDisplayMode == 0) OR CarPlay screen is unavailable!
    BOOL want1ScreenBubbleNav = ([CAPrefs shared].enabled &&
                                 [CAPrefs shared].bubbleDisplayMode != 0 &&
                                 !self.carScreenTemporarilyUnavailable &&
                                 [self hasActiveCarPlayOrHeadUnitSession] &&
                                 self.overlayVisible &&
                                 self.carWorkspace != nil &&
                                 self.carWorkspace.mode == CAWorkspaceModeSingleApp &&
                                 [self shouldShowCarBubbleNow] &&
                                 desiredMap.length > 0 &&
                                 ![CAPrefs isNavigationBundleID:self.carWorkspace.activeSingleBundleID] &&
                                 [[CAAppLauncher shared] isAppInstalled:desiredMap] &&
                                 ![[CAAppLauncher shared] wasAppRecentlyClosedByUser:desiredMap]);
    [self updateParkedNavIdleTimer];
    if (!want1ScreenBubbleNav) return;

    [self.navAppsUsedInCarPlaySession addObject:desiredMap];

    if ([[CAAppLauncher shared] isProcessRunningForBundleID:desiredMap]) {
        // Already running in background — ensure 0-FPS GPU freeze & background GPS stay active without relaunching
        [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|1" toBundleID:desiredMap];
        return;
    }

    // Stagger 2.0s so 1-Screen YouTube/media finishes loading smoothly on A11 before silent Waze GPS bootstrap
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (gen != self.telemetryBootstrapGen) return;
        if (![CAPrefs shared].enabled || ![self hasActiveCarPlayOrHeadUnitSession] ||
            !self.overlayVisible || !self.carWorkspace ||
            self.carWorkspace.mode != CAWorkspaceModeSingleApp ||
            ![self shouldShowCarBubbleNow] ||
            [CAPrefs isNavigationBundleID:self.carWorkspace.activeSingleBundleID] ||
            [[CAAppLauncher shared] wasAppRecentlyClosedByUser:desiredMap]) {
            return;
        }
        [self.navAppsUsedInCarPlaySession addObject:desiredMap];
        [[CAAppLauncher shared] bootstrapTelemetryOnlyNavAppForBubble:desiredMap];
    });
}

- (void)applyWorkspaceStateFromDeskSimulator:(CASplitWorkspaceViewController *)deskWS {
    if (!deskWS || !self.isConnectedToExternalCarPlay || !self.carRootWindow || !self.carWorkspace) return;
    if (deskWS.mode == CAWorkspaceModeSingleApp && deskWS.activeSingleBundleID.length) {
        self.overlayVisible = YES;
        [self syncCarRootWindowVisibility];
        if (deskWS.isCinemaFullscreenActive) {
            [self.carWorkspace openCinemaFullscreenWithApp:deskWS.activeSingleBundleID];
        } else {
            [self.carWorkspace openSingleApp:deskWS.activeSingleBundleID];
        }
        CALogInfo(@"CARPLAY", @"[DESK->CAR SYNC] Synced VF8 CarPlay workspace to 1-Screen (%@).", deskWS.activeSingleBundleID);
    } else if (deskWS.mode == CAWorkspaceModeSplitScreen) {
        self.overlayVisible = YES;
        [self syncCarRootWindowVisibility];
        [self.carWorkspace openSplitScreenWithLeft:deskWS.leftBundleID right:deskWS.rightBundleID];
        CALogInfo(@"CARPLAY", @"[DESK->CAR SYNC] Synced VF8 CarPlay workspace to 2-Screen (%@ + %@).",
                  deskWS.leftBundleID, deskWS.rightBundleID);
    } else if (deskWS.mode == CAWorkspaceModeHomeGrid) {
        [self handleCarPlayHomeOrHide];
        return;
    }
    [self syncCarRootWindowVisibility];
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)updateAutoDimPhoneState {
    BOOL wantDim = (self.isConnectedToExternalCarPlay &&
                    self.overlayVisible &&
                    !self.carScreenTemporarilyUnavailable &&
                    self.carRootWindow != nil &&
                    [CAPrefs shared].autoDimPhoneOnCarPlay);
    if (wantDim) {
        if (!self.didAutoDimPhone && !self.autoDimTimer) {
            self.autoDimTimer = [NSTimer scheduledTimerWithTimeInterval:15.0
                                                                 target:self
                                                               selector:@selector(applyPhoneAutoDimNow)
                                                               userInfo:nil
                                                                repeats:NO];
        }
    } else {
        [self restorePhoneBrightnessIfNeeded];
    }
}

- (void)applyPhoneAutoDimNow {
    self.autoDimTimer = nil;
    if (!self.isConnectedToExternalCarPlay || !self.overlayVisible || ![CAPrefs shared].autoDimPhoneOnCarPlay) return;
    Class lsCls = NSClassFromString(@"SBLockScreenManager");
    BOOL isLocked = (lsCls && [lsCls respondsToSelector:@selector(sharedInstance)])
        ? [[lsCls sharedInstance] isUILocked] : NO;
    if (isLocked) return; // Never touch backlight when iPhone is already locked!
    UIScreen *mainScr = [UIScreen mainScreen];
    if (!mainScr || mainScr.brightness <= 0.05) return;
    if (!self.didAutoDimPhone) {
        self.savedPhoneBrightness = mainScr.brightness;
        self.didAutoDimPhone = YES;
    }
    mainScr.brightness = 0.01;
    CALogInfo(@"POWER", @"[AUTO-DIM] Dimmed unlocked iPhone brightness (saved=%.2f -> 0.01) while driving.", self.savedPhoneBrightness);
}

- (void)restorePhoneBrightnessIfNeeded {
    [self.autoDimTimer invalidate];
    self.autoDimTimer = nil;
    if (self.didAutoDimPhone && self.savedPhoneBrightness >= 0.0) {
        [UIScreen mainScreen].brightness = self.savedPhoneBrightness;
        CALogInfo(@"CARPLAY", @"[AUTO-DIM] Restored iPhone brightness to %.2f.", self.savedPhoneBrightness);
    }
    self.didAutoDimPhone = NO;
    self.savedPhoneBrightness = -1.0;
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

#pragma mark - Resolve External CarPlay CADisplay Directly (CBSpringBoard16 Ground-Truth Architecture)

- (CADisplay *)resolveExternalCarPlayCADisplayWithHint:(NSString *)hintScreenID
                                           resolvedKey:(NSString **)outKey {
    if ([hintScreenID isEqualToString:@"HEADUNIT_USB_SIM"]) {
        return nil;
    }

    NSString *avUID = nil;
    Class avExtCls = NSClassFromString(@"AVExternalDevice");
    if (avExtCls && [avExtCls respondsToSelector:@selector(currentCarPlayExternalDevice)]) {
        AVExternalDevice *ext = [avExtCls currentCarPlayExternalDevice];
        if (ext && [ext respondsToSelector:@selector(screenIDs)]) {
            avUID = [[ext screenIDs] firstObject];
        }
    }

    Class caDispCls = NSClassFromString(@"CADisplay");
    if (!caDispCls || ![caDispCls respondsToSelector:@selector(displays)]) {
        return nil;
    }
    CADisplay *mainCAD = [caDispCls respondsToSelector:@selector(mainDisplay)] ? [caDispCls mainDisplay] : nil;
    NSArray<CADisplay *> *allDisplays = [caDispCls displays];

    // Tier 1: Exact match on AVExternalDevice.currentCarPlayExternalDevice.screenIDs.firstObject (CBSpringBoard16 method!)
    if (avUID.length) {
        for (CADisplay *cad in allDisplays) {
            if (mainCAD && cad.displayId == mainCAD.displayId) continue;
            if ([cad respondsToSelector:@selector(uniqueId)] && [[cad uniqueId] isEqualToString:avUID]) {
                if (outKey) *outKey = avUID;
                return cad;
            }
        }
    }

    // Tier 2: Exact match on hintScreenID reported by CarPlay.app's DBDashboard
    if (hintScreenID.length) {
        for (CADisplay *cad in allDisplays) {
            if (mainCAD && cad.displayId == mainCAD.displayId) continue;
            if ([cad respondsToSelector:@selector(uniqueId)] && [[cad uniqueId] isEqualToString:hintScreenID]) {
                if (outKey) *outKey = hintScreenID;
                return cad;
            }
        }
    }

    // Tier 3: Extract underlying CADisplay from FBDisplayManager's isCarDisplay identity
    FBDisplayManager *fbm = [NSClassFromString(@"FBDisplayManager") sharedInstance];
    if (fbm && [fbm respondsToSelector:@selector(connectedIdentities)] &&
        [fbm respondsToSelector:@selector(configurationForIdentity:)]) {
        for (FBSDisplayIdentity *ident in [fbm connectedIdentities]) {
            if ([ident respondsToSelector:@selector(isCarDisplay)] && [ident isCarDisplay]) {
                FBSDisplayConfiguration *cfg = [fbm configurationForIdentity:ident];
                if (cfg && [cfg respondsToSelector:@selector(CADisplay)]) {
                    CADisplay *cad = [cfg CADisplay];
                    if (cad && (!mainCAD || cad.displayId != mainCAD.displayId)) {
                        NSString *k = ([cad respondsToSelector:@selector(uniqueId)] && [cad uniqueId].length)
                            ? [cad uniqueId] : (avUID ?: hintScreenID ?: @"carDisplay");
                        if (outKey) *outKey = k;
                        return cad;
                    }
                }
            }
        }
    }

    // Tier 4: Any external non-main CADisplay >= 400x240 when CarPlay.app explicitly sent CP_ATTACH
    for (CADisplay *cad in allDisplays) {
        if (mainCAD && cad.displayId == mainCAD.displayId) continue;
        if (cad.bounds.size.width >= 400 && cad.bounds.size.height >= 240) {
            NSString *k = ([cad respondsToSelector:@selector(uniqueId)] && [cad uniqueId].length)
                ? [cad uniqueId] : [NSString stringWithFormat:@"cad-%u", cad.displayId];
            if (outKey) *outKey = k;
            return cad;
        }
    }
    return nil;
}

#pragma mark - Mount Workspace & Floating Speed Bubble onto Real CarPlay External Display (or Off-Screen USB Head-Unit)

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

    // SpringBoard-side Taskbar Reservation Guard: even if CarPlay.app sent an un-inset viewArea frame
    // (e.g. {194.7, 21.3, 436.7, 322.0} on VinFast VF8), ALWAYS preserve the 45pt/58pt CarPlay Taskbar in 1-Screen & 2-Screen!
    if (![screenID isEqualToString:@"HEADUNIT_USB_SIM"]) {
        CGRect fullF = self.currentFullScreenFrame;
        if (fullF.size.width < 200.0 || fullF.size.height < 160.0 ||
            (fabs(fullF.origin.x) < 0.5 && fabs(fullF.origin.y) < 0.5 &&
             (contentFrame.origin.x > 30.0 || contentFrame.origin.y > 12.0) &&
             fabs(contentFrame.size.width - fullF.size.width) < 6.0 &&
             fabs(contentFrame.size.height - fullF.size.height) < 6.0)) {
            fullF = CGRectMake(contentFrame.origin.x, contentFrame.origin.y,
                               MAX(contentFrame.size.width, fullF.size.width),
                               MAX(contentFrame.size.height, fullF.size.height));
            self.currentFullScreenFrame = fullF;
        }
        CGFloat leftGap   = contentFrame.origin.x - fullF.origin.x;
        CGFloat rightGap  = CGRectGetMaxX(fullF) - CGRectGetMaxX(contentFrame);
        CGFloat topGap    = contentFrame.origin.y - fullF.origin.y;
        CGFloat bottomGap = CGRectGetMaxY(fullF) - CGRectGetMaxY(contentFrame);
        CGFloat maxGap = MAX(MAX(leftGap, rightGap), MAX(topGap, bottomGap));
        if (maxGap < 36.0 && fullF.size.width >= 240.0) {
            CGFloat dockW = (fullF.size.height < 400.0) ? 45.0 : 58.0;
            if (dockRight) {
                contentFrame = CGRectMake(fullF.origin.x, fullF.origin.y,
                                          MAX(150.0, fullF.size.width - dockW), fullF.size.height);
            } else {
                contentFrame = CGRectMake(fullF.origin.x + dockW, fullF.origin.y,
                                          MAX(150.0, fullF.size.width - dockW), fullF.size.height);
            }
            CALogWarn(@"CARPLAY", @"[TASKBAR-GUARD] Enforced %.1fpt CarPlay Taskbar reservation inside %@ -> contentFrame=%@",
                      dockW, NSStringFromCGRect(fullF), NSStringFromCGRect(contentFrame));
        }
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
    CADisplay *carCAD = [self resolveExternalCarPlayCADisplayWithHint:screenID resolvedKey:&resolvedKey];
    Class fbsCfgCls = NSClassFromString(@"FBSDisplayConfiguration");

    if (carCAD && fbsCfgCls && [fbsCfgCls instancesRespondToSelector:@selector(initWithCADisplay:isMainDisplay:)]) {
        self.isConnectedToExternalCarPlay = YES;
        [self syncAppleMusicGuardDarwinState];
        // CRITICAL: NEVER overwrite fullSize (UIKit logical points from CarPlay.app, e.g. 437x322pt visible on VF8)
        // with carCAD.bounds (hardware physical pixels 1920x1080)! Only clamp once rootWin.bounds (640x360pt) is known.
        if (!resolvedKey.length) resolvedKey = screenID.length ? screenID : @"carDisplay";

        CGRect visRect = contentFrame;

        BOOL needCreateWindow = (!self.carRootWindow ||
                                 !self.mountedCarDisplayKey.length ||
                                 ![self.mountedCarDisplayKey isEqualToString:resolvedKey]);
        if (needCreateWindow) {
            [self teardownCarDisplayWindowsOnly];
            [self markCarPlaySessionGuardActive:YES];

            FBSDisplayConfiguration *carDispCfg = [[fbsCfgCls alloc] initWithCADisplay:carCAD isMainDisplay:NO];
            self.externalCarDisplayConfig = carDispCfg;
            self.mountedCarDisplayKey = resolvedKey;

            Class rootWinCls = CAEnsureCarPlayRootSceneWindowClass();
            UIWindow *rootWin = [(UIRootSceneWindow *)[rootWinCls alloc] initWithDisplayConfiguration:carDispCfg];
            rootWin.backgroundColor = [UIColor clearColor];
            rootWin.layer.masksToBounds = YES;

            if (rootWin.bounds.size.width > 200.0 && rootWin.bounds.size.height > 160.0) {
                CGRect winB = rootWin.bounds;
                fullSize.width = MIN(fullSize.width, winB.size.width);
                fullSize.height = MIN(fullSize.height, winB.size.height);
                self.currentFullScreenSize = fullSize;
                // CRITICAL: Clamp contentFrame against rootWin.bounds (640x360), NEVER against fullSize (437x322),
                // because contentFrame has non-zero origin (e.g. x=239.7 on VinFast VF8 -> MaxX=631.4 <= 640.0)!
                CGRect clippedCF = CGRectIntersection(contentFrame, winB);
                if (!CGRectIsNull(clippedCF) && clippedCF.size.width >= 150.0 && clippedCF.size.height >= 150.0) {
                    contentFrame = clippedCF;
                }
                self.currentContentFrame = contentFrame;
                visRect = contentFrame;
            }

            // CRITICAL (CBSpringBoard16 ground truth): NEVER assign rootWin.rootViewController and NEVER mutate rootWin.frame!
            [self.carWorkspace willMoveToParentViewController:nil];
            [self.carWorkspace.view removeFromSuperview];
            [self.carWorkspace removeFromParentViewController];

            self.carWorkspace.view.autoresizingMask = UIViewAutoresizingNone;
            self.carWorkspace.view.frame = [self effectiveCarWorkspaceFrame];
            self.carWorkspace.view.layer.cornerRadius = 10.0;
            if (@available(iOS 13.0, *)) {
                self.carWorkspace.view.layer.cornerCurve = kCACornerCurveContinuous;
            }
            self.carWorkspace.view.layer.masksToBounds = YES;
            self.carWorkspace.view.hidden = !self.overlayVisible;
            [rootWin addSubview:self.carWorkspace.view];
            [self.carWorkspace.view setNeedsLayout];
            [self.carWorkspace.view layoutIfNeeded];

            CAWazeBubbleView *bubble = [[CAWazeBubbleView alloc] initWithFrame:CGRectMake(0, 0, 132, 48)];
            bubble.dockOnRightEdge = dockRight;
            bubble.hostTightWindow = nil;
            bubble.externalScreenSize = fullSize;
            bubble.externalVisibleRect = visRect;
            __weak typeof(self) weakSelf = self;
            bubble.onSingleTap = ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || !strongSelf.carWorkspace) return;
                if (!strongSelf.overlayVisible) {
                    strongSelf.overlayVisible = YES;
                    [strongSelf syncCarRootWindowVisibility];
                    [strongSelf.carWorkspace openSingleApp:[strongSelf.carWorkspace preferredMapBundleID]];
                } else {
                    // Never hijack 1-Screen into 2-Screen on an accidental bubble brush — open the Quick Picker instead!
                    [strongSelf.carWorkspace presentInlineAppPickerMenu];
                }
                [strongSelf snapshotActiveSessionForWirelessResume];
                [strongSelf broadcastStateToCarPlayApp];
            };
            [rootWin addSubview:bubble];
            self.carWazeBubble = bubble;
            self.carRootWindow = rootWin;
            [bubble refreshAppearanceAndPositionInSuperviewAnimated:NO];
            [self syncCarRootWindowVisibility];
            [self updateAutoDimPhoneState];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(26.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self markCarPlaySessionGuardActive:NO];
            });

            CALogInfo(@"CARPLAY", @"Mounted UIRootSceneWindow onto CarPlay CADisplay [%@]: cadPx=%@ winBounds=%@ visibleFull=%@ content=%@ wsFrame=%@ dockRight=%d key=%@",
                      wireless ? @"WIRELESS AirPlay2" : @"USB WIRED",
                      NSStringFromCGRect(carCAD.bounds),
                      NSStringFromCGRect(rootWin.bounds),
                      NSStringFromCGSize(fullSize),
                      NSStringFromCGRect(contentFrame),
                      NSStringFromCGRect(self.carWorkspace.view.frame),
                      dockRight,
                      resolvedKey);
        } else {
            if (self.carRootWindow.bounds.size.width > 200.0 && self.carRootWindow.bounds.size.height > 160.0) {
                CGRect winB = self.carRootWindow.bounds;
                fullSize.width = MIN(fullSize.width, winB.size.width);
                fullSize.height = MIN(fullSize.height, winB.size.height);
                self.currentFullScreenSize = fullSize;
                CGRect clippedCF = CGRectIntersection(contentFrame, winB);
                if (!CGRectIsNull(clippedCF) && clippedCF.size.width >= 150.0 && clippedCF.size.height >= 150.0) {
                    contentFrame = clippedCF;
                }
                self.currentContentFrame = contentFrame;
                visRect = contentFrame;
            }
            CGRect effF = [self effectiveCarWorkspaceFrame];
            if (!CGRectEqualToRect(self.carWorkspace.view.frame, effF)) {
                self.carWorkspace.view.frame = effF;
                [self.carWorkspace.view setNeedsLayout];
                [self.carWorkspace.view layoutIfNeeded];
            }
            if (self.carWazeBubble) {
                self.carWazeBubble.dockOnRightEdge = dockRight;
                self.carWazeBubble.externalScreenSize = fullSize;
                self.carWazeBubble.externalVisibleRect = visRect;
                [self.carWazeBubble refreshAppearanceAndPositionInSuperviewAnimated:NO];
            }
            [self syncCarRootWindowVisibility];
        }
    } else {
        // Off-screen USB PC Head-Unit Simulator mode (-3000, -3000): direct subview without rootViewController
        // so UIWindowScene never collapses or clamps carWorkspace.view.bounds!
        self.isConnectedToExternalCarPlay = [screenID isEqualToString:@"HEADUNIT_USB_SIM"];
        [self syncAppleMusicGuardDarwinState];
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
            offWin.backgroundColor = [UIColor clearColor];
            offWin.clipsToBounds = NO;
            offWin.hidden = NO;
            self.offscreenHeadUnitWindow = offWin;
        }
        self.offscreenHeadUnitWindow.frame = CGRectMake(-3000.0, -3000.0, contentFrame.size.width, contentFrame.size.height);
        if (self.carWorkspace.view.superview != self.offscreenHeadUnitWindow) {
            [self.carWorkspace willMoveToParentViewController:nil];
            [self.carWorkspace.view removeFromSuperview];
            [self.carWorkspace removeFromParentViewController];
            [self.offscreenHeadUnitWindow addSubview:self.carWorkspace.view];
        }
        self.carWorkspace.view.autoresizingMask = UIViewAutoresizingNone;
        self.carWorkspace.view.hidden = NO;
        self.carWorkspace.view.frame = CGRectMake(0, 0, contentFrame.size.width, contentFrame.size.height);
        [self.carWorkspace.view setNeedsLayout];
        [self.carWorkspace.view layoutIfNeeded];
    }

    // Wireless CarPlay Auto-Resume within 300s OR Auto-Open respecting user's persisted 1-Screen / 2-Screen mode!
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (isNewWorkspace && !self.bootAutoOpenSuppressed) {
        if ([CAPrefs shared].wirelessAutoResume && self.savedOverlayVisible && (now - self.savedSnapshotAt) <= 300.0) {
            self.overlayVisible = YES;
            [self syncCarRootWindowVisibility];
            if (self.savedMode == CAWorkspaceModeSplitScreen) {
                CALogInfo(@"CARPLAY", @"[WIRELESS RESUME] Auto-restoring Split-Screen %@ + %@",
                          self.savedLeftBundleID, self.savedRightBundleID);
                [self.carWorkspace openSplitScreenWithLeft:self.savedLeftBundleID right:self.savedRightBundleID];
            } else if (self.savedMode == CAWorkspaceModeSingleApp && self.savedSingleBundleID.length) {
                CALogInfo(@"CARPLAY", @"[WIRELESS RESUME] Auto-restoring Single-App %@", self.savedSingleBundleID);
                [self.carWorkspace openSingleApp:self.savedSingleBundleID];
            }
        } else if (carCAD != nil && [CAPrefs shared].autoOpenSplitOnConnect) {
            self.overlayVisible = YES;
            [self syncCarRootWindowVisibility];
            if ([CAPrefs shared].restoreLastLayout && [CAPrefs shared].lastWorkspaceMode == 1) {
                NSString *singleBid = [CAPrefs shared].lastSingleBundleID ?: [CAPrefs shared].leftBundleID;
                CALogInfo(@"CARPLAY", @"[AUTO-OPEN] Restoring persisted 1-Screen mode on CarPlay connect: %@", singleBid);
                [self.carWorkspace openSingleApp:singleBid];
            } else {
                CALogInfo(@"CARPLAY", @"[AUTO-SPLIT] Auto-opening Split-Screen on CarPlay connect: %@ + %@",
                          [CAPrefs shared].leftBundleID, [self.carWorkspace preferredMapBundleID]);
                [self.carWorkspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID
                                                     right:[self.carWorkspace preferredMapBundleID]];
            }
        }
    }

    [self syncCarRootWindowVisibility];
    [self broadcastStateToCarPlayApp];
    [self suppressUnsolicitedAppleMusicIfNeeded];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self syncMapBackgroundKeepAlive];
        [self suppressUnsolicitedAppleMusicIfNeeded];
    });
}

- (void)queryMediaRemotePlayingStateForCameraBorrow {
    static void (*sMRGetStateFn)(dispatch_queue_t, void (^)(unsigned int)) = NULL;
    static void (*sMRGetAppPIDFn)(dispatch_queue_t, void (^)(int)) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        sMRGetStateFn = (void (*)(dispatch_queue_t, void (^)(unsigned int)))dlsym(RTLD_DEFAULT, "MRMediaRemoteGetNowPlayingApplicationPlaybackState");
        sMRGetAppPIDFn = (void (*)(dispatch_queue_t, void (^)(int)))dlsym(RTLD_DEFAULT, "MRMediaRemoteGetNowPlayingApplicationPID");
    });
    if (sMRGetStateFn) {
        sMRGetStateFn(dispatch_get_main_queue(), ^(unsigned int state) {
            if (!self.carScreenTemporarilyUnavailable) return;
            // kMRPlaybackStatePlaying == 1
            if (state == 1) {
                if (sMRGetAppPIDFn) {
                    sMRGetAppPIDFn(dispatch_get_main_queue(), ^(int npPid) {
                        NSString *npBid = [self bundleIdentifierForRunningPID:npPid];
                        if ([npBid isEqualToString:@"com.apple.Music"] && !self.userAllowedAppleMusicThisSession) return;
                        self.shouldAutoResumeMediaOnScreenReturn = YES;
                        if (npBid.length) [self.mediaBundlesToResumeOnReturn addObject:npBid];
                        CALogInfo(@"CARPLAY", @"[VF8-CAMERA] MediaRemote confirmed NowPlaying state=Playing (%@ pid=%d) at camera open.",
                                  npBid ?: @"media", npPid);
                    });
                } else {
                    self.shouldAutoResumeMediaOnScreenReturn = YES;
                    CALogInfo(@"CARPLAY", @"[VF8-CAMERA] MediaRemote confirmed NowPlaying state=Playing at camera open.");
                }
            }
        });
    }
}

- (void)sendMediaRemotePlayIfNowPlayingMatchesTargets:(NSSet<NSString *> *)targets {
    if (!targets.count || self.carScreenTemporarilyUnavailable || !self.overlayVisible) return;
    static void (*sMRGetStateFn)(dispatch_queue_t, void (^)(unsigned int)) = NULL;
    static void (*sMRGetAppPIDFn)(dispatch_queue_t, void (^)(int)) = NULL;
    static Boolean (*sMRSendCmdFn)(unsigned int, CFDictionaryRef) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        sMRGetStateFn = (void (*)(dispatch_queue_t, void (^)(unsigned int)))dlsym(RTLD_DEFAULT, "MRMediaRemoteGetNowPlayingApplicationPlaybackState");
        sMRGetAppPIDFn = (void (*)(dispatch_queue_t, void (^)(int)))dlsym(RTLD_DEFAULT, "MRMediaRemoteGetNowPlayingApplicationPID");
        sMRSendCmdFn = (Boolean (*)(unsigned int, CFDictionaryRef))dlsym(RTLD_DEFAULT, "MRMediaRemoteSendCommand");
    });
    if (!sMRGetStateFn || !sMRGetAppPIDFn || !sMRSendCmdFn) return;

    sMRGetStateFn(dispatch_get_main_queue(), ^(unsigned int state) {
        if (state == 1 /* already Playing */ || self.carScreenTemporarilyUnavailable || !self.overlayVisible) return;
        sMRGetAppPIDFn(dispatch_get_main_queue(), ^(int npPid) {
            if (npPid <= 1 || self.carScreenTemporarilyUnavailable || !self.overlayVisible) return;
            NSString *npBid = [self bundleIdentifierForRunningPID:npPid];
            // STRICT SAFETY INVARIANT: ONLY fire MRMediaRemoteSendCommand(kMRPlay) when NowPlaying PID
            // belongs to a currently hosted/armed target media app — NEVER com.apple.Music!
            if (!npBid.length || [npBid isEqualToString:@"com.apple.Music"] || ![targets containsObject:npBid]) {
                return;
            }
            sMRSendCmdFn(0 /* kMRPlay */, NULL);
            CALogInfo(@"CARPLAY", @"[VF8-CAMERA] Sent PID-verified MRMediaRemoteSendCommand(kMRPlay) to %@ (pid=%d, prevState=%u).",
                      npBid, npPid, state);
        });
    });
}

- (void)noteClientMediaWasPlayingBeforeBorrow:(NSString *)bundleID {
    if (!bundleID.length) return;
    self.shouldAutoResumeMediaOnScreenReturn = YES;
    [self.mediaBundlesToResumeOnReturn addObject:bundleID];
    CALogInfo(@"CARPLAY", @"[VF8-CAMERA] Client %@ reported active video/audio playback prior to car camera borrow — armed auto-resume.", bundleID);
}

- (void)recoverPresentersAndMediaAfterCarCameraReturn {
    if (!self.overlayVisible || !self.carWorkspace) return;
    [self unblankDisplayPipelineIfLockedAndActive];
    [self syncBackgroundMapFreezeState];

    NSArray<NSString *> *visibleMedia = [self.carWorkspace currentlyVisibleMediaBundleIDs];
    NSSet<NSString *> *explicitTargets = [self.mediaBundlesToResumeOnReturn copy];
    BOOL mrNeedsPlay = self.shouldAutoResumeMediaOnScreenReturn;

    self.shouldAutoResumeMediaOnScreenReturn = NO;
    [self.mediaBundlesToResumeOnReturn removeAllObjects];
    [self.frozenBackgroundNavBids removeAllObjects];
    [self refreshThreadSafeHostedSnapshot];
    [[CAIPCBridge shared] sendKeyboardCommand:@"CARPLAY_EXIT" toBundleID:@"com.apple.Maps"];
    [[CAIPCBridge shared] sendKeyboardCommand:@"CARPLAY_EXIT" toBundleID:@"com.waze.iphone"];
    [[CAIPCBridge shared] sendKeyboardCommand:@"CARPLAY_EXIT" toBundleID:@"com.google.Maps"];
    [self reblankDisplayPipelineIfLockedAndIdle];

    NSMutableOrderedSet<NSString *> *allMediaTargets = [NSMutableOrderedSet orderedSetWithArray:(visibleMedia ?: @[])];
    if (explicitTargets.count) {
        [allMediaTargets addObjectsFromArray:explicitTargets.allObjects];
    }
    [allMediaTargets removeObject:@"com.apple.Music"];

    CALogInfo(@"CARPLAY", @"[VF8-CAMERA] CarPlay screen returned from car camera — refreshing scene presenters & resuming media (mrPlay=%d, visibleMedia=%@)",
              mrNeedsPlay, [allMediaTargets.array componentsJoinedByString:@","]);

    [self.carWorkspace refreshHostedPresentersAfterScreenReturn];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.overlayVisible && self.carWorkspace && !self.carScreenTemporarilyUnavailable) {
            [self.carWorkspace refreshHostedPresentersAfterScreenReturn];
        }
    });

    if (allMediaTargets.count == 0) return;

    if (mrNeedsPlay) {
        self.lastCameraResumeAttemptAt = [[NSDate date] timeIntervalSince1970];
        self.lastCameraResumeTargets = [allMediaTargets.array copy];
    }

    NSSet<NSString *> *targetSet = [NSSet setWithArray:allMediaTargets.array];
    NSString *clientCmd = mrNeedsPlay ? @"MEDIA_CAR_RETURN|FORCE" : @"MEDIA_CAR_RETURN";

    NSArray<NSNumber *> *delays = @[@(0.25), @(0.95), @(1.85)];
    for (NSUInteger i = 0; i < delays.count; i++) {
        NSTimeInterval d = [delays[i] doubleValue];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.carScreenTemporarilyUnavailable || !self.overlayVisible) return;
            for (NSString *bid in allMediaTargets) {
                [[CAIPCBridge shared] sendKeyboardCommand:clientCmd toBundleID:bid];
            }
            if (mrNeedsPlay) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [self sendMediaRemotePlayIfNowPlayingMatchesTargets:targetSet];
                });
            }
        });
    }
}

#pragma mark - Cross-Process IPC Actions from com.apple.CarPlayApp

- (void)handleCarPlayConnectWithContentFrame:(CGRect)contentFrame
                              fullScreenSize:(CGSize)fullSize
                                   dockRight:(BOOL)dockRight
                                    wireless:(BOOL)wireless
                                    screenID:(NSString *)screenID {
    self.detachedDueToScreenUnavailable = NO;
    [self handleCarPlayAttachWithContentFrame:contentFrame
                               fullScreenSize:fullSize
                                    dockRight:dockRight
                                     wireless:wireless
                                     screenID:screenID];
}

- (void)handleCarPlayAttachWithContentFrame:(CGRect)contentFrame
                             fullScreenSize:(CGSize)fullSize
                                  dockRight:(BOOL)dockRight
                                   wireless:(BOOL)wireless
                                   screenID:(NSString *)screenID {
    // Ignore passive layout CP_ATTACH packets that arrive after 60s grace detached while CarPlay screen is still unavailable!
    if (self.detachedDueToScreenUnavailable && ![screenID isEqualToString:@"HEADUNIT_USB_SIM"]) {
        CALogInfo(@"CARPLAY", @"[IDLE-GUARD] Ignored passive CP_ATTACH while CarPlay screen remains unavailable (prevents parked Waze/YouTube relaunch).");
        return;
    }
    BOOL returningFromCamera = self.carScreenTemporarilyUnavailable;
    self.carScreenTemporarilyUnavailable = NO;
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    if (returningFromCamera) {
        [self recoverPresentersAndMediaAfterCarCameraReturn];
    }
}

- (void)handleCarPlayScreenReturnWithContentFrame:(CGRect)contentFrame
                                   fullScreenSize:(CGSize)fullSize
                                        dockRight:(BOOL)dockRight
                                         wireless:(BOOL)wireless
                                         screenID:(NSString *)screenID {
    self.detachedDueToScreenUnavailable = NO;
    self.carScreenTemporarilyUnavailable = NO;
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    [self recoverPresentersAndMediaAfterCarCameraReturn];
}

- (void)handleCarPlayOpenBundleID:(NSString *)bundleID
                     contentFrame:(CGRect)contentFrame
                   fullScreenSize:(CGSize)fullSize
                        dockRight:(BOOL)dockRight
                         wireless:(BOOL)wireless
                         screenID:(NSString *)screenID {
    if (!bundleID.length) return;
    self.detachedDueToScreenUnavailable = NO;
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    if (!self.carWorkspace) return;

    BOOL wasVisible = self.overlayVisible;
    self.overlayVisible = YES;
    [self syncCarRootWindowVisibility];
    [self.carWorkspace.view setNeedsLayout];
    [self.carWorkspace.view layoutIfNeeded];

    // If Split-Screen is ALREADY visible on screen and user taps an app in the CarPlay Dock:
    // - Tapping a Map app (Waze / Google Maps) switches the Map pane to that Map app!
    // - Tapping a Media app (YouTube / Safari / VidHub) switches the Media pane to that app!
    // If overlay was hidden (user tapped an icon on CarPlay Home), open that app directly!
    if (wasVisible && self.carWorkspace.mode == CAWorkspaceModeSplitScreen) {
        if ([CAPrefs isNavigationBundleID:bundleID]) {
            [self.carWorkspace selectAndApplyPreferredMapBundleID:bundleID];
        } else {
            NSString *mapPane = [CAPrefs isNavigationBundleID:self.carWorkspace.rightBundleID]
                ? self.carWorkspace.rightBundleID
                : ([CAPrefs isNavigationBundleID:self.carWorkspace.leftBundleID]
                   ? self.carWorkspace.leftBundleID : [self.carWorkspace preferredMapBundleID]);
            [self.carWorkspace openSplitScreenWithLeft:bundleID right:mapPane];
        }
    } else {
        [self.carWorkspace openSingleApp:bundleID];
    }
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)handleCarPlayOpenSplitWithBundleID:(NSString *)bundleID
                              contentFrame:(CGRect)contentFrame
                            fullScreenSize:(CGSize)fullSize
                                 dockRight:(BOOL)dockRight
                                  wireless:(BOOL)wireless
                                  screenID:(NSString *)screenID {
    if (!bundleID.length) return;
    self.detachedDueToScreenUnavailable = NO;
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    if (!self.carWorkspace) return;

    self.overlayVisible = YES;
    [self syncCarRootWindowVisibility];
    [self.carWorkspace.view setNeedsLayout];
    [self.carWorkspace.view layoutIfNeeded];

    if ([CAPrefs isNavigationBundleID:bundleID]) {
        [[CAPrefs shared] selectPreferredMapBundleID:bundleID];
        NSString *mediaBid = [CAPrefs shared].leftBundleID;
        if ([mediaBid isEqualToString:bundleID] || [CAPrefs isNavigationBundleID:mediaBid]) {
            mediaBid = @"com.google.ios.youtube";
        }
        [self.carWorkspace openSplitScreenWithLeft:mediaBid right:bundleID];
    } else {
        [self.carWorkspace openSplitScreenWithLeft:bundleID right:[self.carWorkspace preferredMapBundleID]];
    }
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)handleCarPlayToggleSplitWithContentFrame:(CGRect)contentFrame
                                  fullScreenSize:(CGSize)fullSize
                                       dockRight:(BOOL)dockRight
                                        wireless:(BOOL)wireless
                                        screenID:(NSString *)screenID {
    self.detachedDueToScreenUnavailable = NO;
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    if (!self.carWorkspace) return;

    if (!self.overlayVisible) {
        self.overlayVisible = YES;
        [self syncCarRootWindowVisibility];
        [self.carWorkspace.view setNeedsLayout];
        [self.carWorkspace.view layoutIfNeeded];
        NSString *rBid = [[CAAppLauncher shared] isAppInstalled:[CAPrefs shared].rightBundleID]
            ? [CAPrefs shared].rightBundleID : [self.carWorkspace preferredMapBundleID];
        [self.carWorkspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID right:rBid];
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

- (void)handleCarPlayPresentQuickPickerWithContentFrame:(CGRect)contentFrame
                                         fullScreenSize:(CGSize)fullSize
                                              dockRight:(BOOL)dockRight
                                               wireless:(BOOL)wireless
                                               screenID:(NSString *)screenID {
    self.detachedDueToScreenUnavailable = NO;
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    if (!self.carWorkspace) return;

    if (!self.overlayVisible) {
        self.overlayVisible = YES;
        [self syncCarRootWindowVisibility];
        [self.carWorkspace.view setNeedsLayout];
        [self.carWorkspace.view layoutIfNeeded];
        if (self.carWorkspace.mode == CAWorkspaceModeHomeGrid) {
            [self.carWorkspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID
                                                 right:[self.carWorkspace preferredMapBundleID]];
        }
    }
    [self.carWorkspace presentInlineAppPickerMenu];
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)handleCarPlayHomeOrHide {
    if (!self.overlayVisible) return;
    self.telemetryBootstrapGen++;
    [self.carWorkspace dismissInlinePicker];
    [self.carWorkspace hideOnCarKeyboardForBundleID:nil];
    if (self.carWorkspace.isCinemaFullscreenActive) {
        [self.carWorkspace setCinemaFullscreenActive:NO animated:NO];
    }
    self.overlayVisible = NO;

    // Collect any navigation apps used so we can shut them down cleanly when Bubble is OFF (zero parked GPS drain!)
    NSMutableSet<NSString *> *navToClose = [self.navAppsUsedInCarPlaySession mutableCopy] ?: [NSMutableSet set];
    if (self.carWorkspace) {
        if ([CAPrefs isNavigationBundleID:self.carWorkspace.leftBundleID]) [navToClose addObject:self.carWorkspace.leftBundleID];
        if ([CAPrefs isNavigationBundleID:self.carWorkspace.rightBundleID]) [navToClose addObject:self.carWorkspace.rightBundleID];
        if ([CAPrefs isNavigationBundleID:self.carWorkspace.activeSingleBundleID]) [navToClose addObject:self.carWorkspace.activeSingleBundleID];
        // Release foreground hosted scenes immediately so YouTube & Waze drop to 0% GPU while on CarPlay Home!
        [self.carWorkspace teardownAllHostedScenesAndRestore:YES];
        [self.carWorkspace showHomeGrid];
    }

    if (![CADeskSimulatorManager shared].isPresentingSimulator &&
        ![CAPrefs shared].wazeKeepAliveBackground &&
        [CAPrefs shared].bubbleDisplayMode == 0) {
        for (NSString *navBid in navToClose) {
            if ([[CAAppLauncher shared] isProcessRunningForBundleID:navBid]) {
                [[CAAppLauncher shared] closeAppOnCarPlayDetach:navBid];
            }
        }
        [self.navAppsUsedInCarPlaySession removeAllObjects];
    }

    [self syncCarRootWindowVisibility];
    [self syncMapBackgroundKeepAlive];
    [self reblankDisplayPipelineIfLockedAndIdle];
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
    CALogInfo(@"CARPLAY", @"Hid CarAir workspace to native CarPlay Home (released hosted scenes, bubbleMode=%ld).",
              (long)[CAPrefs shared].bubbleDisplayMode);
}

#pragma mark - Left CarPlay Dock Full-Screen & Client Fullscreen Request Actions

- (void)handleCarPlayEnterFullWithContentFrame:(CGRect)contentFrame
                                fullScreenSize:(CGSize)fullSize
                                     dockRight:(BOOL)dockRight
                                      wireless:(BOOL)wireless
                                      screenID:(NSString *)screenID {
    self.detachedDueToScreenUnavailable = NO;
    [self ensureWorkspaceAndMountingWithContentFrame:contentFrame
                                      fullScreenSize:fullSize
                                           dockRight:dockRight
                                            wireless:wireless
                                            screenID:screenID];
    if (!self.carWorkspace) return;
    self.overlayVisible = YES;
    [self.carWorkspace dismissInlinePicker];
    NSString *targetBid = nil;
    if (self.carWorkspace.mode == CAWorkspaceModeSingleApp && self.carWorkspace.activeSingleBundleID.length) {
        targetBid = self.carWorkspace.activeSingleBundleID;
    } else if (self.carWorkspace.mode == CAWorkspaceModeSplitScreen && self.carWorkspace.leftBundleID.length) {
        targetBid = ![CAPrefs isNavigationBundleID:self.carWorkspace.leftBundleID]
            ? self.carWorkspace.leftBundleID : self.carWorkspace.rightBundleID;
    }
    if (!targetBid.length) {
        targetBid = [CAPrefs shared].preferredCinemaBundleID ?: ([CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube");
    }
    [self.carWorkspace openCinemaFullscreenWithApp:targetBid];
    [self syncCarRootWindowVisibility];
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)handleClientRequestedFullscreen:(BOOL)fullscreen forBundleID:(NSString *)bundleID {
    if (!bundleID.length) return;
    if (self.overlayVisible && self.carWorkspace &&
        self.carWorkspace.mode == CAWorkspaceModeSingleApp &&
        [self.carWorkspace.activeSingleBundleID isEqualToString:bundleID]) {
        if (self.carWorkspace.isCinemaFullscreenActive != fullscreen) {
            CALogInfo(@"CARPLAY", @"Client %@ requested video fullscreen=%d in 1-Screen mode -> expanding over toolbars with Back button.",
                      bundleID, fullscreen);
            [self.carWorkspace setCinemaFullscreenActive:fullscreen animated:YES];
            [self syncCarRootWindowVisibility];
        }
    }
    if ([CADeskSimulatorManager shared].isPresentingSimulator &&
        [CADeskSimulatorManager shared].deskWorkspace &&
        [CADeskSimulatorManager shared].deskWorkspace.mode == CAWorkspaceModeSingleApp &&
        [[CADeskSimulatorManager shared].deskWorkspace.activeSingleBundleID isEqualToString:bundleID]) {
        [[CADeskSimulatorManager shared].deskWorkspace setCinemaFullscreenActive:fullscreen animated:YES];
    }
}

#pragma mark - On-Car Touch Keyboard Routing

- (void)handleClientTextInputDidFocusForBundleID:(NSString *)bundleID currentText:(NSString *)text {
    if (!bundleID.length || ![CAPrefs shared].onCarKeyboardEnabled) return;
    if (self.overlayVisible && self.carWorkspace && [self.carWorkspace isBundleIDCurrentlyVisible:bundleID]) {
        [self.carWorkspace showOnCarKeyboardForBundleID:bundleID previewText:text];
    }
    if ([CADeskSimulatorManager shared].isPresentingSimulator &&
        [[CADeskSimulatorManager shared].deskWorkspace isBundleIDCurrentlyVisible:bundleID]) {
        [[CADeskSimulatorManager shared].deskWorkspace showOnCarKeyboardForBundleID:bundleID previewText:text];
    }
}

- (void)handleClientTextInputDidChangeForBundleID:(NSString *)bundleID currentText:(NSString *)text {
    if (self.carWorkspace) {
        [self.carWorkspace updateOnCarKeyboardPreviewForBundleID:bundleID text:text];
    }
    if ([CADeskSimulatorManager shared].deskWorkspace) {
        [[CADeskSimulatorManager shared].deskWorkspace updateOnCarKeyboardPreviewForBundleID:bundleID text:text];
    }
}

- (void)handleClientTextInputDidBlurForBundleID:(NSString *)bundleID {
    if (self.carWorkspace) {
        [self.carWorkspace hideOnCarKeyboardForBundleID:bundleID];
    }
    if ([CADeskSimulatorManager shared].deskWorkspace) {
        [[CADeskSimulatorManager shared].deskWorkspace hideOnCarKeyboardForBundleID:bundleID];
    }
}

#pragma mark - Wireless Grace & Session Teardown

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
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    self.carScreenTemporarilyUnavailable = YES;
    self.carScreenUnavailableSince = now;

    if (self.overlayVisible && self.carWorkspace) {
        NSArray<NSString *> *mediaBids = [self.carWorkspace currentlyVisibleMediaBundleIDs];
        // Handle VinFast VF8 pausing audio 300-500ms BEFORE delivering CP_UNAVAILABLE, AND back-to-back VF8
        // camera flicker (2nd CP_UNAVAILABLE arriving within 6s of the previous return before resume completed!)
        BOOL recentPlay   = self.nowPlayingIsCurrentlyPlaying || ((now - self.lastConfirmedMediaPlayingAt) <= 12.0);
        BOOL recentPause  = ((now - self.lastMediaTransitionedToPausedAt) <= 10.0);
        BOOL recentReturn = ((now - self.lastCameraResumeAttemptAt) <= 6.0 && self.lastCameraResumeTargets.count > 0);
        CAMediaTelemetryState *mt = [CAIPCBridge shared].latestMediaTelemetry;
        BOOL telemetryLive = (mt && mt.isPlaying && (now - mt.updatedAt) <= 10.0 && ![mt.bundleID isEqualToString:@"com.apple.Music"]);

        if ((recentPlay || recentPause || recentReturn || telemetryLive) &&
            (mediaBids.count > 0 || self.lastCameraResumeTargets.count > 0)) {
            self.shouldAutoResumeMediaOnScreenReturn = YES;
            for (NSString *bid in mediaBids) {
                if (![bid isEqualToString:@"com.apple.Music"]) [self.mediaBundlesToResumeOnReturn addObject:bid];
            }
            if (recentReturn) {
                for (NSString *bid in self.lastCameraResumeTargets) {
                    if (![bid isEqualToString:@"com.apple.Music"]) [self.mediaBundlesToResumeOnReturn addObject:bid];
                }
            }
            CALogInfo(@"CARPLAY", @"[VF8-CAMERA] Armed auto-resume on camera borrow (live=%d, recentPause=%d, flickerCarry=%d, tele=%d, targets=%@).",
                      recentPlay, recentPause, recentReturn, telemetryLive,
                      [self.mediaBundlesToResumeOnReturn.allObjects componentsJoinedByString:@","]);
        }

        [self queryMediaRemotePlayingStateForCameraBorrow];
        for (NSString *bid in mediaBids) {
            [[CAIPCBridge shared] sendKeyboardCommand:@"MEDIA_CAR_BORROW" toBundleID:bid];
        }
    }

    if ([CAPrefs shared].wirelessAutoResume) {
        [self cancelWirelessGraceTimer];
        [self refreshThreadSafeHostedSnapshot];
        [self reblankDisplayPipelineIfLockedAndIdle];
        CALogWarn(@"CARPLAY", @"CarPlay screen unavailable (car camera / borrow, wireless=%d) — holding scenes & arming media resume for 60s grace...",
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
    CALogInfo(@"CARPLAY", @"60s Wireless CarPlay grace window expired — detaching CarAir CarPlay session & holding idle guard until screen returns.");
    [self handleCarPlayDetach];
    self.detachedDueToScreenUnavailable = YES;
}

- (void)teardownCarDisplayWindowsOnly {
    if (self.carWazeBubble) {
        self.carWazeBubble.hostTightWindow = nil;
        [self.carWazeBubble removeFromSuperview];
        self.carWazeBubble = nil;
    }
    if (self.carWorkspace) {
        [self.carWorkspace.view removeFromSuperview];
    }
    if (self.carRootWindow) {
        self.carRootWindow.hidden = YES;
        self.carRootWindow = nil;
    }
    self.externalCarDisplayConfig = nil;
    self.mountedCarDisplayKey = nil;
}

- (void)handleCarPlayDetach {
    [self cancelWirelessGraceTimer];
    [self.parkedNavIdleTimer invalidate];
    self.parkedNavIdleTimer = nil;
    self.detachedDueToScreenUnavailable = NO;
    [self markCarPlaySessionGuardActive:NO];
    [self restorePhoneBrightnessIfNeeded];
    [self snapshotActiveSessionForWirelessResume];

    CALogInfo(@"CARPLAY", @"Detaching CarAir CarPlay session and restoring hosted phone scenes.");
    self.overlayVisible = NO;
    self.isConnectedToExternalCarPlay = NO;
    self.isWirelessSession = NO;
    self.userAllowedAppleMusicThisSession = NO;
    [self syncAppleMusicGuardDarwinState];
    self.currentScreenID = nil;
    self.bootAutoOpenSuppressed = NO;
    self.carScreenTemporarilyUnavailable = NO;
    self.shouldAutoResumeMediaOnScreenReturn = NO;
    self.nowPlayingIsCurrentlyPlaying = NO;
    self.lastCameraResumeAttemptAt = 0;
    self.lastCameraResumeTargets = nil;
    self.telemetryBootstrapGen++;
    [self.mediaBundlesToResumeOnReturn removeAllObjects];
    [self.frozenBackgroundNavBids removeAllObjects];
    [self refreshThreadSafeHostedSnapshot];
    [[CAIPCBridge shared] sendKeyboardCommand:@"CARPLAY_EXIT" toBundleID:@"com.apple.Maps"];
    [[CAIPCBridge shared] sendKeyboardCommand:@"CARPLAY_EXIT" toBundleID:@"com.waze.iphone"];
    [[CAIPCBridge shared] sendKeyboardCommand:@"CARPLAY_EXIT" toBundleID:@"com.google.Maps"];
    [self reblankDisplayPipelineIfLockedAndIdle];

    if (![CADeskSimulatorManager shared].isPresentingSimulator) {
        if (self.activeKeepAliveMapBid.length) {
            [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:self.activeKeepAliveMapBid];
            self.activeKeepAliveMapBid = nil;
        }
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:@"com.waze.iphone"];
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:@"com.google.Maps"];
        [[CAIPCBridge shared] setGPSFallbackActive:NO];
    }

    // Collect navigation apps used during this CarPlay session so they stop GPS cleanly on CarPlay exit
    NSMutableSet<NSString *> *navToClose = [self.navAppsUsedInCarPlaySession mutableCopy] ?: [NSMutableSet set];
    if (self.carWorkspace) {
        if ([CAPrefs isNavigationBundleID:self.carWorkspace.leftBundleID]) [navToClose addObject:self.carWorkspace.leftBundleID];
        if ([CAPrefs isNavigationBundleID:self.carWorkspace.rightBundleID]) [navToClose addObject:self.carWorkspace.rightBundleID];
        if ([CAPrefs isNavigationBundleID:self.carWorkspace.activeSingleBundleID]) [navToClose addObject:self.carWorkspace.activeSingleBundleID];
    }
    [self.navAppsUsedInCarPlaySession removeAllObjects];

    if (self.carWorkspace) {
        [self.carWorkspace teardownAllHostedScenesAndRestore:YES];
        [self.carWorkspace willMoveToParentViewController:nil];
        [self.carWorkspace.view removeFromSuperview];
        [self.carWorkspace removeFromParentViewController];
        self.carWorkspace = nil;
    }

    if (![CADeskSimulatorManager shared].isPresentingSimulator && ![CAPrefs shared].wazeKeepAliveBackground) {
        for (NSString *navBid in navToClose) {
            if ([[CAAppLauncher shared] isProcessRunningForBundleID:navBid]) {
                [[CAAppLauncher shared] closeAppOnCarPlayDetach:navBid];
            }
        }
    }

    [self teardownCarDisplayWindowsOnly];
    if (self.offscreenHeadUnitWindow) {
        self.offscreenHeadUnitWindow.hidden = YES;
        self.offscreenHeadUnitWindow = nil;
    }
    [self broadcastStateToCarPlayApp];
}

- (void)splitWorkspaceDidUpdateState:(CASplitWorkspaceViewController *)workspace {
    if (self.isConnectedToExternalCarPlay && workspace) {
        if (workspace.mode == CAWorkspaceModeSplitScreen) {
            if ([CAPrefs isNavigationBundleID:workspace.leftBundleID]) [self.navAppsUsedInCarPlaySession addObject:workspace.leftBundleID];
            if ([CAPrefs isNavigationBundleID:workspace.rightBundleID]) [self.navAppsUsedInCarPlaySession addObject:workspace.rightBundleID];
        } else if (workspace.mode == CAWorkspaceModeSingleApp && [CAPrefs isNavigationBundleID:workspace.activeSingleBundleID]) {
            [self.navAppsUsedInCarPlaySession addObject:workspace.activeSingleBundleID];
        }
    }
    [self syncCarRootWindowVisibility];
    [self syncMapBackgroundKeepAlive];
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)splitWorkspaceDidRequestMinimizeToCarHome:(__unused CASplitWorkspaceViewController *)workspace {
    [self handleCarPlayHomeOrHide];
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
