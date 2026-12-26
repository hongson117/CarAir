#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <MediaPlayer/MediaPlayer.h>
#import <CoreLocation/CoreLocation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <notify.h>
#include <fcntl.h>
#include <dlfcn.h>
#include <errno.h>
#include <unistd.h>
#include <string.h>
#import "CALogger.h"
#import "CAPrefs.h"

static BOOL gIsBridgedClient = YES;
static BOOL gIsNavigationApp = NO;
static BOOL gIsWazeApp = NO;
static BOOL gIsYouTubeApp = NO;

static BOOL CAIsYouTubeIPadLayoutActiveNow(void) {
    if (!gIsYouTubeApp || !gIsBridgedClient || ![CAPrefs shared].enabled) return NO;
    static int sYTiPadTok = -1;
    if (sYTiPadTok == -1) {
        notify_register_check("com.carair.yt.ipad", &sYTiPadTok);
    }
    uint64_t val = 0;
    if (sYTiPadTok != -1) {
        notify_get_state(sYTiPadTok, &val);
    }
    return (val == 1);
}

static CGSize CAYouTubeIPadLogicalSizeNow(void) {
    static int sYTiPadSizeTok = -1;
    if (sYTiPadSizeTok == -1) {
        notify_register_check("com.carair.yt.ipad.size", &sYTiPadSizeTok);
    }
    uint64_t packed = 0;
    if (sYTiPadSizeTok != -1) {
        notify_get_state(sYTiPadSizeTok, &packed);
    }
    uint64_t w = (packed >> 16) & 0xFFFFULL;
    uint64_t h = packed & 0xFFFFULL;
    if (w >= 768 && w <= 1400 && h >= 480 && h <= 1000) {
        return CGSizeMake((CGFloat)w, (CGFloat)h);
    }
    return CGSizeMake(1007.0, 600.0);
}

typedef BOOL (*CAYTIsIPadIMP)(id, SEL);
static CAYTIsIPadIMP gOrigYTCommonUtilsIsIPadIMP = NULL;
static CAYTIsIPadIMP gOrigOGLMetricsIsIPadIMP = NULL;

static BOOL CAHookedYTCommonUtilsIsIPad(id self, SEL _cmd) {
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return YES;
    }
    return gOrigYTCommonUtilsIsIPadIMP ? gOrigYTCommonUtilsIsIPadIMP(self, _cmd) : NO;
}

static BOOL CAHookedOGLMetricsIsIPad(id self, SEL _cmd) {
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return YES;
    }
    return gOrigOGLMetricsIsIPadIMP ? gOrigOGLMetricsIsIPadIMP(self, _cmd) : NO;
}

static void CAInstallYouTubeIPadClassHooks(void) {
    static BOOL sInstalled = NO;
    if (sInstalled || !gIsYouTubeApp) return;
    sInstalled = YES;
    SEL isIPadSel = NSSelectorFromString(@"isIPad");
    BOOL hookedYT = NO, hookedOGL = NO;
    Class ytCls = objc_getClass("YTCommonUtils");
    if (ytCls) {
        Method m = class_getClassMethod(ytCls, isIPadSel);
        if (m) {
            gOrigYTCommonUtilsIsIPadIMP = (CAYTIsIPadIMP)method_setImplementation(m, (IMP)CAHookedYTCommonUtilsIsIPad);
            hookedYT = YES;
        }
    }
    Class oglCls = objc_getClass("OGLMetrics");
    if (oglCls) {
        Method m = class_getClassMethod(oglCls, isIPadSel);
        if (m) {
            gOrigOGLMetricsIsIPadIMP = (CAYTIsIPadIMP)method_setImplementation(m, (IMP)CAHookedOGLMetricsIsIPad);
            hookedOGL = YES;
        }
    }
    CALogInfo(@"CLIENT", @"[YT-IPAD] Installed YouTube iPad class hooks: YTCommonUtils.isIPad=%d OGLMetrics.isIPad=%d activeNow=%d",
              hookedYT, hookedOGL, CAIsYouTubeIPadLayoutActiveNow());
}

static UITraitCollection *CAYouTubeIPadTraitOverride(UITraitCollection *orig) {
    if (!orig) return orig;
    if (orig.userInterfaceIdiom == UIUserInterfaceIdiomPad &&
        orig.horizontalSizeClass == UIUserInterfaceSizeClassRegular &&
        orig.verticalSizeClass == UIUserInterfaceSizeClassRegular) {
        return orig;
    }
    static UITraitCollection *sPadTraits = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sPadTraits = [UITraitCollection traitCollectionWithTraitsFromCollections:@[
            [UITraitCollection traitCollectionWithUserInterfaceIdiom:UIUserInterfaceIdiomPad],
            [UITraitCollection traitCollectionWithHorizontalSizeClass:UIUserInterfaceSizeClassRegular],
            [UITraitCollection traitCollectionWithVerticalSizeClass:UIUserInterfaceSizeClassRegular]
        ]];
    });
    return [UITraitCollection traitCollectionWithTraitsFromCollections:@[orig, sPadTraits]];
}

static void CARecursiveNotifyTraitChange(UIViewController *vc) {
    if (!vc) return;
    @try {
        [vc traitCollectionDidChange:nil];
        if (vc.isViewLoaded && vc.view) {
            [vc.view traitCollectionDidChange:nil];
            [vc.view setNeedsLayout];
        }
    } @catch (__unused NSException *e) {}
    for (UIViewController *child in [vc.childViewControllers copy]) {
        CARecursiveNotifyTraitChange(child);
    }
    if (vc.presentedViewController && vc.presentedViewController.presentingViewController == vc) {
        CARecursiveNotifyTraitChange(vc.presentedViewController);
    }
}

static NSArray<UIWindow *> *CAAllAppWindows(void);

static void CARefreshYouTubeIPadLayoutOnMain(void) {
    if (!gIsYouTubeApp) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:UIDeviceOrientationDidChangeNotification
                                                            object:[UIDevice currentDevice]];
        for (UIWindow *w in CAAllAppWindows()) {
            @try {
                [w traitCollectionDidChange:nil];
                CARecursiveNotifyTraitChange(w.rootViewController);
                [w setNeedsLayout];
                [w layoutIfNeeded];
            } @catch (__unused NSException *e) {}
        }
    });
}

static int gClientUDPSock = -1;
static struct sockaddr_in gSBAddr;
static int gClientKBSock = -1;
static uint16_t gClientKBPort = 0;
static dispatch_queue_t gClientKBQueue = nil;
static dispatch_source_t gClientKBSource = nil;

// VinFast VF8 360° / Reverse Camera Media Playback Auto-Resume State (Supports YouTube HAMPlayer + AVPlayer)
static NSHashTable<AVPlayer *> *gTrackedAVPlayers = nil;
static NSHashTable<AVSampleBufferRenderSynchronizer *> *gTrackedRenderSyncs = nil;
static BOOL gClientMediaActivelyPlaying = NO;
static NSTimeInterval gLastClientMediaPlayingAt = 0;
static NSTimeInterval gLastExternalPauseTransitionAt = 0;
static NSTimeInterval gLastUserTouchInClientAt = 0;
static BOOL gArmedCarCameraMediaResume = NO;
static NSTimeInterval gArmedCarCameraAt = 0;

// v2.3.0 Cinema Mode Live Movie Telemetry & Theater Control State
static NSString *gCachedNowPlayingTitle = nil;
static double gCachedNowPlayingDuration = 0.0;
static double gCachedNowPlayingAnchorElapsed = 0.0;
static NSTimeInterval gCachedNowPlayingAnchorAt = 0.0;
static double gCachedNowPlayingRate = 0.0;
static dispatch_source_t gMediaTelemetryTimer = nil;
static NSTimeInterval gForceTelemetryReportUntil = 0.0;

// v2.4.0 / v2.5.0 Navigation 0%-GPU Deep Freeze, 24 FPS Map / 30 FPS Media Frame-Rate Cap & Hosted Ownership
static BOOL gClientActivelyHostedInCarAir = NO;
static BOOL gClientDeepFrozen = NO;
static BOOL gClientHeadlessGPSOnly = NO;
static BOOL gClientCarPlayExiting = NO;
static NSHashTable<CADisplayLink *> *gTrackedNavDisplayLinks = nil;
static NSHashTable<CADisplayLink *> *gTrackedMediaDisplayLinks = nil;
static NSHashTable<CLLocationManager *> *gTrackedNavLocManagers = nil;
static CLLocation *gPrevNavLocation = nil;
static NSTimeInterval gLastUniversalNavGPSSentAt = 0.0;
static NSTimeInterval gLastWazeGPSReportAt = 0.0;
static NSInteger gCachedUniversalNavKmh = -1;
static NSTimeInterval gLastSpeedometerUpdateAt = 0.0;
static void CASendUDPToSpringBoard(NSString *msg);
static void CAStartClientKeyboardBridge(NSString *bundleID);
static void CAStartClientMediaTelemetryTimerIfNeeded(NSString *bundleID);

static void CAEnsureNavTrackingTables(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gTrackedNavDisplayLinks   = [NSHashTable weakObjectsHashTable];
        gTrackedMediaDisplayLinks = [NSHashTable weakObjectsHashTable];
        gTrackedNavLocManagers    = [NSHashTable weakObjectsHashTable];
    });
}

static BOOL CAIsCarPlaySessionActiveNow(void) {
    static int sCPActiveTok = -1;
    if (sCPActiveTok == -1) {
        notify_register_check("com.carair.carplay.active", &sCPActiveTok);
    }
    uint64_t val = 0;
    if (sCPActiveTok != -1) {
        notify_get_state(sCPActiveTok, &val);
    }
    return (val == 1);
}

static void CASetMapGPUViewsPausedInView(UIView *v, BOOL paused, NSInteger *countOut) {
    if (!v) return;
    static Class sMTKCls = Nil;
    static Class sGLKCls = Nil;
    static Class sEAGLLayerCls = Nil;
    static Class sMetalLayerCls = Nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sMTKCls = NSClassFromString(@"MTKView");
        sGLKCls = NSClassFromString(@"GLKView");
        sEAGLLayerCls = NSClassFromString(@"CAEAGLLayer");
        sMetalLayerCls = NSClassFromString(@"CAMetalLayer");
    });

    BOOL isMapRenderView = (sMTKCls && [v isKindOfClass:sMTKCls]) ||
                           (sGLKCls && [v isKindOfClass:sGLKCls]) ||
                           (sEAGLLayerCls && [v.layer isKindOfClass:sEAGLLayerCls]) ||
                           (sMetalLayerCls && [v.layer isKindOfClass:sMetalLayerCls]);
    if (isMapRenderView) {
        if ([v respondsToSelector:@selector(setPaused:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(v, @selector(setPaused:), paused);
        }
        v.layer.speed = paused ? 0.0f : 1.0f;
        if (countOut) (*countOut)++;
    }
    for (UIView *sub in v.subviews) {
        CASetMapGPUViewsPausedInView(sub, paused, countOut);
    }
}

static NSInteger CASetAllMapGPUViewsPaused(BOOL paused) {
    NSInteger count = 0;
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)sc).windows) {
                CASetMapGPUViewsPausedInView(w, paused, &count);
            }
        }
    }
    return count;
}

static NSInteger CAApplyNavRenderThrottleState(void) {
    if (!gIsNavigationApp) return 0;
    BOOL shouldPauseGPU = (gClientDeepFrozen || gClientHeadlessGPSOnly);
    if (gTrackedNavDisplayLinks) {
        for (CADisplayLink *dl in gTrackedNavDisplayLinks) {
            if (!dl) continue;
            if (shouldPauseGPU) {
                dl.paused = YES;
            } else {
                dl.paused = NO;
                if (gClientActivelyHostedInCarAir) {
                    if (@available(iOS 15.0, *)) {
                        dl.preferredFrameRateRange = CAFrameRateRangeMake(15.0f, 24.0f, 24.0f);
                    } else {
                        dl.preferredFramesPerSecond = 24;
                    }
                } else {
                    if (@available(iOS 15.0, *)) {
                        dl.preferredFrameRateRange = CAFrameRateRangeMake(0.0f, 0.0f, 0.0f);
                    } else {
                        dl.preferredFramesPerSecond = 0;
                    }
                }
            }
        }
    }
    return CASetAllMapGPUViewsPaused(shouldPauseGPU);
}

static void CAApplyMediaDisplayLinkCap(BOOL capForCarPlay) {
    if (gIsNavigationApp) return;
    CAEnsureNavTrackingTables();
    for (CADisplayLink *dl in gTrackedMediaDisplayLinks) {
        if (!dl) continue;
        if (capForCarPlay) {
            if (@available(iOS 15.0, *)) {
                dl.preferredFrameRateRange = CAFrameRateRangeMake(24.0f, 30.0f, 30.0f);
            } else {
                dl.preferredFramesPerSecond = 30;
            }
        } else {
            if (@available(iOS 15.0, *)) {
                dl.preferredFrameRateRange = CAFrameRateRangeMake(0.0f, 0.0f, 0.0f);
            } else {
                dl.preferredFramesPerSecond = 0;
            }
        }
    }
}

static void CAApplyMapDeepFreeze(BOOL freeze, NSString *bundleID) {
    if (!gIsNavigationApp) return;
    BOOL changed = (gClientDeepFrozen != freeze);
    gClientDeepFrozen = freeze;
    if (freeze) {
        gClientHeadlessGPSOnly = NO;
        gClientActivelyHostedInCarAir = NO;
    }
    CAEnsureNavTrackingTables();
    NSInteger gpuViews = CAApplyNavRenderThrottleState();
    if (freeze) {
        for (CLLocationManager *lm in gTrackedNavLocManagers) {
            if (lm) {
                lm.pausesLocationUpdatesAutomatically = YES;
                @try { lm.allowsBackgroundLocationUpdates = NO; } @catch (__unused NSException *e) {}
                [lm stopUpdatingLocation];
            }
        }
    }
    if (changed) {
        CALogInfo(@"POWER", @"[MAP-FREEZE] %@ deepFreeze=%d (0-FPS DLs=%lu, gpuViews=%ld, stoppedLMs=%lu)",
                  bundleID ?: @"nav", freeze,
                  (unsigned long)gTrackedNavDisplayLinks.count,
                  (long)gpuViews,
                  (unsigned long)gTrackedNavLocManagers.count);
    }
}

static NSInteger CAComputeSpeedKmhFromLocations(NSArray<CLLocation *> *locs) {
    if (![locs isKindOfClass:[NSArray class]] || !locs.count) return -1;
    CLLocation *loc = locs.lastObject;
    if (![loc isKindOfClass:[CLLocation class]]) return -1;

    static CLLocation *sLastComputedLoc = nil;
    static NSInteger sLastComputedKmh = -1;
    if (sLastComputedLoc && (loc == sLastComputedLoc ||
                             fabs([loc.timestamp timeIntervalSinceDate:sLastComputedLoc.timestamp]) < 0.05)) {
        return sLastComputedKmh;
    }

    double mps = loc.speed;
    BOOL hasValidSpeed = (mps >= 0.0);
    if (!hasValidSpeed && gPrevNavLocation && loc.horizontalAccuracy > 0.0 && loc.horizontalAccuracy <= 45.0) {
        NSTimeInterval dt = [loc.timestamp timeIntervalSinceDate:gPrevNavLocation.timestamp];
        if (dt >= 0.35 && dt <= 10.0) {
            double dist = [loc distanceFromLocation:gPrevNavLocation];
            double calc = dist / dt;
            if (calc <= 75.0) {
                mps = (calc >= 0.70) ? calc : 0.0;
                hasValidSpeed = YES;
            }
        }
    }
    gPrevNavLocation = loc;
    if (!hasValidSpeed) return -1;

    NSInteger kmh = (mps >= 0.45) ? (NSInteger)llround(mps * 3.6) : 0;
    sLastComputedLoc = loc;
    sLastComputedKmh = kmh;
    return kmh;
}

static void CAReportUniversalNavigationLocations(NSArray<CLLocation *> *locs) {
    if (!gIsNavigationApp || gClientDeepFrozen) return;
    if (!gClientActivelyHostedInCarAir && !gClientHeadlessGPSOnly) return;
    NSInteger kmh = CAComputeSpeedKmhFromLocations(locs);
    if (kmh < 0) return;

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (gIsWazeApp && (now - gLastSpeedometerUpdateAt) < 1.5) {
        return; // Yield ONLY when real SpeedometerVC is actively pushing speed + road speed limit!
    }
    if (kmh != gCachedUniversalNavKmh || (now - gLastUniversalNavGPSSentAt) >= 1.0) {
        gCachedUniversalNavKmh = kmh;
        gLastUniversalNavGPSSentAt = now;
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"nav";
        CASendUDPToSpringBoard([NSString stringWithFormat:@"NAV_GPS|%@|%ld", bid, (long)kmh]);
    }
}

