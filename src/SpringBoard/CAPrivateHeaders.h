#pragma once
#import <UIKit/UIKit.h>

// Verified Objective-C runtime declarations from iPhone 8 Plus iOS 16.7.12 (Build 20H364)

struct SBIconImageInfo {
    CGSize size;
    CGFloat scale;
    CGFloat continuousCornerRadius;
};

@interface AVExternalDevice : NSObject
+ (instancetype)currentCarPlayExternalDevice;
- (NSArray<NSString *> *)screenIDs;
@end

@interface CADisplay : NSObject
+ (NSArray<CADisplay *> *)displays;
+ (CADisplay *)mainDisplay;
@property (nonatomic, readonly) NSString *uniqueId;
@property (nonatomic, readonly) NSString *name;
@property (nonatomic, readonly) unsigned int displayId;
@property (nonatomic, readonly) CGRect bounds;
@end

@interface UIImage (CAPrivate)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier format:(int)format scale:(CGFloat)scale;
@end

@interface LSApplicationProxy : NSObject
+ (instancetype)applicationProxyForIdentifier:(NSString *)identifier;
@property (nonatomic, readonly) NSString *applicationIdentifier;
@property (nonatomic, readonly) NSString *applicationType;
@property (nonatomic, readonly) NSArray<NSString *> *appTags;
@property (nonatomic, readonly) BOOL isLaunchProhibited;
@property (nonatomic, readonly) BOOL isPlaceholder;
@property (nonatomic, readonly) BOOL isRestricted;
@property (nonatomic, readonly) BOOL isInstalled;
@property (nonatomic, readonly) NSURL *bundleURL;
@property (nonatomic, readonly) NSString *bundleExecutable;
- (NSString *)localizedNameForContext:(NSString *)context;
- (NSString *)localizedName;
@end

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
- (NSArray<LSApplicationProxy *> *)allInstalledApplications;
- (BOOL)openApplicationWithBundleID:(NSString *)bundleID;
@end

@interface FBSDisplayIdentity : NSObject <NSCopying>
- (BOOL)isCarDisplay;
- (BOOL)isMainDisplay;
@end

@interface FBSDisplayConfiguration : NSObject <NSCopying>
@property (nonatomic, readonly) FBSDisplayIdentity *identity;
@property (nonatomic, readonly) CGRect bounds;
@property (nonatomic, readonly) CGFloat pointScale;
- (instancetype)initWithCADisplay:(CADisplay *)caDisplay isMainDisplay:(BOOL)isMain;
- (CADisplay *)CADisplay;
- (NSString *)hardwareIdentifier;
@end

@interface FBDisplayManager : NSObject
+ (instancetype)sharedInstance;
- (FBSDisplayConfiguration *)mainConfiguration;
- (FBSDisplayIdentity *)mainIdentity;
- (NSSet<FBSDisplayIdentity *> *)connectedIdentities;
- (FBSDisplayConfiguration *)configurationForIdentity:(FBSDisplayIdentity *)identity;
@end

@interface UIRootSceneWindow : UIWindow
- (instancetype)initWithDisplayConfiguration:(FBSDisplayConfiguration *)displayConfiguration;
@end

@interface FBSceneSnapshot : NSObject
- (BOOL)capture;
- (CGImageRef)CGImage;
@end

@interface FBProcess : NSObject
@property (nonatomic, readonly) int pid;
@property (nonatomic, copy, readonly) NSString *bundleIdentifier;
- (BOOL)isRunning;
@end

@interface FBProcessManager : NSObject
+ (instancetype)sharedInstance;
- (NSArray<FBProcess *> *)processesForBundleIdentifier:(NSString *)bundleID;
@end

@interface RBSProcessIdentity : NSObject
+ (instancetype)identityForEmbeddedApplicationIdentifier:(NSString *)bundleID;
- (id)fbs_sceneClientIdentity;
@end

@interface RBSLaunchContext : NSObject
+ (instancetype)contextWithIdentity:(RBSProcessIdentity *)identity;
@property (nonatomic, copy) NSString *explanation;
@end

@class FBSSceneParameters;

@interface FBProcessExecutionContext : NSObject
- (instancetype)initWithIdentity:(RBSProcessIdentity *)identity;
- (void)setIdentity:(RBSProcessIdentity *)identity;
@end

