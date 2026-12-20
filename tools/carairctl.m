#import <Foundation/Foundation.h>
#include <notify.h>
#include <roothide.h>
#include <stdio.h>
#include <string.h>

static void print_usage(void) {
    printf("Usage: carairctl <command> [args]\n");
    printf("Commands:\n");
    printf("  dump              Trigger live SpringBoard runtime dump\n");
    printf("  desk-on           Enable & open CarAir Desk Simulator\n");
    printf("  desk-off          Close CarAir Desk Simulator\n");
    printf("  desk-toggle       Toggle CarAir Desk Simulator\n");
    printf("  split-open        Activate Split-Screen mode\n");
    printf("  split-close       Exit Split-Screen mode\n");
    printf("  swap              Swap Left <-> Right split panes\n");
    printf("  ratio <0.3-0.7>   Set split ratio (e.g. 0.5, 0.6, 0.7)\n");
    printf("  screenshot        Capture SpringBoard window screenshot\n");
    printf("  reload            Notify CarAir preferences changed\n");
}

static void update_pref(NSString *key, id val) {
    NSString *path = jbroot(@"/var/mobile/Library/Preferences/com.carair.prefs.plist");
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    if (val) d[key] = val;
    else [d removeObjectForKey:key];
    [d writeToFile:path atomically:YES];
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            print_usage();
            return 1;
        }
        const char *cmd = argv[1];
        if (strcmp(cmd, "dump") == 0) {
            notify_post("com.carair.runtime.dump");
            printf("Posted com.carair.runtime.dump\n");
        } else if (strcmp(cmd, "desk-on") == 0) {
            update_pref(@"deskSimulatorEnabled", @YES);
            notify_post("com.carair.prefs.changed");
            notify_post("com.carair.desk.on");
            printf("Posted com.carair.desk.on\n");
        } else if (strcmp(cmd, "desk-off") == 0) {
            update_pref(@"deskSimulatorEnabled", @NO);
            notify_post("com.carair.prefs.changed");
            notify_post("com.carair.desk.off");
            printf("Posted com.carair.desk.off\n");
        } else if (strcmp(cmd, "desk-toggle") == 0) {
            notify_post("com.carair.desk.toggle");
            printf("Posted com.carair.desk.toggle\n");
        } else if (strcmp(cmd, "split-open") == 0) {
            notify_post("com.carair.split.open");
            printf("Posted com.carair.split.open\n");
        } else if (strcmp(cmd, "split-close") == 0) {
            notify_post("com.carair.split.close");
            printf("Posted com.carair.split.close\n");
        } else if (strcmp(cmd, "swap") == 0) {
            notify_post("com.carair.split.swap");
            printf("Posted com.carair.split.swap\n");
        } else if (strcmp(cmd, "ratio") == 0 && argc >= 3) {
            double r = atof(argv[2]);
            if (r >= 0.25 && r <= 0.75) {
                update_pref(@"splitRatio", @(r));
                notify_post("com.carair.prefs.changed");
                notify_post("com.carair.split.ratio");
                printf("Updated splitRatio=%.2f\n", r);
            } else {
                printf("Invalid ratio (must be between 0.25 and 0.75)\n");
                return 1;
            }
        } else if (strcmp(cmd, "screenshot") == 0) {
            notify_post("com.carair.screenshot");
            printf("Posted com.carair.screenshot\n");
        } else if (strcmp(cmd, "reload") == 0) {
            notify_post("com.carair.prefs.changed");
            printf("Posted com.carair.prefs.changed\n");
        } else {
            print_usage();
            return 1;
        }
        return 0;
    }
}
