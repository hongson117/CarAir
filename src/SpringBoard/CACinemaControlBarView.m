#import "CACinemaControlBarView.h"
#import "CAAppLauncher.h"
#import "CAPrefs.h"
#import <QuartzCore/QuartzCore.h>

@interface CACinemaControlBarView ()
@property (nonatomic, assign, readwrite, getter=isHudExpanded) BOOL hudExpanded;
@property (nonatomic, copy) NSString *activeBundleID;
@property (nonatomic, assign) NSInteger currentZoomMode;

// Main Theater Control Card (Bottom-Center Floating Dark Slate — Zero UIVisualEffectView Blur!)
@property (nonatomic, strong) UIView *hudCard;
@property (nonatomic, strong) UIImageView *appIconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *elapsedLabel;
@property (nonatomic, strong) UISlider *scrubberSlider;
@property (nonatomic, strong) UILabel *durationLabel;

@property (nonatomic, strong) UIButton *homeBtn;
@property (nonatomic, strong) UIButton *splitBtn;
@property (nonatomic, strong) UIButton *appSwitchBtn;
@property (nonatomic, strong) UIButton *prevBtn;
@property (nonatomic, strong) UIButton *rew10Btn;
@property (nonatomic, strong) UIButton *playPauseBtn;
@property (nonatomic, strong) UIButton *fwd10Btn;
@property (nonatomic, strong) UIButton *nextBtn;
@property (nonatomic, strong) UIButton *zoomBtn;
@property (nonatomic, strong) UIButton *exitFullBtn;

// Inline Quick Movie / Sport App Switcher Strip (YouTube, TorrPlayer, Aces, IPTV, SenPlayer, VidHub, iSTB...)
@property (nonatomic, strong) UIView *appStripCard;
@property (nonatomic, strong) UIScrollView *appStripScroll;
@property (nonatomic, assign) BOOL appStripVisible;

// Persistent Top-Left Back Button (ALWAYS visible in Full-Screen Mode so driver can exit anytime in 1 tap!)
@property (nonatomic, strong) UIButton *persistentBackBtn;

// Minimal Translucent Bottom-Edge Wake Pill when HUD auto-hides after 5.0s
@property (nonatomic, strong) UIButton *wakeHandlePill;

@property (nonatomic, strong) NSTimer *autoHideTimer;
@property (nonatomic, assign) BOOL isScrubbing;
@property (nonatomic, assign) BOOL lastKnownPlaying;
@property (nonatomic, assign) double lastKnownDuration;
@property (nonatomic, assign) double lastKnownElapsed;
@end

static NSString *CAFormatMovieClock(double seconds) {
    if (!isfinite(seconds) || seconds < 0.0) seconds = 0.0;
    NSInteger total = (NSInteger)llround(seconds);
    NSInteger hrs = total / 3600;
    NSInteger mins = (total % 3600) / 60;
    NSInteger secs = total % 60;
    if (hrs > 0) {
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hrs, (long)mins, (long)secs];
    }
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)mins, (long)secs];
}

@implementation CACinemaControlBarView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _hudExpanded = YES;
        [self buildSubviews];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleMediaTelemetryNote:)
                                                     name:kCAMediaTelemetryDidUpdateNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [self.autoHideTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.02) return nil;
    UIView *hit = [super hitTest:point withEvent:event];
    // Pass touches outside the HUD card / app strip / wake handle straight through to the movie app!
    if (hit == self) return nil;
    return hit;
}