@interface FBMutableProcessExecutionContext : FBProcessExecutionContext
@end

@interface FBTransaction : NSObject
- (void)begin;
- (BOOL)isComplete;
- (BOOL)isFailed;
@end

@interface FBApplicationUpdateScenesTransaction : FBTransaction
- (instancetype)initWithProcessIdentity:(RBSProcessIdentity *)identity
               executionContextProvider:(FBProcessExecutionContext * (^)(void))provider;
- (instancetype)initWithApplicationBundleID:(NSString *)bundleID
                   executionContextProvider:(FBProcessExecutionContext * (^)(void))provider;
- (void)updateSceneWithIdentifier:(NSString *)identifier
                       parameters:(FBSSceneParameters *)parameters
                transitionContext:(id)transitionContext;
- (void)setWaitsForSceneCommits:(BOOL)waits;
@end

@interface FBSSceneIdentity : NSObject <NSCopying>
+ (instancetype)identityForIdentifier:(NSString *)identifier;
+ (instancetype)identityForIdentifier:(NSString *)identifier workspaceIdentifier:(NSString *)workspaceID;
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, copy, readonly) NSString *workspaceIdentifier;
@end

@interface FBSSceneClientIdentity : NSObject <NSCopying>
+ (instancetype)identityForBundleID:(NSString *)bundleID;
+ (instancetype)identityForProcessIdentity:(RBSProcessIdentity *)processIdentity;
- (NSString *)bundleIdentifier;
@end

@interface FBSSceneSpecification : NSObject
+ (instancetype)specification;
@end

@interface UIApplicationSceneSpecification : FBSSceneSpecification
@end

@interface FBSSceneDefinition : NSObject <NSCopying, NSMutableCopying>
+ (instancetype)definition;
@property (nonatomic, copy) FBSSceneIdentity *identity;
@property (nonatomic, copy) FBSSceneClientIdentity *clientIdentity;
@property (nonatomic, copy) FBSSceneSpecification *specification;
@end

@interface FBSMutableSceneDefinition : FBSSceneDefinition
@end

@interface FBSSceneSettings : NSObject <NSCopying, NSMutableCopying>
@property (nonatomic, readonly) CGRect frame;
@property (nonatomic, readonly) UIInterfaceOrientation interfaceOrientation;
@property (nonatomic, readonly, getter=isForeground) BOOL foreground;
@property (nonatomic, readonly) FBSDisplayConfiguration *displayConfiguration;
@end

@interface FBSMutableSceneSettings : FBSSceneSettings
- (void)setFrame:(CGRect)frame;
- (void)setInterfaceOrientation:(UIInterfaceOrientation)orientation;
- (void)setForeground:(BOOL)foreground;
- (void)setBackgrounded:(BOOL)backgrounded;
- (void)setOccluded:(BOOL)occluded;
- (void)setDisplayConfiguration:(FBSDisplayConfiguration *)config;
- (void)setLevel:(CGFloat)level;
- (void)bls_setBlanked:(BOOL)blanked;
- (void)bls_setLiveUpdating:(BOOL)live;
- (void)bls_setUnrestrictedFramerateUpdates:(BOOL)unrestricted;
@end

@interface UIMutableApplicationSceneSettings : FBSMutableSceneSettings
- (void)setDeactivationReasons:(NSUInteger)reasons;
- (void)setUnderLock:(BOOL)underLock;
- (void)setStatusBarDisabled:(BOOL)disabled;
- (void)setDeviceOrientationEventsEnabled:(BOOL)enabled;
- (void)setEnhancedWindowingEnabled:(BOOL)enabled;
- (void)setScreenBoundsIgnoresSceneOrientation:(BOOL)ignores;
- (void)setSafeAreaInsetsPortrait:(UIEdgeInsets)insets;
- (void)setSafeAreaInsetsLandscapeLeft:(UIEdgeInsets)insets;
- (void)setSafeAreaInsetsLandscapeRight:(UIEdgeInsets)insets;
- (void)setSafeAreaInsetsPortraitUpsideDown:(UIEdgeInsets)insets;
- (void)setUserInterfaceStyle:(UIUserInterfaceStyle)style;
- (void)setInLiveResize:(BOOL)inResize;
@end

@interface FBSSceneParameters : NSObject <NSCopying, NSMutableCopying>
+ (instancetype)parametersForSpecification:(FBSSceneSpecification *)spec;
@property (nonatomic, copy) FBSSceneSettings *settings;
@end

