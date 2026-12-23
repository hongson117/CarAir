#import "CARootListController.h"
#import "CAAppPickerViewController.h"
#import "CALogViewerViewController.h"
#import <QuartzCore/QuartzCore.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSViewController.h>
#import "CAPrefs.h"
#import "CALogger.h"
#import "CARootPath.h"
#include <notify.h>
#include <dlfcn.h>
#include <spawn.h>
#include <objc/message.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>

extern char **environ;

@interface LSApplicationProxy_CAPrefs : NSObject
+ (instancetype)applicationProxyForIdentifier:(NSString *)identifier;
- (NSString *)localizedName;
@end

@interface CARootListController ()
@property (nonatomic, copy) NSString *pairedCarsSummary;
@end

@implementation CARootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UITableView *tv = [self valueForKey:@"_table"];
    if ([tv isKindOfClass:[UITableView class]]) {
        tv.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    }
    [self setupBrandHeaderView];
    [self refreshPairedVehiclesSummary];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[CAPrefs shared] reload];
    [self reloadSpecifiers];
    [self setupBrandHeaderView];
    [self refreshPairedVehiclesSummary];
}

- (void)setupBrandHeaderView {
    UITableView *tv = [self valueForKey:@"_table"];
    if (![tv isKindOfClass:[UITableView class]]) return;

    CGFloat width = tv.bounds.size.width > 100 ? tv.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 118.0)];
    header.backgroundColor = [UIColor clearColor];

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(16.0, 10.0, width - 32.0, 98.0)];
    card.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    card.backgroundColor = [UIColor colorWithRed:0.07 green:0.11 blue:0.13 alpha:1.0];
    card.layer.cornerRadius = 18.0;
    if (@available(iOS 13.0, *)) {
        card.layer.cornerCurve = kCACornerCurveContinuous;
    }
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithRed:0.18 green:0.82 blue:0.58 alpha:0.32].CGColor;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.22;
    card.layer.shadowRadius = 10.0;
    card.layer.shadowOffset = CGSizeMake(0, 4);

    NSBundle *prefsBundle = [NSBundle bundleForClass:[self class]];
    UIImage *logo = [UIImage imageNamed:@"HeaderIcon" inBundle:prefsBundle compatibleWithTraitCollection:nil];
    if (!logo) {
        NSString *p = CAJBPath(@"/Library/PreferenceBundles/CarAirPrefs.bundle/HeaderIcon@3x.png");
        logo = [UIImage imageWithContentsOfFile:p];
    }

    UIImageView *iconView = [[UIImageView alloc] initWithFrame:CGRectMake(16.0, 15.0, 68.0, 68.0)];
    iconView.image = logo;
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    iconView.layer.cornerRadius = 16.0;
    iconView.clipsToBounds = YES;
    [card addSubview:iconView];

    UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(98.0, 16.0, card.bounds.size.width - 112.0, 26.0)];
    titleLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    titleLbl.text = @"CarAir";
    titleLbl.textColor = [UIColor whiteColor];
    titleLbl.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightHeavy];
    [card addSubview:titleLbl];

    UILabel *badgeLbl = [[UILabel alloc] initWithFrame:CGRectMake(172.0, 19.0, 142.0, 20.0)];
    badgeLbl.text = @"v2.4.5 • Battery Saver";
    badgeLbl.textColor = [UIColor colorWithRed:0.35 green:0.98 blue:0.72 alpha:1.0];
    badgeLbl.backgroundColor = [UIColor colorWithRed:0.10 green:0.45 blue:0.32 alpha:0.45];
    badgeLbl.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    badgeLbl.textAlignment = NSTextAlignmentCenter;
    badgeLbl.layer.cornerRadius = 10.0;
    badgeLbl.clipsToBounds = YES;
    [card addSubview:badgeLbl];

    UILabel *subLbl = [[UILabel alloc] initWithFrame:CGRectMake(98.0, 44.0, card.bounds.size.width - 112.0, 38.0)];
    subLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    subLbl.numberOfLines = 2;
    NSString *leftName = [self friendlyAppNameForBundleID:[CAPrefs shared].leftBundleID];
    NSString *rightName = [self friendlyAppNameForBundleID:[CAPrefs shared].rightBundleID];
    NSString *cinemaName = [self friendlyAppNameForBundleID:[CAPrefs shared].preferredCinemaBundleID];
    subLbl.text = [NSString stringWithFormat:@"Chia đôi (%@ + %@) • Full Phim 1 Màn (%@)\nThanh điều khiển xem phim, Bản đồ & Bong bóng đồng bộ",
                   leftName, rightName, cinemaName];
    subLbl.textColor = [UIColor colorWithWhite:0.82 alpha:1.0];
    subLbl.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    [card addSubview:subLbl];

    [header addSubview:card];
    tv.tableHeaderView = header;
}

