#import "CAHeadUnitServer.h"
#import "CACarPlayManager.h"
#import "CACinemaControlBarView.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CAWazeBubbleView.h"
#import "CAPrefs.h"
#import "CALogger.h"
#import <QuartzCore/QuartzCore.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <fcntl.h>
#include <unistd.h>

static const uint16_t kCAHeadUnitTCPPort = 49731;
static const CGFloat kCAHeadUnitStageW = 960.0;
static const CGFloat kCAHeadUnitStageH = 540.0;
static const CGFloat kCAHeadUnitDockW  = 56.0;
#define kCAHeadUnitMetricsStr @"56.0,0.0,904.0,540.0|960.0,540.0|0|1|HEADUNIT_USB_SIM"

@interface CAHeadUnitServer ()
@property (nonatomic, strong) dispatch_queue_t serverQueue;
@property (nonatomic, strong) dispatch_source_t listenSource;
@property (nonatomic, assign) int listenFD;
@property (nonatomic, strong) CAWazeBubbleView *renderBubble;
@property (nonatomic, assign) int lastKnownCarPlayAppPID;
@property (nonatomic, assign) NSTimeInterval lastCarPlayLaunchAttemptAt;
@property (nonatomic, copy) NSArray<NSDictionary *> *cachedHomeHitBoxes;
@end

@implementation CAHeadUnitServer

+ (instancetype)shared {
    static CAHeadUnitServer *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[CAHeadUnitServer alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _serverQueue = dispatch_queue_create("com.carair.headunit.tcp", DISPATCH_QUEUE_SERIAL);
        _listenFD = -1;
    }
    return self;
}

- (void)start {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) {
            CALogError(@"IPC", @"CAHeadUnitServer socket() failed");
            return;
        }
        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
        ioctl(fd, FIONBIO, &yes);

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(kCAHeadUnitTCPPort);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 || listen(fd, 16) < 0) {
            CALogError(@"IPC", @"CAHeadUnitServer bind/listen(49731) failed");
            close(fd);
            return;
        }

        self.listenFD = fd;
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, self.serverQueue);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(src, ^{
            [weakSelf acceptPendingConnections];
        });
        dispatch_source_set_cancel_handler(src, ^{
            if (fd >= 0) close(fd);
        });
        dispatch_resume(src);
        self.listenSource = src;
        CALogInfo(@"IPC", @"USB CarPlay Head-Unit Server listening on 127.0.0.1:%u (off-screen GPU stream)", kCAHeadUnitTCPPort);
    });
}

#pragma mark - Ensure Real com.apple.CarPlayApp Process Is Running & Linked

- (int)runningCarPlayAppPID {
    Class pmCls = NSClassFromString(@"FBProcessManager");
    if (pmCls && [pmCls respondsToSelector:@selector(sharedInstance)]) {
        NSArray<FBProcess *> *procs = [[pmCls sharedInstance] processesForBundleIdentifier:@"com.apple.CarPlayApp"];
        for (FBProcess *p in procs) {
            if (p.isRunning && p.pid > 0) {
                self.lastKnownCarPlayAppPID = p.pid;
                return p.pid;
            }
        }
    }
    return self.lastKnownCarPlayAppPID;
}

- (void)ensureCarPlayAppProcessLaunchedAndHandshaken {
    if (![CACarPlayManager shared].carWorkspace) {
        [self sendCommandViaCarPlayApp:[@"HELLO|" stringByAppendingString:kCAHeadUnitMetricsStr]];
    }
}

- (BOOL)sendCommandViaCarPlayApp:(NSString *)simSubcommand {
    int cpPid = [self runningCarPlayAppPID];
    BOOL gotAck = NO;
    if (cpPid > 0) {
        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd >= 0) {
            struct timeval tv;
            tv.tv_sec = 0;
            tv.tv_usec = 60000; // 60ms fast loopback check when CarPlay.app is running
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

            struct sockaddr_in addr;
            memset(&addr, 0, sizeof(addr));
            addr.sin_family = AF_INET;
            addr.sin_port = htons(49723);
            addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

            NSString *pkt = [NSString stringWithFormat:@"HU_SIM|%@", simSubcommand];
            NSData *d = [pkt dataUsingEncoding:NSUTF8StringEncoding];
            sendto(fd, d.bytes, d.length, 0, (const struct sockaddr *)&addr, sizeof(addr));

            char buf[256];
            ssize_t n = recvfrom(fd, buf, sizeof(buf) - 1, 0, NULL, NULL);
            if (n > 0) {
                buf[n] = '\0';
                NSString *ack = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
                if ([ack hasPrefix:@"HU_OK|pid="]) {
                    self.lastKnownCarPlayAppPID = [[[ack substringFromIndex:10] componentsSeparatedByString:@"|"].firstObject intValue];
                    gotAck = YES;
                }
            }
            close(fd);
        }
    }

    if (gotAck) return YES;

    // Fallback if com.apple.CarPlayApp is asleep (no physical car plugged in and launchd hasn't woken it yet):
    // execute directly on CACarPlayManager so the USB PC Head-Unit NEVER drops a single click!
    CGRect cf = CGRectMake(kCAHeadUnitDockW, 0, kCAHeadUnitStageW - kCAHeadUnitDockW, kCAHeadUnitStageH);
    CGSize fs = CGSizeMake(kCAHeadUnitStageW, kCAHeadUnitStageH);
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([simSubcommand hasPrefix:@"HELLO"]) {
            [[CACarPlayManager shared] handleCarPlayAttachWithContentFrame:cf
                                                            fullScreenSize:fs
                                                                 dockRight:NO
                                                                  wireless:YES
                                                                  screenID:@"HEADUNIT_USB_SIM"];
        } else if ([simSubcommand hasPrefix:@"TAP_SPLIT"]) {
            [[CACarPlayManager shared] handleCarPlayToggleSplitWithContentFrame:cf
                                                                 fullScreenSize:fs
                                                                      dockRight:NO
                                                                       wireless:YES
                                                                       screenID:@"HEADUNIT_USB_SIM"];
        } else if ([simSubcommand hasPrefix:@"TAP_FULL"]) {
            [[CACarPlayManager shared] handleCarPlayEnterFullWithContentFrame:cf
                                                               fullScreenSize:fs
                                                                    dockRight:NO
                                                                     wireless:YES
                                                                     screenID:@"HEADUNIT_USB_SIM"];
        } else if ([simSubcommand hasPrefix:@"TAP_PICKER"]) {
            [[CACarPlayManager shared] handleCarPlayPresentQuickPickerWithContentFrame:cf
                                                                        fullScreenSize:fs
                                                                             dockRight:NO
                                                                              wireless:YES
                                                                              screenID:@"HEADUNIT_USB_SIM"];
        } else if ([simSubcommand hasPrefix:@"OPEN_SPLIT|"]) {
            NSArray<NSString *> *parts = [simSubcommand componentsSeparatedByString:@"|"];
            if (parts.count >= 2 && [parts[1] length] > 0) {
                [[CACarPlayManager shared] handleCarPlayOpenSplitWithBundleID:parts[1]
                                                                 contentFrame:cf
                                                               fullScreenSize:fs
                                                                    dockRight:NO
                                                                     wireless:YES
                                                                     screenID:@"HEADUNIT_USB_SIM"];
            }
        } else if ([simSubcommand hasPrefix:@"TAP_HOME"]) {
            [[CACarPlayManager shared] handleCarPlayHomeOrHide];
        } else if ([simSubcommand hasPrefix:@"TAP_ICON|"]) {
            NSArray<NSString *> *parts = [simSubcommand componentsSeparatedByString:@"|"];
            if (parts.count >= 2 && [parts[1] length] > 0) {
                [[CACarPlayManager shared] handleCarPlayOpenBundleID:parts[1]
                                                        contentFrame:cf
                                                      fullScreenSize:fs
                                                           dockRight:NO
                                                            wireless:YES
                                                            screenID:@"HEADUNIT_USB_SIM"];
            }
        }
    });
    return YES;
}

