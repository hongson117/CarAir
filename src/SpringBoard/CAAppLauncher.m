#import "CAAppLauncher.h"
#import "CACarPlayManager.h"
#import "CAIPCBridge.h"
#import "CAPrefs.h"
#import "CALogger.h"
#import "CARootPath.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <signal.h>

@implementation CAAppEntry
@end

@interface CAHostedSceneRecord : NSObject
@property (nonatomic, weak) FBScene *scene;
@property (nonatomic, copy) NSString *sceneID;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, assign) BOOL isBackgroundKeepAliveOnly;
@property (nonatomic, assign) CGRect targetFrame;
@property (nonatomic, assign) UIInterfaceOrientation targetOrientation;
@property (nonatomic, strong) FBSDisplayConfiguration *targetDisplayConfig;
@property (nonatomic, assign) CGRect originalFrame;
@property (nonatomic, assign) UIInterfaceOrientation originalOrientation;
@property (nonatomic, strong) FBSDisplayConfiguration *originalDisplayConfig;
@property (nonatomic, strong) id underLockAssertion;
@end

@implementation CAHostedSceneRecord
@end

@interface CAAppLauncher ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, CAHostedSceneRecord *> *hostedRecords;
@property (nonatomic, strong) NSMutableSet<NSString *> *keepAliveBundleIDs;
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *iconCache;
@property (nonatomic, copy) NSArray<CAAppEntry *> *cachedBridgedEntries;
@property (nonatomic, strong) UIImage *cachedBrandIcon;
@property (nonatomic, strong) NSMutableSet<id> *activeTransactions;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray *> *pendingAcquisitions;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *userClosedTimestamps;
@property (nonatomic, strong) NSMutableSet<NSString *> *telemetryBootstrapInFlight;
@end

@implementation CAAppLauncher

+ (instancetype)shared {
    static CAAppLauncher *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[CAAppLauncher alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _hostedRecords = [NSMutableDictionary dictionary];
        _keepAliveBundleIDs = [NSMutableSet set];
        _iconCache = [[NSCache alloc] init];
        _iconCache.countLimit = 120;
        _activeTransactions = [NSMutableSet set];
        _pendingAcquisitions = [NSMutableDictionary dictionary];
        _userClosedTimestamps = [NSMutableDictionary dictionary];
        _telemetryBootstrapInFlight = [NSMutableSet set];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(invalidateBridgedCache)
                                                     name:kCAPrefsChangedNotification
                                                   object:nil];
    }
    return self;
}

- (void)invalidateBridgedCache {
    self.cachedBridgedEntries = nil;
}

- (UIImage *)carAirBrandIcon {
    if (self.cachedBrandIcon) return self.cachedBrandIcon;
    NSString *p1 = CAJBPath(@"/Library/PreferenceBundles/CarAirPrefs.bundle/HeaderIcon@3x.png");
    UIImage *img = [UIImage imageWithContentsOfFile:p1];
    if (!img) {
        NSString *p2 = CAJBPath(@"/Library/PreferenceBundles/CarAirPrefs.bundle/icon@3x.png");
        img = [UIImage imageWithContentsOfFile:p2];
    }
    if (img) self.cachedBrandIcon = img;
    return img;
}

- (BOOL)isAppInstalled:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    Class sbCtrlCls = NSClassFromString(@"SBApplicationController");
    if (sbCtrlCls && [sbCtrlCls respondsToSelector:@selector(sharedInstance)]) {
        SBApplication *app = [[sbCtrlCls sharedInstance] applicationWithBundleIdentifier:bundleID];
        return (app != nil);
    }
    return YES;
}

- (NSString *)displayNameForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return @"App";
    Class sbCtrlCls = NSClassFromString(@"SBApplicationController");
    if (sbCtrlCls && [sbCtrlCls respondsToSelector:@selector(sharedInstance)]) {
        SBApplication *app = [[sbCtrlCls sharedInstance] applicationWithBundleIdentifier:bundleID];
        if (app) {
            if ([app respondsToSelector:@selector(displayName)] && app.displayName.length > 0) {
                return app.displayName;
            }
            if ([app respondsToSelector:@selector(info)] && app.info.displayName.length > 0) {
                return app.info.displayName;
            }
        }
    }
    if ([bundleID isEqualToString:@"com.waze.iphone"]) return @"Waze";
    if ([bundleID isEqualToString:@"com.google.ios.youtube"]) return @"YouTube";
    if ([bundleID isEqualToString:@"com.google.Maps"]) return @"Google Maps";
    return [[bundleID componentsSeparatedByString:@"."] lastObject] ?: bundleID;
}

- (UIImage *)iconForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return nil;
    UIImage *cached = [self.iconCache objectForKey:bundleID];
    if (cached) return cached;

    UIImage *img = nil;
    if ([UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        img = [UIImage _applicationIconImageForBundleIdentifier:bundleID format:2 scale:[UIScreen mainScreen].scale];
    }
    if (img) {
        [self.iconCache setObject:img forKey:bundleID];
    }
    return img;
}

- (NSArray<CAAppEntry *> *)allAvailableApps {
    NSMutableArray<CAAppEntry *> *list = [NSMutableArray array];
    Class wsCls = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsCls) return list;

    NSArray<LSApplicationProxy *> *proxies = [[wsCls defaultWorkspace] allInstalledApplications];
    NSSet<NSString *> *hiddenPrefixes = [NSSet setWithArray:@[
        @"com.apple.CarPlay", @"com.apple.CTCarrier", @"com.apple.sidecar",
        @"com.apple.springboard", @"com.apple.backboardd", @"com.apple.InCallService",
        @"com.apple.WebSheet", @"com.apple.TrustMe", @"com.apple.DemoApp",
        @"com.apple.fieldtest", @"com.apple.Diagnostics", @"com.apple.Feedback"
    ]];

    for (LSApplicationProxy *p in proxies) {
        NSString *bid = p.applicationIdentifier;
        if (!bid.length) continue;
        if ([p respondsToSelector:@selector(isPlaceholder)] && p.isPlaceholder) continue;
        if ([p respondsToSelector:@selector(isLaunchProhibited)] && p.isLaunchProhibited) continue;
        if ([p respondsToSelector:@selector(appTags)] && [p.appTags containsObject:@"hidden"]) continue;

        BOOL skip = NO;
        for (NSString *pref in hiddenPrefixes) {
            if ([bid hasPrefix:pref]) { skip = YES; break; }
        }
        if (skip) continue;

        NSString *type = [p respondsToSelector:@selector(applicationType)] ? p.applicationType : @"User";
        // Note: TrollStore apps (like Waze Mod) have applicationType == "System" AND have a valid SBApplication
        if ([type isEqualToString:@"System"] && [bid hasPrefix:@"com.apple."]) {
            Class sbCtrlCls = NSClassFromString(@"SBApplicationController");
            SBApplication *sbApp = sbCtrlCls ? [[sbCtrlCls sharedInstance] applicationWithBundleIdentifier:bid] : nil;
            if (!sbApp) continue;
        }

        CAAppEntry *entry = [[CAAppEntry alloc] init];
        entry.bundleID = bid;
        NSString *name = [p respondsToSelector:@selector(localizedName)] ? [p localizedName] : nil;
        if (!name.length) name = [self displayNameForBundleID:bid];
        entry.displayName = name ?: bid;
        entry.icon = [self iconForBundleID:bid];
        [list addObject:entry];
    }

    [list sortUsingComparator:^NSComparisonResult(CAAppEntry *a, CAAppEntry *b) {
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];
    return list;
}

