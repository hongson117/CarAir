#import "CARightMenuView.h"
#import <QuartzCore/QuartzCore.h>

@interface CARightMenuView ()
@property (nonatomic, strong) UIView *leftBorderLine;
@property (nonatomic, strong) UIButton *singleBtn;
@property (nonatomic, strong) UIButton *splitBtn;
@property (nonatomic, strong) UIButton *fullBtn;
@property (nonatomic, strong) UIButton *appsBtn;
@property (nonatomic, strong) UIButton *homeBtn;
@end

@implementation CARightMenuView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.96];
        self.clipsToBounds = YES;
        [self buildMenuButtons];
    }
    return self;
}

- (UIButton *)makeMenuButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.numberOfLines = 2;
    b.titleLabel.textAlignment = NSTextAlignmentCenter;
    b.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    b.layer.cornerRadius = 8.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    b.exclusiveTouch = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    return b;
}

- (void)buildMenuButtons {
    _leftBorderLine = [[UIView alloc] initWithFrame:CGRectZero];
    _leftBorderLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    [self addSubview:_leftBorderLine];

    _singleBtn = [self makeMenuButtonWithTitle:@"▢\n1 Màn" action:@selector(handleSingleTap)];
    _splitBtn  = [self makeMenuButtonWithTitle:@"◫\n2 Màn" action:@selector(handleSplitTap)];
    _fullBtn   = [self makeMenuButtonWithTitle:@"⛶\nFull" action:@selector(handleFullTap)];
    _appsBtn   = [self makeMenuButtonWithTitle:@"⊞\nApp" action:@selector(handleAppsTap)];
    _homeBtn   = [self makeMenuButtonWithTitle:@"⌂\nXe" action:@selector(handleHomeTap)];

    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleSplitLongPress:)];
    lp.minimumPressDuration = 0.65;
    [_splitBtn addGestureRecognizer:lp];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    if (W < 16.0 || H < 80.0) return;

    self.leftBorderLine.frame = CGRectMake(0.0, 0.0, 1.0, H);

    NSArray<UIButton *> *btns = @[self.singleBtn, self.splitBtn, self.fullBtn, self.appsBtn, self.homeBtn];
    CGFloat padY = (H < 350.0) ? 5.0 : 8.0;
    CGFloat gap = (H < 350.0) ? 4.0 : 6.0;
    CGFloat padX = 3.0;
    CGFloat btnW = MAX(24.0, W - padX * 2.0);
    CGFloat availH = H - padY * 2.0 - gap * (btns.count - 1);
    CGFloat btnH = MAX(32.0, floor(availH / (CGFloat)btns.count));
    CGFloat fontSize = (W >= 42.0) ? 10.5 : 9.2;

    CGFloat y = padY;
    for (UIButton *b in btns) {
        b.frame = CGRectMake(padX, y, btnW, btnH);
        b.titleLabel.font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightBold];
        y += btnH + gap;
    }
}

- (void)applyHighlight:(BOOL)active accentRed:(BOOL)accentRed toButton:(UIButton *)btn {
    if (active) {
        if (accentRed) {
            btn.backgroundColor = [UIColor colorWithRed:0.86 green:0.18 blue:0.24 alpha:0.95];
            btn.layer.borderColor = [UIColor colorWithRed:1.0 green:0.52 blue:0.54 alpha:0.90].CGColor;
        } else {
            btn.backgroundColor = [UIColor colorWithRed:0.12 green:0.70 blue:0.42 alpha:0.96];
            btn.layer.borderColor = [UIColor colorWithRed:0.40 green:0.98 blue:0.72 alpha:0.90].CGColor;
        }
    } else if (accentRed) {
        btn.backgroundColor = [UIColor colorWithRed:0.28 green:0.12 blue:0.16 alpha:0.85];
        btn.layer.borderColor = [UIColor colorWithRed:0.92 green:0.35 blue:0.40 alpha:0.55].CGColor;
    } else {
        btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    }
}

- (void)updateWithOverlayVisible:(BOOL)overlayVisible
                   workspaceMode:(NSInteger)mode
                fullscreenActive:(BOOL)fullscreen {
    BOOL isSingle = overlayVisible && (mode == 1) && !fullscreen;
    BOOL isSplit  = overlayVisible && (mode == 2);
    BOOL isFull   = overlayVisible && (mode == 1) && fullscreen;
    BOOL isCarHome = !overlayVisible;

    [self applyHighlight:isSingle accentRed:NO toButton:self.singleBtn];
    [self applyHighlight:isSplit accentRed:NO toButton:self.splitBtn];
    [self applyHighlight:isFull accentRed:YES toButton:self.fullBtn];
    [self applyHighlight:NO accentRed:NO toButton:self.appsBtn];
    [self applyHighlight:isCarHome accentRed:NO toButton:self.homeBtn];
}

- (void)handleSingleTap {
    if (self.onSelectSingleScreen) self.onSelectSingleScreen();
}

- (void)handleSplitTap {
    if (self.onSelectSplitScreen) self.onSelectSplitScreen();
}

- (void)handleSplitLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state == UIGestureRecognizerStateBegan && self.onSwapSplitPanes) {
        self.onSwapSplitPanes();
    }
}

- (void)handleFullTap {
    if (self.onSelectFullScreen) self.onSelectFullScreen();
}

- (void)handleAppsTap {
    if (self.onOpenAppPicker) self.onOpenAppPicker();
}

- (void)handleHomeTap {
    if (self.onGoCarHome) self.onGoCarHome();
}

@end
