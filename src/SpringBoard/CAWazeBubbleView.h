#pragma once
#import <UIKit/UIKit.h>
#import "CAIPCBridge.h"

@interface CAWazeBubbleView : UIView

@property (nonatomic, copy) void (^onSingleTap)(void);
@property (nonatomic, assign) BOOL dockOnRightEdge;
@property (nonatomic, assign) BOOL suppressedByWorkspaceMode;
@property (nonatomic, weak) UIWindow *hostTightWindow;
@property (nonatomic, assign) CGSize externalScreenSize;
@property (nonatomic, assign) CGRect externalVisibleRect;

- (CGSize)preferredUnscaledSize;
- (void)applyTelemetry:(CAWazeTelemetryState *)state;
- (void)refreshAppearanceAndPositionInSuperviewAnimated:(BOOL)animated;

@end
