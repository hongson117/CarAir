#import "CACarPlayManager.h"
#import "CARightMenuView.h"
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
@property (nonatomic, strong, readwrite) CARightMenuView *carRightMenuBar;
@property (nonatomic, assign, readwrite, getter=isOverlayVisible) BOOL overlayVisible;
@property (nonatomic, assign, readwrite) BOOL isConnectedToExternalCarPlay;
@property (nonatomic, assign, readwrite) BOOL isWirelessSession;
@property (nonatomic, assign, readwrite) BOOL isDockOnRight;
@property (nonatomic, assign, readwrite) CGRect currentContentFrame;
@property (nonatomic, assign, readwrite) CGSize currentFullScreenSize;
@property (nonatomic, copy) NSString *currentScreenID;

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

+ (NSString *)sessionGuardPath {
    return CAJBPath(@"/var/mobile/Library/Preferences/com.carair.session_guard.plist");
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _currentContentFrame = CGRectMake(58, 0, 742, 480);
        _currentFullScreenSize = CGSizeMake(800, 480);
        _savedPhoneBrightness = -1.0;
        _mediaBundlesToResumeOnReturn = [NSMutableSet set];
    }
    return self;
}

- (BOOL)hasActiveCarPlayOrHeadUnitSession {
    return (self.isConnectedToExternalCarPlay || self.carRootWindow != nil || self.offscreenHeadUnitWindow != nil);
}

- (void)start {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_NOW);
        [self evaluateBootCrashLoopSafeguard];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleCarPlayConnectionNotification:)
                                                     name:@"CarPlayIsConnectedDidChange"
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handlePrefsChanged)
                                                     name:kCAPrefsChangedNotification
                                                   object:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self sendUDPToCarPlayApp:@"SB_QUERY_ATTACH"];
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
    NSString *pkt = [NSString stringWithFormat:@"SB_STATE|visible=%d|split=%d|mode=%ld",
                     self.overlayVisible ? 1 : 0,
                     isSplit ? 1 : 0,
                     (long)(self.carWorkspace ? self.carWorkspace.mode : 0)];
    [self sendUDPToCarPlayApp:pkt];
}

- (CGFloat)rightMenuBarWidth {
    return (self.currentContentFrame.size.height > 0 && self.currentContentFrame.size.height < 400.0) ? 38.0 : 44.0;
}

- (CGRect)rightMenuBarFrame {
    CGFloat menuW = [self rightMenuBarWidth];
    return CGRectMake(MAX(0.0, CGRectGetMaxX(self.currentContentFrame) - menuW),
                      self.currentContentFrame.origin.y,
                      menuW,
                      self.currentContentFrame.size.height);
}

- (BOOL)isCinemaFullMaxCurrentlyActive {
    return (self.overlayVisible &&
            self.carWorkspace != nil &&
            self.carWorkspace.mode == CAWorkspaceModeSingleApp &&
            self.carWorkspace.isCinemaFullscreenActive);
}