- (NSArray<CAAppEntry *> *)bridgedAppEntries {
    if (self.cachedBridgedEntries.count > 0) {
        return self.cachedBridgedEntries;
    }
    NSMutableArray<CAAppEntry *> *entries = [NSMutableArray array];
    Class sbCtrlCls = NSClassFromString(@"SBApplicationController");
    for (NSString *bid in [CAPrefs shared].bridgedBundleIDs) {
        if (!bid.length) continue;
        if (sbCtrlCls) {
            SBApplication *sbApp = [[sbCtrlCls sharedInstance] applicationWithBundleIdentifier:bid];
            if (!sbApp) continue;
        }
        CAAppEntry *e = [[CAAppEntry alloc] init];
        e.bundleID = bid;
        e.displayName = [self displayNameForBundleID:bid];
        e.icon = [self iconForBundleID:bid];
        [entries addObject:e];
    }
    if (entries.count > 0) {
        self.cachedBridgedEntries = [entries copy];
    }
    return entries;
}

+ (NSString *)bundleIDForScene:(FBScene *)scene {
    if (!scene) return nil;
    if (scene.clientProcess && scene.clientProcess.bundleIdentifier.length) {
        return scene.clientProcess.bundleIdentifier;
    }
    if (scene.definition && scene.definition.clientIdentity) {
        NSString *bid = [scene.definition.clientIdentity bundleIdentifier];
        if (bid.length) return bid;
    }
    return nil;
}

+ (BOOL)isPhoneApplicationScene:(FBScene *)scene matchingBundleID:(NSString *)bundleID {
    if (!scene || !scene.isValid || !bundleID.length) return NO;

    NSString *clientBid = [self bundleIDForScene:scene];
    if (![clientBid isEqualToString:bundleID]) {
        NSString *prefix = [NSString stringWithFormat:@"sceneID:%@-", bundleID];
        if (![scene.identifier hasPrefix:prefix] && ![scene.identifier isEqualToString:bundleID]) {
            return NO;
        }
    }

    // Must NOT be a CarPlay template / widget / cluster / statusbar scene!
    NSString *specName = scene.specification ? NSStringFromClass([scene.specification class]) : @"";
    if ([specName containsString:@"CRSUI"] ||
        [specName containsString:@"CPTemplate"] ||
        [specName containsString:@"CarPlay"] ||
        [specName containsString:@"Cluster"] ||
        [specName containsString:@"Widget"] ||
        [specName containsString:@"Poster"]) {
        return NO;
    }
    if ([scene.identifier containsString:@"CarPlay"] ||
        [scene.identifier containsString:@"CPTemplate"] ||
        [scene.identifier containsString:@"Dashboard"] ||
        [scene.identifier containsString:@"Cluster"]) {
        return NO;
    }
    return YES;
}

- (NSString *)preferredPhoneSceneIdentifierForBundleID:(NSString *)bundleID {
    // For multi-scene apps like Waze v5.23.0 (UIApplicationSupportsMultipleScenes = YES),
    // SpringBoard tracks the persisted phone UISceneSession handle as "sceneID:com.waze.iphone-<UUID>".
    Class coordCls = NSClassFromString(@"SBSceneManagerCoordinator");
    if (coordCls && [coordCls respondsToSelector:@selector(mainDisplaySceneManager)]) {
        SBMainDisplaySceneManager *sbMgr = [coordCls mainDisplaySceneManager];
        if ([sbMgr respondsToSelector:@selector(externalApplicationSceneHandles)]) {
            NSSet<SBApplicationSceneHandle *> *handles = [sbMgr externalApplicationSceneHandles];
            for (SBApplicationSceneHandle *h in handles) {
                SBApplication *app = [h respondsToSelector:@selector(application)] ? [h application] : nil;
                if ([app.bundleIdentifier isEqualToString:bundleID]) {
                    NSString *sid = [h respondsToSelector:@selector(sceneIdentifier)] ? [h sceneIdentifier] : nil;
                    if (sid.length &&
                        ![sid containsString:@"CarPlay"] &&
                        ![sid containsString:@"CPTemplate"] &&
                        ![sid containsString:@"Dashboard"] &&
                        ![sid containsString:@"Cluster"]) {
                        return sid;
                    }
                }
            }
        }
    }
    return [NSString stringWithFormat:@"sceneID:%@-default", bundleID];
}

+ (NSUInteger)gpuLayerCountForScene:(FBScene *)scene {
    if (!scene || !scene.isValid) return 0;
    if ([scene respondsToSelector:@selector(layerManager)]) {
        FBSceneLayerManager *lm = [scene layerManager];
        if (lm && [lm respondsToSelector:@selector(layers)]) {
            return lm.layers.count;
        }
    }
    return 0;
}

