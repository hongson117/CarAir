#import "CAPrefs.h"
#include <roothide.h>
#include <notify.h>

NSString * const kCAPrefsChangedNotification = @"com.carair.prefs.changed";
NSString * const kCADeskToggleNotification   = @"com.carair.desk.toggle";
NSString * const kCARuntimeDumpNotification  = @"com.carair.runtime.dump";

@interface CAPrefs ()
@property (nonatomic, readwrite) BOOL enabled;
@property (nonatomic, readwrite) BOOL deskSimulatorEnabled;
@property (nonatomic, readwrite) BOOL audioMixEnabled;
@property (nonatomic, readwrite) BOOL keepAliveWhenLocked;
@property (nonatomic, readwrite) BOOL showDiagnosticHUD;
@property (nonatomic, readwrite) CGFloat splitRatio;
@property (nonatomic, copy, readwrite) NSString *leftBundleID;
@property (nonatomic, copy, readwrite) NSString *rightBundleID;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *bridgedBundleIDs;
@end

@implementation CAPrefs

+ (NSString *)prefsPath {
    return jbroot(@"/var/mobile/Library/Preferences/com.carair.prefs.plist");
}

+ (instancetype)shared {
    static CAPrefs *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[CAPrefs alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [self reload];
        int token = 0;
        __weak typeof(self) weakSelf = self;
        notify_register_dispatch("com.carair.prefs.changed", &token, dispatch_get_main_queue(), ^(__unused int t) {
            [weakSelf reload];
            [[NSNotificationCenter defaultCenter] postNotificationName:kCAPrefsChangedNotification object:nil];
        });
    }
    return self;
}

- (void)reload {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:[CAPrefs prefsPath]] ?: @{};

    NSNumber *en = dict[@"enabled"];
    self.enabled = (en != nil) ? en.boolValue : YES;

    NSNumber *desk = dict[@"deskSimulatorEnabled"];
    self.deskSimulatorEnabled = (desk != nil) ? desk.boolValue : NO;

    NSNumber *mix = dict[@"audioMixEnabled"];
    self.audioMixEnabled = (mix != nil) ? mix.boolValue : YES;

    NSNumber *lockKeep = dict[@"keepAliveWhenLocked"];
    self.keepAliveWhenLocked = (lockKeep != nil) ? lockKeep.boolValue : YES;

    NSNumber *hud = dict[@"showDiagnosticHUD"];
    self.showDiagnosticHUD = (hud != nil) ? hud.boolValue : YES;

    NSNumber *ratio = dict[@"splitRatio"];
    CGFloat r = (ratio != nil) ? (CGFloat)ratio.doubleValue : 0.50;
    if (r < 0.25 || r > 0.75) r = 0.50;
    self.splitRatio = r;

    NSString *left = dict[@"leftBundleID"];
    self.leftBundleID = ([left isKindOfClass:[NSString class]] && left.length > 0)
        ? left : @"com.google.ios.youtube";

    NSString *right = dict[@"rightBundleID"];
    self.rightBundleID = ([right isKindOfClass:[NSString class]] && right.length > 0)
        ? right : @"com.google.Maps";

    NSArray *apps = dict[@"bridgedBundleIDs"];
    NSMutableOrderedSet<NSString *> *set = [NSMutableOrderedSet orderedSetWithArray:@[
        @"com.google.ios.youtube",
        @"com.google.Maps"
    ]];
    if (self.leftBundleID.length) [set addObject:self.leftBundleID];
    if (self.rightBundleID.length) [set addObject:self.rightBundleID];
    if ([apps isKindOfClass:[NSArray class]]) {
        for (id item in apps) {
            if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
                [set addObject:item];
            }
        }
    }
    self.bridgedBundleIDs = set.array;
}

- (BOOL)isAppBridged:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    return [self.bridgedBundleIDs containsObject:bundleID];
}

- (void)updateValue:(id)value forKey:(NSString *)key {
    if (!key.length) return;
    NSString *path = [CAPrefs prefsPath];
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    if (value) {
        dict[key] = value;
    } else {
        [dict removeObjectForKey:key];
    }
    [dict writeToFile:path atomically:YES];
    [self reload];
    notify_post("com.carair.prefs.changed");
}

@end
