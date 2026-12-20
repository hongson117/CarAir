#import "CALogger.h"
#include <roothide.h>
#include <unistd.h>

static dispatch_queue_t CALogQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        q = dispatch_queue_create("com.carair.logger", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

NSString *CALogFilePath(void) {
    return jbroot(@"/var/mobile/Library/Logs/CarAir.log");
}

NSString *CADumpFilePath(void) {
    return jbroot(@"/var/mobile/Library/Logs/CarAir_RuntimeDump_20H364.txt");
}

void CALog(NSString *format, ...) {
    if (!format) return;
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSString *procName = [[NSProcessInfo processInfo] processName] ?: @"unknown";
    pid_t pid = getpid();
    NSLog(@"[CarAir][%@:%d] %@", procName, pid, msg);

    dispatch_async(CALogQueue(), ^{
        @autoreleasepool {
            NSString *path = CALogFilePath();
            NSString *dir = [path stringByDeletingLastPathComponent];
            NSFileManager *fm = [NSFileManager defaultManager];
            if (![fm fileExistsAtPath:dir]) {
                [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            }

            NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
            if (attrs && [attrs fileSize] > 2 * 1024 * 1024) {
                [@"" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
            }

            NSDateFormatter *df = [[NSDateFormatter alloc] init];
            df.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
            NSString *line = [NSString stringWithFormat:@"[%@] [%@:%d] %@\n",
                              [df stringFromDate:[NSDate date]], procName, pid, msg];
            NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
            if (![fm fileExistsAtPath:path]) {
                [data writeToFile:path atomically:YES];
            } else {
                NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
                if (fh) {
                    @try {
                        [fh seekToEndOfFile];
                        [fh writeData:data];
                        [fh closeFile];
                    } @catch (__unused NSException *e) {}
                }
            }
        }
    });
}

void CALogClear(void) {
    dispatch_async(CALogQueue(), ^{
        [@"" writeToFile:CALogFilePath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
}
