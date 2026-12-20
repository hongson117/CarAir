#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

extern NSString * const kCAPrefsChangedNotification;
extern NSString * const kCADeskToggleNotification;
extern NSString * const kCARuntimeDumpNotification;

@interface CAPrefs : NSObject

@property (nonatomic, readonly) BOOL enabled;
@property (nonatomic, readonly) BOOL deskSimulatorEnabled;
@property (nonatomic, readonly) BOOL audioMixEnabled;
@property (nonatomic, readonly) BOOL keepAliveWhenLocked;
@property (nonatomic, readonly) BOOL showDiagnosticHUD;
@property (nonatomic, readonly) CGFloat splitRatio;
@property (nonatomic, copy, readonly) NSString *leftBundleID;
@property (nonatomic, copy, readonly) NSString *rightBundleID;
@property (nonatomic, copy, readonly) NSArray<NSString *> *bridgedBundleIDs;

+ (instancetype)shared;
+ (NSString *)prefsPath;
- (void)reload;
- (BOOL)isAppBridged:(NSString *)bundleID;
- (void)updateValue:(id)value forKey:(NSString *)key;

@end
