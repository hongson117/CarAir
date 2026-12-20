#pragma once
#import <UIKit/UIKit.h>

@interface CAHeadUnitServer : NSObject

+ (instancetype)shared;
- (void)start;

@end
