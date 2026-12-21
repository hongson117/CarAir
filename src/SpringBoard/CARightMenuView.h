#pragma once
#import <UIKit/UIKit.h>

@interface CARightMenuView : UIView

@property (nonatomic, copy) void (^onSelectSingleScreen)(void);
@property (nonatomic, copy) void (^onSelectSplitScreen)(void);
@property (nonatomic, copy) void (^onSwapSplitPanes)(void);
@property (nonatomic, copy) void (^onSelectFullScreen)(void);
@property (nonatomic, copy) void (^onOpenAppPicker)(void);
@property (nonatomic, copy) void (^onGoCarHome)(void);

- (void)updateWithOverlayVisible:(BOOL)overlayVisible
                   workspaceMode:(NSInteger)mode
                fullscreenActive:(BOOL)fullscreen;

@end
