#import "CAIPCBridge.h"
#import "CACarPlayManager.h"
#import "CAAppLauncher.h"
#import "CALogger.h"
#import "CAPrefs.h"
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <dlfcn.h>
#include <CommonCrypto/CommonDigest.h>

NSString * const kCAWazeTelemetryDidUpdateNotification = @"com.carair.waze.telemetry.updated";
NSString * const kCAMediaTelemetryDidUpdateNotification = @"com.carair.media.telemetry.updated";

@implementation CAMediaTelemetryState
- (instancetype)init {
    self = [super init];
    if (self) {
        _bundleID = @"";
        _isPlaying = NO;
        _elapsedSec = 0.0;
        _durationSec = 0.0;
        _title = @"";
        _updatedAt = 0.0;
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    CAMediaTelemetryState *c = [[[self class] allocWithZone:zone] init];
    c.bundleID = self.bundleID;
    c.isPlaying = self.isPlaying;
    c.elapsedSec = self.elapsedSec;
    c.durationSec = self.durationSec;
    c.title = self.title;
    c.updatedAt = self.updatedAt;
    return c;
}
@end

@implementation CAWazeTelemetryState

- (instancetype)init {
    self = [super init];
    if (self) {
        _speedKmh = 0;
        _speedLimitKmh = 0;
        _isNavigating = NO;
        _turnSymbol = @"";
        _turnRawType = @"";
        _turnDistanceM = -1;
        _streetName = @"";
        _alertTitle = @"";
        _alertIconType = @"";
        _alertDistanceM = -1;
        _etaText = @"";
        _sourceTag = @"idle";
        _mapBundleID = @"";
        _updatedAt = 0;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    CAWazeTelemetryState *c = [[[self class] allocWithZone:zone] init];
    c.speedKmh = self.speedKmh;
    c.speedLimitKmh = self.speedLimitKmh;
    c.isNavigating = self.isNavigating;
    c.turnSymbol = self.turnSymbol;
    c.turnRawType = self.turnRawType;
    c.turnDistanceM = self.turnDistanceM;
    c.streetName = self.streetName;
    c.alertTitle = self.alertTitle;
    c.alertIconType = self.alertIconType;
    c.alertDistanceM = self.alertDistanceM;
    c.etaText = self.etaText;
    c.sourceTag = self.sourceTag;
    c.mapBundleID = self.mapBundleID;
    c.updatedAt = self.updatedAt;
    return c;
}

@end

@interface CAIPCBridge ()
@property (nonatomic, strong, readwrite) CAWazeTelemetryState *latestTelemetry;
@property (nonatomic, strong, readwrite) CAMediaTelemetryState *latestMediaTelemetry;
@property (nonatomic, strong) dispatch_queue_t ipcQueue;
@property (nonatomic, strong) dispatch_source_t udpSource;
@property (nonatomic, assign) int udpFD;

@property (nonatomic, strong) dispatch_source_t wsListenSource;
@property (nonatomic, assign) int wsListenFD;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *wsClientFDs;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, dispatch_source_t> *wsClientSources;

@property (nonatomic, strong) CLLocationManager *locationManager;
@property (nonatomic, assign) BOOL gpsActive;
@property (nonatomic, assign) NSTimeInterval lastWazeHookPacketAt;
@property (nonatomic, assign) NSTimeInterval lastGPSPublishAt;
@property (nonatomic, assign) NSInteger lastLoggedLimit;
@property (nonatomic, copy) NSString *lastLoggedAlert;
@property (nonatomic, copy) NSString *syncedMapBundleID;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *clientKeyboardPorts;
@end

@implementation CAIPCBridge

+ (instancetype)shared {
    static CAIPCBridge *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[CAIPCBridge alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _latestTelemetry = [[CAWazeTelemetryState alloc] init];
        _latestMediaTelemetry = [[CAMediaTelemetryState alloc] init];
        _ipcQueue = dispatch_queue_create("com.carair.ipc", DISPATCH_QUEUE_SERIAL);
        _udpFD = -1;
        _wsListenFD = -1;
        _wsClientFDs = [NSMutableSet set];
        _wsClientSources = [NSMutableDictionary dictionary];
        _clientKeyboardPorts = [NSMutableDictionary dictionary];
        _lastLoggedLimit = -1;
    }
    return self;
}

- (void)start {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        self.syncedMapBundleID = [CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone";
        self.latestTelemetry.mapBundleID = self.syncedMapBundleID;
        [self startUDPServer];
        [self startHLPWebSocketServer];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handlePrefsChangedInIPC)
                                                     name:kCAPrefsChangedNotification
                                                   object:nil];
    });
}

- (void)handlePrefsChangedInIPC {
    [self syncActiveMapBundleID:[CAPrefs shared].preferredMapBundleID];
}

