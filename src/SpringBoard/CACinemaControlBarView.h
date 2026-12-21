#pragma once
#import <UIKit/UIKit.h>
#import "CAIPCBridge.h"

@interface CACinemaControlBarView : UIView

@property (nonatomic, copy) void (^onTogglePlayPause)(void);
@property (nonatomic, copy) void (^onSkipSeconds)(NSInteger deltaSeconds);
@property (nonatomic, copy) void (^onSeekToSeconds)(double targetSeconds);
@property (nonatomic, copy) void (^onPreviousTrack)(void);
@property (nonatomic, copy) void (^onNextTrack)(void);
@property (nonatomic, copy) void (^onCycleZoomMode)(void);
@property (nonatomic, copy) void (^onSelectCinemaApp)(NSString *bundleID);
@property (nonatomic, copy) void (^onOpenSplitScreen)(void);
@property (nonatomic, copy) void (^onExitCinemaFullscreen)(void);
@property (nonatomic, copy) void (^onGoCarPlayHome)(void);

@property (nonatomic, assign, readonly, getter=isHudExpanded) BOOL hudExpanded;

- (void)updateActiveBundleID:(NSString *)bundleID zoomMode:(NSInteger)zoomMode;
- (void)applyMediaTelemetry:(CAMediaTelemetryState *)state;
- (void)revealControlsAndResetAutoHideTimer;
- (void)collapseControlsToWakeHandleAnimated:(BOOL)animated;
- (void)layoutWithinWorkspaceBounds:(CGRect)bounds;

@end