- (CGRect)effectiveCarWorkspaceFrame {
    if ([self isCinemaFullMaxCurrentlyActive] &&
        self.currentFullScreenSize.width > 200.0 &&
        self.currentFullScreenSize.height > 160.0) {
        // Default Normal Full-Screen: covers both Left CarPlay OEM toolbar and Right Menu Bar,
        // strictly bounded to visible CarPlay point dimensions (e.g. 437x322pt on VinFast VF8 — NEVER pixel size!).
        CGFloat maxW = self.currentFullScreenSize.width;
        CGFloat maxH = self.currentFullScreenSize.height;
        if (self.carRootWindow && self.carRootWindow.bounds.size.width > 200.0) {
            maxW = MIN(maxW, self.carRootWindow.bounds.size.width);
            maxH = MIN(maxH, self.carRootWindow.bounds.size.height);
        }
        return CGRectMake(0.0, 0.0, maxW, maxH);
    }
    CGFloat menuW = [self rightMenuBarWidth];
    return CGRectMake(self.currentContentFrame.origin.x,
                      self.currentContentFrame.origin.y,
                      MAX(140.0, self.currentContentFrame.size.width - menuW),
                      self.currentContentFrame.size.height);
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
    BOOL menuVis = self.isConnectedToExternalCarPlay && (self.carRightMenuBar != nil) && !cinemaFull;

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
            CGFloat menuW = [self rightMenuBarWidth];
            CGRect targetFrame = cinemaFull
                ? CGRectMake(0.0, 0.0, self.currentFullScreenSize.width, self.currentFullScreenSize.height)
                : CGRectMake(0.0, 0.0, MAX(140.0, self.currentContentFrame.size.width - menuW), self.currentContentFrame.size.height);
            self.offscreenHeadUnitWindow.frame = CGRectMake(-3000.0, -3000.0, targetFrame.size.width, targetFrame.size.height);
            self.carWorkspace.view.layer.cornerRadius = 0.0;
            if (!CGRectEqualToRect(self.carWorkspace.view.frame, targetFrame)) {
                self.carWorkspace.view.frame = targetFrame;
                [self.carWorkspace.view setNeedsLayout];
                [self.carWorkspace.view layoutIfNeeded];
            }
        }
    }
    if (self.carRightMenuBar) {
        self.carRightMenuBar.hidden = !menuVis;
        CGRect mf = [self rightMenuBarFrame];
        if (!CGRectEqualToRect(self.carRightMenuBar.frame, mf)) {
            self.carRightMenuBar.frame = mf;
        }
        [self.carRightMenuBar updateWithOverlayVisible:self.overlayVisible
                                         workspaceMode:(self.carWorkspace ? (NSInteger)self.carWorkspace.mode : 0)
                                      fullscreenActive:cinemaFull];
        if (menuVis && self.carRootWindow) {
            [self.carRootWindow bringSubviewToFront:self.carRightMenuBar];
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
        self.carRootWindow.hidden = !(self.overlayVisible || bubbleVis || menuVis);
    }
    if (![CADeskSimulatorManager shared].isPresentingSimulator) {
        [[CAIPCBridge shared] setGPSFallbackActive:(self.isConnectedToExternalCarPlay && bubbleVis)];
    }
}

- (void)handlePrefsChanged {
    NSString *prefMap = [CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone";
    [[CAIPCBridge shared] syncActiveMapBundleID:prefMap];
    if (![CAPrefs shared].wazeKeepAliveBackground) {
        NSArray<NSString *> *knownMaps = @[@"com.waze.iphone", @"com.google.Maps"];
        for (NSString *otherMap in knownMaps) {
            BOOL visibleNow = (self.overlayVisible && self.carWorkspace && [self.carWorkspace isBundleIDCurrentlyVisible:otherMap]);
            if (![otherMap isEqualToString:prefMap] && !visibleNow &&
                [[CAAppLauncher shared] isProcessRunningForBundleID:otherMap]) {
                [[CAAppLauncher shared] closeAppCompletely:otherMap];
            }
        }
    }
    [self syncCarRootWindowVisibility];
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
    NSString *desiredMap = (self.carWorkspace ? [self.carWorkspace preferredMapBundleID] : [CAPrefs shared].preferredMapBundleID);
    BOOL shouldKeep = [CAPrefs shared].enabled && [CAPrefs shared].wazeKeepAliveBackground && (self.carWorkspace != nil);

    if (self.activeKeepAliveMapBid.length &&
        (!shouldKeep || ![self.activeKeepAliveMapBid isEqualToString:desiredMap])) {
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:self.activeKeepAliveMapBid];
        self.activeKeepAliveMapBid = nil;
    }
    if (shouldKeep && desiredMap.length && !self.activeKeepAliveMapBid.length) {
        self.activeKeepAliveMapBid = desiredMap;
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:YES forBundleID:desiredMap];
    }
}

- (void)updateAutoDimPhoneState {
    [self.autoDimTimer invalidate];
    self.autoDimTimer = nil;

    if (self.isConnectedToExternalCarPlay && self.carRootWindow != nil && [CAPrefs shared].autoDimPhoneOnCarPlay) {
        self.autoDimTimer = [NSTimer scheduledTimerWithTimeInterval:10.0
                                                             target:self
                                                           selector:@selector(applyPhoneAutoDimNow)
                                                           userInfo:nil
                                                            repeats:NO];
    } else {
        [self restorePhoneBrightnessIfNeeded];
    }
}