- (void)syncActiveMapBundleID:(NSString *)mapBundleID {
    NSString *target = mapBundleID.length ? mapBundleID : ([CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone");
    dispatch_async(self.ipcQueue, ^{
        if ([self.syncedMapBundleID isEqualToString:target] &&
            [self.latestTelemetry.mapBundleID isEqualToString:target]) {
            return;
        }
        NSString *prev = self.syncedMapBundleID ?: @"(none)";
        self.syncedMapBundleID = target;
        self.lastWazeHookPacketAt = 0;
        self.lastLoggedLimit = -1;
        self.lastLoggedAlert = nil;

        CAWazeTelemetryState *clean = [[CAWazeTelemetryState alloc] init];
        clean.speedKmh = self.latestTelemetry ? self.latestTelemetry.speedKmh : 0;
        clean.speedLimitKmh = 0;
        clean.isNavigating = NO;
        clean.sourceTag = @"gps";
        clean.mapBundleID = target;
        clean.updatedAt = [[NSDate date] timeIntervalSince1970];

        CALogInfo(@"BUBBLE", @"Unified Bubble synced active Map owner: %@ -> %@ (cleared previous map telemetry)", prev, target);
        [self publishTelemetryState:clean];
    });
}

#pragma mark - Turn & Alert Mapping Helpers

+ (NSString *)symbolForTurnToken:(NSString *)token {
    if (!token.length) return @"";
    NSString *low = token.lowercaseString;
    if ([low containsString:@"roundabout"] || [low isEqualToString:@"rb"]) return @"⟳";
    if ([low containsString:@"u_turn"] || [low containsString:@"uturn"]) return @"↶";
    if ([low containsString:@"exit_left"] || [low isEqualToString:@"keep_left"] || [low isEqualToString:@"kl"]) return @"↖";
    if ([low containsString:@"exit_right"] || [low isEqualToString:@"keep_right"] || [low isEqualToString:@"kr"]) return @"↗";
    if ([low containsString:@"left"] || [low isEqualToString:@"l"]) return @"←";
    if ([low containsString:@"right"] || [low isEqualToString:@"r"]) return @"→";
    if ([low containsString:@"end"] || [low containsString:@"stop"] || [low containsString:@"dest"]) return @"⚑";
    if ([low containsString:@"forward"] || [low containsString:@"straight"] || [low isEqualToString:@"s"]) return @"↑";
    // HLP numeric turn code mapping
    NSInteger code = [low integerValue];
    if ([low isEqualToString:@"0"]) return @"";
    switch (code) {
        case 1: return @"↑";
        case 2: return @"←";
        case 3: return @"→";
        case 4: return @"↖";
        case 5: return @"↗";
        case 6: return @"↶";
        case 7: return @"⟳";
        case 8: return @"⚑";
        default: break;
    }
    return @"↑";
}

+ (NSString *)vietnameseAlertForHLPCode:(NSInteger)code iconOut:(NSString **)iconOut {
    switch (code) {
        case 1: if (iconOut) *iconOut = @"camera"; return @"Camera tốc độ";
        case 2: if (iconOut) *iconOut = @"camera"; return @"Camera đèn đỏ";
        case 3: if (iconOut) *iconOut = @"police"; return @"Cảnh sát phía trước";
        case 4: if (iconOut) *iconOut = @"hazard"; return @"Tai nạn phía trước";
        case 5: if (iconOut) *iconOut = @"hazard"; return @"Nguy hiểm trên đường";
        default:
            if (code > 0) {
                if (iconOut) *iconOut = @"hazard";
                return @"Cảnh báo giao thông";
            }
            return @"";
    }
}

#pragma mark - Localhost UDP IPC Server (127.0.0.1:49721)

- (void)startUDPServer {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        CALogError(@"IPC", @"Failed to create UDP IPC socket (errno=%d)", errno);
        return;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    ioctl(fd, FIONBIO, &yes);

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(49721);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        CALogError(@"IPC", @"Failed to bind UDP IPC 127.0.0.1:49721 (errno=%d)", errno);
        close(fd);
        return;
    }

    self.udpFD = fd;
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, self.ipcQueue);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(src, ^{
        [weakSelf drainUDPSocket];
    });
    dispatch_source_set_cancel_handler(src, ^{
        if (fd >= 0) close(fd);
    });
    dispatch_resume(src);
    self.udpSource = src;
    CALogInfo(@"IPC", @"Multi-process UDP IPC listening on 127.0.0.1:49721");
}

- (void)drainUDPSocket {
    if (self.udpFD < 0) return;
    char buf[2048];
    while (1) {
        struct sockaddr_in peer;
        socklen_t peerLen = sizeof(peer);
        ssize_t n = recvfrom(self.udpFD, buf, sizeof(buf) - 1, MSG_DONTWAIT, (struct sockaddr *)&peer, &peerLen);
        if (n <= 0) break;
        buf[n] = '\0';
        NSString *msg = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
        if (!msg.length) continue;
        [self handleUDPMessage:msg fromPeer:&peer peerLen:peerLen];
    }
}