@interface FBSMutableSceneParameters : FBSSceneParameters
- (void)setDisplay:(FBSDisplayConfiguration *)config;
- (void)updateSettingsWithBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block;
@end

@interface UIMutableScenePresentationContext : NSObject
- (void)setAppearanceStyle:(NSUInteger)style;
- (void)setClippingDisabled:(BOOL)disabled;
- (void)setBackgroundColorWhileHosting:(UIColor *)color;
- (void)setBackgroundColorWhileNotHosting:(UIColor *)color;
@end

@protocol UIScenePresenter <NSObject>
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, readonly) UIView *presentationView;
@property (nonatomic, readonly, getter=isActive) BOOL active;
@property (nonatomic, readonly, getter=isInvalidated) BOOL invalidated;
- (void)activate;
- (void)deactivate;
- (void)invalidate;
- (void)modifyPresentationContext:(void (^)(UIMutableScenePresentationContext *ctx))block;
- (FBSceneSnapshot *)newSnapshot;
- (UIView *)newSnapshotPresentationView;
@end

@interface UIScenePresentationManager : NSObject
- (id<UIScenePresenter>)createPresenterWithIdentifier:(NSString *)identifier;
- (id<UIScenePresenter>)createPresenterWithIdentifier:(NSString *)identifier priority:(NSInteger)priority;
@end

@class FBScene;

@protocol FBSceneCreating <NSObject>
- (void)setIdentifier:(NSString *)identifier;
- (void)setClientIdentity:(FBSSceneClientIdentity *)clientIdentity;
- (void)setSpecification:(FBSSceneSpecification *)specification;
@end

@interface FBSceneWorkspace : NSObject
+ (instancetype)workspaceWithIdentifier:(NSString *)identifier;
- (instancetype)initWithIdentifier:(NSString *)identifier;
- (NSString *)identifier;
- (NSArray<FBScene *> *)allScenes;
- (FBScene *)sceneWithIdentifier:(NSString *)identifier;
- (FBScene *)createScene:(void (^)(id<FBSceneCreating> maker))block;
- (FBScene *)createSceneWithDefinition:(FBSSceneDefinition *)definition;
@end

@interface FBSceneLayerManager : NSObject
@property (nonatomic, readonly) NSOrderedSet *layers;
@end

@interface FBScene : NSObject
@property (nonatomic, copy, readonly) NSString *identifier;
@property (nonatomic, copy, readonly) NSString *workspaceIdentifier;
@property (nonatomic, readonly) FBSSceneDefinition *definition;
@property (nonatomic, readonly) FBSSceneSpecification *specification;
@property (nonatomic, readonly) FBSSceneSettings *settings;
@property (nonatomic, readonly) FBProcess *clientProcess;
@property (nonatomic, readonly) FBSceneLayerManager *layerManager;
@property (nonatomic, readonly, getter=isValid) BOOL valid;
@property (nonatomic, readonly, getter=isActive) BOOL active;
@property (nonatomic, readonly) NSInteger contentState;
- (UIScenePresentationManager *)uiPresentationManager;
- (FBSceneSnapshot *)createSnapshot;
- (void)configureParameters:(void (^)(FBSMutableSceneParameters *params))block;
- (void)updateSettingsWithBlock:(void (^)(UIMutableApplicationSceneSettings *settings))block;
- (void)activateWithTransitionContext:(id)ctx;
- (void)deactivateWithTransitionContext:(id)ctx;
- (void)invalidate;
- (void)addObserver:(id)observer;
- (void)removeObserver:(id)observer;
@end

@interface SBIconListGridLayoutConfiguration : NSObject
- (NSUInteger)numberOfPortraitColumns;
- (NSUInteger)numberOfPortraitRows;
- (void)setNumberOfPortraitColumns:(NSUInteger)cols;
- (void)setNumberOfPortraitRows:(NSUInteger)rows;
@end

@interface SBIconView : UIView
- (id)icon;
- (void)setIcon:(id)icon;
@end

