#import "CAOnCarKeyboardView.h"
#import <QuartzCore/QuartzCore.h>

@interface CAOnCarKeyboardView ()
@property (nonatomic, strong) UIVisualEffectView *blurBg;
@property (nonatomic, strong) UILabel *appBadgeLabel;
@property (nonatomic, strong) UILabel *previewLabel;
@property (nonatomic, strong) UIButton *clearButton;
@property (nonatomic, strong) UIButton *hideButton;
@property (nonatomic, strong) NSArray<NSArray<UIButton *> *> *keyRows;
@property (nonatomic, strong) UIButton *shiftButton;
@property (nonatomic, strong) UIButton *spaceButton;
@property (nonatomic, strong) UIButton *returnButton;
@property (nonatomic, strong) UIButton *backspaceButton;
@property (nonatomic, assign) BOOL uppercaseMode;
@end

@implementation CAOnCarKeyboardView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _uppercaseMode = NO;
        self.backgroundColor = [UIColor clearColor];
        self.clipsToBounds = YES;
        self.layer.cornerRadius = 14.0;
        if (@available(iOS 13.0, *)) {
            self.layer.cornerCurve = kCACornerCurveContinuous;
        }
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
        [self buildKeyboardSubviews];
    }
    return self;
}

- (UIButton *)makeKeyButtonWithTitle:(NSString *)title
                                 tag:(NSInteger)tag
                             special:(BOOL)special
                              action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.tag = tag;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:(special ? 12.5 : 14.0) weight:(special ? UIFontWeightBold : UIFontWeightSemibold)];
    b.backgroundColor = special
        ? [UIColor colorWithRed:0.18 green:0.21 blue:0.27 alpha:0.95]
        : [UIColor colorWithRed:0.24 green:0.26 blue:0.32 alpha:0.95];
    b.layer.cornerRadius = 7.0;
    b.layer.borderWidth = 0.6;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)buildKeyboardSubviews {
    UIBlurEffect *eff = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    if (@available(iOS 13.0, *)) {
        eff = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
    }
    _blurBg = [[UIVisualEffectView alloc] initWithEffect:eff];
    _blurBg.frame = self.bounds;
    _blurBg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:_blurBg];

    UIView *tint = [[UIView alloc] initWithFrame:self.bounds];
    tint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tint.backgroundColor = [UIColor colorWithRed:0.05 green:0.07 blue:0.10 alpha:0.74];
    [_blurBg.contentView addSubview:tint];

    _appBadgeLabel = [[UILabel alloc] init];
    _appBadgeLabel.textColor = [UIColor colorWithRed:0.35 green:0.96 blue:0.70 alpha:1.0];
    _appBadgeLabel.backgroundColor = [UIColor colorWithRed:0.09 green:0.32 blue:0.24 alpha:0.75];
    _appBadgeLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
    _appBadgeLabel.textAlignment = NSTextAlignmentCenter;
    _appBadgeLabel.layer.cornerRadius = 6.0;
    _appBadgeLabel.clipsToBounds = YES;
    _appBadgeLabel.text = @" ⌨ Gõ trên xe ";
    [_blurBg.contentView addSubview:_appBadgeLabel];

    _previewLabel = [[UILabel alloc] init];
    _previewLabel.textColor = [UIColor whiteColor];
    _previewLabel.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    _previewLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    _previewLabel.layer.cornerRadius = 6.0;
    _previewLabel.clipsToBounds = YES;
    _previewLabel.text = @"  Nhập tìm kiếm YouTube / Bản đồ...";
    [_blurBg.contentView addSubview:_previewLabel];

    _clearButton = [self makeKeyButtonWithTitle:@"Xoá" tag:0 special:YES action:@selector(handleClearTapped)];
    [_blurBg.contentView addSubview:_clearButton];

    _hideButton = [self makeKeyButtonWithTitle:@"Ẩn ▾" tag:0 special:YES action:@selector(handleDismissTapped)];
    _hideButton.backgroundColor = [UIColor colorWithRed:0.38 green:0.16 blue:0.18 alpha:0.92];
    [_blurBg.contentView addSubview:_hideButton];

    NSArray<NSArray<NSString *> *> *specs = @[
        @[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8", @"9", @"0"],
        @[@"q", @"w", @"e", @"r", @"t", @"y", @"u", @"i", @"o", @"p"],
        @[@"a", @"s", @"d", @"f", @"g", @"h", @"j", @"k", @"l", @"-", @"/"],
        @[@"z", @"x", @"c", @"v", @"b", @"n", @"m", @".", @","]
    ];

    NSMutableArray<NSArray<UIButton *> *> *rows = [NSMutableArray array];
    for (NSUInteger r = 0; r < specs.count; r++) {
        NSMutableArray<UIButton *> *rowBtns = [NSMutableArray array];
        for (NSString *ch in specs[r]) {
            UIButton *kb = [self makeKeyButtonWithTitle:ch tag:(NSInteger)r special:NO action:@selector(handleCharKeyTapped:)];
            [_blurBg.contentView addSubview:kb];
            [rowBtns addObject:kb];
        }
        [rows addObject:rowBtns];
    }
    _keyRows = rows;

    _backspaceButton = [self makeKeyButtonWithTitle:@"⌫" tag:0 special:YES action:@selector(handleBackspaceTapped)];
    [_blurBg.contentView addSubview:_backspaceButton];

    _shiftButton = [self makeKeyButtonWithTitle:@"⇧" tag:0 special:YES action:@selector(handleShiftTapped)];
    [_blurBg.contentView addSubview:_shiftButton];

    _spaceButton = [self makeKeyButtonWithTitle:@"Dấu cách" tag:0 special:NO action:@selector(handleSpaceTapped)];
    [_blurBg.contentView addSubview:_spaceButton];

    _returnButton = [self makeKeyButtonWithTitle:@"Tìm ↵" tag:0 special:YES action:@selector(handleReturnTapped)];
    _returnButton.backgroundColor = [UIColor colorWithRed:0.12 green:0.68 blue:0.42 alpha:0.98];
    [_blurBg.contentView addSubview:_returnButton];
}

