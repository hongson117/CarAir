#import "CALogger.h"
#import "CAPrefs.h"
#import "CARootPath.h"
#import <UIKit/UIKit.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <fcntl.h>

static NSUncaughtExceptionHandler *gPrevExceptionHandler = NULL;
static NSString *gComponentName = @"CarAir";

static dispatch_queue_t CALogQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        q = dispatch_queue_create("com.carair.logger", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

static BOOL CAIsSpringBoardOrPrefsProcess(void) {
    static BOOL isHost = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
        NSString *proc = [[NSProcessInfo processInfo] processName] ?: @"";
        isHost = ([bid isEqualToString:@"com.apple.springboard"] ||
                  [proc isEqualToString:@"SpringBoard"] ||
                  [bid isEqualToString:@"com.apple.Preferences"] ||
                  [proc isEqualToString:@"Preferences"]);
    });
    return isHost;
}

static void CASendUDPLogToSpringBoard(NSString *payload) {
    if (!payload.length) return;
    static int sSock = -1;
    static struct sockaddr_in sAddr;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sSock = socket(AF_INET, SOCK_DGRAM, 0);
        if (sSock >= 0) {
            int one = 1;
            ioctl(sSock, FIONBIO, &one);
            setsockopt(sSock, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
            memset(&sAddr, 0, sizeof(sAddr));
            sAddr.sin_family = AF_INET;
            sAddr.sin_port = htons(49721);
            sAddr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        }
    });
    if (sSock < 0) return;
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length > 1400) {
        data = [data subdataWithRange:NSMakeRange(0, 1400)];
    }
    sendto(sSock, data.bytes, data.length, MSG_DONTWAIT, (const struct sockaddr *)&sAddr, sizeof(sAddr));
}

NSString *CALogFilePath(void) {
    return CAJBPath(@"/var/mobile/Library/Logs/CarAir.log");
}

NSString *CADumpFilePath(void) {
    return CAJBPath(@"/var/mobile/Library/Logs/CarAir_RuntimeDump_20H364.txt");
}

static NSString *CALevelString(CALogLevel level) {
    switch (level) {
        case CALogLevelWarn:  return @"WARN";
        case CALogLevelError: return @"ERROR";
        case CALogLevelDebug: return @"DEBUG";
        case CALogLevelInfo:
        default:              return @"INFO";
    }
}

static void CAWriteRawLineToDiskSync(NSString *line) {
    if (!line.length) return;
    @autoreleasepool {
        NSString *path = CALogFilePath();
        NSString *dir = [path stringByDeletingLastPathComponent];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:dir]) {
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        }

        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if (attrs && [attrs fileSize] > 3 * 1024 * 1024) {
            // Keep tail 512 KB when rotating so previous diagnostic context is never completely lost
            NSData *old = [NSData dataWithContentsOfFile:path];
            if (old.length > 512 * 1024) {
                NSData *tail = [old subdataWithRange:NSMakeRange(old.length - 512 * 1024, 512 * 1024)];
                [tail writeToFile:path atomically:YES];
            } else {
                [@"" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
            }
        }

        NSString *withNL = [line hasSuffix:@"\n"] ? line : [line stringByAppendingString:@"\n"];
        NSData *data = [withNL dataUsingEncoding:NSUTF8StringEncoding];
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
}

static NSString *CAFormatTimestampNow(void) {
    static NSDateFormatter *sFmt = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sFmt = [[NSDateFormatter alloc] init];
        sFmt.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
    });
    @synchronized (sFmt) {
        return [sFmt stringFromDate:[NSDate date]];
    }
}

void CALogTag(CALogLevel level, NSString *tag, NSString *format, ...) {
    if (!format) return;
    if (level == CALogLevelDebug && ![CAPrefs shared].verboseLogging) {
        return;
    }

    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSString *lvl = CALevelString(level);
    NSString *sub = tag.length ? tag : @"GEN";
    NSString *procName = [[NSProcessInfo processInfo] processName] ?: @"unknown";
    pid_t pid = getpid();

    NSLog(@"[CarAir][%@][%@][%@:%d] %@", lvl, sub, procName, pid, msg);

    if (CAIsSpringBoardOrPrefsProcess()) {
        NSString *ts = CAFormatTimestampNow();
        NSString *line = [NSString stringWithFormat:@"[%@] [%@] [%@] [%@:%d] %@",
                          ts, lvl, sub, procName, pid, msg];
        dispatch_async(CALogQueue(), ^{
            CAWriteRawLineToDiskSync(line);
        });
    } else {
        // Sandboxed client app (YouTube, Waze Mod, Google Maps, etc.): forward over localhost UDP to SpringBoard!
        NSString *cleanMsg = [msg stringByReplacingOccurrencesOfString:@"\n" withString:@" \\n "];
        NSString *pkt = [NSString stringWithFormat:@"LOG|%@|%@|%@:%d|%@",
                         lvl, sub, procName, pid, cleanMsg];
        CASendUDPLogToSpringBoard(pkt);
    }
}

void CALog(NSString *format, ...) {
    if (!format) return;
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    CALogTag(CALogLevelInfo, @"CORE", @"%@", msg);
}

void CALogAppendExternalLine(NSString *line) {
    if (!line.length) return;
    NSString *ts = CAFormatTimestampNow();
    NSString *full = [NSString stringWithFormat:@"[%@] %@", ts, line];
    dispatch_async(CALogQueue(), ^{
        CAWriteRawLineToDiskSync(full);
    });
}

static void CAUncaughtExceptionHandler(NSException *exception) {
    @try {
        NSString *procName = [[NSProcessInfo processInfo] processName] ?: @"unknown";
        pid_t pid = getpid();
        NSArray<NSString *> *stack = [exception callStackSymbols];
        NSArray<NSString *> *topStack = (stack.count > 10) ? [stack subarrayWithRange:NSMakeRange(0, 10)] : stack;
        NSString *report = [NSString stringWithFormat:@"[%@] [ERROR] [CRASH] [%@:%d] Uncaught NSException %@: %@ | TopStack: %@",
                            CAFormatTimestampNow(),
                            procName,
                            pid,
                            exception.name ?: @"(nil)",
                            exception.reason ?: @"(nil)",
                            [topStack componentsJoinedByString:@" -> "]];
        if (CAIsSpringBoardOrPrefsProcess()) {
            CAWriteRawLineToDiskSync(report);
        } else {
            CASendUDPLogToSpringBoard([NSString stringWithFormat:@"LOG|ERROR|CRASH|%@:%d|Uncaught %@: %@ | %@",
                                       procName, pid, exception.name, exception.reason,
                                       [topStack componentsJoinedByString:@" -> "]]);
        }
    } @catch (__unused NSException *e) {}

    if (gPrevExceptionHandler && gPrevExceptionHandler != CAUncaughtExceptionHandler) {
        gPrevExceptionHandler(exception);
    }
}

void CALogInstallCrashAndMemoryMonitors(NSString *componentName) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (componentName.length) gComponentName = [componentName copy];
        gPrevExceptionHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(&CAUncaughtExceptionHandler);

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidReceiveMemoryWarningNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(__unused NSNotification *note) {
            CALogWarn(@"MEM", @"%@ received iOS memory warning! Active RAM pressure detected (check concurrent video/map scenes).", gComponentName);
        }];
    });
}

void CALogClear(void) {
    dispatch_async(CALogQueue(), ^{
        NSString *header = [NSString stringWithFormat:@"[%@] [INFO] [BOOT] [Preferences:%d] CarAir.log cleared by user.\n",
                            CAFormatTimestampNow(), getpid()];
        [header writeToFile:CALogFilePath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
}
