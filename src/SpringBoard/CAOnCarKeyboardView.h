#pragma once
#import <UIKit/UIKit.h>

@interface CAOnCarKeyboardView : UIView

@property (nonatomic, copy) NSString *targetAppName;
@property (nonatomic, copy) NSString *previewText;

@property (nonatomic, copy) void (^onInsertText)(NSString *text);
@property (nonatomic, copy) void (^onBackspace)(void);
@property (nonatomic, copy) void (^onClear)(void);
@property (nonatomic, copy) void (^onReturnKey)(void);
@property (nonatomic, copy) void (^onDismiss)(void);

- (void)updateTargetAppName:(NSString *)appName previewText:(NSString *)previewText;

@end
