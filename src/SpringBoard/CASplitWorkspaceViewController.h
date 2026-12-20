#pragma once
#import <UIKit/UIKit.h>
#import "CAPrivateHeaders.h"

typedef NS_ENUM(NSInteger, CAWorkspaceMode) {
    CAWorkspaceModeHomeGrid = 0,
    CAWorkspaceModeSingleApp = 1,
    CAWorkspaceModeSplitScreen = 2
};

@class CASplitWorkspaceViewController;

@protocol CASplitWorkspaceDelegate <NSObject>
@optional
- (void)splitWorkspaceDidUpdateState:(CASplitWorkspaceViewController *)workspace;
- (void)splitWorkspaceDidRequestMinimizeToCarHome:(CASplitWorkspaceViewController *)workspace;
@end

@interface CASplitWorkspaceViewController : UIViewController

@property (nonatomic, weak) id<CASplitWorkspaceDelegate> delegate;
@property (nonatomic, assign, readonly) CAWorkspaceMode mode;
@property (nonatomic, strong) FBSDisplayConfiguration *targetDisplayConfiguration;
@property (nonatomic, copy, readonly) NSString *activeSingleBundleID;
@property (nonatomic, copy, readonly) NSString *leftBundleID;
@property (nonatomic, copy, readonly) NSString *rightBundleID;
@property (nonatomic, assign, readonly) CGFloat splitRatio;

- (void)showHomeGrid;
- (void)openSingleApp:(NSString *)bundleID;
- (void)openSplitScreenWithLeft:(NSString *)leftBundleID right:(NSString *)rightBundleID;
- (void)focusOrSplitWithWazeApp;
- (void)toggleSplitScreen;
- (void)swapSplitPanes;
- (void)cycleSplitRatio;
- (void)applySplitRatio:(CGFloat)ratio animated:(BOOL)animated;
- (void)teardownAllHostedScenesAndRestore:(BOOL)restore;

@end
