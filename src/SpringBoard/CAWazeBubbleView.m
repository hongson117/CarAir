#import "CAWazeBubbleView.h"
#import <QuartzCore/QuartzCore.h>
#import "CAAppLauncher.h"
#import "CAPrefs.h"
#import "CALogger.h"

@interface CAWazeBubbleView ()
// Lightweight solid/semi-opaque GPU card — ZERO UIVisualEffectView / CABackdropLayer / dynamic shadow passes!
@property (nonatomic, strong) UIView *cardView;

// Map App Icon Badge (Google Maps / Waze / Apple Maps / Vietmap)
@property (nonatomic, strong) UIImageView *mapIconView;
@property (nonatomic, copy) NSString *cachedIconBundleID;

// Traffic Speed-Limit Sign (Shown for Waze when road speed limit > 0)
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
@property (nonatomic, assign) BOOL needsDeferredTelemetryRender;
@property (nonatomic, assign) NSTimeInterval lastTelemetryRenderAt;
@property (nonatomic, assign) NSInteger lastRenderedStyle;
@property (nonatomic, assign) BOOL lastRenderedExtra;
@property (nonatomic, copy) NSString *lastRenderedMapBid;
@property (nonatomic, assign) CGPoint panGrabPointInWindow;
@end

static inline void CASetLabelTextIfChanged(UILabel *lbl, NSString *txt) {
    NSString *safe = txt ?: @"";
    if (![lbl.text isEqualToString:safe]) {
        lbl.text = safe;
    }
}

@implementation CAWazeBubbleView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _dockOnRightEdge = YES;
        _lastRenderedStyle = -1;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = NO;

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

- (NSString *)resolvedActiveMapBundleID {
    NSString *prefMap = [CAPrefs shared].preferredMapBundleID;
    if (prefMap.length) return prefMap;
    return @"com.waze.iphone";
}

- (NSString *)shortBrandTagForMapBundleID:(NSString *)mapBid {
    if ([mapBid isEqualToString:@"com.google.Maps"]) return @"G.MAPS";
    if ([mapBid isEqualToString:@"com.waze.iphone"]) return @"WAZE";
    if ([mapBid isEqualToString:@"com.apple.Maps"]) return @"MAPS";
    NSString *name = [[[CAAppLauncher shared] displayNameForBundleID:mapBid] uppercaseString] ?: @"MAP";
    if (name.length > 7) name = [name substringToIndex:7];
    return name;
}

- (void)ensureMapIconForBundleID:(NSString *)mapBid {
    if (!mapBid.length) return;
    if ([self.cachedIconBundleID isEqualToString:mapBid] && self.mapIconView.image != nil) {
        return;
    }
    UIImage *ic = [[CAAppLauncher shared] iconForBundleID:mapBid];
    if (ic) {
        self.mapIconView.image = ic;
        self.cachedIconBundleID = mapBid;
    }
}

- (void)setSuppressedByWorkspaceMode:(BOOL)suppressedByWorkspaceMode {
    if (_suppressedByWorkspaceMode == suppressedByWorkspaceMode) return;
    _suppressedByWorkspaceMode = suppressedByWorkspaceMode;
    [self refreshAppearanceAndPositionInSuperviewAnimated:NO];
    if (!suppressedByWorkspaceMode && !self.hidden) {
        self.needsDeferredTelemetryRender = YES;
        [self applyTelemetry:(self.currentState ?: [CAIPCBridge shared].latestTelemetry)];
    }
}

