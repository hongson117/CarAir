#pragma once
#import <UIKit/UIKit.h>
#import "CAPrivateHeaders.h"
#import "CASplitWorkspaceViewController.h"

@interface CACarPlayManager : NSObject <CASplitWorkspaceDelegate>

@property (nonatomic, strong, readonly) CASplitWorkspaceViewController *carWorkspace;
@property (nonatomic, assign, readonly, getter=isOverlayVisible) BOOL overlayVisible;
@property (nonatomic, assign, readonly) BOOL isConnectedToExternalCarPlay;
@property (nonatomic, assign, readonly) BOOL isWirelessSession;
@property (nonatomic, assign, readonly) BOOL isDockOnRight;
@property (nonatomic, assign, readonly) CGRect currentContentFrame;
@property (nonatomic, assign, readonly) CGSize currentFullScreenSize;

+ (instancetype)shared;
- (void)start;

// Cross-process IPC handlers invoked from com.apple.CarPlayApp via UDP 127.0.0.1:49721
- (void)handleCarPlayAttachWithContentFrame:(CGRect)contentFrame
                             fullScreenSize:(CGSize)fullSize
                                  dockRight:(BOOL)dockRight
                                   wireless:(BOOL)wireless
                                   screenID:(NSString *)screenID;
- (void)handleCarPlayOpenBundleID:(NSString *)bundleID
                     contentFrame:(CGRect)contentFrame
                   fullScreenSize:(CGSize)fullSize
                        dockRight:(BOOL)dockRight
                         wireless:(BOOL)wireless
                         screenID:(NSString *)screenID;
- (void)handleCarPlayToggleSplitWithContentFrame:(CGRect)contentFrame
                                  fullScreenSize:(CGSize)fullSize
                                       dockRight:(BOOL)dockRight
                                        wireless:(BOOL)wireless
                                        screenID:(NSString *)screenID;
- (void)handleCarPlayHomeOrHide;
- (void)handleCarPlayScreenUnavailable;
- (void)handleCarPlayDetach;

// Fallback direct in-process hooks if DashBoard ever runs in-process on older iOS 15 builds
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
