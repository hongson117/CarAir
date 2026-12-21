#import <UIKit/UIKit.h>
#include <dlfcn.h>
#import "CALogger.h"
#import "CAPrefs.h"
#import "CAPrivateHeaders.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CADeskSimulatorManager.h"
#import "CACarPlayManager.h"
#import "CAHeadUnitServer.h"
#import "CARuntimeDumper.h"

#pragma mark - SpringBoard Lifecycle, Pocket Lock Keep-Alive & Scene Settings Protection

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    [[CAIPCBridge shared] start];
    [[CACarPlayManager shared] start];
    [[CAHeadUnitServer shared] start];
    CALogInfo(@"BOOT", @"SpringBoard launched. CarAir v2.0.7 active (enabled=%d, bridgedApps=%lu, left=%@, right=%@, wazeBubble=%d, wirelessAutoResume=%d).",
              [CAPrefs shared].enabled,
              (unsigned long)[CAPrefs shared].bridgedBundleIDs.count,
              [CAPrefs shared].leftBundleID,
              [CAPrefs shared].rightBundleID,
              [CAPrefs shared].wazeBubbleEnabled,
              [CAPrefs shared].wirelessAutoResume);
    [CARuntimeDumper registerNotifications];
    [[CADeskSimulatorManager shared] start];
}

%end

// Crucial for Wireless & Wired CarPlay when the iPhone screen is locked/off in pocket or console:
// prevents SBSuspendedUnderLockManager from suspending hosted YouTube & Waze Mod scenes!
%hook SBMainDisplaySceneManager

- (BOOL)suspendedUnderLockManager:(id)manager shouldPreventUnderLockForScene:(FBScene *)scene {
    if ([CAPrefs shared].enabled && [CAPrefs shared].keepAliveWhenLocked &&
        scene && [[CAAppLauncher shared] isSceneActivelyHosted:scene]) {
        return YES;
    }
    return %orig;
}

- (BOOL)suspendedUnderLockManager:(id)manager shouldPreventSuspendUnderLockForScene:(FBScene *)scene {
    if ([CAPrefs shared].enabled && [CAPrefs shared].keepAliveWhenLocked &&
        scene && [[CAAppLauncher shared] isSceneActivelyHosted:scene]) {
        return YES;
    }
    return %orig;
}

%end

%hook SBSceneManagerCoordinator

- (void)sceneManager:(id)manager
interceptUpdateForScene:(FBScene *)scene
     withNewSettings:(UIMutableApplicationSceneSettings *)newSettings {
    %orig;
    if ([CAPrefs shared].enabled && [[CAAppLauncher shared] isSceneActivelyHosted:scene]) {
        [[CAAppLauncher shared] applyHostedOverrideIfNeededForScene:scene mutableSettings:newSettings];
    }
}

%end

%hook FBSceneWorkspace

// Verified Build 20H364 signature: [v48@0:8@16@24@32@?40]
- (void)scene:(FBScene *)scene
handleUpdateToSettings:(FBSSceneSettings *)settings
withTransitionContext:(id)context
   completion:(id)completion {
    if ([CAPrefs shared].enabled && scene && settings && [[CAAppLauncher shared] isSceneActivelyHosted:scene]) {
        id mut = [settings mutableCopy];
        if ([mut isKindOfClass:%c(UIMutableApplicationSceneSettings)]) {
            [[CAAppLauncher shared] applyHostedOverrideIfNeededForScene:scene mutableSettings:mut];
            %orig(scene, [mut copy], context, completion);
            return;
        }
    }
    %orig;
}

%end

%hook FBScene

- (void)updateSettings:(FBSSceneSettings *)settings
 withTransitionContext:(id)context {
    if ([CAPrefs shared].enabled && settings && [[CAAppLauncher shared] isSceneActivelyHosted:self]) {
        id mut = [settings mutableCopy];
        if ([mut isKindOfClass:%c(UIMutableApplicationSceneSettings)]) {
            [[CAAppLauncher shared] applyHostedOverrideIfNeededForScene:self mutableSettings:mut];
            %orig(mut, context);
            return;
        }
    }
    %orig;
}

- (void)updateSettings:(FBSSceneSettings *)settings
 withTransitionContext:(id)context
            completion:(id)completion {
    if ([CAPrefs shared].enabled && settings && [[CAAppLauncher shared] isSceneActivelyHosted:self]) {
        id mut = [settings mutableCopy];
        if ([mut isKindOfClass:%c(UIMutableApplicationSceneSettings)]) {
            [[CAAppLauncher shared] applyHostedOverrideIfNeededForScene:self mutableSettings:mut];
            %orig(mut, context, completion);
            return;
        }
    }
    %orig;
}