- (NSString *)friendlyAppNameForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return @"App";
    Class proxyCls = NSClassFromString(@"LSApplicationProxy");
    if (proxyCls && [proxyCls respondsToSelector:@selector(applicationProxyForIdentifier:)]) {
        id proxy = [proxyCls applicationProxyForIdentifier:bundleID];
        if (proxy && [proxy respondsToSelector:@selector(localizedName)]) {
            NSString *loc = [proxy localizedName];
            if (loc.length > 0) return loc;
        }
    }
    if ([bundleID isEqualToString:@"com.waze.iphone"]) return @"Waze";
    if ([bundleID isEqualToString:@"com.google.ios.youtube"]) return @"YouTube";
    if ([bundleID isEqualToString:@"com.google.Maps"]) return @"Google Maps";
    return [[bundleID componentsSeparatedByString:@"."] lastObject] ?: bundleID;
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfFile:[CAPrefs prefsPath]] ?: @{};
    NSString *key = [specifier propertyForKey:@"key"];
    if (key && dict[key] != nil) {
        return dict[key];
    }
    return [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key) {
        [[CAPrefs shared] updateValue:value forKey:key];
        if ([key isEqualToString:@"splitRatio"]) {
            notify_post("com.carair.split.ratio");
            [self reloadSpecifiers];
        }
    }
}

- (id)readPreferredMapSegment:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    NSString *mapBid = [CAPrefs shared].preferredMapBundleID ?: @"com.waze.iphone";
    if ([mapBid isEqualToString:@"com.waze.iphone"] ||
        [mapBid isEqualToString:@"com.google.Maps"] ||
        [mapBid isEqualToString:@"com.apple.Maps"]) {
        return mapBid;
    }
    return @"custom";
}

- (void)setPreferredMapSegment:(id)value specifier:(__unused PSSpecifier *)specifier {
    if (![value isKindOfClass:[NSString class]]) return;
    NSString *mapBid = (NSString *)value;
    if ([mapBid isEqualToString:@"custom"]) {
        [self openRightAppPicker];
        return;
    }
    [[CAPrefs shared] selectPreferredMapBundleID:mapBid];
    [self reloadSpecifiers];
    [self setupBrandHeaderView];
}

- (NSString *)readSplitPercentString:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    int pct = (int)lround([CAPrefs shared].splitRatio * 100.0);
    return [NSString stringWithFormat:@"%d", pct];
}

- (void)setSplitPercentString:(id)value specifier:(__unused PSSpecifier *)specifier {
    [self.view endEditing:YES];
    NSString *raw = [value isKindOfClass:[NSString class]] ? value : [NSString stringWithFormat:@"%@", value ?: @""];
    NSCharacterSet *nonDigits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789."] invertedSet];
    NSString *cleaned = [[raw componentsSeparatedByCharactersInSet:nonDigits] componentsJoinedByString:@""];
    if (!cleaned.length) return;

    double pct = [cleaned doubleValue];
    if (pct <= 1.0 && pct >= 0.25) {
        pct *= 100.0; // Support both "55" and "0.55"
    }
    if (pct < 25.0) pct = 25.0;
    if (pct > 75.0) pct = 75.0;

    double ratio = pct / 100.0;
    [[CAPrefs shared] updateValue:@(ratio) forKey:@"splitRatio"];
    notify_post("com.carair.split.ratio");
    [self reloadSpecifiers];
}

- (void)swapDefaultLeftRightApps {
    [[CAPrefs shared] reload];
    NSString *oldLeft = [CAPrefs shared].leftBundleID ?: @"com.google.ios.youtube";
    NSString *oldRight = [CAPrefs shared].rightBundleID ?: @"com.waze.iphone";
    [[CAPrefs shared] updateValue:oldRight forKey:@"leftBundleID"];
    [[CAPrefs shared] updateValue:oldLeft forKey:@"rightBundleID"];
    notify_post("com.carair.split.swap");
    [self reloadSpecifiers];
    [self setupBrandHeaderView];
}

- (NSString *)bridgedAppsCountString:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    return [NSString stringWithFormat:@"%lu app", (unsigned long)[CAPrefs shared].bridgedBundleIDs.count];
}

- (void)refreshPairedVehiclesSummary {
    dlopen("/System/Library/PrivateFrameworks/CarKit.framework/CarKit", RTLD_NOW);
    Class mgrCls = NSClassFromString(@"CRPairedVehicleManager");
    SEL fetchSel = NSSelectorFromString(@"fetchAllVehiclesWithCompletion:");
    if (!mgrCls || ![mgrCls instancesRespondToSelector:fetchSel]) return;

    id mgr = [[mgrCls alloc] init];
    __weak typeof(self) weakSelf = self;
    void (^completion)(id, NSError *) = ^(id vehicles, __unused NSError *err) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        if ([vehicles conformsToProtocol:@protocol(NSFastEnumeration)]) {
            for (id v in vehicles) {
                NSString *n = nil;
                if ([v respondsToSelector:@selector(displayName)]) {
                    n = [v performSelector:@selector(displayName)];
                }
                if (![n isKindOfClass:[NSString class]] || !n.length) {
                    SEL locSel = NSSelectorFromString(@"localizedDisplayName");
                    if ([v respondsToSelector:locSel]) {
                        n = ((id (*)(id, SEL))objc_msgSend)(v, locSel);
                    }
                }
                if ([n isKindOfClass:[NSString class]] && n.length > 0) {
                    [names addObject:n];
                }
            }
        }
        NSString *summary = names.count > 0 ? [names componentsJoinedByString:@", "] : @"Ghép xe mới";
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (![summary isEqualToString:(strongSelf.pairedCarsSummary ?: @"")]) {
                strongSelf.pairedCarsSummary = summary;
                [strongSelf reloadSpecifiers];
            }
        });
    };
    ((void (*)(id, SEL, id))objc_msgSend)(mgr, fetchSel, completion);
}

