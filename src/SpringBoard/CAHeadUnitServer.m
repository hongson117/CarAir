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
static const CGFloat kCAHeadUnitDockW  = 58.0;
#define kCAHeadUnitMetricsStr @"0.0,0.0,902.0,540.0|960.0,540.0|1|1|HEADUNIT_USB_SIM"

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
    CGRect cf = CGRectMake(0, 0, kCAHeadUnitStageW - kCAHeadUnitDockW, kCAHeadUnitStageH);
    CGSize fs = CGSizeMake(kCAHeadUnitStageW, kCAHeadUnitStageH);
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([simSubcommand hasPrefix:@"HELLO"]) {
            [[CACarPlayManager shared] handleCarPlayAttachWithContentFrame:cf
                                                            fullScreenSize:fs
                                                                 dockRight:YES
                                                                  wireless:YES
                                                                  screenID:@"HEADUNIT_USB_SIM"];
        } else if ([simSubcommand hasPrefix:@"TAP_SPLIT"]) {
            [[CACarPlayManager shared] handleCarPlayToggleSplitWithContentFrame:cf
                                                                 fullScreenSize:fs
                                                                      dockRight:YES
                                                                       wireless:YES
                                                                       screenID:@"HEADUNIT_USB_SIM"];
        } else if ([simSubcommand hasPrefix:@"TAP_PICKER"]) {
            [[CACarPlayManager shared] handleCarPlayPresentQuickPickerWithContentFrame:cf
                                                                        fullScreenSize:fs
                                                                             dockRight:YES
                                                                              wireless:YES
                                                                              screenID:@"HEADUNIT_USB_SIM"];
        } else if ([simSubcommand hasPrefix:@"OPEN_SPLIT|"]) {
            NSArray<NSString *> *parts = [simSubcommand componentsSeparatedByString:@"|"];
            if (parts.count >= 2 && [parts[1] length] > 0) {
                [[CACarPlayManager shared] handleCarPlayOpenSplitWithBundleID:parts[1]
                                                                 contentFrame:cf
                                                               fullScreenSize:fs
                                                                    dockRight:YES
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
                                                           dockRight:YES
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
        CGFloat s = MAX(scaleW, scaleH) * MAX(zoomMult, 1.0);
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
    CGFloat contentW = W - dockW;

    UIGraphicsImageRendererFormat *fmt = [[UIGraphicsImageRendererFormat alloc] init];
    fmt.scale = 2.0; // 1280 x 720 crisp CarPlay HD output!
    fmt.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(W, H) format:fmt];

    CACarPlayManager *cpm = [CACarPlayManager shared];
    CASplitWorkspaceViewController *ws = cpm.carWorkspace;
    BOOL overlayVis = cpm.isOverlayVisible && (ws != nil);
    BOOL cinemaFull = overlayVis && (ws.mode == CAWorkspaceModeSingleApp) && ws.isCinemaFullscreenActive;

    // Keep workspace layout geometry in sync with Full-Max (960x540) vs normal Dock-aware (902x540)
    if (overlayVis && ws.isViewLoaded) {
        CGRect desiredWsFrame = cinemaFull ? CGRectMake(0, 0, W, H) : CGRectMake(0, 0, contentW, H);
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
            // Clean OEM / VinFast VF8 CarPlay Home Grid (pure icons only, zero banner clutter!)
            NSArray<CAAppEntry *> *apps = [[CAAppLauncher shared] bridgedAppEntries];
            NSUInteger cols = 5;
            CGFloat padX = 28.0;
            CGFloat cellW = (contentW - padX * 2.0) / (CGFloat)cols;
            CGFloat cellH = floor((H - 44.0) * 0.5);
            for (NSUInteger i = 0; i < MIN(apps.count, (NSUInteger)10); i++) {
                CAAppEntry *app = apps[i];
                NSUInteger r = i / cols;
                NSUInteger c = i % cols;
                CGFloat cx = padX + c * cellW + cellW * 0.5;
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
                CGFloat zm = 1.0;
                if (ws.cinemaZoomMode == 1) zm = 1.15;
                else if (ws.cinemaZoomMode == 2) zm = 1.28;
                CGRect fullCinemaRect = CGRectMake(0.0, 0.0, W, H);
                [self drawAppPaneInContext:ctx rect:fullCinemaRect bundleID:ws.activeSingleBundleID cornerRadius:0.0 zoomMult:zm];
                [hitBoxes addObject:@{ @"type" : @"cinema_canvas", @"rect" : [NSValue valueWithCGRect:fullCinemaRect] }];
            } else {
                CGRect singleRect = CGRectMake(3.0, 3.0, contentW - 6.0, H - 6.0);
                [self drawAppPaneInContext:ctx rect:singleRect bundleID:ws.activeSingleBundleID cornerRadius:10.0 zoomMult:1.0];
            }
        } else {
            // Pure Split-Screen (YouTube + Waze Mod) with ONLY a sleek minimal center grab bar!
            CGFloat ratio = [CAPrefs shared].splitRatio;
            if (ratio < 0.25 || ratio > 0.75) ratio = 0.50;
            CGFloat divW = 10.0;
            CGFloat availW = contentW - 6.0 - divW;
            CGFloat leftW = floor(availW * ratio);
            CGFloat rightW = availW - leftW;

            CGRect leftRect = CGRectMake(3.0, 3.0, leftW, H - 6.0);
            CGRect divRect  = CGRectMake(CGRectGetMaxX(leftRect), 3.0, divW, H - 6.0);
            CGRect rightRect = CGRectMake(CGRectGetMaxX(divRect), 3.0, rightW, H - 6.0);

            [self drawAppPaneInContext:ctx rect:leftRect bundleID:ws.leftBundleID cornerRadius:10.0 zoomMult:1.0];
            [self drawAppPaneInContext:ctx rect:rightRect bundleID:ws.rightBundleID cornerRadius:10.0 zoomMult:1.0];

            // Slim minimal vertical grab handle bar in the center seam (4 x 48pt)
            CGRect grabBar = CGRectMake(CGRectGetMidX(divRect) - 2.0, H * 0.5 - 24.0, 4.0, 48.0);
            UIBezierPath *gp = [UIBezierPath bezierPathWithRoundedRect:grabBar cornerRadius:2.0];
            [[UIColor colorWithWhite:1.0 alpha:0.46] setFill];
            [gp fill];

            [hitBoxes addObject:@{
                @"type" : @"divider",
                @"rect" : [NSValue valueWithCGRect:CGRectInset(divRect, -10.0, 0.0)]
            }];
        }

        // Composite interactive overlays (Cinema Theater Control Bar, Enter-Cinema Pill, Quick Sheet, or On-Car Touch Keyboard)
        if (overlayVis && ws && ws.isViewLoaded) {
            if (cinemaFull && ws.cinemaControlBar && !ws.cinemaControlBar.hidden) {
                [ws.cinemaControlBar layoutWithinWorkspaceBounds:CGRectMake(0, 0, W, H)];
                CGContextSaveGState(ctx);
                [ws.cinemaControlBar.layer renderInContext:ctx];
                CGContextRestoreGState(ctx);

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
            } else if (ws.mode == CAWorkspaceModeSingleApp && !cinemaFull) {
                UIView *enterPill = [ws valueForKey:@"enterCinemaPillButton"];
                if (enterPill && !enterPill.hidden) {
                    CGContextSaveGState(ctx);
                    CGContextTranslateCTM(ctx, enterPill.frame.origin.x, enterPill.frame.origin.y);
                    [enterPill.layer renderInContext:ctx];
                    CGContextRestoreGState(ctx);
                    [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:CGRectInset(enterPill.frame, -6.0, -6.0)] }];
                }
            }

            UIView *pickerView = [ws valueForKey:@"pickerBackdrop"];
            UIView *kbView = [ws valueForKey:@"onCarKeyboard"];
            if (kbView && !kbView.hidden && ws.isOnCarKeyboardVisible) {
                CGContextSaveGState(ctx);
                CGContextTranslateCTM(ctx, kbView.frame.origin.x, kbView.frame.origin.y);
                [kbView.layer renderInContext:ctx];
                CGContextRestoreGState(ctx);
                [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:kbView.frame] }];
            }
            if (pickerView && !pickerView.hidden && pickerView.superview) {
                CGContextSaveGState(ctx);
                [pickerView.layer renderInContext:ctx];
                CGContextRestoreGState(ctx);
                [hitBoxes addObject:@{ @"type" : @"ws_overlay", @"rect" : [NSValue valueWithCGRect:CGRectMake(0, 0, cinemaFull ? W : contentW, H)] }];
            }
        }

        // Right-Hand CarPlay Status Bar / Dock (58pt) — hidden in Full-Max Cinema 1-Screen Mode so movie fills 100%!
        if (!cinemaFull) {
            CGRect dockRect = CGRectMake(contentW, 0, dockW, H);
            [[UIColor colorWithRed:0.11 green:0.12 blue:0.15 alpha:0.98] setFill];
            UIRectFill(dockRect);
            [[UIColor colorWithWhite:1.0 alpha:0.14] setFill];
            UIRectFill(CGRectMake(contentW, 0, 1.0, H));

            NSDateFormatter *df = [[NSDateFormatter alloc] init];
            df.dateFormat = @"HH:mm";
            NSString *timeStr = [df stringFromDate:[NSDate date]];
            NSMutableParagraphStyle *dps = [[NSMutableParagraphStyle alloc] init];
            dps.alignment = NSTextAlignmentCenter;
            [timeStr drawInRect:CGRectMake(contentW + 2, 10, dockW - 4, 18) withAttributes:@{
                NSFontAttributeName : [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightBold],
                NSForegroundColorAttributeName : [UIColor whiteColor],
                NSParagraphStyleAttributeName : dps
            }];
            [@"5G • WIFI" drawInRect:CGRectMake(contentW + 2, 27, dockW - 4, 11) withAttributes:@{
                NSFontAttributeName : [UIFont systemFontOfSize:8.0 weight:UIFontWeightBold],
                NSForegroundColorAttributeName : [UIColor colorWithRed:0.35 green:0.95 blue:0.70 alpha:0.9],
                NSParagraphStyleAttributeName : dps
            }];

            // Recent Dock App Icons (Left + Preferred Map app: Waze or Google Maps)
            NSString *dockMapBid = (ws ? [ws preferredMapBundleID] : [CAPrefs shared].preferredMapBundleID) ?: @"com.waze.iphone";
            NSArray<NSString *> *dockBids = @[
                [CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube",
                dockMapBid
            ];
            for (NSUInteger i = 0; i < dockBids.count; i++) {
                NSString *bid = dockBids[i];
                CGRect ir = CGRectMake(contentW + (dockW - 38.0) * 0.5, 48.0 + i * 48.0, 38.0, 38.0);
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

            // CarPlay Dock Emerald Split-Screen Button (◫)
            CGRect dockSplitR = CGRectMake(contentW + (dockW - 40.0) * 0.5, H - 98.0, 40.0, 38.0);
            BOOL splitOn = overlayVis && (ws.mode == CAWorkspaceModeSplitScreen);
            UIBezierPath *dsp = [UIBezierPath bezierPathWithRoundedRect:dockSplitR cornerRadius:10.0];
            [(splitOn ? [UIColor colorWithRed:0.12 green:0.74 blue:0.40 alpha:1.0]
                      : [UIColor colorWithRed:0.12 green:0.50 blue:0.32 alpha:0.85]) setFill];
            [dsp fill];
            [@"◫" drawInRect:CGRectOffset(dockSplitR, 0, 7) withAttributes:@{
                NSFontAttributeName : [UIFont systemFontOfSize:19.0 weight:UIFontWeightBold],
                NSForegroundColorAttributeName : [UIColor whiteColor],
                NSParagraphStyleAttributeName : dps
            }];
            [hitBoxes addObject:@{ @"type" : @"split", @"rect" : [NSValue valueWithCGRect:dockSplitR] }];

            // Native CarPlay Home Button
            CGRect dockHomeR = CGRectMake(contentW + (dockW - 40.0) * 0.5, H - 50.0, 40.0, 38.0);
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

        // Floating Speed / Limit / Turn Bubble (Smart: shown in 1-pane / Home, auto-hidden in 2-pane Split-Screen)
        if (bubbleShouldShow && self.renderBubble) {
            CGSize bSize = [self.renderBubble preferredUnscaledSize];
            CGFloat bScale = [CAPrefs shared].wazeBubbleScale;
            CGPoint bCenter;
            if ([CAPrefs shared].wazeBubbleNormX >= 0.0 && [CAPrefs shared].wazeBubbleNormY >= 0.0) {
                bCenter = CGPointMake([CAPrefs shared].wazeBubbleNormX * W, [CAPrefs shared].wazeBubbleNormY * H);
            } else if ([CAPrefs shared].wazeBubbleStyle == 1) {
                bCenter = CGPointMake(W - 29.0, 196.0);
            } else {
                bCenter = CGPointMake(contentW * 0.72, 30.0);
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
                    UIView *hit = [ws.view hitTest:pt withEvent:nil];
                    while (hit && ![hit isKindOfClass:[UIControl class]] && hit != ws.view) {
                        hit = hit.superview;
                    }
                    if ([hit isKindOfClass:[UISegmentedControl class]]) {
                        UISegmentedControl *seg = (UISegmentedControl *)hit;
                        CGPoint local = [ws.view convertPoint:pt toView:seg];
                        NSInteger count = MAX((NSInteger)seg.numberOfSegments, 1);
                        NSInteger idx = MIN(count - 1, MAX(0, (NSInteger)floor((local.x / MAX(seg.bounds.size.width, 1.0)) * count)));
                        seg.selectedSegmentIndex = idx;
                        [seg sendActionsForControlEvents:UIControlEventValueChanged];
                    } else if ([hit isKindOfClass:[UISlider class]]) {
                        UISlider *sl = (UISlider *)hit;
                        CGPoint local = [ws.view convertPoint:pt toView:sl];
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
                if (isDouble) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [[CACarPlayManager shared].carWorkspace swapSplitPanes];
                    });
                }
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
        } else if ([act isEqualToString:@"cinema"]) {
            NSString *cbid = params[@"bid"];
            CGRect cf = CGRectMake(0, 0, kCAHeadUnitStageW - kCAHeadUnitDockW, kCAHeadUnitStageH);
            CGSize fs = CGSizeMake(kCAHeadUnitStageW, kCAHeadUnitStageH);
            dispatch_async(dispatch_get_main_queue(), ^{
                CACarPlayManager *cpm = [CACarPlayManager shared];
                if (!cpm.carWorkspace || !cpm.isOverlayVisible) {
                    NSString *initialBid = cbid.length ? cbid : ([CAPrefs shared].preferredCinemaBundleID ?: @"com.google.ios.youtube");
                    [cpm handleCarPlayOpenBundleID:initialBid
                                      contentFrame:cf
                                    fullScreenSize:fs
                                         dockRight:YES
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
            @"version" : @"2.3.0",
            @"springBoardPid" : @(getpid()),
            @"carPlayAppPid" : @(cpPid),
            @"overlayVisible" : @(cpm.isOverlayVisible),
            @"externalCarConnected" : @(cpm.isConnectedToExternalCarPlay),
            @"wireless" : @(cpm.isWirelessSession),
            @"mode" : @(ws ? (NSInteger)ws.mode : 0),
            @"singleApp" : ws.activeSingleBundleID ?: @"",
            @"cinemaActive" : @(cinemaFull),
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
