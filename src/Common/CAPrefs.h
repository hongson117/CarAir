#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

extern NSString * const kCAPrefsChangedNotification;

@interface CAPrefs : NSObject

@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL deskSimulatorEnabled;
@property (nonatomic, readonly) BOOL showFloatingDeskButton;
@property (nonatomic, readonly) BOOL audioMixEnabled;
@property (nonatomic, readonly) BOOL keepAliveWhenLocked;
@property (nonatomic, readonly) BOOL wirelessAutoResume;
@property (nonatomic, readonly) BOOL forcePhoneModeForNavApps;
@property (nonatomic, readonly) BOOL showDiagnosticHUD;
@property (nonatomic, readonly) BOOL verboseLogging;

// GitHub Open-Source Referenced Enhancements (carplay-cast, SplitCarPlay, CarTube)
@property (nonatomic, readonly) BOOL onCarKeyboardEnabled;
@property (nonatomic, readonly) BOOL restoreLastLayout;
@property (nonatomic, readonly) BOOL autoOpenSplitOnConnect;
@property (nonatomic, readonly) BOOL autoDimPhoneOnCarPlay;
@property (nonatomic, readonly) BOOL carPlayFiveColumnGrid;

// Navigation Map & Floating Speed Bubble (Supports Waze, Google Maps, Apple Maps, Vietmap, etc.)
@property (nonatomic, copy, readonly) NSString *preferredMapBundleID;
@property (nonatomic, readonly) NSInteger bubbleDisplayMode; // 0 = Off, 1 = Auto (1-pane show, 2-pane hide), 2 = Always
@property (nonatomic, readonly) BOOL wazeBubbleEnabled;
@property (nonatomic, readonly) NSInteger wazeBubbleStyle; // 0 = Horizontal, 1 = Vertical (Dock)
@property (nonatomic, readonly) CGFloat wazeBubbleScale;   // 0.85, 1.0, 1.15
@property (nonatomic, readonly) BOOL wazeKeepAliveBackground;
@property (nonatomic, readonly) CGFloat wazeBubbleNormX;   // -1 if default
@property (nonatomic, readonly) CGFloat wazeBubbleNormY;   // -1 if default

@property (nonatomic, readonly) CGFloat splitRatio;
@property (nonatomic, readonly) CGFloat contentScale;
@property (nonatomic, copy, readonly) NSString *leftBundleID;
@property (nonatomic, copy, readonly) NSString *rightBundleID;
@property (nonatomic, readonly) NSInteger lastWorkspaceMode; // 1 = Single-App, 2 = Split-Screen
@property (nonatomic, copy, readonly) NSString *lastSingleBundleID;
@property (nonatomic, copy, readonly) NSString *preferredCinemaBundleID;
@property (nonatomic, readonly) BOOL autoCinemaFullscreenSingleApp;
@property (nonatomic, readonly) BOOL youtubeIpadLayoutOnSingleScreen;
@property (nonatomic, readonly) NSInteger defaultCinemaZoomMode; // 0 = Fit 100%, 1 = Fill 115%, 2 = Ultra 128%, 3 = Portrait
@property (nonatomic, copy, readonly) NSArray<NSString *> *bridgedBundleIDs;
@property (nonatomic, readonly) BOOL prefsFileReadableOnDisk;

+ (instancetype)shared;
+ (NSString *)prefsPath;
+ (BOOL)isNavigationBundleID:(NSString *)bundleID;
+ (BOOL)isMediaOrCinemaCandidateBundleID:(NSString *)bundleID;
- (void)reload;
- (BOOL)isAppBridged:(NSString *)bundleID;
- (void)setApp:(NSString *)bundleID bridged:(BOOL)bridged;
- (void)selectPreferredMapBundleID:(NSString *)mapBundleID;
- (void)selectPreferredCinemaBundleID:(NSString *)cinemaBundleID;
- (void)saveLastActiveSplitLeft:(NSString *)leftBid right:(NSString *)rightBid;
- (void)saveLastWorkspaceMode:(NSInteger)mode singleBundleID:(NSString *)singleBid;
- (BOOL)shouldShowBubbleForOverlayVisible:(BOOL)overlayVisible
                            workspaceMode:(NSInteger)mode
                           singleBundleID:(NSString *)singleBid;
- (void)saveBubbleNormalizedPositionX:(CGFloat)nx y:(CGFloat)ny;
- (void)updateValue:(id)value forKey:(NSString *)key;
- (void)applyRemoteSyncEnabled:(BOOL)enabled audioMix:(BOOL)audioMix forcePhone:(BOOL)forcePhone verbose:(BOOL)verbose;

@end
