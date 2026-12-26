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

@property (nonatomic, readwrite) BOOL onCarKeyboardEnabled;
@property (nonatomic, readwrite) BOOL restoreLastLayout;
@property (nonatomic, readwrite) BOOL autoOpenSplitOnConnect;
@property (nonatomic, readwrite) BOOL autoDimPhoneOnCarPlay;
@property (nonatomic, readwrite) BOOL carPlayFiveColumnGrid;

@property (nonatomic, copy, readwrite) NSString *preferredMapBundleID;
@property (nonatomic, readwrite) NSInteger bubbleDisplayMode;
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
@property (nonatomic, readwrite) NSInteger lastWorkspaceMode;
@property (nonatomic, copy, readwrite) NSString *lastSingleBundleID;
@property (nonatomic, copy, readwrite) NSString *preferredCinemaBundleID;
@property (nonatomic, readwrite) BOOL autoCinemaFullscreenSingleApp;
@property (nonatomic, readwrite) BOOL youtubeIpadLayoutOnSingleScreen;
@property (nonatomic, readwrite) NSInteger defaultCinemaZoomMode;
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

+ (BOOL)isNavigationBundleID:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    NSString *low = bundleID.lowercaseString;
    return ([low isEqualToString:@"com.waze.iphone"] ||
            [low isEqualToString:@"com.google.maps"] ||
            [low isEqualToString:@"com.apple.maps"] ||
            [low containsString:@"waze"] ||
            [low containsString:@"vietmap"] ||
            [low containsString:@"navitel"] ||
            [low containsString:@"sygic"] ||
            [low containsString:@"here.mobility"] ||
            [low containsString:@"osm"] ||
            [low containsString:@"map"]);
}

+ (BOOL)isMediaOrCinemaCandidateBundleID:(NSString *)bundleID {
    if (!bundleID.length || [self isNavigationBundleID:bundleID]) return NO;
    NSString *low = bundleID.lowercaseString;
    if ([low isEqualToString:@"com.google.ios.youtube"] ||
        [low containsString:@"torr"] ||
        [low containsString:@"ace"] ||
        [low containsString:@"sport"] ||
        [low containsString:@"iptv"] ||
        [low containsString:@"senplayer"] ||
        [low containsString:@"vidhub"] ||
        [low containsString:@"media.hub"] ||
        [low containsString:@"istb"] ||
        [low containsString:@"player"] ||
        [low containsString:@"vlc"] ||
        [low containsString:@"infuse"] ||
        [low containsString:@"netflix"] ||
        [low containsString:@"fpt"] ||
        [low containsString:@"tv360"] ||
        [low containsString:@"vieon"] ||
        [low containsString:@"apple.tv"] ||
        [low containsString:@"tiktok"] ||
        [low containsString:@"film"] ||
        [low containsString:@"movie"]) {
        return YES;
    }
    return NO;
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
        @"com.apple.Maps",
        @"com.apple.mobilesafari",
        @"com.facebook.Facebook",
        @"com.facebook.Messenger",
        @"ph.telegra.Telegraph",
        @"com.wuziqi.SenPlayer",
        @"com.mac.utility.media.hub",
        @"com.na.istb",
        @"com.iptv.player",
        @"com.apple.tv",
        @"com.google.gemini"
    ];
}