- (void)handleUDPMessage:(NSString *)msg fromPeer:(struct sockaddr_in *)peer peerLen:(socklen_t)peerLen {
    if ([msg hasPrefix:@"LOG|"]) {
        // Format: LOG|LEVEL|TAG|proc:pid|text
        NSArray<NSString *> *parts = [msg componentsSeparatedByString:@"|"];
        if (parts.count >= 5) {
            NSString *lvl = parts[1];
            NSString *tag = parts[2];
            NSString *proc = parts[3];
            NSString *body = [[parts subarrayWithRange:NSMakeRange(4, parts.count - 4)] componentsJoinedByString:@"|"];
            NSString *formatted = [NSString stringWithFormat:@"[%@] [%@] [%@] %@", lvl, tag, proc, body];
            CALogAppendExternalLine(formatted);
        }
        return;
    }

    if ([msg hasPrefix:@"PREFS?|"]) {
        NSString *bid = [msg substringFromIndex:7];
        CAPrefs *prefs = [CAPrefs shared];
        BOOL bridged = [prefs isAppBridged:bid];
        BOOL hosted = [[CACarPlayManager shared] isBundleIDHostedInCarAirThreadSafe:bid];
        BOOL freezeMap = [[CACarPlayManager shared] shouldFreezeNavBundleIDThreadSafe:bid];
        NSString *reply = [NSString stringWithFormat:@"PREFS!|enabled=%d|audioMix=%d|bridged=%d|forcePhone=%d|verbose=%d|hosted=%d|freezeMap=%d",
                           prefs.enabled ? 1 : 0,
                           prefs.audioMixEnabled ? 1 : 0,
                           bridged ? 1 : 0,
                           prefs.forcePhoneModeForNavApps ? 1 : 0,
                           prefs.verboseLogging ? 1 : 0,
                           hosted ? 1 : 0,
                           freezeMap ? 1 : 0];
        NSData *outData = [reply dataUsingEncoding:NSUTF8StringEncoding];
        if (peer && self.udpFD >= 0) {
            sendto(self.udpFD, outData.bytes, outData.length, MSG_DONTWAIT, (const struct sockaddr *)peer, peerLen);
        }
        return;
    }

    if ([msg hasPrefix:@"WAZE|"]) {
        NSString *kvBody = [msg substringFromIndex:5];
        [self parseWazeKeyValueTelemetry:kvBody];
        return;
    }

    if ([msg isEqualToString:@"KILL_MAPS"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([CACarPlayManager shared].carWorkspace) {
                [[CACarPlayManager shared].carWorkspace closeMapOrRightAppFromUserAction];
            } else {
                [[CAAppLauncher shared] closeAppCompletely:@"com.waze.iphone"];
                [[CAAppLauncher shared] closeAppCompletely:@"com.google.Maps"];
            }
        });
        return;
    }

    if ([msg hasPrefix:@"NAV_GPS|"]) {
        NSArray<NSString *> *parts = [[msg substringFromIndex:8] componentsSeparatedByString:@"|"];
        if (parts.count >= 2 && parts[0].length > 0) {
            NSString *navBid = parts[0];
            NSInteger kmh = MAX(0, [parts[1] integerValue]);
            NSString *activeMap = [CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone";
            NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
            if ([navBid isEqualToString:activeMap] || (now - self.lastWazeHookPacketAt) > 3.5) {
                CAWazeTelemetryState *next = [self.latestTelemetry copy];
                next.speedKmh = kmh;
                next.mapBundleID = [navBid isEqualToString:activeMap] ? navBid : activeMap;
                next.sourceTag = @"nav_gps";
                next.updatedAt = now;
                [self publishTelemetryState:next];
            }
        }
        return;
    }

    if ([msg hasPrefix:@"MEDIA_STATE|"]) {
        [self parseClientMediaTelemetry:[msg substringFromIndex:12]];
        return;
    }

    if ([msg hasPrefix:@"CLIENT_FULL|"]) {
        NSArray<NSString *> *parts = [[msg substringFromIndex:12] componentsSeparatedByString:@"|"];
        if (parts.count >= 2 && parts[0].length > 0) {
            NSString *bid = parts[0];
            BOOL wantFull = [parts[1] boolValue];
            dispatch_async(dispatch_get_main_queue(), ^{
                [[CACarPlayManager shared] handleClientRequestedFullscreen:wantFull forBundleID:bid];
            });
        }
        return;
    }

    if ([msg hasPrefix:@"MEDIA_WAS_PLAYING|"]) {
        NSString *bid = [msg substringFromIndex:18];
        if (bid.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[CACarPlayManager shared] noteClientMediaWasPlayingBeforeBorrow:bid];
            });
        }
        return;
    }

    if ([msg hasPrefix:@"KB_"]) {
        [self handleClientKeyboardMessage:msg];
        return;
    }

    if ([msg hasPrefix:@"CP_"]) {
        [self handleCarPlayProcessMessage:msg];
        return;
    }
}

- (void)handleClientKeyboardMessage:(NSString *)msg {
    NSArray<NSString *> *parts = [msg componentsSeparatedByString:@"|"];
    NSString *cmd = parts.firstObject ?: @"";
    if ([cmd isEqualToString:@"KB_REG"] && parts.count >= 3) {
        NSString *bid = parts[1];
        int port = [parts[2] intValue];
        if (bid.length && port > 1024 && port < 65535) {
            self.clientKeyboardPorts[bid] = @(port);
            BOOL hosted = [[CACarPlayManager shared] isBundleIDHostedInCarAirThreadSafe:bid];
            BOOL freezeMap = [[CACarPlayManager shared] shouldFreezeNavBundleIDThreadSafe:bid];
            if (hosted) {
                [self sendKeyboardCommand:@"CARAIR_HOSTED|1" toBundleID:bid];
            } else if (freezeMap) {
                [self sendKeyboardCommand:@"MAP_FREEZE|1" toBundleID:bid];
            }
        }
        return;
    }
    if ([cmd isEqualToString:@"KB_FOCUS"] && parts.count >= 3) {
        NSString *bid = parts[1];
        int port = [parts[2] intValue];
        NSString *txt = (parts.count >= 4)
            ? [[parts subarrayWithRange:NSMakeRange(3, parts.count - 3)] componentsJoinedByString:@"|"] : @"";
        if (bid.length && port > 1024 && port < 65535) {
            self.clientKeyboardPorts[bid] = @(port);
        }
        CALogInfo(@"KB", @"SpringBoard received KB_FOCUS from %@ (port=%d, textLen=%lu)", bid, port, (unsigned long)txt.length);
        dispatch_async(dispatch_get_main_queue(), ^{
            [[CACarPlayManager shared] handleClientTextInputDidFocusForBundleID:bid currentText:txt];
        });
        return;
    }
    if ([cmd isEqualToString:@"KB_TEXT"] && parts.count >= 2) {
        NSString *bid = parts[1];
        NSString *txt = (parts.count >= 3)
            ? [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@"|"] : @"";
        dispatch_async(dispatch_get_main_queue(), ^{
            [[CACarPlayManager shared] handleClientTextInputDidChangeForBundleID:bid currentText:txt];
        });
        return;
    }
    if ([cmd isEqualToString:@"KB_BLUR"] && parts.count >= 2) {
        NSString *bid = parts[1];
        CALogInfo(@"KB", @"SpringBoard received KB_BLUR from %@", bid);
        dispatch_async(dispatch_get_main_queue(), ^{
            [[CACarPlayManager shared] handleClientTextInputDidBlurForBundleID:bid];
        });
        return;
    }
}