static void CAEnsureClientUDPSocket(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gClientUDPSock = socket(AF_INET, SOCK_DGRAM, 0);
        if (gClientUDPSock >= 0) {
            int one = 1;
            ioctl(gClientUDPSock, FIONBIO, &one);
            setsockopt(gClientUDPSock, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
            memset(&gSBAddr, 0, sizeof(gSBAddr));
            gSBAddr.sin_family = AF_INET;
            gSBAddr.sin_port = htons(49721);
            gSBAddr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        }
    });
}

static void CASendUDPToSpringBoard(NSString *msg) {
    if (!msg.length) return;
    CAEnsureClientUDPSocket();
    if (gClientUDPSock < 0) return;
    NSData *d = [msg dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length > 1400) d = [d subdataWithRange:NSMakeRange(0, 1400)];
    sendto(gClientUDPSock, d.bytes, d.length, MSG_DONTWAIT, (const struct sockaddr *)&gSBAddr, sizeof(gSBAddr));
}

static NSString *CASanitizeField(NSString *s) {
    if (![s isKindOfClass:[NSString class]] || !s.length) return @"";
    NSString *clean = [[s stringByReplacingOccurrencesOfString:@"|" withString:@" "]
                       stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (clean.length > 80) clean = [clean substringToIndex:80];
    return clean;
}

static void CASyncPrefsOverUDPAsync(NSString *bundleID) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) return;
        struct timeval tv;
        tv.tv_sec = 0;
        tv.tv_usec = 250000; // 250ms timeout
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(49721);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

        NSString *req = [NSString stringWithFormat:@"PREFS?|%@", bundleID];
        NSData *reqData = [req dataUsingEncoding:NSUTF8StringEncoding];
        sendto(fd, reqData.bytes, reqData.length, 0, (const struct sockaddr *)&addr, sizeof(addr));

        char buf[512];
        ssize_t n = recvfrom(fd, buf, sizeof(buf) - 1, 0, NULL, NULL);
        close(fd);
        if (n <= 0) return;
        buf[n] = '\0';
        NSString *resp = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
        if (![resp hasPrefix:@"PREFS!|"]) return;

        BOOL enabled = YES, audioMix = YES, bridged = YES, forcePhone = YES, verbose = NO;
        BOOL hosted = NO, freezeMap = NO;
        for (NSString *part in [[resp substringFromIndex:7] componentsSeparatedByString:@"|"]) {
            if ([part hasPrefix:@"enabled="]) enabled = [[part substringFromIndex:8] boolValue];
            else if ([part hasPrefix:@"audioMix="]) audioMix = [[part substringFromIndex:9] boolValue];
            else if ([part hasPrefix:@"bridged="]) bridged = [[part substringFromIndex:8] boolValue];
            else if ([part hasPrefix:@"forcePhone="]) forcePhone = [[part substringFromIndex:11] boolValue];
            else if ([part hasPrefix:@"verbose="]) verbose = [[part substringFromIndex:8] boolValue];
            else if ([part hasPrefix:@"hosted="]) hosted = [[part substringFromIndex:7] boolValue];
            else if ([part hasPrefix:@"freezeMap="]) freezeMap = [[part substringFromIndex:10] boolValue];
        }
        gIsBridgedClient = bridged;
        [[CAPrefs shared] applyRemoteSyncEnabled:enabled audioMix:audioMix forcePhone:forcePhone verbose:verbose];
        dispatch_async(dispatch_get_main_queue(), ^{
            gClientActivelyHostedInCarAir = (enabled && bridged && hosted);
            if (enabled && bridged) {
                CAStartClientKeyboardBridge(bundleID);
                if (gIsNavigationApp && freezeMap && !hosted) {
                    CAApplyMapDeepFreeze(YES, bundleID);
                } else if (!gIsNavigationApp && hosted) {
                    CAApplyMediaDisplayLinkCap(YES);
                    CAStartClientMediaTelemetryTimerIfNeeded(bundleID);
                }
                CALogInfo(@"IPC", @"Synced client prefs from SpringBoard: enabled=%d bridged=%d hosted=%d freezeMap=%d isWaze=%d",
                          enabled, bridged, hosted, freezeMap, gIsWazeApp);
            }
        });
    });
}

static BOOL CAIsNavigationBundleID(NSString *bid) {
    if (!bid.length) return NO;
    NSString *low = bid.lowercaseString;
    return ([low isEqualToString:@"com.waze.iphone"] ||
            [low isEqualToString:@"com.google.maps"] ||
            [low isEqualToString:@"com.apple.maps"] ||
            [low containsString:@"waze"] ||
            [low containsString:@"navitel"] ||
            [low containsString:@"vietmap"] ||
            [low containsString:@"sygic"] ||
            [low containsString:@"here.mobility"]);
}

static NSString *gLastLoggedAudioSig = nil;

static void CAAdjustAudioCategoryAndOptions(NSString * __strong *categoryInOut,
                                            AVAudioSessionCategoryOptions *optsInOut) {
    // CRITICAL iOS Audio / CarPlay Rule (Apple mediaserverd + MediaRemote):
    // Only NAVIGATION apps (Waze, Google Maps, VietMap...) should add MixWithOthers + DuckOthers!
    // Media apps (YouTube, TorrPlayer, Aces, Spotify...) MUST keep exclusive AVAudioSessionCategoryPlayback
    // (WITHOUT MixWithOthers) so iOS grants them primary Now-Playing ownership — enabling steering-wheel
    // Next Track / Previous Track / Play-Pause buttons & CarPlay Now Playing identically to stock iOS!
    if (!gIsNavigationApp || !gIsBridgedClient || ![CAPrefs shared].enabled || ![CAPrefs shared].audioMixEnabled) return;
    if (!categoryInOut || !*categoryInOut || !optsInOut) return;

    NSString *origCat = *categoryInOut;
    AVAudioSessionCategoryOptions origOpts = *optsInOut;

    NSString *cat = origCat;
    if ([cat isEqualToString:AVAudioSessionCategorySoloAmbient]) {
        *categoryInOut = AVAudioSessionCategoryAmbient;
        cat = AVAudioSessionCategoryAmbient;
    }

    if ([cat isEqualToString:AVAudioSessionCategoryPlayback] ||
        [cat isEqualToString:AVAudioSessionCategoryAmbient] ||
        [cat isEqualToString:AVAudioSessionCategoryPlayAndRecord]) {
        *optsInOut |= AVAudioSessionCategoryOptionMixWithOthers;
        if ([cat isEqualToString:AVAudioSessionCategoryPlayback] ||
            [cat isEqualToString:AVAudioSessionCategoryPlayAndRecord]) {
            *optsInOut |= AVAudioSessionCategoryOptionDuckOthers;
        }
    }

    NSString *sig = [NSString stringWithFormat:@"%@:%lu->%@:%lu",
                     origCat, (unsigned long)origOpts, *categoryInOut, (unsigned long)*optsInOut];
    if (![sig isEqualToString:gLastLoggedAudioSig]) {
        gLastLoggedAudioSig = [sig copy];
        CALogInfo(@"AUDIO", @"Adjusted AVAudioSession (Nav+Mix+Duck): %@", sig);
    }
}

#pragma mark - On-Car Touch Keyboard Client Responder Bridge (Avangelista/CarTube Referenced)

static __weak UIResponder *gLastFocusedKeyInput = nil;
static NSTimeInterval gLastKBFocusSentAt = 0.0;
static __weak UIResponder *gLastLoggedKBResponder = nil;
static NSTimeInterval gLastKBLogAt = 0.0;

static NSArray<UIWindow *> *CAAllAppWindows(void) {
    NSMutableOrderedSet<UIWindow *> *set = [NSMutableOrderedSet orderedSet];
    UIApplication *app = [UIApplication sharedApplication];
    for (UIScene *sc in app.connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)sc).windows) {
                if (w) [set addObject:w];
            }
        }
    }
    for (UIWindow *w in app.windows) {
        if (w) [set addObject:w];
    }
    if (app.keyWindow) {
        [set addObject:app.keyWindow];
    }
    return set.array;
}

static BOOL CAIsEditableKeyInputResponder(id obj) {
    if (![obj isKindOfClass:[UIResponder class]]) return NO;
    if ([obj isKindOfClass:[UITextField class]]) return YES;
    if ([obj isKindOfClass:[UITextView class]]) {
        return ((UITextView *)obj).isEditable;
    }
    if ([obj isKindOfClass:[UIView class]]) {
        if ([obj conformsToProtocol:@protocol(UIKeyInput)] ||
            [obj conformsToProtocol:@protocol(UITextInput)]) {
            return YES;
        }
    }
    return NO;
}

static UIResponder *CAResolveEditableResponder(id candidate) {
    if (![candidate isKindOfClass:[UIResponder class]]) return nil;
    if ([candidate isKindOfClass:[UITextField class]]) return (UIResponder *)candidate;
    if ([candidate isKindOfClass:[UITextView class]]) {
        return ((UITextView *)candidate).isEditable ? (UIResponder *)candidate : nil;
    }

    // On iOS 15, [window _firstResponder] inside a UITextField is often private _UIFieldEditor / UIFieldEditor!
    // Walk up its delegate and superview chain to unwrap the real owning UITextField or UITextView so
    // EditingChanged, autocomplete suggestions, and textFieldShouldReturn: all fire properly in YouTube!
    if ([candidate respondsToSelector:@selector(delegate)]) {
        id del = [(id)candidate performSelector:@selector(delegate)];
        if ([del isKindOfClass:[UITextField class]]) return (UIResponder *)del;
        if ([del isKindOfClass:[UITextView class]] && ((UITextView *)del).isEditable) return (UIResponder *)del;
    }
    if ([candidate isKindOfClass:[UIView class]]) {
        UIView *cur = ((UIView *)candidate).superview;
        for (int depth = 0; cur && depth < 6; depth++, cur = cur.superview) {
            if ([cur isKindOfClass:[UITextField class]]) return cur;
            if ([cur isKindOfClass:[UITextView class]] && ((UITextView *)cur).isEditable) return cur;
        }
    }
    if ([candidate conformsToProtocol:@protocol(UIKeyInput)] ||
        [candidate conformsToProtocol:@protocol(UITextInput)]) {
        return (UIResponder *)candidate;
    }
    return nil;
}

static UIResponder *CAFindFirstResponderInView(UIView *v) {
    if (!v || v.hidden || v.alpha < 0.01) return nil;
    if ([v isFirstResponder]) return v;
    for (UIView *sub in v.subviews) {
        UIResponder *found = CAFindFirstResponderInView(sub);
        if (found) return found;
    }
    return nil;
}

static UIResponder *CAFindVisibleEditableInputInView(UIView *v) {
    if (!v || v.hidden || v.alpha < 0.05) return nil;
    if ([v isKindOfClass:[UITextField class]] && v.userInteractionEnabled &&
        v.bounds.size.width >= 40.0 && v.bounds.size.height >= 16.0) {
        return v;
    }
    if ([v isKindOfClass:[UITextView class]] && ((UITextView *)v).isEditable &&
        v.userInteractionEnabled && v.bounds.size.width >= 40.0 && v.bounds.size.height >= 16.0) {
        return v;
    }
    for (UIView *sub in v.subviews) {
        UIResponder *found = CAFindVisibleEditableInputInView(sub);
        if (found) return found;
    }
    return nil;
}

static UIResponder *CACurrentKeyInputFirstResponder(void) {
    NSArray<UIWindow *> *wins = CAAllAppWindows();
    SEL frSel = NSSelectorFromString(@"_firstResponder");
    for (UIWindow *w in wins) {
        if (w.hidden) continue;
        if ([w respondsToSelector:frSel]) {
            id r = ((id (*)(id, SEL))objc_msgSend)(w, frSel);
            UIResponder *resolved = CAResolveEditableResponder(r);
            if (resolved) return resolved;
        }
        UIResponder *walked = CAFindFirstResponderInView(w);
        UIResponder *resolvedWalk = CAResolveEditableResponder(walked);
        if (resolvedWalk) return resolvedWalk;
    }
    return nil;
}

static NSString *CAExtractTextFromResponder(UIResponder *r) {
    UIResponder *resolved = CAResolveEditableResponder(r) ?: r;
    if (!resolved) return @"";
    if ([resolved isKindOfClass:[UITextField class]]) {
        return CASanitizeField(((UITextField *)resolved).text ?: @"");
    }
    if ([resolved isKindOfClass:[UITextView class]]) {
        return CASanitizeField(((UITextView *)resolved).text ?: @"");
    }
    if ([resolved respondsToSelector:@selector(text)]) {
        id t = [(id)resolved performSelector:@selector(text)];
        if ([t isKindOfClass:[NSString class]]) return CASanitizeField(t);
    }
    return @"";
}

static void CAReportKeyInputFocus(UIResponder *candidate, NSString *bundleID, NSString *reason) {
    if (!gIsBridgedClient || ![CAPrefs shared].enabled || !bundleID.length || gClientKBPort <= 1024) return;
    UIResponder *r = CAResolveEditableResponder(candidate) ?: CACurrentKeyInputFirstResponder();
    if (!r) return;
    gLastFocusedKeyInput = r;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    gLastKBFocusSentAt = now;
    NSString *txt = CAExtractTextFromResponder(r);
    CASendUDPToSpringBoard([NSString stringWithFormat:@"KB_FOCUS|%@|%u|%@", bundleID, gClientKBPort, txt]);
    if (gLastLoggedKBResponder != r || (now - gLastKBLogAt) > 1.5) {
        gLastLoggedKBResponder = r;
        gLastKBLogAt = now;
        CALogInfo(@"KB", @"Focused %@ in %@ via %@ (port=%u, len=%lu)",
                  NSStringFromClass([r class]), bundleID, reason ?: @"?", gClientKBPort, (unsigned long)txt.length);
    }
}

static void CANotifyResponderTextChanged(UIResponder *r, NSString *bundleID) {
    if ([r isKindOfClass:[UITextField class]]) {
        UITextField *tf = (UITextField *)r;
        [tf sendActionsForControlEvents:UIControlEventEditingChanged];
        [[NSNotificationCenter defaultCenter] postNotificationName:UITextFieldTextDidChangeNotification object:tf];
        UIView *cur = tf.superview;
        for (int d = 0; cur && d < 6; d++, cur = cur.superview) {
            if ([cur isKindOfClass:[UISearchBar class]]) {
                UISearchBar *sb = (UISearchBar *)cur;
                if ([sb.delegate respondsToSelector:@selector(searchBar:textDidChange:)]) {
                    [sb.delegate searchBar:sb textDidChange:(tf.text ?: @"")];
                }
                break;
            }
        }
    } else if ([r isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)r;
        if ([tv.delegate respondsToSelector:@selector(textViewDidChange:)]) {
            [tv.delegate textViewDidChange:tv];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:UITextViewTextDidChangeNotification object:r];
    }
    NSString *curTxt = CAExtractTextFromResponder(r);
    CASendUDPToSpringBoard([NSString stringWithFormat:@"KB_TEXT|%@|%@", bundleID, curTxt]);
}

#pragma mark - Media Playback Tracking & Auto-Resume After Car 360° Camera (YouTube HAMPlayer & AVPlayer)

static void CAEnsureMediaTrackingTables(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        gTrackedAVPlayers = [NSHashTable weakObjectsHashTable];
        gTrackedRenderSyncs = [NSHashTable weakObjectsHashTable];
    });
}

static void CANoteMediaPlaybackRateChanged(float newRate) {
    if (gIsNavigationApp) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (newRate > 0.05f) {
        gClientMediaActivelyPlaying = YES;
        gLastClientMediaPlayingAt = now;
        gForceTelemetryReportUntil = now + 4.0;
    } else {
        gForceTelemetryReportUntil = now + 2.5;
        if (gClientMediaActivelyPlaying) {
            gClientMediaActivelyPlaying = NO;
            // Distinguish external CarPlay/Camera pause (no user touch inside app) vs manual user pause tap!
            if ((now - gLastUserTouchInClientAt) > 1.25) {
                gLastExternalPauseTransitionAt = now;
            } else {
                gArmedCarCameraMediaResume = NO;
            }
        }
    }
}

