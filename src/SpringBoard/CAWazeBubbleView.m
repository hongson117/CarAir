#import "CAWazeBubbleView.h"
#import <QuartzCore/QuartzCore.h>
#import "CAPrefs.h"
#import "CALogger.h"

@interface CAWazeBubbleView ()
@property (nonatomic, strong) UIVisualEffectView *blurCard;
@property (nonatomic, strong) UIView *tintOverlay;

// Traffic Speed-Limit Sign (Red Ring + White Disk + Black Bold Number)
@property (nonatomic, strong) UIView *limitSignOuter;
@property (nonatomic, strong) UIView *limitSignInner;
@property (nonatomic, strong) UILabel *limitLabel;

// Live Speed Readout
@property (nonatomic, strong) UILabel *speedValueLabel;
@property (nonatomic, strong) UILabel *speedUnitLabel;
@property (nonatomic, strong) UIView *liveDot;

// Navigation Turn / Camera Alert Section
@property (nonatomic, strong) UIView *navDivider;
@property (nonatomic, strong) UILabel *navSymbolLabel;
@property (nonatomic, strong) UILabel *navDetailLabel;
@property (nonatomic, strong) UILabel *navSubLabel;

@property (nonatomic, strong) CAWazeTelemetryState *currentState;
@property (nonatomic, assign) BOOL isOverspeed;
@property (nonatomic, assign) CGPoint panGrabPointInWindow;
@end

