#pragma once
#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef NS_ENUM(NSInteger, CALogLevel) {
    CALogLevelInfo = 0,
    CALogLevelWarn = 1,
    CALogLevelError = 2,
    CALogLevelDebug = 3
};

NSString *CALogFilePath(void);
NSString *CADumpFilePath(void);

void CALog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
void CALogTag(CALogLevel level, NSString *tag, NSString *format, ...) NS_FORMAT_FUNCTION(3, 4);
void CALogAppendExternalLine(NSString *line);
void CALogInstallCrashAndMemoryMonitors(NSString *componentName);
void CALogClear(void);

#define CALogInfo(tag, fmt, ...)  CALogTag(CALogLevelInfo,  (tag), (fmt), ##__VA_ARGS__)
#define CALogWarn(tag, fmt, ...)  CALogTag(CALogLevelWarn,  (tag), (fmt), ##__VA_ARGS__)
#define CALogError(tag, fmt, ...) CALogTag(CALogLevelError, (tag), (fmt), ##__VA_ARGS__)
#define CALogDebug(tag, fmt, ...) CALogTag(CALogLevelDebug, (tag), (fmt), ##__VA_ARGS__)

#ifdef __cplusplus
}
#endif