- (FBScene *)existingPhoneSceneForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return nil;

    FBSceneManager *mgr = [NSClassFromString(@"FBSceneManager") sharedInstance];
    NSMutableOrderedSet<FBScene *> *candidates = [NSMutableOrderedSet orderedSet];

    if (mgr) {
        [mgr enumerateScenesWithBlock:^(FBScene *scene, __unused BOOL *stop) {
            if ([CAAppLauncher isPhoneApplicationScene:scene matchingBundleID:bundleID]) {
                [candidates addObject:scene];
            }
        }];
    }

    Class coordCls = NSClassFromString(@"SBSceneManagerCoordinator");
    if (coordCls && [coordCls respondsToSelector:@selector(mainDisplaySceneManager)]) {
        SBMainDisplaySceneManager *sbMgr = [coordCls mainDisplaySceneManager];
        if ([sbMgr respondsToSelector:@selector(externalApplicationSceneHandles)]) {
            NSSet<SBApplicationSceneHandle *> *handles = [sbMgr externalApplicationSceneHandles];
            for (SBApplicationSceneHandle *h in handles) {
                SBApplication *app = [h respondsToSelector:@selector(application)] ? [h application] : nil;
                if ([app.bundleIdentifier isEqualToString:bundleID]) {
                    FBScene *sc = [h respondsToSelector:@selector(sceneIfExists)] ? [h sceneIfExists] : nil;
                    if (sc && sc.isValid && [CAAppLauncher isPhoneApplicationScene:sc matchingBundleID:bundleID]) {
                        [candidates addObject:sc];
                    }
                }
            }
        }
    }

    if (candidates.count == 0) return nil;
    if (candidates.count == 1) return candidates.firstObject;

    // Multiple phone FBScenes exist for the same app (e.g. legacy persisted UUID scene + -default scene):
    // ALWAYS pick the FBScene that actually owns live Metal/OpenGL GPU render layers (layers.count > 0),
    // and destroy duplicate 0-layer blank scenes so Waze never shows a black canvas!
    FBScene *best = nil;
    NSInteger bestScore = -1;
    for (FBScene *sc in candidates) {
        NSUInteger layers = [CAAppLauncher gpuLayerCountForScene:sc];
        NSInteger score = (NSInteger)(layers * 100)
                        + ((sc.contentState == 2) ? 20 : 0)
                        + ([sc.identifier hasSuffix:@"-default"] ? 5 : 0);
        CALogInfo(@"SCENE", @"Candidate scene for %@: id=%@ layers=%lu contentState=%ld score=%ld",
                  bundleID, sc.identifier, (unsigned long)layers, (long)sc.contentState, (long)score);
        if (score > bestScore) {
            bestScore = score;
            best = sc;
        }
    }

    if (best && mgr && [mgr respondsToSelector:@selector(destroyScene:withTransitionContext:)]) {
        for (FBScene *sc in candidates) {
            if (sc != best && [CAAppLauncher gpuLayerCountForScene:sc] == 0 && ![self isSceneActivelyHosted:sc]) {
                CALogWarn(@"SCENE", @"Destroying duplicate 0-layer blank scene %@ for %@ (keeping live GPU scene %@)",
                          sc.identifier, bundleID, best.identifier);
                @try {
                    [mgr destroyScene:sc.identifier withTransitionContext:nil];
                } @catch (__unused NSException *e) {}
            }
        }
    }
    return best;
}

- (BOOL)isProcessRunningForBundleID:(NSString *)bundleID {
    Class pmCls = NSClassFromString(@"FBProcessManager");
    if (!pmCls) return NO;
    NSArray<FBProcess *> *procs = [[pmCls sharedInstance] processesForBundleIdentifier:bundleID];
    for (FBProcess *p in procs) {
        if (p.isRunning && p.pid > 0) return YES;
    }
    return NO;
}

- (void)pollForSceneOfBundleID:(NSString *)bundleID
                      attempts:(NSInteger)attemptsLeft
                    completion:(void (^)(FBScene *scene, NSError *error))completion {
    FBScene *scene = [self existingPhoneSceneForBundleID:bundleID];
    BOOL procRunning = [self isProcessRunningForBundleID:bundleID];

    if (scene && (procRunning || scene.clientProcess.pid > 0)) {
        CALogInfo(@"SCENE", @"Scene ready for %@: id=%@ pid=%d contentState=%ld",
                  bundleID, scene.identifier,
                  scene.clientProcess ? scene.clientProcess.pid : 0,
                  (long)scene.contentState);
        if (completion) completion(scene, nil);
        return;
    }

    if (attemptsLeft <= 0) {
        if (scene) {
            CALogWarn(@"SCENE", @"Scene poll reached limit for %@ with partial scene=%@ (procRunning=%d)",
                      bundleID, scene.identifier, procRunning);
            if (completion) completion(scene, nil);
        } else {
            BOOL installed = [self isAppInstalled:bundleID];
            CALogError(@"SCENE", @"Timed out waiting for FBScene of %@ (installed=%d, procRunning=%d). Fix hint: check if app crashed on launch or requires TrollStore re-sign.",
                       bundleID, installed, procRunning);
            NSError *err = [NSError errorWithDomain:@"com.carair.launcher"
                                               code:-1
                                           userInfo:@{NSLocalizedDescriptionKey: installed ? @"Quá thời gian chờ mở FBScene" : @"Ứng dụng chưa được cài đặt"}];
            if (completion) completion(nil, err);
        }
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self pollForSceneOfBundleID:bundleID attempts:(attemptsLeft - 1) completion:completion];
    });
}

- (void)ensureDisplayPipelineReadyForColdLaunchForBundleID:(NSString *)bundleID {
    // v2.5.0 Battery Fix (iOS 15 & iOS 16):
    // NEVER call unlockUIFromSource:1 or turnOnScreenFullyWithBacklightSource:1 while the iPhone is locked!
    // Doing so lit up the physical Passcode screen at 40%+ brightness for 25+ minutes (burning ~10% battery).
    // Instead, silently unblank ONLY the background GPU render queue via BKSDisplayServicesSetScreenBlanked(0)
    // so the physical OLED/LCD backlight stays 100% OFF (0 mW) while CADisplay.mainDisplay VSync starts cleanly!
    static void (*sSetBlankedFn)(int) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_NOW);
        sSetBlankedFn = (void (*)(int))dlsym(RTLD_DEFAULT, "BKSDisplayServicesSetScreenBlanked");
    });

    Class blCls = NSClassFromString(@"SBBacklightController");
    BOOL isDim = NO;
    if (blCls && [blCls respondsToSelector:@selector(sharedInstance)]) {
        SBBacklightController *bl = [blCls sharedInstance];
        isDim = [bl respondsToSelector:@selector(screenIsDim)] ? [bl screenIsDim] : NO;
    }
    Class lsCls = NSClassFromString(@"SBLockScreenManager");
    BOOL isLocked = (lsCls && [lsCls respondsToSelector:@selector(sharedInstance)])
        ? [[lsCls sharedInstance] isUILocked] : NO;

    if (isDim || isLocked) {
        if (sSetBlankedFn) {
            sSetBlankedFn(0);
            CALogInfo(@"CARPLAY", @"[COLD-GPU] Silently unblanked GPU pipeline for %@ without waking physical screen (dim=%d, locked=%d).",
                      bundleID ?: @"?", isDim, isLocked);
        } else if ([CAPrefs isNavigationBundleID:bundleID] && blCls && [blCls respondsToSelector:@selector(sharedInstance)]) {
            SBBacklightController *bl = [blCls sharedInstance];
            if ([bl respondsToSelector:@selector(turnOnScreenFullyWithBacklightSource:)]) {
                [bl turnOnScreenFullyWithBacklightSource:1];
            }
        }
    }
}