#pragma mark - Off-Screen GPU FBSceneSnapshot Compositor (1280x720 @ 2x JPEG, Zero UI on iPhone Screen!)

- (UIImage *)snapshotImageForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return nil;
    FBScene *scene = [[CAAppLauncher shared] existingPhoneSceneForBundleID:bundleID];
    if (!scene || !scene.isValid) return nil;
    @try {
        if ([scene respondsToSelector:@selector(createSnapshot)]) {
            FBSceneSnapshot *snap = [scene createSnapshot];
            if (snap && [snap respondsToSelector:@selector(capture)]) {
                [snap capture];
            }
            if (snap && [snap respondsToSelector:@selector(CGImage)]) {
                CGImageRef cg = [snap CGImage];
                if (cg) {
                    return [UIImage imageWithCGImage:cg scale:2.0 orientation:UIImageOrientationUp];
                }
            }
        }
    } @catch (NSException *e) {
        CALogWarn(@"SCENE", @"FBSceneSnapshot(%@) exception: %@", bundleID, e);
    }
    return nil;
}

- (void)drawAppPaneInContext:(CGContextRef)ctx
                        rect:(CGRect)paneRect
                    bundleID:(NSString *)bundleID
                cornerRadius:(CGFloat)cornerRadius
                    zoomMult:(CGFloat)zoomMult {
    UIBezierPath *clipPath = (cornerRadius > 0.1)
        ? [UIBezierPath bezierPathWithRoundedRect:paneRect cornerRadius:cornerRadius]
        : [UIBezierPath bezierPathWithRect:paneRect];
    CGContextSaveGState(ctx);
    [clipPath addClip];

    [[UIColor colorWithRed:0.04 green:0.05 blue:0.07 alpha:1.0] setFill];
    UIRectFill(paneRect);

    UIImage *snapImg = [self snapshotImageForBundleID:bundleID];
    if (snapImg && snapImg.size.width > 10 && snapImg.size.height > 10) {
        CGFloat scaleW = paneRect.size.width / snapImg.size.width;
        CGFloat scaleH = paneRect.size.height / snapImg.size.height;
        CGFloat s = MIN(scaleW, scaleH);
        CGFloat drawW = snapImg.size.width * s;
        CGFloat drawH = snapImg.size.height * s;
        CGRect drawRect = CGRectMake(paneRect.origin.x + (paneRect.size.width - drawW) * 0.5,
                                     paneRect.origin.y + (paneRect.size.height - drawH) * 0.5,
                                     drawW, drawH);
        [snapImg drawInRect:drawRect];
    } else {
        UIImage *icon = [[CAAppLauncher shared] iconForBundleID:bundleID];
        if (icon) {
            CGRect ir = CGRectMake(CGRectGetMidX(paneRect) - 26.0, CGRectGetMidY(paneRect) - 42.0, 52.0, 52.0);
            UIBezierPath *ip = [UIBezierPath bezierPathWithRoundedRect:ir cornerRadius:12.0];
            CGContextSaveGState(ctx);
            [ip addClip];
            [icon drawInRect:ir];
            CGContextRestoreGState(ctx);
        }
        NSString *name = [[CAAppLauncher shared] displayNameForBundleID:bundleID];
        NSString *txt = [NSString stringWithFormat:@"Đang mở %@...", name];
        NSDictionary *attrs = @{
            NSFontAttributeName : [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName : [UIColor colorWithWhite:0.86 alpha:1.0]
        };
        CGSize ts = [txt sizeWithAttributes:attrs];
        [txt drawAtPoint:CGPointMake(CGRectGetMidX(paneRect) - ts.width * 0.5, CGRectGetMidY(paneRect) + 18.0)
          withAttributes:attrs];
    }
    CGContextRestoreGState(ctx);
}

- (NSData *)renderHeadUnitJPEGFrameOnMainThread {
    CGFloat W = kCAHeadUnitStageW;
    CGFloat H = kCAHeadUnitStageH;
    CGFloat dockW = kCAHeadUnitDockW;

    UIGraphicsImageRendererFormat *fmt = [[UIGraphicsImageRendererFormat alloc] init];
    fmt.scale = 2.0; // 1280 x 720 crisp CarPlay HD output!
    fmt.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(W, H) format:fmt];

    CACarPlayManager *cpm = [CACarPlayManager shared];
    CASplitWorkspaceViewController *ws = cpm.carWorkspace;
    BOOL overlayVis = cpm.isOverlayVisible && (ws != nil);
    BOOL cinemaFull = overlayVis && (ws.mode == CAWorkspaceModeSingleApp) && ws.isCinemaFullscreenActive;
    CGFloat wsOriginX = cinemaFull ? 0.0 : dockW;
    CGFloat wsWidth = cinemaFull ? W : (W - dockW);

    // Keep workspace layout geometry in sync with Full-Screen (960x540) vs normal Left-Dock layout (904x540)
    if (overlayVis && ws.isViewLoaded) {
        CGRect desiredWsFrame = CGRectMake(0, 0, wsWidth, H);
        if (!CGRectEqualToRect(ws.view.frame, desiredWsFrame)) {
            ws.view.frame = desiredWsFrame;
            [ws.view setNeedsLayout];
            [ws.view layoutIfNeeded];
        }
    }

    BOOL bubbleShouldShow = [[CAPrefs shared] shouldShowBubbleForOverlayVisible:overlayVis
                                                                  workspaceMode:(ws ? (NSInteger)ws.mode : 0)
                                                                 singleBundleID:(ws ? ws.activeSingleBundleID : nil)];
    if (cinemaFull && [CAPrefs shared].bubbleDisplayMode == 1) {
        bubbleShouldShow = NO;
    }
    if (bubbleShouldShow) {
        if (!self.renderBubble) {
            self.renderBubble = [[CAWazeBubbleView alloc] initWithFrame:CGRectMake(0, 0, 132, 48)];
            self.renderBubble.dockOnRightEdge = YES;
        }
        self.renderBubble.suppressedByWorkspaceMode = NO;
        self.renderBubble.hidden = NO;
        [self.renderBubble applyTelemetry:[CAIPCBridge shared].latestTelemetry];
    } else if (self.renderBubble) {
        self.renderBubble.suppressedByWorkspaceMode = YES;
        self.renderBubble.hidden = YES;
    }

    NSMutableArray<NSDictionary *> *hitBoxes = [NSMutableArray array];

    UIImage *frameImg = [renderer imageWithActions:^(UIGraphicsImageRendererContext *rctx) {
        CGContextRef ctx = rctx.CGContext;

        // CarPlay Dark Titanium Wallpaper Gradient
        [[UIColor colorWithRed:0.05 green:0.07 blue:0.10 alpha:1.0] setFill];
        UIRectFill(CGRectMake(0, 0, W, H));

        if (!overlayVis || ws.mode == CAWorkspaceModeHomeGrid) {
            // Clean VinFast VF8 CarPlay Home Grid between Left OEM Dock and Right CarAir Menu
            NSArray<CAAppEntry *> *apps = [[CAAppLauncher shared] bridgedAppEntries];
            NSUInteger cols = 5;
            CGFloat padX = 24.0;
            CGFloat cellW = (wsWidth - padX * 2.0) / (CGFloat)cols;
            CGFloat cellH = floor((H - 44.0) * 0.5);
            for (NSUInteger i = 0; i < MIN(apps.count, (NSUInteger)10); i++) {
                CAAppEntry *app = apps[i];
                NSUInteger r = i / cols;
                NSUInteger c = i % cols;
                CGFloat cx = wsOriginX + padX + c * cellW + cellW * 0.5;
                CGFloat cy = 28.0 + r * cellH;
                CGRect iconRect = CGRectMake(cx - 38.0, cy + 16.0, 76.0, 76.0);
                UIBezierPath *ip = [UIBezierPath bezierPathWithRoundedRect:iconRect cornerRadius:17.0];
                CGContextSaveGState(ctx);
                [ip addClip];
                if (app.icon) {
                    [app.icon drawInRect:iconRect];
                } else {
                    [[UIColor darkGrayColor] setFill];
                    UIRectFill(iconRect);
                }
                CGContextRestoreGState(ctx);

                NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
                ps.alignment = NSTextAlignmentCenter;
                ps.lineBreakMode = NSLineBreakByTruncatingTail;
                [app.displayName drawInRect:CGRectMake(cx - cellW * 0.46, cy + 100.0, cellW * 0.92, 22.0)
                             withAttributes:@{
                    NSFontAttributeName : [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold],
                    NSForegroundColorAttributeName : [UIColor whiteColor],
                    NSParagraphStyleAttributeName : ps
                }];
                [hitBoxes addObject:@{
                    @"type" : @"icon",
                    @"bid"  : app.bundleID ?: @"",
                    @"rect" : [NSValue valueWithCGRect:CGRectInset(iconRect, -12, -12)]
                }];
            }
        } else if (ws.mode == CAWorkspaceModeSingleApp) {
            if (cinemaFull) {
                CGRect fullCinemaRect = CGRectMake(0.0, 0.0, W, H);
                [self drawAppPaneInContext:ctx rect:fullCinemaRect bundleID:ws.activeSingleBundleID cornerRadius:0.0 zoomMult:1.0];
                [hitBoxes addObject:@{ @"type" : @"cinema_canvas", @"rect" : [NSValue valueWithCGRect:fullCinemaRect] }];
            } else {
                CGRect singleRect = CGRectMake(wsOriginX + 2.0, 2.0, wsWidth - 4.0, H - 4.0);
                [self drawAppPaneInContext:ctx rect:singleRect bundleID:ws.activeSingleBundleID cornerRadius:10.0 zoomMult:1.0];
            }
        } else {
            // Pure Split-Screen (Left App + Right Map) between Left OEM Dock and Right CarAir Menu
            CGFloat ratio = [CAPrefs shared].splitRatio;
            if (ratio < 0.25 || ratio > 0.75) ratio = 0.50;
            CGFloat divW = 10.0;
            CGFloat availW = wsWidth - 6.0 - divW;
            CGFloat leftW = floor(availW * ratio);
            CGFloat rightW = availW - leftW;

            CGRect leftRect = CGRectMake(wsOriginX + 3.0, 3.0, leftW, H - 6.0);
            CGRect divRect  = CGRectMake(CGRectGetMaxX(leftRect), 3.0, divW, H - 6.0);
            CGRect rightRect = CGRectMake(CGRectGetMaxX(divRect), 3.0, rightW, H - 6.0);

            [self drawAppPaneInContext:ctx rect:leftRect bundleID:ws.leftBundleID cornerRadius:10.0 zoomMult:1.0];
            [self drawAppPaneInContext:ctx rect:rightRect bundleID:ws.rightBundleID cornerRadius:10.0 zoomMult:1.0];

            CGRect grabBar = CGRectMake(CGRectGetMidX(divRect) - 2.0, H * 0.5 - 24.0, 4.0, 48.0);
            UIBezierPath *gp = [UIBezierPath bezierPathWithRoundedRect:grabBar cornerRadius:2.0];
            [[UIColor colorWithWhite:1.0 alpha:0.46] setFill];
            [gp fill];

            [hitBoxes addObject:@{
                @"type" : @"divider",
                @"rect" : [NSValue valueWithCGRect:CGRectInset(divRect, -10.0, 0.0)]
            }];
        }

        // Composite interactive overlays (Full-Screen persistent Back button + Playback Bar, Quick Sheet, or On-Car Touch Keyboard)
        if (overlayVis && ws && ws.isViewLoaded) {
            if (cinemaFull && ws.cinemaControlBar && !ws.cinemaControlBar.hidden) {
                [ws.cinemaControlBar layoutWithinWorkspaceBounds:CGRectMake(0, 0, W, H)];
                CGContextSaveGState(ctx);
                [ws.cinemaControlBar.layer renderInContext:ctx];
                CGContextRestoreGState(ctx);

                UIView *backBtn = [ws.cinemaControlBar valueForKey:@"persistentBackBtn"];
                if (backBtn && !backBtn.hidden) {
                    [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:CGRectInset(backBtn.frame, -8.0, -8.0)] }];
                }
                if (ws.cinemaControlBar.isHudExpanded) {
                    UIView *hudCard = [ws.cinemaControlBar valueForKey:@"hudCard"];
                    if (hudCard && !hudCard.hidden) {
                        [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:hudCard.frame] }];
                    }
                    UIView *stripCard = [ws.cinemaControlBar valueForKey:@"appStripCard"];
                    if (stripCard && !stripCard.hidden && stripCard.alpha > 0.05) {
                        [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:stripCard.frame] }];
                    }
                } else {
                    UIView *wakePill = [ws.cinemaControlBar valueForKey:@"wakeHandlePill"];
                    if (wakePill && !wakePill.hidden) {
                        [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:CGRectInset(wakePill.frame, -20.0, -12.0)] }];
                    }
                }
            }

            UIView *pickerView = [ws valueForKey:@"pickerBackdrop"];
            UIView *kbView = [ws valueForKey:@"onCarKeyboard"];
            if (kbView && !kbView.hidden && ws.isOnCarKeyboardVisible) {
                CGContextSaveGState(ctx);
                CGContextTranslateCTM(ctx, wsOriginX + kbView.frame.origin.x, kbView.frame.origin.y);
                [kbView.layer renderInContext:ctx];
                CGContextRestoreGState(ctx);
                [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:CGRectOffset(kbView.frame, wsOriginX, 0.0)] }];
            }
            if (pickerView && !pickerView.hidden && pickerView.superview) {
                CGContextSaveGState(ctx);
                CGContextTranslateCTM(ctx, wsOriginX, 0.0);
                [pickerView.layer renderInContext:ctx];
                CGContextRestoreGState(ctx);
                [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:CGRectMake(wsOriginX, 0, wsWidth, H)] }];
            }
        }

        // Left-Hand Apple CarPlay OEM Dock + Right-Hand CarAir Menu Bar (1 Màn / 2 Màn / Full / App / Xe)
        // Both are covered cleanly when user explicitly taps Full-Screen!
        if (!cinemaFull) {
            // 1. Left-Hand OEM CarPlay Status Bar / Dock (matches VinFast VF8 dockRight=0!)
            CGRect dockRect = CGRectMake(0, 0, dockW, H);
            [[UIColor colorWithRed:0.11 green:0.12 blue:0.15 alpha:0.98] setFill];
            UIRectFill(dockRect);
            [[UIColor colorWithWhite:1.0 alpha:0.14] setFill];
            UIRectFill(CGRectMake(dockW - 1.0, 0, 1.0, H));

            NSDateFormatter *df = [[NSDateFormatter alloc] init];
            df.dateFormat = @"HH:mm";
            NSString *timeStr = [df stringFromDate:[NSDate date]];
            NSMutableParagraphStyle *dps = [[NSMutableParagraphStyle alloc] init];
            dps.alignment = NSTextAlignmentCenter;
            [timeStr drawInRect:CGRectMake(2, 10, dockW - 4, 18) withAttributes:@{
                NSFontAttributeName : [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightBold],
                NSForegroundColorAttributeName : [UIColor whiteColor],
                NSParagraphStyleAttributeName : dps
            }];
            [@"5G • WIFI" drawInRect:CGRectMake(2, 27, dockW - 4, 11) withAttributes:@{
                NSFontAttributeName : [UIFont systemFontOfSize:8.0 weight:UIFontWeightBold],
                NSForegroundColorAttributeName : [UIColor colorWithRed:0.35 green:0.95 blue:0.70 alpha:0.9],
                NSParagraphStyleAttributeName : dps
            }];

            NSString *dockMapBid = (ws ? [ws preferredMapBundleID] : [CAPrefs shared].preferredMapBundleID) ?: @"com.waze.iphone";
            NSArray<NSString *> *dockBids = @[
                [CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube",
                dockMapBid
            ];
            for (NSUInteger i = 0; i < dockBids.count; i++) {
                NSString *bid = dockBids[i];
                CGRect ir = CGRectMake((dockW - 38.0) * 0.5, 48.0 + i * 48.0, 38.0, 38.0);
                UIImage *ic = [[CAAppLauncher shared] iconForBundleID:bid];
                if (ic) {
                    UIBezierPath *ip = [UIBezierPath bezierPathWithRoundedRect:ir cornerRadius:9.0];
                    CGContextSaveGState(ctx);
                    [ip addClip];
                    [ic drawInRect:ir];
                    CGContextRestoreGState(ctx);
                }
                [hitBoxes addObject:@{ @"type" : @"icon", @"bid" : bid, @"rect" : [NSValue valueWithCGRect:ir] }];
            }

            // Compact ⛶ Full button right above App + ▢1/◫2 buttons ONLY when in 1-Screen normal mode!
            BOOL showLeftFullBtn = overlayVis && (ws.mode == CAWorkspaceModeSingleApp) && !cinemaFull;
            if (showLeftFullBtn) {
                CGRect dockFullR = CGRectMake((dockW - 40.0) * 0.5, H - 168.0, 40.0, 30.0);
                UIBezierPath *dfp = [UIBezierPath bezierPathWithRoundedRect:dockFullR cornerRadius:8.0];
                [[UIColor colorWithRed:0.82 green:0.16 blue:0.22 alpha:0.94] setFill];
                [dfp fill];
                [[UIColor colorWithRed:1.0 green:0.52 blue:0.54 alpha:0.75] setStroke];
                dfp.lineWidth = 1.0;
                [dfp stroke];
                [@"⛶" drawInRect:CGRectOffset(dockFullR, 0, 5) withAttributes:@{
                    NSFontAttributeName : [UIFont systemFontOfSize:15.5 weight:UIFontWeightBold],
                    NSForegroundColorAttributeName : [UIColor whiteColor],
                    NSParagraphStyleAttributeName : dps
                }];
                [hitBoxes addObject:@{ @"type" : @"full", @"rect" : [NSValue valueWithCGRect:dockFullR] }];
            }

            // 1-Tap "App" button on Left Dock -> opens On-Car Màn 1 / Màn 2 / Map / Ratio Picker!
            CGRect dockPickerR = CGRectMake((dockW - 40.0) * 0.5, H - 132.0, 40.0, 31.0);
            UIBezierPath *dpp = [UIBezierPath bezierPathWithRoundedRect:dockPickerR cornerRadius:8.5];
            [[UIColor colorWithRed:0.16 green:0.26 blue:0.44 alpha:0.94] setFill];
            [dpp fill];
            [[UIColor colorWithRed:0.48 green:0.72 blue:1.0 alpha:0.55] setStroke];
            dpp.lineWidth = 1.0;
            [dpp stroke];
            [@"App" drawInRect:CGRectOffset(dockPickerR, 0, 8) withAttributes:@{
                NSFontAttributeName : [UIFont systemFontOfSize:11.5 weight:UIFontWeightHeavy],
                NSForegroundColorAttributeName : [UIColor whiteColor],
                NSParagraphStyleAttributeName : dps
            }];
            [hitBoxes addObject:@{ @"type" : @"picker", @"rect" : [NSValue valueWithCGRect:dockPickerR] }];

            // Dynamic 1-Tap "▢ 1" (in 2-Screen) / "◫ 2" (in 1-Screen or Home) Green button!
            CGRect dockSplitR = CGRectMake((dockW - 40.0) * 0.5, H - 94.0, 40.0, 36.0);
            BOOL splitOn = overlayVis && (ws.mode == CAWorkspaceModeSplitScreen);
            UIBezierPath *dsp = [UIBezierPath bezierPathWithRoundedRect:dockSplitR cornerRadius:9.5];
            [(splitOn ? [UIColor colorWithRed:0.12 green:0.74 blue:0.40 alpha:1.0]
                      : [UIColor colorWithRed:0.12 green:0.58 blue:0.35 alpha:0.90]) setFill];
            [dsp fill];
            NSString *splitLbl = splitOn ? @"▢ 1" : @"◫ 2";
            [splitLbl drawInRect:CGRectOffset(dockSplitR, 0, 10) withAttributes:@{
                NSFontAttributeName : [UIFont systemFontOfSize:12.5 weight:UIFontWeightHeavy],
                NSForegroundColorAttributeName : [UIColor whiteColor],
                NSParagraphStyleAttributeName : dps
            }];
            [hitBoxes addObject:@{ @"type" : @"split", @"rect" : [NSValue valueWithCGRect:dockSplitR] }];

            CGRect dockHomeR = CGRectMake((dockW - 40.0) * 0.5, H - 50.0, 40.0, 38.0);
            UIBezierPath *dhp = [UIBezierPath bezierPathWithRoundedRect:dockHomeR cornerRadius:10.0];
            [[UIColor colorWithWhite:1.0 alpha:0.16] setFill];
            [dhp fill];
            [@"◉" drawInRect:CGRectOffset(dockHomeR, 0, 7) withAttributes:@{
                NSFontAttributeName : [UIFont systemFontOfSize:19.0 weight:UIFontWeightBold],
                NSForegroundColorAttributeName : [UIColor whiteColor],
                NSParagraphStyleAttributeName : dps
            }];
            [hitBoxes addObject:@{ @"type" : @"home", @"rect" : [NSValue valueWithCGRect:dockHomeR] }];
        }

        // Floating Speed / Limit / Turn Bubble
        if (bubbleShouldShow && self.renderBubble) {
            CGSize bSize = [self.renderBubble preferredUnscaledSize];
            CGFloat bScale = [CAPrefs shared].wazeBubbleScale;
            CGPoint bCenter;
            if ([CAPrefs shared].wazeBubbleNormX >= 0.0 && [CAPrefs shared].wazeBubbleNormY >= 0.0) {
                bCenter = CGPointMake([CAPrefs shared].wazeBubbleNormX * W, [CAPrefs shared].wazeBubbleNormY * H);
            } else if ([CAPrefs shared].wazeBubbleStyle == 1) {
                bCenter = CGPointMake(dockW + 34.0, 196.0);
            } else {
                bCenter = CGPointMake(wsOriginX + wsWidth * 0.50, H - 34.0);
            }
            CGFloat hw = (bSize.width * bScale) * 0.5 + 4.0;
            CGFloat hh = (bSize.height * bScale) * 0.5 + 4.0;
            bCenter.x = MAX(hw, MIN(W - hw, bCenter.x));
            bCenter.y = MAX(hh, MIN(H - hh, bCenter.y));

            self.renderBubble.transform = CGAffineTransformIdentity;
            self.renderBubble.frame = CGRectMake(0, 0, bSize.width, bSize.height);
            [self.renderBubble setNeedsLayout];
            [self.renderBubble layoutIfNeeded];

            CGContextSaveGState(ctx);
            CGContextTranslateCTM(ctx, bCenter.x - (bSize.width * bScale) * 0.5, bCenter.y - (bSize.height * bScale) * 0.5);
            CGContextScaleCTM(ctx, bScale, bScale);
            [self.renderBubble.layer renderInContext:ctx];
            CGContextRestoreGState(ctx);

            CGRect bubHit = CGRectMake(bCenter.x - hw, bCenter.y - hh, hw * 2.0, hh * 2.0);
            [hitBoxes addObject:@{ @"type" : @"bubble", @"rect" : [NSValue valueWithCGRect:bubHit] }];
        }
    }];

    self.cachedHomeHitBoxes = hitBoxes;
    return UIImageJPEGRepresentation(frameImg, 0.82);
}

