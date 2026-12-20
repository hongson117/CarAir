#pragma once
#import <UIKit/UIKit.h>
#import "CAPrivateHeaders.h"
#import "CASplitWorkspaceViewController.h"

@interface CACarPlayManager : NSObject <CASplitWorkspaceDelegate>

@property (nonatomic, weak, readonly) DBDashboard *activeDashboard;
@property (nonatomic, strong, readonly) CASplitWorkspaceViewController *carWorkspace;
@property (nonatomic, assign, readonly, getter=isOverlayVisible) BOOL overlayVisible;
@property (nonatomic, assign, readonly) BOOL isWirelessSession;

+ (instancetype)shared;

- (void)attachToDashboard:(DBDashboard *)dashboard;
- (void)handleScreenUnavailableForDashboard:(DBDashboard *)dashboard;
- (void)detachFromDashboard:(DBDashboard *)dashboard;
- (void)layoutCarWorkspaceForDashboard:(DBDashboard *)dashboard;

- (void)attachDockSplitButtonToStatusBarVC:(DBRootStatusBarViewController *)statusBarVC;
- (void)layoutDockSplitButtonInStatusBarVC:(DBRootStatusBarViewController *)statusBarVC;

- (void)openBridgedAppOnCarPlay:(NSString *)bundleID dashboard:(DBDashboard *)dashboard;
- (void)handleCarDockSplitButtonTapped;
- (void)hideCarOverlayToNativeHome;

@end
