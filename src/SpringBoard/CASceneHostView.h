#pragma once
#import <UIKit/UIKit.h>
#import "CAPrivateHeaders.h"

@interface CASceneHostView : UIView

@property (nonatomic, copy, readonly) NSString *bundleID;
@property (nonatomic, strong, readonly) FBScene *hostedScene;
@property (nonatomic, strong) FBSDisplayConfiguration *targetDisplayConfiguration;
@property (nonatomic, assign) BOOL cinemaLandscapeFullscreen;
@property (nonatomic, assign) BOOL iPadTwoColumnMode;
@property (nonatomic, assign) NSInteger cinemaZoomMode; // 0=Fit 100%, 1=Fill 115%, 2=Ultra 128%, 3=Portrait

- (void)loadAppWithBundleID:(NSString *)bundleID;
- (void)teardownHostedSceneAndRestore:(BOOL)restore;
- (void)refreshSceneGeometryForce:(BOOL)force;
- (void)refreshPresenterAfterScreenReturn;
- (void)showClosedPlaceholderForBundleID:(NSString *)bundleID;

@end