- (NSString *)pairedCarSummaryString:(__unused PSSpecifier *)specifier {
    return self.pairedCarsSummary.length ? self.pairedCarsSummary : @"Mở";
}

- (void)showCarPlaySettings:(PSSpecifier *)specifier {
    dlopen("/System/Library/PrivateFrameworks/CarKit.framework/CarKit", RTLD_NOW);
    dlopen("/System/Library/PreferenceBundles/CarKitSettings.bundle/CarKitSettings", RTLD_NOW);
    NSBundle *ckBundle = [NSBundle bundleWithPath:@"/System/Library/PreferenceBundles/CarKitSettings.bundle"];
    if (ckBundle && !ckBundle.isLoaded) {
        [ckBundle load];
    }

    Class crSettingsCls = NSClassFromString(@"CRSettingsController");
    if (crSettingsCls) {
        PSViewController *vc = [[crSettingsCls alloc] init];
        if (vc) {
            if ([vc respondsToSelector:@selector(setRootController:)] && [self respondsToSelector:@selector(rootController)]) {
                [vc setRootController:[self rootController]];
            }
            if ([vc respondsToSelector:@selector(setParentController:)]) {
                [vc setParentController:self];
            }
            if (specifier && [vc respondsToSelector:@selector(setSpecifier:)]) {
                [vc setSpecifier:specifier];
            }
            [self pushController:vc animate:YES];
            return;
        }
    }

    NSURL *fallbackURL = [NSURL URLWithString:@"prefs:root=General&path=CARPLAY"];
    if (fallbackURL) {
        [[UIApplication sharedApplication] openURL:fallbackURL options:@{} completionHandler:nil];
    }
}

- (NSString *)leftAppNameString:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    return [self friendlyAppNameForBundleID:[CAPrefs shared].leftBundleID];
}

- (NSString *)rightAppNameString:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    return [self friendlyAppNameForBundleID:[CAPrefs shared].rightBundleID];
}

- (NSString *)cinemaAppNameString:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    return [self friendlyAppNameForBundleID:[CAPrefs shared].preferredCinemaBundleID];
}

- (void)openCinemaAppPicker {
    CAAppPickerViewController *vc = [[CAAppPickerViewController alloc] initWithMode:CAPickerModeSingleCinemaApp];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openBridgedAppsPicker {
    CAAppPickerViewController *vc = [[CAAppPickerViewController alloc] initWithMode:CAPickerModeMultiBridgedApps];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openLeftAppPicker {
    CAAppPickerViewController *vc = [[CAAppPickerViewController alloc] initWithMode:CAPickerModeSingleLeftApp];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openRightAppPicker {
    CAAppPickerViewController *vc = [[CAAppPickerViewController alloc] initWithMode:CAPickerModeSingleRightApp];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openLogViewer {
    CALogViewerViewController *vc = [[CALogViewerViewController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)toggleDeskSimulator {
    notify_post("com.carair.desk.toggle");
}

- (void)testWirelessCarPlayViewport {
    notify_post("com.carair.wireless.sim.on");
}

- (void)killBackgroundMapAppsNow {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd >= 0) {
        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(49721);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        NSData *data = [@"KILL_MAPS" dataUsingEncoding:NSUTF8StringEncoding];
        sendto(fd, data.bytes, data.length, 0, (struct sockaddr *)&addr, sizeof(addr));
        close(fd);
    }
}

- (void)testWazeBubbleDemo {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd >= 0) {
        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_port = htons(49721);
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        NSString *pkt = @"WAZE|spd=58|lim=60|nav=1|trn=right|dst=150|st=Vo Van Kiet|alr=Camera toc do|alrD=220|src=demo";
        NSData *data = [pkt dataUsingEncoding:NSUTF8StringEncoding];
        sendto(fd, data.bytes, data.length, 0, (struct sockaddr *)&addr, sizeof(addr));
        close(fd);
    }
    notify_post("com.carair.desk.on");
}

- (void)respringDevice {
    pid_t pid = 0;
    const char *sbreloadPath = CAJBCPath("/usr/bin/sbreload");
    if (access(sbreloadPath, X_OK) != 0) {
        sbreloadPath = CAJBCPath("/usr/bin/killall");
        const char *argvKill[] = { sbreloadPath, "-9", "SpringBoard", NULL };
        posix_spawn(&pid, sbreloadPath, NULL, NULL, (char * const *)argvKill, environ);
        return;
    }
    const char *argv[] = { sbreloadPath, NULL };
    posix_spawn(&pid, sbreloadPath, NULL, NULL, (char * const *)argv, environ);
}

@end