- (void)startSceneTransactionForBundleID:(NSString *)bundleID
                              completion:(void (^)(FBScene *scene, NSError *error))completion {
    @try {
        [self ensureDisplayPipelineReadyForColdLaunchForBundleID:bundleID];
        FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
        Class txCls = NSClassFromString(@"FBApplicationUpdateScenesTransaction");
        if (!txCls || !mainDisp) {
            CALogError(@"SCENE", @"Missing FBApplicationUpdateScenesTransaction (%@) or mainDisp (%@)", txCls, mainDisp);
            if (completion) completion(nil, [NSError errorWithDomain:@"com.carair" code:-3 userInfo:nil]);
            return;
        }

        Class rbsCls = NSClassFromString(@"RBSProcessIdentity");
        RBSProcessIdentity *rbsID = (rbsCls && [rbsCls respondsToSelector:@selector(identityForEmbeddedApplicationIdentifier:)])
            ? [rbsCls identityForEmbeddedApplicationIdentifier:bundleID] : nil;

        FBProcessExecutionContext * (^execProvider)(void) = ^FBProcessExecutionContext *(void) {
            Class execCls = NSClassFromString(@"FBMutableProcessExecutionContext")
                ?: NSClassFromString(@"FBProcessExecutionContext");
            if (!execCls) return nil;
            if (rbsID && [execCls instancesRespondToSelector:@selector(initWithIdentity:)]) {
                return [[execCls alloc] initWithIdentity:rbsID];
            }
            FBProcessExecutionContext *ctx = [[execCls alloc] init];
            if (rbsID && [ctx respondsToSelector:@selector(setIdentity:)]) {
                [ctx setIdentity:rbsID];
            }
            return ctx;
        };

        FBApplicationUpdateScenesTransaction *tx = nil;
        if (rbsID && [txCls instancesRespondToSelector:@selector(initWithProcessIdentity:executionContextProvider:)]) {
            tx = [[txCls alloc] initWithProcessIdentity:rbsID executionContextProvider:execProvider];
        } else {
            tx = [[txCls alloc] initWithApplicationBundleID:bundleID executionContextProvider:execProvider];
        }

        if ([tx respondsToSelector:@selector(setWaitsForSceneCommits:)]) {
            [tx setWaitsForSceneCommits:NO];
        }

        Class specCls = NSClassFromString(@"UIApplicationSceneSpecification");
        FBSSceneSpecification *spec = (specCls && [specCls respondsToSelector:@selector(specification)])
            ? [specCls specification] : [[specCls alloc] init];

        FBSMutableSceneParameters *params = [NSClassFromString(@"FBSMutableSceneParameters") parametersForSpecification:spec];
        [params setDisplay:mainDisp];
        [params updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
            [s setDisplayConfiguration:mainDisp];
            [s setFrame:CGRectMake(0, 0, 390, 480)];
            [s setInterfaceOrientation:UIInterfaceOrientationPortrait];
            [s setForeground:YES];
            if ([s respondsToSelector:@selector(setUnderLock:)]) [s setUnderLock:NO];
            if ([s respondsToSelector:@selector(setStatusBarDisabled:)]) [s setStatusBarDisabled:YES];
            if ([s respondsToSelector:@selector(setEnhancedWindowingEnabled:)]) [s setEnhancedWindowingEnabled:YES];
            if ([s respondsToSelector:@selector(setScreenBoundsIgnoresSceneOrientation:)]) [s setScreenBoundsIgnoresSceneOrientation:YES];
            if ([s respondsToSelector:@selector(bls_setBlanked:)]) {
                [s bls_setBlanked:NO];
                [s bls_setLiveUpdating:YES];
            }
        }];

        NSString *sceneID = [self preferredPhoneSceneIdentifierForBundleID:bundleID];
        [tx updateSceneWithIdentifier:sceneID parameters:params transitionContext:nil];

        [self.activeTransactions addObject:tx];
        CALogInfo(@"SCENE", @"Beginning FBApplicationUpdateScenesTransaction for %@ (sceneID=%@)", bundleID, sceneID);
        [tx begin];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([tx respondsToSelector:@selector(isFailed)] && [tx isFailed]) {
                CALogWarn(@"SCENE", @"FBApplicationUpdateScenesTransaction reported isFailed=YES for %@ (%@)", bundleID, sceneID);
            }
            [self.activeTransactions removeObject:tx];
        });

        [self pollForSceneOfBundleID:bundleID attempts:28 completion:completion];
    } @catch (NSException *e) {
        CALogError(@"SCENE", @"startSceneTransactionForBundleID(%@) exception: %@ — %@", bundleID, e.name, e.reason);
        if (completion) completion(nil, [NSError errorWithDomain:@"com.carair" code:-4 userInfo:@{NSLocalizedDescriptionKey: e.reason ?: @"Transaction exception"}]);
    }
}

- (BOOL)wasAppRecentlyClosedByUser:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    NSNumber *ts = self.userClosedTimestamps[bundleID];
    if (!ts) return NO;
    return (([[NSDate date] timeIntervalSince1970] - ts.doubleValue) < 600.0);
}

- (void)clearUserClosedFlagForBundleID:(NSString *)bundleID {
    if (bundleID.length) {
        [self.userClosedTimestamps removeObjectForKey:bundleID];
    }
}

- (BOOL)isBundleIDFrontmostOnUnlockedPhone:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    Class lsCls = NSClassFromString(@"SBLockScreenManager");
    BOOL locked = (lsCls && [lsCls respondsToSelector:@selector(sharedInstance)])
        ? [[lsCls sharedInstance] isUILocked] : NO;
    if (locked) return NO;
    UIApplication *sbApp = [UIApplication sharedApplication];
    SEL frontSel = NSSelectorFromString(@"_accessibilityFrontMostApplication");
    if ([sbApp respondsToSelector:frontSel]) {
        SBApplication *frontApp = ((id (*)(id, SEL))objc_msgSend)(sbApp, frontSel);
        if (frontApp && [[frontApp bundleIdentifier] isEqualToString:bundleID]) {
            return YES;
        }
    }
    return NO;
}