- (void)parseClientMediaTelemetry:(NSString *)body {
    NSArray<NSString *> *parts = [body componentsSeparatedByString:@"|"];
    if (parts.count < 2) return;
    CAMediaTelemetryState *st = [[CAMediaTelemetryState alloc] init];
    st.bundleID = parts[0] ?: @"";
    st.updatedAt = [[NSDate date] timeIntervalSince1970];
    for (NSUInteger i = 1; i < parts.count; i++) {
        NSString *p = parts[i];
        if ([p hasPrefix:@"play="]) st.isPlaying = [[p substringFromIndex:5] boolValue];
        else if ([p hasPrefix:@"el="]) st.elapsedSec = MAX(0.0, [[p substringFromIndex:3] doubleValue]);
        else if ([p hasPrefix:@"dur="]) st.durationSec = MAX(0.0, [[p substringFromIndex:4] doubleValue]);
        else if ([p hasPrefix:@"title="]) st.title = [p substringFromIndex:6] ?: @"";
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        self.latestMediaTelemetry = st;
        [[CACarPlayManager shared] noteClientMediaPlaybackTelemetryActive:st.bundleID isPlaying:st.isPlaying];
        [[NSNotificationCenter defaultCenter] postNotificationName:kCAMediaTelemetryDidUpdateNotification
                                                            object:self
                                                          userInfo:@{@"state": st}];
    });
}

- (void)sendMediaCommand:(NSString *)cmd toBundleID:(NSString *)bundleID {
    if (!cmd.length) return;
    if (bundleID.length) {
        [self sendKeyboardCommand:cmd toBundleID:bundleID];
    }
    // System MediaRemote fallback for NowPlaying commands & lock-screen elapsed scrubbing (YouTube HAMPlayer / HLS)
    static Boolean (*sMRSendCmd)(unsigned int, CFDictionaryRef) = NULL;
    static void (*sMRSetElapsed)(double) = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        sMRSendCmd = (Boolean (*)(unsigned int, CFDictionaryRef))dlsym(RTLD_DEFAULT, "MRMediaRemoteSendCommand");
        sMRSetElapsed = (void (*)(double))dlsym(RTLD_DEFAULT, "MRMediaRemoteSetElapsedTime");
    });

    if ([cmd isEqualToString:@"MC_TOGGLE"] && sMRSendCmd) {
        // Only fire MediaRemote toggle if client has not registered an in-process port yet
        if (!bundleID.length || !self.clientKeyboardPorts[bundleID]) {
            sMRSendCmd(2 /* kMRTogglePlayPause */, NULL);
        }
    } else if ([cmd isEqualToString:@"MC_NEXT"] && sMRSendCmd) {
        if (!bundleID.length || !self.clientKeyboardPorts[bundleID]) {
            sMRSendCmd(4 /* kMRNextTrack */, NULL);
        }
    } else if ([cmd isEqualToString:@"MC_PREV"] && sMRSendCmd) {
        if (!bundleID.length || !self.clientKeyboardPorts[bundleID]) {
            sMRSendCmd(5 /* kMRPreviousTrack */, NULL);
        }
    } else if ([cmd hasPrefix:@"MC_SEEK|"] && sMRSetElapsed) {
        double sec = [[cmd substringFromIndex:8] doubleValue];
        if (sec >= 0.0) {
            sMRSetElapsed(sec);
        }
    }
}

- (void)sendKeyboardCommand:(NSString *)cmd toBundleID:(NSString *)bundleID {
    if (!cmd.length || !bundleID.length) return;
    dispatch_async(self.ipcQueue, ^{
        NSNumber *portNum = self.clientKeyboardPorts[bundleID];
        int port = portNum ? portNum.intValue : 0;
        if (port <= 1024 || self.udpFD < 0) return;
        struct sockaddr_in dst;
        memset(&dst, 0, sizeof(dst));
        dst.sin_family = AF_INET;
        dst.sin_port = htons((uint16_t)port);
        dst.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        NSData *d = [cmd dataUsingEncoding:NSUTF8StringEncoding];
        sendto(self.udpFD, d.bytes, d.length, MSG_DONTWAIT, (const struct sockaddr *)&dst, sizeof(dst));
    });
}

static BOOL CAParseMetricsFields(NSArray<NSString *> *parts,
                                 NSUInteger startIdx,
                                 CGRect *outContent,
                                 CGSize *outFull,
                                 BOOL *outDockRight,
                                 BOOL *outWireless,
                                 NSString **outScreenID) {
    if (parts.count < startIdx + 4) return NO;
    NSArray<NSString *> *cf = [parts[startIdx] componentsSeparatedByString:@","];
    NSArray<NSString *> *fs = [parts[startIdx + 1] componentsSeparatedByString:@","];
    if (cf.count < 4 || fs.count < 2) return NO;

    *outContent = CGRectMake(cf[0].doubleValue, cf[1].doubleValue, cf[2].doubleValue, cf[3].doubleValue);
    if (fs.count >= 4) {
        CGRect ff = CGRectMake(fs[0].doubleValue, fs[1].doubleValue, fs[2].doubleValue, fs[3].doubleValue);
        [[CACarPlayManager shared] updateCurrentFullScreenFrame:ff];
        *outFull = CGSizeMake(CGRectGetMaxX(ff), CGRectGetMaxY(ff));
    } else {
        CGRect ff = CGRectMake(0.0, 0.0, fs[0].doubleValue, fs[1].doubleValue);
        [[CACarPlayManager shared] updateCurrentFullScreenFrame:ff];
        *outFull = ff.size;
    }
    *outDockRight = parts[startIdx + 2].boolValue;
    *outWireless = parts[startIdx + 3].boolValue;
    *outScreenID = (parts.count > startIdx + 4) ? parts[startIdx + 4] : @"";
    return YES;
}