- (void)applyPhoneAutoDimNow {
    self.autoDimTimer = nil;
    if (!self.isConnectedToExternalCarPlay || ![CAPrefs shared].autoDimPhoneOnCarPlay) return;
    UIScreen *mainScr = [UIScreen mainScreen];
    if (!mainScr) return;
    if (!self.didAutoDimPhone) {
        self.savedPhoneBrightness = mainScr.brightness;
        self.didAutoDimPhone = YES;
    }
    mainScr.brightness = 0.01;
    CALogInfo(@"CARPLAY", @"[AUTO-DIM] Dimmed unlocked iPhone brightness (saved=%.2f -> 0.01) while driving.", self.savedPhoneBrightness);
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
        // CRITICAL: NEVER overwrite fullSize (UIKit logical points from CarPlay.app, e.g. 437x322pt visible on VF8)
        // with carCAD.bounds (hardware physical pixels 1920x1080)! Only clamp once rootWin.bounds (640x360pt) is known.
        if (!resolvedKey.length) resolvedKey = screenID.length ? screenID : @"carDisplay";

        CGFloat dockEst = (contentFrame.size.height < 400.0) ? 45.0 : 58.0;
        CGRect visRect = contentFrame;
        if (dockRight) {
            visRect.size.width = MIN(fullSize.width - visRect.origin.x, visRect.size.width + dockEst);
        } else {
            CGFloat dx = MIN(visRect.origin.x, dockEst);
            visRect.origin.x -= dx;
            visRect.size.width += dx;
        }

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
                fullSize.width = MIN(fullSize.width, rootWin.bounds.size.width);
                fullSize.height = MIN(fullSize.height, rootWin.bounds.size.height);
                self.currentFullScreenSize = fullSize;
                if (CGRectGetMaxX(contentFrame) > fullSize.width) {
                    contentFrame.size.width = MAX(150.0, fullSize.width - contentFrame.origin.x);
                }
                if (CGRectGetMaxY(contentFrame) > fullSize.height) {
                    contentFrame.size.height = MAX(150.0, fullSize.height - contentFrame.origin.y);
                }
                self.currentContentFrame = contentFrame;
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

            // Mount permanent Right-Hand Quick Menu Bar (1 Màn / 2 Màn / Full / App / Xe)
            CARightMenuView *rightMenu = [[CARightMenuView alloc] initWithFrame:[self rightMenuBarFrame]];
            __weak typeof(self) weakSelf = self;
            rightMenu.onSelectSingleScreen = ^{ [weakSelf handleRightMenuSelectSingle]; };
            rightMenu.onSelectSplitScreen  = ^{ [weakSelf handleRightMenuSelectSplit]; };
            rightMenu.onSwapSplitPanes     = ^{ [weakSelf.carWorkspace swapSplitPanes]; };
            rightMenu.onSelectFullScreen   = ^{ [weakSelf handleRightMenuSelectFull]; };
            rightMenu.onOpenAppPicker      = ^{ [weakSelf handleRightMenuOpenAppPicker]; };
            rightMenu.onGoCarHome          = ^{ [weakSelf handleRightMenuGoCarHome]; };
            [rootWin addSubview:rightMenu];
            self.carRightMenuBar = rightMenu;

            CAWazeBubbleView *bubble = [[CAWazeBubbleView alloc] initWithFrame:CGRectMake(0, 0, 132, 48)];
            bubble.dockOnRightEdge = dockRight;
            bubble.hostTightWindow = nil;
            bubble.externalScreenSize = fullSize;
            bubble.externalVisibleRect = CGRectMake(visRect.origin.x, visRect.origin.y,
                                                    MAX(140.0, visRect.size.width - [self rightMenuBarWidth]),
                                                    visRect.size.height);
            bubble.onSingleTap = ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || !strongSelf.carWorkspace) return;
                if (!strongSelf.overlayVisible) {
                    strongSelf.overlayVisible = YES;
                    [strongSelf syncCarRootWindowVisibility];
                }
                [strongSelf.carWorkspace focusOrSplitWithPreferredMapApp];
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

            CALogInfo(@"CARPLAY", @"Mounted UIRootSceneWindow onto CarPlay CADisplay [%@]: cadPx=%@ winBounds=%@ visibleFull=%@ content=%@ wsFrame=%@ rightMenu=%@ dockRight=%d key=%@",
                      wireless ? @"WIRELESS AirPlay2" : @"USB WIRED",
                      NSStringFromCGRect(carCAD.bounds),
                      NSStringFromCGRect(rootWin.bounds),
                      NSStringFromCGSize(fullSize),
                      NSStringFromCGRect(contentFrame),
                      NSStringFromCGRect(self.carWorkspace.view.frame),
                      NSStringFromCGRect(rightMenu.frame),
                      dockRight,
                      resolvedKey);
        } else {
            if (self.carRootWindow.bounds.size.width > 200.0 && self.carRootWindow.bounds.size.height > 160.0) {
                fullSize.width = MIN(fullSize.width, self.carRootWindow.bounds.size.width);
                fullSize.height = MIN(fullSize.height, self.carRootWindow.bounds.size.height);
                self.currentFullScreenSize = fullSize;
                if (CGRectGetMaxX(contentFrame) > fullSize.width) {
                    contentFrame.size.width = MAX(150.0, fullSize.width - contentFrame.origin.x);
                }
                if (CGRectGetMaxY(contentFrame) > fullSize.height) {
                    contentFrame.size.height = MAX(150.0, fullSize.height - contentFrame.origin.y);
                }
                self.currentContentFrame = contentFrame;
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
                self.carWazeBubble.externalVisibleRect = CGRectMake(visRect.origin.x, visRect.origin.y,
                                                                    MAX(140.0, visRect.size.width - [self rightMenuBarWidth]),
                                                                    visRect.size.height);
                [self.carWazeBubble refreshAppearanceAndPositionInSuperviewAnimated:NO];
            }
            [self syncCarRootWindowVisibility];
        }
    } else {
        // Off-screen USB PC Head-Unit Simulator mode (-3000, -3000): direct subview without rootViewController
        // so UIWindowScene never collapses or clamps carWorkspace.view.bounds!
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

    // Wireless CarPlay Auto-Resume within 90s OR Auto-Open Split on Connect (guarded by Boot Crash-Loop Watchdog)
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (isNewWorkspace && !self.bootAutoOpenSuppressed) {
        if ([CAPrefs shared].wirelessAutoResume && self.savedOverlayVisible && (now - self.savedSnapshotAt) <= 90.0) {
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
            CALogInfo(@"CARPLAY", @"[AUTO-SPLIT] Auto-opening Split-Screen on CarPlay connect: %@ + %@",
                      [CAPrefs shared].leftBundleID, [self.carWorkspace preferredMapBundleID]);
            [self.carWorkspace openSplitScreenWithLeft:[CAPrefs shared].leftBundleID
                                                 right:[self.carWorkspace preferredMapBundleID]];
        }
    }

    [self syncCarRootWindowVisibility];
    [self broadcastStateToCarPlayApp];

    if ([CAPrefs shared].wazeKeepAliveBackground) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self syncMapBackgroundKeepAlive];
        });
    }
}

