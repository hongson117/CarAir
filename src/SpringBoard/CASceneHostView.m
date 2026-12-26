#import "CASceneHostView.h"
#import "CAAppLauncher.h"
#import "CAIPCBridge.h"
#import "CAPrefs.h"
#import "CALogger.h"
#include <notify.h>

static void CASyncYouTubeIPadLogicalSize(CGSize sz) {
    static int sYTiPadSizeTok = -1;
    static uint64_t sLastPacked = 0;
    if (sYTiPadSizeTok == -1) {
        notify_register_check("com.carair.yt.ipad.size", &sYTiPadSizeTok);
    }
    uint64_t w = (uint64_t)llround(MAX(768.0, MIN(1200.0, sz.width)));
    uint64_t h = (uint64_t)llround(MAX(500.0, MIN(900.0, sz.height)));
    uint64_t packed = (w << 16) | (h & 0xFFFFULL);
    if (sYTiPadSizeTok != -1 && sLastPacked != packed) {
        sLastPacked = packed;
        notify_set_state(sYTiPadSizeTok, packed);
    }
}

static CGSize CAComputeYouTubeIPadLogicalSizeForPane(CGRect b) {
    if (b.size.width < 120.0 || b.size.height < 120.0) {
        return CGSizeMake(1007.0, 600.0);
    }
    CGFloat targetW = (b.size.width < 460.0) ? 900.0 : 960.0;
    CGFloat aspect = b.size.width / MAX(b.size.height, 1.0);
    CGFloat logicalW = targetW;
    CGFloat logicalH = round(logicalW / MAX(aspect, 0.5));
    if (logicalH < 600.0) {
        logicalH = 600.0;
        logicalW = round(logicalH * aspect);
    }
    if (logicalW > 1120.0) {
        logicalW = 1120.0;
        logicalH = round(logicalW / MAX(aspect, 0.5));
    }
    if (logicalH > 780.0) {
        logicalH = 780.0;
        logicalW = round(logicalH * aspect);
    }
    return CGSizeMake(logicalW, logicalH);
}

static void CASyncYouTubeIPadDarwinState(BOOL active) {
    static int sYTiPadTok = -1;
    static int sLastVal = -1;
    if (sYTiPadTok == -1) {
        notify_register_check("com.carair.yt.ipad", &sYTiPadTok);
    }
    int v = active ? 1 : 0;
    if (sYTiPadTok != -1 && sLastVal != v) {
        sLastVal = v;
        notify_set_state(sYTiPadTok, (uint64_t)v);
        notify_post("com.carair.yt.ipad");
        [[CAIPCBridge shared] sendKeyboardCommand:(active ? @"YT_IPAD_MODE|1" : @"YT_IPAD_MODE|0")
                                       toBundleID:@"com.google.ios.youtube"];
        CALogInfo(@"SPLIT", @"[YT-IPAD] YouTube 2-column iPad watch layout -> %d", v);
    }
}

@interface CASceneHostView ()
@property (nonatomic, copy, readwrite) NSString *bundleID;
@property (nonatomic, strong, readwrite) FBScene *hostedScene;
@property (nonatomic, strong) id<UIScenePresenter> presenter;
@property (nonatomic, weak) UIView *presentationView;
@property (nonatomic, strong) UIView *placeholderOverlay;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UIButton *retryButton;
@property (nonatomic, assign) CGRect lastAppliedLogicalFrame;
@property (nonatomic, assign) UIInterfaceOrientation lastAppliedOrientation;
@property (nonatomic, assign) NSInteger lastAppliedZoomMode;
@property (nonatomic, assign) NSUInteger loadGeneration;
@property (nonatomic, assign) NSUInteger crashRecoveryCount;
@property (nonatomic, assign) NSTimeInterval firstCrashRecoveryAt;
- (void)detachPresenterAndSceneRestore:(BOOL)restore resetIPadMode:(BOOL)resetIPad;
@end

@implementation CASceneHostView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithRed:0.07 green:0.07 blue:0.09 alpha:1.0];
        self.opaque = YES;
        self.clipsToBounds = YES;
        self.layer.cornerRadius = 10.0;
        if (@available(iOS 13.0, *)) {
            self.layer.cornerCurve = kCACornerCurveContinuous;
        }
        [self setupPlaceholderUI];
    }
    return self;
}