- (void)buildSubviews {
    _cardView = [[UIView alloc] initWithFrame:self.bounds];
    _cardView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _cardView.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.13 alpha:0.94];
    _cardView.layer.cornerRadius = 24.0;
    if (@available(iOS 13.0, *)) {
        _cardView.layer.cornerCurve = kCACornerCurveContinuous;
    }
    _cardView.clipsToBounds = YES;
    _cardView.layer.borderWidth = 1.4;
    _cardView.layer.borderColor = [UIColor colorWithRed:0.20 green:0.84 blue:0.98 alpha:0.72].CGColor;
    [self addSubview:_cardView];

    // Active Map App Icon Badge (Google Maps / Waze / Apple Maps)
    _mapIconView = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 36, 36)];
    _mapIconView.contentMode = UIViewContentModeScaleAspectFill;
    _mapIconView.clipsToBounds = YES;
    _mapIconView.layer.cornerRadius = 18.0;
    _mapIconView.layer.borderWidth = 1.0;
    _mapIconView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.24].CGColor;
    [_cardView addSubview:_mapIconView];

    // Red-Ring Speed Limit Sign (Used when Waze reports a road speed limit > 0)
    _limitSignOuter = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 36, 36)];
    _limitSignOuter.backgroundColor = [UIColor colorWithRed:0.91 green:0.14 blue:0.13 alpha:1.0];
    _limitSignOuter.layer.cornerRadius = 18.0;
    _limitSignOuter.hidden = YES;

    _limitSignInner = [[UIView alloc] initWithFrame:CGRectMake(4.0, 4.0, 28.0, 28.0)];
    _limitSignInner.backgroundColor = [UIColor whiteColor];
    _limitSignInner.layer.cornerRadius = 14.0;
    [_limitSignOuter addSubview:_limitSignInner];

    _limitLabel = [[UILabel alloc] initWithFrame:_limitSignInner.bounds];
    _limitLabel.textColor = [UIColor colorWithWhite:0.06 alpha:1.0];
    _limitLabel.font = [UIFont monospacedDigitSystemFontOfSize:14.0 weight:UIFontWeightBlack];
    _limitLabel.textAlignment = NSTextAlignmentCenter;
    _limitLabel.adjustsFontSizeToFitWidth = YES;
    _limitLabel.minimumScaleFactor = 0.7;
    _limitLabel.text = @"--";
    [_limitSignInner addSubview:_limitLabel];
    [_cardView addSubview:_limitSignOuter];

    // Speed Digits + Map Brand Unit + Live Indicator Dot
    _speedValueLabel = [[UILabel alloc] init];
    _speedValueLabel.textColor = [UIColor whiteColor];
    _speedValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:23.0 weight:UIFontWeightHeavy];
    _speedValueLabel.textAlignment = NSTextAlignmentCenter;
    _speedValueLabel.text = @"0";
    [_cardView addSubview:_speedValueLabel];

    _speedUnitLabel = [[UILabel alloc] init];
    _speedUnitLabel.textColor = [UIColor colorWithRed:0.42 green:0.88 blue:1.0 alpha:0.96];
    _speedUnitLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
    _speedUnitLabel.textAlignment = NSTextAlignmentCenter;
    _speedUnitLabel.text = @"km/h • WAZE";
    [_cardView addSubview:_speedUnitLabel];

    _liveDot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 6, 6)];
    _liveDot.backgroundColor = [UIColor colorWithRed:0.20 green:0.95 blue:0.55 alpha:1.0];
    _liveDot.layer.cornerRadius = 3.0;
    [_cardView addSubview:_liveDot];

    // Navigation / Camera Alert Section
    _navDivider = [[UIView alloc] init];
    _navDivider.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    [_cardView addSubview:_navDivider];

    _navSymbolLabel = [[UILabel alloc] init];
    _navSymbolLabel.textColor = [UIColor colorWithRed:0.35 green:0.92 blue:1.0 alpha:1.0];
    _navSymbolLabel.font = [UIFont systemFontOfSize:19.0 weight:UIFontWeightBlack];
    _navSymbolLabel.textAlignment = NSTextAlignmentCenter;
    [_cardView addSubview:_navSymbolLabel];

    _navDetailLabel = [[UILabel alloc] init];
    _navDetailLabel.textColor = [UIColor whiteColor];
    _navDetailLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightBold];
    [_cardView addSubview:_navDetailLabel];

    _navSubLabel = [[UILabel alloc] init];
    _navSubLabel.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    _navSubLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
    _navSubLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_cardView addSubview:_navSubLabel];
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
    self.needsDeferredTelemetryRender = YES;
    [self refreshAppearanceAndPositionInSuperviewAnimated:NO];
    if (!self.hidden && !self.suppressedByWorkspaceMode) {
        [self applyTelemetry:[CAIPCBridge shared].latestTelemetry];
    }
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
    NSString *activeMap = [self resolvedActiveMapBundleID];
    // Only display Waze turn/camera section if the telemetry actually belongs to the currently active map!
    if (self.currentState.mapBundleID.length && ![self.currentState.mapBundleID isEqualToString:activeMap]) {
        return NO;
    }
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
        return CGSizeMake(hasExtra ? 226.0 : 136.0, 48.0);
    }
}