- (void)sendMediaRemotePlayIfAvailable {
    static Boolean (*sMRSendCommandFn)(unsigned int, CFDictionaryRef) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        sMRSendCommandFn = (Boolean (*)(unsigned int, CFDictionaryRef))dlsym(RTLD_DEFAULT, "MRMediaRemoteSendCommand");
    });
    if (sMRSendCommandFn) {
        Boolean sent = sMRSendCommandFn(0 /* kMRPlay */, NULL);
        CALogInfo(@"CARPLAY", @"[VF8-CAMERA] Dispatched system MRMediaRemoteSendCommand(kMRPlay) -> sent=%d", (int)sent);
    }
}

- (void)queryMediaRemotePlayingStateForCameraBorrow {
    static void (*sMRGetStateFn)(dispatch_queue_t, void (^)(unsigned int)) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        sMRGetStateFn = (void (*)(dispatch_queue_t, void (^)(unsigned int)))dlsym(RTLD_DEFAULT, "MRMediaRemoteGetNowPlayingApplicationPlaybackState");
    });
    if (sMRGetStateFn) {
        sMRGetStateFn(dispatch_get_main_queue(), ^(unsigned int state) {
            // kMRPlaybackStatePlaying == 1
            if (state == 1 && self.carScreenTemporarilyUnavailable) {
                self.shouldAutoResumeMediaOnScreenReturn = YES;
                CALogInfo(@"CARPLAY", @"[VF8-CAMERA] MediaRemote confirmed NowPlaying state=Playing at camera open.");
            }
        });
    }
}

- (void)noteClientMediaWasPlayingBeforeBorrow:(NSString *)bundleID {
    if (!bundleID.length) return;
    self.shouldAutoResumeMediaOnScreenReturn = YES;
    [self.mediaBundlesToResumeOnReturn addObject:bundleID];
    CALogInfo(@"CARPLAY", @"[VF8-CAMERA] Client %@ reported active video/audio playback prior to car camera borrow — armed auto-resume.", bundleID);
}