- (void)dealloc {
    [self teardownHostedSceneAndRestore:YES];
}

- (void)setupPlaceholderUI {
    _placeholderOverlay = [[UIView alloc] initWithFrame:self.bounds];
    _placeholderOverlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _placeholderOverlay.backgroundColor = [UIColor colorWithRed:0.08 green:0.08 blue:0.11 alpha:1.0];

    _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _iconView.contentMode = UIViewContentModeScaleAspectFit;
    _iconView.layer.cornerRadius = 13.0;
    _iconView.clipsToBounds = YES;
    _iconView.translatesAutoresizingMaskIntoConstraints = NO;

    if (@available(iOS 13.0, *)) {
        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.color = [UIColor whiteColor];
    } else {
        _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    }
    _spinner.translatesAutoresizingMaskIntoConstraints = NO;

    _statusLabel = [[UILabel alloc] init];
    _statusLabel.textColor = [UIColor colorWithWhite:0.88 alpha:1.0];
    _statusLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    _statusLabel.numberOfLines = 2;
    _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;

    _retryButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_retryButton setTitle:@"Mở lại ứng dụng" forState:UIControlStateNormal];
    [_retryButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _retryButton.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    _retryButton.backgroundColor = [UIColor colorWithRed:0.16 green:0.52 blue:0.96 alpha:1.0];
    _retryButton.layer.cornerRadius = 8.0;
    _retryButton.contentEdgeInsets = UIEdgeInsetsMake(6, 14, 6, 14);
    _retryButton.hidden = YES;
    _retryButton.translatesAutoresizingMaskIntoConstraints = NO;
    [_retryButton addTarget:self action:@selector(handleRetryTapped) forControlEvents:UIControlEventTouchUpInside];

    [_placeholderOverlay addSubview:_iconView];
    [_placeholderOverlay addSubview:_spinner];
    [_placeholderOverlay addSubview:_statusLabel];
    [_placeholderOverlay addSubview:_retryButton];
    [self addSubview:_placeholderOverlay];

    [NSLayoutConstraint activateConstraints:@[
        [_iconView.centerXAnchor constraintEqualToAnchor:_placeholderOverlay.centerXAnchor],
        [_iconView.centerYAnchor constraintEqualToAnchor:_placeholderOverlay.centerYAnchor constant:-32],
        [_iconView.widthAnchor constraintEqualToConstant:54],
        [_iconView.heightAnchor constraintEqualToConstant:54],

        [_spinner.centerXAnchor constraintEqualToAnchor:_placeholderOverlay.centerXAnchor],
        [_spinner.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:12],

        [_statusLabel.centerXAnchor constraintEqualToAnchor:_placeholderOverlay.centerXAnchor],
        [_statusLabel.topAnchor constraintEqualToAnchor:_spinner.bottomAnchor constant:8],
        [_statusLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:_placeholderOverlay.leadingAnchor constant:12],
        [_statusLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_placeholderOverlay.trailingAnchor constant:-12],

        [_retryButton.centerXAnchor constraintEqualToAnchor:_placeholderOverlay.centerXAnchor],
        [_retryButton.topAnchor constraintEqualToAnchor:_statusLabel.bottomAnchor constant:10]
    ]];
}

- (void)handleRetryTapped {
    if (self.bundleID.length) {
        self.crashRecoveryCount = 0;
        NSString *bid = self.bundleID;
        [[CAAppLauncher shared] clearUserClosedFlagForBundleID:bid];
        [self teardownHostedSceneAndRestore:NO];
        [self loadAppWithBundleID:bid];
    }
}

- (void)showClosedPlaceholderForBundleID:(NSString *)bundleID {
    NSString *bid = bundleID ?: self.bundleID;
    [self detachPresenterAndSceneRestore:NO resetIPadMode:NO];
    self.bundleID = bid;
    [self.spinner stopAnimating];
    NSString *appName = [[CAAppLauncher shared] displayNameForBundleID:bid];
    self.iconView.image = [[CAAppLauncher shared] iconForBundleID:bid];
    self.statusLabel.text = [NSString stringWithFormat:@"%@ đã tắt", appName];
    self.retryButton.hidden = NO;
    self.placeholderOverlay.hidden = NO;
    self.placeholderOverlay.alpha = 1.0;
}

