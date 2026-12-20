#import "CAAppLauncher.h"
#import "CAPrefs.h"
#import "CALogger.h"
#import <objc/runtime.h>

@implementation CAAppEntry
@end

@interface CAHostedSceneRecord : NSObject
@property (nonatomic, weak) FBScene *scene;
@property (nonatomic, copy) NSString *sceneID;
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
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *iconCache;
@property (nonatomic, strong) NSMutableSet<id> *activeTransactions;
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
        _iconCache = [[NSCache alloc] init];
        _iconCache.countLimit = 120;
        _activeTransactions = [NSMutableSet set];
    }
    return self;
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
    return [[bundleID componentsSeparatedByString:@"."] lastObject] ?: bundleID;
}

- (UIImage *)iconForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return nil;
    UIImage *cached = [self.iconCache objectForKey:bundleID];
    if (cached) return cached;

    UIImage *img = nil;
    if ([UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        // format 2 = standard SpringBoard home screen app icon (60x60 pt)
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
        // Include all User apps + useful visible Apple apps (Safari, Maps, Music, Podcasts, Files, Preferences, etc.)
        if ([type isEqualToString:@"System"]) {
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
    NSMutableArray<CAAppEntry *> *entries = [NSMutableArray array];
    Class sbCtrlCls = NSClassFromString(@"SBApplicationController");
    for (NSString *bid in [CAPrefs shared].bridgedBundleIDs) {
        if (!bid.length) continue;
        if (sbCtrlCls) {
            SBApplication *sbApp = [[sbCtrlCls sharedInstance] applicationWithBundleIdentifier:bid];
            if (!sbApp) continue; // skip starter bundle IDs that are not installed on this device
        }
        CAAppEntry *e = [[CAAppEntry alloc] init];
        e.bundleID = bid;
        e.displayName = [self displayNameForBundleID:bid];
        e.icon = [self iconForBundleID:bid];
        [entries addObject:e];
    }
    return entries;
}

+ (BOOL)isPhoneApplicationScene:(FBScene *)scene matchingBundleID:(NSString *)bundleID {
    if (!scene || !scene.isValid || !bundleID.length) return NO;

    NSString *clientBid = nil;
    if (scene.clientProcess && scene.clientProcess.bundleIdentifier.length) {
        clientBid = scene.clientProcess.bundleIdentifier;
    } else if (scene.definition && scene.definition.clientIdentity) {
        clientBid = [scene.definition.clientIdentity bundleIdentifier];
    }
    if (![clientBid isEqualToString:bundleID]) {
        // Fallback check on scene identifier format "sceneID:<bundleID>-..."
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
        [scene.identifier containsString:@"Dashboard"]) {
        return NO;
    }
    return YES;
}

- (FBScene *)existingPhoneSceneForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return nil;

    // 1. Check FBSceneManager directly by canonical sceneID first (populated by FBApplicationUpdateScenesTransaction)
    FBSceneManager *mgr = [NSClassFromString(@"FBSceneManager") sharedInstance];
    NSString *canonicalID = [NSString stringWithFormat:@"sceneID:%@-default", bundleID];
    if (mgr && [mgr respondsToSelector:@selector(sceneWithIdentifier:)]) {
        FBScene *direct = [mgr sceneWithIdentifier:canonicalID];
        if (direct && direct.isValid) {
            return direct;
        }
    }

    // 2. Check SpringBoard's SBMainDisplaySceneManager handles (where normal iOS 16 app scenes live!)
    Class coordCls = NSClassFromString(@"SBSceneManagerCoordinator");
    if (coordCls && [coordCls respondsToSelector:@selector(mainDisplaySceneManager)]) {
        SBMainDisplaySceneManager *sbMgr = [coordCls mainDisplaySceneManager];
        if ([sbMgr respondsToSelector:@selector(externalApplicationSceneHandles)]) {
            NSSet<SBApplicationSceneHandle *> *handles = [sbMgr externalApplicationSceneHandles];
            for (SBApplicationSceneHandle *h in handles) {
                SBApplication *app = [h respondsToSelector:@selector(application)] ? [h application] : nil;
                if ([app.bundleIdentifier isEqualToString:bundleID]) {
                    FBScene *sc = [h respondsToSelector:@selector(sceneIfExists)] ? [h sceneIfExists] : nil;
                    if (!sc && [h respondsToSelector:@selector(scene)]) {
                        sc = [h scene];
                    }
                    if (sc && sc.isValid && [CAAppLauncher isPhoneApplicationScene:sc matchingBundleID:bundleID]) {
                        return sc;
                    }
                }
            }
        }
    }

    // 2. Also check FBSceneManager workspace (for scenes created directly by CarAir or DashBoard)
    FBSceneManager *mgr = [NSClassFromString(@"FBSceneManager") sharedInstance];
    if (!mgr) return nil;

    __block FBScene *bestScene = nil;
    [mgr enumerateScenesWithBlock:^(FBScene *scene, BOOL *stop) {
        if ([CAAppLauncher isPhoneApplicationScene:scene matchingBundleID:bundleID]) {
            bestScene = scene;
            if ([scene.identifier hasSuffix:@"-default"] || [scene.identifier hasPrefix:@"CarAirScene:"]) {
                *stop = YES;
            }
        }
    }];
    return bestScene;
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
        if (completion) completion(scene, nil);
        return;
    }

    if (attemptsLeft <= 0) {
        if (scene) {
            if (completion) completion(scene, nil);
        } else {
            NSError *err = [NSError errorWithDomain:@"com.carair.launcher"
                                               code:-1
                                           userInfo:@{NSLocalizedDescriptionKey: @"Timed out waiting for FBScene"}];
            if (completion) completion(nil, err);
        }
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self pollForSceneOfBundleID:bundleID attempts:(attemptsLeft - 1) completion:completion];
    });
}

