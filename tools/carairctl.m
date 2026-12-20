#import <Foundation/Foundation.h>
#import "CARootPath.h"
#include <notify.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>

static void print_usage(void) {
    printf("Usage: carairctl <command> [args]\n");
    printf("Commands:\n");
    printf("  dump                                         Trigger live SpringBoard runtime dump\n");
    printf("  desk-on                                      Enable & open CarAir Desk Simulator\n");
    printf("  desk-off                                     Close CarAir Desk Simulator\n");
    printf("  desk-toggle                                  Toggle CarAir Desk Simulator\n");
    printf("  wireless-sim <on|off>                        Simulate 1280x720@2x (640x360pt) Wireless CarPlay screen\n");
    printf("  split-open                                   Activate Split-Screen mode\n");
    printf("  split-close                                  Exit Split-Screen mode\n");
    printf("  swap                                         Swap Left <-> Right split panes\n");
    printf("  ratio <0.3-0.7>                              Set split ratio (e.g. 0.5, 0.6, 0.7)\n");
    printf("  bubble-style <0|1>                           Set Waze Bubble style (0=Horizontal, 1=Vertical Dock)\n");
    printf("  waze-demo <spd> <lim> [trn] [dst] [st] [alr] Push live Waze telemetry packet to Floating Bubble\n");
    printf("  screenshot                                   Capture SpringBoard window screenshot\n");
    printf("  reload                                       Notify CarAir preferences changed\n");
}

static void update_pref(NSString *key, id val) {
    NSString *path = CAJBPath(@"/var/mobile/Library/Preferences/com.carair.prefs.plist");
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithContentsOfFile:path] ?: [NSMutableDictionary dictionary];
    if (val) d[key] = val;
    else [d removeObjectForKey:key];
    [d writeToFile:path atomically:YES];
}

static void send_udp(NSString *msg) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(49721);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    NSData *d = [msg dataUsingEncoding:NSUTF8StringEncoding];
    sendto(fd, d.bytes, d.length, 0, (const struct sockaddr *)&addr, sizeof(addr));
    close(fd);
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
        } else if (strcmp(cmd, "wireless-sim") == 0) {
            BOOL on = (argc < 3) || (strcmp(argv[2], "off") != 0 && strcmp(argv[2], "0") != 0);
            notify_post(on ? "com.carair.wireless.sim.on" : "com.carair.wireless.sim.off");
            printf("Posted com.carair.wireless.sim.%s\n", on ? "on" : "off");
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
        } else if (strcmp(cmd, "bubble-style") == 0 && argc >= 3) {
            int st = atoi(argv[2]) ? 1 : 0;
            update_pref(@"wazeBubbleStyle", @(st));
            update_pref(@"wazeBubbleNormX", @(-1.0));
            update_pref(@"wazeBubbleNormY", @(-1.0));
            notify_post("com.carair.prefs.changed");
            notify_post("com.carair.bubble.style");
            printf("Updated wazeBubbleStyle=%d\n", st);
        } else if (strcmp(cmd, "waze-demo") == 0 && argc >= 4) {
            int spd = atoi(argv[2]);
            int lim = atoi(argv[3]);
            NSString *trn = (argc >= 5) ? [NSString stringWithUTF8String:argv[4]] : @"right";
            int dst = (argc >= 6) ? atoi(argv[5]) : 150;
            NSString *st = (argc >= 7) ? [NSString stringWithUTF8String:argv[6]] : @"Vo Van Kiet";
            NSString *alr = (argc >= 8) ? [NSString stringWithUTF8String:argv[7]] : @"";
            NSMutableString *pkt = [NSMutableString stringWithFormat:@"WAZE|spd=%d|lim=%d|nav=%d|trn=%@|dst=%d|st=%@|src=demo",
                                    spd, lim, (dst >= 0 ? 1 : 0), trn, dst, st];
            if (alr.length > 0) {
                [pkt appendFormat:@"|alr=%@|alrD=%d", alr, (dst > 0 ? dst : 200)];
            } else {
                [pkt appendString:@"|alr=|alrD=-1"];
            }
            send_udp(pkt);
            printf("Sent UDP packet: %s\n", pkt.UTF8String);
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
