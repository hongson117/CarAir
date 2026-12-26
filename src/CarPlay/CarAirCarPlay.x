#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <notify.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <fcntl.h>
#include <math.h>
#include <unistd.h>
#import "CALogger.h"
#import "CAPrefs.h"
#import "CAPrivateHeaders.h"

static const NSInteger kCACarPlayDockSplitBtnTag  = 0xCA517;
static const NSInteger kCACarPlayDockFullBtnTag   = 0xCA518;
static const NSInteger kCACarPlayDockPickerBtnTag = 0xCA519;

static int gCPListenFD = -1;
static dispatch_queue_t gCPUDPQueue = nil;
static dispatch_source_t gCPListenSource = nil;
static struct sockaddr_in gSBAddr;
static NSString *gLastSentAttachMetrics = nil;
static NSTimeInterval gLastSentAttachTime = 0;
static NSTimeInterval gLastDashboardConnectAt = 0;

static void CASetSocketNonBlockingSafe(int fd) {
    if (fd < 0) return;
    // CRITICAL ON DOPAMINE-ROOTHIDE: /basebin/roothidehooks.dylib hooks variadic fcntl() with a non-variadic
    // C wrapper that drops O_NONBLOCK on Apple ARM64 stack-variadic ABI! Always use ioctl(FIONBIO) + MSG_DONTWAIT!
    int one = 1;
    ioctl(fd, FIONBIO, &one);
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    struct timeval tv;
    tv.tv_sec = 0;
    tv.tv_usec = 40000;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
}

static BOOL gSBOverlayVisible = NO;
static BOOL gSBSplitActive = NO;
static NSInteger gSBMode = 0;
static BOOL gSBFullActive = NO;
static BOOL gCarPlayScreenUnavailable = NO;
static __weak DBDashboard *gCurrentDashboard = nil;
static __weak DBRootStatusBarViewController *gActiveStatusBarVC = nil;
static __weak UIButton *gActiveDockSplitButton = nil;
static __weak UIButton *gActiveDockFullButton = nil;
static __weak UIButton *gActiveDockPickerButton = nil;
static __weak id gActiveAppLibrary = nil;

#pragma mark - Localhost UDP Bridge (com.apple.CarPlayApp:49723 <-> com.apple.springboard:49721)

static void CASendToSpringBoard(NSString *packet) {
    if (!packet.length) return;
    static int sSendFD = -1;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sSendFD = socket(AF_INET, SOCK_DGRAM, 0);
        if (sSendFD >= 0) {
            CASetSocketNonBlockingSafe(sSendFD);
            memset(&gSBAddr, 0, sizeof(gSBAddr));
            gSBAddr.sin_family = AF_INET;
            gSBAddr.sin_port = htons(49721);
            gSBAddr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        }
    });
    if (sSendFD < 0) return;
    NSData *d = [packet dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length > 1400) d = [d subdataWithRange:NSMakeRange(0, 1400)];
    sendto(sSendFD, d.bytes, d.length, MSG_DONTWAIT, (const struct sockaddr *)&gSBAddr, sizeof(gSBAddr));
}

static void CAInjectAndLayoutSplitButtonInStatusBarVC(DBRootStatusBarViewController *statusBarVC);

static void CAUpdateDockSplitButtonHighlight(void) {
    UIButton *btn = gActiveDockSplitButton;
    if (btn) {
        BOOL hi = gSBOverlayVisible && gSBSplitActive;
        btn.backgroundColor = hi
            ? [UIColor colorWithRed:0.12 green:0.76 blue:0.40 alpha:1.0]
            : [UIColor colorWithRed:0.12 green:0.60 blue:0.35 alpha:0.88];
    }
    if (gActiveStatusBarVC && !gCarPlayScreenUnavailable) {
        if (gActiveStatusBarVC.isViewLoaded && gActiveStatusBarVC.view) {
            [gActiveStatusBarVC.view setNeedsLayout];
        }
        CAInjectAndLayoutSplitButtonInStatusBarVC(gActiveStatusBarVC);
    }
}

#pragma mark - Dashboard Geometry & Screen Identifier Extraction

static DBDashboard *CAResolveActiveDashboard(void) {
    if (gCurrentDashboard) return gCurrentDashboard;
    UIApplication *app = [UIApplication sharedApplication];
    SEL curSel = NSSelectorFromString(@"_currentDashboard");
    if (app && [app respondsToSelector:curSel]) {
        id d = ((id (*)(id, SEL))objc_msgSend)(app, curSel);
        if (d) {
            gCurrentDashboard = d;
            return d;
        }
    }
    if (app.delegate && [app.delegate respondsToSelector:curSel]) {
        id d = ((id (*)(id, SEL))objc_msgSend)(app.delegate, curSel);
        if (d) {
            gCurrentDashboard = d;
            return d;
        }
    }
    return nil;
}

// Safely extracts bundleIdentifier from DBApplicationLaunchInfo, DBApplication, DBApplicationInfo, SBIcon, or DBAppDockButton!
// Prevents -[DBApplicationLaunchInfo bundleIdentifier]: unrecognized selector on iOS 16 CarPlay auto-launch!
static NSString *CABundleIDFromDashboardObject(id obj) {
    if (!obj) return nil;
    if ([obj isKindOfClass:[NSString class]]) {
        return [(NSString *)obj length] > 0 ? (NSString *)obj : nil;
    }
    if ([obj respondsToSelector:@selector(bundleIdentifier)]) {
        id bid = [obj performSelector:@selector(bundleIdentifier)];
        if ([bid isKindOfClass:[NSString class]] && [(NSString *)bid length] > 0) return bid;
    }
    SEL appSel = NSSelectorFromString(@"application");
    if ([obj respondsToSelector:appSel]) {
        id app = ((id (*)(id, SEL))objc_msgSend)(obj, appSel);
        if (app && app != obj) {
            NSString *b = CABundleIDFromDashboardObject(app);
            if (b.length) return b;
        }
    }
    SEL infoSel = NSSelectorFromString(@"applicationInfo");
    if ([obj respondsToSelector:infoSel]) {
        id info = ((id (*)(id, SEL))objc_msgSend)(obj, infoSel);
        if (info && info != obj) {
            NSString *b = CABundleIDFromDashboardObject(info);
            if (b.length) return b;
        }
    }
    if ([obj respondsToSelector:@selector(applicationBundleID)]) {
        id bid = [obj performSelector:@selector(applicationBundleID)];
        if ([bid isKindOfClass:[NSString class]] && [(NSString *)bid length] > 0) return bid;
    }
    if ([obj respondsToSelector:@selector(leafIdentifier)]) {
        id bid = [obj performSelector:@selector(leafIdentifier)];
        if ([bid isKindOfClass:[NSString class]] && [(NSString *)bid length] > 0) return bid;
    }
    return nil;
}

static CGRect CARectInCarPlayScreenSpace(UIView *v, UIScreen *fallbackScr) {
    if (!v) return CGRectZero;
    UIWindow *w = v.window;
    if (!w) return v.frame;
    CGRect inWin = [v convertRect:v.bounds toView:nil];
    UIScreen *scr = w.screen ?: fallbackScr;
    if (scr && [w respondsToSelector:@selector(convertRect:toCoordinateSpace:)]) {
        CGRect inScr = [w convertRect:inWin toCoordinateSpace:scr.coordinateSpace];
        if (fabs(inScr.origin.x - inWin.origin.x) < 0.5 && fabs(inScr.origin.y - inWin.origin.y) < 0.5 &&
            (fabs(w.frame.origin.x) > 1.0 || fabs(w.frame.origin.y) > 1.0)) {
            inScr.origin.x += w.frame.origin.x;
            inScr.origin.y += w.frame.origin.y;
        }
        return inScr;
    }
    return CGRectOffset(inWin, w.frame.origin.x, w.frame.origin.y);
}

