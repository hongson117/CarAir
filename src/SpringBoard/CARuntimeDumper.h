#pragma once
#import <Foundation/Foundation.h>

@interface CARuntimeDumper : NSObject
+ (void)registerNotifications;
+ (void)performFullDump;
@end