static BOOL CAClientIsMediaPlayingNow(void) {
    if (gIsNavigationApp) return NO;
    CAEnsureMediaTrackingTables();
    for (AVPlayer *p in gTrackedAVPlayers) {
        if (p && p.rate > 0.05f) return YES;
    }
    for (AVSampleBufferRenderSynchronizer *sync in gTrackedRenderSyncs) {
        if (sync && sync.rate > 0.05f) return YES;
    }
    NSDictionary *np = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    NSNumber *npRate = np ? np[MPNowPlayingInfoPropertyPlaybackRate] : nil;
    if ([npRate isKindOfClass:[NSNumber class]] && npRate.doubleValue > 0.05) {
        return YES;
    }
    return NO;
}

static void CAFlushFailedSampleBufferLayersInLayer(CALayer *layer) {
    if (!layer) return;
    if ([layer isKindOfClass:[AVSampleBufferDisplayLayer class]]) {
        AVSampleBufferDisplayLayer *sbdl = (AVSampleBufferDisplayLayer *)layer;
        if (sbdl.status == AVQueuedSampleBufferRenderingStatusFailed) {
            [sbdl flush];
            CALogWarn(@"AUDIO", @"[VF8-RESUME] Flushed failed AVSampleBufferDisplayLayer so video frames resume cleanly.");
        }
    }
    for (CALayer *sub in [layer.sublayers copy]) {
        CAFlushFailedSampleBufferLayersInLayer(sub);
    }
}

static void CAFlushAnyFailedVideoDisplayLayers(void) {
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)sc).windows) {
                CAFlushFailedSampleBufferLayersInLayer(w.layer);
            }
        }
    }
}

static void CAResumeClientMediaIfArmed(NSString *bundleID, NSString *triggerTag) {
    if (gIsNavigationApp || !gArmedCarCameraMediaResume) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if ((now - gArmedCarCameraAt) > 180.0) {
        gArmedCarCameraMediaResume = NO;
        return;
    }
    if (CAClientIsMediaPlayingNow()) {
        gArmedCarCameraMediaResume = NO;
        gClientMediaActivelyPlaying = YES;
        gLastClientMediaPlayingAt = now;
        CALogInfo(@"AUDIO", @"[VF8-RESUME] %@ already resumed playback (%@).", bundleID, triggerTag);
        return;
    }

    [[AVAudioSession sharedInstance] setActive:YES error:nil];
    CAFlushAnyFailedVideoDisplayLayers();

    BOOL invokedRemoteCmd = NO;
    MPRemoteCommandCenter *rcc = [MPRemoteCommandCenter sharedCommandCenter];
    MPRemoteCommand *playCmd = rcc.playCommand;
    Class evtCls = NSClassFromString(@"MPRemoteCommandEvent");
    SEL evtSel = NSSelectorFromString(@"eventWithCommand:mediaRemoteType:options:");
    SEL invSel = NSSelectorFromString(@"invokeCommandWithEvent:completion:");
    if (playCmd && playCmd.isEnabled && evtCls && [evtCls respondsToSelector:evtSel] && [playCmd respondsToSelector:invSel]) {
        @try {
            id evt = ((id (*)(id, SEL, id, unsigned int, id))objc_msgSend)(evtCls, evtSel, playCmd, 0 /* kMRPlay */, @{});
            if (evt) {
                ((void (*)(id, SEL, id, id))objc_msgSend)(playCmd, invSel, evt, ^(__unused id statuses) {});
                invokedRemoteCmd = YES;
            }
        } @catch (__unused NSException *e) {}
    }
    if (!invokedRemoteCmd && !CAClientIsMediaPlayingNow()) {
        MPRemoteCommand *togCmd = rcc.togglePlayPauseCommand;
        if (togCmd && togCmd.isEnabled && evtCls && [evtCls respondsToSelector:evtSel] && [togCmd respondsToSelector:invSel]) {
            @try {
                id evt = ((id (*)(id, SEL, id, unsigned int, id))objc_msgSend)(evtCls, evtSel, togCmd, 2 /* kMRTogglePlayPause */, @{});
                if (evt) {
                    ((void (*)(id, SEL, id, id))objc_msgSend)(togCmd, invSel, evt, ^(__unused id statuses) {});
                    invokedRemoteCmd = YES;
                }
            } @catch (__unused NSException *e) {}
        }
    }

    CAEnsureMediaTrackingTables();
    BOOL nudgedAVPlayer = NO;
    for (AVPlayer *p in gTrackedAVPlayers) {
        if (p && p.currentItem && p.rate < 0.05f) {
            [p play];
            nudgedAVPlayer = YES;
        }
    }

    // If YouTube's HAMPlayer render synchronizer is still at rate 0 after MPRemoteCommandCenter dispatch, nudge it
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.22 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (CAClientIsMediaPlayingNow()) {
            gArmedCarCameraMediaResume = NO;
            gClientMediaActivelyPlaying = YES;
            return;
        }
        if (!gArmedCarCameraMediaResume) return;
        for (AVSampleBufferRenderSynchronizer *sync in gTrackedRenderSyncs) {
            if (sync && sync.rate < 0.05f) {
                @try { [sync setRate:1.0f]; } @catch (__unused NSException *e) {}
            }
        }
        if (CAClientIsMediaPlayingNow()) {
            gArmedCarCameraMediaResume = NO;
            gClientMediaActivelyPlaying = YES;
        }
    });

    CALogInfo(@"AUDIO", @"[VF8-RESUME] Triggered media auto-resume in %@ (%@): mpPlayCmd=%d avPlayer=%d",
              bundleID, triggerTag, invokedRemoteCmd, nudgedAVPlayer);
}

#pragma mark - Cinema Full-Max Theater Telemetry & Playback Control (YouTube / TorrPlayer / Aces / IPTV / AVPlayer)

static AVPlayer *CAPrimaryTrackedAVPlayer(void) {
    CAEnsureMediaTrackingTables();
    AVPlayer *best = nil;
    for (AVPlayer *p in gTrackedAVPlayers) {
        if (!p || !p.currentItem) continue;
        if (p.rate > 0.05f) return p;
        if (!best) best = p;
    }
    return best;
}

static void CAComputeCurrentMediaProgress(BOOL *outPlaying, double *outElapsed, double *outDuration, NSString **outTitle) {
    BOOL playing = CAClientIsMediaPlayingNow();
    double el = 0.0;
    double dur = 0.0;
    NSString *title = gCachedNowPlayingTitle ?: @"";
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];

    AVPlayer *avp = CAPrimaryTrackedAVPlayer();
    if (avp && avp.currentItem) {
        CMTime ct = [avp currentTime];
        if (CMTIME_IS_NUMERIC(ct)) {
            double s = CMTimeGetSeconds(ct);
            if (isfinite(s) && s >= 0.0) el = s;
        }
        CMTime dt = avp.currentItem.duration;
        if (CMTIME_IS_NUMERIC(dt) && !CMTIME_IS_INDEFINITE(dt)) {
            double d = CMTimeGetSeconds(dt);
            if (isfinite(d) && d > 0.0) dur = d;
        }
        if (avp.rate > 0.05f) playing = YES;
    }

    if (dur <= 0.1 && gCachedNowPlayingDuration > 0.1) {
        dur = gCachedNowPlayingDuration;
    }
    if (el <= 0.01 && gCachedNowPlayingAnchorAt > 0.0) {
        double dt = MAX(0.0, now - gCachedNowPlayingAnchorAt);
        double rate = playing ? (gCachedNowPlayingRate > 0.05 ? gCachedNowPlayingRate : 1.0) : 0.0;
        el = gCachedNowPlayingAnchorElapsed + dt * rate;
        if (dur > 0.5 && el > dur) el = dur;
    }
    if (el <= 0.01) {
        CAEnsureMediaTrackingTables();
        for (AVSampleBufferRenderSynchronizer *sync in gTrackedRenderSyncs) {
            if (sync && [sync respondsToSelector:@selector(currentTime)]) {
                CMTime ct = [sync currentTime];
                if (CMTIME_IS_NUMERIC(ct)) {
                    double s = CMTimeGetSeconds(ct);
                    if (isfinite(s) && s > 0.0) {
                        el = s;
                        break;
                    }
                }
            }
        }
    }

    NSDictionary *np = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
    if (np) {
        if (!title.length) {
            id t = np[MPMediaItemPropertyTitle];
            if ([t isKindOfClass:[NSString class]]) title = t;
        }
        if (dur <= 0.1) {
            id d = np[MPMediaItemPropertyPlaybackDuration];
            if ([d respondsToSelector:@selector(doubleValue)]) dur = MAX(0.0, [d doubleValue]);
        }
    }

    if (outPlaying) *outPlaying = playing;
    if (outElapsed) *outElapsed = MAX(0.0, el);
    if (outDuration) *outDuration = MAX(0.0, dur);
    if (outTitle) *outTitle = CASanitizeField(title);
}

static void CASendMediaTelemetryToSpringBoard(NSString *bundleID) {
    if (gIsNavigationApp || !bundleID.length) return;
    BOOL playing = NO;
    double el = 0.0, dur = 0.0;
    NSString *title = @"";
    CAComputeCurrentMediaProgress(&playing, &el, &dur, &title);
    CASendUDPToSpringBoard([NSString stringWithFormat:@"MEDIA_STATE|%@|play=%d|el=%.2f|dur=%.2f|title=%@",
                            bundleID, playing ? 1 : 0, el, dur, title]);
}

static BOOL CAInvokeMPRemoteCommandWithOptions(MPRemoteCommand *cmd, unsigned int mrCommandType, NSDictionary *options) {
    if (!cmd || !cmd.isEnabled) return NO;
    Class evtCls = NSClassFromString(@"MPRemoteCommandEvent");
    SEL evtSel = NSSelectorFromString(@"eventWithCommand:mediaRemoteType:options:");
    SEL invSel = NSSelectorFromString(@"invokeCommandWithEvent:completion:");
    if (!evtCls || ![evtCls respondsToSelector:evtSel] || ![cmd respondsToSelector:invSel]) return NO;
    @try {
        id evt = ((id (*)(id, SEL, id, unsigned int, id))objc_msgSend)(evtCls, evtSel, cmd, mrCommandType, options ?: @{});
        if (evt) {
            ((void (*)(id, SEL, id, id))objc_msgSend)(cmd, invSel, evt, ^(__unused id statuses) {});
            return YES;
        }
    } @catch (__unused NSException *e) {}
    return NO;
}

static void CASeekClientMediaToSeconds(double targetSeconds, NSString *bundleID) {
    if (!isfinite(targetSeconds) || targetSeconds < 0.0) targetSeconds = 0.0;
    BOOL playing = NO;
    double curEl = 0.0, curDur = 0.0;
    NSString *title = nil;
    CAComputeCurrentMediaProgress(&playing, &curEl, &curDur, &title);
    if (curDur > 1.0 && targetSeconds > curDur) {
        targetSeconds = curDur;
    }

    CAEnsureMediaTrackingTables();
    for (AVPlayer *p in gTrackedAVPlayers) {
        if (p && p.currentItem) {
            @try {
                [p seekToTime:CMTimeMakeWithSeconds(targetSeconds, 600)
              toleranceBefore:kCMTimeZero
               toleranceAfter:kCMTimeZero];
            } @catch (__unused NSException *e) {}
        }
    }

    MPRemoteCommandCenter *rcc = [MPRemoteCommandCenter sharedCommandCenter];
    CAInvokeMPRemoteCommandWithOptions(rcc.changePlaybackPositionCommand,
                                       24 /* kMRSeekToPlaybackPosition */,
                                       @{ @"kMRMediaRemoteOptionPlaybackPosition" : @(targetSeconds) });

    gCachedNowPlayingAnchorElapsed = targetSeconds;
    gCachedNowPlayingAnchorAt = [[NSDate date] timeIntervalSince1970];
    gForceTelemetryReportUntil = gCachedNowPlayingAnchorAt + 4.0;
    CASendMediaTelemetryToSpringBoard(bundleID);
}

static void CAStartClientMediaTelemetryTimerIfNeeded(NSString *bundleID) {
    if (gIsNavigationApp || !bundleID.length) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        // v2.5.0 Power Saver: 2.0s coalesced interval (0.5s leeway) and strictly idle when not actively hosted on CarPlay!
        dispatch_source_set_timer(t,
                                  dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                                  2 * NSEC_PER_SEC,
                                  (uint64_t)(0.5 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(t, ^{
            if (!gIsBridgedClient || !gClientActivelyHostedInCarAir || !CAIsCarPlaySessionActiveNow()) {
                return;
            }
            NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
            if (CAClientIsMediaPlayingNow() || now <= gForceTelemetryReportUntil) {
                CASendMediaTelemetryToSpringBoard(bundleID);
            }
        });
        dispatch_resume(t);
        gMediaTelemetryTimer = t;
    });
}