- (void)reload {
    NSString *path = [CAPrefs prefsPath];
    NSDictionary *loaded = [NSDictionary dictionaryWithContentsOfFile:path];
    self.prefsFileReadableOnDisk = (loaded != nil);
    NSDictionary *dict = loaded ?: @{};

    NSString *procName = [[NSProcessInfo processInfo] processName] ?: @"";
    BOOL canMigrate = [procName isEqualToString:@"SpringBoard"] || [procName isEqualToString:@"Preferences"];
    if (canMigrate && (![dict[@"migratedMultiMapV210"] boolValue] ||
                       ![dict[@"migratedCoolLifecycleV220"] boolValue] ||
                       ![dict[@"migratedCinemaV230"] boolValue] ||
                       ![dict[@"migratedManualFullV231"] boolValue] ||
                       ![dict[@"migratedBubbleOffNoDrainV245"] boolValue] ||
                       ![dict[@"migratedPowerSaverV250"] boolValue])) {
        NSMutableDictionary *mut = [dict mutableCopy] ?: [NSMutableDictionary dictionary];
        BOOL needV245 = ![dict[@"migratedBubbleOffNoDrainV245"] boolValue];
        BOOL needV250 = ![dict[@"migratedPowerSaverV250"] boolValue];
        mut[@"migratedMultiMapV210"] = @YES;
        mut[@"migratedCleanVF8V205"] = @YES;
        mut[@"migratedCoolLifecycleV220"] = @YES;
        mut[@"migratedCinemaV230"] = @YES;
        mut[@"migratedManualFullV231"] = @YES;
        mut[@"migratedBubbleOffNoDrainV245"] = @YES;
        mut[@"migratedPowerSaverV250"] = @YES;
        mut[@"showDiagnosticHUD"] = @NO;
        mut[@"wazeKeepAliveBackground"] = @NO;
        mut[@"autoCinemaFullscreenSingleApp"] = @NO;
        mut[@"defaultCinemaZoomMode"] = @0;
        if (needV245) {
            // v2.4.5: Default Floating Bubble OFF for BOTH 1-Screen & 2-Screen, and disable auto-open on connect
            // so sitting in a parked car never launches Waze/YouTube or burns GPS battery behind the scenes!
            mut[@"bubbleDisplayMode"] = @0;
            mut[@"wazeBubbleEnabled"] = @NO;
            mut[@"autoOpenSplitOnConnect"] = @NO;
        }
        if (needV250) {
            // v2.5.0 Power Saver (iOS 15 & iOS 16): Auto-dim unlocked iPhone display while CarAir is active
            // and turn off high-frequency verbose debug logging by default (INFO/WARN/ERROR still logged).
            mut[@"autoDimPhoneOnCarPlay"] = @YES;
            mut[@"verboseLogging"] = @NO;
        }
        if (mut[@"showFloatingDeskButton"] == nil) mut[@"showFloatingDeskButton"] = @NO;
        if (mut[@"preferredCinemaBundleID"] == nil) mut[@"preferredCinemaBundleID"] = @"com.google.ios.youtube";
        if (mut[@"bubbleDisplayMode"] == nil) {
            mut[@"bubbleDisplayMode"] = @0;
        }
        mut[@"wazeBubbleEnabled"] = @([mut[@"bubbleDisplayMode"] integerValue] != 0);

        NSMutableOrderedSet *mset = [NSMutableOrderedSet orderedSet];
        if ([mut[@"bridgedBundleIDs"] isKindOfClass:[NSArray class]] && [(NSArray *)mut[@"bridgedBundleIDs"] count] > 0) {
            [mset addObjectsFromArray:mut[@"bridgedBundleIDs"]];
        } else {
            [mset addObjectsFromArray:[CAPrefs defaultStarterBundleIDs]];
        }
        [mset addObject:@"com.google.ios.youtube"];
        [mset addObject:@"com.waze.iphone"];
        [mset addObject:@"com.google.Maps"];
        [mset addObject:@"com.iptv.player"];
        mut[@"bridgedBundleIDs"] = mset.array;

        if (![mut[@"preferredMapBundleID"] isKindOfClass:[NSString class]] ||
            [(NSString *)mut[@"preferredMapBundleID"] length] == 0) {
            NSString *curRight = [mut[@"rightBundleID"] isKindOfClass:[NSString class]] ? mut[@"rightBundleID"] : @"";
            NSString *curLeft = [mut[@"leftBundleID"] isKindOfClass:[NSString class]] ? mut[@"leftBundleID"] : @"";
            if ([CAPrefs isNavigationBundleID:curRight]) {
                mut[@"preferredMapBundleID"] = curRight;
            } else if ([CAPrefs isNavigationBundleID:curLeft]) {
                mut[@"preferredMapBundleID"] = curLeft;
            } else {
                mut[@"preferredMapBundleID"] = @"com.waze.iphone";
            }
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

    self.showDiagnosticHUD = NO;

    NSNumber *verb = dict[@"verboseLogging"];
    self.verboseLogging = (verb != nil) ? verb.boolValue : NO;

    NSNumber *onCarKB = dict[@"onCarKeyboardEnabled"];
    self.onCarKeyboardEnabled = (onCarKB != nil) ? onCarKB.boolValue : YES;

    NSNumber *restLast = dict[@"restoreLastLayout"];
    self.restoreLastLayout = (restLast != nil) ? restLast.boolValue : YES;

    NSNumber *autoSplit = dict[@"autoOpenSplitOnConnect"];
    self.autoOpenSplitOnConnect = (autoSplit != nil) ? autoSplit.boolValue : NO;

    NSNumber *autoDim = dict[@"autoDimPhoneOnCarPlay"];
    self.autoDimPhoneOnCarPlay = (autoDim != nil) ? autoDim.boolValue : YES;

    NSNumber *fiveCol = dict[@"carPlayFiveColumnGrid"];
    self.carPlayFiveColumnGrid = (fiveCol != nil) ? fiveCol.boolValue : YES;

    NSNumber *bMode = dict[@"bubbleDisplayMode"];
    NSNumber *wbEn = dict[@"wazeBubbleEnabled"];
    if (bMode != nil) {
        NSInteger m = bMode.integerValue;
        if (m < 0 || m > 2) m = 0;
        self.bubbleDisplayMode = m;
        self.wazeBubbleEnabled = (m != 0);
    } else {
        BOOL enVal = (wbEn != nil) ? wbEn.boolValue : NO;
        self.wazeBubbleEnabled = enVal;
        self.bubbleDisplayMode = enVal ? 1 : 0;
    }

    NSNumber *wbStyle = dict[@"wazeBubbleStyle"];
    self.wazeBubbleStyle = (wbStyle != nil) ? wbStyle.integerValue : 0;

    NSNumber *wbScale = dict[@"wazeBubbleScale"];
    CGFloat bsc = (wbScale != nil) ? (CGFloat)wbScale.doubleValue : 1.0;
    if (bsc < 0.70 || bsc > 1.35) bsc = 1.0;
    self.wazeBubbleScale = bsc;

    NSNumber *wbKeep = dict[@"wazeKeepAliveBackground"];
    self.wazeKeepAliveBackground = (wbKeep != nil) ? wbKeep.boolValue : NO;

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

    NSString *prefMap = dict[@"preferredMapBundleID"];
    NSString *right = dict[@"rightBundleID"];
    if ([prefMap isKindOfClass:[NSString class]] && prefMap.length > 0) {
        self.preferredMapBundleID = prefMap;
    } else if ([right isKindOfClass:[NSString class]] && [CAPrefs isNavigationBundleID:right]) {
        self.preferredMapBundleID = right;
    } else {
        self.preferredMapBundleID = @"com.waze.iphone";
    }

    self.rightBundleID = ([right isKindOfClass:[NSString class]] && right.length > 0)
        ? right : self.preferredMapBundleID;

    NSNumber *lMode = dict[@"lastWorkspaceMode"];
    NSInteger lm = (lMode != nil) ? lMode.integerValue : 2;
    self.lastWorkspaceMode = (lm == 1) ? 1 : 2;

    NSString *lSingle = dict[@"lastSingleBundleID"];
    self.lastSingleBundleID = ([lSingle isKindOfClass:[NSString class]] && lSingle.length > 0)
        ? lSingle : self.leftBundleID;

    NSString *prefCinema = dict[@"preferredCinemaBundleID"];
    self.preferredCinemaBundleID = ([prefCinema isKindOfClass:[NSString class]] && prefCinema.length > 0)
        ? prefCinema : @"com.google.ios.youtube";

    NSNumber *autoCin = dict[@"autoCinemaFullscreenSingleApp"];
    self.autoCinemaFullscreenSingleApp = (autoCin != nil) ? autoCin.boolValue : NO;

    NSNumber *ytIpad = dict[@"youtubeIpadLayoutOnSingleScreen"];
    self.youtubeIpadLayoutOnSingleScreen = (ytIpad != nil) ? ytIpad.boolValue : YES;

    NSNumber *cinZoom = dict[@"defaultCinemaZoomMode"];
    NSInteger zm = (cinZoom != nil) ? cinZoom.integerValue : 0;
    if (zm < 0 || zm > 3) zm = 0;
    self.defaultCinemaZoomMode = zm;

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
    if (self.preferredMapBundleID.length) [set addObject:self.preferredMapBundleID];
    if (self.preferredCinemaBundleID.length) [set addObject:self.preferredCinemaBundleID];
    self.bridgedBundleIDs = set.array;
}

- (void)selectPreferredCinemaBundleID:(NSString *)cinemaBundleID {
    if (!cinemaBundleID.length) return;
    NSString *path = [CAPrefs prefsPath];
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    dict[@"preferredCinemaBundleID"] = cinemaBundleID;
    NSMutableOrderedSet<NSString *> *set = [NSMutableOrderedSet orderedSetWithArray:self.bridgedBundleIDs ?: @[]];
    [set addObject:cinemaBundleID];
    dict[@"bridgedBundleIDs"] = set.array;
    [dict writeToFile:path atomically:YES];
    [self reload];
    notify_post("com.carair.prefs.changed");
}

- (void)selectPreferredMapBundleID:(NSString *)mapBundleID {
    if (!mapBundleID.length) return;
    NSString *path = [CAPrefs prefsPath];
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    dict[@"preferredMapBundleID"] = mapBundleID;

    NSString *curLeft = [dict[@"leftBundleID"] isKindOfClass:[NSString class]] ? dict[@"leftBundleID"] : self.leftBundleID;
    NSString *curRight = [dict[@"rightBundleID"] isKindOfClass:[NSString class]] ? dict[@"rightBundleID"] : self.rightBundleID;

    // Update whichever pane holds the map (defaulting to Right pane) without clobbering YouTube!
    if ([CAPrefs isNavigationBundleID:curLeft] && ![CAPrefs isNavigationBundleID:curRight]) {
        dict[@"leftBundleID"] = mapBundleID;
    } else {
        dict[@"rightBundleID"] = mapBundleID;
        if ([curLeft isEqualToString:mapBundleID]) {
            dict[@"leftBundleID"] = @"com.google.ios.youtube";
        }
    }

    NSMutableOrderedSet<NSString *> *set = [NSMutableOrderedSet orderedSetWithArray:self.bridgedBundleIDs ?: @[]];
    [set addObject:mapBundleID];
    dict[@"bridgedBundleIDs"] = set.array;

    [dict writeToFile:path atomically:YES];
    [self reload];
    notify_post("com.carair.prefs.changed");
}

- (void)saveLastActiveSplitLeft:(NSString *)leftBid right:(NSString *)rightBid {
    if (!self.restoreLastLayout || !leftBid.length || !rightBid.length) return;
    if ([leftBid isEqualToString:self.leftBundleID] && [rightBid isEqualToString:self.rightBundleID]) return;
    NSString *path = [CAPrefs prefsPath];
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    dict[@"leftBundleID"] = leftBid;
    dict[@"rightBundleID"] = rightBid;
    if ([CAPrefs isNavigationBundleID:rightBid]) {
        dict[@"preferredMapBundleID"] = rightBid;
    } else if ([CAPrefs isNavigationBundleID:leftBid]) {
        dict[@"preferredMapBundleID"] = leftBid;
    }
    [dict writeToFile:path atomically:YES];
    [self reload];
}

- (void)saveLastWorkspaceMode:(NSInteger)mode singleBundleID:(NSString *)singleBid {
    if (!self.restoreLastLayout) return;
    NSInteger normMode = (mode == 1) ? 1 : 2;
    NSString *cleanSingle = (singleBid.length > 0) ? singleBid : self.lastSingleBundleID;
    if (normMode == self.lastWorkspaceMode &&
        (!singleBid.length || [cleanSingle isEqualToString:self.lastSingleBundleID])) {
        return;
    }
    self.lastWorkspaceMode = normMode;
    if (cleanSingle.length) self.lastSingleBundleID = cleanSingle;
    NSString *path = [CAPrefs prefsPath];
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    dict[@"lastWorkspaceMode"] = @(normMode);
    if (cleanSingle.length) dict[@"lastSingleBundleID"] = cleanSingle;
    [dict writeToFile:path atomically:YES];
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

- (BOOL)shouldShowBubbleForOverlayVisible:(BOOL)overlayVisible
                            workspaceMode:(NSInteger)mode
                           singleBundleID:(__unused NSString *)singleBid {
    if (!self.enabled || !self.wazeBubbleEnabled || self.bubbleDisplayMode == 0) {
        return NO;
    }
    if (self.bubbleDisplayMode == 2) {
        return YES;
    }
    // Default Smart Mode (bubbleDisplayMode == 1):
    // - 2 panes open (Split-Screen, mode == 2): hide bubble automatically (apps already displayed!)
    // - 1 pane open (Single-App, mode == 1) or CarPlay Home: show bubble!
    if (overlayVisible && mode == 2) {
        return NO;
    }
    return YES;
}

- (void)saveBubbleNormalizedPositionX:(CGFloat)nx y:(CGFloat)ny {
    self.wazeBubbleNormX = nx;
    self.wazeBubbleNormY = ny;
    NSString *path = [CAPrefs prefsPath];
    NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    dict[@"wazeBubbleNormX"] = @(nx);
    dict[@"wazeBubbleNormY"] = @(ny);
    [dict writeToFile:path atomically:YES];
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
    if ([key isEqualToString:@"bubbleDisplayMode"] && value != nil) {
        dict[@"wazeBubbleEnabled"] = @([value integerValue] != 0);
    } else if ([key isEqualToString:@"wazeBubbleEnabled"] && value != nil) {
        dict[@"bubbleDisplayMode"] = [value boolValue] ? @1 : @0;
    }
    if ([key isEqualToString:@"rightBundleID"] && [value isKindOfClass:[NSString class]] &&
        [CAPrefs isNavigationBundleID:value]) {
        dict[@"preferredMapBundleID"] = value;
    }
    [dict writeToFile:path atomically:YES];
    [self reload];
    notify_post("com.carair.prefs.changed");
}

@end
