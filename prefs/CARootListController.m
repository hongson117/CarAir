#import "CARootListController.h"
#import "CAAppPickerViewController.h"
#import "CALogViewerViewController.h"
#import <Preferences/PSSpecifier.h>
#import "CAPrefs.h"
#import "CALogger.h"
#include <roothide.h>
#include <notify.h>
#include <spawn.h>

extern char **environ;

@implementation CARootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[CAPrefs shared] reload];
    [self reloadSpecifiers];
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
    }
}

- (NSString *)bridgedAppsCountString:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    return [NSString stringWithFormat:@"%lu app", (unsigned long)[CAPrefs shared].bridgedBundleIDs.count];
}

- (NSString *)leftAppNameString:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    return [[CAPrefs shared].leftBundleID componentsSeparatedByString:@"."].lastObject ?: @"YouTube";
}

- (NSString *)rightAppNameString:(__unused PSSpecifier *)specifier {
    [[CAPrefs shared] reload];
    return [[CAPrefs shared].rightBundleID componentsSeparatedByString:@"."].lastObject ?: @"Maps";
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

- (void)respringDevice {
    pid_t pid = 0;
    const char *sbreloadPath = jbroot("/usr/bin/sbreload");
    const char *argv[] = { sbreloadPath, NULL };
    posix_spawn(&pid, sbreloadPath, NULL, NULL, (char * const *)argv, environ);
}

@end