- (void)suspendBackgroundedApp:(NSString *)bundleID {
    if (!bundleID.length) return;
    [self.keepAliveBundleIDs removeObject:bundleID];

    NSArray<CAHostedSceneRecord *> *recs = [self.hostedRecords allValues];
    for (CAHostedSceneRecord *rec in recs) {
        if ([rec.bundleID isEqualToString:bundleID] || [rec.sceneID containsString:bundleID]) {
            if (rec.isBackgroundKeepAliveOnly) {
                if (rec.underLockAssertion && [rec.underLockAssertion respondsToSelector:@selector(invalidate)]) {
                    @try { [rec.underLockAssertion performSelector:@selector(invalidate)]; } @catch (__unused NSException *e) {}
                    rec.underLockAssertion = nil;
                }
                [self.hostedRecords removeObjectForKey:rec.sceneID];
            }
        }
    }

    if ([self isBundleIDFrontmostOnUnlockedPhone:bundleID]) return;

    FBSceneManager *mgr = [NSClassFromString(@"FBSceneManager") sharedInstance];
    if (!mgr) return;
    NSMutableArray<FBScene *> *toSuspend = [NSMutableArray array];
    [mgr enumerateScenesWithBlock:^(FBScene *scene, __unused BOOL *stop) {
        if ([CAAppLauncher isPhoneApplicationScene:scene matchingBundleID:bundleID] &&
            ![self isSceneActivelyHosted:scene]) {
            [toSuspend addObject:scene];
        }
    }];

    FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
    CGRect mainBounds = mainDisp ? mainDisp.bounds : CGRectMake(0, 0, 414, 736);
    for (FBScene *sc in toSuspend) {
        @try {
            [sc updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
                if (mainDisp) [s setDisplayConfiguration:mainDisp];
                [s setFrame:CGRectMake(0, 0, mainBounds.size.width, mainBounds.size.height)];
                [s setInterfaceOrientation:UIInterfaceOrientationPortrait];
                [s setForeground:NO];
                if ([s respondsToSelector:@selector(setBackgrounded:)]) [s setBackgrounded:YES];
                if ([s respondsToSelector:@selector(setStatusBarDisabled:)]) [s setStatusBarDisabled:NO];
                if ([s respondsToSelector:@selector(setEnhancedWindowingEnabled:)]) [s setEnhancedWindowingEnabled:NO];
                if ([s respondsToSelector:@selector(setScreenBoundsIgnoresSceneOrientation:)]) [s setScreenBoundsIgnoresSceneOrientation:NO];
                if ([s respondsToSelector:@selector(bls_setLiveUpdating:)]) [s bls_setLiveUpdating:NO];
                if ([s respondsToSelector:@selector(bls_setUnrestrictedFramerateUpdates:)]) [s bls_setUnrestrictedFramerateUpdates:NO];
            }];
            CALogInfo(@"SCENE", @"Suspended inactive app %@ (%@) to normal iOS background (0%% GPU).", bundleID, sc.identifier);
        } @catch (NSException *e) {
            CALogWarn(@"SCENE", @"suspendBackgroundedApp(%@) exception: %@", bundleID, e);
        }
    }
    [[CAIPCBridge shared] sendKeyboardCommand:@"CARAIR_HOSTED|0" toBundleID:bundleID];
    if ([CAPrefs isNavigationBundleID:bundleID]) {
        BOOL needBubbleGPS = [self.keepAliveBundleIDs containsObject:bundleID] ||
                             ([CAPrefs shared].bubbleDisplayMode != 0 &&
                              [[CACarPlayManager shared] shouldShowCarBubbleNow]);
        if (needBubbleGPS) {
            // Freeze map CADisplayLink / MTKView / GLKView (0 FPS / 0% GPU) while keeping pure GPS telemetry alive for 1-Screen Bubble!
            [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|1" toBundleID:bundleID];
        } else {
            // Deep-freeze BOTH GPU (0 FPS) AND background GPS (0% locationd) when Bubble is OFF!
            [[CAIPCBridge shared] sendKeyboardCommand:@"MAP_FREEZE|1" toBundleID:bundleID];
        }
    }
}

- (void)terminateProcessForBundleID:(NSString *)bundleID reasonTag:(NSString *)reasonTag {
    // Safe POSIX termination via FBProcess.pid (NEVER call FBSystemService terminateApplication:forReason:0!)
    Class pmCls = NSClassFromString(@"FBProcessManager");
    if (pmCls && [pmCls respondsToSelector:@selector(sharedInstance)]) {
        NSArray<FBProcess *> *procs = [[pmCls sharedInstance] processesForBundleIdentifier:bundleID];
        for (FBProcess *p in procs) {
            int pid = p.pid;
            if (p.isRunning && pid > 1) {
                CALogInfo(@"SCENE", @"%@ for %@ -> sending SIGTERM to pid=%d", reasonTag, bundleID, pid);
                kill(pid, SIGTERM);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    NSArray<FBProcess *> *still = [[pmCls sharedInstance] processesForBundleIdentifier:bundleID];
                    for (FBProcess *sp in still) {
                        if (sp.isRunning && sp.pid == pid) {
                            kill(pid, SIGKILL);
                        }
                    }
                });
            }
        }
    }
}

- (void)closeAppCompletely:(NSString *)bundleID {
    if (!bundleID.length) return;
    self.userClosedTimestamps[bundleID] = @([[NSDate date] timeIntervalSince1970]);
    [self.keepAliveBundleIDs removeObject:bundleID];

    NSArray<CAHostedSceneRecord *> *recs = [self.hostedRecords allValues];
    for (CAHostedSceneRecord *rec in recs) {
        if ([rec.bundleID isEqualToString:bundleID] || [rec.sceneID containsString:bundleID]) {
            if (rec.underLockAssertion && [rec.underLockAssertion respondsToSelector:@selector(invalidate)]) {
                @try { [rec.underLockAssertion performSelector:@selector(invalidate)]; } @catch (__unused NSException *e) {}
                rec.underLockAssertion = nil;
            }
            [self.hostedRecords removeObjectForKey:rec.sceneID];
        }
    }

    [self suspendBackgroundedApp:bundleID];
    [self terminateProcessForBundleID:bundleID reasonTag:@"User requested clean close"];
}

- (void)closeAppOnCarPlayDetach:(NSString *)bundleID {
    if (!bundleID.length) return;
    if ([self isBundleIDFrontmostOnUnlockedPhone:bundleID]) {
        CALogInfo(@"SCENE", @"[CARPLAY-EXIT] Keeping %@ alive because it is actively open on the unlocked iPhone.", bundleID);
        [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|0" toBundleID:bundleID];
        return;
    }
    [self.keepAliveBundleIDs removeObject:bundleID];
    [self.telemetryBootstrapInFlight removeObject:bundleID];
    [self suspendBackgroundedApp:bundleID];
    [[CAIPCBridge shared] sendKeyboardCommand:@"CARPLAY_EXIT" toBundleID:bundleID];
    [self terminateProcessForBundleID:bundleID reasonTag:@"[CARPLAY-EXIT] Stopping background nav app on CarPlay disconnect"];
}

- (void)pollCanonicalOpenForBundleID:(NSString *)bundleID
                            attempts:(NSInteger)attemptsLeft
                          completion:(void (^)(FBScene *scene, NSError *error))completion {
    FBScene *scene = [self existingPhoneSceneForBundleID:bundleID];
    if (scene && (scene.clientProcess.pid > 0 || [self isProcessRunningForBundleID:bundleID])) {
        [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
            [s setForeground:YES];
            if ([s respondsToSelector:@selector(setBackgrounded:)]) [s setBackgrounded:NO];
            if ([s respondsToSelector:@selector(setDeactivationReasons:)]) [s setDeactivationReasons:0];
            if ([s respondsToSelector:@selector(setUnderLock:)]) [s setUnderLock:NO];
        }];
        CALogInfo(@"SCENE", @"Canonical SpringBoard open ready for %@: id=%@ pid=%d",
                  bundleID, scene.identifier, scene.clientProcess ? scene.clientProcess.pid : 0);
        if (completion) completion(scene, nil);
        return;
    }
    if (attemptsLeft <= 0) {
        CALogInfo(@"SCENE", @"Canonical openApplication did not yield scene yet for %@ — falling back to FBApplicationUpdateScenesTransaction.", bundleID);
        [self startSceneTransactionForBundleID:bundleID completion:completion];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self pollCanonicalOpenForBundleID:bundleID attempts:(attemptsLeft - 1) completion:completion];
    });
}

