#pragma once
#import <UIKit/UIKit.h>
#import "CAIPCBridge.h"

@interface CAWazeBubbleView : UIView

@property (nonatomic, copy) void (^onSingleTap)(void);
@property (nonatomic, assign) BOOL dockOnRightEdge;

- (void)applyTelemetry:(CAWazeTelemetryState *)state;
- (void)refreshAppearanceAndPositionInSuperviewAnimated:(BOOL)animated;

@end
