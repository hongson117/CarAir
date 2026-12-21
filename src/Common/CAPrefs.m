#import "CAPrefs.h"
#import "CARootPath.h"
#include <notify.h>

NSString * const kCAPrefsChangedNotification = @"com.carair.prefs.changed";

@interface CAPrefs ()
@property (nonatomic, readwrite) BOOL enabled;
@property (nonatomic, readwrite) BOOL deskSimulatorEnabled;
@property (nonatomic, readwrite) BOOL showFloatingDeskButton;
@property (nonatomic, readwrite) BOOL audioMixEnabled;
@property (nonatomic, readwrite) BOOL keepAliveWhenLocked;
@property (nonatomic, readwrite) BOOL wirelessAutoResume;
@property (nonatomic, readwrite) BOOL forcePhoneModeForNavApps;
@property (nonatomic, readwrite) BOOL showDiagnosticHUD;
@property (nonatomic, readwrite) BOOL verboseLogging;

@property (nonatomic, readwrite) BOOL wazeBubbleEnabled;
@property (nonatomic, readwrite) NSInteger wazeBubbleStyle;
@property (nonatomic, readwrite) CGFloat wazeBubbleScale;
@property (nonatomic, readwrite) BOOL wazeKeepAliveBackground;
@property (nonatomic, readwrite) CGFloat wazeBubbleNormX;
@property (nonatomic, readwrite) CGFloat wazeBubbleNormY;

@property (nonatomic, readwrite) CGFloat splitRatio;
@property (nonatomic, readwrite) CGFloat contentScale;
@property (nonatomic, copy, readwrite) NSString *leftBundleID;
@property (nonatomic, copy, readwrite) NSString *rightBundleID;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *bridgedBundleIDs;
@property (nonatomic, readwrite) BOOL prefsFileReadableOnDisk;
@end

@implementation CAPrefs