@interface FBSceneManager : NSObject
+ (instancetype)sharedInstance;
- (FBScene *)sceneWithIdentifier:(NSString *)identifier;
- (NSSet<FBScene *> *)scenesPassingTest:(BOOL (^)(FBScene *scene))test;
- (void)enumerateScenesWithBlock:(void (^)(FBScene *scene, BOOL *stop))block;
- (FBScene *)createSceneWithDefinition:(FBSSceneDefinition *)definition initialParameters:(FBSSceneParameters *)params;
- (void)destroyScene:(NSString *)identifier withTransitionContext:(id)ctx;
@end

@interface FBSystemService : NSObject
+ (instancetype)sharedInstance;
- (void)openApplication:(NSString *)bundleID
            withOptions:(NSDictionary *)options
             originator:(id)originator
              requestID:(id)reqID
             completion:(void (^)(NSError *error))completion;
- (void)terminateApplication:(NSString *)bundleID
                   forReason:(NSInteger)reason
                   andReport:(BOOL)report
             withDescription:(NSString *)desc
                  completion:(void (^)(void))completion;
@end

@interface SBApplicationInfo : NSObject
@property (nonatomic, copy, readonly) NSString *displayName;
- (NSString *)bundleIdentifier;
- (BOOL)supportsMultiwindow;
@end

@interface SBApplication : NSObject
@property (nonatomic, copy, readonly) NSString *bundleIdentifier;
@property (nonatomic, readonly) SBApplicationInfo *info;
- (NSString *)displayName;
@end

@interface SBApplicationController : NSObject
+ (instancetype)sharedInstance;
- (SBApplication *)applicationWithBundleIdentifier:(NSString *)bundleID;
- (NSArray<SBApplication *> *)allApplications;
@end

@interface SBSceneManagerCoordinator : NSObject
+ (instancetype)sharedInstance;
+ (id)mainDisplaySceneManager;
- (void)sceneManager:(id)manager interceptUpdateForScene:(FBScene *)scene withNewSettings:(UIMutableApplicationSceneSettings *)newSettings;
@end

@interface SBApplicationSceneHandle : NSObject
- (NSString *)sceneIdentifier;
- (SBApplication *)application;
- (FBScene *)sceneIfExists;
- (FBScene *)scene;
@end

@interface SBMainDisplaySceneManager : NSObject
- (NSSet<SBApplicationSceneHandle *> *)externalApplicationSceneHandles;
- (id)acquireIgnoreSuspendedUnderLockAssertionForSceneIdentifier:(NSString *)sceneID reason:(NSString *)reason;
- (BOOL)suspendedUnderLockManager:(id)mgr shouldPreventUnderLockForScene:(FBScene *)scene;
- (BOOL)suspendedUnderLockManager:(id)mgr shouldPreventSuspendUnderLockForScene:(FBScene *)scene;
@end

@interface SBSApplicationCarPlayService : NSObject
- (void)fetchIconStateForVehicleId:(NSString *)vehicleID withCompletion:(void (^)(id state, NSError *error))completion;
@end

@interface SBBacklightController : NSObject
+ (instancetype)sharedInstance;
- (BOOL)screenIsOn;
- (BOOL)screenIsDim;
- (void)turnOnScreenFullyWithBacklightSource:(NSInteger)source;
@end

@interface SBLockScreenManager : NSObject
+ (instancetype)sharedInstance;
- (BOOL)isUILocked;
- (BOOL)unlockUIFromSource:(int)source withOptions:(id)options;
@end

// CarKit & DashBoard (Build 20H364 verified)
@interface CRCarPlayAppDeclaration : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *bundlePath;
@property (nonatomic, assign) BOOL systemApp;
@property (nonatomic, assign) BOOL supportsTemplates;
+ (instancetype)declarationForBundleIdentifier:(NSString *)bundleID entitlements:(id)ents infoPlist:(id)info;
+ (instancetype)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents;
+ (instancetype)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents bundlePath:(NSString *)path;
+ (instancetype)declarationForAppProxy:(id)proxy;
@end

@interface CRCarPlayAppPolicy : NSObject
@property (nonatomic, assign, getter=isCarPlaySupported) BOOL carPlaySupported;
@property (nonatomic, assign) BOOL canDisplayOnCarScreen;
@property (nonatomic, assign) BOOL launchUsingSiri;
@property (nonatomic, assign) BOOL launchNotificationsUsingSiri;
@property (nonatomic, assign) BOOL launchUsingMusicUIService;
@property (nonatomic, assign) BOOL badgesAppIcon;
@property (nonatomic, assign) BOOL showsNotifications;
@property (nonatomic, assign) BOOL handlesCarIntents;
@property (nonatomic, assign) BOOL launchUsingTemplateUI;
@property (nonatomic, assign) NSUInteger applicationCategory;
@end