static NSString *CABuildDashboardMetricsPayload(DBDashboard *dash) {
    DBDashboard *d = dash ?: CAResolveActiveDashboard();
    CGRect screenBounds = CGRectMake(0, 0, 800, 480);
    CGRect fullBounds = screenBounds;
    CGRect contentFrame = CGRectMake(58, 0, 742, 480);
    BOOL dockRight = NO;
    BOOL wireless = NO;
    NSString *screenID = @"";

    if (d) {
        DBEnvironmentConfiguration *env = [d respondsToSelector:@selector(environmentConfiguration)]
            ? [d environmentConfiguration] : nil;
        if (env && [env respondsToSelector:@selector(isConnectedWirelessly)]) {
            wireless = [env isConnectedWirelessly];
        }
        if (env && [env respondsToSelector:@selector(isRightHandDrive)]) {
            dockRight = [env isRightHandDrive];
        }

        UIScreen *scr = [d respondsToSelector:@selector(screen)] ? [d screen] : nil;
        if (!scr && env && [env respondsToSelector:@selector(screen)]) {
            scr = [env screen];
        }
        if (scr && scr.bounds.size.width > 50 && scr.bounds.size.height > 50) {
            screenBounds = scr.bounds;
            fullBounds = screenBounds;
        }

        FBSDisplayConfiguration *dispCfg = [d respondsToSelector:@selector(displayConfiguration)]
            ? [d displayConfiguration] : nil;
        if (!dispCfg && env && [env respondsToSelector:@selector(displayConfiguration)]) {
            dispCfg = [env displayConfiguration];
        }
        if (dispCfg) {
            if (dispCfg.bounds.size.width > 50 && dispCfg.bounds.size.height > 50) {
                screenBounds = dispCfg.bounds;
                fullBounds = screenBounds;
            }
            SEL hwSel = NSSelectorFromString(@"hardwareIdentifier");
            if ([dispCfg respondsToSelector:hwSel]) {
                id hw = ((id (*)(id, SEL))objc_msgSend)(dispCfg, hwSel);
                if ([hw isKindOfClass:[NSString class]] && [(NSString *)hw length] > 0) {
                    screenID = hw;
                }
            }
            if (!screenID.length && [dispCfg respondsToSelector:@selector(CADisplay)]) {
                id cad = [(id)dispCfg performSelector:@selector(CADisplay)];
                SEL uidSel = NSSelectorFromString(@"uniqueId");
                if (cad && [cad respondsToSelector:uidSel]) {
                    id uid = ((id (*)(id, SEL))objc_msgSend)(cad, uidSel);
                    if ([uid isKindOfClass:[NSString class]]) screenID = uid;
                }
            }
        }

        DBDashboardRootViewController *rootVC = [d respondsToSelector:@selector(rootViewController)]
            ? [d rootViewController] : nil;
        SEL leSel = NSSelectorFromString(@"layoutEngine");
        id layoutEngine = (rootVC && [rootVC respondsToSelector:leSel])
            ? ((id (*)(id, SEL))objc_msgSend)(rootVC, leSel) : nil;

        // Resolve true visible CarPlay viewArea in UIScreen coordinates (e.g. {{194.7, 21.3}, {436.7, 322.0}} on VinFast VF8)
        CGRect visibleFullBounds = fullBounds;
        SEL vafSel = NSSelectorFromString(@"currentViewAreaFrame");
        if (env && [env respondsToSelector:vafSel]) {
            CGRect vaf = ((CGRect (*)(id, SEL))objc_msgSend)(env, vafSel);
            if (vaf.size.width >= 180.0 && vaf.size.height >= 160.0) {
                CGRect clipped = CGRectIntersection(screenBounds, vaf);
                if (!CGRectIsNull(clipped) && clipped.size.width >= 180.0 && clipped.size.height >= 160.0) {
                    visibleFullBounds = clipped;
                }
            }
        } else if (layoutEngine && [layoutEngine respondsToSelector:NSSelectorFromString(@"areaOfInterestWindowFrame")]) {
            CGRect aoi = ((CGRect (*)(id, SEL))objc_msgSend)(layoutEngine, NSSelectorFromString(@"areaOfInterestWindowFrame"));
            if (aoi.size.width >= 180.0 && aoi.size.height >= 160.0) {
                CGRect clipped = CGRectIntersection(screenBounds, aoi);
                if (!CGRectIsNull(clipped) && clipped.size.width >= 180.0 && clipped.size.height >= 160.0) {
                    visibleFullBounds = clipped;
                }
            }
        }

        // CRITICAL: DBRootStatusBarViewController lives inside its OWN separate DBStatusBarWindow ({194.7, 21.3, 45, 322})!
        // [sbVC.view convertRect:bounds toView:nil] returns {0, 0, 45, 322} (window-local), NOT UIScreen coordinates!
        // Always resolve sbFrame in true UIScreen coordinates via DBDashboardLayoutEngine / statusBarWindow.frame / screen coordinateSpace!
        CGRect sbFrame = CGRectZero;
        BOOL hasSBFrame = NO;
        SEL sbWinFrameSel = NSSelectorFromString(@"statusBarWindowFrame");
        if (layoutEngine && [layoutEngine respondsToSelector:sbWinFrameSel]) {
            CGRect sbf = ((CGRect (*)(id, SEL))objc_msgSend)(layoutEngine, sbWinFrameSel);
            if (sbf.size.width > 10.0 && sbf.size.height > 10.0) {
                sbFrame = sbf;
                hasSBFrame = YES;
            }
        }
        if (!hasSBFrame && [d respondsToSelector:@selector(statusBarWindow)]) {
            UIWindow *sbWin = [(id)d performSelector:@selector(statusBarWindow)];
            if ([sbWin isKindOfClass:[UIWindow class]] && sbWin.frame.size.width > 10.0 && sbWin.frame.size.height > 10.0) {
                sbFrame = sbWin.frame;
                hasSBFrame = YES;
            }
        }
        if (!hasSBFrame && [d respondsToSelector:@selector(statusBarViewController)]) {
            DBRootStatusBarViewController *sbVC = [d statusBarViewController];
            if (sbVC && sbVC.isViewLoaded && sbVC.view) {
                CGRect sbf = CARectInCarPlayScreenSpace(sbVC.view, scr);
                if (sbf.size.width > 10.0 && sbf.size.height > 10.0) {
                    sbFrame = sbf;
                    hasSBFrame = YES;
                }
            }
        }
        if (hasSBFrame && fabs(sbFrame.origin.x) < 0.5 && fabs(sbFrame.origin.y) < 0.5 &&
            (visibleFullBounds.origin.x > 10.0 || visibleFullBounds.origin.y > 10.0)) {
            sbFrame.origin.x += visibleFullBounds.origin.x;
            sbFrame.origin.y += visibleFullBounds.origin.y;
        }

        // Primary content frame source: homeViewController.view FIRST (proven in v2.1 on VinFast VF8 to return
        // exact 391.7x322.0 inset past the 45pt Left Taskbar!), falling back to rootVC.contentView + UIScreen sbFrame subtraction.
        BOOL gotContentFrame = NO;
        SEL homeVCSel = NSSelectorFromString(@"homeViewController");
        if (rootVC && [rootVC respondsToSelector:homeVCSel]) {
            UIViewController *homeVC = ((id (*)(id, SEL))objc_msgSend)(rootVC, homeVCSel);
            if ([homeVC isKindOfClass:[UIViewController class]] && homeVC.isViewLoaded && homeVC.view) {
                UIView *hv = homeVC.view;
                CGRect hf = CGRectZero;
                if (CGAffineTransformIsIdentity(hv.transform)) {
                    hf = CARectInCarPlayScreenSpace(hv, scr);
                } else if (hv.superview && hv.window) {
                    CGRect rawBounds = CGRectMake(hv.center.x - hv.bounds.size.width * 0.5,
                                                  hv.center.y - hv.bounds.size.height * 0.5,
                                                  hv.bounds.size.width,
                                                  hv.bounds.size.height);
                    CGRect inWin = [hv.superview convertRect:rawBounds toView:nil];
                    UIScreen *tScr = hv.window.screen ?: scr;
                    hf = (tScr && [hv.window respondsToSelector:@selector(convertRect:toCoordinateSpace:)])
                        ? [hv.window convertRect:inWin toCoordinateSpace:tScr.coordinateSpace]
                        : CGRectOffset(inWin, hv.window.frame.origin.x, hv.window.frame.origin.y);
                }
                if (hf.size.width >= 160.0 && hf.size.height >= 150.0 && !CGRectEqualToRect(hf, screenBounds)) {
                    // Reject/clip transient CarPlay Home zoom frames (e.g. 1325x1288 during open animation on VF8)
                    if (hf.origin.x < visibleFullBounds.origin.x - 4.0 ||
                        hf.origin.y < visibleFullBounds.origin.y - 4.0 ||
                        CGRectGetMaxX(hf) > CGRectGetMaxX(visibleFullBounds) + 4.0 ||
                        CGRectGetMaxY(hf) > CGRectGetMaxY(visibleFullBounds) + 4.0) {
                        CGRect clippedHF = CGRectIntersection(hf, visibleFullBounds);
                        if (!CGRectIsNull(clippedHF) && clippedHF.size.width >= 160.0 && clippedHF.size.height >= 150.0) {
                            hf = clippedHF;
                        } else {
                            hf = CGRectZero;
                        }
                    }
                    if (hf.size.width >= 160.0 && hf.size.height >= 150.0) {
                        if (hasSBFrame && sbFrame.size.height > hf.size.height && sbFrame.size.height <= visibleFullBounds.size.height) {
                            hf.origin.y = sbFrame.origin.y;
                            hf.size.height = sbFrame.size.height;
                        }
                        contentFrame = hf;
                        gotContentFrame = YES;
                    }
                }
            }
        }

        SEL contentViewSel = NSSelectorFromString(@"contentView");
        if (!gotContentFrame && rootVC && [rootVC respondsToSelector:contentViewSel]) {
            UIView *cv = ((id (*)(id, SEL))objc_msgSend)(rootVC, contentViewSel);
            if ([cv isKindOfClass:[UIView class]] && cv.bounds.size.width >= 160.0 && cv.bounds.size.height >= 150.0) {
                CGRect cf = CARectInCarPlayScreenSpace(cv, scr);
                if (cf.size.width >= 160.0 && cf.size.height >= 150.0 && !CGRectEqualToRect(cf, screenBounds)) {
                    contentFrame = cf;
                    gotContentFrame = YES;
                }
            }
        }

        SEL safeVafSel = NSSelectorFromString(@"currentSafeViewAreaFrame");
        if (!gotContentFrame && env && [env respondsToSelector:safeVafSel]) {
            CGRect svaf = ((CGRect (*)(id, SEL))objc_msgSend)(env, safeVafSel);
            if (svaf.size.width >= 160.0 && svaf.size.height >= 150.0 && !CGRectEqualToRect(svaf, screenBounds)) {
                contentFrame = svaf;
                gotContentFrame = YES;
            }
        }

        UIEdgeInsets insets = [d respondsToSelector:@selector(statusBarInsets)]
            ? [d statusBarInsets] : UIEdgeInsetsZero;
        if (UIEdgeInsetsEqualToEdgeInsets(insets, UIEdgeInsetsZero) &&
            layoutEngine && [layoutEngine respondsToSelector:@selector(statusBarInsets)]) {
            insets = [layoutEngine statusBarInsets];
        }
        if (UIEdgeInsetsEqualToEdgeInsets(insets, UIEdgeInsetsZero) && hasSBFrame) {
            if (sbFrame.size.width > 0 && sbFrame.size.width < visibleFullBounds.size.width * 0.30) {
                if (CGRectGetMidX(sbFrame) <= CGRectGetMidX(visibleFullBounds)) {
                    insets.left = MAX(0.0, CGRectGetMaxX(sbFrame) - visibleFullBounds.origin.x);
                } else {
                    insets.right = MAX(0.0, CGRectGetMaxX(visibleFullBounds) - sbFrame.origin.x);
                }
            } else if (sbFrame.size.height > 0 && sbFrame.size.height < visibleFullBounds.size.height * 0.30) {
                if (CGRectGetMidY(sbFrame) <= CGRectGetMidY(visibleFullBounds)) {
                    insets.top = MAX(0.0, CGRectGetMaxY(sbFrame) - visibleFullBounds.origin.y);
                } else {
                    insets.bottom = MAX(0.0, CGRectGetMaxY(visibleFullBounds) - sbFrame.origin.y);
                }
            }
        }
        if (UIEdgeInsetsEqualToEdgeInsets(insets, UIEdgeInsetsZero) &&
            env && [env respondsToSelector:@selector(currentViewAreaSafeAreaInsets)]) {
            insets = [env currentViewAreaSafeAreaInsets];
        }

        CGRect insetFrame = UIEdgeInsetsInsetRect(visibleFullBounds, insets);
        if (!gotContentFrame || CGRectEqualToRect(contentFrame, screenBounds) || CGRectEqualToRect(contentFrame, visibleFullBounds)) {
            if (insetFrame.size.width >= 150.0 && insetFrame.size.height >= 150.0 &&
                !CGRectEqualToRect(insetFrame, visibleFullBounds)) {
                contentFrame = insetFrame;
                gotContentFrame = YES;
            }
        }

        // Subtract sbFrame (now guaranteed in UIScreen coordinates!) so CarPlay Taskbar is NEVER covered
        if (hasSBFrame) {
            BOOL sbIsVertical = (sbFrame.size.height >= sbFrame.size.width) &&
                                (sbFrame.size.width < visibleFullBounds.size.width * 0.30);
            BOOL sbIsHorizontal = (sbFrame.size.width > sbFrame.size.height) &&
                                  (sbFrame.size.height < visibleFullBounds.size.height * 0.30);
            CGRect refArea = visibleFullBounds;
            if (sbIsVertical) {
                if (CGRectGetMidX(sbFrame) <= CGRectGetMidX(refArea)) {
                    if (contentFrame.origin.x < CGRectGetMaxX(sbFrame) - 0.5) {
                        CGFloat maxRight = CGRectGetMaxX(contentFrame);
                        contentFrame.origin.x = CGRectGetMaxX(sbFrame);
                        contentFrame.size.width = MAX(150.0, maxRight - contentFrame.origin.x);
                    }
                } else {
                    if (CGRectGetMaxX(contentFrame) > sbFrame.origin.x + 0.5) {
                        contentFrame.size.width = MAX(150.0, sbFrame.origin.x - contentFrame.origin.x);
                    }
                }
            } else if (sbIsHorizontal) {
                if (CGRectGetMidY(sbFrame) <= CGRectGetMidY(refArea)) {
                    if (contentFrame.origin.y < CGRectGetMaxY(sbFrame) - 0.5) {
                        CGFloat maxBottom = CGRectGetMaxY(contentFrame);
                        contentFrame.origin.y = CGRectGetMaxY(sbFrame);
                        contentFrame.size.height = MAX(140.0, maxBottom - contentFrame.origin.y);
                    }
                } else {
                    if (CGRectGetMaxY(contentFrame) > sbFrame.origin.y + 0.5) {
                        contentFrame.size.height = MAX(140.0, sbFrame.origin.y - contentFrame.origin.y);
                    }
                }
            }
        }

        if (hasSBFrame && gotContentFrame && CGRectIntersectsRect(CGRectInset(sbFrame, -2.0, -2.0), contentFrame)) {
            CGRect tightVisible = CGRectUnion(sbFrame, contentFrame);
            if (tightVisible.size.width >= 220.0 && tightVisible.size.height >= 180.0 &&
                CGRectGetMaxX(tightVisible) <= CGRectGetMaxX(screenBounds) + 2.0 &&
                CGRectGetMaxY(tightVisible) <= CGRectGetMaxY(screenBounds) + 2.0) {
                visibleFullBounds = tightVisible;
            }
        }
        fullBounds = visibleFullBounds;

        // Hard Taskbar Reservation Invariant: even on early attach ticks before DBStatusBarWindow finishes layout,
        // NEVER allow contentFrame to span the full width & height of fullBounds with <36pt left for the CarPlay Taskbar!
        CGFloat leftGap   = contentFrame.origin.x - fullBounds.origin.x;
        CGFloat rightGap  = CGRectGetMaxX(fullBounds) - CGRectGetMaxX(contentFrame);
        CGFloat topGap    = contentFrame.origin.y - fullBounds.origin.y;
        CGFloat bottomGap = CGRectGetMaxY(fullBounds) - CGRectGetMaxY(contentFrame);
        CGFloat maxEdgeGap = MAX(MAX(leftGap, rightGap), MAX(topGap, bottomGap));
        if (maxEdgeGap < 36.0 && fullBounds.size.width >= 240.0) {
            CGFloat dockW = (fullBounds.size.height < 400.0) ? 45.0 : 58.0;
            if (dockRight) {
                contentFrame = CGRectMake(fullBounds.origin.x, fullBounds.origin.y,
                                          MAX(150.0, fullBounds.size.width - dockW), fullBounds.size.height);
            } else {
                contentFrame = CGRectMake(fullBounds.origin.x + dockW, fullBounds.origin.y,
                                          MAX(150.0, fullBounds.size.width - dockW), fullBounds.size.height);
            }
        }

        if ((CGRectGetMaxX(fullBounds) - CGRectGetMaxX(contentFrame)) > 20.0 &&
            (contentFrame.origin.x - fullBounds.origin.x) < 10.0) {
            dockRight = YES;
        } else if ((contentFrame.origin.x - fullBounds.origin.x) > 20.0) {
            dockRight = NO;
        }
    }

    NSString *cleanScreenID = [screenID stringByReplacingOccurrencesOfString:@"|" withString:@""] ?: @"";
    return [NSString stringWithFormat:@"%.1f,%.1f,%.1f,%.1f|%.1f,%.1f,%.1f,%.1f|%d|%d|%@",
            contentFrame.origin.x, contentFrame.origin.y, contentFrame.size.width, contentFrame.size.height,
            fullBounds.origin.x, fullBounds.origin.y, fullBounds.size.width, fullBounds.size.height,
            dockRight ? 1 : 0,
            wireless ? 1 : 0,
            cleanScreenID];
}

