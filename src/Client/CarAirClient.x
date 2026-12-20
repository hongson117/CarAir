#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import "CALogger.h"
#import "CAPrefs.h"

%ctor {
    @autoreleasepool {
        NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
        if (!bundleID || [bundleID isEqualToString:@"com.apple.springboard"]) {
            return;
        }
        if (![[CAPrefs shared] enabled] || ![[CAPrefs shared] isAppBridged:bundleID]) {
            return;
        }
        CALog(@"CarAirClient active in bridged app: %@", bundleID);
    }
}