@interface CRCarPlayAppPolicyEvaluator : NSObject
- (CRCarPlayAppPolicy *)effectivePolicyForAppDeclaration:(CRCarPlayAppDeclaration *)decl;
- (CRCarPlayAppPolicy *)effectivePolicyForAppDeclaration:(CRCarPlayAppDeclaration *)decl inVehicleWithCertificateSerial:(id)serial;
@end

@interface DBApplicationInfo : NSObject
- (NSString *)bundleIdentifier;
- (NSString *)displayName;
- (CRCarPlayAppDeclaration *)carPlayDeclaration;
- (BOOL)isValid;
- (BOOL)isHidden;
- (BOOL)presentsFullScreen;
- (BOOL)presentsUnderStatusBar;
@end

@interface DBIconModel : NSObject
- (BOOL)isIconVisible:(id)icon;
- (NSArray<NSString *> *)hiddenBundleIdentifiers;
- (void)loadAllIcons;
@end

@interface DashBoard : UIApplication
- (id)_newApplicationLibrary;
@end

@interface DBLeafIconDataSource : NSObject
- (NSString *)identifier;
- (UIImage *)icon:(id)icon imageWithInfo:(struct SBIconImageInfo)info;
@end

@interface SBHIconManager : NSObject
- (void)iconTapped:(id)iconView;
@end

@interface DBFocusController : NSObject
- (void)takeWithPriority:(double)priority
                  reason:(NSString *)reason
               forWindow:(UIWindow *)window
        bundleIdentifier:(NSString *)bundleID
                     pid:(int)pid
                   scene:(id)scene
                 heading:(NSUInteger)heading
            focusedFrame:(CGRect)frame;
@end

@interface DBEnvironmentConfiguration : NSObject
- (UIScreen *)screen;
- (FBSDisplayConfiguration *)displayConfiguration;
- (FBSDisplayIdentity *)displayIdentity;
- (CGRect)currentViewAreaFrame;
- (CGRect)currentSafeViewAreaFrame;
- (UIEdgeInsets)currentViewAreaSafeAreaInsets;
- (NSUInteger)currentStatusBarEdge;
- (NSUInteger)interactionAffordances;
- (BOOL)isConnectedWirelessly;
- (BOOL)isRightHandDrive;
- (NSString *)vehicleID;
- (CRCarPlayAppPolicy *)policyForApplicationInfo:(id)appInfo;
@end

@interface DBAppDockViewController : UIViewController
- (UIStackView *)dockItemStackView;
@end

@interface DBRootStatusBarViewController : UIViewController
- (UIView *)homeButton;
- (DBAppDockViewController *)appDockViewController;
- (id)environment;
@end

@interface DBDashboardRootViewController : UIViewController
- (UIView *)contentView;
- (UIView *)baseContainerView;
- (DBAppDockViewController *)appDockViewController;
@end

@interface DBDashboard : NSObject
- (instancetype)initWithWindowScene:(UIWindowScene *)windowScene environmentConfiguration:(DBEnvironmentConfiguration *)env;
- (UIScreen *)screen;
- (UIWindowScene *)windowScene;
- (UIWindow *)mainWindow;
- (FBSDisplayConfiguration *)displayConfiguration;
- (FBSDisplayIdentity *)displayIdentity;
- (DBEnvironmentConfiguration *)environmentConfiguration;
- (DBDashboardRootViewController *)rootViewController;
- (DBRootStatusBarViewController *)statusBarViewController;
- (UIEdgeInsets)statusBarInsets;
- (BOOL)isScreenAvailable;
- (void)_createBackgroundSceneForTemplateAppBundleID:(NSString *)bundleID;
- (void)_screenDidBecomeAvailable:(id)arg1;
- (void)_screenDidBecomeUnavailable:(id)arg1;
- (void)_updateWindowFrames;
- (void)_launchAppWithInfo:(id)appOrLaunchInfo forURL:(NSURL *)url;
- (void)_homeTapped:(id)sender;
- (void)_handleHomeEvent:(id)event;
- (void)_handleReturnToHomeScreenEvent:(id)event;
- (void)invalidate;
@end
