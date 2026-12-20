#pragma once
#import <UIKit/UIKit.h>
#import "CASplitWorkspaceViewController.h"

@interface CADeskSimulatorManager : NSObject <CASplitWorkspaceDelegate>

@property (nonatomic, readonly, getter=isPresentingSimulator) BOOL presentingSimulator;
@property (nonatomic, strong, readonly) CASplitWorkspaceViewController *deskWorkspace;

+ (instancetype)shared;
- (void)start;
- (void)presentSimulator;
- (void)dismissSimulator;
- (void)toggleSimulator;
- (void)captureScreenshot;

@end