static void CADeactivateNativeCarPlaySceneIfNeeded(DBDashboard *dash, void (^completion)(void)) {
    DBDashboard *d = dash ?: CAResolveActiveDashboard();
    if (!d) {
        if (completion) completion();
        return;
    }
    SEL showingSel = NSSelectorFromString(@"showingApp");
    SEL fgSceneSel = NSSelectorFromString(@"_foregroundActiveScene");
    SEL activeBidSel = NSSelectorFromString(@"_activeBundleIdentifierForScene:");
    SEL wsSel = NSSelectorFromString(@"workspace");

    BOOL showing = [d respondsToSelector:showingSel] && ((BOOL (*)(id, SEL))objc_msgSend)(d, showingSel);
    if (!showing || ![d respondsToSelector:fgSceneSel] || ![d respondsToSelector:activeBidSel] || ![d respondsToSelector:wsSel]) {
        if (completion) completion();
        return;
    }

    id fgScene = ((id (*)(id, SEL))objc_msgSend)(d, fgSceneSel);
    NSString *activeBid = fgScene ? ((id (*)(id, SEL, id))objc_msgSend)(d, activeBidSel, fgScene) : nil;
    Class reqCls = NSClassFromString(@"DBMutableWorkspaceStateChangeRequest")
        ?: NSClassFromString(@"CARMutableWorkspaceStateChangeRequest");
    Class proxyCls = NSClassFromString(@"LSApplicationProxy");
    Class infoCls = NSClassFromString(@"DBApplicationInfo")
        ?: NSClassFromString(@"CARApplicationInfo");
    id ws = ((id (*)(id, SEL))objc_msgSend)(d, wsSel);

    if (activeBid.length && reqCls && ws &&
        [ws respondsToSelector:NSSelectorFromString(@"requestStateChange:")]) {
        @try {
            id appInfo = nil;
            SEL sceneInfoSel = NSSelectorFromString(@"applicationInfoForScene:");
            if (fgScene && [d respondsToSelector:sceneInfoSel]) {
                appInfo = ((id (*)(id, SEL, id))objc_msgSend)(d, sceneInfoSel, fgScene);
            }
            if (!appInfo && gActiveAppLibrary) {
                SEL infoBidSel = NSSelectorFromString(@"applicationInfoForBundleIdentifier:");
                if ([gActiveAppLibrary respondsToSelector:infoBidSel]) {
                    appInfo = ((id (*)(id, SEL, id))objc_msgSend)(gActiveAppLibrary, infoBidSel, activeBid);
                }
            }
            if (!appInfo && proxyCls && infoCls) {
                LSApplicationProxy *proxy = [proxyCls applicationProxyForIdentifier:activeBid];
                BOOL isInst = [proxy respondsToSelector:@selector(isInstalled)] ? [proxy isInstalled] : NO;
                NSURL *bURL = [proxy respondsToSelector:@selector(bundleURL)] ? [proxy bundleURL] : nil;
                SEL initProxySel = NSSelectorFromString(@"initWithApplicationProxy:");
                if (proxy && isInst && bURL.isFileURL && bURL.path.length > 0 &&
                    [infoCls instancesRespondToSelector:initProxySel]) {
                    appInfo = ((id (*)(id, SEL, id))objc_msgSend)([infoCls alloc], initProxySel, proxy);
                }
            }
            if (appInfo) {
                id req = [[reqCls alloc] init];
                SEL deactSel = NSSelectorFromString(@"deactivateApplication:");
                SEL compSel = NSSelectorFromString(@"setCompletionHandler:");
                if ([req respondsToSelector:deactSel]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(req, deactSel, appInfo);
                    if ([req respondsToSelector:compSel] && completion) {
                        ((void (*)(id, SEL, id))objc_msgSend)(req, compSel, ^(__unused id res) {
                            dispatch_async(dispatch_get_main_queue(), completion);
                        });
                        ((void (*)(id, SEL, id))objc_msgSend)(ws, NSSelectorFromString(@"requestStateChange:"), req);
                        return;
                    }
                    ((void (*)(id, SEL, id))objc_msgSend)(ws, NSSelectorFromString(@"requestStateChange:"), req);
                }
            }
        } @catch (NSException *e) {
            CALogWarn(@"CARPLAY", @"CADeactivateNativeCarPlaySceneIfNeeded exception: %@", e);
        }
    }
    if (completion) completion();
}

static void CARefreshCarPlayDockForBundleID(DBDashboard *dash, NSString *bundleID) {
    DBDashboard *d = dash ?: CAResolveActiveDashboard();
    if (!d) return;
    @try {
        DBDashboardRootViewController *rvc = [d respondsToSelector:@selector(rootViewController)] ? [d rootViewController] : nil;
        DBAppDockViewController *dockVC = (rvc && [rvc respondsToSelector:@selector(appDockViewController)])
            ? [rvc appDockViewController] : nil;
        if (!dockVC && [d respondsToSelector:@selector(statusBarViewController)]) {
            DBRootStatusBarViewController *sbVC = [d statusBarViewController];
            if (sbVC && [sbVC respondsToSelector:@selector(appDockViewController)]) {
                dockVC = [sbVC appDockViewController];
            }
        }
        SEL histSel = NSSelectorFromString(@"appHistory");
        SEL visSel = NSSelectorFromString(@"_bundleIdentifierDidBecomeVisible:previousBundleIdentifier:");
        SEL refSel = NSSelectorFromString(@"_refreshAppDock");
        if (bundleID.length && dockVC && [dockVC respondsToSelector:histSel]) {
            id hist = ((id (*)(id, SEL))objc_msgSend)(dockVC, histSel);
            if (hist && [hist respondsToSelector:visSel]) {
                ((void (*)(id, SEL, id, id))objc_msgSend)(hist, visSel, bundleID, nil);
            }
        }
        if (dockVC && [dockVC respondsToSelector:refSel]) {
            ((void (*)(id, SEL))objc_msgSend)(dockVC, refSel);
        }
    } @catch (__unused NSException *e) {}
}