static void CAHandleIncomingKeyboardPacketOnMain(NSString *pkt, NSString *bundleID) {
    if ([pkt hasPrefix:@"YT_IPAD_MODE|"]) {
        if (gIsYouTubeApp) {
            CARefreshYouTubeIPadLayoutOnMain();
        }
        return;
    }
    if ([pkt hasPrefix:@"YT_OPEN_URL|"]) {
        if (!gIsYouTubeApp) return;
        NSString *urlStr = [pkt substringFromIndex:12];
        NSURL *url = urlStr.length ? [NSURL URLWithString:urlStr] : nil;
        if (url) {
            UIApplication *app = [UIApplication sharedApplication];
            id<UIApplicationDelegate> del = app.delegate;
            BOOL handled = NO;

            // Path 1: Universal Link NSUserActivity (scene:continueUserActivity: + application:continueUserActivity:)
            if ([url.scheme hasPrefix:@"http"]) {
                NSUserActivity *ua = [[NSUserActivity alloc] initWithActivityType:NSUserActivityTypeBrowsingWeb];
                ua.webpageURL = url;
                for (UIScene *sc in app.connectedScenes) {
                    if ([sc isKindOfClass:[UIWindowScene class]] && sc.delegate &&
                        [sc.delegate respondsToSelector:@selector(scene:continueUserActivity:)]) {
                        @try {
                            [sc.delegate scene:sc continueUserActivity:ua];
                            handled = YES;
                            break;
                        } @catch (__unused NSException *e) {}
                    }
                }
                if (!handled && del && [del respondsToSelector:@selector(application:continueUserActivity:restorationHandler:)]) {
                    @try {
                        handled = [del application:app continueUserActivity:ua restorationHandler:^(__unused NSArray<id<UIUserActivityRestoring>> *restorableObjects) {}];
                    } @catch (__unused NSException *e) {}
                }
            }

            // Path 2: Custom URL scheme (youtube://watch?v=...)
            if (!handled && del && [del respondsToSelector:@selector(application:openURL:options:)]) {
                @try {
                    handled = [del application:app openURL:url options:@{}];
                } @catch (__unused NSException *e) {}
            }
            CALogInfo(@"CLIENT", @"[YT-IPAD] Dispatched YT_OPEN_URL=%@ (handled=%d)", urlStr, handled);
        }
        return;
    }
    if ([pkt hasPrefix:@"CARAIR_HOSTED|"]) {
        BOOL hosted = [[pkt substringFromIndex:14] boolValue];
        gClientActivelyHostedInCarAir = hosted;
        if (gIsNavigationApp) {
            if (hosted) {
                gClientCarPlayExiting = NO;
                if (gClientDeepFrozen) {
                    CAApplyMapDeepFreeze(NO, bundleID);
                } else {
                    CAApplyNavRenderThrottleState();
                }
            } else if (!gClientHeadlessGPSOnly && !gClientDeepFrozen) {
                CAApplyNavRenderThrottleState();
            }
        } else {
            CAApplyMediaDisplayLinkCap(hosted && CAIsCarPlaySessionActiveNow());
            if (hosted) {
                CAStartClientMediaTelemetryTimerIfNeeded(bundleID);
            }
        }
        return;
    }
    if ([pkt hasPrefix:@"MAP_FREEZE|"]) {
        if (!gIsNavigationApp) return;
        BOOL wantFreeze = [[pkt substringFromIndex:11] boolValue];
        CAApplyMapDeepFreeze(wantFreeze, bundleID);
        return;
    }
    if ([pkt isEqualToString:@"CARPLAY_EXIT"]) {
        gClientActivelyHostedInCarAir = NO;
        if (!gIsNavigationApp) {
            CAApplyMediaDisplayLinkCap(NO);
            return;
        }
        gClientCarPlayExiting = YES;
        gClientHeadlessGPSOnly = NO;
        gClientDeepFrozen = NO;
        CAEnsureNavTrackingTables();
        CAApplyNavRenderThrottleState();
        if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
            for (CLLocationManager *lm in gTrackedNavLocManagers) {
                if (lm) {
                    lm.pausesLocationUpdatesAutomatically = YES;
                    @try { lm.allowsBackgroundLocationUpdates = NO; } @catch (__unused NSException *e) {}
                    [lm stopUpdatingLocation];
                }
            }
            CALogInfo(@"WAZE", @"[CARPLAY-EXIT] Stopped background CLLocationManager updates (%lu managers) inside %@ to save battery.",
                      (unsigned long)gTrackedNavLocManagers.count, bundleID);
        }
        return;
    }
    if ([pkt hasPrefix:@"HEADLESS_GPS|"]) {
        if (!gIsNavigationApp) return;
        BOOL wantHeadless = [[pkt substringFromIndex:13] boolValue];
        if (wantHeadless) {
            gClientCarPlayExiting = NO;
            gClientDeepFrozen = NO;
        }
        BOOL stateChanged = (gClientHeadlessGPSOnly != wantHeadless);
        gClientHeadlessGPSOnly = wantHeadless;
        CAEnsureNavTrackingTables();
        NSInteger gpuViews = CAApplyNavRenderThrottleState();
        if (wantHeadless && CAIsCarPlaySessionActiveNow()) {
            for (CLLocationManager *lm in gTrackedNavLocManagers) {
                if (lm) {
                    lm.pausesLocationUpdatesAutomatically = NO;
                    @try { lm.allowsBackgroundLocationUpdates = YES; } @catch (__unused NSException *e) {}
                    [lm startUpdatingLocation];
                }
            }
        }
        if (stateChanged) {
            CALogInfo(@"WAZE", @"Navigation client %@ switched HEADLESS_GPS=%d (0-FPS map GPU freeze=%d, DLs=%lu, gpuViews=%ld, LMs=%lu)",
                      bundleID, wantHeadless, wantHeadless,
                      (unsigned long)gTrackedNavDisplayLinks.count,
                      (long)gpuViews,
                      (unsigned long)gTrackedNavLocManagers.count);
        }
        return;
    }
    if ([pkt isEqualToString:@"MEDIA_CAR_BORROW"]) {
        if (gIsNavigationApp) return;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        BOOL playingNow = CAClientIsMediaPlayingNow() || gClientMediaActivelyPlaying;
        BOOL pausedMomentsAgoByCar = (!playingNow &&
                                      (now - gLastExternalPauseTransitionAt) <= 6.0 &&
                                      (now - gLastUserTouchInClientAt) > 1.25);
        if (playingNow || pausedMomentsAgoByCar) {
            gArmedCarCameraMediaResume = YES;
            gArmedCarCameraAt = now;
            CASendUDPToSpringBoard([NSString stringWithFormat:@"MEDIA_WAS_PLAYING|%@", bundleID]);
            CALogInfo(@"AUDIO", @"[VF8-CAMERA] Armed auto-resume in %@ on car camera open (playingNow=%d, pausedMomentsAgo=%d)",
                      bundleID, playingNow, pausedMomentsAgoByCar);
        }
        return;
    }
    if ([pkt isEqualToString:@"MEDIA_CAR_RETURN"] || [pkt isEqualToString:@"MEDIA_CAR_RETURN|FORCE"]) {
        if (gIsNavigationApp) return;
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        BOOL forcedBySB = [pkt isEqualToString:@"MEDIA_CAR_RETURN|FORCE"];
        if (forcedBySB && !CAClientIsMediaPlayingNow()) {
            gArmedCarCameraMediaResume = YES;
            gArmedCarCameraAt = now;
        } else if (!gArmedCarCameraMediaResume &&
                   !CAClientIsMediaPlayingNow() &&
                   (now - gLastExternalPauseTransitionAt) <= 65.0 &&
                   gLastExternalPauseTransitionAt > gLastUserTouchInClientAt) {
            gArmedCarCameraMediaResume = YES;
            gArmedCarCameraAt = now;
        }
        CAResumeClientMediaIfArmed(bundleID, forcedBySB ? @"MEDIA_CAR_RETURN|FORCE" : @"MEDIA_CAR_RETURN");
        return;
    }

    // Cinema Full-Max 1-Screen Theater Control Commands (MC_*)
    if ([pkt isEqualToString:@"MC_QUERY"]) {
        gForceTelemetryReportUntil = [[NSDate date] timeIntervalSince1970] + 4.0;
        CASendMediaTelemetryToSpringBoard(bundleID);
        return;
    }
    if ([pkt hasPrefix:@"MC_ORIENT|"]) {
        gForceTelemetryReportUntil = [[NSDate date] timeIntervalSince1970] + 3.0;
        [UIViewController attemptRotationToDeviceOrientation];
        CASendMediaTelemetryToSpringBoard(bundleID);
        return;
    }
    if ([pkt isEqualToString:@"MC_TOGGLE"] || [pkt isEqualToString:@"MC_PLAY"] || [pkt isEqualToString:@"MC_PAUSE"]) {
        BOOL currentlyPlaying = CAClientIsMediaPlayingNow();
        BOOL wantPlay = [pkt isEqualToString:@"MC_PLAY"] || ([pkt isEqualToString:@"MC_TOGGLE"] && !currentlyPlaying);
        gLastUserTouchInClientAt = [[NSDate date] timeIntervalSince1970];
        gArmedCarCameraMediaResume = NO;
        MPRemoteCommandCenter *rcc = [MPRemoteCommandCenter sharedCommandCenter];
        if (wantPlay) {
            [[AVAudioSession sharedInstance] setActive:YES error:nil];
            CAFlushAnyFailedVideoDisplayLayers();
            BOOL ok = CAInvokeMPRemoteCommandWithOptions(rcc.playCommand, 0 /* kMRPlay */, nil);
            if (!ok) CAInvokeMPRemoteCommandWithOptions(rcc.togglePlayPauseCommand, 2 /* kMRTogglePlayPause */, nil);
            CAEnsureMediaTrackingTables();
            for (AVPlayer *p in gTrackedAVPlayers) {
                if (p && p.currentItem && p.rate < 0.05f) [p play];
            }
            gCachedNowPlayingRate = 1.0;
        } else {
            BOOL ok = CAInvokeMPRemoteCommandWithOptions(rcc.pauseCommand, 1 /* kMRPause */, nil);
            if (!ok) CAInvokeMPRemoteCommandWithOptions(rcc.togglePlayPauseCommand, 2 /* kMRTogglePlayPause */, nil);
            CAEnsureMediaTrackingTables();
            for (AVPlayer *p in gTrackedAVPlayers) {
                if (p && p.rate > 0.05f) [p pause];
            }
            BOOL pl = NO; double el = 0, dur = 0; NSString *tt = nil;
            CAComputeCurrentMediaProgress(&pl, &el, &dur, &tt);
            gCachedNowPlayingAnchorElapsed = el;
            gCachedNowPlayingAnchorAt = [[NSDate date] timeIntervalSince1970];
            gCachedNowPlayingRate = 0.0;
        }
        gForceTelemetryReportUntil = [[NSDate date] timeIntervalSince1970] + 4.0;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CASendMediaTelemetryToSpringBoard(bundleID);
        });
        return;
    }
    if ([pkt hasPrefix:@"MC_SKIP|"]) {
        double delta = [[pkt substringFromIndex:8] doubleValue];
        BOOL pl = NO; double curEl = 0.0, curDur = 0.0; NSString *tt = nil;
        CAComputeCurrentMediaProgress(&pl, &curEl, &curDur, &tt);
        MPRemoteCommandCenter *rcc = [MPRemoteCommandCenter sharedCommandCenter];
        MPSkipIntervalCommand *skipCmd = (delta >= 0.0) ? rcc.skipForwardCommand : rcc.skipBackwardCommand;
        if (skipCmd && skipCmd.isEnabled && !CAPrimaryTrackedAVPlayer()) {
            CAInvokeMPRemoteCommandWithOptions(skipCmd,
                                               (delta >= 0.0) ? 17 /* kMRSkipForward */ : 18 /* kMRSkipBackward */,
                                               @{ @"kMRMediaRemoteOptionSkipInterval" : @(fabs(delta)) });
            gCachedNowPlayingAnchorElapsed = MAX(0.0, curEl + delta);
            gCachedNowPlayingAnchorAt = [[NSDate date] timeIntervalSince1970];
            CASendMediaTelemetryToSpringBoard(bundleID);
        } else {
            CASeekClientMediaToSeconds(MAX(0.0, curEl + delta), bundleID);
        }
        return;
    }
    if ([pkt hasPrefix:@"MC_SEEK|"]) {
        double target = [[pkt substringFromIndex:8] doubleValue];
        CASeekClientMediaToSeconds(target, bundleID);
        return;
    }
    if ([pkt isEqualToString:@"MC_NEXT"]) {
        CAInvokeMPRemoteCommandWithOptions([MPRemoteCommandCenter sharedCommandCenter].nextTrackCommand, 4 /* kMRNextTrack */, nil);
        gForceTelemetryReportUntil = [[NSDate date] timeIntervalSince1970] + 4.0;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CASendMediaTelemetryToSpringBoard(bundleID);
        });
        return;
    }
    if ([pkt isEqualToString:@"MC_PREV"]) {
        CAInvokeMPRemoteCommandWithOptions([MPRemoteCommandCenter sharedCommandCenter].previousTrackCommand, 5 /* kMRPreviousTrack */, nil);
        gForceTelemetryReportUntil = [[NSDate date] timeIntervalSince1970] + 4.0;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CASendMediaTelemetryToSpringBoard(bundleID);
        });
        return;
    }

    if ([pkt isEqualToString:@"KB_FOCUS_SCAN"]) {
        UIResponder *r = CACurrentKeyInputFirstResponder();
        if (!r && gLastFocusedKeyInput) {
            UIResponder *prev = gLastFocusedKeyInput;
            if (![prev isKindOfClass:[UIView class]] || (((UIView *)prev).window && !((UIView *)prev).hidden)) {
                r = prev;
            }
        }
        if (!r) {
            for (UIWindow *w in [CAAllAppWindows() reverseObjectEnumerator]) {
                if (w.hidden) continue;
                r = CAFindVisibleEditableInputInView(w);
                if (r) break;
            }
        }
        if (r) {
            if ([r isKindOfClass:[UIView class]]) {
                UIWindow *w = ((UIView *)r).window;
                if (w && !w.isKeyWindow) [w makeKeyWindow];
            }
            if (![r isFirstResponder]) {
                [r becomeFirstResponder];
            }
            CAReportKeyInputFocus(r, bundleID, @"KB_FOCUS_SCAN");
        }
        return;
    }

    UIResponder *r = CACurrentKeyInputFirstResponder();
    if ([pkt isEqualToString:@"BLUR"]) {
        if (r) [r resignFirstResponder];
        else if (gLastFocusedKeyInput) [gLastFocusedKeyInput resignFirstResponder];
        return;
    }
    if (!r && gLastFocusedKeyInput) {
        UIResponder *prev = gLastFocusedKeyInput;
        if (![prev isKindOfClass:[UIView class]] || (((UIView *)prev).window && !((UIView *)prev).hidden)) {
            r = prev;
            if ([r isKindOfClass:[UIView class]]) {
                UIWindow *w = ((UIView *)r).window;
                if (w && !w.isKeyWindow) [w makeKeyWindow];
            }
            if (![r isFirstResponder]) {
                [r becomeFirstResponder];
            }
        }
    }
    r = CAResolveEditableResponder(r) ?: r;
    if (!r || ![r conformsToProtocol:@protocol(UIKeyInput)]) return;
    gLastFocusedKeyInput = r;
    id<UIKeyInput> keyIn = (id<UIKeyInput>)r;

    if ([pkt hasPrefix:@"KEY|"]) {
        NSString *ch = [pkt substringFromIndex:4];
        if (ch.length) {
            if ([r isKindOfClass:[UITextField class]]) {
                UITextField *tf = (UITextField *)r;
                NSString *before = tf.text ?: @"";
                [keyIn insertText:ch];
                if ([(tf.text ?: @"") isEqualToString:before]) {
                    NSRange endRange = NSMakeRange(before.length, 0);
                    BOOL allow = YES;
                    if ([tf.delegate respondsToSelector:@selector(textField:shouldChangeCharactersInRange:replacementString:)]) {
                        allow = [tf.delegate textField:tf shouldChangeCharactersInRange:endRange replacementString:ch];
                    }
                    if (allow) {
                        tf.text = [before stringByAppendingString:ch];
                    }
                }
            } else if ([r isKindOfClass:[UITextView class]]) {
                UITextView *tv = (UITextView *)r;
                NSString *before = tv.text ?: @"";
                [keyIn insertText:ch];
                if ([(tv.text ?: @"") isEqualToString:before]) {
                    tv.text = [before stringByAppendingString:ch];
                }
            } else {
                [keyIn insertText:ch];
            }
            CANotifyResponderTextChanged(r, bundleID);
        }
    } else if ([pkt isEqualToString:@"BS"]) {
        if ([r isKindOfClass:[UITextField class]]) {
            UITextField *tf = (UITextField *)r;
            NSString *before = tf.text ?: @"";
            [keyIn deleteBackward];
            if (before.length > 0 && [(tf.text ?: @"") isEqualToString:before]) {
                NSRange lastRange = [before rangeOfComposedCharacterSequenceAtIndex:(before.length - 1)];
                BOOL allow = YES;
                if ([tf.delegate respondsToSelector:@selector(textField:shouldChangeCharactersInRange:replacementString:)]) {
                    allow = [tf.delegate textField:tf shouldChangeCharactersInRange:lastRange replacementString:@""];
                }
                if (allow) {
                    tf.text = [before substringToIndex:lastRange.location];
                }
            }
        } else if ([r isKindOfClass:[UITextView class]]) {
            UITextView *tv = (UITextView *)r;
            NSString *before = tv.text ?: @"";
            [keyIn deleteBackward];
            if (before.length > 0 && [(tv.text ?: @"") isEqualToString:before]) {
                NSRange lastRange = [before rangeOfComposedCharacterSequenceAtIndex:(before.length - 1)];
                tv.text = [before substringToIndex:lastRange.location];
            }
        } else {
            [keyIn deleteBackward];
        }
        CANotifyResponderTextChanged(r, bundleID);
    } else if ([pkt isEqualToString:@"CLR"]) {
        if ([r isKindOfClass:[UITextField class]]) {
            ((UITextField *)r).text = @"";
        } else if ([r isKindOfClass:[UITextView class]]) {
            ((UITextView *)r).text = @"";
        } else {
            for (int i = 0; i < 48 && [keyIn hasText]; i++) {
                [keyIn deleteBackward];
            }
        }
        CANotifyResponderTextChanged(r, bundleID);
    } else if ([pkt isEqualToString:@"RET"]) {
        if ([r isKindOfClass:[UITextField class]]) {
            UITextField *tf = (UITextField *)r;
            BOOL handled = NO;
            if ([tf.delegate respondsToSelector:@selector(textFieldShouldReturn:)]) {
                handled = [tf.delegate textFieldShouldReturn:tf];
            }
            [tf sendActionsForControlEvents:UIControlEventEditingDidEndOnExit];
            // Also notify enclosing UISearchBar delegate if this field belongs to a UISearchBar
            UIView *cur = tf.superview;
            for (int d = 0; cur && d < 6; d++, cur = cur.superview) {
                if ([cur isKindOfClass:[UISearchBar class]]) {
                    UISearchBar *sb = (UISearchBar *)cur;
                    if ([sb.delegate respondsToSelector:@selector(searchBarSearchButtonClicked:)]) {
                        [sb.delegate searchBarSearchButtonClicked:sb];
                        handled = YES;
                    }
                    break;
                }
            }
            if (!handled) {
                [keyIn insertText:@"\n"];
            }
            [tf resignFirstResponder];
        } else {
            [keyIn insertText:@"\n"];
            [r resignFirstResponder];
        }
    }
}