- (void)refreshPresenterAfterScreenReturn {
    if (self.hidden || !self.bundleID.length) return;
    if ([[CAAppLauncher shared] wasAppRecentlyClosedByUser:self.bundleID]) return;

    if (!self.hostedScene || !self.hostedScene.isValid) {
        NSString *bid = self.bundleID;
        self.bundleID = nil;
        [self loadAppWithBundleID:bid];
        return;
    }

    if (!self.presenter || self.presenter.isInvalidated) {
        FBScene *sc = self.hostedScene;
        [self attachToScene:sc];
        return;
    }

    if (!self.presenter.isActive) {
        @try { [self.presenter activate]; } @catch (__unused NSException *e) {}
    }
    @try {
        [self.presenter modifyPresentationContext:^(UIMutableScenePresentationContext *ctx) {
            if ([ctx respondsToSelector:@selector(setAppearanceStyle:)]) {
                [ctx setAppearanceStyle:2];
            }
        }];
    } @catch (__unused NSException *e) {}

    [self refreshSceneGeometryForce:YES];
    if (self.presentationView) {
        [self.presentationView setNeedsLayout];
        [self.presentationView layoutIfNeeded];
    }
    CALogInfo(@"SCENE", @"Refreshed presenter after CarPlay screen return for %@ (%@)",
              self.bundleID, self.hostedScene.identifier);
}

- (void)loadAppWithBundleID:(NSString *)bundleID {
    if (!bundleID.length) return;
    if ([self.bundleID isEqualToString:bundleID] && self.hostedScene.isValid && self.presenter && !self.presenter.isInvalidated) {
        [self refreshSceneGeometryForce:YES];
        return;
    }

    if (![self.bundleID isEqualToString:bundleID]) {
        self.crashRecoveryCount = 0;
        self.firstCrashRecoveryAt = 0;
    }

    [self detachPresenterAndSceneRestore:YES resetIPadMode:NO];
    self.bundleID = bundleID;
    self.loadGeneration++;
    NSUInteger gen = self.loadGeneration;

    if (self.iPadTwoColumnMode && [bundleID isEqualToString:@"com.google.ios.youtube"]) {
        CASyncYouTubeIPadLogicalSize(CAComputeYouTubeIPadLogicalSizeForPane(self.bounds));
        CASyncYouTubeIPadDarwinState(YES);
    } else if (![bundleID isEqualToString:@"com.google.ios.youtube"] && self.iPadTwoColumnMode) {
        _iPadTwoColumnMode = NO;
        CASyncYouTubeIPadDarwinState(NO);
    }

    NSString *appName = [[CAAppLauncher shared] displayNameForBundleID:bundleID];
    self.iconView.image = [[CAAppLauncher shared] iconForBundleID:bundleID];
    self.statusLabel.text = [NSString stringWithFormat:@"Đang mở %@...", appName];
    self.retryButton.hidden = YES;
    self.placeholderOverlay.hidden = NO;
    self.placeholderOverlay.alpha = 1.0;
    [self.spinner startAnimating];

    __weak typeof(self) weakSelf = self;
    [[CAAppLauncher shared] acquirePhoneSceneForBundleID:bundleID completion:^(FBScene *scene, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.loadGeneration != gen) return;

        [strongSelf.spinner stopAnimating];
        if (!scene || error) {
            CALogError(@"SCENE", @"CASceneHostView failed to acquire scene for %@: %@", bundleID, error);
            strongSelf.statusLabel.text = [NSString stringWithFormat:@"Không mở được %@\n%@", appName, error.localizedDescription ?: @""];
            strongSelf.retryButton.hidden = NO;
            return;
        }
        [strongSelf attachToScene:scene];
    }];
}

