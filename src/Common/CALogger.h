#pragma once
#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

NSString *CALogFilePath(void);
NSString *CADumpFilePath(void);
void CALog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
void CALogClear(void);

#ifdef __cplusplus
}
#endif
