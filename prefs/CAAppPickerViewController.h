#pragma once
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, CAPickerMode) {
    CAPickerModeMultiBridgedApps = 0,
    CAPickerModeSingleLeftApp = 1,
    CAPickerModeSingleRightApp = 2,
    CAPickerModeSingleCinemaApp = 3
};

@interface CAAppPickerViewController : UITableViewController
- (instancetype)initWithMode:(CAPickerMode)mode;
@end

@interface CABridgedAppsPickerController : CAAppPickerViewController
@end

@interface CALeftAppPickerController : CAAppPickerViewController
@end

@interface CARightAppPickerController : CAAppPickerViewController
@end

@interface CACinemaAppPickerController : CAAppPickerViewController
@end
