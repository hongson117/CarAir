#import "CAAppPickerViewController.h"
#import "CAPrefs.h"
#include <notify.h>

@interface UIImage (CAPrefsIcon)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier format:(int)format scale:(CGFloat)scale;
@end

@interface LSApplicationProxy : NSObject
@property (nonatomic, readonly) NSString *applicationIdentifier;
@property (nonatomic, readonly) NSString *applicationType;
@property (nonatomic, readonly) NSArray<NSString *> *appTags;
@property (nonatomic, readonly) BOOL isLaunchProhibited;
@property (nonatomic, readonly) BOOL isPlaceholder;
- (NSString *)localizedName;
@end

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
- (NSArray<LSApplicationProxy *> *)allInstalledApplications;
@end

@interface CAPrefsAppItem : NSObject
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *type;
@property (nonatomic, strong) UIImage *icon;
@end

@implementation CAPrefsAppItem
@end

@interface CAAppPickerViewController () <UISearchResultsUpdating>
@property (nonatomic, assign) CAPickerMode pickerMode;
@property (nonatomic, strong) NSArray<CAPrefsAppItem *> *allItems;
@property (nonatomic, strong) NSArray<CAPrefsAppItem *> *filteredItems;
@property (nonatomic, strong) UISearchController *searchController;
@end

@implementation CAAppPickerViewController

- (instancetype)initWithMode:(CAPickerMode)mode {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _pickerMode = mode;
        if (mode == CAPickerModeMultiBridgedApps) {
            self.title = @"Ứng dụng đưa lên CarPlay";
        } else if (mode == CAPickerModeSingleLeftApp) {
            self.title = @"Chọn App Khung Trái";
        } else if (mode == CAPickerModeSingleCinemaApp) {
            self.title = @"Chọn App Full 1 Màn (Phim / Thể Thao)";
        } else {
            self.title = @"Chọn App Khung Phải";
        }
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [[CAPrefs shared] reload];
    [self loadInstalledApps];

    _searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    _searchController.searchResultsUpdater = self;
    _searchController.obscuresBackgroundDuringPresentation = NO;
    _searchController.searchBar.placeholder = @"Tìm tên ứng dụng hoặc Bundle ID...";
    self.navigationItem.searchController = _searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
}

