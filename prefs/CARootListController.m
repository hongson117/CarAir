#import "CARootListController.h"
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

- (void)toggleDeskSimulator {
    BOOL next = ![CAPrefs shared].deskSimulatorEnabled;
    [[CAPrefs shared] updateValue:@(next) forKey:@"deskSimulatorEnabled"];
    notify_post("com.carair.desk.toggle");
}

- (void)respringDevice {
    pid_t pid = 0;
    const char *sbreloadPath = jbroot("/usr/bin/sbreload");
    const char *argv[] = { sbreloadPath, NULL };
    posix_spawn(&pid, sbreloadPath, NULL, NULL, (char * const *)argv, environ);
}

@end