static void CASendDashboardAttach(DBDashboard *dash, NSString *reason) {
    if (![CAPrefs shared].enabled) return;
    // CRITICAL (proven on VF8 v2.4.4 logs 10:10 / 14:07 / 14:58 / 15:03):
    // When CarPlay screen is unavailable (parked/VF8 native UI/camera), NEVER emit passive layout CP_ATTACH
    // (StatusBarVCLayout / RootVCLayout), otherwise handleCarPlayDetach -> SB_STATE|visible=0 triggers an instant
    // 20ms re-attach storm that relaunches YouTube + Waze while the user isn't even using CarPlay!
    BOOL isRealScreenWake = ([reason isEqualToString:@"screenDidBecomeAvailable"] ||
                             [reason isEqualToString:@"handleConnect"]);
    if (gCarPlayScreenUnavailable && !isRealScreenWake) {
        return;
    }
    if (dash) gCurrentDashboard = dash;
    NSString *metrics = CABuildDashboardMetricsPayload(dash);
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    BOOL forceSend = ([reason isEqualToString:@"SBQuery"] ||
                      [reason isEqualToString:@"handleConnect"] ||
                      [reason isEqualToString:@"carPlayUIReady"] ||
                      [reason isEqualToString:@"screenDidBecomeAvailable"] ||
                      [reason isEqualToString:@"prefsChanged"]);
    if (!forceSend && gLastSentAttachMetrics && [metrics isEqualToString:gLastSentAttachMetrics] &&
        (now - gLastSentAttachTime) < 60.0) {
        return;
    }
    gLastSentAttachMetrics = [metrics copy];
    gLastSentAttachTime = now;
    CALogInfo(@"CARPLAY", @"[CarPlay.app -> SpringBoard] CP_ATTACH (%@): %@", reason, metrics);
    if ([reason isEqualToString:@"screenDidBecomeAvailable"]) {
        CASendToSpringBoard([NSString stringWithFormat:@"CP_SCREEN_RETURN|%@", metrics]);
    } else if ([reason isEqualToString:@"handleConnect"]) {
        CASendToSpringBoard([NSString stringWithFormat:@"CP_CONNECT|%@", metrics]);
    } else {
        CASendToSpringBoard([NSString stringWithFormat:@"CP_ATTACH|%@", metrics]);
    }
}

static void CARequestOpenBridgedAppFromCarPlay(NSString *bundleID, DBDashboard *dash, NSString *source) {
    if (!bundleID.length || ![CAPrefs shared].enabled) return;
    DBDashboard *d = dash ?: CAResolveActiveDashboard();
    NSString *metrics = CABuildDashboardMetricsPayload(d);
    CALogInfo(@"CARPLAY", @"[CarPlay.app -> SpringBoard] CP_OPEN %@ (via %@) | %@", bundleID, source, metrics);
    CADeactivateNativeCarPlaySceneIfNeeded(d, ^{
        CARefreshCarPlayDockForBundleID(d, bundleID);
        CASendToSpringBoard([NSString stringWithFormat:@"CP_OPEN|%@|%@", bundleID, metrics]);
    });
}

static void CARequestToggleSplitFromCarPlay(DBDashboard *dash, NSString *source) {
    if (![CAPrefs shared].enabled) return;
    DBDashboard *d = dash ?: CAResolveActiveDashboard();
    NSString *metrics = CABuildDashboardMetricsPayload(d);
    CALogInfo(@"CARPLAY", @"[CarPlay.app -> SpringBoard] CP_SPLIT_TOGGLE (via %@) | %@", source, metrics);
    CADeactivateNativeCarPlaySceneIfNeeded(d, ^{
        CASendToSpringBoard([NSString stringWithFormat:@"CP_SPLIT_TOGGLE|%@", metrics]);
    });
}

static void CARequestOpenSplitWithAppFromCarPlay(NSString *bundleID, DBDashboard *dash, NSString *source) {
    if (!bundleID.length || ![CAPrefs shared].enabled) return;
    DBDashboard *d = dash ?: CAResolveActiveDashboard();
    NSString *metrics = CABuildDashboardMetricsPayload(d);
    CALogInfo(@"CARPLAY", @"[CarPlay.app -> SpringBoard] CP_OPEN_SPLIT %@ (via %@) | %@", bundleID, source, metrics);
    CADeactivateNativeCarPlaySceneIfNeeded(d, ^{
        CARefreshCarPlayDockForBundleID(d, bundleID);
        CASendToSpringBoard([NSString stringWithFormat:@"CP_OPEN_SPLIT|%@|%@", bundleID, metrics]);
    });
}

static void CARequestQuickPickerFromCarPlay(DBDashboard *dash, NSString *source) {
    if (![CAPrefs shared].enabled) return;
    DBDashboard *d = dash ?: CAResolveActiveDashboard();
    NSString *metrics = CABuildDashboardMetricsPayload(d);
    CALogInfo(@"CARPLAY", @"[CarPlay.app -> SpringBoard] CP_SPLIT_PICKER (via %@) | %@", source, metrics);
    CADeactivateNativeCarPlaySceneIfNeeded(d, ^{
        CASendToSpringBoard([NSString stringWithFormat:@"CP_SPLIT_PICKER|%@", metrics]);
    });
}

static void CARequestFullScreenFromCarPlay(DBDashboard *dash, NSString *source) {
    if (![CAPrefs shared].enabled) return;
    DBDashboard *d = dash ?: CAResolveActiveDashboard();
    NSString *metrics = CABuildDashboardMetricsPayload(d);
    CALogInfo(@"CARPLAY", @"[CarPlay.app -> SpringBoard] CP_MODE_FULL (via %@) | %@", source, metrics);
    CADeactivateNativeCarPlaySceneIfNeeded(d, ^{
        CASendToSpringBoard([NSString stringWithFormat:@"CP_MODE_FULL|%@", metrics]);
    });
}

#pragma mark - CarPlay Application Library Reconciliation (Dynamically Injects Non-CarPlay iPhone Apps!)

static CRCarPlayAppDeclaration *CABuildSyntheticDeclaration(NSString *bundleID, NSString *path) {
    Class cls = NSClassFromString(@"CRCarPlayAppDeclaration");
    if (!cls || !bundleID.length) return nil;
    CRCarPlayAppDeclaration *decl = [[cls alloc] init];
    [decl setBundleIdentifier:bundleID];
    if (path.length && [decl respondsToSelector:@selector(setBundlePath:)]) {
        [decl setBundlePath:path];
    }
    if ([CAPrefs shared].forcePhoneModeForNavApps) {
        if ([decl respondsToSelector:@selector(setSupportsTemplates:)]) {
            [decl setSupportsTemplates:NO];
        }
        SEL dashNavSel = NSSelectorFromString(@"setSupportsDashboardNavigation:");
        if ([decl respondsToSelector:dashNavSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(decl, dashNavSel, NO);
        }
        SEL clusterNavSel = NSSelectorFromString(@"setSupportsInstrumentClusterNavigation:");
        if ([decl respondsToSelector:clusterNavSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(decl, clusterNavSel, NO);
        }
    }
    return decl;
}

static BOOL CAIsSafeInstalledApplicationProxy(LSApplicationProxy *proxy) {
    if (!proxy) return NO;
    if ([proxy respondsToSelector:@selector(isInstalled)] && ![proxy isInstalled]) return NO;
    if ([proxy respondsToSelector:@selector(isPlaceholder)] && [proxy isPlaceholder]) return NO;
    if ([proxy respondsToSelector:@selector(isLaunchProhibited)] && [proxy isLaunchProhibited]) return NO;
    NSURL *bURL = [proxy respondsToSelector:@selector(bundleURL)] ? [proxy bundleURL] : nil;
    if (![bURL isKindOfClass:[NSURL class]] || !bURL.isFileURL || !bURL.path.length) return NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:bURL.path]) return NO;
    if ([proxy respondsToSelector:@selector(bundleExecutable)]) {
        NSString *execName = [proxy bundleExecutable];
        if (![execName isKindOfClass:[NSString class]] || !execName.length) return NO;
    }
    return YES;
}

static void CAReconcileCarPlayApplicationLibrary(id library) {
    id lib = library ?: gActiveAppLibrary;
    if (!lib) {
        UIApplication *app = [UIApplication sharedApplication];
        SEL libSel = NSSelectorFromString(@"sharedApplicationLibrary");
        if (app && [app respondsToSelector:libSel]) {
            lib = ((id (*)(id, SEL))objc_msgSend)(app, libSel);
        }
    }
    if (!lib || ![CAPrefs shared].enabled) return;
    gActiveAppLibrary = lib;

    SEL infoForBidSel = NSSelectorFromString(@"applicationInfoForBundleIdentifier:");
    SEL addProxySel = NSSelectorFromString(@"addApplicationProxy:withOverrideURL:");
    SEL notifyAddSel = NSSelectorFromString(@"_notifyDidAddApplications:");
    if (![lib respondsToSelector:infoForBidSel] || ![lib respondsToSelector:addProxySel]) {
        return;
    }

    // CRITICAL ON iOS 15 (proven by CarPlay-223138.ips):
    // [LSApplicationProxy applicationProxyForIdentifier:] returns a ghost uninstalled stub with bundleURL==nil
    // for apps not installed on the device. Passing that stub to addApplicationProxy:withOverrideURL:nil fires
    // BSInvalidCondition (brk 0 / SIGTRAP) inside -[FBSApplicationInfo _initWithApplicationProxy:overrideURL:]!
    // ALWAYS resolve strictly from LSApplicationWorkspace.allInstalledApplications + verify bundleURL on disk!
    NSMutableDictionary<NSString *, LSApplicationProxy *> *installedMap = [NSMutableDictionary dictionary];
    Class wsCls = NSClassFromString(@"LSApplicationWorkspace");
    if (wsCls && [wsCls respondsToSelector:@selector(defaultWorkspace)]) {
        @try {
            LSApplicationWorkspace *ws = [wsCls defaultWorkspace];
            for (LSApplicationProxy *p in [ws allInstalledApplications]) {
                NSString *pBid = [p respondsToSelector:@selector(applicationIdentifier)] ? [p applicationIdentifier] : nil;
                if (pBid.length && CAIsSafeInstalledApplicationProxy(p)) {
                    installedMap[pBid] = p;
                }
            }
        } @catch (NSException *e) {
            CALogWarn(@"CARPLAY", @"LSApplicationWorkspace allInstalledApplications exception: %@", e);
        }
    }

    NSMutableArray *addedInfos = [NSMutableArray array];
    for (NSString *bid in [CAPrefs shared].bridgedBundleIDs) {
        if (!bid.length) continue;
        @try {
            id existing = ((id (*)(id, SEL, id))objc_msgSend)(lib, infoForBidSel, bid);
            if (!existing) {
                LSApplicationProxy *proxy = installedMap[bid];
                if (proxy && CAIsSafeInstalledApplicationProxy(proxy)) {
                    ((void (*)(id, SEL, id, id))objc_msgSend)(lib, addProxySel, proxy, nil);
                    id newlyAdded = ((id (*)(id, SEL, id))objc_msgSend)(lib, infoForBidSel, bid);
                    if (newlyAdded) {
                        [addedInfos addObject:newlyAdded];
                    }
                }
            } else {
                // Ensure _carPlayDeclaration is present on already-loaded DBApplicationInfo / CARApplicationInfo
                if ([existing respondsToSelector:@selector(carPlayDeclaration)] && ![existing carPlayDeclaration]) {
                    Ivar iv = class_getInstanceVariable([existing class], "_carPlayDeclaration");
                    if (iv) {
                        CRCarPlayAppDeclaration *decl = CABuildSyntheticDeclaration(bid, nil);
                        if (decl) object_setIvar(existing, iv, decl);
                    }
                }
            }
        } @catch (NSException *e) {
            CALogWarn(@"CARPLAY", @"Reconcile library failed for %@: %@", bid, e);
        }
    }

    if (addedInfos.count > 0 && [lib respondsToSelector:notifyAddSel]) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(lib, notifyAddSel, addedInfos);
            CALogInfo(@"CARPLAY", @"Injected %lu installed bridged iOS apps into CarPlay.app FBSApplicationLibrary!",
                      (unsigned long)addedInfos.count);
        } @catch (__unused NSException *e) {}
    }
}

