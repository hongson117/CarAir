#import "CAAppLauncher.h"
#import "CAPrefs.h"
#import "CALogger.h"
#import "CARootPath.h"
#import <objc/runtime.h>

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

- (void)ensureDisplayPipelineReadyForColdLaunch {
    // When cold-launching OpenGL/Metal vector-map apps (Waze Mod, Google Maps) while the iPhone screen
    // sits dimmed/off in the car console or on a desk, iOS halts CADisplay.mainDisplay's initial vsync
    // until SBBacklightController wakes the display pipeline once. After initial GPU context creation,
    // SBMainDisplaySceneManager + bls_setLiveUpdating keep rendering live even after the screen re-sleeps!
    Class blCls = NSClassFromString(@"SBBacklightController");
    if (blCls && [blCls respondsToSelector:@selector(sharedInstance)]) {
        SBBacklightController *bl = [blCls sharedInstance];
        BOOL isDim = [bl respondsToSelector:@selector(screenIsDim)] ? [bl screenIsDim] : YES;
        if (isDim && [bl respondsToSelector:@selector(turnOnScreenFullyWithBacklightSource:)]) {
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

- (void)startSceneTransactionForBundleID:(NSString *)bundleID
                              completion:(void (^)(FBScene *scene, NSError *error))completion {
    @try {
        [self ensureDisplayPipelineReadyForColdLaunch];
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

    FBScene *existing = [self existingPhoneSceneForBundleID:bundleID];
    if (existing && (existing.clientProcess.pid > 0 || [self isProcessRunningForBundleID:bundleID])) {
        NSUInteger layers = [CAAppLauncher gpuLayerCountForScene:existing];
        CALogInfo(@"SCENE", @"Reusing live phone FBScene %@ for %@ (contentState=%ld, layers=%lu, pid=%d)",
                  existing.identifier, bundleID, (long)existing.contentState, (unsigned long)layers,
                  existing.clientProcess ? existing.clientProcess.pid : 0);
        [existing updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
            [s setForeground:YES];
            if ([s respondsToSelector:@selector(setDeactivationReasons:)]) [s setDeactivationReasons:0];
            if ([s respondsToSelector:@selector(setUnderLock:)]) [s setUnderLock:NO];
        }];
        if (completion) completion(existing, nil);
        return;
    }

    // Coalesce concurrent cold-launch requests for the same bundleID so keep-alive and split-screen never race!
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

    if (!existing && [self isProcessRunningForBundleID:bundleID]) {
        FBSystemService *sys = [NSClassFromString(@"FBSystemService") sharedInstance];
        if (sys && [sys respondsToSelector:@selector(terminateApplication:forReason:andReport:withDescription:completion:)]) {
            CALogWarn(@"SCENE", @"Terminating headless process %@ before clean FBApplicationUpdateScenesTransaction bootstrap...", bundleID);
            [sys terminateApplication:bundleID forReason:0 andReport:NO withDescription:@"CarAir scene bootstrap" completion:^{
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self startSceneTransactionForBundleID:bundleID completion:finishAll];
                });
            }];
            return;
        }
    }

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
}

- (void)unregisterHostedScene:(FBScene *)scene restoreToMainScreen:(BOOL)restore {
    if (!scene || !scene.identifier.length) return;
    CAHostedSceneRecord *rec = self.hostedRecords[scene.identifier];
    if (!rec) return;

    NSString *bid = rec.bundleID ?: [CAAppLauncher bundleIDForScene:scene];
    // If Waze Mod background keep-alive is active (e.g. user maximized YouTube full-screen),
    // keep Waze's scene alive in background instead of suspending it!
    if (restore && bid.length && [self.keepAliveBundleIDs containsObject:bid] &&
        [CAPrefs shared].enabled && [CAPrefs shared].wazeKeepAliveBackground) {
        rec.isBackgroundKeepAliveOnly = YES;
        FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration]
            ?: rec.originalDisplayConfig;
        rec.targetDisplayConfig = mainDisp;
        rec.targetFrame = CGRectMake(0, 0, 390, 480);
        rec.targetOrientation = UIInterfaceOrientationPortrait;
        CALogInfo(@"WAZE", @"Keeping %@ scene (%@) alive in background for continuous GPS, voice & Floating Bubble.",
                  bid, scene.identifier);
        @try {
            [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
                [self applyHostedOverrideIfNeededForScene:scene mutableSettings:s];
            }];
        } @catch (__unused NSException *e) {}
        return;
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
        CALogInfo(@"SCENE", @"Restoring scene %@ back to iPhone main display bounds %@",
                  scene.identifier, NSStringFromCGRect(mainBounds));
        @try {
            [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
                if (mainDisp) [s setDisplayConfiguration:mainDisp];
                [s setFrame:CGRectMake(0, 0, mainBounds.size.width, mainBounds.size.height)];
                [s setInterfaceOrientation:UIInterfaceOrientationPortrait];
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

- (void)setBackgroundKeepAliveEnabled:(BOOL)keepAlive forBundleID:(NSString *)bundleID {
    if (!bundleID.length) return;
    if (keepAlive) {
        if (![self isAppInstalled:bundleID] || ![CAPrefs shared].wazeKeepAliveBackground) return;
        [self.keepAliveBundleIDs addObject:bundleID];
        FBScene *existing = [self existingPhoneSceneForBundleID:bundleID];
        if (existing && [self isSceneActivelyHosted:existing]) {
            return; // Already actively hosted in a pane
        }
        // Bootstrap or keep Waze Mod alive quietly in background
        [self acquirePhoneSceneForBundleID:bundleID completion:^(FBScene *scene, NSError *error) {
            if (!scene || error || ![self.keepAliveBundleIDs containsObject:bundleID]) return;
            if ([self isSceneActivelyHosted:scene]) return;
            CAHostedSceneRecord *rec = [self ensureRecordForScene:scene];
            rec.bundleID = bundleID;
            rec.isBackgroundKeepAliveOnly = YES;
            rec.targetDisplayConfig = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
            rec.targetFrame = CGRectMake(0, 0, 390, 480);
            rec.targetOrientation = UIInterfaceOrientationPortrait;
            @try {
                [scene updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
                    [self applyHostedOverrideIfNeededForScene:scene mutableSettings:s];
                }];
            } @catch (__unused NSException *e) {}
            CALogInfo(@"WAZE", @"Activated background keep-alive on %@ (%@)", bundleID, scene.identifier);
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
        if ([s respondsToSelector:@selector(bls_setUnrestrictedFramerateUpdates:)]) [s bls_setUnrestrictedFramerateUpdates:YES];
    }

    if ([s respondsToSelector:@selector(setSafeAreaInsetsPortrait:)]) {
        [s setSafeAreaInsetsPortrait:UIEdgeInsetsZero];
        [s setSafeAreaInsetsLandscapeLeft:UIEdgeInsetsZero];
        [s setSafeAreaInsetsLandscapeRight:UIEdgeInsetsZero];
        [s setSafeAreaInsetsPortraitUpsideDown:UIEdgeInsetsZero];
    }
}

@end