#pragma mark - HTTP / JSON / Touch Control Endpoints on 127.0.0.1:49731

static BOOL CASendAllBytes(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t rem = len;
    while (rem > 0) {
        ssize_t w = send(fd, p, rem, 0);
        if (w <= 0) return NO;
        p += w;
        rem -= (size_t)w;
    }
    return YES;
}

- (void)acceptPendingConnections {
    while (self.listenFD >= 0) {
        struct sockaddr_in clientAddr;
        socklen_t len = sizeof(clientAddr);
        int cfd = accept(self.listenFD, (struct sockaddr *)&clientAddr, &len);
        if (cfd < 0) break;

        // CRITICAL ON DARWIN/BSD: accepted sockets inherit SS_NBIO from listenFD!
        // Clear non-blocking mode via ioctl(FIONBIO, 0) so recv() honors SO_RCVTIMEO and send() delivers full JPEGs!
        int zero = 0;
        ioctl(cfd, FIONBIO, &zero);
        int one = 1;
        setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
        setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
        struct timeval tv;
        tv.tv_sec = 4;
        tv.tv_usec = 0;
        setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        dispatch_async(self.serverQueue, ^{
            [self handleClientSocket:cfd];
        });
    }
}

static NSDictionary<NSString *, NSString *> *CAParseQueryParams(NSString *query) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    for (NSString *pair in [query componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location != NSNotFound) {
            NSString *k = [[pair substringToIndex:eq.location] stringByRemovingPercentEncoding] ?: @"";
            NSString *v = [[pair substringFromIndex:eq.location + 1] stringByRemovingPercentEncoding] ?: @"";
            if (k.length) d[k] = v;
        }
    }
    return d;
}