- (UIButton *)makeCinemaBtn:(NSString *)title primary:(BOOL)primary accent:(BOOL)accent action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:(primary ? 15.0 : 11.0)
                                          weight:(primary ? UIFontWeightBlack : UIFontWeightBold)];
    if (primary) {
        b.backgroundColor = [UIColor colorWithRed:0.90 green:0.16 blue:0.22 alpha:0.96];
        b.layer.borderColor = [UIColor colorWithRed:1.0 green:0.48 blue:0.50 alpha:0.85].CGColor;
    } else if (accent) {
        b.backgroundColor = [UIColor colorWithRed:0.12 green:0.64 blue:0.42 alpha:0.92];
        b.layer.borderColor = [UIColor colorWithRed:0.35 green:0.96 blue:0.70 alpha:0.70].CGColor;
    } else {
        b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.11];
        b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.17].CGColor;
    }
    b.layer.cornerRadius = 9.0;
    b.layer.borderWidth = 1.0;
    b.exclusiveTouch = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)buildSubviews {
    _hudCard = [[UIView alloc] initWithFrame:CGRectZero];
    _hudCard.backgroundColor = [UIColor colorWithRed:0.05 green:0.07 blue:0.11 alpha:0.93];
    _hudCard.layer.cornerRadius = 15.0;
    if (@available(iOS 13.0, *)) {
        _hudCard.layer.cornerCurve = kCACornerCurveContinuous;
    }
    _hudCard.layer.borderWidth = 1.0;
    _hudCard.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
    _hudCard.clipsToBounds = YES;
    [self addSubview:_hudCard];

    _appIconView = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 18, 18)];
    _appIconView.layer.cornerRadius = 4.5;
    _appIconView.clipsToBounds = YES;
    _appIconView.contentMode = UIViewContentModeScaleAspectFill;
    [_hudCard addSubview:_appIconView];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    _titleLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.text = @"Cinema";
    [_hudCard addSubview:_titleLabel];

    _elapsedLabel = [[UILabel alloc] init];
    _elapsedLabel.textColor = [UIColor colorWithRed:0.55 green:0.88 blue:1.0 alpha:1.0];
    _elapsedLabel.font = [UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightBold];
    _elapsedLabel.textAlignment = NSTextAlignmentRight;
    _elapsedLabel.text = @"00:00";
    [_hudCard addSubview:_elapsedLabel];

    _scrubberSlider = [[UISlider alloc] init];
    _scrubberSlider.minimumValue = 0.0f;
    _scrubberSlider.maximumValue = 1.0f;
    _scrubberSlider.value = 0.0f;
    _scrubberSlider.minimumTrackTintColor = [UIColor colorWithRed:0.94 green:0.20 blue:0.26 alpha:1.0];
    _scrubberSlider.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.22];
    [_scrubberSlider addTarget:self action:@selector(handleSliderTouchDown) forControlEvents:UIControlEventTouchDown];
    [_scrubberSlider addTarget:self action:@selector(handleSliderValueChanged) forControlEvents:UIControlEventValueChanged];
    [_scrubberSlider addTarget:self action:@selector(handleSliderTouchEnded) forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];
    [_hudCard addSubview:_scrubberSlider];

    _durationLabel = [[UILabel alloc] init];
    _durationLabel.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    _durationLabel.font = [UIFont monospacedDigitSystemFontOfSize:10.5 weight:UIFontWeightSemibold];
    _durationLabel.textAlignment = NSTextAlignmentLeft;
    _durationLabel.text = @"LIVE";
    [_hudCard addSubview:_durationLabel];

    _homeBtn      = [self makeCinemaBtn:@"⌂ Xe" primary:NO accent:NO action:@selector(tapHome)];
    _splitBtn     = [self makeCinemaBtn:@"◫ 2 Màn" primary:NO accent:YES action:@selector(tapSplit)];
    _appSwitchBtn = [self makeCinemaBtn:@"🎬 App" primary:NO accent:NO action:@selector(tapToggleAppStrip)];
    _prevBtn      = [self makeCinemaBtn:@"⏮" primary:NO accent:NO action:@selector(tapPrev)];
    _rew10Btn     = [self makeCinemaBtn:@"↺ 10s" primary:NO accent:NO action:@selector(tapRewind10)];
    _playPauseBtn = [self makeCinemaBtn:@"⏯" primary:YES accent:NO action:@selector(tapPlayPause)];
    _fwd10Btn     = [self makeCinemaBtn:@"10s ↻" primary:NO accent:NO action:@selector(tapForward10)];
    _nextBtn      = [self makeCinemaBtn:@"⏭" primary:NO accent:NO action:@selector(tapNext)];
    _exitFullBtn  = [self makeCinemaBtn:@"← Trở về" primary:NO accent:YES action:@selector(tapExitFull)];

    for (UIButton *b in @[_exitFullBtn, _splitBtn, _appSwitchBtn, _prevBtn, _rew10Btn, _playPauseBtn, _fwd10Btn, _nextBtn, _homeBtn]) {
        [_hudCard addSubview:b];
    }

    // Persistent Top-Left "← Trở về" Pill — NEVER disappears even after bottom movie controls auto-hide!
    _persistentBackBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_persistentBackBtn setTitle:@"← Trở về" forState:UIControlStateNormal];
    [_persistentBackBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _persistentBackBtn.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightHeavy];
    _persistentBackBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.14 alpha:0.88];
    _persistentBackBtn.layer.cornerRadius = 14.0;
    _persistentBackBtn.layer.borderWidth = 1.2;
    _persistentBackBtn.layer.borderColor = [UIColor colorWithRed:0.35 green:0.96 blue:0.70 alpha:0.85].CGColor;
    _persistentBackBtn.exclusiveTouch = YES;
    [_persistentBackBtn addTarget:self action:@selector(tapExitFull) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_persistentBackBtn];

    // Floating Movie / Sport App Switcher Strip
    _appStripCard = [[UIView alloc] initWithFrame:CGRectZero];
    _appStripCard.backgroundColor = [UIColor colorWithRed:0.06 green:0.08 blue:0.13 alpha:0.96];
    _appStripCard.layer.cornerRadius = 14.0;
    _appStripCard.layer.borderWidth = 1.0;
    _appStripCard.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    _appStripCard.hidden = YES;

    _appStripScroll = [[UIScrollView alloc] initWithFrame:CGRectZero];
    _appStripScroll.showsHorizontalScrollIndicator = NO;
    [_appStripCard addSubview:_appStripScroll];
    [self addSubview:_appStripCard];

    // Minimal Bottom-Edge Wake Pill when auto-hidden during movie playback
    _wakeHandlePill = [UIButton buttonWithType:UIButtonTypeSystem];
    [_wakeHandlePill setTitle:@"━━ 🎬 Điều khiển phim ━━" forState:UIControlStateNormal];
    [_wakeHandlePill setTitleColor:[UIColor colorWithWhite:0.95 alpha:0.88] forState:UIControlStateNormal];
    _wakeHandlePill.titleLabel.font = [UIFont systemFontOfSize:10.0 weight:UIFontWeightBold];
    _wakeHandlePill.backgroundColor = [UIColor colorWithRed:0.05 green:0.07 blue:0.11 alpha:0.46];
    _wakeHandlePill.layer.cornerRadius = 10.0;
    _wakeHandlePill.layer.borderWidth = 0.8;
    _wakeHandlePill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    _wakeHandlePill.hidden = YES;
    [_wakeHandlePill addTarget:self action:@selector(revealControlsAndResetAutoHideTimer) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_wakeHandlePill];
}