- (void)handleCarPlayProcessMessage:(NSString *)msg {
    NSArray<NSString *> *parts = [msg componentsSeparatedByString:@"|"];
    NSString *cmd = parts.firstObject ?: @"";

    dispatch_async(dispatch_get_main_queue(), ^{
        if ([cmd isEqualToString:@"CP_CONNECT"]) {
            CGRect cf = CGRectZero; CGSize fs = CGSizeZero; BOOL dr = NO, wl = NO; NSString *sid = @"";
            if (CAParseMetricsFields(parts, 1, &cf, &fs, &dr, &wl, &sid)) {
                [[CACarPlayManager shared] handleCarPlayConnectWithContentFrame:cf
                                                                 fullScreenSize:fs
                                                                      dockRight:dr
                                                                       wireless:wl
                                                                       screenID:sid];
            }
        } else if ([cmd isEqualToString:@"CP_ATTACH"]) {
            CGRect cf = CGRectZero; CGSize fs = CGSizeZero; BOOL dr = NO, wl = NO; NSString *sid = @"";
            if (CAParseMetricsFields(parts, 1, &cf, &fs, &dr, &wl, &sid)) {
                [[CACarPlayManager shared] handleCarPlayAttachWithContentFrame:cf
                                                                fullScreenSize:fs
                                                                     dockRight:dr
                                                                      wireless:wl
                                                                      screenID:sid];
            }
        } else if ([cmd isEqualToString:@"CP_SCREEN_RETURN"]) {
            CGRect cf = CGRectZero; CGSize fs = CGSizeZero; BOOL dr = NO, wl = NO; NSString *sid = @"";
            if (CAParseMetricsFields(parts, 1, &cf, &fs, &dr, &wl, &sid)) {
                [[CACarPlayManager shared] handleCarPlayScreenReturnWithContentFrame:cf
                                                                      fullScreenSize:fs
                                                                           dockRight:dr
                                                                            wireless:wl
                                                                            screenID:sid];
            }
        } else if ([cmd isEqualToString:@"CP_OPEN"] && parts.count >= 2) {
            NSString *bid = parts[1];
            CGRect cf = [CACarPlayManager shared].currentContentFrame;
            CGSize fs = [CACarPlayManager shared].currentFullScreenSize;
            BOOL dr = [CACarPlayManager shared].isDockOnRight;
            BOOL wl = [CACarPlayManager shared].isWirelessSession;
            NSString *sid = @"";
            CAParseMetricsFields(parts, 2, &cf, &fs, &dr, &wl, &sid);
            [[CACarPlayManager shared] handleCarPlayOpenBundleID:bid
                                                    contentFrame:cf
                                                  fullScreenSize:fs
                                                       dockRight:dr
                                                        wireless:wl
                                                        screenID:sid];
        } else if ([cmd isEqualToString:@"CP_OPEN_SPLIT"] && parts.count >= 2) {
            NSString *bid = parts[1];
            CGRect cf = [CACarPlayManager shared].currentContentFrame;
            CGSize fs = [CACarPlayManager shared].currentFullScreenSize;
            BOOL dr = [CACarPlayManager shared].isDockOnRight;
            BOOL wl = [CACarPlayManager shared].isWirelessSession;
            NSString *sid = @"";
            CAParseMetricsFields(parts, 2, &cf, &fs, &dr, &wl, &sid);
            [[CACarPlayManager shared] handleCarPlayOpenSplitWithBundleID:bid
                                                             contentFrame:cf
                                                           fullScreenSize:fs
                                                                dockRight:dr
                                                                 wireless:wl
                                                                 screenID:sid];
        } else if ([cmd isEqualToString:@"CP_SPLIT_TOGGLE"]) {
            CGRect cf = [CACarPlayManager shared].currentContentFrame;
            CGSize fs = [CACarPlayManager shared].currentFullScreenSize;
            BOOL dr = [CACarPlayManager shared].isDockOnRight;
            BOOL wl = [CACarPlayManager shared].isWirelessSession;
            NSString *sid = @"";
            CAParseMetricsFields(parts, 1, &cf, &fs, &dr, &wl, &sid);
            [[CACarPlayManager shared] handleCarPlayToggleSplitWithContentFrame:cf
                                                                 fullScreenSize:fs
                                                                      dockRight:dr
                                                                       wireless:wl
                                                                       screenID:sid];
        } else if ([cmd isEqualToString:@"CP_MODE_FULL"]) {
            CGRect cf = [CACarPlayManager shared].currentContentFrame;
            CGSize fs = [CACarPlayManager shared].currentFullScreenSize;
            BOOL dr = [CACarPlayManager shared].isDockOnRight;
            BOOL wl = [CACarPlayManager shared].isWirelessSession;
            NSString *sid = @"";
            CAParseMetricsFields(parts, 1, &cf, &fs, &dr, &wl, &sid);
            [[CACarPlayManager shared] handleCarPlayEnterFullWithContentFrame:cf
                                                               fullScreenSize:fs
                                                                    dockRight:dr
                                                                     wireless:wl
                                                                     screenID:sid];
        } else if ([cmd isEqualToString:@"CP_SPLIT_PICKER"]) {
            CGRect cf = [CACarPlayManager shared].currentContentFrame;
            CGSize fs = [CACarPlayManager shared].currentFullScreenSize;
            BOOL dr = [CACarPlayManager shared].isDockOnRight;
            BOOL wl = [CACarPlayManager shared].isWirelessSession;
            NSString *sid = @"";
            CAParseMetricsFields(parts, 1, &cf, &fs, &dr, &wl, &sid);
            [[CACarPlayManager shared] handleCarPlayPresentQuickPickerWithContentFrame:cf
                                                                        fullScreenSize:fs
                                                                             dockRight:dr
                                                                              wireless:wl
                                                                              screenID:sid];
        } else if ([cmd isEqualToString:@"CP_VER"] && parts.count >= 2) {
            NSString *ver = parts[1];
            int pid = (parts.count >= 3) ? [parts[2] intValue] : 0;
            [[CACarPlayManager shared] noteCarPlayProcessVersion:ver pid:pid];
        } else if ([cmd isEqualToString:@"CP_MUSIC_ALLOW"]) {
            [[CACarPlayManager shared] noteUserExplicitlyOpenedAppleMusic];
        } else if ([cmd isEqualToString:@"CP_HOME"] || [cmd isEqualToString:@"CP_HIDE"]) {
            [[CACarPlayManager shared] handleCarPlayHomeOrHide];
        } else if ([cmd isEqualToString:@"CP_UNAVAILABLE"]) {
            [[CACarPlayManager shared] handleCarPlayScreenUnavailable];
        } else if ([cmd isEqualToString:@"CP_DETACH"]) {
            [[CACarPlayManager shared] handleCarPlayDetach];
        }
    });
}