- (void)handleTapAtPoint:(CGPoint)pt doubleTap:(BOOL)isDouble {
    NSArray<NSDictionary *> *boxes = [self.cachedHomeHitBoxes copy];
    for (NSDictionary *b in [boxes reverseObjectEnumerator]) {
        CGRect r = [b[@"rect"] CGRectValue];
        if (CGRectContainsPoint(r, pt)) {
            NSString *type = b[@"type"];
            if ([type isEqualToString:@"ws_overlay"]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    CASplitWorkspaceViewController *ws = [CACarPlayManager shared].carWorkspace;
                    if (!ws || !ws.view) return;
                    BOOL cinemaFull = (ws.mode == CAWorkspaceModeSingleApp && ws.isCinemaFullscreenActive);
                    CGPoint wsPt = CGPointMake(pt.x - (cinemaFull ? 0.0 : kCAHeadUnitDockW), pt.y);
                    UIView *hit = [ws.view hitTest:wsPt withEvent:nil];
                    while (hit && ![hit isKindOfClass:[UIControl class]] && hit != ws.view) {
                        hit = hit.superview;
                    }
                    if ([hit isKindOfClass:[UISegmentedControl class]]) {
                        UISegmentedControl *seg = (UISegmentedControl *)hit;
                        CGPoint local = [ws.view convertPoint:wsPt toView:seg];
                        NSInteger count = MAX((NSInteger)seg.numberOfSegments, 1);
                        NSInteger idx = MIN(count - 1, MAX(0, (NSInteger)floor((local.x / MAX(seg.bounds.size.width, 1.0)) * count)));
                        seg.selectedSegmentIndex = idx;
                        [seg sendActionsForControlEvents:UIControlEventValueChanged];
                    } else if ([hit isKindOfClass:[UISlider class]]) {
                        UISlider *sl = (UISlider *)hit;
                        CGPoint local = [ws.view convertPoint:wsPt toView:sl];
                        float frac = (float)MIN(1.0, MAX(0.0, local.x / MAX(sl.bounds.size.width, 1.0)));
                        sl.value = sl.minimumValue + frac * (sl.maximumValue - sl.minimumValue);
                        [sl sendActionsForControlEvents:UIControlEventTouchDown];
                        [sl sendActionsForControlEvents:UIControlEventValueChanged];
                        [sl sendActionsForControlEvents:UIControlEventTouchUpInside];
                    } else if ([hit isKindOfClass:[UIControl class]]) {
                        [(UIControl *)hit sendActionsForControlEvents:UIControlEventTouchUpInside];
                    }
                });
                return;
            } else if ([type isEqualToString:@"cinema_canvas"]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    CASplitWorkspaceViewController *ws = [CACarPlayManager shared].carWorkspace;
                    if (ws && ws.isCinemaFullscreenActive && ws.cinemaControlBar && !ws.cinemaControlBar.isHudExpanded) {
                        [ws.cinemaControlBar revealControlsAndResetAutoHideTimer];
                    }
                });
                return;
            } else if ([type isEqualToString:@"bubble"]) {
                if (isDouble) {
                    NSInteger next = ([CAPrefs shared].wazeBubbleStyle == 1) ? 0 : 1;
                    [[CAPrefs shared] updateValue:@(-1.0) forKey:@"wazeBubbleNormX"];
                    [[CAPrefs shared] updateValue:@(-1.0) forKey:@"wazeBubbleNormY"];
                    [[CAPrefs shared] updateValue:@(next) forKey:@"wazeBubbleStyle"];
                } else {
                    [self sendCommandViaCarPlayApp:[@"TAP_SPLIT|" stringByAppendingString:kCAHeadUnitMetricsStr]];
                }
                return;
            } else if ([type isEqualToString:@"full"]) {
                [self sendCommandViaCarPlayApp:[@"TAP_FULL|" stringByAppendingString:kCAHeadUnitMetricsStr]];
                return;
            } else if ([type isEqualToString:@"picker"]) {
                [self sendCommandViaCarPlayApp:[@"TAP_PICKER|" stringByAppendingString:kCAHeadUnitMetricsStr]];
                return;
            } else if ([type isEqualToString:@"split"]) {
                [self sendCommandViaCarPlayApp:[@"TAP_SPLIT|" stringByAppendingString:kCAHeadUnitMetricsStr]];
                return;
            } else if ([type isEqualToString:@"home"]) {
                [self sendCommandViaCarPlayApp:@"TAP_HOME"];
                return;
            } else if ([type isEqualToString:@"icon"]) {
                NSString *bid = b[@"bid"];
                if (bid.length) {
                    [self sendCommandViaCarPlayApp:[NSString stringWithFormat:@"TAP_ICON|%@|%@", bid, kCAHeadUnitMetricsStr]];
                }
                return;
            } else if ([type isEqualToString:@"divider"]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (isDouble) {
                        [[CACarPlayManager shared].carWorkspace swapSplitPanes];
                    } else {
                        [[CACarPlayManager shared].carWorkspace presentInlineAppPickerMenu];
                    }
                });
                return;
            }
        }
    }
}