- (void)applyMapBrandThemeForMapBundleID:(NSString *)activeMapBid
                                   limit:(NSInteger)lim
                               overspeed:(BOOL)over {
    [self ensureMapIconForBundleID:activeMapBid];
    BOOL isWaze = [activeMapBid isEqualToString:@"com.waze.iphone"] || [activeMapBid.lowercaseString containsString:@"waze"];
    BOOL isGMaps = [activeMapBid isEqualToString:@"com.google.Maps"];

    // Show Red Speed-Limit Ring ONLY when Waze is the active map AND a real speed limit (> 0) is active;
    // otherwise show the active map's authentic app icon (Google Maps icon for Google Maps, Waze icon for Waze)!
    BOOL showLimitRing = (isWaze && lim > 0);
    self.limitSignOuter.hidden = !showLimitRing;
    self.mapIconView.hidden = showLimitRing;
    if (showLimitRing) {
        CASetLabelTextIfChanged(self.limitLabel, [NSString stringWithFormat:@"%ld", (long)lim]);
    }

    if (over && showLimitRing) {
        self.speedValueLabel.textColor = [UIColor colorWithRed:1.0 green:0.34 blue:0.34 alpha:1.0];
        self.cardView.layer.borderColor = [UIColor colorWithRed:1.0 green:0.24 blue:0.22 alpha:0.96].CGColor;
        self.cardView.layer.borderWidth = 2.0;
        self.cardView.backgroundColor = [UIColor colorWithRed:0.28 green:0.05 blue:0.06 alpha:0.95];
    } else if (isGMaps) {
        // Unified Google Maps Theme (Google Royal Blue border + Google Green live dot)
        self.speedValueLabel.textColor = [UIColor whiteColor];
        self.cardView.layer.borderColor = [UIColor colorWithRed:0.26 green:0.52 blue:0.96 alpha:0.84].CGColor;
        self.cardView.layer.borderWidth = 1.4;
        self.cardView.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.15 alpha:0.94];
        self.speedUnitLabel.textColor = [UIColor colorWithRed:0.50 green:0.76 blue:1.0 alpha:0.98];
        self.liveDot.backgroundColor = [UIColor colorWithRed:0.20 green:0.82 blue:0.42 alpha:1.0];
    } else if (isWaze) {
        // Unified Waze Theme (Waze Cyan-Aqua border + Waze Neon Green/Cyan live dot)
        self.speedValueLabel.textColor = [UIColor whiteColor];
        self.cardView.layer.borderColor = [UIColor colorWithRed:0.20 green:0.82 blue:0.98 alpha:0.76].CGColor;
        self.cardView.layer.borderWidth = 1.4;
        self.cardView.backgroundColor = [UIColor colorWithRed:0.05 green:0.09 blue:0.13 alpha:0.94];
        self.speedUnitLabel.textColor = [UIColor colorWithRed:0.42 green:0.90 blue:1.0 alpha:0.98];
        BOOL wazeHookLive = ([self.currentState.sourceTag hasPrefix:@"waze"] || [self.currentState.sourceTag isEqualToString:@"hlp"]);
        self.liveDot.backgroundColor = wazeHookLive
            ? [UIColor colorWithRed:0.20 green:0.96 blue:0.55 alpha:1.0]
            : [UIColor colorWithRed:0.25 green:0.82 blue:1.0 alpha:0.90];
    } else {
        // Apple Maps / Vietmap / Other Navigation App Theme
        self.speedValueLabel.textColor = [UIColor whiteColor];
        self.cardView.layer.borderColor = [UIColor colorWithRed:0.20 green:0.88 blue:0.62 alpha:0.72].CGColor;
        self.cardView.layer.borderWidth = 1.4;
        self.cardView.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.13 alpha:0.94];
        self.speedUnitLabel.textColor = [UIColor colorWithRed:0.45 green:0.95 blue:0.75 alpha:0.95];
        self.liveDot.backgroundColor = [UIColor colorWithRed:0.20 green:0.95 blue:0.55 alpha:1.0];
    }
}