- (void)attachToScene:(FBScene *)scene {
    if (!scene || !scene.isValid) return;
    self.hostedScene = scene;
    self.lastAppliedLogicalFrame = CGRectZero;
    self.lastAppliedOrientation = UIInterfaceOrientationUnknown;

    if ([scene respondsToSelector:@selector(addObserver:)]) {
        @try { [scene addObserver:self]; } @catch (__unused NSException *e) {}
    }

    UIScenePresentationManager *pm = [scene respondsToSelector:@selector(uiPresentationManager)]
        ? [scene uiPresentationManager] : nil;
    if (!pm) {
        CALogError(@"SCENE", @"Scene %@ has nil uiPresentationManager", scene.identifier);
        self.statusLabel.text = @"Không lấy được Scene Presenter";
        self.retryButton.hidden = NO;
        return;
    }

    NSString *presID = [NSString stringWithFormat:@"CarAir-%@-%p-%u",
                        self.bundleID ?: @"app", self, arc4random_uniform(99999)];
    id<UIScenePresenter> pres = nil;
    if ([pm respondsToSelector:@selector(createPresenterWithIdentifier:priority:)]) {
        pres = [pm createPresenterWithIdentifier:presID priority:1000];
    } else {
        pres = [pm createPresenterWithIdentifier:presID];
    }

    if (!pres) {
        CALogError(@"SCENE", @"createPresenter returned nil for %@", scene.identifier);
        self.statusLabel.text = @"Presenter bận, chạm để thử lại";
        self.retryButton.hidden = NO;
        return;
    }

    [pres modifyPresentationContext:^(UIMutableScenePresentationContext *ctx) {
        if ([ctx respondsToSelector:@selector(setAppearanceStyle:)]) {
            [ctx setAppearanceStyle:2];
        }
        if ([ctx respondsToSelector:@selector(setClippingDisabled:)]) {
            [ctx setClippingDisabled:NO];
        }
        if ([ctx respondsToSelector:@selector(setBackgroundColorWhileHosting:)]) {
            [ctx setBackgroundColorWhileHosting:[UIColor blackColor]];
        }
        if ([ctx respondsToSelector:@selector(setBackgroundColorWhileNotHosting:)]) {
            [ctx setBackgroundColorWhileNotHosting:[UIColor blackColor]];
        }
    }];

    [pres activate];
    self.presenter = pres;

    UIView *pView = pres.presentationView;
    if (pView) {
        [self insertSubview:pView belowSubview:self.placeholderOverlay];
        self.presentationView = pView;
    }

    [self refreshSceneGeometryForce:YES];

    [UIView animateWithDuration:0.20 animations:^{
        self.placeholderOverlay.alpha = 0.0;
    } completion:^(__unused BOOL finished) {
        if (self.hostedScene) {
            self.placeholderOverlay.hidden = YES;
            self.placeholderOverlay.alpha = 1.0;
        }
    }];

    CALogInfo(@"SCENE", @"Attached presenter %@ to scene %@ (paneBounds=%@, logical=%@, iPadTwoCol=%d)",
              presID, scene.identifier, NSStringFromCGRect(self.bounds), NSStringFromCGRect(self.lastAppliedLogicalFrame), self.iPadTwoColumnMode);
}

#pragma mark - FBSceneObserver Auto-Recovery (EthanArbuckle/carplay-cast & SplitCarPlay Inspired)