%end

#pragma mark - CarKit Policy Hooks Inside SpringBoard (for SBSApplicationCarPlayService icon queries)

static CRCarPlayAppDeclaration *CAEnsureSBBridgedDeclaration(CRCarPlayAppDeclaration *decl, NSString *bundleID, NSString *path) {
    if (![CAPrefs shared].enabled || !bundleID.length || ![[CAPrefs shared] isAppBridged:bundleID]) {
        return decl;
    }
    if (!decl) {
        Class cls = NSClassFromString(@"CRCarPlayAppDeclaration");
        if (cls) {
            decl = [[cls alloc] init];
            [decl setBundleIdentifier:bundleID];
            if (path.length && [decl respondsToSelector:@selector(setBundlePath:)]) {
                [decl setBundlePath:path];
            }
        }
    }
    if ([CAPrefs shared].forcePhoneModeForNavApps && [decl respondsToSelector:@selector(setSupportsTemplates:)]) {
        [decl setSupportsTemplates:NO];
    }
    return decl;
}

%hook CRCarPlayAppDeclaration

+ (id)declarationForBundleIdentifier:(NSString *)bundleID entitlements:(id)ents infoPlist:(id)info {
    return CAEnsureSBBridgedDeclaration(%orig, bundleID, nil);
}

+ (id)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents {
    return CAEnsureSBBridgedDeclaration(%orig, bundleID, nil);
}

+ (id)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents bundlePath:(NSString *)path {
    return CAEnsureSBBridgedDeclaration(%orig, bundleID, path);
}

+ (id)declarationForAppProxy:(LSApplicationProxy *)proxy {
    NSString *bid = [proxy respondsToSelector:@selector(applicationIdentifier)] ? [proxy applicationIdentifier] : nil;
    return CAEnsureSBBridgedDeclaration(%orig, bid, nil);
}

%end

static CRCarPlayAppPolicy *CAApplySBBridgedCarPlayPolicy(CRCarPlayAppPolicy *policy, NSString *bid) {
    if (![CAPrefs shared].enabled || !bid.length || ![[CAPrefs shared] isAppBridged:bid]) {
        return policy;
    }
    if (!policy) {
        Class polCls = NSClassFromString(@"CRCarPlayAppPolicy");
        if (polCls) policy = [[polCls alloc] init];
    }
    if (!policy) return nil;

    [policy setCarPlaySupported:YES];
    [policy setCanDisplayOnCarScreen:YES];
    [policy setBadgesAppIcon:YES];
    [policy setShowsNotifications:YES];
    [policy setLaunchUsingSiri:NO];
    [policy setLaunchNotificationsUsingSiri:NO];
    [policy setLaunchUsingMusicUIService:NO];
    if ([CAPrefs shared].forcePhoneModeForNavApps) {
        [policy setLaunchUsingTemplateUI:NO];
    }
    if ([policy applicationCategory] == 0) {
        [policy setApplicationCategory:16];
    }
    return policy;
}

%hook CRCarPlayAppPolicyEvaluator

- (CRCarPlayAppPolicy *)effectivePolicyForAppDeclaration:(CRCarPlayAppDeclaration *)decl {
    NSString *bid = (decl && [decl respondsToSelector:@selector(bundleIdentifier)]) ? decl.bundleIdentifier : nil;
    return CAApplySBBridgedCarPlayPolicy(%orig, bid);
}

- (CRCarPlayAppPolicy *)effectivePolicyForAppDeclaration:(CRCarPlayAppDeclaration *)decl
                         inVehicleWithCertificateSerial:(id)serial {
    NSString *bid = (decl && [decl respondsToSelector:@selector(bundleIdentifier)]) ? decl.bundleIdentifier : nil;
    return CAApplySBBridgedCarPlayPolicy(%orig, bid);
}

%end

%ctor {
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/CarKit.framework/CarKit", RTLD_NOW);
        dlopen("/System/Library/PrivateFrameworks/CarPlayServices.framework/CarPlayServices", RTLD_NOW);

        [CAPrefs shared];
        CALogInstallCrashAndMemoryMonitors(@"SpringBoard");
        [[CAIPCBridge shared] start];
        [CARuntimeDumper registerNotifications];
        CALogInfo(@"BOOT", @"CarAirSB v2.0.7 initialized SpringBoard UIRootSceneWindow host + USB PC Head-Unit server.");
        %init;

        dispatch_async(dispatch_get_main_queue(), ^{
            [[CACarPlayManager shared] start];
            [[CAHeadUnitServer shared] start];
        });
    }
}
