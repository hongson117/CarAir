#pragma once
#import <Foundation/Foundation.h>

#if __has_include(<roothide.h>)
#include <roothide.h>
#define CAJBPath(nsPath) jbroot(nsPath)
#define CAJBCPath(cPath) jbroot(cPath)
#else
static inline NSString *CAJBPath(NSString *path) {
    if (!path.length) return path;
    if ([path hasPrefix:@"/var/mobile"] ||
        [path hasPrefix:@"/private/var/mobile"] ||
        [path hasPrefix:@"/var/jb"]) {
        return path;
    }
    if ([[NSFileManager defaultManager] fileExistsAtPath:@"/var/jb"]) {
        return [@"/var/jb" stringByAppendingPathComponent:path];
    }
    return path;
}

static inline const char *CAJBCPath(const char *cPath) {
    if (!cPath) return NULL;
    return [CAJBPath([NSString stringWithUTF8String:cPath]) fileSystemRepresentation];
}
#endif