- (void)updateTargetAppName:(NSString *)appName previewText:(NSString *)previewText {
    self.targetAppName = appName ?: @"";
    self.previewText = previewText ?: @"";
    _appBadgeLabel.text = appName.length ? [NSString stringWithFormat:@" ⌨ %@ ", appName] : @" ⌨ Gõ trên xe ";
    if (previewText.length > 0) {
        _previewLabel.text = [NSString stringWithFormat:@"  %@", previewText];
        _previewLabel.textColor = [UIColor whiteColor];
    } else {
        _previewLabel.text = @"  Gõ từ khoá tìm kiếm...";
        _previewLabel.textColor = [UIColor colorWithWhite:0.72 alpha:1.0];
    }
    [self setNeedsLayout];
}

- (void)refreshLetterCase {
    for (NSUInteger r = 1; r < self.keyRows.count; r++) {
        for (UIButton *b in self.keyRows[r]) {
            NSString *cur = [b titleForState:UIControlStateNormal] ?: @"";
            if (cur.length == 1) {
                unichar c = [cur characterAtIndex:0];
                if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
                    NSString *next = self.uppercaseMode ? cur.uppercaseString : cur.lowercaseString;
                    [b setTitle:next forState:UIControlStateNormal];
                }
            }
        }
    }
    self.shiftButton.backgroundColor = self.uppercaseMode
        ? [UIColor colorWithRed:0.18 green:0.56 blue:0.94 alpha:0.96]
        : [UIColor colorWithRed:0.18 green:0.21 blue:0.27 alpha:0.95];
}

- (void)handleCharKeyTapped:(UIButton *)sender {
    NSString *ch = [sender titleForState:UIControlStateNormal];
    if (!ch.length) return;
    if (self.onInsertText) self.onInsertText(ch);
    if (self.uppercaseMode) {
        self.uppercaseMode = NO;
        [self refreshLetterCase];
    }
}

- (void)handleShiftTapped {
    self.uppercaseMode = !self.uppercaseMode;
    [self refreshLetterCase];
}

- (void)handleSpaceTapped {
    if (self.onInsertText) self.onInsertText(@" ");
}

- (void)handleBackspaceTapped {
    if (self.onBackspace) self.onBackspace();
}

- (void)handleClearTapped {
    if (self.onClear) self.onClear();
}