- (void)recoverPresentersAndMediaAfterCarCameraReturn {
    if (!self.overlayVisible || !self.carWorkspace) return;

    NSArray<NSString *> *visibleMedia = [self.carWorkspace currentlyVisibleMediaBundleIDs];
    NSSet<NSString *> *explicitTargets = [self.mediaBundlesToResumeOnReturn copy];
    BOOL mrNeedsPlay = self.shouldAutoResumeMediaOnScreenReturn;

    self.shouldAutoResumeMediaOnScreenReturn = NO;
    [self.mediaBundlesToResumeOnReturn removeAllObjects];

    CALogInfo(@"CARPLAY", @"[VF8-CAMERA] CarPlay screen returned from car camera — refreshing scene presenters & resuming media (mrPlay=%d, visibleMedia=%@)",
              mrNeedsPlay, [visibleMedia componentsJoinedByString:@","]);

    [self.carWorkspace refreshHostedPresentersAfterScreenReturn];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.overlayVisible && self.carWorkspace && !self.carScreenTemporarilyUnavailable) {
            [self.carWorkspace refreshHostedPresentersAfterScreenReturn];
        }
    });

    NSMutableOrderedSet<NSString *> *allMediaTargets = [NSMutableOrderedSet orderedSetWithArray:(visibleMedia ?: @[])];
    if (explicitTargets.count) {
        [allMediaTargets addObjectsFromArray:explicitTargets.allObjects];
    }
    if (allMediaTargets.count == 0 && !mrNeedsPlay) return;

    NSArray<NSNumber *> *delays = @[@(0.28), @(1.05), @(1.90)];
    for (NSUInteger i = 0; i < delays.count; i++) {
        NSTimeInterval d = [delays[i] doubleValue];
        BOOL sendSystemMR = (i == 0 && mrNeedsPlay);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.carScreenTemporarilyUnavailable || !self.overlayVisible) return;
            if (sendSystemMR) {
                [self sendMediaRemotePlayIfAvailable];
            }
            for (NSString *bid in allMediaTargets) {
                [[CAIPCBridge shared] sendKeyboardCommand:@"MEDIA_CAR_RETURN" toBundleID:bid];
            }
        });
    }
}

#pragma mark - Cross-Process IPC Actions from com.apple.CarPlayApp

- (void)handleCarPlayAttachWithContentFrame:(CGRect)contentFrame
                             fullScreenSize:(CGSize)fullSize
                                  dockRight:(BOOL)dockRight
                                   wireless:(BOOL)wireless
                                   screenID:(NSString *)screenID {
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
    [self.carWorkspace dismissInlinePicker];
    [self.carWorkspace hideOnCarKeyboardForBundleID:nil];
    if (self.carWorkspace.isCinemaFullscreenActive) {
        [self.carWorkspace setCinemaFullscreenActive:NO animated:NO];
    }
    self.overlayVisible = NO;
    [self syncCarRootWindowVisibility];
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
    CALogInfo(@"CARPLAY", @"Hid CarAir workspace view to reveal native CarPlay.app Home (Right Menu & Speed Bubble remain live).");
}

#pragma mark - Right-Hand CarPlay Quick Menu Actions (1 Màn / 2 Màn / Full / App / Xe)