- (void)handleClientSocket:(int)cfd {
    char buf[2048];
    ssize_t n = recv(cfd, buf, sizeof(buf) - 1, 0);
    if (n <= 0) {
        close(cfd);
        return;
    }
    buf[n] = '\0';
    NSString *req = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    NSString *firstLine = [[req componentsSeparatedByString:@"\r\n"] firstObject] ?: @"";
    NSArray<NSString *> *tokens = [firstLine componentsSeparatedByString:@" "];
    NSString *rawPath = (tokens.count >= 2) ? tokens[1] : @"/";

    NSString *path = rawPath;
    NSString *query = @"";
    NSRange qRange = [rawPath rangeOfString:@"?"];
    if (qRange.location != NSNotFound) {
        path = [rawPath substringToIndex:qRange.location];
        query = [rawPath substringFromIndex:qRange.location + 1];
    }
    NSDictionary<NSString *, NSString *> *params = CAParseQueryParams(query);

    [self ensureCarPlayAppProcessLaunchedAndHandshaken];

    if ([path isEqualToString:@"/frame.jpg"]) {
        __block NSData *jpg = nil;
        dispatch_sync(dispatch_get_main_queue(), ^{
            jpg = [self renderHeadUnitJPEGFrameOnMainThread];
        });
        if (!jpg) jpg = [NSData data];
        NSString *hdr = [NSString stringWithFormat:
                         @"HTTP/1.1 200 OK\r\n"
                         @"Content-Type: image/jpeg\r\n"
                         @"Content-Length: %lu\r\n"
                         @"Cache-Control: no-store\r\n"
                         @"Connection: close\r\n\r\n",
                         (unsigned long)jpg.length];
        NSData *hdrData = [hdr dataUsingEncoding:NSUTF8StringEncoding];
        CASendAllBytes(cfd, hdrData.bytes, hdrData.length);
        if (jpg.length) CASendAllBytes(cfd, jpg.bytes, jpg.length);
        close(cfd);
        return;
    }

    if ([path isEqualToString:@"/cmd"]) {
        NSString *act = params[@"action"] ?: @"";
        if ([act isEqualToString:@"tap"]) {
            CGFloat x = [params[@"x"] doubleValue];
            CGFloat y = [params[@"y"] doubleValue];
            BOOL dbl = [params[@"dbl"] boolValue];
            [self handleTapAtPoint:CGPointMake(x, y) doubleTap:dbl];
        } else if ([act isEqualToString:@"split"]) {
            [self sendCommandViaCarPlayApp:[@"TAP_SPLIT|" stringByAppendingString:kCAHeadUnitMetricsStr]];
        } else if ([act isEqualToString:@"picker"]) {
            [self sendCommandViaCarPlayApp:[@"TAP_PICKER|" stringByAppendingString:kCAHeadUnitMetricsStr]];
        } else if ([act isEqualToString:@"keyboard"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[CACarPlayManager shared].carWorkspace toggleManualOnCarKeyboard];
            });
        } else if ([act isEqualToString:@"map"] && params[@"bid"].length) {
            NSString *mbid = params[@"bid"];
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([CACarPlayManager shared].carWorkspace) {
                    [[CACarPlayManager shared].carWorkspace selectAndApplyPreferredMapBundleID:mbid];
                } else {
                    [[CAPrefs shared] selectPreferredMapBundleID:mbid];
                }
            });
        } else if ([act isEqualToString:@"home"]) {
            [self sendCommandViaCarPlayApp:@"TAP_HOME"];
        } else if ([act isEqualToString:@"open"] && params[@"bid"].length) {
            [self sendCommandViaCarPlayApp:[NSString stringWithFormat:@"TAP_ICON|%@|%@", params[@"bid"], kCAHeadUnitMetricsStr]];
        } else if ([act isEqualToString:@"single"]) {
            NSString *bid = params[@"bid"].length ? params[@"bid"] : ([CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube");
            [self sendCommandViaCarPlayApp:[NSString stringWithFormat:@"TAP_ICON|%@|%@", bid, kCAHeadUnitMetricsStr]];
        } else if ([act isEqualToString:@"full"]) {
            [self sendCommandViaCarPlayApp:[@"TAP_FULL|" stringByAppendingString:kCAHeadUnitMetricsStr]];
        } else if ([act isEqualToString:@"back"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                CASplitWorkspaceViewController *ws = [CACarPlayManager shared].carWorkspace;
                if (ws && ws.isCinemaFullscreenActive) {
                    [ws setCinemaFullscreenActive:NO animated:NO];
                }
            });
        } else if ([act isEqualToString:@"cinema"]) {
            NSString *cbid = params[@"bid"];
            CGRect cf = CGRectMake(kCAHeadUnitDockW, 0, kCAHeadUnitStageW - kCAHeadUnitDockW, kCAHeadUnitStageH);
            CGSize fs = CGSizeMake(kCAHeadUnitStageW, kCAHeadUnitStageH);
            dispatch_async(dispatch_get_main_queue(), ^{
                CACarPlayManager *cpm = [CACarPlayManager shared];
                if (!cpm.carWorkspace || !cpm.isOverlayVisible) {
                    NSString *initialBid = cbid.length ? cbid : ([CAPrefs shared].preferredCinemaBundleID ?: @"com.google.ios.youtube");
                    [cpm handleCarPlayOpenBundleID:initialBid
                                      contentFrame:cf
                                    fullScreenSize:fs
                                         dockRight:NO
                                          wireless:YES
                                          screenID:@"HEADUNIT_USB_SIM"];
                }
                if (cbid.length) {
                    [[CAPrefs shared] selectPreferredCinemaBundleID:cbid];
                }
                NSString *targetBid = cbid.length ? cbid : (cpm.carWorkspace.activeSingleBundleID.length
                    ? cpm.carWorkspace.activeSingleBundleID
                    : ([CAPrefs shared].preferredCinemaBundleID ?: @"com.google.ios.youtube"));
                [cpm.carWorkspace openCinemaFullscreenWithApp:targetBid];
            });
        } else if ([act isEqualToString:@"cinema_toggle"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                CASplitWorkspaceViewController *ws = [CACarPlayManager shared].carWorkspace;
                if (ws && ws.mode == CAWorkspaceModeSingleApp) {
                    [ws setCinemaFullscreenActive:!ws.isCinemaFullscreenActive animated:NO];
                }
            });
        } else if ([act isEqualToString:@"cinema_zoom"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[CACarPlayManager shared].carWorkspace cycleCinemaZoomMode];
            });
        } else if ([act isEqualToString:@"cinema_bar"]) {
            BOOL show = params[@"show"] ? [params[@"show"] boolValue] : YES;
            dispatch_async(dispatch_get_main_queue(), ^{
                CACinemaControlBarView *bar = [CACarPlayManager shared].carWorkspace.cinemaControlBar;
                if (bar) {
                    if (show) [bar revealControlsAndResetAutoHideTimer];
                    else [bar collapseControlsToWakeHandleAnimated:NO];
                }
            });
        } else if ([act isEqualToString:@"media_cmd"] && params[@"c"].length) {
            NSString *mc = params[@"c"];
            dispatch_async(dispatch_get_main_queue(), ^{
                NSString *targetBid = [CACarPlayManager shared].carWorkspace.activeSingleBundleID;
                [[CAIPCBridge shared] sendMediaCommand:mc toBundleID:targetBid];
            });
        } else if ([act isEqualToString:@"swap"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[CACarPlayManager shared].carWorkspace swapSplitPanes];
            });
        } else if ([act isEqualToString:@"ratio"] && params[@"v"].length) {
            double r = [params[@"v"] doubleValue];
            if (r >= 0.25 && r <= 0.75) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[CAPrefs shared] updateValue:@(r) forKey:@"splitRatio"];
                    [[CACarPlayManager shared].carWorkspace applySplitRatio:r animated:NO];
                });
            }
        } else if ([act isEqualToString:@"bubble_mode"] && params[@"m"].length) {
            NSInteger m = [params[@"m"] integerValue];
            if (m >= 0 && m <= 2) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[CAPrefs shared] updateValue:@(m) forKey:@"bubbleDisplayMode"];
                });
            }
        } else if ([act isEqualToString:@"kill_maps"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([CACarPlayManager shared].carWorkspace) {
                    [[CACarPlayManager shared].carWorkspace closeMapOrRightAppFromUserAction];
                } else {
                    [[CAAppLauncher shared] closeAppCompletely:@"com.waze.iphone"];
                    [[CAAppLauncher shared] closeAppCompletely:@"com.google.Maps"];
                }
            });
        } else if ([act isEqualToString:@"camera_borrow"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[CACarPlayManager shared] handleCarPlayScreenUnavailable];
            });
        } else if ([act isEqualToString:@"camera_return"]) {
            CGRect cf = CGRectMake(0, 0, kCAHeadUnitStageW - kCAHeadUnitDockW, kCAHeadUnitStageH);
            CGSize fs = CGSizeMake(kCAHeadUnitStageW, kCAHeadUnitStageH);
            dispatch_async(dispatch_get_main_queue(), ^{
                [[CACarPlayManager shared] handleCarPlayScreenReturnWithContentFrame:cf
                                                                      fullScreenSize:fs
                                                                           dockRight:YES
                                                                            wireless:YES
                                                                            screenID:@"HEADUNIT_USB_SIM"];
            });
        } else if ([act isEqualToString:@"bubble_style"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSInteger next = ([CAPrefs shared].wazeBubbleStyle == 1) ? 0 : 1;
                [[CAPrefs shared] saveBubbleNormalizedPositionX:-1.0 y:-1.0];
                [[CAPrefs shared] updateValue:@(next) forKey:@"wazeBubbleStyle"];
            });
        } else if ([act isEqualToString:@"sim_gps"]) {
            NSInteger spd = [params[@"spd"] integerValue];
            NSString *mbid = params[@"bid"].length ? params[@"bid"] : ([CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone");
            int s = socket(AF_INET, SOCK_DGRAM, 0);
            if (s >= 0) {
                struct sockaddr_in dst;
                memset(&dst, 0, sizeof(dst));
                dst.sin_family = AF_INET;
                dst.sin_port = htons(49721);
                dst.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
                NSString *pkt = [NSString stringWithFormat:@"NAV_GPS|%@|%ld", mbid, (long)spd];
                NSData *d = [pkt dataUsingEncoding:NSUTF8StringEncoding];
                sendto(s, d.bytes, d.length, 0, (const struct sockaddr *)&dst, sizeof(dst));
                close(s);
            }
        } else if ([act isEqualToString:@"yt_watch"] && params[@"v"].length) {
            NSString *vid = params[@"v"];
            NSString *urlCmd = [NSString stringWithFormat:@"YT_OPEN_URL|youtube://www.youtube.com/watch?v=%@", vid];
            dispatch_async(dispatch_get_main_queue(), ^{
                [[CAIPCBridge shared] sendKeyboardCommand:urlCmd toBundleID:@"com.google.ios.youtube"];
            });
        } else if ([act isEqualToString:@"bubble_move"]) {
            double nx = [params[@"nx"] doubleValue];
            double ny = [params[@"ny"] doubleValue];
            if (nx >= 0.0 && nx <= 1.0 && ny >= 0.0 && ny <= 1.0) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[CAPrefs shared] saveBubbleNormalizedPositionX:nx y:ny];
                });
            }
        }
    }

    // Default /status.json response
    __block NSDictionary *statusDict = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        CACarPlayManager *cpm = [CACarPlayManager shared];
        CASplitWorkspaceViewController *ws = cpm.carWorkspace;
        CAWazeTelemetryState *wz = [CAIPCBridge shared].latestTelemetry;
        CAMediaTelemetryState *mt = [CAIPCBridge shared].latestMediaTelemetry;
        int cpPid = [self runningCarPlayAppPID];
        NSMutableArray *appsArr = [NSMutableArray array];
        for (CAAppEntry *e in [[CAAppLauncher shared] bridgedAppEntries]) {
            [appsArr addObject:@{ @"bid" : e.bundleID ?: @"", @"name" : e.displayName ?: @"" }];
        }
        BOOL cinemaFull = (cpm.isOverlayVisible && ws != nil && ws.mode == CAWorkspaceModeSingleApp && ws.isCinemaFullscreenActive);
        BOOL bubVis = [[CAPrefs shared] shouldShowBubbleForOverlayVisible:(cpm.isOverlayVisible && ws != nil)
                                                            workspaceMode:(ws ? (NSInteger)ws.mode : 0)
                                                           singleBundleID:(ws ? ws.activeSingleBundleID : nil)];
        if (cinemaFull && [CAPrefs shared].bubbleDisplayMode == 1) {
            bubVis = NO;
        }
        statusDict = @{
            @"version" : @"2.5.3",
        @"youtubeIpadMode" : @(ws ? [ws isYouTubeIPadLayoutCurrentlyActive] : NO),
            @"springBoardPid" : @(getpid()),
            @"carPlayAppPid" : @(cpPid),
            @"overlayVisible" : @(cpm.isOverlayVisible),
            @"externalCarConnected" : @(cpm.isConnectedToExternalCarPlay),
            @"wireless" : @(cpm.isWirelessSession),
            @"mode" : @(ws ? (NSInteger)ws.mode : 0),
            @"singleApp" : ws.activeSingleBundleID ?: @"",
            @"cinemaActive" : @(cinemaFull),
            @"leftFullBtnVisible" : @(cpm.isOverlayVisible && ws != nil && ws.mode == CAWorkspaceModeSingleApp && !cinemaFull),
            @"rightMenuVisible" : @NO,
            @"cinemaZoom" : @(ws ? ws.cinemaZoomMode : [CAPrefs shared].defaultCinemaZoomMode),
            @"cinemaBarExpanded" : @((ws && ws.cinemaControlBar) ? ws.cinemaControlBar.isHudExpanded : NO),
            @"preferredCinemaApp" : [CAPrefs shared].preferredCinemaBundleID ?: @"com.google.ios.youtube",
            @"mediaPlaying" : @(mt ? mt.isPlaying : NO),
            @"mediaElapsed" : @(mt ? mt.elapsedSec : 0.0),
            @"mediaDuration" : @(mt ? mt.durationSec : 0.0),
            @"mediaTitle" : (mt && mt.title.length) ? mt.title : @"",
            @"leftApp" : ws.leftBundleID ?: ([CAPrefs shared].leftBundleID ?: @""),
            @"rightApp" : ws.rightBundleID ?: ([CAPrefs shared].rightBundleID ?: @""),
            @"preferredMap" : [CAPrefs shared].preferredMapBundleID ?: @"",
            @"bubbleMode" : @([CAPrefs shared].bubbleDisplayMode),
            @"bubbleVisible" : @(bubVis),
            @"wazeRunning" : @([[CAAppLauncher shared] isProcessRunningForBundleID:@"com.waze.iphone"]),
            @"gmapsRunning" : @([[CAAppLauncher shared] isProcessRunningForBundleID:@"com.google.Maps"]),
            @"youtubeRunning" : @([[CAAppLauncher shared] isProcessRunningForBundleID:@"com.google.ios.youtube"]),
            @"keyboardVisible" : @(ws ? ws.isOnCarKeyboardVisible : NO),
            @"stageW" : @(kCAHeadUnitStageW),
            @"stageH" : @(kCAHeadUnitStageH),
            @"dockW" : @(kCAHeadUnitDockW),
            @"splitRatio" : @([CAPrefs shared].splitRatio),
            @"wazeSpeed" : @(wz ? wz.speedKmh : 0),
            @"wazeLimit" : @(wz ? wz.speedLimitKmh : 0),
            @"wazeStreet" : wz.streetName ?: @"",
            @"wazeAlert" : wz.alertTitle ?: @"",
            @"bridgedApps" : appsArr
        };
    });

    NSData *json = [NSJSONSerialization dataWithJSONObject:(statusDict ?: @{}) options:0 error:nil] ?: [NSData data];
    NSString *hdr = [NSString stringWithFormat:
                     @"HTTP/1.1 200 OK\r\n"
                     @"Content-Type: application/json; charset=utf-8\r\n"
                     @"Access-Control-Allow-Origin: *\r\n"
                     @"Content-Length: %lu\r\n"
                     @"Connection: close\r\n\r\n",
                     (unsigned long)json.length];
    NSData *hdrData = [hdr dataUsingEncoding:NSUTF8StringEncoding];
    CASendAllBytes(cfd, hdrData.bytes, hdrData.length);
    if (json.length) CASendAllBytes(cfd, json.bytes, json.length);
    close(cfd);
}

@end