static void CAStartClientKeyboardBridge(NSString *bundleID) {
    if (!bundleID.length) return;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) return;
        int one = 1;
        ioctl(fd, FIONBIO, &one);
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(0);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
            CALogWarn(@"KB", @"Client KB UDP bind failed in %@ (errno=%d)", bundleID, errno);
            close(fd);
            return;
        }
        socklen_t alen = sizeof(addr);
        if (getsockname(fd, (struct sockaddr *)&addr, &alen) == 0) {
            gClientKBPort = ntohs(addr.sin_port);
        }
        if (gClientKBPort <= 1024) {
            close(fd);
            return;
        }

        gClientKBSock = fd;
        gClientKBQueue = dispatch_queue_create("com.carair.client.kb", DISPATCH_QUEUE_SERIAL);
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, gClientKBQueue);
        dispatch_source_set_event_handler(src, ^{
            char buf[512];
            while (1) {
                ssize_t n = recvfrom(gClientKBSock, buf, sizeof(buf) - 1, MSG_DONTWAIT, NULL, NULL);
                if (n <= 0) break;
                buf[n] = '\0';
                NSString *msg = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
                if (msg.length) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        CAHandleIncomingKeyboardPacketOnMain(msg, bundleID);
                    });
                }
            }
        });
        dispatch_resume(src);
        gClientKBSource = src;

        CASendUDPToSpringBoard([NSString stringWithFormat:@"KB_REG|%@|%u", bundleID, gClientKBPort]);

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        void (^reRegisterKBPort)(void) = ^{
            if (gClientKBPort > 1024) {
                CASendUDPToSpringBoard([NSString stringWithFormat:@"KB_REG|%@|%u", bundleID, gClientKBPort]);
            }
        };
        [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { reRegisterKBPort(); }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { reRegisterKBPort(); }];
        static int sKBRegCPTok = 0;
        notify_register_dispatch("com.carair.carplay.active", &sKBRegCPTok, dispatch_get_main_queue(), ^(int tok) {
            uint64_t active = 0;
            notify_get_state(tok, &active);
            if (active == 1) reRegisterKBPort();
        });

        void (^reportFocusFromNote)(NSNotification *, NSString *) = ^(NSNotification *n, NSString *tag) {
            id obj = n.object;
            dispatch_async(dispatch_get_main_queue(), ^{
                CAReportKeyInputFocus([obj isKindOfClass:[UIResponder class]] ? (UIResponder *)obj : nil, bundleID, tag);
            });
        };
        [nc addObserverForName:UITextFieldTextDidBeginEditingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reportFocusFromNote(n, @"UITextFieldDidBegin"); }];
        [nc addObserverForName:UITextViewTextDidBeginEditingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reportFocusFromNote(n, @"UITextViewDidBegin"); }];
        [nc addObserverForName:UIKeyboardWillShowNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reportFocusFromNote(n, @"UIKeyboardWillShow"); }];
        [nc addObserverForName:UIKeyboardDidShowNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reportFocusFromNote(n, @"UIKeyboardDidShow"); }];

        void (^reportChange)(NSNotification *) = ^(NSNotification *n) {
            UIResponder *r = CAResolveEditableResponder(n.object) ?: CACurrentKeyInputFirstResponder();
            if (r) {
                gLastFocusedKeyInput = r;
                CASendUDPToSpringBoard([NSString stringWithFormat:@"KB_TEXT|%@|%@", bundleID, CAExtractTextFromResponder(r)]);
            }
        };
        [nc addObserverForName:UITextFieldTextDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reportChange(n); }];
        [nc addObserverForName:UITextViewTextDidChangeNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n) { reportChange(n); }];

        void (^reportBlur)(BOOL) = ^(BOOL fromKeyboardHide) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (CACurrentKeyInputFirstResponder()) return;
                if (gLastFocusedKeyInput && [gLastFocusedKeyInput isFirstResponder]) return;
                // On iOS 15 CarPlay-hosted scenes, UIKeyboardWillHide often fires right after focus because the iPhone
                // is locked; never let that transient system keyboard hide slam CarAir's On-Car Keyboard shut!
                if (fromKeyboardHide && ([[NSDate date] timeIntervalSince1970] - gLastKBFocusSentAt) < 0.80) {
                    return;
                }
                CASendUDPToSpringBoard([NSString stringWithFormat:@"KB_BLUR|%@", bundleID]);
            });
        };
        [nc addObserverForName:UITextFieldTextDidEndEditingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { reportBlur(NO); }];
        [nc addObserverForName:UITextViewTextDidEndEditingNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { reportBlur(NO); }];
        [nc addObserverForName:UIKeyboardWillHideNotification object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *n) { reportBlur(YES); }];
    });
}

#pragma mark - Waze Mod v5.23.0 Safe Chained Telemetry Hooks

static NSTimeInterval gLastNavPollSentAt = 0;
static NSTimeInterval gLastAlertSentAt = 0;
static NSInteger gCachedWazeSpeed = -1;
static NSInteger gCachedWazeLimit = -1;

typedef void (*CASpeedometerIMP)(id, SEL, NSInteger, NSInteger, id, NSInteger, BOOL, BOOL);
static CASpeedometerIMP gOrigSpeedometerIMP = NULL;

static void CAHookedSpeedometerUpdate(id self, SEL _cmd,
                                      NSInteger currentSpeed,
                                      NSInteger allowedSpeed,
                                      id units,
                                      NSInteger alertOffset,
                                      BOOL alertOffsetFixed,
                                      BOOL debugLimit) {
    if (gOrigSpeedometerIMP) {
        gOrigSpeedometerIMP(self, _cmd, currentSpeed, allowedSpeed, units, alertOffset, alertOffsetFixed, debugLimit);
    }
    NSInteger spd = MAX(0, currentSpeed);
    NSInteger lim = (allowedSpeed > 0 && allowedSpeed <= 160) ? allowedSpeed : 0;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (spd != gCachedWazeSpeed || lim != gCachedWazeLimit || (now - gLastSpeedometerUpdateAt) >= 1.5) {
        gCachedWazeSpeed = spd;
        gCachedWazeLimit = lim;
        gLastSpeedometerUpdateAt = now;
        CASendUDPToSpringBoard([NSString stringWithFormat:@"WAZE|spd=%ld|lim=%ld|src=waze", (long)spd, (long)lim]);
    }
}

typedef void (*CALocationUpdateIMP)(id, SEL, id, NSArray<CLLocation *> *);
static CALocationUpdateIMP gOrigWazeLocMgrIMP = NULL;
static CALocationUpdateIMP gOrigLocCtrlIMP = NULL;

static void CAHandleWazeLocations(NSArray<CLLocation *> *locs) {
    NSInteger kmh = CAComputeSpeedKmhFromLocations(locs);
    if (kmh < 0) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    // Yield ONLY when real SpeedometerVC pushed within 1.5s; never pollute gLastSpeedometerUpdateAt here!
    if ((now - gLastSpeedometerUpdateAt) < 1.5) return;
    if (kmh != gCachedWazeSpeed || (now - gLastWazeGPSReportAt) >= 1.0) {
        gCachedWazeSpeed = kmh;
        gLastWazeGPSReportAt = now;
        CASendUDPToSpringBoard([NSString stringWithFormat:@"WAZE|spd=%ld|src=waze_gps", (long)kmh]);
    }
}

static void CAHookedWazeLocMgrUpdate(id self, SEL _cmd, id mgr, NSArray<CLLocation *> *locs) {
    if (gOrigWazeLocMgrIMP) gOrigWazeLocMgrIMP(self, _cmd, mgr, locs);
    CAHandleWazeLocations(locs);
}

static void CAHookedLocCtrlUpdate(id self, SEL _cmd, id mgr, NSArray<CLLocation *> *locs) {
    if (gOrigLocCtrlIMP) gOrigLocCtrlIMP(self, _cmd, mgr, locs);
    CAHandleWazeLocations(locs);
}

typedef void (*CASetNextDirIMP)(id, SEL, id, BOOL);
static CASetNextDirIMP gOrigSetNextDirIMP = NULL;

static void CAHookedSetNextDirection(id self, SEL _cmd, id item, BOOL animated) {
    if (gOrigSetNextDirIMP) gOrigSetNextDirIMP(self, _cmd, item, animated);
    if (!item) {
        CASendUDPToSpringBoard(@"WAZE|nav=0|trn=0|dst=-1|src=waze");
        return;
    }
    NSString *imgName = @"";
    NSString *dirName = @"";
    SEL imgSel = NSSelectorFromString(@"imageName");
    SEL nameSel = NSSelectorFromString(@"name");
    if ([item respondsToSelector:imgSel]) {
        id v = ((id (*)(id, SEL))objc_msgSend)(item, imgSel);
        if ([v isKindOfClass:[NSString class]]) imgName = v;
    }
    if ([item respondsToSelector:nameSel]) {
        id v = ((id (*)(id, SEL))objc_msgSend)(item, nameSel);
        if ([v isKindOfClass:[NSString class]]) dirName = v;
    }
    CASendUDPToSpringBoard([NSString stringWithFormat:@"WAZE|nav=1|trn=%@|st=%@|src=waze",
                            CASanitizeField(imgName), CASanitizeField(dirName)]);
}

typedef void (*CASetStreetIMP)(id, SEL, id, BOOL);
static CASetStreetIMP gOrigSetStreetIMP = NULL;

static void CAHookedSetStreetName(id self, SEL _cmd, id streetName, BOOL hov) {
    if (gOrigSetStreetIMP) gOrigSetStreetIMP(self, _cmd, streetName, hov);
    if ([streetName isKindOfClass:[NSString class]] && [(NSString *)streetName length] > 0) {
        CASendUDPToSpringBoard([NSString stringWithFormat:@"WAZE|st=%@|src=waze", CASanitizeField(streetName)]);
    }
}

typedef id (*CAZeroArgObjIMP)(id, SEL);
static CAZeroArgObjIMP gOrigCurrentNavDataIMP = NULL;

static id CAHookedCurrentNavUpdateData(id self, SEL _cmd) {
    id data = gOrigCurrentNavDataIMP ? gOrigCurrentNavDataIMP(self, _cmd) : nil;
    if (!data) return nil;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if ((now - gLastNavPollSentAt) < 0.75) return data;
    gLastNavPollSentAt = now;

    SEL distSel = NSSelectorFromString(@"distanceToTurn");
    if ([data respondsToSelector:distSel]) {
        NSInteger rawDist = ((NSInteger (*)(id, SEL))objc_msgSend)(data, distSel);
        NSInteger dist = (rawDist >= 0 && rawDist <= 500000) ? rawDist : -1;
        NSString *street = @"";
        SEL sbSel = NSSelectorFromString(@"streetDataBridge");
        SEL snSel = NSSelectorFromString(@"streetName");
        if ([data respondsToSelector:sbSel]) {
            id sb = ((id (*)(id, SEL))objc_msgSend)(data, sbSel);
            if (sb && [sb respondsToSelector:snSel]) {
                id sn = ((id (*)(id, SEL))objc_msgSend)(sb, snSel);
                if ([sn isKindOfClass:[NSString class]]) street = sn;
            }
        }
        if (street.length) {
            CASendUDPToSpringBoard([NSString stringWithFormat:@"WAZE|nav=1|dst=%ld|st=%@|src=waze",
                                    (long)dist, CASanitizeField(street)]);
        } else {
            CASendUDPToSpringBoard([NSString stringWithFormat:@"WAZE|nav=1|dst=%ld|src=waze", (long)dist]);
        }
    }
    return data;
}

static CAZeroArgObjIMP gOrigAlertIconNameIMP = NULL;

static id CAHookedAlertIconName(id self, SEL _cmd) {
    id icon = gOrigAlertIconNameIMP ? gOrigAlertIconNameIMP(self, _cmd) : nil;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if ((now - gLastAlertSentAt) < 0.8) return icon;

    NSString *title = @"";
    SEL cpTitleSel = NSSelectorFromString(@"carplayTitle");
    SEL titleSel = NSSelectorFromString(@"title");
    if ([self respondsToSelector:cpTitleSel]) {
        id v = ((id (*)(id, SEL))objc_msgSend)(self, cpTitleSel);
        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) title = v;
    }
    if (!title.length && [self respondsToSelector:titleSel]) {
        id v = ((id (*)(id, SEL))objc_msgSend)(self, titleSel);
        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) title = v;
    }
    if (!title.length && [icon isKindOfClass:[NSString class]]) {
        title = icon;
    }
    if (title.length) {
        gLastAlertSentAt = now;
        NSInteger dist = -1;
        SEL distSel = NSSelectorFromString(@"distanceMeters");
        if ([self respondsToSelector:distSel]) {
            dist = ((NSInteger (*)(id, SEL))objc_msgSend)(self, distSel);
        }
        CASendUDPToSpringBoard([NSString stringWithFormat:@"WAZE|alr=%@|alrD=%ld|src=waze",
                                CASanitizeField(title), (long)dist]);
    }
    return icon;
}

static BOOL CAChainMethodSafely(const char *clsName, const char *selName, const char *expectedPrefix, IMP replacement, IMP *outOrig) {
    Class cls = objc_getClass(clsName);
    if (!cls) return NO;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    const char *enc = method_getTypeEncoding(m);
    if (expectedPrefix && enc && strncmp(enc, expectedPrefix, strlen(expectedPrefix)) != 0) {
        CALogWarn(@"WAZE", @"Skipped hook [%s %s]: ABI encoding '%s' did not match expected '%s'",
                  clsName, selName, enc, expectedPrefix);
        return NO;
    }
    IMP prev = method_setImplementation(m, replacement);
    if (outOrig) *outOrig = prev;
    return (prev != NULL);
}

static void CAReattachWazeMainWindowToActiveSceneIfNeeded(UIScene *activatingScene, NSString *triggerTag) {
    if (!gIsWazeApp) return;
    if (![activatingScene isKindOfClass:[UIWindowScene class]]) return;
    UIWindowScene *targetWS = (UIWindowScene *)activatingScene;
    if (![targetWS.session.role isEqualToString:UIWindowSceneSessionRoleApplication]) return;

    // Inspect whether targetWS already has Waze's main map root window (non-empty rootViewController)
    UIWindow *existingRootWin = nil;
    for (UIWindow *w in targetWS.windows) {
        if (!w.hidden && w.rootViewController != nil && w.bounds.size.width > 100) {
            existingRootWin = w;
            break;
        }
    }
    if (existingRootWin) {
        CALogInfo(@"WAZE", @"Waze UIWindowScene active (%@): id=%@ state=%ld windows=%lu rootVC=%@ bounds=%@",
                  triggerTag,
                  targetWS.session.persistentIdentifier,
                  (long)targetWS.activationState,
                  (unsigned long)targetWS.windows.count,
                  NSStringFromClass([existingRootWin.rootViewController class]),
                  NSStringFromCGRect(existingRootWin.bounds));
        return;
    }

    // Target UIWindowScene has NO root map window (classic multi-scene black-map bug where Waze's singleton
    // C++ Metal/OpenGL map window is still bound to an earlier UIWindowScene!). Search other scenes and migrate it!
    UIWindow *donorMapWin = nil;
    NSMutableArray<UIWindow *> *extraDonorWindows = [NSMutableArray array];
    UIWindowScene *donorScene = nil;

    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if (sc == targetWS || ![sc isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)sc;
        if (![ws.session.role isEqualToString:UIWindowSceneSessionRoleApplication]) continue;
        for (UIWindow *w in ws.windows) {
            if (w.rootViewController != nil) {
                if (!donorMapWin) {
                    donorMapWin = w;
                    donorScene = ws;
                } else {
                    [extraDonorWindows addObject:w];
                }
            }
        }
    }

    if (donorMapWin) {
        CALogWarn(@"WAZE", @"Detected blank Waze UIWindowScene (%@) while map window (%@) lived on %@! Migrating Metal/OpenGL map window -> active scene!",
                  targetWS.session.persistentIdentifier,
                  NSStringFromClass([donorMapWin.rootViewController class]),
                  donorScene.session.persistentIdentifier);
        donorMapWin.windowScene = targetWS;
        donorMapWin.frame = targetWS.coordinateSpace.bounds;
        donorMapWin.hidden = NO;
        [donorMapWin makeKeyAndVisible];
        for (UIWindow *ew in extraDonorWindows) {
            ew.windowScene = targetWS;
        }
        [donorMapWin setNeedsLayout];
        [donorMapWin layoutIfNeeded];
    } else {
        CALogWarn(@"WAZE", @"Waze UIWindowScene (%@) has 0 root windows and no donor scene yet (totalScenes=%lu)",
                  targetWS.session.persistentIdentifier,
                  (unsigned long)[UIApplication sharedApplication].connectedScenes.count);
    }
}