- (void)handleReturnTapped {
    if (self.onReturnKey) self.onReturnKey();
}

- (void)handleDismissTapped {
    if (self.onDismiss) self.onDismiss();
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    if (b.size.width < 120 || b.size.height < 80) return;

    CGFloat pad = 5.0;
    CGFloat gap = 3.5;
    CGFloat topBarH = 24.0;

    CGFloat badgeW = MIN(108.0, MAX(76.0, b.size.width * 0.22));
    CGFloat actionW = 46.0;
    self.appBadgeLabel.frame = CGRectMake(pad, 4.0, badgeW, topBarH);
    self.hideButton.frame = CGRectMake(b.size.width - pad - actionW, 4.0, actionW, topBarH);
    self.clearButton.frame = CGRectMake(CGRectGetMinX(self.hideButton.frame) - gap - 42.0, 4.0, 42.0, topBarH);
    CGFloat prevX = CGRectGetMaxX(self.appBadgeLabel.frame) + gap;
    self.previewLabel.frame = CGRectMake(prevX, 4.0, MAX(40.0, CGRectGetMinX(self.clearButton.frame) - gap - prevX), topBarH);

    CGFloat keysTop = 4.0 + topBarH + 4.0;
    CGFloat availH = b.size.height - keysTop - pad;
    CGFloat rowH = floor((availH - gap * 3.0) / 4.0);
    CGFloat usableW = b.size.width - pad * 2.0;

    // Row 0: 1..0 + Backspace
    NSArray<UIButton *> *r0 = self.keyRows[0];
    CGFloat bsW = MAX(38.0, floor(usableW * 0.11));
    CGFloat r0KeyW = floor((usableW - bsW - gap * (CGFloat)r0.count) / (CGFloat)r0.count);
    for (NSUInteger i = 0; i < r0.count; i++) {
        r0[i].frame = CGRectMake(pad + i * (r0KeyW + gap), keysTop, r0KeyW, rowH);
    }
    self.backspaceButton.frame = CGRectMake(b.size.width - pad - bsW, keysTop, bsW, rowH);

    // Row 1: q..p (10 keys)
    NSArray<UIButton *> *r1 = self.keyRows[1];
    CGFloat y1 = keysTop + (rowH + gap);
    CGFloat r1KeyW = floor((usableW - gap * (CGFloat)(r1.count - 1)) / (CGFloat)r1.count);
    for (NSUInteger i = 0; i < r1.count; i++) {
        r1[i].frame = CGRectMake(pad + i * (r1KeyW + gap), y1, r1KeyW, rowH);
    }

    // Row 2: a..l - / (11 keys)
    NSArray<UIButton *> *r2 = self.keyRows[2];
    CGFloat y2 = keysTop + (rowH + gap) * 2.0;
    CGFloat r2KeyW = floor((usableW - gap * (CGFloat)(r2.count - 1)) / (CGFloat)r2.count);
    for (NSUInteger i = 0; i < r2.count; i++) {
        r2[i].frame = CGRectMake(pad + i * (r2KeyW + gap), y2, r2KeyW, rowH);
    }

    // Row 3: Shift + z..m . , + Space + Return
    NSArray<UIButton *> *r3 = self.keyRows[3];
    CGFloat y3 = keysTop + (rowH + gap) * 3.0;
    CGFloat shW = MAX(32.0, floor(usableW * 0.085));
    CGFloat retW = MAX(52.0, floor(usableW * 0.145));
    CGFloat spW = MAX(62.0, floor(usableW * 0.18));
    CGFloat remW = usableW - shW - retW - spW - gap * (CGFloat)(r3.count + 2);
    CGFloat r3KeyW = floor(remW / (CGFloat)r3.count);

    self.shiftButton.frame = CGRectMake(pad, y3, shW, rowH);
    CGFloat xCur = CGRectGetMaxX(self.shiftButton.frame) + gap;
    for (NSUInteger i = 0; i < r3.count; i++) {
        r3[i].frame = CGRectMake(xCur, y3, r3KeyW, rowH);
        xCur += r3KeyW + gap;
    }
    self.spaceButton.frame = CGRectMake(xCur, y3, spW, rowH);
    self.returnButton.frame = CGRectMake(b.size.width - pad - retW, y3, retW, rowH);
}

@end
