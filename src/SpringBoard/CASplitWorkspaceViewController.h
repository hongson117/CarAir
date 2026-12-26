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

@class CACinemaControlBarView;

@interface CASplitWorkspaceViewController : UIViewController

@property (nonatomic, weak) id<CASplitWorkspaceDelegate> delegate;
@property (nonatomic, assign, readonly) CAWorkspaceMode mode;
@property (nonatomic, strong) FBSDisplayConfiguration *targetDisplayConfiguration;
@property (nonatomic, copy, readonly) NSString *activeSingleBundleID;
@property (nonatomic, copy, readonly) NSString *leftBundleID;
@property (nonatomic, copy, readonly) NSString *rightBundleID;
@property (nonatomic, assign, readonly) CGFloat splitRatio;
@property (nonatomic, assign, readonly, getter=isOnCarKeyboardVisible) BOOL onCarKeyboardVisible;
@property (nonatomic, assign, readonly, getter=isCinemaFullscreenActive) BOOL cinemaFullscreenActive;
@property (nonatomic, assign, readonly) NSInteger cinemaZoomMode;
@property (nonatomic, strong, readonly) CACinemaControlBarView *cinemaControlBar;

- (NSString *)preferredMapBundleID;
- (void)selectAndApplyPreferredMapBundleID:(NSString *)mapBundleID;
- (void)showHomeGrid;
- (void)openSingleApp:(NSString *)bundleID;
- (void)openCinemaFullscreenWithApp:(NSString *)bundleID;
- (void)setCinemaFullscreenActive:(BOOL)active animated:(BOOL)animated;
- (void)cycleCinemaZoomMode;
- (void)openSplitScreenWithLeft:(NSString *)leftBundleID right:(NSString *)rightBundleID;
- (void)focusOrSplitWithPreferredMapApp;
- (void)focusOrSplitWithWazeApp;
- (void)toggleSplitScreen;
- (void)swapSplitPanes;
- (void)cycleSplitRatio;
- (void)applySplitRatio:(CGFloat)ratio animated:(BOOL)animated;
- (void)presentInlineAppPickerMenu;
- (void)dismissInlinePicker;
- (BOOL)isBundleIDCurrentlyVisible:(NSString *)bundleID;
- (void)showOnCarKeyboardForBundleID:(NSString *)bundleID previewText:(NSString *)previewText;
- (void)updateOnCarKeyboardPreviewForBundleID:(NSString *)bundleID text:(NSString *)text;
- (void)hideOnCarKeyboardForBundleID:(NSString *)bundleID;
- (void)toggleManualOnCarKeyboard;
- (void)refreshHostedPresentersAfterScreenReturn;
- (NSArray<NSString *> *)currentlyVisibleMediaBundleIDs;
- (void)closeMapOrRightAppFromUserAction;
- (BOOL)isYouTubeIPadLayoutCurrentlyActive;
- (void)refreshYouTubeIPadLayoutFromPrefs;
- (void)teardownAllHostedScenesAndRestore:(BOOL)restore;

@end