- (void)handleRightMenuSelectSingle {
    if (!self.carWorkspace) return;
    self.overlayVisible = YES;
    [self.carWorkspace dismissInlinePicker];
    NSString *targetBid = nil;
    if (self.carWorkspace.mode == CAWorkspaceModeSingleApp && self.carWorkspace.activeSingleBundleID.length) {
        targetBid = self.carWorkspace.activeSingleBundleID;
    } else if (self.carWorkspace.mode == CAWorkspaceModeSplitScreen) {
        targetBid = ![CAPrefs isNavigationBundleID:self.carWorkspace.leftBundleID]
            ? self.carWorkspace.leftBundleID
            : (![CAPrefs isNavigationBundleID:self.carWorkspace.rightBundleID]
               ? self.carWorkspace.rightBundleID
               : self.carWorkspace.leftBundleID);
    }
    if (!targetBid.length) {
        targetBid = [CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube";
    }
    if (self.carWorkspace.isCinemaFullscreenActive) {
        [self.carWorkspace setCinemaFullscreenActive:NO animated:NO];
    }
    [self syncCarRootWindowVisibility];
    [self.carWorkspace openSingleApp:targetBid];
    if (self.carWorkspace.isCinemaFullscreenActive) {
        [self.carWorkspace setCinemaFullscreenActive:NO animated:NO];
    }
    [self syncCarRootWindowVisibility];
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)handleRightMenuSelectSplit {
    if (!self.carWorkspace) return;
    BOOL wasHidden = !self.overlayVisible;
    self.overlayVisible = YES;
    [self.carWorkspace dismissInlinePicker];
    [self syncCarRootWindowVisibility];
    if (self.carWorkspace.mode != CAWorkspaceModeSplitScreen || wasHidden) {
        NSString *leftBid = nil;
        if (self.carWorkspace.mode == CAWorkspaceModeSingleApp &&
            self.carWorkspace.activeSingleBundleID.length &&
            ![CAPrefs isNavigationBundleID:self.carWorkspace.activeSingleBundleID]) {
            leftBid = self.carWorkspace.activeSingleBundleID;
        } else {
            leftBid = self.carWorkspace.leftBundleID.length ? self.carWorkspace.leftBundleID : [CAPrefs shared].leftBundleID;
        }
        NSString *rightBid = [self.carWorkspace preferredMapBundleID];
        [self.carWorkspace openSplitScreenWithLeft:leftBid right:rightBid];
    }
    [self syncCarRootWindowVisibility];
    [self snapshotActiveSessionForWirelessResume];
    [self broadcastStateToCarPlayApp];
}

- (void)handleRightMenuSelectFull {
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

- (void)handleRightMenuOpenAppPicker {
    if (!self.carWorkspace) return;
    if (!self.overlayVisible) {
        self.overlayVisible = YES;
        [self syncCarRootWindowVisibility];
        if (self.carWorkspace.mode == CAWorkspaceModeHomeGrid) {
            [self.carWorkspace openSingleApp:([CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube")];
        }
    }
    [self.carWorkspace presentInlineAppPickerMenu];
    [self syncCarRootWindowVisibility];
    [self broadcastStateToCarPlayApp];
}

- (void)handleRightMenuGoCarHome {
    if (self.overlayVisible) {
        [self handleCarPlayHomeOrHide];
    }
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
    self.carScreenTemporarilyUnavailable = YES;
    self.carScreenUnavailableSince = [[NSDate date] timeIntervalSince1970];

    if (self.overlayVisible && self.carWorkspace) {
        [self queryMediaRemotePlayingStateForCameraBorrow];
        NSArray<NSString *> *mediaBids = [self.carWorkspace currentlyVisibleMediaBundleIDs];
        for (NSString *bid in mediaBids) {
            [[CAIPCBridge shared] sendKeyboardCommand:@"MEDIA_CAR_BORROW" toBundleID:bid];
        }
    }

    if ([CAPrefs shared].wirelessAutoResume) {
        [self cancelWirelessGraceTimer];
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
    CALogInfo(@"CARPLAY", @"60s Wireless CarPlay grace window expired — detaching CarAir CarPlay session.");
    [self handleCarPlayDetach];
}

- (void)teardownCarDisplayWindowsOnly {
    if (self.carRightMenuBar) {
        [self.carRightMenuBar removeFromSuperview];
        self.carRightMenuBar = nil;
    }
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
    [self markCarPlaySessionGuardActive:NO];
    [self restorePhoneBrightnessIfNeeded];
    [self snapshotActiveSessionForWirelessResume];

    CALogInfo(@"CARPLAY", @"Detaching CarAir CarPlay session and restoring hosted phone scenes.");
    self.overlayVisible = NO;
    self.isConnectedToExternalCarPlay = NO;
    self.isWirelessSession = NO;
    self.currentScreenID = nil;
    self.bootAutoOpenSuppressed = NO;
    self.carScreenTemporarilyUnavailable = NO;
    self.shouldAutoResumeMediaOnScreenReturn = NO;
    [self.mediaBundlesToResumeOnReturn removeAllObjects];

    if (![CADeskSimulatorManager shared].isPresentingSimulator) {
        if (self.activeKeepAliveMapBid.length) {
            [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:self.activeKeepAliveMapBid];
            self.activeKeepAliveMapBid = nil;
        }
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:@"com.waze.iphone"];
        [[CAAppLauncher shared] setBackgroundKeepAliveEnabled:NO forBundleID:@"com.google.Maps"];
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
        self.offscreenHeadUnitWindow = nil;
    }
    [self broadcastStateToCarPlayApp];
}

- (void)splitWorkspaceDidUpdateState:(__unused CASplitWorkspaceViewController *)workspace {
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