@implementation CAWazeBubbleView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _dockOnRightEdge = YES;
        self.backgroundColor = [UIColor clearColor];
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.42;
        self.layer.shadowRadius = 10.0;
        self.layer.shadowOffset = CGSizeMake(0, 4);

        [self buildSubviews];
        [self setupGestures];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleTelemetryNotification:)
                                                     name:kCAWazeTelemetryDidUpdateNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handlePrefsNotification)
                                                     name:kCAPrefsChangedNotification
                                                   object:nil];

        [self applyTelemetry:[CAIPCBridge shared].latestTelemetry];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)buildSubviews {
    UIBlurEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    if (@available(iOS 13.0, *)) {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
    }
    _blurCard = [[UIVisualEffectView alloc] initWithEffect:effect];
    _blurCard.frame = self.bounds;
    _blurCard.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _blurCard.layer.cornerRadius = 24.0;
    if (@available(iOS 13.0, *)) {
        _blurCard.layer.cornerCurve = kCACornerCurveContinuous;
    }
    _blurCard.clipsToBounds = YES;
    _blurCard.layer.borderWidth = 1.4;
    _blurCard.layer.borderColor = [UIColor colorWithRed:0.20 green:0.88 blue:0.62 alpha:0.55].CGColor;
    [self addSubview:_blurCard];

    _tintOverlay = [[UIView alloc] initWithFrame:self.bounds];
    _tintOverlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _tintOverlay.backgroundColor = [UIColor colorWithRed:0.05 green:0.08 blue:0.11 alpha:0.55];
    [_blurCard.contentView addSubview:_tintOverlay];

    // Authentic Vietnam / European Red-Ring Speed Limit Sign
    _limitSignOuter = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 38, 38)];
    _limitSignOuter.backgroundColor = [UIColor colorWithRed:0.91 green:0.14 blue:0.13 alpha:1.0];
    _limitSignOuter.layer.cornerRadius = 19.0;
    _limitSignOuter.layer.shadowColor = [UIColor blackColor].CGColor;
    _limitSignOuter.layer.shadowOpacity = 0.25;
    _limitSignOuter.layer.shadowRadius = 2.0;
    _limitSignOuter.layer.shadowOffset = CGSizeMake(0, 1);

    _limitSignInner = [[UIView alloc] initWithFrame:CGRectMake(4.2, 4.2, 29.6, 29.6)];
    _limitSignInner.backgroundColor = [UIColor whiteColor];
    _limitSignInner.layer.cornerRadius = 14.8;
    [_limitSignOuter addSubview:_limitSignInner];

    _limitLabel = [[UILabel alloc] initWithFrame:_limitSignInner.bounds];
    _limitLabel.textColor = [UIColor colorWithWhite:0.06 alpha:1.0];
    _limitLabel.font = [UIFont monospacedDigitSystemFontOfSize:14.5 weight:UIFontWeightBlack];
    _limitLabel.textAlignment = NSTextAlignmentCenter;
    _limitLabel.adjustsFontSizeToFitWidth = YES;
    _limitLabel.minimumScaleFactor = 0.7;
    _limitLabel.text = @"--";
    [_limitSignInner addSubview:_limitLabel];
    [_blurCard.contentView addSubview:_limitSignOuter];

    // Speed Digits + Unit + Live Indicator Dot
    _speedValueLabel = [[UILabel alloc] init];
    _speedValueLabel.textColor = [UIColor whiteColor];
    _speedValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:24.0 weight:UIFontWeightHeavy];
    _speedValueLabel.textAlignment = NSTextAlignmentCenter;
    _speedValueLabel.text = @"0";
    [_blurCard.contentView addSubview:_speedValueLabel];

    _speedUnitLabel = [[UILabel alloc] init];
    _speedUnitLabel.textColor = [UIColor colorWithRed:0.45 green:0.95 blue:0.75 alpha:0.95];
    _speedUnitLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
    _speedUnitLabel.textAlignment = NSTextAlignmentCenter;
    _speedUnitLabel.text = @"km/h • WAZE";
    [_blurCard.contentView addSubview:_speedUnitLabel];

    _liveDot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 6, 6)];
    _liveDot.backgroundColor = [UIColor colorWithRed:0.20 green:0.95 blue:0.55 alpha:1.0];
    _liveDot.layer.cornerRadius = 3.0;
    [_blurCard.contentView addSubview:_liveDot];

    // Navigation / Camera Alert Section
    _navDivider = [[UIView alloc] init];
    _navDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    [_blurCard.contentView addSubview:_navDivider];

    _navSymbolLabel = [[UILabel alloc] init];
    _navSymbolLabel.textColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:1.0];
    _navSymbolLabel.font = [UIFont systemFontOfSize:19.0 weight:UIFontWeightBlack];
    _navSymbolLabel.textAlignment = NSTextAlignmentCenter;
    [_blurCard.contentView addSubview:_navSymbolLabel];

    _navDetailLabel = [[UILabel alloc] init];
    _navDetailLabel.textColor = [UIColor whiteColor];
    _navDetailLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightBold];
    [_blurCard.contentView addSubview:_navDetailLabel];

    _navSubLabel = [[UILabel alloc] init];
    _navSubLabel.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    _navSubLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
    _navSubLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_blurCard.contentView addSubview:_navSubLabel];
}

- (void)setupGestures {
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self addGestureRecognizer:pan];

    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap)];
    doubleTap.numberOfTapsRequired = 2;
    [self addGestureRecognizer:doubleTap];

    UITapGestureRecognizer *singleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleSingleTap)];
    singleTap.numberOfTapsRequired = 1;
    [singleTap requireGestureRecognizerToFail:doubleTap];
    [self addGestureRecognizer:singleTap];
}

- (void)handleTelemetryNotification:(NSNotification *)note {
    CAWazeTelemetryState *st = note.userInfo[@"state"] ?: [CAIPCBridge shared].latestTelemetry;
    [self applyTelemetry:st];
}

- (void)handlePrefsNotification {
    [self refreshAppearanceAndPositionInSuperviewAnimated:YES];
}

+ (NSString *)formatDistanceMeters:(NSInteger)meters {
    if (meters < 0) return @"";
    if (meters >= 1000) {
        return [NSString stringWithFormat:@"%.1f km", meters / 1000.0];
    }
    NSInteger rounded = (meters >= 100) ? ((meters / 10) * 10) : meters;
    return [NSString stringWithFormat:@"%ld m", (long)rounded];
}