- (void)applyTelemetry:(CAWazeTelemetryState *)state {
    CAWazeTelemetryState *incoming = state ?: [[CAWazeTelemetryState alloc] init];

    // Zero-CPU fast exit whenever the bubble is hidden (e.g. 2-pane Split-Screen or Bubble Turned Off)
    if (self.suppressedByWorkspaceMode || self.hidden) {
        self.currentState = incoming;
        self.needsDeferredTelemetryRender = YES;
        return;
    }

    NSString *activeMapBid = [self resolvedActiveMapBundleID];
    BOOL mapChanged = ![activeMapBid isEqualToString:(self.lastRenderedMapBid ?: @"")];
    BOOL stateMatchesMap = (!incoming.mapBundleID.length || [incoming.mapBundleID isEqualToString:activeMapBid]);

    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSInteger spd = MAX(0, incoming.speedKmh);
    NSInteger lim = stateMatchesMap ? incoming.speedLimitKmh : 0;
    BOOL over = (lim > 0 && spd > lim);
    BOOL urgentChange = mapChanged ||
                        (over != self.isOverspeed) ||
                        (stateMatchesMap && incoming.alertTitle.length > 0 &&
                         ![incoming.alertTitle isEqualToString:(self.currentState.alertTitle ?: @"")]);

    if (!urgentChange && !self.needsDeferredTelemetryRender && (now - self.lastTelemetryRenderAt) < 0.45) {
        self.currentState = incoming;
        return;
    }

    BOOL prevExtra = [self hasActiveNavOrAlertSection];
    self.currentState = incoming;
    self.needsDeferredTelemetryRender = NO;
    self.lastTelemetryRenderAt = now;
    self.isOverspeed = over;
    self.lastRenderedMapBid = activeMapBid;

    CASetLabelTextIfChanged(self.speedValueLabel, [NSString stringWithFormat:@"%ld", (long)spd]);
    [self applyMapBrandThemeForMapBundleID:activeMapBid limit:lim overspeed:over];

    BOOL nowExtra = [self hasActiveNavOrAlertSection];
    if (nowExtra) {
        NSString *mapName = [[CAAppLauncher shared] displayNameForBundleID:activeMapBid];
        if (self.currentState.alertTitle.length > 0) {
            if ([self.currentState.alertIconType isEqualToString:@"camera"]) {
                CASetLabelTextIfChanged(self.navSymbolLabel, @"◉");
                self.navSymbolLabel.textColor = [UIColor colorWithRed:1.0 green:0.42 blue:0.35 alpha:1.0];
            } else if ([self.currentState.alertIconType isEqualToString:@"police"]) {
                CASetLabelTextIfChanged(self.navSymbolLabel, @"★");
                self.navSymbolLabel.textColor = [UIColor colorWithRed:0.38 green:0.72 blue:1.0 alpha:1.0];
            } else {
                CASetLabelTextIfChanged(self.navSymbolLabel, @"▲");
                self.navSymbolLabel.textColor = [UIColor colorWithRed:1.0 green:0.80 blue:0.25 alpha:1.0];
            }
            NSString *distTxt = [CAWazeBubbleView formatDistanceMeters:self.currentState.alertDistanceM];
            CASetLabelTextIfChanged(self.navDetailLabel, distTxt.length ? distTxt : @"Chú ý");
            CASetLabelTextIfChanged(self.navSubLabel, self.currentState.alertTitle);
        } else if (self.currentState.isNavigating || self.currentState.turnSymbol.length > 0) {
            CASetLabelTextIfChanged(self.navSymbolLabel, self.currentState.turnSymbol.length ? self.currentState.turnSymbol : @"↑");
            self.navSymbolLabel.textColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.82 alpha:1.0];
            NSString *distTxt = [CAWazeBubbleView formatDistanceMeters:self.currentState.turnDistanceM];
            CASetLabelTextIfChanged(self.navDetailLabel, distTxt.length ? distTxt : @"Đang dẫn");
            CASetLabelTextIfChanged(self.navSubLabel, self.currentState.streetName.length ? self.currentState.streetName : mapName);
        } else if (self.currentState.streetName.length > 0) {
            CASetLabelTextIfChanged(self.navSymbolLabel, @"➤");
            self.navSymbolLabel.textColor = [UIColor colorWithRed:0.35 green:0.90 blue:0.75 alpha:1.0];
            CASetLabelTextIfChanged(self.navDetailLabel, mapName);
            CASetLabelTextIfChanged(self.navSubLabel, self.currentState.streetName);
        }
    }

    NSInteger curStyle = [CAPrefs shared].wazeBubbleStyle;
    if (prevExtra != nowExtra) {
        [self refreshAppearanceAndPositionInSuperviewAnimated:NO];
    } else if (mapChanged || curStyle != self.lastRenderedStyle || nowExtra != self.lastRenderedExtra) {
        [self setNeedsLayout];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    NSInteger style = [CAPrefs shared].wazeBubbleStyle;
    BOOL vertical = (style == 1);
    BOOL hasExtra = [self hasActiveNavOrAlertSection];
    NSString *activeMapBid = [self resolvedActiveMapBundleID];
    NSString *mapShort = [self shortBrandTagForMapBundleID:activeMapBid];
    [self ensureMapIconForBundleID:activeMapBid];

    self.lastRenderedStyle = style;
    self.lastRenderedExtra = hasExtra;

    self.cardView.frame = b;
    self.cardView.layer.cornerRadius = vertical ? 20.0 : (b.size.height * 0.5);

    if (vertical) {
        CGRect badgeFrame = CGRectMake((b.size.width - 34.0) * 0.5, 5.0, 34.0, 34.0);
        self.mapIconView.frame = badgeFrame;
        self.mapIconView.layer.cornerRadius = 17.0;
        self.limitSignOuter.frame = badgeFrame;
        self.limitSignOuter.layer.cornerRadius = 17.0;
        self.limitSignInner.frame = CGRectMake(3.8, 3.8, 26.4, 26.4);
        self.limitSignInner.layer.cornerRadius = 13.2;
        self.limitLabel.frame = self.limitSignInner.bounds;

        self.liveDot.frame = CGRectMake(b.size.width - 11.0, 6.0, 5.5, 5.5);
        self.speedValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:20.5 weight:UIFontWeightHeavy];
        self.speedValueLabel.frame = CGRectMake(2.0, 41.0, b.size.width - 4.0, 23.0);
        CASetLabelTextIfChanged(self.speedUnitLabel, mapShort);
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
        CGRect badgeFrame = CGRectMake(6.0, (b.size.height - 36.0) * 0.5, 36.0, 36.0);
        self.mapIconView.frame = badgeFrame;
        self.mapIconView.layer.cornerRadius = 18.0;
        self.limitSignOuter.frame = badgeFrame;
        self.limitSignOuter.layer.cornerRadius = 18.0;
        self.limitSignInner.frame = CGRectMake(4.0, 4.0, 28.0, 28.0);
        self.limitSignInner.layer.cornerRadius = 14.0;
        self.limitLabel.frame = self.limitSignInner.bounds;

        self.speedValueLabel.font = [UIFont monospacedDigitSystemFontOfSize:23.0 weight:UIFontWeightHeavy];
        self.speedValueLabel.frame = CGRectMake(46.0, 3.0, 72.0, 26.0);
        CASetLabelTextIfChanged(self.speedUnitLabel, [NSString stringWithFormat:@"km/h • %@", mapShort]);
        self.speedUnitLabel.frame = CGRectMake(44.0, 29.0, 82.0, 13.0);
        self.liveDot.frame = CGRectMake(120.0, 8.0, 6.0, 6.0);

        self.navDivider.hidden = !hasExtra;
        self.navSymbolLabel.hidden = !hasExtra;
        self.navDetailLabel.hidden = !hasExtra;
        self.navSubLabel.hidden = !hasExtra;

        if (hasExtra) {
            self.navDivider.frame = CGRectMake(130.0, 9.0, 1.0, b.size.height - 18.0);
            self.navSymbolLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBlack];
            self.navSymbolLabel.frame = CGRectMake(134.0, 5.0, 24.0, 23.0);
            self.navDetailLabel.textAlignment = NSTextAlignmentLeft;
            self.navDetailLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightBold];
            self.navDetailLabel.frame = CGRectMake(159.0, 6.0, b.size.width - 167.0, 17.0);
            self.navSubLabel.frame = CGRectMake(136.0, 26.0, b.size.width - 144.0, 15.0);
        }
    }
}