- (NSArray<CAAppEntry *> *)cinemaCandidateApps {
    // Combine all bridged non-navigation apps PLUS any installed movie/sport app (TorrPlayer, Aces, IPTV, SenPlayer, VidHub, iSTB...)
    NSMutableArray<CAAppEntry *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    for (CAAppEntry *e in [[CAAppLauncher shared] bridgedAppEntries]) {
        if (!e.bundleID.length || [CAPrefs isNavigationBundleID:e.bundleID]) continue;
        [result addObject:e];
        [seen addObject:e.bundleID];
    }
    for (CAAppEntry *e in [[CAAppLauncher shared] allAvailableApps]) {
        if (!e.bundleID.length || [seen containsObject:e.bundleID]) continue;
        NSString *lowName = (e.displayName ?: @"").lowercaseString;
        if ([CAPrefs isMediaOrCinemaCandidateBundleID:e.bundleID] ||
            [lowName containsString:@"torr"] ||
            [lowName containsString:@"ace"] ||
            [lowName containsString:@"sport"] ||
            [lowName containsString:@"iptv"] ||
            [lowName containsString:@"player"] ||
            [lowName containsString:@"tv"] ||
            [lowName containsString:@"phim"]) {
            [result addObject:e];
            [seen addObject:e.bundleID];
        }
    }
    return result;
}