- (BOOL)hasActiveNavOrAlertSection {
    if (!self.currentState) return NO;
    if (self.currentState.alertTitle.length > 0) return YES;
    if (self.currentState.isNavigating && (self.currentState.turnSymbol.length > 0 || self.currentState.turnDistanceM >= 0)) return YES;
    if (self.currentState.streetName.length > 0) return YES;
    return NO;
}

- (CGSize)preferredUnscaledSize {
    BOOL vertical = ([CAPrefs shared].wazeBubbleStyle == 1);
    BOOL hasExtra = [self hasActiveNavOrAlertSection];
    if (vertical) {
        return CGSizeMake(54.0, hasExtra ? 118.0 : 96.0);
    } else {
        return CGSizeMake(hasExtra ? 224.0 : 132.0, 48.0);
    }
}

- (void)applyTelemetry:(CAWazeTelemetryState *)state {
    BOOL prevExtra = [self hasActiveNavOrAlertSection];
    self.currentState = state ?: [[CAWazeTelemetryState alloc] init];

    NSInteger spd = MAX(0, self.currentState.speedKmh);
    NSInteger lim = self.currentState.speedLimitKmh;
    BOOL over = (lim > 0 && spd > lim);
    self.isOverspeed = over;

    self.speedValueLabel.text = [NSString stringWithFormat:@"%ld", (long)spd];
    if (lim > 0) {
        self.limitLabel.text = [NSString stringWithFormat:@"%ld", (long)lim];
        self.limitSignOuter.alpha = 1.0;
    } else {
        self.limitLabel.text = @"--";
        self.limitSignOuter.alpha = 0.82;
    }

    if (over) {
        self.speedValueLabel.textColor = [UIColor colorWithRed:1.0 green:0.34 blue:0.34 alpha:1.0];
        self.blurCard.layer.borderColor = [UIColor colorWithRed:1.0 green:0.24 blue:0.22 alpha:0.95].CGColor;
        self.blurCard.layer.borderWidth = 2.0;
        self.tintOverlay.backgroundColor = [UIColor colorWithRed:0.36 green:0.04 blue:0.05 alpha:0.62];
    } else {
        self.speedValueLabel.textColor = [UIColor whiteColor];
        self.blurCard.layer.borderColor = [UIColor colorWithRed:0.20 green:0.88 blue:0.62 alpha:0.55].CGColor;
        self.blurCard.layer.borderWidth = 1.4;
        self.tintOverlay.backgroundColor = [UIColor colorWithRed:0.05 green:0.08 blue:0.11 alpha:0.55];
    }

    BOOL isLive = ([self.currentState.sourceTag hasPrefix:@"waze"] ||
                   [self.currentState.sourceTag isEqualToString:@"hlp"] ||
                   [self.currentState.sourceTag isEqualToString:@"demo"]);
    self.liveDot.backgroundColor = isLive
        ? [UIColor colorWithRed:0.20 green:0.96 blue:0.55 alpha:1.0]
        : [UIColor colorWithRed:0.35 green:0.75 blue:1.0 alpha:0.85];

    // Populate Alert (higher priority) or Turn Navigation
    if (self.currentState.alertTitle.length > 0) {
        if ([self.currentState.alertIconType isEqualToString:@"camera"]) {
            self.navSymbolLabel.text = @"◉";
            self.navSymbolLabel.textColor = [UIColor colorWithRed:1.0 green:0.42 blue:0.35 alpha:1.0];
        } else if ([self.currentState.alertIconType isEqualToString:@"police"]) {
            self.navSymbolLabel.text = @"★";
            self.navSymbolLabel.textColor = [UIColor colorWithRed:0.38 green:0.72 blue:1.0 alpha:1.0];
        } else {
            self.navSymbolLabel.text = @"▲";
            self.navSymbolLabel.textColor = [UIColor colorWithRed:1.0 green:0.80 blue:0.25 alpha:1.0];
        }
        NSString *distTxt = [CAWazeBubbleView formatDistanceMeters:self.currentState.alertDistanceM];
        self.navDetailLabel.text = distTxt.length ? distTxt : @"Chú ý";
        self.navSubLabel.text = self.currentState.alertTitle;
    } else if (self.currentState.isNavigating || self.currentState.turnSymbol.length > 0) {
        self.navSymbolLabel.text = self.currentState.turnSymbol.length ? self.currentState.turnSymbol : @"↑";
        self.navSymbolLabel.textColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.82 alpha:1.0];
        NSString *distTxt = [CAWazeBubbleView formatDistanceMeters:self.currentState.turnDistanceM];
        self.navDetailLabel.text = distTxt.length ? distTxt : @"Đang dẫn";
        self.navSubLabel.text = self.currentState.streetName.length ? self.currentState.streetName : @"Waze Mod";
    } else if (self.currentState.streetName.length > 0) {
        self.navSymbolLabel.text = @"➤";
        self.navSymbolLabel.textColor = [UIColor colorWithRed:0.35 green:0.90 blue:0.75 alpha:1.0];
        self.navDetailLabel.text = @"Waze";
        self.navSubLabel.text = self.currentState.streetName;
    }

    BOOL nowExtra = [self hasActiveNavOrAlertSection];
    if (prevExtra != nowExtra) {
        [self refreshAppearanceAndPositionInSuperviewAnimated:YES];
    } else {
        [self setNeedsLayout];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    BOOL vertical = ([CAPrefs shared].wazeBubbleStyle == 1);
    BOOL hasExtra = [self hasActiveNavOrAlertSection];

    self.blurCard.frame = b;
    self.blurCard.layer.cornerRadius = vertical ? 20.0 : (b.size.height * 0.5);
    self.tintOverlay.frame = b;

    if (vertical) {
        // Vertical Dock Pill (54 x 96..118 — fits neatly between Dock quick icons and Split button)
        self.limitSignOuter.frame = CGRectMake((b.size.width - 34.0) * 0.5, 5.0, 34.0, 34.0);
        self.limitSignOuter.layer.cornerRadius = 17.0;
        self.limitSignInner.frame = CGRectMake(3.8, 3.8, 26.4, 26.4);
        self.limitSignInner.layer.cornerRadius = 13.2;
        self.limitLabel.frame = self.limitSignInner.bounds;

        self.liveDot.frame = CGRectMake(b.size.width - 11.0, 6.0, 5.5, 5.5);
        self.speedValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:20.5 weight:UIFontWeightHeavy];
        self.speedValueLabel.frame = CGRectMake(2.0, 41.0, b.size.width - 4.0, 23.0);
        self.speedUnitLabel.text = @"km/h";
        self.speedUnitLabel.frame = CGRectMake(2.0, 63.0, b.size.width - 4.0, 12.0);

        self.navDivider.hidden = !hasExtra;
        self.navSymbolLabel.hidden = !hasExtra;
        self.navDetailLabel.hidden = !hasExtra;
        self.navSubLabel.hidden = YES;

        if (hasExtra) {
            self.navDivider.frame = CGRectMake(10.0, 78.0, b.size.width - 20.0, 1.0);
            self.navSymbolLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightBlack];
            self.navSymbolLabel.frame = CGRectMake(2.0, 80.0, b.size.width - 4.0, 17.0);
            self.navDetailLabel.textAlignment = NSTextAlignmentCenter;
            self.navDetailLabel.font = [UIFont monospacedDigitSystemFontOfSize:9.5 weight:UIFontWeightBold];
            self.navDetailLabel.frame = CGRectMake(2.0, 97.0, b.size.width - 4.0, 14.0);
        }
    } else {
        // Horizontal Glass Pill (132..224 x 48)
        self.limitSignOuter.frame = CGRectMake(6.0, (b.size.height - 36.0) * 0.5, 36.0, 36.0);
        self.limitSignOuter.layer.cornerRadius = 18.0;
        self.limitSignInner.frame = CGRectMake(4.0, 4.0, 28.0, 28.0);
        self.limitSignInner.layer.cornerRadius = 14.0;
        self.limitLabel.frame = self.limitSignInner.bounds;

        self.speedValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:23.0 weight:UIFontWeightHeavy];
        self.speedValueLabel.frame = CGRectMake(46.0, 3.0, 68.0, 26.0);
        NSString *prefMap = [CAPrefs shared].preferredMapBundleID ?: @"";
        NSString *mapShort = @"MAPS";
        if ([self.currentState.sourceTag hasPrefix:@"waze"] || [self.currentState.sourceTag isEqualToString:@"hlp"] ||
            [prefMap isEqualToString:@"com.waze.iphone"]) {
            mapShort = @"WAZE";
        } else if ([prefMap isEqualToString:@"com.google.Maps"]) {
            mapShort = @"GMAPS";
        }
        self.speedUnitLabel.text = [NSString stringWithFormat:@"km/h • %@", mapShort];
        self.speedUnitLabel.frame = CGRectMake(45.0, 29.0, 74.0, 13.0);
        self.liveDot.frame = CGRectMake(114.0, 8.0, 6.0, 6.0);

        self.navDivider.hidden = !hasExtra;
        self.navSymbolLabel.hidden = !hasExtra;
        self.navDetailLabel.hidden = !hasExtra;
        self.navSubLabel.hidden = !hasExtra;

        if (hasExtra) {
            self.navDivider.frame = CGRectMake(124.0, 9.0, 1.0, b.size.height - 18.0);
            self.navSymbolLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBlack];
            self.navSymbolLabel.frame = CGRectMake(128.0, 5.0, 24.0, 23.0);
            self.navDetailLabel.textAlignment = NSTextAlignmentLeft;
            self.navDetailLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightBold];
            self.navDetailLabel.frame = CGRectMake(153.0, 6.0, b.size.width - 161.0, 17.0);
            self.navSubLabel.frame = CGRectMake(130.0, 26.0, b.size.width - 138.0, 15.0);
        }
    }
}