- (void)acquirePhoneSceneForBundleID:(NSString *)bundleID
                          completion:(void (^)(FBScene *scene, NSError *error))completion {
    if (!bundleID.length) {
        if (completion) completion(nil, [NSError errorWithDomain:@"com.carair" code:-2 userInfo:nil]);
        return;
    }

    if (![self isAppInstalled:bundleID]) {
        CALogError(@"SCENE", @"Cannot launch %@: app is not installed on this device.", bundleID);
        if (completion) completion(nil, [NSError errorWithDomain:@"com.carair" code:-5 userInfo:@{NSLocalizedDescriptionKey: @"Ứng dụng chưa cài đặt"}]);
        return;
    }

    [self clearUserClosedFlagForBundleID:bundleID];

    FBScene *existing = [self existingPhoneSceneForBundleID:bundleID];
    if (existing && (existing.clientProcess.pid > 0 || [self isProcessRunningForBundleID:bundleID])) {
        NSUInteger layers = [CAAppLauncher gpuLayerCountForScene:existing];
        CALogInfo(@"SCENE", @"Reusing live phone FBScene %@ for %@ (contentState=%ld, layers=%lu, pid=%d)",
                  existing.identifier, bundleID, (long)existing.contentState, (unsigned long)layers,
                  existing.clientProcess ? existing.clientProcess.pid : 0);
        [existing updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
            [s setForeground:YES];
            if ([s respondsToSelector:@selector(setBackgrounded:)]) [s setBackgrounded:NO];
            if ([s respondsToSelector:@selector(setDeactivationReasons:)]) [s setDeactivationReasons:0];
            if ([s respondsToSelector:@selector(setUnderLock:)]) [s setUnderLock:NO];
        }];
        if (completion) completion(existing, nil);
        return;
    }

    // Coalesce concurrent cold-launch requests for the same bundleID
    NSMutableArray *waiters = self.pendingAcquisitions[bundleID];
    if (waiters) {
        if (completion) [waiters addObject:[completion copy]];
        CALogInfo(@"SCENE", @"Coalesced concurrent scene request for %@ (%lu waiters)", bundleID, (unsigned long)waiters.count);
        return;
    }
    waiters = [NSMutableArray array];
    if (completion) [waiters addObject:[completion copy]];
    self.pendingAcquisitions[bundleID] = waiters;

    void (^finishAll)(FBScene *, NSError *) = ^(FBScene *sc, NSError *err) {
        NSArray *callbacks = [self.pendingAcquisitions[bundleID] copy];
        [self.pendingAcquisitions removeObjectForKey:bundleID];
        for (void (^cb)(FBScene *, NSError *) in callbacks) {
            cb(sc, err);
        }
    };

    [self startSceneTransactionForBundleID:bundleID completion:finishAll];
}

- (CAHostedSceneRecord *)ensureRecordForScene:(FBScene *)scene {
    CAHostedSceneRecord *rec = self.hostedRecords[scene.identifier];
    if (!rec) {
        rec = [[CAHostedSceneRecord alloc] init];
        rec.scene = scene;
        rec.sceneID = scene.identifier;
        rec.bundleID = [CAAppLauncher bundleIDForScene:scene];
        CGRect origF = scene.settings ? scene.settings.frame : CGRectMake(0, 0, 414, 736);
        if (origF.size.width < 50 || origF.size.height < 50) {
            origF = CGRectMake(0, 0, 414, 736);
        }
        rec.originalFrame = origF;
        rec.originalOrientation = (scene.settings && scene.settings.interfaceOrientation != UIInterfaceOrientationUnknown)
            ? scene.settings.interfaceOrientation : UIInterfaceOrientationPortrait;
        rec.originalDisplayConfig = scene.settings.displayConfiguration
            ?: [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
        self.hostedRecords[scene.identifier] = rec;

        Class coordCls = NSClassFromString(@"SBSceneManagerCoordinator");
        if (coordCls && [coordCls respondsToSelector:@selector(mainDisplaySceneManager)]) {
            SBMainDisplaySceneManager *sbMgr = [coordCls mainDisplaySceneManager];
            if ([sbMgr respondsToSelector:@selector(acquireIgnoreSuspendedUnderLockAssertionForSceneIdentifier:reason:)]) {
                @try {
                    rec.underLockAssertion = [sbMgr acquireIgnoreSuspendedUnderLockAssertionForSceneIdentifier:scene.identifier
                                                                                                        reason:@"CarAirHost"];
                } @catch (__unused NSException *e) {}
            }
        }
    }
    rec.scene = scene;
    return rec;
}

- (void)registerHostedScene:(FBScene *)scene
                targetFrame:(CGRect)frame
                orientation:(UIInterfaceOrientation)orientation
       displayConfiguration:(FBSDisplayConfiguration *)displayConfig {
    if (!scene || !scene.identifier.length) return;
    CAHostedSceneRecord *rec = [self ensureRecordForScene:scene];
    rec.isBackgroundKeepAliveOnly = NO;
    rec.targetFrame = frame;
    rec.targetOrientation = orientation;
    rec.targetDisplayConfig = displayConfig ?: rec.originalDisplayConfig;
    if (rec.bundleID.length) {
        [[CAIPCBridge shared] sendKeyboardCommand:@"CARAIR_HOSTED|1" toBundleID:rec.bundleID];
        [[CAIPCBridge shared] sendKeyboardCommand:@"MAP_FREEZE|0" toBundleID:rec.bundleID];
        [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|0" toBundleID:rec.bundleID];
    }
}

- (void)unregisterHostedScene:(FBScene *)scene restoreToMainScreen:(BOOL)restore {
    if (!scene || !scene.identifier.length) return;
    CAHostedSceneRecord *rec = self.hostedRecords[scene.identifier];
    if (!rec) return;

    NSString *bid = rec.bundleID ?: [CAAppLauncher bundleIDForScene:scene];
    // If Waze / Google Maps headless GPS keep-alive is active for 1-Screen Speed Bubble,
    // shrink scene to tiny 180x180 & pause Metal/GL display links (0% GPU) while keeping GPS live!
    if (restore && bid.length && [self.keepAliveBundleIDs containsObject:bid] && [CAPrefs shared].enabled) {
        rec.isBackgroundKeepAliveOnly = YES;
        FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration]
            ?: rec.originalDisplayConfig;
        rec.targetDisplayConfig = mainDisp;
        rec.targetFrame = CGRectMake(0, 0, 180, 180);
        rec.targetOrientation = UIInterfaceOrientationPortrait;
        CALogInfo(@"WAZE", @"Keeping %@ (%@) in 0%%-GPU headless GPS mode for 1-Screen Speed Bubble.",
                  bid, scene.identifier);
        @try {
            [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
                [self applyHostedOverrideIfNeededForScene:scene mutableSettings:s];
            }];
        } @catch (__unused NSException *e) {}
        [[CAIPCBridge shared] sendKeyboardCommand:@"CARAIR_HOSTED|0" toBundleID:bid];
        [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|1" toBundleID:bid];
        return;
    }

    if (bid.length) {
        [[CAIPCBridge shared] sendKeyboardCommand:@"CARAIR_HOSTED|0" toBundleID:bid];
    }

    if (rec.underLockAssertion && [rec.underLockAssertion respondsToSelector:@selector(invalidate)]) {
        @try { [rec.underLockAssertion performSelector:@selector(invalidate)]; } @catch (__unused NSException *e) {}
        rec.underLockAssertion = nil;
    }
    [self.hostedRecords removeObjectForKey:scene.identifier];

    if (restore && scene.isValid) {
        FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration]
            ?: rec.originalDisplayConfig;
        CGRect mainBounds = mainDisp ? mainDisp.bounds : CGRectMake(0, 0, 414, 736);
        BOOL keepPhoneForeground = [self isBundleIDFrontmostOnUnlockedPhone:bid];
        CALogInfo(@"SCENE", @"Unregistered scene %@ (%@) -> main display %@ (phoneForeground=%d, backgrounding=%d)",
                  scene.identifier, bid ?: @"?", NSStringFromCGRect(mainBounds), keepPhoneForeground, !keepPhoneForeground);
        @try {
            [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
                if (mainDisp) [s setDisplayConfiguration:mainDisp];
                [s setFrame:CGRectMake(0, 0, mainBounds.size.width, mainBounds.size.height)];
                [s setInterfaceOrientation:UIInterfaceOrientationPortrait];
                if (!keepPhoneForeground) {
                    [s setForeground:NO];
                    if ([s respondsToSelector:@selector(setBackgrounded:)]) [s setBackgrounded:YES];
                    if ([s respondsToSelector:@selector(bls_setLiveUpdating:)]) [s bls_setLiveUpdating:NO];
                }
                if ([s respondsToSelector:@selector(bls_setUnrestrictedFramerateUpdates:)]) {
                    [s bls_setUnrestrictedFramerateUpdates:NO];
                }
                if ([s respondsToSelector:@selector(setStatusBarDisabled:)]) {
                    [s setStatusBarDisabled:NO];
                }
                if ([s respondsToSelector:@selector(setEnhancedWindowingEnabled:)]) {
                    [s setEnhancedWindowingEnabled:NO];
                }
                if ([s respondsToSelector:@selector(setScreenBoundsIgnoresSceneOrientation:)]) {
                    [s setScreenBoundsIgnoresSceneOrientation:NO];
                }
            }];
        } @catch (NSException *e) {
            CALogError(@"SCENE", @"Restore scene %@ exception: %@", scene.identifier, e);
        }
    }
}

