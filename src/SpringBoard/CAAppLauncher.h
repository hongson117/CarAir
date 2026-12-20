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

// Returns sorted list of launchable user & visible system apps
- (NSArray<CAAppEntry *> *)allAvailableApps;
- (NSArray<CAAppEntry *> *)bridgedAppEntries;
- (NSString *)displayNameForBundleID:(NSString *)bundleID;
- (UIImage *)iconForBundleID:(NSString *)bundleID;

// Finds or launches the app's canonical phone UIWindowScene FBScene (ignoring CarPlay template scenes)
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

@end