- (void)refreshAppearanceAndPositionInSuperviewAnimated:(BOOL)animated {
    CAPrefs *prefs = [CAPrefs shared];
    BOOL visible = prefs.enabled && prefs.wazeBubbleEnabled;
    if (self.hostTightWindow) {
        self.hostTightWindow.hidden = !visible;
    }
    self.hidden = !visible;
    if (!visible || (!self.superview && !self.hostTightWindow)) return;

    CGRect sv = self.superview ? self.superview.bounds : CGRectZero;
    if (self.externalVisibleRect.size.width > 100 && self.externalVisibleRect.size.height > 100) {
        sv = self.externalVisibleRect;
    } else if (self.hostTightWindow) {
        sv = CGRectMake(0, 0,
                        self.externalScreenSize.width > 100 ? self.externalScreenSize.width : 800.0,
                        self.externalScreenSize.height > 100 ? self.externalScreenSize.height : 480.0);
    }
    if (sv.size.width < 100 || sv.size.height < 100) return;

    CGSize baseSize = [self preferredUnscaledSize];
    CGFloat sc = prefs.wazeBubbleScale;

    CGPoint targetCenter;
    if (prefs.wazeBubbleNormX >= 0.0 && prefs.wazeBubbleNormX <= 1.0 &&
        prefs.wazeBubbleNormY >= 0.0 && prefs.wazeBubbleNormY <= 1.0) {
        targetCenter = CGPointMake(sv.origin.x + prefs.wazeBubbleNormX * sv.size.width,
                                   sv.origin.y + prefs.wazeBubbleNormY * sv.size.height);
    } else {
        if (prefs.wazeBubbleStyle == 1) {
            CGFloat dockX = self.dockOnRightEdge ? (CGRectGetMaxX(sv) - 25.0) : (sv.origin.x + 25.0);
            targetCenter = CGPointMake(dockX, sv.origin.y + MIN(MAX(sv.size.height * 0.49, 155.0), sv.size.height - 92.0));
        } else {
            targetCenter = CGPointMake(sv.origin.x + (sv.size.width - 50.0) * 0.72 + (self.dockOnRightEdge ? 0.0 : 50.0),
                                       sv.origin.y + 28.0);
        }
    }

    CGFloat halfW = (baseSize.width * sc) * 0.5 + 4.0;
    CGFloat halfH = (baseSize.height * sc) * 0.5 + 4.0;
    targetCenter.x = MAX(sv.origin.x + halfW, MIN(CGRectGetMaxX(sv) - halfW, targetCenter.x));
    targetCenter.y = MAX(sv.origin.y + halfH, MIN(CGRectGetMaxY(sv) - halfH, targetCenter.y));

    if (self.hostTightWindow) {
        CGFloat winW = ceil(baseSize.width * sc + 8.0);
        CGFloat winH = ceil(baseSize.height * sc + 8.0);
        CGRect winFrame = CGRectMake(round(targetCenter.x - winW * 0.5),
                                     round(targetCenter.y - winH * 0.5),
                                     winW, winH);
        void (^applyWinBlock)(void) = ^{
            self.hostTightWindow.frame = winFrame;
            self.transform = CGAffineTransformIdentity;
            self.bounds = CGRectMake(0, 0, baseSize.width, baseSize.height);
            self.center = CGPointMake(winW * 0.5, winH * 0.5);
            [self layoutIfNeeded];
            self.transform = CGAffineTransformMakeScale(sc, sc);
        };
        if (animated) {
            [UIView animateWithDuration:0.22 animations:applyWinBlock];
        } else {
            applyWinBlock();
        }
        return;
    }

    void (^applyBlock)(void) = ^{
        self.transform = CGAffineTransformIdentity;
        self.bounds = CGRectMake(0, 0, baseSize.width, baseSize.height);
        self.center = targetCenter;
        [self layoutIfNeeded];
        self.transform = CGAffineTransformMakeScale(sc, sc);
    };

    if (animated) {
        [UIView animateWithDuration:0.24 delay:0 usingSpringWithDamping:0.84 initialSpringVelocity:0.3 options:UIViewAnimationOptionCurveEaseInOut animations:applyBlock completion:nil];
    } else {
        applyBlock();
    }
    [self.superview bringSubviewToFront:self];
}

