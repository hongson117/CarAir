#pragma once
#import <UIKit/UIKit.h>
#import "CAPrivateHeaders.h"

@interface CASceneHostView : UIView

@property (nonatomic, copy, readonly) NSString *bundleID;
@property (nonatomic, strong, readonly) FBScene *hostedScene;
@property (nonatomic, strong) FBSDisplayConfiguration *targetDisplayConfiguration;

- (void)loadAppWithBundleID:(NSString *)bundleID;
- (void)teardownHostedSceneAndRestore:(BOOL)restore;
- (void)refreshSceneGeometryForce:(BOOL)force;
- (void)refreshPresenterAfterScreenReturn;
- (void)showClosedPlaceholderForBundleID:(NSString *)bundleID;

@end
