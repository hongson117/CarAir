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
@end

@implementation CAHostedSceneRecord
@end

@interface CAAppLauncher ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, CAHostedSceneRecord *> *hostedRecords;
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *iconCache;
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
    FBSceneManager *mgr = [NSClassFromString(@"FBSceneManager") sharedInstance];
    if (!mgr) return nil;

    __block FBScene *bestScene = nil;
    [mgr enumerateScenesWithBlock:^(FBScene *scene, BOOL *stop) {
        if ([CAAppLauncher isPhoneApplicationScene:scene matchingBundleID:bundleID]) {
            bestScene = scene;
            // Prefer the "-default" primary scene if multiple exist
            if ([scene.identifier hasSuffix:@"-default"]) {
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
        // Last-resort: if process is running or scene exists at all, return scene or create canonical scene
        if (scene) {
            if (completion) completion(scene, nil);
            return;
        }
        FBScene *created = [self createFallbackPhoneSceneForBundleID:bundleID];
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

- (FBScene *)createFallbackPhoneSceneForBundleID:(NSString *)bundleID {
    @try {
        FBSceneManager *mgr = [NSClassFromString(@"FBSceneManager") sharedInstance];
        FBSDisplayConfiguration *mainDisp = [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];
        if (!mgr || !mainDisp) return nil;

        NSString *sceneID = [NSString stringWithFormat:@"sceneID:%@-default", bundleID];
        FBScene *existing = [mgr sceneWithIdentifier:sceneID];
        if (existing) return existing;

        FBSMutableSceneDefinition *def = [NSClassFromString(@"FBSMutableSceneDefinition") definition];
        def.identity = [NSClassFromString(@"FBSSceneIdentity") identityForIdentifier:sceneID
                                                                 workspaceIdentifier:@"com.apple.SpringBoard.SceneWorkspace.Main"];
        def.clientIdentity = [NSClassFromString(@"FBSSceneClientIdentity") identityForBundleID:bundleID];
        FBSSceneSpecification *spec = [NSClassFromString(@"UIApplicationSceneSpecification") specification];
        def.specification = spec;

        FBSMutableSceneParameters *params = [NSClassFromString(@"FBSMutableSceneParameters") parametersForSpecification:spec];
        [params setDisplay:mainDisp];
        [params updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
            [s setDisplayConfiguration:mainDisp];
            [s setFrame:CGRectMake(0, 0, 414, 736)];
            [s setInterfaceOrientation:UIInterfaceOrientationPortrait];
            [s setForeground:YES];
        }];

        CALog(@"Creating fallback FBScene %@ for %@", sceneID, bundleID);
        return [mgr createSceneWithDefinition:def initialParameters:params];
    } @catch (NSException *e) {
        CALog(@"createFallbackPhoneSceneForBundleID(%@) exception: %@", bundleID, e);
        return nil;
    }
}

- (void)acquirePhoneSceneForBundleID:(NSString *)bundleID
                          completion:(void (^)(FBScene *scene, NSError *error))completion {
    if (!bundleID.length) {
        if (completion) completion(nil, [NSError errorWithDomain:@"com.carair" code:-2 userInfo:nil]);
        return;
    }

    FBScene *existing = [self existingPhoneSceneForBundleID:bundleID];
    BOOL running = [self isProcessRunningForBundleID:bundleID];

    if (existing && running) {
        CALog(@"Reusing live phone FBScene %@ for %@", existing.identifier, bundleID);
        if (completion) completion(existing, nil);
        return;
    }

    // Launch the app process via FBSystemService.
    // If the canonical FBScene already exists (remnant/suspended), __ActivateSuspended spawns the process quietly without flashing main screen.
    // If no FBScene exists yet (first open since boot), normal openApplication lets SpringBoard build its full SBDeviceApplicationSceneHandle cleanly.
    NSDictionary *opts = existing ? @{ @"__ActivateSuspended": @YES } : @{};
    CALog(@"Launching %@ via FBSystemService (existingScene=%@, opts=%@)", bundleID, existing.identifier, opts);

    FBSystemService *sys = [NSClassFromString(@"FBSystemService") sharedInstance];
    if (sys && [sys respondsToSelector:@selector(openApplication:withOptions:originator:requestID:completion:)]) {
        [sys openApplication:bundleID withOptions:opts originator:nil requestID:nil completion:^(NSError *err) {
            if (err) {
                CALog(@"FBSystemService openApplication(%@) error: %@ — retrying without suspended flag", bundleID, err);
                if (opts.count > 0) {
                    [sys openApplication:bundleID withOptions:@{} originator:nil requestID:nil completion:^(__unused NSError *err2) {}];
                }
            }
        }];
    } else {
        [[NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace] openApplicationWithBundleID:bundleID];
    }

    [self pollForSceneOfBundleID:bundleID attempts:25 completion:completion];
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
    }

    rec.scene = scene;
    rec.targetFrame = frame;
    rec.targetOrientation = orientation;
    rec.targetDisplayConfig = displayConfig ?: rec.originalDisplayConfig;
}

- (void)unregisterHostedScene:(FBScene *)scene restoreToMainScreen:(BOOL)restore {
    if (!scene || !scene.identifier.length) return;
    CAHostedSceneRecord *rec = self.hostedRecords[scene.identifier];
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
