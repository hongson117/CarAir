#import <UIKit/UIKit.h>
#import "CALogger.h"
#import "CAPrefs.h"
#import "CARuntimeDumper.h"

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    CALog(@"SpringBoard finished launching. CarAir v0.1.0 initialized (enabled=%d, deskSim=%d, left=%@, right=%@).",
          [CAPrefs shared].enabled,
          [CAPrefs shared].deskSimulatorEnabled,
          [CAPrefs shared].leftBundleID,
          [CAPrefs shared].rightBundleID);
    [CARuntimeDumper registerNotifications];
    if (![[NSFileManager defaultManager] fileExistsAtPath:CADumpFilePath()]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CALog(@"Auto-performing initial runtime dump on boot...");
            [CARuntimeDumper performFullDump];
        });
    }
}

%end

%ctor {
    @autoreleasepool {
        CALog(@"CarAirSB loaded into SpringBoard.");
        [CAPrefs shared];
        [CARuntimeDumper registerNotifications];
    }
}
