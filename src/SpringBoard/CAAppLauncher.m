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
@property (nonatomic, strong) FBSceneWorkspace *carAirWorkspace;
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
        // Use FBSceneManager's primary _workspace ("FBSceneManager") which has _supportsLegacy=YES
        // so BOTH legacy AppDelegate.window apps (like YouTube) AND modern UIScene apps (like Google Maps) bind cleanly!
        FBSceneManager *fbMgr = [NSClassFromString(@"FBSceneManager") sharedInstance];
        if (fbMgr) {
            @try {
                _carAirWorkspace = [fbMgr valueForKey:@"_workspace"];
            } @catch (__unused NSException *e) {}
        }
        if (!_carAirWorkspace) {
            Class wsCls = NSClassFromString(@"FBSceneWorkspace");
            if (wsCls && [wsCls respondsToSelector:@selector(workspaceWithIdentifier:)]) {
                _carAirWorkspace = [wsCls workspaceWithIdentifier:@"com.carair.workspace"];
            }
        }
        CALog(@"CAAppLauncher bound FBSceneWorkspace: %@", _carAirWorkspace);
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

    // 1. Check CarAir's own FBSceneWorkspace first
    if (self.carAirWorkspace) {
        NSString *directID = [NSString stringWithFormat:@"sceneID:%@-default", bundleID];
        FBScene *wsScene = [self.carAirWorkspace sceneWithIdentifier:directID];
        if (wsScene && wsScene.isValid) {
            return wsScene;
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
            return;
        }
        FBScene *created = [self createDirectPhoneSceneForBundleID:bundleID];
        if (created) {
            if (completion) completion(created, nil);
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

- (FBScene *)createDirectPhoneSceneForBundleID:(NSString *)bundleID {
    @try {
        FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
        if (!self.carAirWorkspace || !mainDisp) {
            CALog(@"createDirectPhoneSceneForBundleID(%@): missing workspace=%@ or mainDisp=%@",
                  bundleID, self.carAirWorkspace, mainDisp);
            return nil;
        }

        NSString *sceneID = [NSString stringWithFormat:@"sceneID:%@-default", bundleID];
        FBScene *existing = [self.carAirWorkspace sceneWithIdentifier:sceneID];
        if (existing && existing.isValid) {
            if (!existing.isActive) {
                [existing activateWithTransitionContext:nil];
            }
            return existing;
        }

        Class rbsCls = NSClassFromString(@"RBSProcessIdentity");
        RBSProcessIdentity *rbsID = (rbsCls && [rbsCls respondsToSelector:@selector(identityForEmbeddedApplicationIdentifier:)])
            ? [rbsCls identityForEmbeddedApplicationIdentifier:bundleID] : nil;

        FBSSceneClientIdentity *clientID = nil;
        if (rbsID && [rbsID respondsToSelector:@selector(fbs_sceneClientIdentity)]) {
            clientID = [rbsID fbs_sceneClientIdentity];
        }
        if (!clientID && rbsID) {
            clientID = [NSClassFromString(@"FBSSceneClientIdentity") identityForProcessIdentity:rbsID];
        }
        if (!clientID) {
            clientID = [NSClassFromString(@"FBSSceneClientIdentity") identityForBundleID:bundleID];
        }

        Class specCls = NSClassFromString(@"UIApplicationSceneSpecification");
        FBSSceneSpecification *spec = (specCls && [specCls respondsToSelector:@selector(specification)])
            ? [specCls specification] : [[specCls alloc] init];

        // STEP A: Create, configure, and activate the FBScene FIRST in the _supportsLegacy=YES workspace
        // so that legacy non-UIScene apps (e.g. YouTube) receive their initial scene during UIApplicationMain() handshake!
        FBScene *created = [self.carAirWorkspace createScene:^(id<FBSceneCreating> maker) {
            [maker setIdentifier:sceneID];
            [maker setClientIdentity:clientID];
            [maker setSpecification:spec];
        }];

        if (created) {
            [created configureParameters:^(FBSMutableSceneParameters *params) {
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
            }];
            [created activateWithTransitionContext:nil];
        }

        // STEP B: Spawn the application process via RunningBoard AFTER the scene is active and waiting
        if (rbsID && ![self isProcessRunningForBundleID:bundleID]) {
            Class ctxCls = NSClassFromString(@"RBSLaunchContext");
            Class reqCls = NSClassFromString(@"RBSLaunchRequest");
            if (ctxCls && reqCls && [ctxCls respondsToSelector:@selector(contextWithIdentity:)]) {
                RBSLaunchContext *lctx = [ctxCls contextWithIdentity:rbsID];
                if ([lctx respondsToSelector:@selector(setExplanation:)]) {
                    lctx.explanation = @"CarAir Scene Host";
                }
                RBSLaunchRequest *lreq = [[reqCls alloc] initWithContext:lctx];
                if ([lreq respondsToSelector:@selector(execute:error:)]) {
                    id procHandle = nil;
                    NSError *lerr = nil;
                    BOOL launched = [lreq execute:&procHandle error:&lerr];
                    CALog(@"RBSLaunchRequest(%@) -> ok=%d handle=%@ err=%@", bundleID, launched, procHandle, lerr);
                }
            }
        }

        CALog(@"FBSceneWorkspace createScene(%@) -> scene=%@ active=%d contentState=%ld",
              bundleID, created.identifier, created.isActive, (long)created.contentState);
        return created;
    } @catch (NSException *e) {
        CALog(@"createDirectPhoneSceneForBundleID(%@) exception: %@", bundleID, e);
        return nil;
    }
}

- (void)acquirePhoneSceneForBundleID:(NSString *)bundleID
                          completion:(void (^)(FBScene *scene, NSError *error))completion {
    if (!bundleID.length) {
        if (completion) completion(nil, [NSError errorWithDomain:@"com.carair" code:-2 userInfo:nil]);
        return;
    }

    // 1. Reuse existing SpringBoard or CarAir phone scene if already created
    FBScene *existing = [self existingPhoneSceneForBundleID:bundleID];
    if (existing) {
        CALog(@"Found existing phone FBScene %@ for %@ (active=%d, pid=%d)",
              existing.identifier, bundleID, existing.isActive, existing.clientProcess ? existing.clientProcess.pid : 0);
        if ([existing respondsToSelector:@selector(activateWithTransitionContext:)] && !existing.isActive) {
            @try { [existing activateWithTransitionContext:nil]; } @catch (__unused NSException *e) {}
        }
        if (existing.clientProcess.pid <= 0 && ![self isProcessRunningForBundleID:bundleID]) {
            Class rbsCls = NSClassFromString(@"RBSProcessIdentity");
            RBSProcessIdentity *rbsID = (rbsCls && [rbsCls respondsToSelector:@selector(identityForEmbeddedApplicationIdentifier:)])
                ? [rbsCls identityForEmbeddedApplicationIdentifier:bundleID] : nil;
            if (rbsID) {
                RBSLaunchContext *lctx = [NSClassFromString(@"RBSLaunchContext") contextWithIdentity:rbsID];
                RBSLaunchRequest *lreq = [[NSClassFromString(@"RBSLaunchRequest") alloc] initWithContext:lctx];
                id ph = nil; NSError *le = nil;
                [lreq execute:&ph error:&le];
            }
        }
        [existing updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
            [s setForeground:YES];
            if ([s respondsToSelector:@selector(setUnderLock:)]) [s setUnderLock:NO];
        }];
        if (completion) completion(existing, nil);
        return;
    }

    // 2. If the process is somehow running headless WITHOUT any FBScene (e.g. legacy app launched without scene),
    // terminate the headless process cleanly first so its fresh UIApplicationMain() picks up our newly created FBScene!
    if ([self isProcessRunningForBundleID:bundleID]) {
        FBSystemService *sys = [NSClassFromString(@"FBSystemService") sharedInstance];
        if (sys && [sys respondsToSelector:@selector(terminateApplication:forReason:andReport:withDescription:completion:)]) {
            CALog(@"Terminating scene-less running process %@ before creating legacy-compatible FBScene...", bundleID);
            [sys terminateApplication:bundleID forReason:0 andReport:NO withDescription:@"CarAir rebind scene" completion:^{
                dispatch_async(dispatch_get_main_queue(), ^{
                    FBScene *directScene = [self createDirectPhoneSceneForBundleID:bundleID];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        if (completion) completion(directScene, nil);
                    });
                });
            }];
            return;
        }
    }

    // 3. Direct FrontBoard (_supportsLegacy=YES) scene creation + RunningBoard process launch
    FBScene *directScene = [self createDirectPhoneSceneForBundleID:bundleID];
    if (directScene) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (completion) completion(directScene, nil);
        });
        return;
    }

    // 4. Fallback: launch via LSApplicationWorkspace if unlocked and poll
    CALog(@"Direct FBScene creation returned nil for %@, falling back to LSApplicationWorkspace", bundleID);
    [[NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace] openApplicationWithBundleID:bundleID];
    [self pollForSceneOfBundleID:bundleID attempts:20 completion:completion];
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