#pragma mark - Interactive Gestures (Drag + Edge Snap, Double-Tap Layout Morph, Single-Tap Focus Waze)

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (self.hostTightWindow) {
        CGFloat extW = self.externalScreenSize.width > 100 ? self.externalScreenSize.width : 800.0;
        CGFloat extH = self.externalScreenSize.height > 100 ? self.externalScreenSize.height : 480.0;
        CGRect vr = (self.externalVisibleRect.size.width > 100 && self.externalVisibleRect.size.height > 100)
            ? self.externalVisibleRect : CGRectMake(0, 0, extW, extH);
        if (pan.state == UIGestureRecognizerStateBegan) {
            self.panGrabPointInWindow = [pan locationInView:self.hostTightWindow];
            return;
        }
        CGPoint cur = [pan locationInView:self.hostTightWindow];
        CGRect wf = self.hostTightWindow.frame;
        wf.origin.x += (cur.x - self.panGrabPointInWindow.x);
        wf.origin.y += (cur.y - self.panGrabPointInWindow.y);
        wf.origin.x = MAX(vr.origin.x, MIN(CGRectGetMaxX(vr) - wf.size.width, wf.origin.x));
        wf.origin.y = MAX(vr.origin.y, MIN(CGRectGetMaxY(vr) - wf.size.height, wf.origin.y));
        self.hostTightWindow.frame = wf;

        if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
            if (wf.origin.x > CGRectGetMaxX(vr) - wf.size.width - 22.0) wf.origin.x = CGRectGetMaxX(vr) - wf.size.width;
            else if (wf.origin.x < vr.origin.x + 22.0) wf.origin.x = vr.origin.x;
            if (wf.origin.y < vr.origin.y + 16.0) wf.origin.y = vr.origin.y + 4.0;
            [UIView animateWithDuration:0.18 animations:^{
                self.hostTightWindow.frame = wf;
            }];
            CGFloat cx = CGRectGetMidX(wf);
            CGFloat cy = CGRectGetMidY(wf);
            [[CAPrefs shared] updateValue:@((cx - vr.origin.x) / MAX(vr.size.width, 1.0)) forKey:@"wazeBubbleNormX"];
            [[CAPrefs shared] updateValue:@((cy - vr.origin.y) / MAX(vr.size.height, 1.0)) forKey:@"wazeBubbleNormY"];
        }
        return;
    }

    if (!self.superview) return;
    CGRect sv = (self.externalVisibleRect.size.width > 100 && self.externalVisibleRect.size.height > 100)
        ? self.externalVisibleRect : self.superview.bounds;
    CGPoint delta = [pan translationInView:self.superview];
    CGFloat sc = [CAPrefs shared].wazeBubbleScale;
    CGFloat halfW = (self.bounds.size.width * sc) * 0.5 + 4.0;
    CGFloat halfH = (self.bounds.size.height * sc) * 0.5 + 4.0;

    CGPoint c = CGPointMake(self.center.x + delta.x, self.center.y + delta.y);
    c.x = MAX(sv.origin.x + halfW, MIN(CGRectGetMaxX(sv) - halfW, c.x));
    c.y = MAX(sv.origin.y + halfH, MIN(CGRectGetMaxY(sv) - halfH, c.y));
    self.center = c;
    [pan setTranslation:CGPointZero inView:self.superview];

    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        if (c.x > CGRectGetMaxX(sv) - halfW - 22.0) c.x = CGRectGetMaxX(sv) - halfW;
        else if (c.x < sv.origin.x + halfW + 22.0) c.x = sv.origin.x + halfW;
        if (c.y < sv.origin.y + halfH + 16.0) c.y = sv.origin.y + halfH + 4.0;

        [UIView animateWithDuration:0.18 animations:^{
            self.center = c;
        }];

        CGFloat nx = (c.x - sv.origin.x) / MAX(sv.size.width, 1.0);
        CGFloat ny = (c.y - sv.origin.y) / MAX(sv.size.height, 1.0);
        [[CAPrefs shared] updateValue:@(nx) forKey:@"wazeBubbleNormX"];
        [[CAPrefs shared] updateValue:@(ny) forKey:@"wazeBubbleNormY"];
        CALogInfo(@"BUBBLE", @"Moved Floating Bubble to norm=(%.3f, %.3f)", nx, ny);
    }
}

- (void)handleDoubleTap {
    NSInteger nextStyle = ([CAPrefs shared].wazeBubbleStyle == 1) ? 0 : 1;
    // Reset custom norm coords when toggling Vertical <-> Horizontal so it snaps cleanly to Dock or Top Bar
    [[CAPrefs shared] updateValue:@(-1.0) forKey:@"wazeBubbleNormX"];
    [[CAPrefs shared] updateValue:@(-1.0) forKey:@"wazeBubbleNormY"];
    [[CAPrefs shared] updateValue:@(nextStyle) forKey:@"wazeBubbleStyle"];
    [self refreshAppearanceAndPositionInSuperviewAnimated:YES];
    CALogInfo(@"BUBBLE", @"Toggled Waze Floating Bubble style -> %@", nextStyle == 1 ? @"Vertical (Dock)" : @"Horizontal");
}

- (void)handleSingleTap {
    CALogInfo(@"BUBBLE", @"Single-tapped Waze Floating Bubble (quick-focus Waze Mod)");
    if (self.onSingleTap) {
        self.onSingleTap();
    }
}

@end