+ (NSString *)prefsPath {
    return CAJBPath(@"/var/mobile/Library/Preferences/com.carair.prefs.plist");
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

+ (NSArray<NSString *> *)defaultStarterBundleIDs {
    return @[
        @"com.google.ios.youtube",
        @"com.waze.iphone",
        @"com.google.Maps",
        @"com.apple.mobilesafari",
        @"com.facebook.Facebook",
        @"com.facebook.Messenger",
        @"ph.telegra.Telegraph",
        @"com.wuziqi.SenPlayer",
        @"com.mac.utility.media.hub",
        @"com.na.istb",
        @"com.google.gemini"
    ];
}

- (void)reload {
    NSString *path = [CAPrefs prefsPath];
    NSDictionary *loaded = [NSDictionary dictionaryWithContentsOfFile:path];
    self.prefsFileReadableOnDisk = (loaded != nil);
    NSDictionary *dict = loaded ?: @{};

    // One-time v1.1.0 migration in SpringBoard/Preferences: ensure Waze Mod (com.waze.iphone) is bridged & set as default right map app
    NSString *procName = [[NSProcessInfo processInfo] processName] ?: @"";
    BOOL canMigrate = [procName isEqualToString:@"SpringBoard"] || [procName isEqualToString:@"Preferences"];
    if (canMigrate && (![dict[@"migratedWazeV110"] boolValue] || ![dict[@"migratedCleanVF8V205"] boolValue])) {
        NSMutableDictionary *mut = [dict mutableCopy] ?: [NSMutableDictionary dictionary];
        if (![dict[@"migratedWazeV110"] boolValue]) {
            mut[@"migratedWazeV110"] = @YES;
            if (![mut[@"rightBundleID"] isKindOfClass:[NSString class]] ||
                [mut[@"rightBundleID"] isEqualToString:@"com.google.Maps"] ||
                [(NSString *)mut[@"rightBundleID"] length] == 0) {
                mut[@"rightBundleID"] = @"com.waze.iphone";
            }
            NSMutableOrderedSet *mset = [NSMutableOrderedSet orderedSet];
            if ([mut[@"bridgedBundleIDs"] isKindOfClass:[NSArray class]] && [(NSArray *)mut[@"bridgedBundleIDs"] count] > 0) {
                [mset addObjectsFromArray:mut[@"bridgedBundleIDs"]];
            } else {
                [mset addObjectsFromArray:[CAPrefs defaultStarterBundleIDs]];
            }
            [mset addObject:@"com.waze.iphone"];
            [mset addObject:@"com.google.ios.youtube"];
            mut[@"bridgedBundleIDs"] = mset.array;
        }
        if (![dict[@"migratedCleanVF8V205"] boolValue]) {
            mut[@"migratedCleanVF8V205"] = @YES;
            mut[@"showDiagnosticHUD"] = @NO;
            mut[@"showFloatingDeskButton"] = @NO;
        }
        if ([mut writeToFile:path atomically:YES]) {
            dict = mut;
            self.prefsFileReadableOnDisk = YES;
        }
    }

    NSNumber *en = dict[@"enabled"];
    self.enabled = (en != nil) ? en.boolValue : YES;

    NSNumber *desk = dict[@"deskSimulatorEnabled"];
    self.deskSimulatorEnabled = (desk != nil) ? desk.boolValue : NO;

    NSNumber *floatBtn = dict[@"showFloatingDeskButton"];
    self.showFloatingDeskButton = (floatBtn != nil) ? floatBtn.boolValue : NO;

    NSNumber *mix = dict[@"audioMixEnabled"];
    self.audioMixEnabled = (mix != nil) ? mix.boolValue : YES;

    NSNumber *lockKeep = dict[@"keepAliveWhenLocked"];
    self.keepAliveWhenLocked = (lockKeep != nil) ? lockKeep.boolValue : YES;

    NSNumber *wlResume = dict[@"wirelessAutoResume"];
    self.wirelessAutoResume = (wlResume != nil) ? wlResume.boolValue : YES;

    NSNumber *forcePhone = dict[@"forcePhoneModeForNavApps"];
    self.forcePhoneModeForNavApps = (forcePhone != nil) ? forcePhone.boolValue : YES;

    NSNumber *hud = dict[@"showDiagnosticHUD"];
    self.showDiagnosticHUD = (hud != nil) ? hud.boolValue : NO;

    NSNumber *verb = dict[@"verboseLogging"];
    self.verboseLogging = (verb != nil) ? verb.boolValue : YES;

    NSNumber *wbEn = dict[@"wazeBubbleEnabled"];
    self.wazeBubbleEnabled = (wbEn != nil) ? wbEn.boolValue : YES;

    NSNumber *wbStyle = dict[@"wazeBubbleStyle"];
    self.wazeBubbleStyle = (wbStyle != nil) ? wbStyle.integerValue : 0;

    NSNumber *wbScale = dict[@"wazeBubbleScale"];
    CGFloat bsc = (wbScale != nil) ? (CGFloat)wbScale.doubleValue : 1.0;
    if (bsc < 0.70 || bsc > 1.35) bsc = 1.0;
    self.wazeBubbleScale = bsc;

    NSNumber *wbKeep = dict[@"wazeKeepAliveBackground"];
    self.wazeKeepAliveBackground = (wbKeep != nil) ? wbKeep.boolValue : YES;

    NSNumber *nx = dict[@"wazeBubbleNormX"];
    self.wazeBubbleNormX = (nx != nil) ? (CGFloat)nx.doubleValue : -1.0;
    NSNumber *ny = dict[@"wazeBubbleNormY"];
    self.wazeBubbleNormY = (ny != nil) ? (CGFloat)ny.doubleValue : -1.0;

    NSNumber *ratio = dict[@"splitRatio"];
    CGFloat r = (ratio != nil) ? (CGFloat)ratio.doubleValue : 0.50;
    if (r < 0.25 || r > 0.75) r = 0.50;
    self.splitRatio = r;

    NSNumber *scale = dict[@"contentScale"];
    CGFloat sc = (scale != nil) ? (CGFloat)scale.doubleValue : 0.85;
    if (sc < 0.65 || sc > 1.15) sc = 0.85;
    self.contentScale = sc;

    NSString *left = dict[@"leftBundleID"];
    self.leftBundleID = ([left isKindOfClass:[NSString class]] && left.length > 0)
        ? left : @"com.google.ios.youtube";

    NSString *right = dict[@"rightBundleID"];
    self.rightBundleID = ([right isKindOfClass:[NSString class]] && right.length > 0)
        ? right : @"com.waze.iphone";

    NSArray *savedApps = dict[@"bridgedBundleIDs"];
    NSMutableOrderedSet<NSString *> *set = [NSMutableOrderedSet orderedSet];
    if ([savedApps isKindOfClass:[NSArray class]] && savedApps.count > 0) {
        for (id item in savedApps) {
            if ([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0) {
                [set addObject:item];
            }
        }
    } else {
        [set addObjectsFromArray:[CAPrefs defaultStarterBundleIDs]];
    }
    if (self.leftBundleID.length) [set addObject:self.leftBundleID];
    if (self.rightBundleID.length) [set addObject:self.rightBundleID];
    self.bridgedBundleIDs = set.array;
}

- (void)applyRemoteSyncEnabled:(BOOL)enabled audioMix:(BOOL)audioMix forcePhone:(BOOL)forcePhone verbose:(BOOL)verbose {
    self.enabled = enabled;
    self.audioMixEnabled = audioMix;
    self.forcePhoneModeForNavApps = forcePhone;
    self.verboseLogging = verbose;
}

- (BOOL)isAppBridged:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    return [self.bridgedBundleIDs containsObject:bundleID];
}

- (void)setApp:(NSString *)bundleID bridged:(BOOL)bridged {
    if (!bundleID.length) return;
    NSMutableOrderedSet<NSString *> *set = [NSMutableOrderedSet orderedSetWithArray:self.bridgedBundleIDs ?: @[]];
    if (bridged) {
        [set addObject:bundleID];
    } else {
        [set removeObject:bundleID];
    }
    [self updateValue:set.array forKey:@"bridgedBundleIDs"];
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