- (void)loadInstalledApps {
    NSMutableArray<CAPrefsAppItem *> *items = [NSMutableArray array];
    NSArray<LSApplicationProxy *> *proxies = [[NSClassFromString(@"LSApplicationWorkspace") defaultWorkspace] allInstalledApplications];
    NSSet<NSString *> *skipPrefixes = [NSSet setWithArray:@[
        @"com.apple.CarPlay", @"com.apple.springboard", @"com.apple.backboardd",
        @"com.apple.CTCarrier", @"com.apple.sidecar", @"com.apple.WebSheet",
        @"com.apple.InCallService", @"com.apple.TrustMe", @"com.apple.Diagnostics"
    ]];

    CGFloat scale = [UIScreen mainScreen].scale;
    for (LSApplicationProxy *p in proxies) {
        NSString *bid = p.applicationIdentifier;
        if (!bid.length) continue;
        if ([p respondsToSelector:@selector(isPlaceholder)] && p.isPlaceholder) continue;
        if ([p respondsToSelector:@selector(isLaunchProhibited)] && p.isLaunchProhibited) continue;
        if ([p respondsToSelector:@selector(appTags)] && [p.appTags containsObject:@"hidden"]) continue;

        BOOL skip = NO;
        for (NSString *pref in skipPrefixes) {
            if ([bid hasPrefix:pref]) { skip = YES; break; }
        }
        if (skip) continue;

        NSString *name = [p respondsToSelector:@selector(localizedName)] ? [p localizedName] : nil;
        if (!name.length) continue;

        UIImage *icon = nil;
        if ([UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
            icon = [UIImage _applicationIconImageForBundleIdentifier:bid format:0 scale:scale];
        }
        if (!icon && [p.applicationType isEqualToString:@"System"]) {
            continue;
        }

        CAPrefsAppItem *item = [[CAPrefsAppItem alloc] init];
        item.bundleID = bid;
        item.name = name;
        item.type = p.applicationType ?: @"User";
        item.icon = icon;
        [items addObject:item];
    }

    // Sort: In Cinema picker mode, prioritize Media/Movie/Sport apps (YouTube, TorrPlayer, Aces, IPTV, SenPlayer, VidHub...) first!
    BOOL isCinemaPicker = (self.pickerMode == CAPickerModeSingleCinemaApp);
    [items sortUsingComparator:^NSComparisonResult(CAPrefsAppItem *a, CAPrefsAppItem *b) {
        if (isCinemaPicker) {
            BOOL aMedia = [CAPrefs isMediaOrCinemaCandidateBundleID:a.bundleID] ||
                          [CAPrefs isMediaOrCinemaCandidateBundleID:a.name];
            BOOL bMedia = [CAPrefs isMediaOrCinemaCandidateBundleID:b.bundleID] ||
                          [CAPrefs isMediaOrCinemaCandidateBundleID:b.name];
            if (aMedia != bMedia) return aMedia ? NSOrderedAscending : NSOrderedDescending;
        }
        BOOL aBridged = [[CAPrefs shared] isAppBridged:a.bundleID];
        BOOL bBridged = [[CAPrefs shared] isAppBridged:b.bundleID];
        if (aBridged != bBridged) return aBridged ? NSOrderedAscending : NSOrderedDescending;

        BOOL aUser = [a.type isEqualToString:@"User"] || ![a.bundleID hasPrefix:@"com.apple."];
        BOOL bUser = [b.type isEqualToString:@"User"] || ![b.bundleID hasPrefix:@"com.apple."];
        if (aUser != bUser) return aUser ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];

    self.allItems = items;
    self.filteredItems = items;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *q = searchController.searchBar.text;
    if (!q.length) {
        self.filteredItems = self.allItems;
    } else {
        NSPredicate *pred = [NSPredicate predicateWithBlock:^BOOL(CAPrefsAppItem *item, __unused NSDictionary *bindings) {
            return ([item.name rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound ||
                    [item.bundleID rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound);
        }];
        self.filteredItems = [self.allItems filteredArrayUsingPredicate:pred];
    }
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(__unused UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(__unused UITableView *)tableView numberOfRowsInSection:(__unused NSInteger)section {
    return (NSInteger)self.filteredItems.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"CAAppCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
    }

    CAPrefsAppItem *item = self.filteredItems[(NSUInteger)indexPath.row];
    cell.textLabel.text = item.name;
    cell.detailTextLabel.text = item.bundleID;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.imageView.image = item.icon;
    cell.imageView.layer.cornerRadius = 7.0;
    cell.imageView.clipsToBounds = YES;

    if (self.pickerMode == CAPickerModeMultiBridgedApps) {
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [[CAPrefs shared] isAppBridged:item.bundleID];
        sw.tag = indexPath.row;
        [sw addTarget:self action:@selector(handleAppSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        cell.accessoryView = nil;
        NSString *selectedID = nil;
        if (self.pickerMode == CAPickerModeSingleLeftApp) {
            selectedID = [CAPrefs shared].leftBundleID;
        } else if (self.pickerMode == CAPickerModeSingleCinemaApp) {
            selectedID = [CAPrefs shared].preferredCinemaBundleID;
        } else {
            selectedID = [CAPrefs shared].rightBundleID;
        }
        cell.accessoryType = [item.bundleID isEqualToString:selectedID]
            ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    return cell;
}

- (void)handleAppSwitchChanged:(UISwitch *)sender {
    NSInteger idx = sender.tag;
    if (idx < 0 || (NSUInteger)idx >= self.filteredItems.count) return;
    CAPrefsAppItem *item = self.filteredItems[(NSUInteger)idx];
    [[CAPrefs shared] setApp:item.bundleID bridged:sender.isOn];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.pickerMode == CAPickerModeMultiBridgedApps) return;

    CAPrefsAppItem *item = self.filteredItems[(NSUInteger)indexPath.row];
    [[CAPrefs shared] setApp:item.bundleID bridged:YES];
    if (self.pickerMode == CAPickerModeSingleLeftApp) {
        [[CAPrefs shared] updateValue:item.bundleID forKey:@"leftBundleID"];
    } else if (self.pickerMode == CAPickerModeSingleCinemaApp) {
        [[CAPrefs shared] selectPreferredCinemaBundleID:item.bundleID];
    } else {
        [[CAPrefs shared] updateValue:item.bundleID forKey:@"rightBundleID"];
    }
    [tableView reloadData];
    [self.navigationController popViewControllerAnimated:YES];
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

@implementation CABridgedAppsPickerController
- (instancetype)init { return [super initWithMode:CAPickerModeMultiBridgedApps]; }
@end

@implementation CALeftAppPickerController
- (instancetype)init { return [super initWithMode:CAPickerModeSingleLeftApp]; }
@end

@implementation CARightAppPickerController
- (instancetype)init { return [super initWithMode:CAPickerModeSingleRightApp]; }
@end

@implementation CACinemaAppPickerController
- (instancetype)init { return [super initWithMode:CAPickerModeSingleCinemaApp]; }
@end