- (void)startSceneTransactionForBundleID:(NSString *)bundleID
                              completion:(void (^)(FBScene *scene, NSError *error))completion {
    @try {
        FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
        Class txCls = NSClassFromString(@"FBApplicationUpdateScenesTransaction");
        if (!txCls || !mainDisp) {
            CALog(@"Missing FBApplicationUpdateScenesTransaction (%@) or mainDisp (%@)", txCls, mainDisp);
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

        NSString *sceneID = [NSString stringWithFormat:@"sceneID:%@-default", bundleID];
        [tx updateSceneWithIdentifier:sceneID parameters:params transitionContext:nil];

        [self.activeTransactions addObject:tx];
        CALog(@"Beginning FBApplicationUpdateScenesTransaction for %@ (sceneID=%@)", bundleID, sceneID);
        [tx begin];

        // Release transaction reference after 6s once completed
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.activeTransactions removeObject:tx];
        });

        [self pollForSceneOfBundleID:bundleID attempts:25 completion:completion];
    } @catch (NSException *e) {
        CALog(@"startSceneTransactionForBundleID(%@) exception: %@", bundleID, e);
        if (completion) completion(nil, [NSError errorWithDomain:@"com.carair" code:-4 userInfo:@{NSLocalizedDescriptionKey: e.reason ?: @"Transaction exception"}]);
    }
}

- (void)acquirePhoneSceneForBundleID:(NSString *)bundleID
                          completion:(void (^)(FBScene *scene, NSError *error))completion {
    if (!bundleID.length) {
        if (completion) completion(nil, [NSError errorWithDomain:@"com.carair" code:-2 userInfo:nil]);
        return;
    }

    // 1. Reuse existing live FBScene if already created and has an active client process
    FBScene *existing = [self existingPhoneSceneForBundleID:bundleID];
    if (existing && (existing.clientProcess.pid > 0 || [self isProcessRunningForBundleID:bundleID])) {
        CALog(@"Reusing live phone FBScene %@ for %@ (contentState=%ld, pid=%d)",
              existing.identifier, bundleID, (long)existing.contentState,
              existing.clientProcess ? existing.clientProcess.pid : 0);
        [existing updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
            [s setForeground:YES];
            if ([s respondsToSelector:@selector(setUnderLock:)]) [s setUnderLock:NO];
        }];
        if (completion) completion(existing, nil);
        return;
    }

    // 2. If a headless process is running WITHOUT any FBScene (remnant from earlier test), terminate it cleanly
    // so FBApplicationUpdateScenesTransaction launches it with proper FBSApplicationInitializationContext!
    if (!existing && [self isProcessRunningForBundleID:bundleID]) {
        FBSystemService *sys = [NSClassFromString(@"FBSystemService") sharedInstance];
        if (sys && [sys respondsToSelector:@selector(terminateApplication:forReason:andReport:withDescription:completion:)]) {
            CALog(@"Terminating headless process %@ before FBApplicationUpdateScenesTransaction...", bundleID);
            [sys terminateApplication:bundleID forReason:0 andReport:NO withDescription:@"CarAir scene bootstrap" completion:^{
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self startSceneTransactionForBundleID:bundleID completion:completion];
                });
            }];
            return;
        }
    }

    // 3. Use Apple DashBoard's native FBApplicationUpdateScenesTransaction (supports BOTH legacy YouTube & UIScene Google Maps!)
    [self startSceneTransactionForBundleID:bundleID completion:completion];
}

- (void)registerHostedScene:(FBScene *)scene
                targetFrame:(CGRect)frame
                orientation:(UIInterfaceOrientation)orientation
       displayConfiguration:(FBSDisplayConfiguration *)displayConfig {
    if (!scene || !scene.identifier.length) return;

    CAHostedSceneRecord *rec = self.hostedRecords[scene.identifier];
    if (!rec) {
        rec = [[CAHostedSceneRecord alloc] init];
        rec.scene = scene;
        rec.sceneID = scene.identifier;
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
    rec.targetFrame = frame;
    rec.targetOrientation = orientation;
    rec.targetDisplayConfig = displayConfig ?: rec.originalDisplayConfig;
}

- (void)unregisterHostedScene:(FBScene *)scene restoreToMainScreen:(BOOL)restore {
    if (!scene || !scene.identifier.length) return;
    CAHostedSceneRecord *rec = self.hostedRecords[scene.identifier];
    if (rec.underLockAssertion && [rec.underLockAssertion respondsToSelector:@selector(invalidate)]) {
        @try { [rec.underLockAssertion performSelector:@selector(invalidate)]; } @catch (__unused NSException *e) {}
        rec.underLockAssertion = nil;
    }
    [self.hostedRecords removeObjectForKey:scene.identifier];

    if (restore && rec && scene.isValid) {
        FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration]
            ?: rec.originalDisplayConfig;
        CGRect mainBounds = mainDisp ? mainDisp.bounds : CGRectMake(0, 0, 414, 736);
        CALog(@"Restoring scene %@ back to iPhone main display bounds %@",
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
            CALog(@"Restore scene %@ exception: %@", scene.identifier, e);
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