- (void)setHeadlessBubbleGPSActive:(BOOL)active forMapBundleID:(NSString *)bundleID {
    if (!bundleID.length) return;
    if (active) {
        if (![self isAppInstalled:bundleID] || [self wasAppRecentlyClosedByUser:bundleID]) return;
        [self.keepAliveBundleIDs addObject:bundleID];

        FBScene *existing = [self existingPhoneSceneForBundleID:bundleID];
        if (existing) {
            CAHostedSceneRecord *curRec = self.hostedRecords[existing.identifier];
            if (curRec && !curRec.isBackgroundKeepAliveOnly) {
                // Currently visible on screen in a pane — do NOT put into headless mode!
                [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|0" toBundleID:bundleID];
                return;
            }
        }

        [self acquirePhoneSceneForBundleID:bundleID completion:^(FBScene *scene, NSError *error) {
            if (!scene || error || ![self.keepAliveBundleIDs containsObject:bundleID]) return;
            CAHostedSceneRecord *curRec = self.hostedRecords[scene.identifier];
            if (curRec && !curRec.isBackgroundKeepAliveOnly) return;

            CAHostedSceneRecord *rec = [self ensureRecordForScene:scene];
            rec.bundleID = bundleID;
            rec.isBackgroundKeepAliveOnly = YES;
            rec.targetDisplayConfig = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
            rec.targetFrame = CGRectMake(0, 0, 180, 180);
            rec.targetOrientation = UIInterfaceOrientationPortrait;
            @try {
                [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
                    [self applyHostedOverrideIfNeededForScene:scene mutableSettings:s];
                }];
            } @catch (__unused NSException *e) {}
            [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|1" toBundleID:bundleID];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CAHostedSceneRecord *r2 = self.hostedRecords[scene.identifier];
                if (r2 && r2.isBackgroundKeepAliveOnly) {
                    [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|1" toBundleID:bundleID];
                }
            });
            CALogInfo(@"WAZE", @"Activated 0%%-GPU headless GPS provider on %@ (%@) for 1-Screen Speed Bubble.",
                      bundleID, scene.identifier);
        }];
    } else {
        [self.keepAliveBundleIDs removeObject:bundleID];
        NSArray<CAHostedSceneRecord *> *allRecs = [self.hostedRecords allValues];
        for (CAHostedSceneRecord *rec in allRecs) {
            if (rec.isBackgroundKeepAliveOnly &&
                ([rec.bundleID isEqualToString:bundleID] || [rec.sceneID containsString:bundleID])) {
                if (rec.scene) {
                    [self unregisterHostedScene:rec.scene restoreToMainScreen:YES];
                } else {
                    [self.hostedRecords removeObjectForKey:rec.sceneID];
                }
            }
        }
    }
}

- (void)bootstrapTelemetryOnlyNavAppForBubble:(NSString *)bundleID {
    if (!bundleID.length || ![self isAppInstalled:bundleID] || [self wasAppRecentlyClosedByUser:bundleID]) return;

    if ([self isProcessRunningForBundleID:bundleID]) {
        FBScene *existing = [self existingPhoneSceneForBundleID:bundleID];
        CAHostedSceneRecord *curRec = existing ? self.hostedRecords[existing.identifier] : nil;
        if (!curRec || curRec.isBackgroundKeepAliveOnly) {
            [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|1" toBundleID:bundleID];
        }
        return;
    }

    if ([self.telemetryBootstrapInFlight containsObject:bundleID]) return;
    [self.telemetryBootstrapInFlight addObject:bundleID];

    CALogInfo(@"WAZE", @"[BUBBLE-GPS] Cold-bootstrapping %@ off-CarPlay (180x180) so 1-Screen Bubble streams live km/h + speed limits...",
              bundleID);

    [self acquirePhoneSceneForBundleID:bundleID completion:^(FBScene *scene, NSError *error) {
        if (!scene || error || [self wasAppRecentlyClosedByUser:bundleID]) {
            [self.telemetryBootstrapInFlight removeObject:bundleID];
            return;
        }
        CAHostedSceneRecord *curRec = self.hostedRecords[scene.identifier];
        if (curRec && !curRec.isBackgroundKeepAliveOnly) {
            // User already opened this map visibly in a pane while it was starting
            [self.telemetryBootstrapInFlight removeObject:bundleID];
            return;
        }

        CAHostedSceneRecord *rec = [self ensureRecordForScene:scene];
        rec.bundleID = bundleID;
        rec.isBackgroundKeepAliveOnly = YES;
        rec.targetDisplayConfig = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
        rec.targetFrame = CGRectMake(0, 0, 180, 180);
        rec.targetOrientation = UIInterfaceOrientationPortrait;
        @try {
            [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
                [self applyHostedOverrideIfNeededForScene:scene mutableSettings:s];
            }];
        } @catch (__unused NSException *e) {}

        // Give Waze/G.Maps ~8.5s to finish cold init, chain SpeedometerVC/LocMgr hooks & acquire GPS lock,
        // then immediately freeze GPU map rendering to 0 FPS (HEADLESS_GPS|1) while keeping telemetry streaming!
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CAHostedSceneRecord *r = self.hostedRecords[scene.identifier];
            if (r && r.isBackgroundKeepAliveOnly) {
                [[CAIPCBridge shared] sendKeyboardCommand:@"HEADLESS_GPS|1" toBundleID:bundleID];
                CALogInfo(@"WAZE", @"[BUBBLE-GPS] Activated 0-FPS GPU map freeze (HEADLESS_GPS=1) on %@ after bootstrap.", bundleID);
            }
        });

        // At +14.0s, release foreground scene assertion so the map settles into true 0%-GPU iOS backgrounding=1
        // with allowsBackgroundLocationUpdates=YES streaming live km/h + speed limits + turn guidance!
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(14.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.telemetryBootstrapInFlight removeObject:bundleID];
            CAHostedSceneRecord *r = self.hostedRecords[scene.identifier];
            if (r && r.isBackgroundKeepAliveOnly && ![self.keepAliveBundleIDs containsObject:bundleID]) {
                [self suspendBackgroundedApp:bundleID];
                CALogInfo(@"WAZE", @"[BUBBLE-GPS] Settled %@ to 0%%-GPU backgrounding=1 with live Bubble GPS + Speedometer telemetry.", bundleID);
            }
        });
    }];
}