#pragma mark - Dock Split-Screen Button Inside CarPlay.app

@interface CACarPlayDockTarget : NSObject
+ (instancetype)shared;
- (void)handleDockSplitButtonTapped;
- (void)handleDockPickerButtonTapped;
- (void)handleDockFullButtonTapped;
- (void)handleDockSplitButtonLongPressed:(UILongPressGestureRecognizer *)gr;
- (void)handleHomeIconLongPressed:(UILongPressGestureRecognizer *)gr;
@end

@implementation CACarPlayDockTarget
+ (instancetype)shared {
    static CACarPlayDockTarget *t;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ t = [[CACarPlayDockTarget alloc] init]; });
    return t;
}
- (void)handleDockSplitButtonTapped {
    CARequestToggleSplitFromCarPlay(gCurrentDashboard, @"CarPlayDockButton");
}
- (void)handleDockPickerButtonTapped {
    CARequestQuickPickerFromCarPlay(gCurrentDashboard, @"CarPlayDockAppBtn");
}
- (void)handleDockFullButtonTapped {
    CARequestFullScreenFromCarPlay(gCurrentDashboard, @"CarPlayDockFullButton");
}
- (void)handleDockSplitButtonLongPressed:(UILongPressGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan) {
        CARequestQuickPickerFromCarPlay(gCurrentDashboard, @"CarPlayDockLongPress");
    }
}
- (void)handleHomeIconLongPressed:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    UIView *iconView = gr.view;
    id icon = (iconView && [iconView respondsToSelector:@selector(icon)]) ? [iconView performSelector:@selector(icon)] : nil;
    NSString *bid = CABundleIDFromDashboardObject(icon);
    if (bid.length && [[CAPrefs shared] isAppBridged:bid]) {
        CARequestOpenSplitWithAppFromCarPlay(bid, gCurrentDashboard, @"CarPlayIconLongPress");
    }
}
@end

static void CAInjectAndLayoutSplitButtonInStatusBarVC(DBRootStatusBarViewController *statusBarVC) {
    if (!statusBarVC || !statusBarVC.isViewLoaded || !statusBarVC.view || ![CAPrefs shared].enabled) return;
    gActiveStatusBarVC = statusBarVC;

    UIButton *btn = (UIButton *)[statusBarVC.view viewWithTag:kCACarPlayDockSplitBtnTag];
    if (!btn) {
        btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = kCACarPlayDockSplitBtnTag;
        btn.exclusiveTouch = YES;
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightHeavy];
        btn.layer.cornerRadius = 8.0;
        btn.layer.borderWidth = 1.0;
        btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
        [btn addTarget:[CACarPlayDockTarget shared]
                action:@selector(handleDockSplitButtonTapped)
      forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
                                            initWithTarget:[CACarPlayDockTarget shared]
                                                    action:@selector(handleDockSplitButtonLongPressed:)];
        lp.minimumPressDuration = 0.75;
        [btn addGestureRecognizer:lp];
        [statusBarVC.view addSubview:btn];
        CALogInfo(@"CARPLAY", @"Injected Left Dock 1-tap controls (▢1/◫2 + App + ⛶Full) into DBRootStatusBarViewController (%@)",
                  NSStringFromCGRect(statusBarVC.view.bounds));
    }
    gActiveDockSplitButton = btn;
    BOOL hi = gSBOverlayVisible && gSBSplitActive;
    // Dynamic label: when in 2-Screen, shows "▢ 1" (1-tap back to 1-Screen); otherwise shows "◫ 2" (1-tap to 2-Screen)!
    [btn setTitle:(hi ? @"▢ 1" : @"◫ 2") forState:UIControlStateNormal];
    btn.backgroundColor = hi
        ? [UIColor colorWithRed:0.12 green:0.74 blue:0.40 alpha:1.0]
        : [UIColor colorWithRed:0.12 green:0.60 blue:0.35 alpha:0.90];

    UIButton *pickerBtn = (UIButton *)[statusBarVC.view viewWithTag:kCACarPlayDockPickerBtnTag];
    if (!pickerBtn) {
        pickerBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        pickerBtn.tag = kCACarPlayDockPickerBtnTag;
        pickerBtn.exclusiveTouch = YES;
        [pickerBtn setTitle:@"App" forState:UIControlStateNormal];
        [pickerBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        pickerBtn.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightHeavy];
        pickerBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.26 blue:0.44 alpha:0.92];
        pickerBtn.layer.cornerRadius = 8.0;
        pickerBtn.layer.borderWidth = 1.0;
        pickerBtn.layer.borderColor = [UIColor colorWithRed:0.48 green:0.72 blue:1.0 alpha:0.55].CGColor;
        [pickerBtn addTarget:[CACarPlayDockTarget shared]
                      action:@selector(handleDockPickerButtonTapped)
            forControlEvents:UIControlEventTouchUpInside];
        [statusBarVC.view addSubview:pickerBtn];
    }
    gActiveDockPickerButton = pickerBtn;

    UIButton *fullBtn = (UIButton *)[statusBarVC.view viewWithTag:kCACarPlayDockFullBtnTag];
    if (!fullBtn) {
        fullBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        fullBtn.tag = kCACarPlayDockFullBtnTag;
        fullBtn.exclusiveTouch = YES;
        [fullBtn setTitle:@"⛶" forState:UIControlStateNormal];
        [fullBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        fullBtn.titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightBold];
        fullBtn.backgroundColor = [UIColor colorWithRed:0.80 green:0.16 blue:0.22 alpha:0.92];
        fullBtn.layer.cornerRadius = 8.0;
        fullBtn.layer.borderWidth = 1.0;
        fullBtn.layer.borderColor = [UIColor colorWithRed:1.0 green:0.52 blue:0.54 alpha:0.75].CGColor;
        [fullBtn addTarget:[CACarPlayDockTarget shared]
                    action:@selector(handleDockFullButtonTapped)
          forControlEvents:UIControlEventTouchUpInside];
        [statusBarVC.view addSubview:fullBtn];
    }
    gActiveDockFullButton = fullBtn;

    BOOL showFullBtn = gSBOverlayVisible && (gSBMode == 1) && !gSBFullActive;
    fullBtn.hidden = !showFullBtn;

    CGRect sbBounds = statusBarVC.view.bounds;
    if (sbBounds.size.width < 20 || sbBounds.size.height < 20) return;

    UIView *homeBtn = [statusBarVC respondsToSelector:@selector(homeButton)] ? [statusBarVC homeButton] : nil;
    BOOL isVertical = (sbBounds.size.height >= sbBounds.size.width);
    if (isVertical) {
        CGFloat side = MIN(sbBounds.size.width - 8.0, 38.0);
        CGFloat x = floor((sbBounds.size.width - side) * 0.5);
        CGFloat homeTopY = sbBounds.size.height - 44.0;
        if (homeBtn && homeBtn.superview) {
            CGRect hf = [homeBtn.superview convertRect:homeBtn.frame toView:statusBarVC.view];
            if (hf.origin.y > side + 10.0) {
                homeTopY = hf.origin.y;
            }
        }
        CGFloat splitH  = (sbBounds.size.height < 360.0) ? 26.0 : 31.0;
        CGFloat pickerH = (sbBounds.size.height < 360.0) ? 24.0 : 29.0;
        CGFloat fullH   = (sbBounds.size.height < 360.0) ? 23.0 : 28.0;
        CGFloat splitY  = homeTopY - splitH - 4.0;
        CGFloat pickerY = splitY - pickerH - 3.0;
        btn.frame = CGRectMake(x, splitY, side, splitH);
        pickerBtn.frame = CGRectMake(x, pickerY, side, pickerH);
        CGFloat topControlY = pickerY;
        if (showFullBtn) {
            CGFloat fullY = pickerY - fullH - 3.0;
            fullBtn.frame = CGRectMake(x, fullY, side, fullH);
            topControlY = fullY;
        }

        // Ensure CarPlay's 3 recent dock icons never overlap our Left Dock controls on 322pt VF8 bar
        SEL dockVCSel = NSSelectorFromString(@"appDockViewController");
        if ([statusBarVC respondsToSelector:dockVCSel]) {
            UIViewController *dockVC = ((id (*)(id, SEL))objc_msgSend)(statusBarVC, dockVCSel);
            UIView *dockView = ([dockVC isKindOfClass:[UIViewController class]] && dockVC.isViewLoaded) ? dockVC.view : nil;
            if (dockView && dockView.superview == statusBarVC.view) {
                CGFloat topFloor = 54.0;
                SEL sbVCSel = NSSelectorFromString(@"statusBarViewController");
                if ([statusBarVC respondsToSelector:sbVCSel]) {
                    UIViewController *topVC = ((id (*)(id, SEL))objc_msgSend)(statusBarVC, sbVCSel);
                    if ([topVC isKindOfClass:[UIViewController class]] && topVC.isViewLoaded && topVC.view) {
                        topFloor = MAX(46.0, CGRectGetMaxY(topVC.view.frame) + 3.0);
                    }
                }
                CGRect df = dockView.frame;
                if (CGRectGetMaxY(df) > topControlY - 3.0) {
                    df.origin.y = MAX(topFloor, topControlY - 3.0 - df.size.height);
                    dockView.frame = df;
                }
            }
        }
    } else {
        CGFloat side = MIN(sbBounds.size.height - 8.0, 36.0);
        CGFloat y = floor((sbBounds.size.height - side) * 0.5);
        CGFloat x = sbBounds.size.width - side - 54.0;
        if (homeBtn && homeBtn.superview) {
            CGRect hf = [homeBtn.superview convertRect:homeBtn.frame toView:statusBarVC.view];
            if (hf.origin.x > side + 10.0) {
                x = hf.origin.x - side - 6.0;
            }
        }
        btn.frame = CGRectMake(x, y, side, side);
        pickerBtn.frame = CGRectMake(MAX(4.0, x - side - 4.0), y, side, side);
        if (showFullBtn) {
            fullBtn.frame = CGRectMake(MAX(4.0, pickerBtn.frame.origin.x - side - 4.0), y, side, side);
        }
    }
    [statusBarVC.view bringSubviewToFront:btn];
    [statusBarVC.view bringSubviewToFront:pickerBtn];
    if (showFullBtn) {
        [statusBarVC.view bringSubviewToFront:fullBtn];
    }
}