static void CAInstallWazeSceneMapGuard(void) {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UISceneWillEnterForegroundNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        CAReattachWazeMainWindowToActiveSceneIfNeeded(note.object, @"WillEnterForeground");
    }];
    [nc addObserverForName:UISceneDidActivateNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        CAReattachWazeMainWindowToActiveSceneIfNeeded(note.object, @"DidActivate");
    }];
}

static void CAInstallWazeModCompatibleHooks(void) {
    CAInstallWazeSceneMapGuard();
    // Delay 1.5s on main queue so embedded WazeMod.framework finishes its own _install first, then we chain cleanly!
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if ([sc isKindOfClass:[UIWindowScene class]] &&
                sc.activationState == UISceneActivationStateForegroundActive) {
                CAReattachWazeMainWindowToActiveSceneIfNeeded(sc, @"StartupCheck");
            }
        }
        // Also pre-seed WazeMod.hud.host to localhost:49722/hlp ONLY if user has not set a custom Wi-Fi HUD IP
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        NSString *existingHud = [ud stringForKey:@"WazeMod.hud.host"];
        if (!existingHud.length) {
            [ud setObject:@"127.0.0.1:49722/hlp" forKey:@"WazeMod.hud.host"];
        }

        BOOL okSpd = CAChainMethodSafely("SpeedometerVC",
                                         "speedometerDidUpdateWithCurrentSpeed:allowedSpeed:units:alertOffset:alertOffsetFixed:debugLimit:",
                                         "v56@0:8q16q24@32q40B48B52",
                                         (IMP)CAHookedSpeedometerUpdate,
                                         (IMP *)&gOrigSpeedometerIMP);

        BOOL okLoc1 = CAChainMethodSafely("WazeLocationManager",
                                          "locationManager:didUpdateLocations:",
                                          "v32@0:8@16@24",
                                          (IMP)CAHookedWazeLocMgrUpdate,
                                          (IMP *)&gOrigWazeLocMgrIMP);

        BOOL okLoc2 = CAChainMethodSafely("LocationController",
                                          "locationManager:didUpdateLocations:",
                                          "v32@0:8@16@24",
                                          (IMP)CAHookedLocCtrlUpdate,
                                          (IMP *)&gOrigLocCtrlIMP);

        BOOL okDir = CAChainMethodSafely("DirectionsViewController",
                                         "setNextDirection:animated:",
                                         "v",
                                         (IMP)CAHookedSetNextDirection,
                                         (IMP *)&gOrigSetNextDirIMP);

        BOOL okStr = CAChainMethodSafely("CurrentStreetSignVC",
                                         "setStreetName:hov:",
                                         "v",
                                         (IMP)CAHookedSetStreetName,
                                         (IMP *)&gOrigSetStreetIMP);

        BOOL okNav = CAChainMethodSafely("NavigationStateProviderBridge",
                                         "currentNavigationUpdateData",
                                         "@16@0:8",
                                         (IMP)CAHookedCurrentNavUpdateData,
                                         (IMP *)&gOrigCurrentNavDataIMP);

        BOOL okAlr = CAChainMethodSafely("_TtC77third_party_waze_client_ios_modules_WazeCommonCodeAlerts_WazeCommonCodeAlerts29CommonCodeAlertDescriptorData",
                                         "iconName",
                                         "@16@0:8",
                                         (IMP)CAHookedAlertIconName,
                                         (IMP *)&gOrigAlertIconNameIMP);

        CALogInfo(@"WAZE", @"Chained Waze v5.23.0 + WazeMod hooks: Speedometer=%d LocMgr=%d/%d Directions=%d Street=%d NavBridge=%d Alerts=%d",
                  okSpd, okLoc1, okLoc2, okDir, okStr, okNav, okAlr);
        CASendUDPToSpringBoard(@"WAZE|spd=0|src=waze_ready");
    });
}

%group BridgedClientHooks

#pragma mark - Orientation Unlock for Arbitrary Split-Screen Aspect Ratios

%hook UIApplication

- (UIInterfaceOrientationMask)supportedInterfaceOrientationsForWindow:(UIWindow *)window {
    UIInterfaceOrientationMask orig = %orig;
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        return (orig | UIInterfaceOrientationMaskAllButUpsideDown);
    }
    return orig;
}

- (UIApplicationState)applicationState {
    UIApplicationState orig = %orig;
    // Only keep apps ACTIVELY HOSTED in CarAir (YouTube Search keyboard on iOS 15, Waze Metal map) in active
    // foreground state — NEVER spoof Active for occluded background Apple Maps (prevents 100% CPU / 437% GPU)!
    if (gIsBridgedClient && [CAPrefs shared].enabled && orig == UIApplicationStateInactive &&
        !gClientDeepFrozen && gClientActivelyHostedInCarAir && CAIsCarPlaySessionActiveNow()) {
        return UIApplicationStateActive;
    }
    return orig;
}

- (UIInterfaceOrientation)statusBarOrientation {
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return UIInterfaceOrientationLandscapeRight;
    }
    return %orig;
}

- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) {
        BOOL cpActive = gIsBridgedClient && [CAPrefs shared].enabled && CAIsCarPlaySessionActiveNow();
        BOOL sawEnded = NO;
        for (UITouch *t in event.allTouches) {
            if (t.phase == UITouchPhaseBegan) {
                if (!gIsNavigationApp) {
                    gLastUserTouchInClientAt = [[NSDate date] timeIntervalSince1970];
                }
                if (cpActive && t.window && !t.window.isKeyWindow) {
                    [t.window makeKeyWindow];
                }
            } else if (t.phase == UITouchPhaseEnded) {
                if (!gIsNavigationApp) {
                    gLastUserTouchInClientAt = [[NSDate date] timeIntervalSince1970];
                }
                sawEnded = YES;
            }
        }
        if (cpActive && sawEnded) {
            NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.22 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIResponder *fr = CACurrentKeyInputFirstResponder();
                if (fr) {
                    CAReportKeyInputFocus(fr, bid, @"postTouchScan220ms");
                }
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.52 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIResponder *fr = CACurrentKeyInputFirstResponder();
                if (fr && ([[NSDate date] timeIntervalSince1970] - gLastKBFocusSentAt) > 0.45) {
                    CAReportKeyInputFocus(fr, bid, @"postTouchScan520ms");
                }
            });
        }
    }
    %orig;
}

%end

%hook UIResponder

- (BOOL)becomeFirstResponder {
    if (!gIsBridgedClient || ![CAPrefs shared].enabled || !CAIsEditableKeyInputResponder(self)) {
        return %orig;
    }
    static BOOL sInBecomeFR = NO;
    if (sInBecomeFR) {
        return %orig;
    }
    sInBecomeFR = YES;
    if (CAIsCarPlaySessionActiveNow() && [self isKindOfClass:[UIView class]]) {
        UIWindow *w = ((UIView *)self).window;
        if (w && !w.isKeyWindow) {
            [w makeKeyWindow];
        }
    }
    BOOL ok = %orig;
    sInBecomeFR = NO;
    if (ok || [self isFirstResponder]) {
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
        CAReportKeyInputFocus(self, bid, @"becomeFirstResponder");
        __weak UIResponder *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIResponder *strongSelf = weakSelf;
            if (strongSelf && ([strongSelf isFirstResponder] || CACurrentKeyInputFirstResponder() != nil)) {
                CAReportKeyInputFocus(strongSelf, bid, @"becomeFirstResponder+160ms");
            }
        });
    }
    return ok;
}

%end

%hook UIScene

- (UISceneActivationState)activationState {
    UISceneActivationState orig = %orig;
    if (gIsBridgedClient && [CAPrefs shared].enabled && orig == UISceneActivationStateForegroundInactive &&
        !gClientDeepFrozen && gClientActivelyHostedInCarAir && CAIsCarPlaySessionActiveNow()) {
        return UISceneActivationStateForegroundActive;
    }
    return orig;
}

%end

// Detect when user taps YouTube's (or AVPlayerViewController's) own Fullscreen [ ] button inside 1-Screen mode!
%hook UIWindowScene

- (void)requestGeometryUpdateWithPreferences:(id)preferences errorHandler:(void (^)(NSError *error))errorHandler {
    if (!gIsNavigationApp && gIsBridgedClient && [CAPrefs shared].enabled && preferences) {
        SEL maskSel = NSSelectorFromString(@"interfaceOrientations");
        if ([preferences respondsToSelector:maskSel]) {
            UIInterfaceOrientationMask mask = ((UIInterfaceOrientationMask (*)(id, SEL))objc_msgSend)(preferences, maskSel);
            BOOL wantsLandscapeOnly = ((mask & UIInterfaceOrientationMaskLandscape) != 0) &&
                                      ((mask & UIInterfaceOrientationMaskPortrait) == 0);
            BOOL wantsPortraitOnly  = ((mask & UIInterfaceOrientationMaskPortrait) != 0) &&
                                      ((mask & UIInterfaceOrientationMaskLandscape) == 0);
            NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
            if (bid.length && (wantsLandscapeOnly || wantsPortraitOnly)) {
                CASendUDPToSpringBoard([NSString stringWithFormat:@"CLIENT_FULL|%@|%d", bid, wantsLandscapeOnly ? 1 : 0]);
            }
        }
    }
    %orig;
}

%end

#pragma mark - Wireless CarPlay AirPlay 2 Video Hijack & Screen-Capture Blank Prevention

// Wireless CarPlay runs over AirPlay 2 Wi-Fi! Without blocking allowsExternalPlayback, AVPlayer (YouTube, Safari,
// VidHub, SenPlayer, iSTB) detects the active AirPlay route and replaces the video pane with "Connected to AirPlay"!
%hook AVPlayer

- (BOOL)allowsExternalPlayback {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        return NO;
    }
    return %orig;
}

- (void)setAllowsExternalPlayback:(BOOL)allows {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        %orig(NO);
        return;
    }
    %orig(allows);
}

- (BOOL)usesExternalPlaybackWhileExternalScreenIsActive {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        return NO;
    }
    return %orig;
}

- (void)setUsesExternalPlaybackWhileExternalScreenIsActive:(BOOL)uses {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        %orig(NO);
        return;
    }
    %orig(uses);
}

- (BOOL)isExternalPlaybackActive {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        return NO;
    }
    return %orig;
}

- (void)play {
    if (!gIsNavigationApp) {
        CAEnsureMediaTrackingTables();
        [gTrackedAVPlayers addObject:self];
        CANoteMediaPlaybackRateChanged(1.0f);
    }
    %orig;
}

- (void)playImmediatelyAtRate:(float)rate {
    if (!gIsNavigationApp) {
        CAEnsureMediaTrackingTables();
        [gTrackedAVPlayers addObject:self];
        CANoteMediaPlaybackRateChanged(rate);
    }
    %orig;
}

- (void)pause {
    if (!gIsNavigationApp) {
        CANoteMediaPlaybackRateChanged(0.0f);
    }
    %orig;
}

- (void)setRate:(float)rate {
    if (!gIsNavigationApp) {
        CAEnsureMediaTrackingTables();
        [gTrackedAVPlayers addObject:self];
        CANoteMediaPlaybackRateChanged(rate);
    }
    %orig;
}

%end

// YouTube iOS uses Google's custom HAMPlayer built on AVSampleBufferRenderSynchronizer + AVSampleBufferDisplayLayer!
%hook AVSampleBufferRenderSynchronizer

- (void)setRate:(float)rate {
    if (!gIsNavigationApp) {
        CAEnsureMediaTrackingTables();
        [gTrackedRenderSyncs addObject:self];
        CANoteMediaPlaybackRateChanged(rate);
    }
    %orig;
}

- (void)setRate:(float)rate time:(CMTime)time {
    if (!gIsNavigationApp) {
        CAEnsureMediaTrackingTables();
        [gTrackedRenderSyncs addObject:self];
        CANoteMediaPlaybackRateChanged(rate);
    }
    %orig;
}

%end

%hook MPNowPlayingInfoCenter

- (void)setNowPlayingInfo:(NSDictionary<NSString *, id> *)nowPlayingInfo {
    %orig;
    if (!gIsNavigationApp && nowPlayingInfo) {
        id titleObj = nowPlayingInfo[MPMediaItemPropertyTitle];
        if ([titleObj isKindOfClass:[NSString class]] && [(NSString *)titleObj length] > 0) {
            gCachedNowPlayingTitle = [(NSString *)titleObj copy];
        }
        id durObj = nowPlayingInfo[MPMediaItemPropertyPlaybackDuration];
        if ([durObj respondsToSelector:@selector(doubleValue)]) {
            gCachedNowPlayingDuration = MAX(0.0, [durObj doubleValue]);
        }
        id elObj = nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime];
        if ([elObj respondsToSelector:@selector(doubleValue)]) {
            gCachedNowPlayingAnchorElapsed = MAX(0.0, [elObj doubleValue]);
            gCachedNowPlayingAnchorAt = [[NSDate date] timeIntervalSince1970];
        }
        id rateObj = nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate];
        if ([rateObj respondsToSelector:@selector(doubleValue)]) {
            gCachedNowPlayingRate = [rateObj doubleValue];
            CANoteMediaPlaybackRateChanged((float)gCachedNowPlayingRate);
        }
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
        if (bid.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                CASendMediaTelemetryToSpringBoard(bid);
            });
        }
    }
}

%end

// Wireless CarPlay encodes the display via AirPlay H.264, which sets UIScreen.isCaptured = YES and exposes
// a secondary CarPlay UIScreen in +[UIScreen screens]. Mask both inside bridged phone-UI apps so video players
// (YouTube, Safari, VidHub, SenPlayer, iSTB) and Waze Mod never switch into "External Display / CarPlay Active" lockout.
%hook UIScreen

+ (NSArray<UIScreen *> *)screens {
    NSArray<UIScreen *> *orig = %orig;
    if (gIsBridgedClient && [CAPrefs shared].enabled && orig.count > 1) {
        if (!gIsNavigationApp || [CAPrefs shared].forcePhoneModeForNavApps) {
            UIScreen *main = [UIScreen mainScreen];
            if (main) {
                return @[main];
            }
        }
    }
    return orig;
}

- (UIScreen *)mirroredScreen {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        if (!gIsNavigationApp || [CAPrefs shared].forcePhoneModeForNavApps) {
            return nil;
        }
    }
    return %orig;
}

- (BOOL)isCaptured {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        return NO;
    }
    return %orig;
}

- (UITraitCollection *)traitCollection {
    UITraitCollection *orig = %orig;
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return CAYouTubeIPadTraitOverride(orig);
    }
    return orig;
}

- (CGRect)bounds {
    if (CAIsYouTubeIPadLayoutActiveNow() && self == [UIScreen mainScreen]) {
        CGSize sz = CAYouTubeIPadLogicalSizeNow();
        return CGRectMake(0.0, 0.0, sz.width, sz.height);
    }
    return %orig;
}

%end

#pragma mark - YouTube 2-Column iPad Watch Layout (1-Screen Non-Full CarPlay Only)

%hook UIDevice

- (UIUserInterfaceIdiom)userInterfaceIdiom {
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return UIUserInterfaceIdiomPad;
    }
    return %orig;
}

- (UIDeviceOrientation)orientation {
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return UIDeviceOrientationLandscapeLeft;
    }
    return %orig;
}

%end

// Keep iPhone status bar & keyboard asset idiom intact while YouTube uses Pad idiom on iPhone (YTLite/YouTube-Reborn safe pattern)
%hook UIStatusBarStyleAttributes

- (long long)idiom {
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return 0;
    }
    return %orig;
}

%end

%hook UIKBTree

- (long long)nativeIdiom {
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return 0;
    }
    return %orig;
}

%end

%hook UIKBRenderer

- (long long)assetIdiom {
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return 0;
    }
    return %orig;
}

%end

%hook UITraitCollection

+ (UITraitCollection *)currentTraitCollection {
    UITraitCollection *orig = %orig;
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return CAYouTubeIPadTraitOverride(orig);
    }
    return orig;
}

%end

%hook UIWindow