- (void)parseWazeKeyValueTelemetry:(NSString *)kvBody {
    if (!kvBody.length) return;
    NSString *activeMap = [CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone";
    // Ignore stray Waze packets whenever the user is using Google Maps or another map app!
    if (![activeMap isEqualToString:@"com.waze.iphone"] && ![activeMap.lowercaseString containsString:@"waze"]) {
        return;
    }
    NSArray<NSString *> *pairs = [kvBody componentsSeparatedByString:@"|"];
    NSMutableDictionary<NSString *, NSString *> *kv = [NSMutableDictionary dictionary];
    for (NSString *p in pairs) {
        NSRange eq = [p rangeOfString:@"="];
        if (eq.location != NSNotFound && eq.location > 0) {
            NSString *k = [p substringToIndex:eq.location];
            NSString *v = [p substringFromIndex:eq.location + 1];
            kv[k] = v;
        }
    }

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    self.lastWazeHookPacketAt = now;

    CAWazeTelemetryState *next = [self.latestTelemetry copy];
    if (kv[@"spd"]) {
        NSInteger s = [kv[@"spd"] integerValue];
        next.speedKmh = MAX(0, MIN(299, s));
    }
    if (kv[@"lim"]) {
        NSInteger l = [kv[@"lim"] integerValue];
        next.speedLimitKmh = (l > 0 && l <= 160) ? l : 0;
    }
    if (kv[@"nav"]) {
        next.isNavigating = ([kv[@"nav"] integerValue] != 0);
    }
    if (kv[@"trn"]) {
        NSString *t = kv[@"trn"];
        next.turnRawType = t;
        next.turnSymbol = [CAIPCBridge symbolForTurnToken:t];
        if (next.turnSymbol.length > 0 && !kv[@"nav"]) {
            next.isNavigating = YES;
        }
    }
    if (kv[@"dst"]) {
        NSInteger rawDst = [kv[@"dst"] integerValue];
        next.turnDistanceM = (rawDst >= 0 && rawDst <= 500000) ? rawDst : -1;
    }
    if (kv[@"st"]) {
        next.streetName = kv[@"st"];
    }
    if (kv[@"eta"]) {
        next.etaText = kv[@"eta"];
    }
    if (kv[@"alr"]) {
        next.alertTitle = kv[@"alr"];
        NSString *lowAlr = next.alertTitle.lowercaseString;
        if ([lowAlr containsString:@"cam"] || [lowAlr containsString:@"speed"] || [lowAlr containsString:@"red_light"]) {
            next.alertIconType = @"camera";
        } else if ([lowAlr containsString:@"police"] || [lowAlr containsString:@"cảnh sát"] || [lowAlr containsString:@"csgt"]) {
            next.alertIconType = @"police";
        } else if (next.alertTitle.length > 0) {
            next.alertIconType = @"hazard";
        } else {
            next.alertIconType = @"";
        }
    }
    if (kv[@"alrD"]) {
        next.alertDistanceM = [kv[@"alrD"] integerValue];
    }
    // Auto-expire stale alerts after 14 seconds if no new alert packet keeps them alive
    if (!kv[@"alr"] && next.alertTitle.length > 0 && (now - next.updatedAt) > 14.0) {
        next.alertTitle = @"";
        next.alertIconType = @"";
        next.alertDistanceM = -1;
    }
    next.sourceTag = kv[@"src"] ?: @"waze";
    next.mapBundleID = @"com.waze.iphone";
    next.updatedAt = now;

    [self publishTelemetryState:next];
}

- (void)publishTelemetryState:(CAWazeTelemetryState *)next {
    BOOL limitChanged = (next.speedLimitKmh != self.lastLoggedLimit);
    BOOL alertChanged = (next.alertTitle.length > 0 && ![next.alertTitle isEqualToString:(self.lastLoggedAlert ?: @"")]);
    if (limitChanged || alertChanged) {
        self.lastLoggedLimit = next.speedLimitKmh;
        self.lastLoggedAlert = next.alertTitle;
        CALogInfo(@"WAZE", @"Telemetry update [%@]: speed=%ld km/h, limit=%ld km/h, turn=%@ (%ld m), street='%@', alert='%@' (%ld m)",
                  next.sourceTag,
                  (long)next.speedKmh,
                  (long)next.speedLimitKmh,
                  next.turnSymbol ?: @"-",
                  (long)next.turnDistanceM,
                  next.streetName ?: @"",
                  next.alertTitle ?: @"",
                  (long)next.alertDistanceM);
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        self.latestTelemetry = next;
        [[NSNotificationCenter defaultCenter] postNotificationName:kCAWazeTelemetryDidUpdateNotification
                                                            object:self
                                                          userInfo:@{@"state": next}];
    });
}

- (void)ingestSimulatedSpeed:(NSInteger)speedKmh
                       limit:(NSInteger)limitKmh
                        turn:(NSString *)turn
                    distance:(NSInteger)distM
                      street:(NSString *)street
                       alert:(NSString *)alertTitle {
    CAWazeTelemetryState *next = [self.latestTelemetry copy];
    next.speedKmh = MAX(0, speedKmh);
    next.speedLimitKmh = MAX(0, limitKmh);
    next.turnRawType = turn ?: @"";
    next.turnSymbol = [CAIPCBridge symbolForTurnToken:turn];
    next.turnDistanceM = distM;
    next.isNavigating = (next.turnSymbol.length > 0 || distM >= 0);
    next.streetName = street ?: @"";
    next.alertTitle = alertTitle ?: @"";
    next.alertIconType = [alertTitle.lowercaseString containsString:@"cam"] ? @"camera" : (alertTitle.length ? @"hazard" : @"");
    next.alertDistanceM = alertTitle.length ? MAX(distM, 150) : -1;
    next.sourceTag = @"demo";
    next.updatedAt = [[NSDate date] timeIntervalSince1970];
    self.lastWazeHookPacketAt = next.updatedAt;
    [self publishTelemetryState:next];
}