#pragma mark - UDP Command Listener (SpringBoard State Sync & PC USB Head-Unit Bridge)

static void CAStartCarPlayAppUDPListener(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        int fd = socket(AF_INET, SOCK_DGRAM, 0);
        if (fd < 0) return;
        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
        CASetSocketNonBlockingSafe(fd);

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(49723);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
            close(fd);
            return;
        }
        gCPListenFD = fd;
        gCPUDPQueue = dispatch_queue_create("com.carair.carplay.udp", DISPATCH_QUEUE_SERIAL);
        dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, gCPUDPQueue);
        dispatch_source_set_event_handler(src, ^{
            char buf[1536];
            for (int iter = 0; iter < 32; iter++) {
                struct sockaddr_in peer;
                socklen_t plen = sizeof(peer);
                ssize_t n = recvfrom(gCPListenFD, buf, sizeof(buf) - 1, MSG_DONTWAIT, (struct sockaddr *)&peer, &plen);
                if (n <= 0) break;
                buf[n] = '\0';
                NSString *msg = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
                if (!msg.length) continue;

                if ([msg hasPrefix:@"SB_STATE|"]) {
                    BOOL vis = gSBOverlayVisible;
                    BOOL spl = gSBSplitActive;
                    NSInteger modeVal = gSBMode;
                    BOOL fullVal = gSBFullActive;
                    for (NSString *p in [[msg substringFromIndex:9] componentsSeparatedByString:@"|"]) {
                        if ([p hasPrefix:@"visible="]) vis = [[p substringFromIndex:8] boolValue];
                        else if ([p hasPrefix:@"split="]) spl = [[p substringFromIndex:6] boolValue];
                        else if ([p hasPrefix:@"mode="]) modeVal = [[p substringFromIndex:5] integerValue];
                        else if ([p hasPrefix:@"full="]) fullVal = [[p substringFromIndex:5] boolValue];
                    }
                    dispatch_async(dispatch_get_main_queue(), ^{
                        gSBOverlayVisible = vis;
                        gSBSplitActive = spl;
                        gSBMode = modeVal;
                        gSBFullActive = fullVal;
                        CAUpdateDockSplitButtonHighlight();
                    });
                } else if ([msg isEqualToString:@"SB_QUERY_ATTACH"]) {
                    CASendToSpringBoard([NSString stringWithFormat:@"CP_VER|2.4.9|%d", getpid()]);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (gCurrentDashboard) {
                            CASendDashboardAttach(gCurrentDashboard, @"SBQuery");
                        }
                    });
                } else if ([msg hasPrefix:@"HU_SIM|"]) {
                    // Commands arriving from the Windows PC CarPlay Head-Unit Emulator over USB -> routed THROUGH real CarPlay.app!
                    NSArray<NSString *> *parts = [msg componentsSeparatedByString:@"|"];
                    NSString *sub = (parts.count >= 2) ? parts[1] : @"";
                    NSString *simMetrics = (parts.count >= 3 && [parts[2] containsString:@","])
                        ? [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@"|"]
                        : @"0.0,0.0,582.0,360.0|640.0,360.0|1|1|HEADUNIT_USB_SIM";

                    if ([sub isEqualToString:@"HELLO"]) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            CAReconcileCarPlayApplicationLibrary(nil);
                        });
                        CALogInfo(@"CARPLAY", @"[PC HEAD-UNIT] Connected to real com.apple.CarPlayApp (pid=%d)! Forwarding CP_ATTACH to SpringBoard.", getpid());
                        CASendToSpringBoard([NSString stringWithFormat:@"CP_ATTACH|%@", simMetrics]);
                    } else if ([sub isEqualToString:@"TAP_ICON"] && parts.count >= 3) {
                        NSString *bid = parts[2];
                        NSString *m = (parts.count >= 4)
                            ? [[parts subarrayWithRange:NSMakeRange(3, parts.count - 3)] componentsJoinedByString:@"|"]
                            : @"0.0,0.0,582.0,360.0|640.0,360.0|1|1|HEADUNIT_USB_SIM";
                        CALogInfo(@"CARPLAY", @"[PC HEAD-UNIT -> CarPlay.app -> SpringBoard] CP_OPEN %@", bid);
                        CASendToSpringBoard([NSString stringWithFormat:@"CP_OPEN|%@|%@", bid, m]);
                    } else if ([sub isEqualToString:@"OPEN_SPLIT"] && parts.count >= 3) {
                        NSString *bid = parts[2];
                        NSString *m = (parts.count >= 4)
                            ? [[parts subarrayWithRange:NSMakeRange(3, parts.count - 3)] componentsJoinedByString:@"|"]
                            : @"0.0,0.0,582.0,360.0|640.0,360.0|1|1|HEADUNIT_USB_SIM";
                        CALogInfo(@"CARPLAY", @"[PC HEAD-UNIT -> CarPlay.app -> SpringBoard] CP_OPEN_SPLIT %@", bid);
                        CASendToSpringBoard([NSString stringWithFormat:@"CP_OPEN_SPLIT|%@|%@", bid, m]);
                    } else if ([sub isEqualToString:@"TAP_SPLIT"]) {
                        CALogInfo(@"CARPLAY", @"[PC HEAD-UNIT -> CarPlay.app -> SpringBoard] CP_SPLIT_TOGGLE");
                        CASendToSpringBoard([NSString stringWithFormat:@"CP_SPLIT_TOGGLE|%@", simMetrics]);
                    } else if ([sub isEqualToString:@"TAP_FULL"]) {
                        CALogInfo(@"CARPLAY", @"[PC HEAD-UNIT -> CarPlay.app -> SpringBoard] CP_MODE_FULL");
                        CASendToSpringBoard([NSString stringWithFormat:@"CP_MODE_FULL|%@", simMetrics]);
                    } else if ([sub isEqualToString:@"TAP_PICKER"]) {
                        CALogInfo(@"CARPLAY", @"[PC HEAD-UNIT -> CarPlay.app -> SpringBoard] CP_SPLIT_PICKER");
                        CASendToSpringBoard([NSString stringWithFormat:@"CP_SPLIT_PICKER|%@", simMetrics]);
                    } else if ([sub isEqualToString:@"TAP_HOME"]) {
                        CALogInfo(@"CARPLAY", @"[PC HEAD-UNIT -> CarPlay.app -> SpringBoard] CP_HOME");
                        CASendToSpringBoard(@"CP_HOME");
                    }
                    NSString *ack = [NSString stringWithFormat:@"HU_OK|pid=%d|apps=%lu",
                                     getpid(), (unsigned long)[CAPrefs shared].bridgedBundleIDs.count];
                    NSData *ackData = [ack dataUsingEncoding:NSUTF8StringEncoding];
                    sendto(gCPListenFD, ackData.bytes, ackData.length, MSG_DONTWAIT, (const struct sockaddr *)&peer, plen);
                }
            }
        });
        dispatch_resume(src);
        gCPListenSource = src;
        CALogInfo(@"IPC", @"CarPlay.app UDP command listener ready on 127.0.0.1:49723 (bg serial queue + MSG_DONTWAIT)");
    });
}

#pragma mark - CarKit & DashBoard Hooks Inside com.apple.CarPlayApp

