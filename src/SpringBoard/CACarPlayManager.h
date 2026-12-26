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
@property (nonatomic, assign, readonly) CGRect currentFullScreenFrame;
@property (nonatomic, assign, readonly) CGSize currentFullScreenSize;

+ (instancetype)shared;
- (void)start;
- (BOOL)hasActiveCarPlayOrHeadUnitSession;
- (BOOL)shouldShowCarBubbleNow;
- (BOOL)shouldUnblankRenderPipelineWhileLocked;
- (BOOL)isBundleIDHostedInCarAirThreadSafe:(NSString *)bundleID;
- (BOOL)shouldFreezeNavBundleIDThreadSafe:(NSString *)bundleID;
- (void)syncBackgroundMapFreezeState;
- (void)updateCurrentFullScreenFrame:(CGRect)fullFrame;
- (void)noteCarPlayProcessVersion:(NSString *)version pid:(int)pid;
- (void)applyWorkspaceStateFromDeskSimulator:(CASplitWorkspaceViewController *)deskWS;
- (void)noteUserExplicitlyOpenedAppleMusic;
- (void)handleClientRequestedFullscreen:(BOOL)fullscreen forBundleID:(NSString *)bundleID;

// Cross-process IPC handlers invoked from com.apple.CarPlayApp via UDP 127.0.0.1:49721
- (void)handleCarPlayConnectWithContentFrame:(CGRect)contentFrame
                              fullScreenSize:(CGSize)fullSize
                                   dockRight:(BOOL)dockRight
                                    wireless:(BOOL)wireless
                                    screenID:(NSString *)screenID;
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
- (void)handleCarPlayOpenSplitWithBundleID:(NSString *)bundleID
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
- (void)handleCarPlayEnterFullWithContentFrame:(CGRect)contentFrame
                                fullScreenSize:(CGSize)fullSize
                                     dockRight:(BOOL)dockRight
                                      wireless:(BOOL)wireless
                                      screenID:(NSString *)screenID;
- (void)handleCarPlayPresentQuickPickerWithContentFrame:(CGRect)contentFrame
                                         fullScreenSize:(CGSize)fullSize
                                              dockRight:(BOOL)dockRight
                                               wireless:(BOOL)wireless
                                               screenID:(NSString *)screenID;
- (void)handleCarPlayHomeOrHide;
- (void)handleCarPlayScreenUnavailable;
- (void)handleCarPlayScreenReturnWithContentFrame:(CGRect)contentFrame
                                   fullScreenSize:(CGSize)fullSize
                                        dockRight:(BOOL)dockRight
                                         wireless:(BOOL)wireless
                                         screenID:(NSString *)screenID;
- (void)noteClientMediaWasPlayingBeforeBorrow:(NSString *)bundleID;
- (void)noteClientMediaPlaybackTelemetryActive:(NSString *)bundleID isPlaying:(BOOL)isPlaying;
- (void)handleCarPlayDetach;

// Cross-process On-Car Touch Keyboard handlers invoked from bridged client apps
- (void)handleClientTextInputDidFocusForBundleID:(NSString *)bundleID currentText:(NSString *)text;
- (void)handleClientTextInputDidChangeForBundleID:(NSString *)bundleID currentText:(NSString *)text;
- (void)handleClientTextInputDidBlurForBundleID:(NSString *)bundleID;

// Fallback direct in-process hooks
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
