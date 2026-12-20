#import <UIKit/UIKit.h>
#include <dlfcn.h>
#import "CALogger.h"
#import "CAPrefs.h"
#import "CAPrivateHeaders.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CADeskSimulatorManager.h"
#import "CACarPlayManager.h"
#import "CARuntimeDumper.h"

#pragma mark - SpringBoard Lifecycle & Scene Settings Protection

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    [[CAIPCBridge shared] start];
    CALogInfo(@"BOOT", @"SpringBoard launched. CarAir v1.1.4 active (enabled=%d, bridgedApps=%lu, left=%@, right=%@, wazeBubble=%d, wazeKeepAlive=%d).",
              [CAPrefs shared].enabled,
              (unsigned long)[CAPrefs shared].bridgedBundleIDs.count,
              [CAPrefs shared].leftBundleID,
              [CAPrefs shared].rightBundleID,
              [CAPrefs shared].wazeBubbleEnabled,
              [CAPrefs shared].wazeKeepAliveBackground);
    [CARuntimeDumper registerNotifications];
    [[CADeskSimulatorManager shared] start];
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
// Every FBScene update path (updateSettings*, performUpdate*, UIApplicationSceneDeactivationManager) funnels here!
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

#pragma mark - CarKit Policy Hooks (Full CarBridge App Whitelisting & Waze Mod Full Touch UI Bypass)

%hook CRCarPlayAppDeclaration

+ (id)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents {
    CRCarPlayAppDeclaration *decl = %orig;
    if ([CAPrefs shared].enabled && bundleID.length && [[CAPrefs shared] isAppBridged:bundleID]) {
        if (!decl) {
            decl = [[%c(CRCarPlayAppDeclaration) alloc] init];
            [decl setBundleIdentifier:bundleID];
        }
        if ([CAPrefs shared].forcePhoneModeForNavApps && [decl respondsToSelector:@selector(setSupportsTemplates:)]) {
            [decl setSupportsTemplates:NO];
        }
    }
    return decl;
}

+ (id)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents bundlePath:(NSString *)path {
    CRCarPlayAppDeclaration *decl = %orig;
    if ([CAPrefs shared].enabled && bundleID.length && [[CAPrefs shared] isAppBridged:bundleID]) {
        if (!decl) {
            decl = [[%c(CRCarPlayAppDeclaration) alloc] init];
            [decl setBundleIdentifier:bundleID];
            if (path.length) [decl setBundlePath:path];
        }
        if ([CAPrefs shared].forcePhoneModeForNavApps && [decl respondsToSelector:@selector(setSupportsTemplates:)]) {
            [decl setSupportsTemplates:NO];
        }
    }
    return decl;
}

+ (id)declarationForAppProxy:(LSApplicationProxy *)proxy {
    CRCarPlayAppDeclaration *decl = %orig;
    NSString *bid = [proxy respondsToSelector:@selector(applicationIdentifier)] ? [proxy applicationIdentifier] : nil;
    if ([CAPrefs shared].enabled && bid.length && [[CAPrefs shared] isAppBridged:bid]) {
        if (!decl) {
            decl = [[%c(CRCarPlayAppDeclaration) alloc] init];
            [decl setBundleIdentifier:bid];
        }
        if ([CAPrefs shared].forcePhoneModeForNavApps && [decl respondsToSelector:@selector(setSupportsTemplates:)]) {
            [decl setSupportsTemplates:NO];
        }
    }
    return decl;
}

%end

static CRCarPlayAppPolicy *CAApplyBridgedCarPlayPolicy(CRCarPlayAppPolicy *policy, CRCarPlayAppDeclaration *decl) {
    if (![CAPrefs shared].enabled || !decl) return policy;
    NSString *bid = [decl respondsToSelector:@selector(bundleIdentifier)] ? decl.bundleIdentifier : nil;
    if (!bid.length || ![[CAPrefs shared] isAppBridged:bid]) return policy;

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
    return CAApplyBridgedCarPlayPolicy(%orig, decl);
}

- (CRCarPlayAppPolicy *)effectivePolicyForAppDeclaration:(CRCarPlayAppDeclaration *)decl
                         inVehicleWithCertificateSerial:(id)serial {
    return CAApplyBridgedCarPlayPolicy(%orig, decl);
}

%end

#pragma mark - DashBoard.framework Hooks (Home Icons, CarPlay Dock Split Button, & Workspace)

%hook DBApplicationInfo

- (BOOL)isValid {
    if ([CAPrefs shared].enabled && [[CAPrefs shared] isAppBridged:[self bundleIdentifier]]) {
        return YES;
    }
    return %orig;
}

- (BOOL)isHidden {
    if ([CAPrefs shared].enabled && [[CAPrefs shared] isAppBridged:[self bundleIdentifier]]) {
        return NO;
    }
    return %orig;
}

- (BOOL)presentsFullScreen {
    if ([CAPrefs shared].enabled && [[CAPrefs shared] isAppBridged:[self bundleIdentifier]]) {
        return NO;
    }
    return %orig;
}

%end

%hook DBIconModel