- (void)evictIdleBackgroundBridgedAppsExcluding:(NSSet<NSString *> *)keepBundleIDs {
    Class pmCls = NSClassFromString(@"FBProcessManager");
    if (!pmCls || ![pmCls respondsToSelector:@selector(sharedInstance)]) return;

    NSMutableSet<NSString *> *candidates = [NSMutableSet setWithArray:([CAPrefs shared].bridgedBundleIDs ?: @[])];
    [candidates addObjectsFromArray:@[
        @"com.facebook.Facebook",
        @"com.facebook.Messenger",
        @"com.apple.mobilesafari",
        @"ph.telegra.Telegraph"
    ]];

    for (NSString *bid in candidates) {
        if (!bid.length) continue;
        if (keepBundleIDs && [keepBundleIDs containsObject:bid]) continue;
        if ([self.keepAliveBundleIDs containsObject:bid]) continue;
        if ([self wasAppRecentlyClosedByUser:bid]) continue;
        if ([self isBundleIDFrontmostOnUnlockedPhone:bid]) continue;

        BOOL activelyHosted = NO;
        for (CAHostedSceneRecord *rec in [self.hostedRecords allValues]) {
            if ([rec.bundleID isEqualToString:bid]) {
                activelyHosted = YES;
                break;
            }
        }
        if (activelyHosted) continue;

        if ([bid isEqualToString:@"com.apple.Maps"]) {
            // Do NOT SIGTERM com.apple.Maps while CarPlay Dashboard is active — CarPlay immediately respawns it
            // in a CPU-spike loop! Instead freeze its Metal DisplayLink + GPS in-place (0% CPU / 0% GPU / 0% GPS).
            [[CAIPCBridge shared] sendKeyboardCommand:@"MAP_FREEZE|1" toBundleID:bid];
            continue;
        }

        NSArray<FBProcess *> *procs = [[pmCls sharedInstance] processesForBundleIdentifier:bid];
        for (FBProcess *p in procs) {
            if (p.isRunning && p.pid > 1) {
                CALogInfo(@"MEM", @"[RAM-OPTIMIZER] Evicting idle background app %@ (pid=%d) to free RAM for Split-Screen.",
                          bid, p.pid);
                kill(p.pid, SIGTERM);
            }
        }
    }
}

- (void)setBackgroundKeepAliveEnabled:(BOOL)keepAlive forBundleID:(NSString *)bundleID {
    [self setHeadlessBubbleGPSActive:keepAlive forMapBundleID:bundleID];
}

- (BOOL)isSceneActivelyHosted:(FBScene *)scene {
    if (!scene || !scene.identifier.length) return NO;
    return self.hostedRecords[scene.identifier] != nil;
}

- (void)applyHostedOverrideIfNeededForScene:(FBScene *)scene
                            mutableSettings:(UIMutableApplicationSceneSettings *)s {
    if (!scene || !s || !scene.identifier.length) return;
    CAHostedSceneRecord *rec = self.hostedRecords[scene.identifier];
    if (!rec) return;

    if (rec.targetDisplayConfig) {
        [s setDisplayConfiguration:rec.targetDisplayConfig];
    }
    [s setFrame:rec.targetFrame];
    [s setInterfaceOrientation:rec.targetOrientation];
    [s setForeground:YES];
    if ([s respondsToSelector:@selector(setBackgrounded:)]) [s setBackgrounded:NO];
    if ([s respondsToSelector:@selector(setOccluded:)]) [s setOccluded:NO];
    if ([s respondsToSelector:@selector(setDeactivationReasons:)]) [s setDeactivationReasons:0];
    if ([s respondsToSelector:@selector(setStatusBarDisabled:)]) [s setStatusBarDisabled:YES];
    if ([s respondsToSelector:@selector(setDeviceOrientationEventsEnabled:)]) [s setDeviceOrientationEventsEnabled:NO];
    if ([s respondsToSelector:@selector(setEnhancedWindowingEnabled:)]) [s setEnhancedWindowingEnabled:YES];
    if ([s respondsToSelector:@selector(setScreenBoundsIgnoresSceneOrientation:)]) [s setScreenBoundsIgnoresSceneOrientation:YES];

    if ([CAPrefs shared].keepAliveWhenLocked) {
        if ([s respondsToSelector:@selector(setUnderLock:)]) [s setUnderLock:NO];
        if ([s respondsToSelector:@selector(bls_setBlanked:)]) [s bls_setBlanked:NO];
        if ([s respondsToSelector:@selector(bls_setLiveUpdating:)]) [s bls_setLiveUpdating:YES];
    }
    if ([s respondsToSelector:@selector(bls_setUnrestrictedFramerateUpdates:)]) {
        [s bls_setUnrestrictedFramerateUpdates:NO];
    }

    if ([s respondsToSelector:@selector(setSafeAreaInsetsPortrait:)]) {
        [s setSafeAreaInsetsPortrait:UIEdgeInsetsZero];
        [s setSafeAreaInsetsLandscapeLeft:UIEdgeInsetsZero];
        [s setSafeAreaInsetsLandscapeRight:UIEdgeInsetsZero];
        [s setSafeAreaInsetsPortraitUpsideDown:UIEdgeInsetsZero];
    }
}

@end