- (void)sceneDidInvalidate:(FBScene *)scene {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!scene || scene != self.hostedScene) return;
        NSString *deadBid = self.bundleID;
        if (!deadBid.length || self.hidden || !self.window) return;

        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        if ((now - self.firstCrashRecoveryAt) > 30.0) {
            self.crashRecoveryCount = 0;
            self.firstCrashRecoveryAt = now;
        }

        [self detachPresenterAndSceneRestore:NO resetIPadMode:NO];
        self.bundleID = deadBid;
        NSString *appName = [[CAAppLauncher shared] displayNameForBundleID:deadBid];
        BOOL userClosed = [[CAAppLauncher shared] wasAppRecentlyClosedByUser:deadBid];
        BOOL isMapApp = [CAPrefs isNavigationBundleID:deadBid];
        Class lsCls = NSClassFromString(@"SBLockScreenManager");
        BOOL phoneUnlocked = (lsCls && [lsCls respondsToSelector:@selector(sharedInstance)])
            ? ![[lsCls sharedInstance] isUILocked] : NO;

        // Only auto-recover a media pane if the iPhone is LOCKED (background Jetsam kill while driving);
        // if the user unlocked the iPhone and swiped up to close YouTube/Waze manually while sitting in the car,
        // NEVER force-relaunch it behind their back!
        if (!userClosed && !isMapApp && !phoneUnlocked && self.crashRecoveryCount < 1) {
            self.crashRecoveryCount++;
            CALogWarn(@"SCENE", @"[SAFEGUARD] Hosted media FBScene invalidated for %@ while phone locked — auto-recovering once...", deadBid);
            self.placeholderOverlay.hidden = NO;
            self.placeholderOverlay.alpha = 1.0;
            self.retryButton.hidden = YES;
            self.statusLabel.text = [NSString stringWithFormat:@"%@ vừa thoát, đang mở lại...", appName];
            [self.spinner startAnimating];

            NSUInteger gen = ++self.loadGeneration;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.90 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || strongSelf.loadGeneration != gen || strongSelf.hidden) return;
                NSString *relaunchBid = strongSelf.bundleID;
                strongSelf.bundleID = nil;
                [strongSelf loadAppWithBundleID:relaunchBid];
            });
        } else {
            CALogInfo(@"SCENE", @"Hosted FBScene ended for %@ (userClosed=%d, isMap=%d, phoneUnlocked=%d) — staying closed until user taps reopen.",
                      deadBid, userClosed, isMapApp, phoneUnlocked);
            [self.spinner stopAnimating];
            self.placeholderOverlay.hidden = NO;
            self.placeholderOverlay.alpha = 1.0;
            self.statusLabel.text = [NSString stringWithFormat:@"%@ đã đóng", appName];
            self.retryButton.hidden = NO;
        }
    });
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.placeholderOverlay.frame = self.bounds;
    [self refreshSceneGeometryForce:NO];
}

- (void)setCinemaLandscapeFullscreen:(BOOL)cinemaLandscapeFullscreen {
    if (_cinemaLandscapeFullscreen == cinemaLandscapeFullscreen) return;
    _cinemaLandscapeFullscreen = cinemaLandscapeFullscreen;
    self.layer.cornerRadius = cinemaLandscapeFullscreen ? 0.0 : 10.0;
    [self refreshSceneGeometryForce:YES];
}

- (void)setIPadTwoColumnMode:(BOOL)iPadTwoColumnMode {
    BOOL wasActive = _iPadTwoColumnMode;
    _iPadTwoColumnMode = iPadTwoColumnMode;
    if (iPadTwoColumnMode) {
        CASyncYouTubeIPadLogicalSize(CAComputeYouTubeIPadLogicalSizeForPane(self.bounds));
        CASyncYouTubeIPadDarwinState(YES);
    } else if (wasActive || [self.bundleID isEqualToString:@"com.google.ios.youtube"]) {
        CASyncYouTubeIPadDarwinState(NO);
    }
    if (wasActive != iPadTwoColumnMode) {
        [self refreshSceneGeometryForce:YES];
    }
}

- (void)setCinemaZoomMode:(NSInteger)cinemaZoomMode {
    if (_cinemaZoomMode == cinemaZoomMode) return;
    _cinemaZoomMode = cinemaZoomMode;
    [self refreshSceneGeometryForce:YES];
}