static CRCarPlayAppDeclaration *CAEnsureBridgedDeclarationInCarPlay(CRCarPlayAppDeclaration *decl, NSString *bundleID, NSString *path) {
    if (![CAPrefs shared].enabled || !bundleID.length || ![[CAPrefs shared] isAppBridged:bundleID]) {
        return decl;
    }
    if (!decl) {
        decl = CABuildSyntheticDeclaration(bundleID, path);
    } else if ([CAPrefs shared].forcePhoneModeForNavApps) {
        if ([decl respondsToSelector:@selector(setSupportsTemplates:)]) {
            [decl setSupportsTemplates:NO];
        }
        SEL dashNavSel = NSSelectorFromString(@"setSupportsDashboardNavigation:");
        if ([decl respondsToSelector:dashNavSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(decl, dashNavSel, NO);
        }
        SEL clusterNavSel = NSSelectorFromString(@"setSupportsInstrumentClusterNavigation:");
        if ([decl respondsToSelector:clusterNavSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(decl, clusterNavSel, NO);
        }
    }
    return decl;
}

static CRCarPlayAppPolicy *CAApplyBridgedPolicyInCarPlay(CRCarPlayAppPolicy *policy, NSString *bid) {
    if (![CAPrefs shared].enabled || !bid.length || ![[CAPrefs shared] isAppBridged:bid]) {
        return policy;
    }
    if (!policy) {
        Class polCls = NSClassFromString(@"CRCarPlayAppPolicy");
        if (polCls) policy = [[polCls alloc] init];
    }
    if (!policy) return nil;

    [policy setCarPlaySupported:YES];
    [policy setCanDisplayOnCarScreen:YES];
    [policy setBadgesAppIcon:YES];
    [policy setShowsNotifications:YES];
    [policy setLaunchUsingSiri:NO];
    [policy setLaunchNotificationsUsingSiri:NO];
    [policy setLaunchUsingMusicUIService:NO];
    [policy setLaunchUsingTemplateUI:NO];
    if ([policy applicationCategory] == 0) {
        [policy setApplicationCategory:16];
    }
    return policy;
}

%hook FBSApplicationLibraryConfiguration

- (void)setInstalledApplicationFilter:(BOOL (^)(id proxy))filter {
    if (!filter) {
        %orig(filter);
        return;
    }
    BOOL (^origFilter)(id) = [filter copy];
    BOOL (^wrapped)(id) = ^BOOL(id proxy) {
        if (origFilter(proxy)) return YES;
        if (![CAPrefs shared].enabled || !proxy) return NO;
        NSString *bid = CABundleIDFromDashboardObject(proxy);
        if (!bid.length && [proxy respondsToSelector:@selector(applicationIdentifier)]) {
            bid = [(id)proxy performSelector:@selector(applicationIdentifier)];
        }
        if (bid.length && [[CAPrefs shared] isAppBridged:bid]) {
            if ([proxy isKindOfClass:NSClassFromString(@"LSApplicationProxy")]) {
                return CAIsSafeInstalledApplicationProxy((LSApplicationProxy *)proxy);
            }
            return YES;
        }
        return NO;
    };
    %orig(wrapped);
}

%end

%hook DashBoard

- (id)_newApplicationLibrary {
    id lib = %orig;
    if (lib) {
        gActiveAppLibrary = lib;
        dispatch_async(dispatch_get_main_queue(), ^{
            CAReconcileCarPlayApplicationLibrary(lib);
        });
    }
    return lib;
}

%end

%hook CRCarPlayAppDeclaration

+ (id)declarationForBundleIdentifier:(NSString *)bundleID entitlements:(id)ents infoPlist:(id)info {
    return CAEnsureBridgedDeclarationInCarPlay(%orig, bundleID, nil);
}

+ (id)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents {
    return CAEnsureBridgedDeclarationInCarPlay(%orig, bundleID, nil);
}

+ (id)declarationForBundleIdentifier:(NSString *)bundleID info:(id)info entitlements:(id)ents bundlePath:(NSString *)path {
    return CAEnsureBridgedDeclarationInCarPlay(%orig, bundleID, path);
}

+ (id)declarationForAppProxy:(LSApplicationProxy *)proxy {
    NSString *bid = [proxy respondsToSelector:@selector(applicationIdentifier)] ? [proxy applicationIdentifier] : nil;
    return CAEnsureBridgedDeclarationInCarPlay(%orig, bid, nil);
}

%end

%hook CRCarPlayAppPolicyEvaluator

- (CRCarPlayAppPolicy *)effectivePolicyForAppDeclaration:(CRCarPlayAppDeclaration *)decl {
    NSString *bid = (decl && [decl respondsToSelector:@selector(bundleIdentifier)]) ? decl.bundleIdentifier : nil;
    return CAApplyBridgedPolicyInCarPlay(%orig, bid);
}

- (CRCarPlayAppPolicy *)effectivePolicyForAppDeclaration:(CRCarPlayAppDeclaration *)decl
                         inVehicleWithCertificateSerial:(id)serial {
    NSString *bid = (decl && [decl respondsToSelector:@selector(bundleIdentifier)]) ? decl.bundleIdentifier : nil;
    return CAApplyBridgedPolicyInCarPlay(%orig, bid);
}

%end

%hook DBEnvironmentConfiguration

- (CRCarPlayAppPolicy *)policyForApplicationInfo:(id)appInfo {
    NSString *bid = CABundleIDFromDashboardObject(appInfo);
    return CAApplyBridgedPolicyInCarPlay(%orig, bid);
}

%end

%hook DBApplicationInfo

- (void)_loadFromProxy:(LSApplicationProxy *)proxy {
    %orig;
    NSString *bid = [self bundleIdentifier];
    if ([CAPrefs shared].enabled && bid.length && [[CAPrefs shared] isAppBridged:bid]) {
        if (![self carPlayDeclaration]) {
            CRCarPlayAppDeclaration *decl = CABuildSyntheticDeclaration(bid, nil);
            Ivar iv = class_getInstanceVariable([self class], "_carPlayDeclaration");
            if (iv && decl) {
                object_setIvar(self, iv, decl);
            }
        }
    }
}

- (CRCarPlayAppDeclaration *)carPlayDeclaration {
    CRCarPlayAppDeclaration *orig = %orig;
    NSString *bid = [self bundleIdentifier];
    if (!orig && [CAPrefs shared].enabled && bid.length && [[CAPrefs shared] isAppBridged:bid]) {
        orig = CABuildSyntheticDeclaration(bid, nil);
    }
    return orig;
}

- (BOOL)isValid {
    if ([CAPrefs shared].enabled && [[CAPrefs shared] isAppBridged:[self bundleIdentifier]]) {
        if ([self respondsToSelector:@selector(isInstalled)] && ![(id)self isInstalled]) {
            return %orig;
        }
        return YES;
    }
    return %orig;
}

- (BOOL)isHidden {
    if ([CAPrefs shared].enabled && [[CAPrefs shared] isAppBridged:[self bundleIdentifier]]) {
        return NO;
    }
    return %orig;
}

- (BOOL)presentsFullScreen {
    if ([CAPrefs shared].enabled && [[CAPrefs shared] isAppBridged:[self bundleIdentifier]]) {
        return NO;
    }
    return %orig;
}

%end

%hook DBIconModel

- (NSArray<NSString *> *)hiddenBundleIdentifiers {
    NSArray<NSString *> *orig = %orig;
    if (![CAPrefs shared].enabled || !orig.count) return orig;
    NSMutableArray<NSString *> *filtered = [NSMutableArray arrayWithCapacity:orig.count];
    for (NSString *bid in orig) {
        if (![[CAPrefs shared] isAppBridged:bid]) {
            [filtered addObject:bid];
        }
    }
    return filtered;
}

- (BOOL)isIconVisible:(id)icon {
    if ([CAPrefs shared].enabled && icon) {
        NSString *bid = CABundleIDFromDashboardObject(icon);
        if (bid.length && [[CAPrefs shared] isAppBridged:bid]) {
            return YES;
        }
    }
    return %orig;
}

%end

%hook DBLeafIconDataSource

- (UIImage *)icon:(id)icon imageWithInfo:(struct SBIconImageInfo)info {
    UIImage *orig = %orig;
    if (orig) return orig;
    NSString *bid = nil;
    if ([self respondsToSelector:@selector(identifier)]) {
        bid = [(id)self performSelector:@selector(identifier)];
    }
    if (!bid.length && icon && [icon respondsToSelector:@selector(applicationBundleID)]) {
        bid = [icon performSelector:@selector(applicationBundleID)];
    }
    if (bid.length && [UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        return [UIImage _applicationIconImageForBundleIdentifier:bid format:2 scale:(info.scale > 0 ? info.scale : 2.0)];
    }
    return orig;
}

%end

#pragma mark - Icon Tap, Dock Tap, Split Button & Home Button Hooks Inside CarPlay.app

#pragma mark - 5-Column Widescreen Grid & Long-Press Split Gesture (EthanArbuckle/carplay-cast Referenced)

%hook SBIconListGridLayoutConfiguration

- (NSUInteger)numberOfPortraitColumns {
    NSUInteger orig = %orig;
    if ([CAPrefs shared].enabled && [CAPrefs shared].carPlayFiveColumnGrid && orig == 4) {
        return 5;
    }
    return orig;
}

%end

%hook SBIconView

- (void)setIcon:(id)icon {
    %orig;
    if (![CAPrefs shared].enabled) return;
    static const void *kCALongPressInstalledKey = &kCALongPressInstalledKey;
    if (!objc_getAssociatedObject(self, kCALongPressInstalledKey)) {
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
                                            initWithTarget:[CACarPlayDockTarget shared]
                                                    action:@selector(handleHomeIconLongPressed:)];
        lp.minimumPressDuration = 0.95;
        lp.cancelsTouchesInView = YES;
        [self addGestureRecognizer:lp];
        objc_setAssociatedObject(self, kCALongPressInstalledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

%end

%hook SBHIconManager

- (void)iconTapped:(id)iconView {
    if ([CAPrefs shared].enabled && iconView) {
        id icon = [iconView respondsToSelector:@selector(icon)] ? [iconView performSelector:@selector(icon)] : nil;
        NSString *bid = CABundleIDFromDashboardObject(icon);
        if ([bid isEqualToString:@"com.apple.Music"]) {
            CASendToSpringBoard(@"CP_MUSIC_ALLOW|1");
        }
        if (bid.length && [[CAPrefs shared] isAppBridged:bid]) {
            CARequestOpenBridgedAppFromCarPlay(bid, gCurrentDashboard, @"SBHIconManager");
            return;
        }
        if (gSBOverlayVisible) {
            CASendToSpringBoard(@"CP_HIDE");
        }
    }
    %orig;
}

%end

%hook DBDashboardHomeViewController

- (void)iconManager:(id)mgr launchIconForIconView:(id)iconView {
    if ([CAPrefs shared].enabled && iconView) {
        id icon = [iconView respondsToSelector:@selector(icon)] ? [iconView performSelector:@selector(icon)] : nil;
        NSString *bid = CABundleIDFromDashboardObject(icon);
        if ([bid isEqualToString:@"com.apple.Music"]) {
            CASendToSpringBoard(@"CP_MUSIC_ALLOW|1");
        }
        if (bid.length && [[CAPrefs shared] isAppBridged:bid]) {
            CARequestOpenBridgedAppFromCarPlay(bid, gCurrentDashboard, @"HomeVCLaunchIcon");
            return;
        }
        if (gSBOverlayVisible) {
            CASendToSpringBoard(@"CP_HIDE");
        }
    }
    %orig;
}

%end

%hook DBAppDockViewController

- (void)_dockButtonPressed:(id)sender {
    if ([CAPrefs shared].enabled && sender) {
        NSString *bid = CABundleIDFromDashboardObject(sender);
        if ([bid isEqualToString:@"com.apple.Music"]) {
            CASendToSpringBoard(@"CP_MUSIC_ALLOW|1");
        }
        if (bid.length) {
            if ([[CAPrefs shared] isAppBridged:bid]) {
                CARequestOpenBridgedAppFromCarPlay(bid, gCurrentDashboard, @"DBAppDock");
                return;
            } else if (gSBOverlayVisible) {
                CASendToSpringBoard(@"CP_HIDE");
            }
        }
    }
    %orig;
}

%end

%hook DBRootStatusBarViewController

- (void)viewDidLoad {
    %orig;
    CAInjectAndLayoutSplitButtonInStatusBarVC(self);
}

- (void)viewDidLayoutSubviews {
    %orig;
    CAInjectAndLayoutSplitButtonInStatusBarVC(self);
    if (gCurrentDashboard) {
        CASendDashboardAttach(gCurrentDashboard, @"StatusBarVCLayout");
    }
}

- (void)homeButtonUp:(id)sender {
    if ([CAPrefs shared].enabled && gSBOverlayVisible) {
        CALogInfo(@"CARPLAY", @"[CarPlay.app -> SpringBoard] Home button pressed while CarAir active -> CP_HOME");
        gSBOverlayVisible = NO;
        CAUpdateDockSplitButtonHighlight();
        CASendToSpringBoard(@"CP_HOME");
        UIView *hb = [self respondsToSelector:@selector(homeButton)] ? [self homeButton] : nil;
        SEL cancelSel = NSSelectorFromString(@"homeButtonCancel:");
        if (hb && [hb respondsToSelector:cancelSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(hb, cancelSel, sender);
            return;
        }
    }
    %orig;
}

%end

%hook DBDashboardRootViewController

- (void)viewDidLayoutSubviews {
    %orig;
    if (gCurrentDashboard) {
        CASendDashboardAttach(gCurrentDashboard, @"RootVCLayout");
    }
}

%end

%hook DBFocusController

- (void)takeWithPriority:(double)priority
                  reason:(NSString *)reason
               forWindow:(UIWindow *)window
        bundleIdentifier:(NSString *)bundleID
                     pid:(int)pid
                   scene:(id)scene
                 heading:(NSUInteger)heading
            focusedFrame:(CGRect)frame {
    %orig;
    if (gSBOverlayVisible && window && ![reason isEqualToString:@"notification"]) {
        NSString *wCls = NSStringFromClass([window class]) ?: @"";
        if ([wCls containsString:@"Siri"] || [bundleID isEqualToString:@"com.apple.InCallService"]) {
            CALogInfo(@"CARPLAY", @"CarPlay Siri/Call took focus (%@ / %@) -> hiding CarAir overlay temporarily", wCls, reason);
            gSBOverlayVisible = NO;
            CAUpdateDockSplitButtonHighlight();
            CASendToSpringBoard(@"CP_HIDE");
        }
    }
}

%end

%hook DBDashboard

- (id)initWithWindowScene:(UIWindowScene *)windowScene environmentConfiguration:(DBEnvironmentConfiguration *)env {
    DBDashboard *dash = %orig;
    if (dash) {
        gCurrentDashboard = dash;
        gCarPlayScreenUnavailable = NO;
        gLastDashboardConnectAt = [[NSDate date] timeIntervalSince1970];
        dispatch_async(dispatch_get_main_queue(), ^{
            CAReconcileCarPlayApplicationLibrary(nil);
            CASendDashboardAttach(dash, @"initWithWindowScene");
        });
    }
    return dash;
}

- (void)handleConnect {
    %orig;
    gCurrentDashboard = self;
    gCarPlayScreenUnavailable = NO;
    gLastDashboardConnectAt = [[NSDate date] timeIntervalSince1970];
    CAReconcileCarPlayApplicationLibrary(nil);
    CASendDashboardAttach(self, @"handleConnect");
}

- (void)_handleCarPlayUIReady {
    %orig;
    gCurrentDashboard = self;
    gCarPlayScreenUnavailable = NO;
    gLastDashboardConnectAt = [[NSDate date] timeIntervalSince1970];
    CAReconcileCarPlayApplicationLibrary(nil);
    CASendDashboardAttach(self, @"carPlayUIReady");
}

- (void)_screenDidBecomeAvailable:(id)arg1 {
    %orig;
    gCurrentDashboard = self;
    gCarPlayScreenUnavailable = NO;
    gLastDashboardConnectAt = [[NSDate date] timeIntervalSince1970];
    CASendDashboardAttach(self, @"screenDidBecomeAvailable");
}

- (void)_updateWindowFrames {
    %orig;
    CASendDashboardAttach(self, @"updateWindowFrames");
}

- (void)environmentConfiguration:(id)env
viewAreaDidChangeFromViewAreaFrame:(CGRect)fromFrame
                  safeAreaInsets:(UIEdgeInsets)fromInsets
                 toViewAreaFrame:(CGRect)toFrame
                  safeAreaInsets:(UIEdgeInsets)toInsets
                        duration:(double)duration
           transitionControlType:(NSUInteger)ctrlType {
    %orig;
    CASendDashboardAttach(self, @"viewAreaDidChange");
}

- (BOOL)preflightRequiredForApplicationInfo:(id)appInfo {
    NSString *bid = CABundleIDFromDashboardObject(appInfo);
    if ([CAPrefs shared].enabled && bid.length && [[CAPrefs shared] isAppBridged:bid]) {
        return NO;
    }
    return %orig;
}

- (void)_createBackgroundSceneForTemplateAppBundleID:(NSString *)bundleID {
    if ([CAPrefs shared].enabled && [CAPrefs shared].forcePhoneModeForNavApps &&
        bundleID.length && [[CAPrefs shared] isAppBridged:bundleID]) {
        CALogInfo(@"CARPLAY", @"Blocked CarPlay background CPTemplate scene for bridged app: %@", bundleID);
        return;
    }
    %orig;
}

- (void)_launchAppWithInfo:(id)appOrLaunchInfo forURL:(NSURL *)url {
    NSString *bid = CABundleIDFromDashboardObject(appOrLaunchInfo);
    if ([CAPrefs shared].enabled && bid.length) {
        if ([[CAPrefs shared] isAppBridged:bid]) {
            NSTimeInterval sinceConnect = [[NSDate date] timeIntervalSince1970] - gLastDashboardConnectAt;
            if (!url && [CAPrefs isNavigationBundleID:bid] && sinceConnect >= 0.0 && sinceConnect < 4.0) {
                CALogInfo(@"CARPLAY", @"Blocked automatic OEM CarPlay startup launch of %@ (%.2fs after connect) so map stays closed until user opens it.",
                          bid, sinceConnect);
                return;
            }
            CARequestOpenBridgedAppFromCarPlay(bid, self, @"_launchAppWithInfo");
            return;
        } else if (gSBOverlayVisible) {
            CASendToSpringBoard(@"CP_HIDE");
        }
    }
    %orig;
}

- (void)_homeTapped:(id)sender {
    if (gSBOverlayVisible) {
        gSBOverlayVisible = NO;
        CAUpdateDockSplitButtonHighlight();
        CASendToSpringBoard(@"CP_HOME");
    }
    %orig;
}

- (void)_handleHomeEvent:(id)event {
    if (gSBOverlayVisible) {
        gSBOverlayVisible = NO;
        CAUpdateDockSplitButtonHighlight();
        CASendToSpringBoard(@"CP_HOME");
    }
    %orig;
}

- (void)_handleReturnToHomeScreenEvent:(id)event {
    if (gSBOverlayVisible) {
        gSBOverlayVisible = NO;
        CAUpdateDockSplitButtonHighlight();
        CASendToSpringBoard(@"CP_HOME");
    }
    %orig;
}

- (BOOL)handleACHomeUp:(NSUInteger)arg1 {
    if (gSBOverlayVisible) {
        gSBOverlayVisible = NO;
        CAUpdateDockSplitButtonHighlight();
        CASendToSpringBoard(@"CP_HOME");
    }
    return %orig;
}

- (void)lockOutController:(id)ctrl
 didChangeFromLockoutMode:(NSInteger)fromMode
            toLockOutMode:(NSInteger)toMode
                 animated:(BOOL)anim
               takeScreen:(BOOL)take {
    if ([CAPrefs shared].enabled && [CAPrefs shared].keepAliveWhenLocked && toMode != 0) {
        %orig(ctrl, fromMode, 0, NO, NO);
        return;
    }
    %orig;
}

- (void)_screenDidBecomeUnavailable:(id)arg1 {
    gCarPlayScreenUnavailable = YES;
    CASendToSpringBoard(@"CP_UNAVAILABLE");
    %orig;
}

- (void)invalidate {
    gCarPlayScreenUnavailable = YES;
    if (gCurrentDashboard == self) {
        gCurrentDashboard = nil;
    }
    CASendToSpringBoard(@"CP_DETACH");
    %orig;
}

%end

%hook DBEnvironmentConfiguration

- (void)session:(id)session
 didSetViewArea:(id)viewArea
    forScreenID:(id)screenID
   withDuration:(double)duration
transitionControlType:(NSUInteger)ctrlType {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DBDashboard *d = CAResolveActiveDashboard();
        if (d) {
            CASendDashboardAttach(d, @"viewAreaChanged");
        }
    });
}

%end

%ctor {
    @autoreleasepool {
        dlopen("/System/Library/PrivateFrameworks/CarKit.framework/CarKit", RTLD_NOW);
        dlopen("/System/Library/PrivateFrameworks/CarPlayServices.framework/CarPlayServices", RTLD_NOW);
        dlopen("/System/Library/PrivateFrameworks/CarPlaySupport.framework/CarPlaySupport", RTLD_NOW);
        dlopen("/System/Library/PrivateFrameworks/DashBoard.framework/DashBoard", RTLD_NOW);
        dlopen("/System/Library/PrivateFrameworks/SpringBoardHome.framework/SpringBoardHome", RTLD_NOW);

        [CAPrefs shared];
        CALogInstallCrashAndMemoryMonitors(@"CarPlayApp");
        CAStartCarPlayAppUDPListener();

        int prefToken = 0;
        notify_register_dispatch("com.carair.prefs.changed", &prefToken, dispatch_get_main_queue(), ^(__unused int t) {
            [[CAPrefs shared] reload];
            CAReconcileCarPlayApplicationLibrary(nil);
            if (gCurrentDashboard) {
                CASendDashboardAttach(gCurrentDashboard, @"prefsChanged");
            }
        });

        // Dynamic iOS 16 (DashBoard.framework DB*) + iOS 15 (CarPlay.app built-in CAR*) runtime class resolution
        // Verified against real iOS 16.7.12 (20H364) and real iOS 15.8.4 (19H390) CarPlay.app binaries!
        Class dashAppCls = objc_getClass("DashBoard") ?: objc_getClass("CARApplication");
        Class dashCls    = objc_getClass("DBDashboard") ?: objc_getClass("CARDashboard");
        Class rootVCCls  = objc_getClass("DBDashboardRootViewController") ?: objc_getClass("_CARDashboardRootViewController");
        Class homeVCCls  = objc_getClass("DBDashboardHomeViewController")
                        ?: objc_getClass("_DBDashboardHomeViewController")
                        ?: objc_getClass("_CARDashboardHomeViewController");
        Class sbVCCls    = objc_getClass("DBRootStatusBarViewController") ?: objc_getClass("CARRootStatusBarViewController");
        Class dockVCCls  = objc_getClass("DBAppDockViewController") ?: objc_getClass("CARAppDockViewController");
        Class envCls     = objc_getClass("DBEnvironmentConfiguration") ?: objc_getClass("CAREnvironmentConfiguration");
        Class appInfCls  = objc_getClass("DBApplicationInfo") ?: objc_getClass("CARApplicationInfo");
        Class iconMdCls  = objc_getClass("DBIconModel") ?: objc_getClass("CARIconModel");
        Class leafDsCls  = objc_getClass("DBLeafIconDataSource") ?: objc_getClass("CARLeafIconDataSource");
        Class focusCls   = objc_getClass("DBFocusController") ?: objc_getClass("CARFocusController");

        CALogInfo(@"BOOT", @"CarAirCarPlay v2.4.9 loaded inside com.apple.CarPlayApp (pid=%d, bridgedApps=%lu, dashCls=%@, rootVC=%@, homeVC=%@)!",
                  getpid(), (unsigned long)[CAPrefs shared].bridgedBundleIDs.count,
                  dashCls ? NSStringFromClass(dashCls) : @"nil",
                  rootVCCls ? NSStringFromClass(rootVCCls) : @"nil",
                  homeVCCls ? NSStringFromClass(homeVCCls) : @"nil");
        %init(DashBoard = dashAppCls,
              DBDashboard = dashCls,
              DBDashboardRootViewController = rootVCCls,
              DBDashboardHomeViewController = homeVCCls,
              DBRootStatusBarViewController = sbVCCls,
              DBAppDockViewController = dockVCCls,
              DBEnvironmentConfiguration = envCls,
              DBApplicationInfo = appInfCls,
              DBIconModel = iconMdCls,
              DBLeafIconDataSource = leafDsCls,
              DBFocusController = focusCls);

        CASendToSpringBoard([NSString stringWithFormat:@"CP_VER|2.4.9|%d", getpid()]);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CASendToSpringBoard([NSString stringWithFormat:@"CP_VER|2.4.9|%d", getpid()]);
            CAReconcileCarPlayApplicationLibrary(nil);
            DBDashboard *d = CAResolveActiveDashboard();
            if (d) {
                CASendDashboardAttach(d, @"ctorLateAttach");
            }
        });
    }
}