- (UITraitCollection *)traitCollection {
    UITraitCollection *orig = %orig;
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return CAYouTubeIPadTraitOverride(orig);
    }
    return orig;
}

%end

%hook UIView

- (UITraitCollection *)traitCollection {
    UITraitCollection *orig = %orig;
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return CAYouTubeIPadTraitOverride(orig);
    }
    return orig;
}

%end

%hook UIViewController

- (UITraitCollection *)traitCollection {
    UITraitCollection *orig = %orig;
    if (CAIsYouTubeIPadLayoutActiveNow()) {
        return CAYouTubeIPadTraitOverride(orig);
    }
    return orig;
}

- (void)willTransitionToTraitCollection:(UITraitCollection *)newCollection
              withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    if (CAIsYouTubeIPadLayoutActiveNow() && newCollection) {
        %orig(CAYouTubeIPadTraitOverride(newCollection), coordinator);
        return;
    }
    %orig;
}

%end

#pragma mark - Universal Navigation GPS Speed Hook (Google Maps + Waze) & 24 FPS / 0%-GPU Map Limiter

static const void *kCADelegateLocSwizzledKey = &kCADelegateLocSwizzledKey;

static void CAHookDelegateLocationClassIfNeeded(id delegate) {
    if (!gIsNavigationApp || !delegate) return;
    Class cls = [delegate class];
    if (!cls || objc_getAssociatedObject(cls, kCADelegateLocSwizzledKey)) return;
    SEL sel = @selector(locationManager:didUpdateLocations:);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;

    objc_setAssociatedObject(cls, kCADelegateLocSwizzledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __block IMP origIMP = NULL;
    IMP newIMP = imp_implementationWithBlock(^(id _self, CLLocationManager *mgr, NSArray<CLLocation *> *locations) {
        if (origIMP) {
            ((void (*)(id, SEL, CLLocationManager *, NSArray<CLLocation *> *))origIMP)(_self, sel, mgr, locations);
        }
        CAReportUniversalNavigationLocations(locations);
    });
    origIMP = method_setImplementation(m, newIMP);
}

%hook CLLocationManager

- (void)setDelegate:(id<CLLocationManagerDelegate>)delegate {
    if (gIsNavigationApp && [CAPrefs shared].enabled) {
        CAEnsureNavTrackingTables();
        [gTrackedNavLocManagers addObject:self];
        CAHookDelegateLocationClassIfNeeded(delegate);
    }
    %orig;
}

- (void)startUpdatingLocation {
    if (gIsNavigationApp && [CAPrefs shared].enabled) {
        CAEnsureNavTrackingTables();
        [gTrackedNavLocManagers addObject:self];
        if (self.delegate) {
            CAHookDelegateLocationClassIfNeeded(self.delegate);
        }
        if (gClientDeepFrozen) {
            // Occluded background map (e.g. CarPlay Dashboard Apple Maps behind CarAir) — do NOT spin up GPS!
            self.pausesLocationUpdatesAutomatically = YES;
            @try { self.allowsBackgroundLocationUpdates = NO; } @catch (__unused NSException *e) {}
            return;
        }
        if ((gClientActivelyHostedInCarAir || gClientHeadlessGPSOnly) &&
            CAIsCarPlaySessionActiveNow() && !gClientCarPlayExiting) {
            self.pausesLocationUpdatesAutomatically = NO;
            @try { self.allowsBackgroundLocationUpdates = YES; } @catch (__unused NSException *e) {}
        }
    }
    %orig;
}

- (void)setAllowsBackgroundLocationUpdates:(BOOL)allows {
    if (gIsNavigationApp && [CAPrefs shared].enabled) {
        if (gClientDeepFrozen && allows) {
            %orig(NO);
            return;
        }
        if (!allows && (gClientActivelyHostedInCarAir || gClientHeadlessGPSOnly) &&
            CAIsCarPlaySessionActiveNow() && !gClientCarPlayExiting) {
            %orig(YES);
            return;
        }
    }
    %orig(allows);
}

- (void)setPausesLocationUpdatesAutomatically:(BOOL)pauses {
    if (gIsNavigationApp && [CAPrefs shared].enabled) {
        if (gClientDeepFrozen && !pauses) {
            %orig(YES);
            return;
        }
        if (pauses && (gClientActivelyHostedInCarAir || gClientHeadlessGPSOnly) &&
            CAIsCarPlaySessionActiveNow() && !gClientCarPlayExiting) {
            %orig(NO);
            return;
        }
    }
    %orig(pauses);
}

- (void)stopUpdatingLocation {
    if (gIsNavigationApp && [CAPrefs shared].enabled && gClientHeadlessGPSOnly && !gClientDeepFrozen &&
        CAIsCarPlaySessionActiveNow() && !gClientCarPlayExiting) {
        // Keep GPS location stream alive while driving in 1-Screen Bubble HEADLESS_GPS=1 mode even without an active route!
        return;
    }
    %orig;
}

%end

%hook CADisplayLink

- (void)addToRunLoop:(NSRunLoop *)runloop forMode:(NSRunLoopMode)mode {
    %orig;
    if (!gIsBridgedClient || ![CAPrefs shared].enabled) return;
    if (gIsNavigationApp) {
        CAEnsureNavTrackingTables();
        [gTrackedNavDisplayLinks addObject:self];
        if (gClientDeepFrozen || gClientHeadlessGPSOnly) {
            self.paused = YES;
        } else if (gClientActivelyHostedInCarAir) {
            if (@available(iOS 15.0, *)) {
                self.preferredFrameRateRange = CAFrameRateRangeMake(15.0f, 24.0f, 24.0f);
            } else {
                self.preferredFramesPerSecond = 24;
            }
        }
    } else {
        CAEnsureNavTrackingTables();
        [gTrackedMediaDisplayLinks addObject:self];
        if (gClientActivelyHostedInCarAir && CAIsCarPlaySessionActiveNow()) {
            if (@available(iOS 15.0, *)) {
                self.preferredFrameRateRange = CAFrameRateRangeMake(24.0f, 30.0f, 30.0f);
            } else {
                self.preferredFramesPerSecond = 30;
            }
        }
    }
}

- (void)setPaused:(BOOL)paused {
    if (gIsNavigationApp && (gClientDeepFrozen || gClientHeadlessGPSOnly) && !paused) {
        %orig(YES);
        return;
    }
    %orig(paused);
}

- (void)setPreferredFramesPerSecond:(NSInteger)fps {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        if (gIsNavigationApp && gClientActivelyHostedInCarAir && (fps == 0 || fps > 24)) {
            %orig(24);
            return;
        }
        if (!gIsNavigationApp && gClientActivelyHostedInCarAir && CAIsCarPlaySessionActiveNow() && (fps == 0 || fps > 30)) {
            %orig(30);
            return;
        }
    }
    %orig(fps);
}

- (void)setPreferredFrameRateRange:(CAFrameRateRange)range {
    if (gIsBridgedClient && [CAPrefs shared].enabled) {
        if (gIsNavigationApp && gClientActivelyHostedInCarAir &&
            (range.preferred == 0.0f || range.preferred > 24.0f)) {
            %orig(CAFrameRateRangeMake(15.0f, 24.0f, 24.0f));
            return;
        }
        if (!gIsNavigationApp && gClientActivelyHostedInCarAir && CAIsCarPlaySessionActiveNow() &&
            (range.preferred == 0.0f || range.preferred > 30.0f)) {
            %orig(CAFrameRateRangeMake(24.0f, 30.0f, 30.0f));
            return;
        }
    }
    %orig(range);
}

%end

#pragma mark - AVAudioSession Coexistence (YouTube Video + Waze Mod Vietnamese Voice Ducking)

%hook AVAudioSession