- (void)refreshSceneGeometryForce:(BOOL)force {
    if (!self.hostedScene || !self.hostedScene.isValid || !self.presentationView) return;
    CGRect b = self.bounds;
    if (b.size.width < 40.0 || b.size.height < 40.0) return;

    self.layer.cornerRadius = self.cinemaLandscapeFullscreen ? 0.0 : 10.0;

    CGRect logicalFrame = CGRectZero;
    CGFloat effScale = 1.0;
    CGFloat zoomMult = 1.0;
    UIInterfaceOrientation targetOrientation = UIInterfaceOrientationPortrait;

    CGSize mainScrSize = [UIScreen mainScreen].bounds.size;
    CGFloat minPhoneWidth = MAX(375.0, MIN(mainScrSize.width, mainScrSize.height));
    CGFloat maxSafeLogicalW = MAX(667.0, MAX(mainScrSize.width, mainScrSize.height));

    if (self.cinemaLandscapeFullscreen && b.size.width >= b.size.height) {
        // Default Normal Full-Screen Fit (zero zoom/overscaling, 100% contained within visible CarPlay viewport):
        CGFloat baseH = minPhoneWidth;
        effScale = b.size.height / baseH;
        if (effScale < 0.24) effScale = 0.24;
        CGFloat logicalH = baseH;
        CGFloat logicalW = round(b.size.width / effScale);
        if (logicalW < minPhoneWidth) {
            logicalW = minPhoneWidth;
            effScale = b.size.width / logicalW;
            logicalH = MAX(260.0, round(b.size.height / effScale));
        } else if (logicalW > maxSafeLogicalW) {
            logicalW = maxSafeLogicalW;
            effScale = b.size.width / logicalW;
            logicalH = MAX(260.0, round(b.size.height / effScale));
        }
        logicalFrame = CGRectMake(0, 0, logicalW, logicalH);
        zoomMult = 1.0;
        targetOrientation = UIInterfaceOrientationPortrait;
    } else if (self.iPadTwoColumnMode && b.size.width > b.size.height &&
               [self.bundleID isEqualToString:@"com.google.ios.youtube"]) {
        // v2.5.3 YouTube iPad 2-Column Watch Layout (Video + Comments left ~65%, Suggested Videos right ~35%):
        // Uses landscape Regular x Regular logical canvas >= 900pt wide (e.g. 900x738 on VF8, 1007x600 on 16:9)
        // scaled cleanly to fit paneBounds with zero overflow, and publishes logical size to YouTube client.
        CGSize padSz = CAComputeYouTubeIPadLogicalSizeForPane(b);
        CASyncYouTubeIPadLogicalSize(padSz);
        CGFloat logicalW = padSz.width;
        CGFloat logicalH = padSz.height;
        effScale = MIN(b.size.width / logicalW, b.size.height / logicalH);
        if (effScale < 0.20) effScale = 0.20;
        logicalFrame = CGRectMake(0, 0, logicalW, logicalH);
        zoomMult = 1.0;
        targetOrientation = UIInterfaceOrientationPortrait;
    } else {
        CGFloat scale = [CAPrefs shared].contentScale;
        if (scale < 0.65 || scale > 1.15) scale = 0.85;

        // GPU & VRAM Optimizer for 2-Screen Split on A11 Bionic (3GB RAM, @3x Retina):
        // Allow compact split panes (<220pt wide on VF8) to use standard iPhone SE 320..375pt AutoLayout width
        // and strictly cap logicalH <= 680..736pt (NEVER 1033pt!) -> cuts Metal Map VRAM & GPU fill-rate by ~48%!
        CGFloat minPaneLogicalW = minPhoneWidth;
        if (b.size.width < 220.0) {
            minPaneLogicalW = 320.0;
        } else if (b.size.width < 320.0) {
            minPaneLogicalW = 375.0;
        }

        CGFloat maxScaleW = b.size.width / minPaneLogicalW;
        CGFloat maxScaleH = b.size.height / 440.0;
        effScale = MIN(scale, MIN(maxScaleW, maxScaleH));
        if ((b.size.width / MAX(effScale, 0.01)) > maxSafeLogicalW) {
            effScale = b.size.width / maxSafeLogicalW;
        }
        if (effScale < 0.20) effScale = 0.20;

        CGFloat logicalW = MAX(minPaneLogicalW, round(b.size.width / effScale));
        effScale = b.size.width / logicalW;
        CGFloat logicalH = MAX(320.0, round(b.size.height / effScale));

        // Hard ceiling on logicalH (prevents 414x1033 @3x = 3.85MP Metal allocation & Jetsam RAM warnings!)
        CGFloat maxSplitLogicalH = MIN(maxSafeLogicalW, 680.0);
        if (logicalH > maxSplitLogicalH) {
            CGFloat aspect = b.size.width / MAX(b.size.height, 1.0);
            logicalW = MAX(320.0, MIN(maxSafeLogicalW, round(maxSplitLogicalH * aspect)));
            logicalH = MIN(maxSafeLogicalW, MAX(320.0, round(b.size.height / MAX(b.size.width / logicalW, 0.05))));
            effScale = MIN(b.size.width / logicalW, b.size.height / logicalH);
        }

        logicalFrame = CGRectMake(0, 0, logicalW, logicalH);
        zoomMult = 1.0;
        targetOrientation = UIInterfaceOrientationPortrait;
    }

    self.presentationView.transform = CGAffineTransformIdentity;
    self.presentationView.bounds = logicalFrame;
    self.presentationView.center = CGPointMake(CGRectGetMidX(b), CGRectGetMidY(b));
    self.presentationView.transform = CGAffineTransformMakeScale(effScale * zoomMult, effScale * zoomMult);

    NSInteger curModeKey = self.cinemaLandscapeFullscreen ? (100 + self.cinemaZoomMode)
        : (self.iPadTwoColumnMode ? 200 : -1);
    BOOL cinemaStateChanged = (self.lastAppliedZoomMode != curModeKey);
    BOOL orientChanged = (self.lastAppliedOrientation != targetOrientation);
    if (!force && !orientChanged && !cinemaStateChanged && CGRectEqualToRect(self.lastAppliedLogicalFrame, logicalFrame)) {
        return;
    }
    self.lastAppliedLogicalFrame = logicalFrame;
    self.lastAppliedOrientation = targetOrientation;
    self.lastAppliedZoomMode = curModeKey;

    FBSDisplayConfiguration *disp = self.targetDisplayConfiguration
        ?: [[NSClassFromString(@"FBDisplayManager") sharedInstance] mainConfiguration];

    [[CAAppLauncher shared] registerHostedScene:self.hostedScene
                                    targetFrame:logicalFrame
                                    orientation:targetOrientation
                           displayConfiguration:disp];

    FBScene *sc = self.hostedScene;
    @try {
        [sc updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *s) {
            [[CAAppLauncher shared] applyHostedOverrideIfNeededForScene:sc mutableSettings:s];
        }];
    } @catch (NSException *e) {
        CALogError(@"SCENE", @"updateSettingsWithBlock(%@) exception: %@", sc.identifier, e);
    }

    if (cinemaStateChanged && self.bundleID.length) {
        NSString *orientCmd = self.cinemaLandscapeFullscreen ? @"MC_ORIENT|1" : @"MC_ORIENT|0";
        [[CAIPCBridge shared] sendKeyboardCommand:orientCmd toBundleID:self.bundleID];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.bundleID.length) {
                [[CAIPCBridge shared] sendKeyboardCommand:@"MC_QUERY" toBundleID:self.bundleID];
            }
        });
    }
}