- (NSArray<NSString *> *)hiddenBundleIdentifiers {
    NSArray<NSString *> *orig = %orig;
    if (![CAPrefs shared].enabled || !orig.count) return orig;
    NSMutableArray<NSString *> *filtered = [NSMutableArray arrayWithCapacity:orig.count];
    for (NSString *bid in orig) {
        if (![[CAPrefs shared] isAppBridged:bid]) {
            [filtered addObject:bid];
        }
    }
    return filtered;
}

- (BOOL)isIconVisible:(id)icon {
    if ([CAPrefs shared].enabled && icon) {
        NSString *bid = nil;
        if ([icon respondsToSelector:@selector(applicationBundleID)]) {
            bid = [icon performSelector:@selector(applicationBundleID)];
        } else if ([icon respondsToSelector:@selector(leafIdentifier)]) {
            bid = [icon performSelector:@selector(leafIdentifier)];
        }
        if ([bid isKindOfClass:[NSString class]] && [[CAPrefs shared] isAppBridged:bid]) {
            return YES;
        }
    }
    return %orig;
}

%end

%hook DBRootStatusBarViewController

- (void)viewDidLoad {
    %orig;
    [[CACarPlayManager shared] attachDockSplitButtonToStatusBarVC:self];
}

- (void)viewDidLayoutSubviews {
    %orig;
    [[CACarPlayManager shared] attachDockSplitButtonToStatusBarVC:self];
    [[CACarPlayManager shared] layoutDockSplitButtonInStatusBarVC:self];
}

%end

%hook DBDashboardRootViewController

- (void)viewDidLayoutSubviews {
    %orig;
    if ([CACarPlayManager shared].activeDashboard) {
        [[CACarPlayManager shared] layoutCarWorkspaceForDashboard:[CACarPlayManager shared].activeDashboard];
    }
}

%end

%hook DBDashboard

- (void)handleConnect {
    %orig;
    [[CACarPlayManager shared] attachToDashboard:self];
}

- (void)_handleCarPlayUIReady {
    %orig;
    [[CACarPlayManager shared] attachToDashboard:self];
}

- (BOOL)preflightRequiredForApplicationInfo:(DBApplicationInfo *)appInfo {
    if ([CAPrefs shared].enabled && appInfo && [[CAPrefs shared] isAppBridged:[appInfo bundleIdentifier]]) {
        return NO;
    }
    return %orig;
}

- (void)_launchAppWithInfo:(DBApplicationInfo *)appInfo forURL:(NSURL *)url {
    NSString *bid = appInfo ? [appInfo bundleIdentifier] : nil;
    if ([CAPrefs shared].enabled && bid.length && [[CAPrefs shared] isAppBridged:bid]) {
        CALogInfo(@"CARPLAY", @"Intercepted bridged icon launch on CarPlay: %@ (url=%@)", bid, url);
        [[CACarPlayManager shared] openBridgedAppOnCarPlay:bid dashboard:self];
        return;
    }
    %orig;
}

- (void)_homeTapped:(id)sender {
    if ([CACarPlayManager shared].isOverlayVisible) {
        [[CACarPlayManager shared] hideCarOverlayToNativeHome];
    }
    %orig;
}

- (void)_handleHomeEvent:(id)event {
    if ([CACarPlayManager shared].isOverlayVisible) {
        [[CACarPlayManager shared] hideCarOverlayToNativeHome];
    }
    %orig;
}

- (BOOL)handleACHomeUp:(NSUInteger)arg1 {
    if ([CACarPlayManager shared].isOverlayVisible) {
        [[CACarPlayManager shared] hideCarOverlayToNativeHome];
    }
    return %orig;
}

- (void)lockOutController:(id)ctrl
 didChangeFromLockoutMode:(NSInteger)fromMode
            toLockOutMode:(NSInteger)toMode
                 animated:(BOOL)anim
               takeScreen:(BOOL)take {
    if ([CAPrefs shared].enabled && [CAPrefs shared].keepAliveWhenLocked && toMode != 0) {
        CALogInfo(@"CARPLAY", @"Bypassing CarPlay lockout mode %ld -> 0", (long)toMode);
        %orig(ctrl, fromMode, 0, NO, NO);
        return;
    }
    %orig;
}

- (void)_screenDidBecomeUnavailable:(id)arg1 {
    [[CACarPlayManager shared] detachFromDashboard:self];
    %orig;
}

- (void)invalidate {
    [[CACarPlayManager shared] detachFromDashboard:self];
    %orig;
}

%end

%ctor {
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/CarKit.framework/CarKit", RTLD_NOW);
        dlopen("/System/Library/PrivateFrameworks/CarPlayServices.framework/CarPlayServices", RTLD_NOW);
        dlopen("/System/Library/PrivateFrameworks/DashBoard.framework/DashBoard", RTLD_NOW);

        [CAPrefs shared];
        CALogInstallCrashAndMemoryMonitors(@"SpringBoard");
        [[CAIPCBridge shared] start];
        [CARuntimeDumper registerNotifications];
        CALogInfo(@"BOOT", @"CarAirSB v1.1.4 initialized hooks for SpringBoard + CarKit + DashBoard + Waze IPC.");
        %init;
    }
}
