#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import "CALogger.h"
#import "CAPrefs.h"

static BOOL gIsBridgedClient = NO;
static BOOL gIsNavigationApp = NO;

static BOOL CAIsNavigationBundleID(NSString *bid) {
    if (!bid.length) return NO;
    NSString *low = bid.lowercaseString;
    return ([low isEqualToString:@"com.google.maps"] ||
            [low isEqualToString:@"com.apple.maps"] ||
            [low containsString:@"navitel"] ||
            [low containsString:@"vietmap"] ||
            [low containsString:@"waze"] ||
            [low containsString:@"sygic"] ||
            [low containsString:@"here.mobility"]);
}

static void CAAdjustAudioCategoryAndOptions(NSString * __strong *categoryInOut,
                                            AVAudioSessionCategoryOptions *optsInOut) {
    if (![CAPrefs shared].enabled || ![CAPrefs shared].audioMixEnabled) return;
    if (!categoryInOut || !*categoryInOut || !optsInOut) return;

    NSString *cat = *categoryInOut;
    if ([cat isEqualToString:AVAudioSessionCategorySoloAmbient]) {
        // SoloAmbient rejects MixWithOthers (-50); upgrade cleanly to Ambient
        *categoryInOut = AVAudioSessionCategoryAmbient;
        cat = AVAudioSessionCategoryAmbient;
    }

    if ([cat isEqualToString:AVAudioSessionCategoryPlayback] ||
        [cat isEqualToString:AVAudioSessionCategoryAmbient] ||
        [cat isEqualToString:AVAudioSessionCategoryPlayAndRecord]) {
        *optsInOut |= AVAudioSessionCategoryOptionMixWithOthers;
        if (gIsNavigationApp && [cat isEqualToString:AVAudioSessionCategoryPlayback]) {
            *optsInOut |= AVAudioSessionCategoryOptionDuckOthers;
        }
    }
}

%group BridgedClientHooks

#pragma mark - Orientation Unlock for Arbitrary Split-Screen Aspect Ratios

%hook UIApplication

- (UIInterfaceOrientationMask)supportedInterfaceOrientationsForWindow:(UIWindow *)window {
    UIInterfaceOrientationMask orig = %orig;
    if ([CAPrefs shared].enabled) {
        return (orig | UIInterfaceOrientationMaskAllButUpsideDown);
    }
    return orig;
}

%end

#pragma mark - AVAudioSession Coexistence (YouTube Video + Google Maps Voice Ducking)

%hook AVAudioSession

- (BOOL)setCategory:(AVAudioSessionCategory)category error:(NSError **)outError {
    if ([CAPrefs shared].enabled && [CAPrefs shared].audioMixEnabled) {
        NSString *adjCat = category;
        AVAudioSessionCategoryOptions opts = 0;
        CAAdjustAudioCategoryAndOptions(&adjCat, &opts);
        if (opts != 0) {
            return [self setCategory:adjCat withOptions:opts error:outError];
        }
    }
    return %orig;
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
        withOptions:(AVAudioSessionCategoryOptions)options
              error:(NSError **)outError {
    NSString *adjCat = category;
    AVAudioSessionCategoryOptions adjOpts = options;
    CAAdjustAudioCategoryAndOptions(&adjCat, &adjOpts);
    return %orig(adjCat, adjOpts, outError);
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
               mode:(AVAudioSessionMode)mode
            options:(AVAudioSessionCategoryOptions)options
              error:(NSError **)outError {
    NSString *adjCat = category;
    AVAudioSessionCategoryOptions adjOpts = options;
    CAAdjustAudioCategoryAndOptions(&adjCat, &adjOpts);
    return %orig(adjCat, mode, adjOpts, outError);
}

- (BOOL)setCategory:(AVAudioSessionCategory)category
               mode:(AVAudioSessionMode)mode
 routeSharingPolicy:(AVAudioSessionRouteSharingPolicy)policy
            options:(AVAudioSessionCategoryOptions)options
              error:(NSError **)outError {
    NSString *adjCat = category;
    AVAudioSessionCategoryOptions adjOpts = options;
    CAAdjustAudioCategoryAndOptions(&adjCat, &adjOpts);
    return %orig(adjCat, mode, policy, adjOpts, outError);
}

- (BOOL)setActive:(BOOL)active
      withOptions:(AVAudioSessionSetActiveOptions)options
            error:(NSError **)outError {
    if (!active && gIsNavigationApp && [CAPrefs shared].enabled && [CAPrefs shared].audioMixEnabled) {
        // Un-duck background music smoothly once turn-by-turn voice prompt finishes
        options |= AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation;
    }
    return %orig(active, options, outError);
}

%end

%end // group BridgedClientHooks

%ctor {
    @autoreleasepool {
        NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
        if (!bundleID.length ||
            [bundleID isEqualToString:@"com.apple.springboard"] ||
            [bundleID hasPrefix:@"com.apple.WebKit"]) {
            return;
        }
        if (![[CAPrefs shared] enabled] || ![[CAPrefs shared] isAppBridged:bundleID]) {
            return;
        }
        gIsBridgedClient = YES;
        gIsNavigationApp = CAIsNavigationBundleID(bundleID);
        CALog(@"CarAirClient activated in %@ (isNavigationApp=%d)", bundleID, gIsNavigationApp);
        %init(BridgedClientHooks);
    }
}