- (BOOL)setCategory:(AVAudioSessionCategory)category error:(NSError **)outError {
    if (gIsBridgedClient && [CAPrefs shared].enabled && [CAPrefs shared].audioMixEnabled) {
        NSString *adjCat = category;
        AVAudioSessionCategoryOptions opts = 0;
        CAAdjustAudioCategoryAndOptions(&adjCat, &opts);
        if (opts != 0) {
            NSError *localErr = nil;
            BOOL ok = [self setCategory:adjCat withOptions:opts error:&localErr];
            if (!ok && localErr) {
                CALogWarn(@"AUDIO", @"AVAudioSession setCategory(%@, opts=%lu) failed: %@ — retrying stock category",
                          adjCat, (unsigned long)opts, localErr);
                return %orig(category, outError);
            }
            if (outError) *outError = localErr;
            return ok;
        }
    }
    return %orig;
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
        withOptions:(AVAudioSessionCategoryOptions)options
              error:(NSError **)outError {
    NSString *adjCat = category;
    AVAudioSessionCategoryOptions adjOpts = options;
    CAAdjustAudioCategoryAndOptions(&adjCat, &adjOpts);
    NSError *localErr = nil;
    BOOL ok = %orig(adjCat, adjOpts, &localErr);
    if (!ok && adjOpts != options) {
        CALogWarn(@"AUDIO", @"AVAudioSession setCategory:withOptions:(%@, %lu) failed (%@) — falling back to original options",
                  adjCat, (unsigned long)adjOpts, localErr);
        return %orig(category, options, outError);
    }
    if (outError) *outError = localErr;
    return ok;
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
               mode:(AVAudioSessionMode)mode
            options:(AVAudioSessionCategoryOptions)options
              error:(NSError **)outError {
    NSString *adjCat = category;
    AVAudioSessionCategoryOptions adjOpts = options;
    CAAdjustAudioCategoryAndOptions(&adjCat, &adjOpts);
    NSError *localErr = nil;
    BOOL ok = %orig(adjCat, mode, adjOpts, &localErr);
    if (!ok && adjOpts != options) {
        CALogWarn(@"AUDIO", @"AVAudioSession setCategory:mode:options:(%@, %@, %lu) failed (%@) — falling back",
                  adjCat, mode, (unsigned long)adjOpts, localErr);
        return %orig(category, mode, options, outError);
    }
    if (outError) *outError = localErr;
    return ok;
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
               mode:(AVAudioSessionMode)mode
 routeSharingPolicy:(AVAudioSessionRouteSharingPolicy)policy
            options:(AVAudioSessionCategoryOptions)options
              error:(NSError **)outError {
    NSString *adjCat = category;
    AVAudioSessionCategoryOptions adjOpts = options;
    CAAdjustAudioCategoryAndOptions(&adjCat, &adjOpts);
    AVAudioSessionRouteSharingPolicy adjPolicy = policy;
    // Apple forbids combining LongFormAudio/LongFormVideo routeSharingPolicy with MixWithOthers (-50); reset to Default
    if ((adjOpts & AVAudioSessionCategoryOptionMixWithOthers) != 0 &&
        adjPolicy != AVAudioSessionRouteSharingPolicyDefault) {
        adjPolicy = AVAudioSessionRouteSharingPolicyDefault;
    }
    NSError *localErr = nil;
    BOOL ok = %orig(adjCat, mode, adjPolicy, adjOpts, &localErr);
    if (!ok && (adjOpts != options || adjPolicy != policy)) {
        CALogWarn(@"AUDIO", @"AVAudioSession setCategory:mode:policy:options: failed (%@) — falling back", localErr);
        return %orig(category, mode, policy, options, outError);
    }
    if (outError) *outError = localErr;
    return ok;
}

- (BOOL)setActive:(BOOL)active
      withOptions:(AVAudioSessionSetActiveOptions)options
            error:(NSError **)outError {
    if (!active && gIsNavigationApp && gIsBridgedClient && [CAPrefs shared].enabled && [CAPrefs shared].audioMixEnabled) {
        options |= AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation;
    }
    return %orig(active, options, outError);
}

%end

%end // group BridgedClientHooks

#pragma mark - Preferences.app CarKitSettings Integration (Pair Vehicles & Reorder Bridged Icons in Settings -> CarPlay)

@interface UIImage (CAPrefsAppIcon)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleID format:(int)format scale:(CGFloat)scale;
@end

static id CAPrefsEnsureCarPlayDeclaration(id decl, NSString *bundleID, NSString *path) {
    if (![CAPrefs shared].enabled || !bundleID.length || ![[CAPrefs shared] isAppBridged:bundleID]) {
        return decl;
    }
    if (!decl) {
        Class cls = NSClassFromString(@"CRCarPlayAppDeclaration");
        if (cls) {
            decl = [[cls alloc] init];
            SEL setBid = NSSelectorFromString(@"setBundleIdentifier:");
            if ([decl respondsToSelector:setBid]) {
                ((void (*)(id, SEL, id))objc_msgSend)(decl, setBid, bundleID);
            }
            SEL setPath = NSSelectorFromString(@"setBundlePath:");
            if (path.length && [decl respondsToSelector:setPath]) {
                ((void (*)(id, SEL, id))objc_msgSend)(decl, setPath, path);
            }
        }
    }
    if (decl) {
        SEL setMaps = NSSelectorFromString(@"setSupportsMaps:");
        if ([decl respondsToSelector:setMaps]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(decl, setMaps, YES);
        }
        SEL setTmpl = NSSelectorFromString(@"setSupportsTemplates:");
        if ([CAPrefs shared].forcePhoneModeForNavApps && [decl respondsToSelector:setTmpl]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(decl, setTmpl, NO);
        }
    }
    return decl;
}

static id CAPrefsApplyCarPlayPolicy(id policy, NSString *bid) {
    if (![CAPrefs shared].enabled || !bid.length || ![[CAPrefs shared] isAppBridged:bid]) {
        return policy;
    }
    if (!policy) {
        Class polCls = NSClassFromString(@"CRCarPlayAppPolicy");
        if (polCls) policy = [[polCls alloc] init];
    }
    if (!policy) return nil;

    SEL s1 = NSSelectorFromString(@"setCarPlaySupported:");
    SEL s2 = NSSelectorFromString(@"setCanDisplayOnCarScreen:");
    SEL s3 = NSSelectorFromString(@"setLaunchUsingSiri:");
    SEL s4 = NSSelectorFromString(@"setLaunchUsingMusicUIService:");
    SEL s5 = NSSelectorFromString(@"setLaunchUsingTemplateUI:");
    if ([policy respondsToSelector:s1]) ((void (*)(id, SEL, BOOL))objc_msgSend)(policy, s1, YES);
    if ([policy respondsToSelector:s2]) ((void (*)(id, SEL, BOOL))objc_msgSend)(policy, s2, YES);
    if ([policy respondsToSelector:s3]) ((void (*)(id, SEL, BOOL))objc_msgSend)(policy, s3, NO);
    if ([policy respondsToSelector:s4]) ((void (*)(id, SEL, BOOL))objc_msgSend)(policy, s4, NO);
    if ([CAPrefs shared].forcePhoneModeForNavApps && [policy respondsToSelector:s5]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(policy, s5, NO);
    }
    return policy;
}

typedef id (*CACRIconForBidIMP)(id, SEL, NSString *);
static CACRIconForBidIMP gOrigCRIconForBidIMP = NULL;

static id CAHookedCRIconForBundleIdentifier(id self, SEL _cmd, NSString *bid) {
    id iconObj = gOrigCRIconForBidIMP ? gOrigCRIconForBidIMP(self, _cmd, bid) : nil;
    if (![CAPrefs shared].enabled || ![bid isKindOfClass:[NSString class]] || !bid.length || ![[CAPrefs shared] isAppBridged:bid]) {
        return iconObj;
    }

    Class iconCls = NSClassFromString(@"CRApplicationIcon");
    SEL initSel = NSSelectorFromString(@"initWithBundleIdentifier:");
    if (!iconObj && iconCls && [iconCls instancesRespondToSelector:initSel]) {
        iconObj = ((id (*)(id, SEL, id))objc_msgSend)([iconCls alloc], initSel, bid);
    }
    if (iconObj) {
        SEL getImgSel = NSSelectorFromString(@"iconImage");
        SEL setImgSel = NSSelectorFromString(@"setIconImage:");
        UIImage *curImg = [iconObj respondsToSelector:getImgSel] ? ((id (*)(id, SEL))objc_msgSend)(iconObj, getImgSel) : nil;
        if (!curImg && [iconObj respondsToSelector:setImgSel] &&
            [UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
            UIImage *appImg = [UIImage _applicationIconImageForBundleIdentifier:bid format:0 scale:[UIScreen mainScreen].scale];
            if (appImg) {
                ((void (*)(id, SEL, id))objc_msgSend)(iconObj, setImgSel, appImg);
            }
        }
        SEL getNameSel = NSSelectorFromString(@"displayName");
        SEL setNameSel = NSSelectorFromString(@"setDisplayName:");
        NSString *curName = [iconObj respondsToSelector:getNameSel] ? ((id (*)(id, SEL))objc_msgSend)(iconObj, getNameSel) : nil;
        if ((!curName || !curName.length) && [iconObj respondsToSelector:setNameSel]) {
            NSString *resolvedName = nil;
            Class proxyCls = NSClassFromString(@"LSApplicationProxy");
            SEL proxySel = NSSelectorFromString(@"applicationProxyForIdentifier:");
            SEL locSel = NSSelectorFromString(@"localizedName");
            if (proxyCls && [proxyCls respondsToSelector:proxySel]) {
                id proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyCls, proxySel, bid);
                if (proxy && [proxy respondsToSelector:locSel]) {
                    resolvedName = ((id (*)(id, SEL))objc_msgSend)(proxy, locSel);
                }
            }
            if (!resolvedName.length) resolvedName = [[bid componentsSeparatedByString:@"."] lastObject] ?: bid;
            ((void (*)(id, SEL, id))objc_msgSend)(iconObj, setNameSel, resolvedName);
        }
    }
    return iconObj;
}

static void CAInstallCarKitSettingsBundleHooksIfNeeded(void) {
    static BOOL sHooked = NO;
    if (sHooked) return;
    Class pmCls = NSClassFromString(@"CRHomeScreenPersistenceManager");
    if (!pmCls) return;
    Method m = class_getInstanceMethod(pmCls, NSSelectorFromString(@"_iconForBundleIdentifier:"));
    if (m) {
        gOrigCRIconForBidIMP = (CACRIconForBidIMP)method_setImplementation(m, (IMP)CAHookedCRIconForBundleIdentifier);
        sHooked = YES;
        CALogInfo(@"CARPLAY", @"Hooked CarKitSettings CRHomeScreenPersistenceManager inside Preferences.app for bridged icon layout!");
    }
}

%group PreferencesCarKitHooks

%hook CRCarPlayAppDeclaration

+ (id)declarationForBundleIdentifier:(NSString *)bundleID entitlements:(id)ents infoPlist:(id)info {
    return CAPrefsEnsureCarPlayDeclaration(%orig, bundleID, nil);
}

+ (id)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents {
    return CAPrefsEnsureCarPlayDeclaration(%orig, bundleID, nil);
}

+ (id)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents bundlePath:(NSString *)path {
    return CAPrefsEnsureCarPlayDeclaration(%orig, bundleID, path);
}

+ (id)declarationForAppProxy:(id)proxy {
    SEL idSel = NSSelectorFromString(@"applicationIdentifier");
    NSString *bid = (proxy && [proxy respondsToSelector:idSel]) ? ((id (*)(id, SEL))objc_msgSend)(proxy, idSel) : nil;
    return CAPrefsEnsureCarPlayDeclaration(%orig, bid, nil);
}

%end

%hook CRCarPlayAppPolicyEvaluator

- (id)effectivePolicyForAppDeclaration:(id)decl {
    SEL bSel = NSSelectorFromString(@"bundleIdentifier");
    NSString *bid = (decl && [decl respondsToSelector:bSel]) ? ((id (*)(id, SEL))objc_msgSend)(decl, bSel) : nil;
    return CAPrefsApplyCarPlayPolicy(%orig, bid);
}

- (id)effectivePolicyForAppDeclaration:(id)decl inVehicleWithCertificateSerial:(id)serial {
    SEL bSel = NSSelectorFromString(@"bundleIdentifier");
    NSString *bid = (decl && [decl respondsToSelector:bSel]) ? ((id (*)(id, SEL))objc_msgSend)(decl, bSel) : nil;
    return CAPrefsApplyCarPlayPolicy(%orig, bid);
}

%end

%end // group PreferencesCarKitHooks

#pragma mark - Unsolicited Apple Music CarPlay Auto-Play Blocker (com.apple.Music)

static BOOL CAShouldBlockUnsolicitedAppleMusicNow(void) {
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateActive) {
        return NO; // User actively using Apple Music on unlocked iPhone!
    }
    static int sCPTok = -1;
    static int sAllowTok = -1;
    if (sCPTok == -1) notify_register_check("com.carair.carplay.active", &sCPTok);
    if (sAllowTok == -1) notify_register_check("com.carair.music.allowed", &sAllowTok);
    uint64_t cpActive = 0, musicAllowed = 0;
    if (sCPTok != -1) notify_get_state(sCPTok, &cpActive);
    if (sAllowTok != -1) notify_get_state(sAllowTok, &musicAllowed);
    return (cpActive == 1 && musicAllowed == 0);
}

%group AppleMusicAutoPlayGuard

%hook AVPlayer

- (void)play {
    if (CAShouldBlockUnsolicitedAppleMusicNow()) {
        CALogInfo(@"AUDIO", @"[MUSIC-GUARD] Blocked unsolicited background CarPlay AVPlayer.play inside com.apple.Music!");
        return;
    }
    %orig;
}

- (void)playImmediatelyAtRate:(float)rate {
    if (rate > 0.0f && CAShouldBlockUnsolicitedAppleMusicNow()) {
        CALogInfo(@"AUDIO", @"[MUSIC-GUARD] Blocked unsolicited background CarPlay playImmediatelyAtRate inside com.apple.Music!");
        return;
    }
    %orig;
}

- (void)setRate:(float)rate {
    if (rate > 0.0f && CAShouldBlockUnsolicitedAppleMusicNow()) {
        CALogInfo(@"AUDIO", @"[MUSIC-GUARD] Blocked unsolicited background CarPlay setRate(%.1f) inside com.apple.Music!", rate);
        %orig(0.0f);
        return;
    }
    %orig;
}

%end

%end // group AppleMusicAutoPlayGuard

%ctor {
    @autoreleasepool {
        NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
        if ([bundleID isEqualToString:@"com.apple.Music"]) {
            %init(AppleMusicAutoPlayGuard);
            return;
        }
        if ([bundleID isEqualToString:@"com.apple.Preferences"]) {
            dlopen("/System/Library/PrivateFrameworks/CarKit.framework/CarKit", RTLD_NOW);
            [CAPrefs shared];
            %init(PreferencesCarKitHooks);
            CAInstallCarKitSettingsBundleHooksIfNeeded();
            [[NSNotificationCenter defaultCenter] addObserverForName:NSBundleDidLoadNotification
                                                              object:nil
                                                               queue:[NSOperationQueue mainQueue]
                                                          usingBlock:^(__unused NSNotification *note) {
                CAInstallCarKitSettingsBundleHooksIfNeeded();
            }];
            return;
        }
        // v2.5.0 Power Saver (iOS 15 & iOS 16): Zero-overhead early exit for ALL App Extensions (.appex:
        // WidgetKit, LiveActivities, NotificationService, FileProvider, CacheDelete), XPC services, and
        // system daemons (remindd, locationd, mediasetupd, assistivetouchd, InCallService, Sileo, Dopamine...).
        NSString *bundlePath = [[NSBundle mainBundle] bundlePath] ?: @"";
        if (!bundleID.length ||
            ![bundlePath hasSuffix:@".app"] ||
            [bundlePath containsString:@".appex"] ||
            [bundlePath hasPrefix:@"/System/Library/"] ||
            [bundleID isEqualToString:@"com.apple.springboard"] ||
            [bundleID isEqualToString:@"com.apple.CarPlayApp"] ||
            [bundleID isEqualToString:@"com.apple.InCallService"] ||
            [bundleID isEqualToString:@"com.apple.CarPlayWallpaper"] ||
            [bundleID isEqualToString:@"com.apple.PosterBoard"] ||
            [bundleID isEqualToString:@"com.apple.Spotlight"] ||
            [bundleID isEqualToString:@"com.apple.Siri"] ||
            [bundleID isEqualToString:@"com.apple.ScreenshotServicesService"] ||
            [bundleID isEqualToString:@"com.apple.SharingViewService"] ||
            [bundleID isEqualToString:@"org.coolstar.SileoStore"] ||
            [bundleID isEqualToString:@"com.opa334.Dopamine"] ||
            [bundleID hasPrefix:@"com.apple.CarPlay"] ||
            [bundleID hasPrefix:@"com.apple.WebKit"] ||
            [bundleID hasPrefix:@"com.apple.UIKit"]) {
            return;
        }

        CAPrefs *prefs = [CAPrefs shared];
        // If prefs plist IS readable on disk (unsandboxed app) and explicitly disabled/unbridged, respect immediately.
        // If unreadable due to App Sandbox, assume bridged initially and sync authoritative flags from SpringBoard via UDP!
        if (prefs.prefsFileReadableOnDisk) {
            if (!prefs.enabled || ![prefs isAppBridged:bundleID]) {
                return;
            }
        }

        gIsBridgedClient = YES;
        gIsNavigationApp = CAIsNavigationBundleID(bundleID);
        gIsWazeApp = ([bundleID isEqualToString:@"com.waze.iphone"] || [bundleID.lowercaseString containsString:@"waze"]);
        gIsYouTubeApp = [bundleID isEqualToString:@"com.google.ios.youtube"];

        CALogInstallCrashAndMemoryMonitors(bundleID);
        if (prefs.prefsFileReadableOnDisk) {
            CALogInfo(@"CLIENT", @"CarAirClient v2.5.4 loaded in %@ (isNav=%d, isWaze=%d, isYT=%d, ytIPadBoot=%d, diskPrefsReadable=1, powerSaver=1)",
                      bundleID, gIsNavigationApp, gIsWazeApp, gIsYouTubeApp, CAIsYouTubeIPadLayoutActiveNow());
            CAStartClientKeyboardBridge(bundleID);
        } else if (gIsYouTubeApp) {
            CALogInfo(@"CLIENT", @"CarAirClient v2.5.4 loaded in com.google.ios.youtube (ytIPadBoot=%d)",
                      CAIsYouTubeIPadLayoutActiveNow());
        }

        %init(BridgedClientHooks);
        if (gIsYouTubeApp) {
            CAInstallYouTubeIPadClassHooks();
        }
        CASyncPrefsOverUDPAsync(bundleID);

        if (gIsYouTubeApp) {
            static int sYTiPadListenTok = 0;
            notify_register_dispatch("com.carair.yt.ipad", &sYTiPadListenTok, dispatch_get_main_queue(), ^(__unused int tok) {
                CARefreshYouTubeIPadLayoutOnMain();
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                Class ytCls = objc_getClass("YTCommonUtils");
                SEL isIPadSel = NSSelectorFromString(@"isIPad");
                BOOL ytPad = (ytCls && [ytCls respondsToSelector:isIPadSel])
                    ? ((BOOL (*)(id, SEL))objc_msgSend)(ytCls, isIPadSel) : NO;
                CGRect scrB = [UIScreen mainScreen].bounds;
                UIWindow *kw = CAAllAppWindows().firstObject;
                CGRect winB = kw ? kw.bounds : CGRectZero;
                UITraitCollection *tc = kw ? kw.traitCollection : nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                long sbOrient = (long)[UIApplication sharedApplication].statusBarOrientation;
#pragma clang diagnostic pop
                CALogInfo(@"CLIENT", @"[YT-IPAD-DIAG] active=%d ytIsIPad=%d devIdiom=%ld scrBounds=%@ winBounds=%@ hSC=%ld vSC=%ld sbOrient=%ld",
                          CAIsYouTubeIPadLayoutActiveNow(), ytPad, (long)[UIDevice currentDevice].userInterfaceIdiom,
                          NSStringFromCGRect(scrB), NSStringFromCGRect(winB),
                          (long)(tc ? tc.horizontalSizeClass : -1), (long)(tc ? tc.verticalSizeClass : -1),
                          sbOrient);
            });
        }

        if (gIsNavigationApp) {
            static int sNavCPTok = 0;
            notify_register_dispatch("com.carair.carplay.active", &sNavCPTok, dispatch_get_main_queue(), ^(int tok) {
                uint64_t active = 0;
                notify_get_state(tok, &active);
                if (active == 0) {
                    gClientActivelyHostedInCarAir = NO;
                    gClientCarPlayExiting = YES;
                    gClientDeepFrozen = NO;
                    if (gClientHeadlessGPSOnly) {
                        gClientHeadlessGPSOnly = NO;
                    }
                    CAApplyNavRenderThrottleState();
                    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive && gTrackedNavLocManagers) {
                        for (CLLocationManager *lm in gTrackedNavLocManagers) {
                            if (lm) {
                                lm.pausesLocationUpdatesAutomatically = YES;
                                @try { lm.allowsBackgroundLocationUpdates = NO; } @catch (__unused NSException *e) {}
                                [lm stopUpdatingLocation];
                            }
                        }
                        CALogInfo(@"WAZE", @"[CARPLAY-EXIT] CarPlay disconnected — released background GPS inside %@.", bundleID);
                    }
                } else {
                    gClientCarPlayExiting = NO;
                    if ((gClientActivelyHostedInCarAir || gClientHeadlessGPSOnly) && !gClientDeepFrozen && gTrackedNavLocManagers) {
                        for (CLLocationManager *lm in gTrackedNavLocManagers) {
                            if (lm) {
                                lm.pausesLocationUpdatesAutomatically = NO;
                                @try { lm.allowsBackgroundLocationUpdates = YES; } @catch (__unused NSException *e) {}
                            }
                        }
                    }
                }
            });
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                              object:nil
                                                               queue:[NSOperationQueue mainQueue]
                                                          usingBlock:^(__unused NSNotification *note) {
                if ((gClientHeadlessGPSOnly || gClientDeepFrozen) && !CAIsCarPlaySessionActiveNow()) {
                    gClientHeadlessGPSOnly = NO;
                    gClientDeepFrozen = NO;
                    CAApplyNavRenderThrottleState();
                }
            }];
        } else {
            static int sMediaCPTok = 0;
            notify_register_dispatch("com.carair.carplay.active", &sMediaCPTok, dispatch_get_main_queue(), ^(int tok) {
                uint64_t active = 0;
                notify_get_state(tok, &active);
                if (active == 0) {
                    gClientActivelyHostedInCarAir = NO;
                    CAApplyMediaDisplayLinkCap(NO);
                }
            });
        }

        if (!gIsNavigationApp) {
            [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionInterruptionNotification
                                                              object:nil
                                                               queue:[NSOperationQueue mainQueue]
                                                          usingBlock:^(NSNotification *note) {
                if (!gIsBridgedClient || !CAIsCarPlaySessionActiveNow()) return;
                NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
                NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
                if (type == AVAudioSessionInterruptionTypeBegan) {
                    BOOL wasPlaying = CAClientIsMediaPlayingNow() ||
                                      gClientMediaActivelyPlaying ||
                                      ((now - gLastClientMediaPlayingAt) <= 3.0 && (now - gLastUserTouchInClientAt) > 1.25);
                    if (wasPlaying) {
                        gArmedCarCameraMediaResume = YES;
                        gArmedCarCameraAt = now;
                        CASendUDPToSpringBoard([NSString stringWithFormat:@"MEDIA_WAS_PLAYING|%@", bundleID]);
                        CALogInfo(@"AUDIO", @"[VF8-CAMERA] AVAudioSession interruption began while %@ was playing — armed auto-resume.", bundleID);
                    }
                } else if (type == AVAudioSessionInterruptionTypeEnded) {
                    if (gArmedCarCameraMediaResume) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            CAResumeClientMediaIfArmed(bundleID, @"AVAudioSessionInterruptionEnded");
                        });
                    }
                }
            }];
        }

        [[NSNotificationCenter defaultCenter] addObserverForName:AVAudioSessionRouteChangeNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            if (!gIsBridgedClient || !CAIsCarPlaySessionActiveNow()) return;
            NSUInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
            AVAudioSessionRouteDescription *route = [AVAudioSession sharedInstance].currentRoute;
            NSMutableArray *ports = [NSMutableArray array];
            for (AVAudioSessionPortDescription *p in route.outputs) {
                [ports addObject:[NSString stringWithFormat:@"%@(%@)", p.portType ?: @"?", p.portName ?: @"?"]];
            }
            CALogInfo(@"AUDIO", @"Audio route changed (reason=%lu) -> outputs=[%@]",
                      (unsigned long)reason, [ports componentsJoinedByString:@", "]);
        }];

        if (gIsWazeApp) {
            CAInstallWazeModCompatibleHooks();
        }
    }
}