- (void)refreshAppearanceAndPositionInSuperviewAnimated:(BOOL)animated {
    CAPrefs *prefs = [CAPrefs shared];
    BOOL visible = prefs.enabled && prefs.wazeBubbleEnabled && (prefs.bubbleDisplayMode != 0) && !self.suppressedByWorkspaceMode;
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
            [UIView animateWithDuration:0.18 animations:applyWinBlock];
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
        [UIView animateWithDuration:0.20 animations:applyBlock];
    } else {
        applyBlock();
    }
    [self.superview bringSubviewToFront:self];
}

#pragma mark - Interactive Gestures (Zero-IPC-Storm Drag Save, Double-Tap Layout Morph, Single-Tap Open Active Map)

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
            [UIView animateWithDuration:0.16 animations:^{
                self.hostTightWindow.frame = wf;
            }];
            CGFloat cx = CGRectGetMidX(wf);
            CGFloat cy = CGRectGetMidY(wf);
            [[CAPrefs shared] saveBubbleNormalizedPositionX:((cx - vr.origin.x) / MAX(vr.size.width, 1.0))
                                                          y:((cy - vr.origin.y) / MAX(vr.size.height, 1.0))];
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

        [UIView animateWithDuration:0.16 animations:^{
            self.center = c;
        }];

        CGFloat nx = (c.x - sv.origin.x) / MAX(sv.size.width, 1.0);
        CGFloat ny = (c.y - sv.origin.y) / MAX(sv.size.height, 1.0);
        [[CAPrefs shared] saveBubbleNormalizedPositionX:nx y:ny];
        CALogInfo(@"BUBBLE", @"Saved Floating Bubble position quietly: norm=(%.3f, %.3f)", nx, ny);
    }
}

- (void)handleDoubleTap {
    NSInteger nextStyle = ([CAPrefs shared].wazeBubbleStyle == 1) ? 0 : 1;
    [[CAPrefs shared] saveBubbleNormalizedPositionX:-1.0 y:-1.0];
    [[CAPrefs shared] updateValue:@(nextStyle) forKey:@"wazeBubbleStyle"];
    [self refreshAppearanceAndPositionInSuperviewAnimated:YES];
    CALogInfo(@"BUBBLE", @"Toggled Floating Bubble style -> %@", nextStyle == 1 ? @"Vertical (Dock)" : @"Horizontal");
}

- (void)handleSingleTap {
    CALogInfo(@"BUBBLE", @"Single-tapped Unified Bubble -> opening Split-Screen with %@", [self resolvedActiveMapBundleID]);
    if (self.onSingleTap) {
        self.onSingleTap();
    }
}

@end
