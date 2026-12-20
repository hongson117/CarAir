#import "CALogViewerViewController.h"
#import "CALogger.h"

@interface CALogViewerViewController ()
@property (nonatomic, strong) UITextView *textView;
@end

@implementation CALogViewerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Nhật ký CarAir.log";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    _textView = [[UITextView alloc] initWithFrame:self.view.bounds];
    _textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textView.editable = NO;
    _textView.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightRegular];
    [self.view addSubview:_textView];

    UIBarButtonItem *copyBtn = [[UIBarButtonItem alloc] initWithTitle:@"Sao chép"
                                                                style:UIBarButtonItemStylePlain
                                                               target:self
                                                               action:@selector(copyLogs)];
    UIBarButtonItem *clearBtn = [[UIBarButtonItem alloc] initWithTitle:@"Xoá"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:self
                                                                action:@selector(clearLogs)];
    self.navigationItem.rightBarButtonItems = @[copyBtn, clearBtn];
    [self reloadLogs];
}

- (void)reloadLogs {
    NSString *content = [NSString stringWithContentsOfFile:CALogFilePath()
                                                  encoding:NSUTF8StringEncoding
                                                     error:nil];
    self.textView.text = content.length ? content : @"(Chưa có log nào trong CarAir.log)";
    if (self.textView.text.length > 20) {
        [self.textView scrollRangeToVisible:NSMakeRange(self.textView.text.length - 1, 1)];
    }
}

- (void)copyLogs {
    [UIPasteboard generalPasteboard].string = self.textView.text ?: @"";
}

- (void)clearLogs {
    CALogClear();
    self.textView.text = @"(Đã xoá sạch CarAir.log)";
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