- (void)rebuildAppStripTiles {
    for (UIView *sub in self.appStripScroll.subviews) {
        [sub removeFromSuperview];
    }
    NSArray<CAAppEntry *> *apps = [self cinemaCandidateApps];
    CGFloat tileW = 68.0;
    CGFloat tileH = 58.0;
    CGFloat x = 8.0;
    for (CAAppEntry *entry in apps) {
        UIControl *tile = [[UIControl alloc] initWithFrame:CGRectMake(x, 4.0, tileW, tileH)];
        tile.accessibilityIdentifier = entry.bundleID;
        BOOL isCur = [entry.bundleID isEqualToString:(self.activeBundleID ?: @"")];
        tile.backgroundColor = isCur
            ? [UIColor colorWithRed:0.90 green:0.18 blue:0.24 alpha:0.32]
            : [UIColor clearColor];
        tile.layer.cornerRadius = 10.0;
        if (isCur) {
            tile.layer.borderWidth = 1.0;
            tile.layer.borderColor = [UIColor colorWithRed:1.0 green:0.42 blue:0.45 alpha:0.80].CGColor;
        }
        [tile addTarget:self action:@selector(handleAppStripTileTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake((tileW - 34.0) * 0.5, 4.0, 34.0, 34.0)];
        iv.image = entry.icon;
        iv.layer.cornerRadius = 8.0;
        iv.clipsToBounds = YES;
        iv.userInteractionEnabled = NO;

        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(2.0, 40.0, tileW - 4.0, 14.0)];
        lbl.text = entry.displayName;
        lbl.textColor = [UIColor whiteColor];
        lbl.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
        lbl.textAlignment = NSTextAlignmentCenter;
        lbl.lineBreakMode = NSLineBreakByTruncatingTail;
        lbl.userInteractionEnabled = NO;

        [tile addSubview:iv];
        [tile addSubview:lbl];
        [self.appStripScroll addSubview:tile];
        x += tileW + 4.0;
    }
    self.appStripScroll.contentSize = CGSizeMake(x + 4.0, 66.0);
}

- (void)handleAppStripTileTapped:(UIControl *)sender {
    NSString *bid = sender.accessibilityIdentifier;
    self.appStripVisible = NO;
    self.appStripCard.hidden = YES;
    [self revealControlsAndResetAutoHideTimer];
    if (bid.length && self.onSelectCinemaApp) {
        self.onSelectCinemaApp(bid);
    }
}

- (void)updateZoomButtonLabel {
    NSString *zTxt = @"⛶ Khít";
    if (self.currentZoomMode == 1) zTxt = @"⛶ Tràn";
    else if (self.currentZoomMode == 2) zTxt = @"⛶ Zoom";
    else if (self.currentZoomMode == 3) zTxt = @"⛶ Dọc";
    [self.zoomBtn setTitle:zTxt forState:UIControlStateNormal];
}

- (void)updateActiveBundleID:(NSString *)bundleID zoomMode:(NSInteger)zoomMode {
    self.activeBundleID = bundleID ?: @"";
    self.currentZoomMode = zoomMode;
    [self updateZoomButtonLabel];

    if (bundleID.length) {
        self.appIconView.image = [[CAAppLauncher shared] iconForBundleID:bundleID];
        NSString *appName = [[CAAppLauncher shared] displayNameForBundleID:bundleID];
        CAMediaTelemetryState *st = [CAIPCBridge shared].latestMediaTelemetry;
        if (st && [st.bundleID isEqualToString:bundleID] && st.title.length > 0) {
            self.titleLabel.text = st.title;
            [self applyMediaTelemetry:st];
        } else {
            self.titleLabel.text = appName;
            self.elapsedLabel.text = @"00:00";
            self.durationLabel.text = @"LIVE";
            self.scrubberSlider.value = 0.0f;
            [self.playPauseBtn setTitle:@"⏯" forState:UIControlStateNormal];
        }
    }
    if (self.appStripVisible) {
        [self rebuildAppStripTiles];
    }
}

- (void)handleMediaTelemetryNote:(NSNotification *)note {
    CAMediaTelemetryState *st = note.userInfo[@"state"] ?: [CAIPCBridge shared].latestMediaTelemetry;
    if (!st) return;
    if (self.activeBundleID.length && st.bundleID.length && ![st.bundleID isEqualToString:self.activeBundleID]) {
        return;
    }
    [self applyMediaTelemetry:st];
}

- (void)applyMediaTelemetry:(CAMediaTelemetryState *)state {
    if (!state) return;
    self.lastKnownPlaying = state.isPlaying;
    self.lastKnownElapsed = state.elapsedSec;
    self.lastKnownDuration = state.durationSec;

    NSString *appName = [[CAAppLauncher shared] displayNameForBundleID:(self.activeBundleID ?: state.bundleID)];
    self.titleLabel.text = state.title.length > 0 ? state.title : appName;
    [self.playPauseBtn setTitle:(state.isPlaying ? @"⏸" : @"▶") forState:UIControlStateNormal];

    if (!self.isScrubbing) {
        if (state.durationSec > 1.0 && isfinite(state.durationSec)) {
            self.elapsedLabel.text = CAFormatMovieClock(state.elapsedSec);
            self.durationLabel.text = CAFormatMovieClock(state.durationSec);
            float ratio = (float)MIN(1.0, MAX(0.0, state.elapsedSec / state.durationSec));
            self.scrubberSlider.enabled = YES;
            self.scrubberSlider.value = ratio;
        } else {
            self.elapsedLabel.text = (state.elapsedSec > 0.5) ? CAFormatMovieClock(state.elapsedSec) : @"🔴";
            self.durationLabel.text = @"LIVE";
            self.scrubberSlider.value = state.isPlaying ? 1.0f : 0.0f;
        }
    }
}

