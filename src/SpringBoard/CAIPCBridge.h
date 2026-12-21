#pragma once
#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>

extern NSString * const kCAWazeTelemetryDidUpdateNotification;
extern NSString * const kCAMediaTelemetryDidUpdateNotification;

@interface CAMediaTelemetryState : NSObject <NSCopying>
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, assign) BOOL isPlaying;
@property (nonatomic, assign) double elapsedSec;
@property (nonatomic, assign) double durationSec;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) NSTimeInterval updatedAt;
@end

@interface CAWazeTelemetryState : NSObject <NSCopying>
@property (nonatomic, assign) NSInteger speedKmh;        // >= 0
@property (nonatomic, assign) NSInteger speedLimitKmh;   // 0 if unknown / no limit
@property (nonatomic, assign) BOOL isNavigating;
@property (nonatomic, copy) NSString *turnSymbol;        // e.g. "↑", "←", "→", "↶", "⟳"
@property (nonatomic, copy) NSString *turnRawType;       // e.g. "left", "right", "forward"
@property (nonatomic, assign) NSInteger turnDistanceM;   // -1 if none
@property (nonatomic, copy) NSString *streetName;        // current or next street
@property (nonatomic, copy) NSString *alertTitle;        // e.g. "Camera tốc độ", "Cảnh sát"
@property (nonatomic, copy) NSString *alertIconType;     // e.g. "camera", "police", "hazard"
@property (nonatomic, assign) NSInteger alertDistanceM;  // -1 if none
@property (nonatomic, copy) NSString *etaText;
@property (nonatomic, copy) NSString *sourceTag;         // "waze", "hlp", "gps", "demo"
@property (nonatomic, copy) NSString *mapBundleID;       // Active map owner ("com.waze.iphone", "com.google.Maps", etc.)
@property (nonatomic, assign) NSTimeInterval updatedAt;
@end

@interface CAIPCBridge : NSObject <CLLocationManagerDelegate>

@property (nonatomic, strong, readonly) CAWazeTelemetryState *latestTelemetry;
@property (nonatomic, strong, readonly) CAMediaTelemetryState *latestMediaTelemetry;

+ (instancetype)shared;
- (void)start;
- (void)syncActiveMapBundleID:(NSString *)mapBundleID;
- (void)setGPSFallbackActive:(BOOL)active;
- (void)sendKeyboardCommand:(NSString *)cmd toBundleID:(NSString *)bundleID;
- (void)sendMediaCommand:(NSString *)cmd toBundleID:(NSString *)bundleID;
- (void)ingestSimulatedSpeed:(NSInteger)speedKmh
                       limit:(NSInteger)limitKmh
                        turn:(NSString *)turn
                    distance:(NSInteger)distM
                      street:(NSString *)street
                       alert:(NSString *)alertTitle;

@end
