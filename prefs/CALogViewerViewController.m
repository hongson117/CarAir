#import "CALogViewerViewController.h"
#import "CALogger.h"

@interface CALogViewerViewController ()
@property (nonatomic, strong) UISegmentedControl *filterSegment;
@property (nonatomic, strong) UILabel *summaryLabel;
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, copy) NSString *rawLogText;
@end

@implementation CALogViewerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Chẩn đoán CarAir.log";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    _filterSegment = [[UISegmentedControl alloc] initWithItems:@[@"Tất cả", @"Lỗi/Cảnh báo", @"Waze", @"CarPlay/Scene"]];
    _filterSegment.selectedSegmentIndex = 0;
    _filterSegment.translatesAutoresizingMaskIntoConstraints = NO;
    [_filterSegment addTarget:self action:@selector(applyFilter) forControlEvents:UIControlEventValueChanged];

    _summaryLabel = [[UILabel alloc] init];
    _summaryLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.0 weight:UIFontWeightMedium];
    _summaryLabel.textColor = [UIColor secondaryLabelColor];
    _summaryLabel.numberOfLines = 2;
    _summaryLabel.translatesAutoresizingMaskIntoConstraints = NO;

    _textView = [[UITextView alloc] init];
    _textView.editable = NO;
    _textView.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.09 alpha:1.0];
    _textView.textColor = [UIColor colorWithRed:0.86 green:0.95 blue:0.90 alpha:1.0];
    _textView.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightRegular];
    _textView.layer.cornerRadius = 10.0;
    _textView.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:_filterSegment];
    [self.view addSubview:_summaryLabel];
    [self.view addSubview:_textView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_filterSegment.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_filterSegment.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [_filterSegment.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],

        [_summaryLabel.topAnchor constraintEqualToAnchor:_filterSegment.bottomAnchor constant:6],
        [_summaryLabel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:14],
        [_summaryLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-14],

        [_textView.topAnchor constraintEqualToAnchor:_summaryLabel.bottomAnchor constant:6],
        [_textView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:10],
        [_textView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-10],
        [_textView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10]
    ]];

    UIBarButtonItem *refreshBtn = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                                target:self
                                                                                action:@selector(reloadLogs)];
    UIBarButtonItem *shareBtn = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                                              target:self
                                                                              action:@selector(shareLogs)];
    UIBarButtonItem *copyBtn = [[UIBarButtonItem alloc] initWithTitle:@"Chép"
                                                                style:UIBarButtonItemStylePlain
                                                               target:self
                                                               action:@selector(copyLogs)];
    UIBarButtonItem *clearBtn = [[UIBarButtonItem alloc] initWithTitle:@"Xoá"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(clearLogs)];
    self.navigationItem.rightBarButtonItems = @[shareBtn, refreshBtn, copyBtn, clearBtn];
    [self reloadLogs];
}

- (void)reloadLogs {
    NSString *path = CALogFilePath();
    NSString *content = [NSString stringWithContentsOfFile:path
                                                  encoding:NSUTF8StringEncoding
                                                     error:nil];
    self.rawLogText = content ?: @"";
    [self applyFilter];
}

- (void)applyFilter {
    NSArray<NSString *> *lines = [self.rawLogText componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSInteger mode = self.filterSegment.selectedSegmentIndex;
    NSMutableArray<NSString *> *matched = [NSMutableArray array];

    NSUInteger errCount = 0;
    NSUInteger warnCount = 0;
    NSUInteger wazeCount = 0;

    for (NSString *line in lines) {
        if (!line.length) continue;
        BOOL isErr = ([line containsString:@"[ERROR]"] || [line containsString:@"[CRASH]"] || [line localizedCaseInsensitiveContainsString:@"exception"] || [line localizedCaseInsensitiveContainsString:@"failed"]);
        BOOL isWarn = ([line containsString:@"[WARN]"] || [line containsString:@"[MEM]"]);
        BOOL isWaze = ([line containsString:@"[WAZE]"] || [line containsString:@"[BUBBLE]"] || [line localizedCaseInsensitiveContainsString:@"waze"]);
        BOOL isCarPlay = ([line containsString:@"[CARPLAY]"] || [line containsString:@"[SCENE]"] || [line containsString:@"[SPLIT]"]);

        if (isErr) errCount++;
        if (isWarn) warnCount++;
        if (isWaze) wazeCount++;

        if (mode == 0) {
            [matched addObject:line];
        } else if (mode == 1 && (isErr || isWarn)) {
            [matched addObject:line];
        } else if (mode == 2 && isWaze) {
            [matched addObject:line];
        } else if (mode == 3 && isCarPlay) {
            [matched addObject:line];
        }
    }

    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:CALogFilePath() error:nil];
    double kb = attrs ? ([attrs fileSize] / 1024.0) : 0.0;
    self.summaryLabel.text = [NSString stringWithFormat:@"Dung lượng: %.1f KB | Lỗi: %lu | Cảnh báo: %lu | Dòng Waze: %lu\nĐang hiển thị: %lu dòng",
                              kb, (unsigned long)errCount, (unsigned long)warnCount, (unsigned long)wazeCount, (unsigned long)matched.count];

    NSString *joined = [matched componentsJoinedByString:@"\n"];
    self.textView.text = joined.length ? joined : @"(Không có dòng nhật ký nào khớp bộ lọc này)";
    if (self.textView.text.length > 20) {
        [self.textView scrollRangeToVisible:NSMakeRange(self.textView.text.length - 1, 1)];
    }
}

- (void)copyLogs {
    [UIPasteboard generalPasteboard].string = self.textView.text ?: @"";
}

- (void)shareLogs {
    NSString *path = CALogFilePath();
    NSURL *fileURL = [NSURL fileURLWithPath:path];
    NSArray *items = [[NSFileManager defaultManager] fileExistsAtPath:path]
        ? @[fileURL] : @[self.textView.text ?: @""];
    UIActivityViewController *act = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    if (act.popoverPresentationController) {
        act.popoverPresentationController.sourceView = self.view;
        act.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width - 40, 0, 20, 20);
    }
    [self presentViewController:act animated:YES completion:nil];
}

- (void)clearLogs {
    CALogClear();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self reloadLogs];
    });
}

// Preferences.framework PSController protocol compatibility
- (void)setSpecifier:(__unused id)specifier {}
- (id)specifier { return nil; }
- (void)setParentController:(__unused id)parent {}
- (id)parentController { return nil; }
- (void)setRootController:(__unused id)root {}
- (id)rootController { return nil; }
- (void)handleURL:(__unused NSDictionary *)url {}
- (BOOL)canBeShownFromSuspendedState { return YES; }

@end