- (void)detachPresenterAndSceneRestore:(BOOL)restore resetIPadMode:(BOOL)resetIPad {
    self.loadGeneration++;
    if (resetIPad) {
        BOOL wasYouTubeIPad = (_iPadTwoColumnMode || [self.bundleID isEqualToString:@"com.google.ios.youtube"]);
        _iPadTwoColumnMode = NO;
        if (wasYouTubeIPad) {
            CASyncYouTubeIPadDarwinState(NO);
        }
    }
    if (self.presentationView) {
        [self.presentationView removeFromSuperview];
        self.presentationView = nil;
    }
    if (self.presenter) {
        @try {
            [self.presenter deactivate];
            [self.presenter invalidate];
        } @catch (__unused NSException *e) {}
        self.presenter = nil;
    }
    if (self.hostedScene) {
        FBScene *oldScene = self.hostedScene;
        self.hostedScene = nil;
        if ([oldScene respondsToSelector:@selector(removeObserver:)]) {
            @try { [oldScene removeObserver:self]; } @catch (__unused NSException *e) {}
        }
        [[CAAppLauncher shared] unregisterHostedScene:oldScene restoreToMainScreen:restore];
    }
    self.lastAppliedLogicalFrame = CGRectZero;
    self.bundleID = nil;
}

- (void)teardownHostedSceneAndRestore:(BOOL)restore {
    [self detachPresenterAndSceneRestore:restore resetIPadMode:YES];
}

@end