- (void)revealControlsAndResetAutoHideTimer {
    [self.autoHideTimer invalidate];
    self.hudExpanded = YES;
    self.wakeHandlePill.hidden = YES;
    self.hudCard.hidden = NO;
    self.persistentBackBtn.hidden = NO;
    [UIView animateWithDuration:0.18 animations:^{
        self.hudCard.alpha = 1.0;
        self.persistentBackBtn.alpha = 0.96;
        if (self.appStripVisible) self.appStripCard.alpha = 1.0;
    }];
    self.autoHideTimer = [NSTimer scheduledTimerWithTimeInterval:(self.appStripVisible ? 8.0 : 5.0)
                                                          target:self
                                                        selector:@selector(handleAutoHideTimerFired)
                                                        userInfo:nil
                                                         repeats:NO];
}

- (void)handleAutoHideTimerFired {
    if (self.isScrubbing) {
        [self revealControlsAndResetAutoHideTimer];
        return;
    }
    [self collapseControlsToWakeHandleAnimated:YES];
}

- (void)collapseControlsToWakeHandleAnimated:(BOOL)animated {
    [self.autoHideTimer invalidate];
    self.autoHideTimer = nil;
    self.hudExpanded = NO;
    self.appStripVisible = NO;
    self.wakeHandlePill.hidden = NO;
    self.wakeHandlePill.alpha = 0.72;
    self.persistentBackBtn.hidden = NO;
    void (^hideBlock)(void) = ^{
        self.hudCard.alpha = 0.0;
        self.appStripCard.alpha = 0.0;
        self.persistentBackBtn.alpha = 0.76;
    };
    void (^doneBlock)(BOOL) = ^(__unused BOOL finished) {
        if (!self.hudExpanded) {
            self.hudCard.hidden = YES;
            self.appStripCard.hidden = YES;
        }
    };
    if (animated) {
        [UIView animateWithDuration:0.25 animations:hideBlock completion:doneBlock];
    } else {
        hideBlock();
        doneBlock(YES);
    }
}

- (void)layoutWithinWorkspaceBounds:(CGRect)bounds {
    self.frame = bounds;
    CGFloat W = bounds.size.width;
    CGFloat H = bounds.size.height;
    if (W < 180.0 || H < 120.0) return;

    // Top-left persistent Back button (always reachable inside VF8's 437x322 visible area!)
    self.persistentBackBtn.frame = CGRectMake(8.0, 7.0, 82.0, 28.0);

    CGFloat barW = MIN(W - 10.0, 560.0);
    CGFloat barH = (H < 360.0) ? 62.0 : 70.0;
    CGFloat barX = round((W - barW) * 0.5);
    CGFloat barY = H - barH - 4.0;
    self.hudCard.frame = CGRectMake(barX, barY, barW, barH);

    // Row 1: [Icon][Title]   [01:24] [=======O=======] [04:52]
    CGFloat titleW = MIN(132.0, floor(barW * 0.25));
    self.appIconView.frame = CGRectMake(8.0, 6.0, 17.0, 17.0);
    self.titleLabel.frame = CGRectMake(29.0, 5.0, MAX(44.0, titleW - 22.0), 19.0);

    CGFloat timeW = 40.0;
    CGFloat sliderX = 10.0 + titleW + timeW + 3.0;
    CGFloat sliderW = MAX(68.0, barW - sliderX - timeW - 10.0);
    self.elapsedLabel.frame = CGRectMake(8.0 + titleW, 5.0, timeW, 19.0);
    self.scrubberSlider.frame = CGRectMake(sliderX, 2.0, sliderW, 25.0);
    self.durationLabel.frame = CGRectMake(CGRectGetMaxX(self.scrubberSlider.frame) + 3.0, 5.0, timeW, 19.0);

    // Row 2: 9 proportional theater buttons across barW (fits cleanly even on 427pt-wide VF8!)
    NSArray<UIButton *> *btns = @[
        self.exitFullBtn, self.splitBtn, self.appSwitchBtn,
        self.prevBtn, self.rew10Btn, self.playPauseBtn, self.fwd10Btn, self.nextBtn,
        self.homeBtn
    ];
    CGFloat weights[9] = { 1.32, 1.16, 1.06, 0.70, 0.98, 1.10, 0.98, 0.70, 0.92 };
    CGFloat totalWeight = 0.0;
    for (int i = 0; i < 9; i++) totalWeight += weights[i];

    CGFloat gap = (barW < 460.0) ? 3.0 : 4.0;
    CGFloat availBtnW = barW - 12.0 - gap * 8.0;
    CGFloat bx = 6.0;
    CGFloat by = (barH < 66.0) ? 29.0 : 33.0;
    CGFloat bh = (barH < 66.0) ? 28.0 : 31.0;
    CGFloat btnFont = (barW < 460.0) ? 10.0 : 11.0;
    for (int i = 0; i < 9; i++) {
        CGFloat bw = (i == 8) ? MAX(30.0, (barW - 6.0 - bx)) : floor(availBtnW * (weights[i] / totalWeight));
        btns[i].frame = CGRectMake(bx, by, bw, bh);
        if (btns[i] != self.playPauseBtn) {
            btns[i].titleLabel.font = [UIFont systemFontOfSize:btnFont weight:UIFontWeightBold];
        }
        bx += bw + gap;
    }

    // App Switcher Strip directly above the HUD card
    CGFloat stripW = MIN(barW, 560.0);
    self.appStripCard.frame = CGRectMake(round((W - stripW) * 0.5), MAX(6.0, barY - 72.0), stripW, 66.0);
    self.appStripScroll.frame = self.appStripCard.bounds;

    // Bottom Wake Handle Pill
    CGFloat pillW = 166.0;
    self.wakeHandlePill.frame = CGRectMake(round((W - pillW) * 0.5), H - 23.0, pillW, 20.0);
}

