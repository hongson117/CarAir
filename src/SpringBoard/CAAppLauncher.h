#pragma once
#import <UIKit/UIKit.h>
#import "CAPrivateHeaders.h"

@interface CAAppEntry : NSObject
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, strong) UIImage *icon;
@end

@interface CAAppLauncher : NSObject

+ (instancetype)shared;

// Returns sorted list of launchable user, TrollStore & visible system apps
- (NSArray<CAAppEntry *> *)allAvailableApps;
- (NSArray<CAAppEntry *> *)bridgedAppEntries;
- (BOOL)isAppInstalled:(NSString *)bundleID;
- (NSString *)displayNameForBundleID:(NSString *)bundleID;
- (UIImage *)iconForBundleID:(NSString *)bundleID;
- (UIImage *)carAirBrandIcon;

// Finds or launches the app's canonical phone UIWindowScene FBScene (ignoring CarPlay template scenes)
- (BOOL)isProcessRunningForBundleID:(NSString *)bundleID;
- (BOOL)isBundleIDFrontmostOnUnlockedPhone:(NSString *)bundleID;
- (BOOL)wasAppRecentlyClosedByUser:(NSString *)bundleID;
- (void)clearUserClosedFlagForBundleID:(NSString *)bundleID;
- (void)suspendBackgroundedApp:(NSString *)bundleID;
- (void)closeAppCompletely:(NSString *)bundleID;
- (void)closeAppOnCarPlayDetach:(NSString *)bundleID;
- (FBScene *)existingPhoneSceneForBundleID:(NSString *)bundleID;
- (void)acquirePhoneSceneForBundleID:(NSString *)bundleID
                          completion:(void (^)(FBScene *scene, NSError *error))completion;

// Tracks active CarAir scene overrides so SBSceneManagerCoordinator keeps them foreground/sized
- (void)registerHostedScene:(FBScene *)scene
                targetFrame:(CGRect)frame
                orientation:(UIInterfaceOrientation)orientation
       displayConfiguration:(FBSDisplayConfiguration *)displayConfig;
- (void)unregisterHostedScene:(FBScene *)scene restoreToMainScreen:(BOOL)restore;
- (BOOL)isSceneActivelyHosted:(FBScene *)scene;
- (void)applyHostedOverrideIfNeededForScene:(FBScene *)scene
                            mutableSettings:(UIMutableApplicationSceneSettings *)settings;

// Keeps Waze Mod alive & foregrounded in background while watching Full-Screen YouTube or on CarPlay Home
- (void)setBackgroundKeepAliveEnabled:(BOOL)keepAlive forBundleID:(NSString *)bundleID;

// 0%-GPU Headless Background GPS Provider for 1-Screen Floating Speed Bubble + Idle RAM Eviction for 2-Screen Smoothness
- (void)setHeadlessBubbleGPSActive:(BOOL)active forMapBundleID:(NSString *)bundleID;
- (void)bootstrapTelemetryOnlyNavAppForBubble:(NSString *)bundleID;
- (void)evictIdleBackgroundBridgedAppsExcluding:(NSSet<NSString *> *)keepBundleIDs;

@end
