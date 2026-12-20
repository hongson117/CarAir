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
}

%end

%ctor {
    @autoreleasepool {
        CALog(@"CarAirSB loaded into SpringBoard.");
        [CAPrefs shared];
        [CARuntimeDumper registerNotifications];
    }
}