#pragma mark - Localhost HLP/1 WebSocket Server (127.0.0.1:49722/hlp for WazeMod HUD Link)

- (void)startHLPWebSocketServer {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return;
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    ioctl(fd, FIONBIO, &yes);

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(49722);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 || listen(fd, 4) < 0) {
        CALogWarn(@"IPC", @"HLP/1 WebSocket port 49722 unavailable (errno=%d)", errno);
        close(fd);
        return;
    }

    self.wsListenFD = fd;
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, self.ipcQueue);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(src, ^{
        [weakSelf acceptWebSocketClients];
    });
    dispatch_source_set_cancel_handler(src, ^{
        if (fd >= 0) close(fd);
    });
    dispatch_resume(src);
    self.wsListenSource = src;
    CALogInfo(@"IPC", @"WazeMod HLP/1 WebSocket receiver ready on ws://127.0.0.1:49722/hlp");
}

- (void)acceptWebSocketClients {
    if (self.wsListenFD < 0) return;
    while (1) {
        struct sockaddr_in cli;
        socklen_t cliLen = sizeof(cli);
        int cfd = accept(self.wsListenFD, (struct sockaddr *)&cli, &cliLen);
        if (cfd < 0) break;

        int one = 1;
        ioctl(cfd, FIONBIO, &one);

        NSNumber *key = @(cfd);
        [self.wsClientFDs addObject:key];
        __block BOOL handshakeDone = NO;
        NSMutableData *rxBuf = [NSMutableData data];
        __weak typeof(self) weakSelf = self;

        dispatch_source_t csrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)cfd, 0, self.ipcQueue);
        dispatch_source_set_event_handler(csrc, ^{
            uint8_t tmp[2048];
            ssize_t r = recv(cfd, tmp, sizeof(tmp), MSG_DONTWAIT);
            if (r <= 0) {
                [weakSelf closeWebSocketClient:cfd];
                return;
            }
            [rxBuf appendBytes:tmp length:(NSUInteger)r];
            if (!handshakeDone) {
                NSString *req = [[NSString alloc] initWithData:rxBuf encoding:NSUTF8StringEncoding];
                NSRange endHdr = [req rangeOfString:@"\r\n\r\n"];
                if (endHdr.location != NSNotFound) {
                    handshakeDone = [weakSelf completeWebSocketHandshakeOnFD:cfd requestHeader:req];
                    NSUInteger consumed = endHdr.location + 4;
                    if (rxBuf.length > consumed) {
                        [rxBuf replaceBytesInRange:NSMakeRange(0, consumed) withBytes:NULL length:0];
                    } else {
                        [rxBuf setLength:0];
                    }
                }
            }
            if (handshakeDone && rxBuf.length >= 2) {
                [weakSelf consumeWebSocketFramesFromBuffer:rxBuf clientFD:cfd];
            }
        });
        dispatch_source_set_cancel_handler(csrc, ^{
            close(cfd);
        });
        self.wsClientSources[key] = csrc;
        dispatch_resume(csrc);
    }
}

- (void)closeWebSocketClient:(int)cfd {
    NSNumber *key = @(cfd);
    dispatch_source_t src = self.wsClientSources[key];
    [self.wsClientSources removeObjectForKey:key];
    [self.wsClientFDs removeObject:key];
    if (src) {
        dispatch_source_cancel(src);
    } else if (cfd >= 0) {
        close(cfd);
    }
}