#pragma mark - Scrubber & Button Actions

- (void)handleSliderTouchDown {
    self.isScrubbing = YES;
    [self.autoHideTimer invalidate];
}

- (void)handleSliderValueChanged {
    if (self.lastKnownDuration > 1.0) {
        double previewSec = self.scrubberSlider.value * self.lastKnownDuration;
        self.elapsedLabel.text = CAFormatMovieClock(previewSec);
    }
}

- (void)handleSliderTouchEnded {
    self.isScrubbing = NO;
    [self revealControlsAndResetAutoHideTimer];
    if (self.lastKnownDuration > 1.0 && self.onSeekToSeconds) {
        double targetSec = self.scrubberSlider.value * self.lastKnownDuration;
        self.onSeekToSeconds(targetSec);
    }
}

- (void)tapHome {
    if (self.onGoCarPlayHome) self.onGoCarPlayHome();
}

- (void)tapSplit {
    if (self.onOpenSplitScreen) self.onOpenSplitScreen();
}

- (void)tapToggleAppStrip {
    self.appStripVisible = !self.appStripVisible;
    if (self.appStripVisible) {
        [self rebuildAppStripTiles];
        self.appStripCard.hidden = NO;
        self.appStripCard.alpha = 1.0;
    } else {
        self.appStripCard.hidden = YES;
    }
    [self revealControlsAndResetAutoHideTimer];
}

- (void)tapPrev {
    [self revealControlsAndResetAutoHideTimer];
    if (self.onPreviousTrack) self.onPreviousTrack();
}

- (void)tapRewind10 {
    [self revealControlsAndResetAutoHideTimer];
    if (self.onSkipSeconds) self.onSkipSeconds(-10);
}

- (void)tapPlayPause {
    [self revealControlsAndResetAutoHideTimer];
    self.lastKnownPlaying = !self.lastKnownPlaying;
    [self.playPauseBtn setTitle:(self.lastKnownPlaying ? @"⏸" : @"▶") forState:UIControlStateNormal];
    if (self.onTogglePlayPause) self.onTogglePlayPause();
}

- (void)tapForward10 {
    [self revealControlsAndResetAutoHideTimer];
    if (self.onSkipSeconds) self.onSkipSeconds(10);
}

- (void)tapNext {
    [self revealControlsAndResetAutoHideTimer];
    if (self.onNextTrack) self.onNextTrack();
}

- (void)tapCycleZoom {
    [self revealControlsAndResetAutoHideTimer];
    if (self.onCycleZoomMode) self.onCycleZoomMode();
}

- (void)tapExitFull {
    if (self.onExitCinemaFullscreen) self.onExitCinemaFullscreen();
}

@end