- (BOOL)completeWebSocketHandshakeOnFD:(int)cfd requestHeader:(NSString *)req {
    NSString *wsKey = nil;
    for (NSString *line in [req componentsSeparatedByString:@"\r\n"]) {
        if ([line.lowercaseString hasPrefix:@"sec-websocket-key:"]) {
            wsKey = [[line substringFromIndex:18] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            break;
        }
    }
    if (!wsKey.length) return NO;

    NSString *magic = [wsKey stringByAppendingString:@"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"];
    NSData *mData = [magic dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(mData.bytes, (CC_LONG)mData.length, digest);
    NSString *accept = [[NSData dataWithBytes:digest length:CC_SHA1_DIGEST_LENGTH] base64EncodedStringWithOptions:0];

    NSString *resp = [NSString stringWithFormat:
                      @"HTTP/1.1 101 Switching Protocols\r\n"
                      @"Upgrade: websocket\r\n"
                      @"Connection: Upgrade\r\n"
                      @"Sec-WebSocket-Accept: %@\r\n"
                      @"Sec-WebSocket-Protocol: hlp.v1\r\n\r\n", accept];
    NSData *rData = [resp dataUsingEncoding:NSUTF8StringEncoding];
    send(cfd, rData.bytes, rData.length, 0);
    CALogInfo(@"WAZE", @"WazeMod HLP/1 WebSocket client connected on localhost:49722");
    return YES;
}

- (void)sendWebSocketText:(NSString *)text toFD:(int)cfd {
    NSData *payload = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!payload) return;
    NSMutableData *frame = [NSMutableData dataWithCapacity:payload.length + 10];
    uint8_t b0 = 0x81; // FIN + Text frame
    [frame appendBytes:&b0 length:1];
    if (payload.length < 126) {
        uint8_t len = (uint8_t)payload.length;
        [frame appendBytes:&len length:1];
    } else {
        uint8_t len16 = 126;
        uint16_t ext = htons((uint16_t)payload.length);
        [frame appendBytes:&len16 length:1];
        [frame appendBytes:&ext length:2];
    }
    [frame appendData:payload];
    send(cfd, frame.bytes, frame.length, 0);
}

- (void)consumeWebSocketFramesFromBuffer:(NSMutableData *)buf clientFD:(int)cfd {
    while (buf.length >= 2) {
        const uint8_t *bytes = (const uint8_t *)buf.bytes;
        uint8_t opcode = bytes[0] & 0x0F;
        BOOL masked = (bytes[1] & 0x80) != 0;
        uint64_t payloadLen = bytes[1] & 0x7F;
        NSUInteger offset = 2;

        if (payloadLen == 126) {
            if (buf.length < 4) return;
            payloadLen = ((uint64_t)bytes[2] << 8) | bytes[3];
            offset = 4;
        } else if (payloadLen == 127) {
            if (buf.length < 10) return;
            payloadLen = 0;
            for (int i = 0; i < 8; i++) payloadLen = (payloadLen << 8) | bytes[2 + i];
            offset = 10;
        }

        uint8_t maskKey[4] = {0, 0, 0, 0};
        if (masked) {
            if (buf.length < offset + 4) return;
            memcpy(maskKey, bytes + offset, 4);
            offset += 4;
        }
        if (buf.length < offset + payloadLen) return;

        NSMutableData *payload = [NSMutableData dataWithLength:(NSUInteger)payloadLen];
        uint8_t *dst = (uint8_t *)payload.mutableBytes;
        for (NSUInteger i = 0; i < (NSUInteger)payloadLen; i++) {
            dst[i] = bytes[offset + i] ^ (masked ? maskKey[i & 3] : 0);
        }
        [buf replaceBytesInRange:NSMakeRange(0, offset + (NSUInteger)payloadLen) withBytes:NULL length:0];

        if (opcode == 0x8) {
            [self closeWebSocketClient:cfd];
            return;
        } else if (opcode == 0x1) {
            NSString *jsonStr = [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
            if (jsonStr.length) {
                [self handleHLPJSONMessage:jsonStr clientFD:cfd];
            }
        }
    }
}

- (void)handleHLPJSONMessage:(NSString *)jsonStr clientFD:(int)cfd {
    NSData *d = [jsonStr dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return;

    NSString *type = obj[@"t"];
    if ([type isEqualToString:@"hi"]) {
        NSString *devReply = @"{\"v\":1,\"t\":\"dev\",\"proto\":1,\"rate\":4,\"want\":[\"spd\",\"lim\",\"over\",\"nav\",\"trn\",\"dst\",\"st\",\"eta\",\"alr\",\"alrD\"]}";
        [self sendWebSocketText:devReply toFD:cfd];
        return;
    }
    if ([type isEqualToString:@"ping"]) {
        [self sendWebSocketText:@"{\"v\":1,\"t\":\"pong\"}" toFD:cfd];
        return;
    }
    if ([type isEqualToString:@"s"]) {
        NSString *activeMap = [CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone";
        if (![activeMap isEqualToString:@"com.waze.iphone"] && ![activeMap.lowercaseString containsString:@"waze"]) {
            return;
        }
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        self.lastWazeHookPacketAt = now;
        CAWazeTelemetryState *next = [self.latestTelemetry copy];
        if (obj[@"spd"]) next.speedKmh = MAX(0, [obj[@"spd"] integerValue]);
        if (obj[@"lim"]) next.speedLimitKmh = MAX(0, [obj[@"lim"] integerValue]);
        if (obj[@"nav"]) next.isNavigating = ([obj[@"nav"] integerValue] != 0);
        if (obj[@"trn"]) {
            NSString *tok = [NSString stringWithFormat:@"%@", obj[@"trn"]];
            next.turnRawType = tok;
            next.turnSymbol = [CAIPCBridge symbolForTurnToken:tok];
        }
        if (obj[@"dst"]) next.turnDistanceM = [obj[@"dst"] integerValue];
        if ([obj[@"st"] isKindOfClass:[NSString class]]) next.streetName = obj[@"st"];
        if ([obj[@"eta"] isKindOfClass:[NSString class]]) next.etaText = obj[@"eta"];
        if (obj[@"alr"]) {
            NSString *icon = @"";
            next.alertTitle = [CAIPCBridge vietnameseAlertForHLPCode:[obj[@"alr"] integerValue] iconOut:&icon];
            next.alertIconType = icon;
        }
        if (obj[@"alrD"]) next.alertDistanceM = [obj[@"alrD"] integerValue];
        next.sourceTag = @"hlp";
        next.mapBundleID = @"com.waze.iphone";
        next.updatedAt = now;
        [self publishTelemetryState:next];
    }
}

#pragma mark - SpringBoard CoreLocation GPS Fallback

- (void)setGPSFallbackActive:(BOOL)active {
    // On iOS 16.7.12, SpringBoard does not hold locationd entitlement; speed & limits are fed cleanly by
    // CarAirClient's universal CLLocationManager + Waze hooks (NAV_GPS / WAZE) with zero dead SpringBoard XPC churn!
    self.gpsActive = active;
}

- (void)locationManager:(__unused CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    CLLocation *loc = locations.lastObject;
    if (!loc) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    // Yield completely whenever Waze hook or HLP/1 packet arrived within last 4.5s, and throttle GPS fallback to <= 1Hz
    if ((now - self.lastWazeHookPacketAt) < 4.5) return;
    if ((now - self.lastGPSPublishAt) < 0.95) return;
    self.lastGPSPublishAt = now;

    NSInteger kmh = (loc.speed >= 0.0) ? (NSInteger)lround(loc.speed * 3.6) : 0;
    if (kmh == self.latestTelemetry.speedKmh && [self.latestTelemetry.sourceTag isEqualToString:@"gps"]) {
        return;
    }
    CAWazeTelemetryState *next = [self.latestTelemetry copy];
    next.speedKmh = kmh;
    next.sourceTag = @"gps";
    next.updatedAt = now;
    [self publishTelemetryState:next];
}

@end
