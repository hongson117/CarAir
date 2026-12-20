#import "CARuntimeDumper.h"
#import "CALogger.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <notify.h>

static void CADumpClassToBuffer(Class cls, NSMutableString *out, NSString *methodFilter) {
    if (!cls) return;
    const char *clsName = class_getName(cls);
    Class superCls = class_getSuperclass(cls);
    [out appendFormat:@"\n@interface %s : %s\n", clsName, superCls ? class_getName(superCls) : "nil"];

    // Ivars
    unsigned int ivarCount = 0;
    Ivar *ivars = class_copyIvarList(cls, &ivarCount);
    if (ivars && ivarCount > 0) {
        [out appendString:@"// Ivars:\n"];
        for (unsigned int i = 0; i < ivarCount; i++) {
            const char *iname = ivar_getName(ivars[i]);
            const char *itype = ivar_getTypeEncoding(ivars[i]);
            NSString *sName = iname ? @(iname) : @"?";
            if (methodFilter && [sName rangeOfString:methodFilter options:NSCaseInsensitiveSearch].location == NSNotFound) {
                continue;
            }
            [out appendFormat:@"  ivar %@ (%s)\n", sName, itype ? itype : "?"];
        }
    }
    if (ivars) free(ivars);

    // Class methods
    Class metaCls = object_getClass((id)cls);
    unsigned int cmCount = 0;
    Method *cMethods = class_copyMethodList(metaCls, &cmCount);
    if (cMethods) {
        for (unsigned int i = 0; i < cmCount; i++) {
            NSString *selStr = NSStringFromSelector(method_getName(cMethods[i]));
            if (methodFilter && [selStr rangeOfString:methodFilter options:NSCaseInsensitiveSearch].location == NSNotFound) {
                continue;
            }
            const char *enc = method_getTypeEncoding(cMethods[i]);
            [out appendFormat:@"  + %@  [%s]\n", selStr, enc ? enc : ""];
        }
        free(cMethods);
    }

    // Instance methods
    unsigned int imCount = 0;
    Method *iMethods = class_copyMethodList(cls, &imCount);
    if (iMethods) {
        for (unsigned int i = 0; i < imCount; i++) {
            NSString *selStr = NSStringFromSelector(method_getName(iMethods[i]));
            if (methodFilter && [selStr rangeOfString:methodFilter options:NSCaseInsensitiveSearch].location == NSNotFound) {
                continue;
            }
            const char *enc = method_getTypeEncoding(iMethods[i]);
            [out appendFormat:@"  - %@  [%s]\n", selStr, enc ? enc : ""];
        }
        free(iMethods);
    }
    [out appendString:@"@end\n"];
}

@implementation CARuntimeDumper

+ (void)registerNotifications {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        int token = 0;
        notify_register_dispatch("com.carair.runtime.dump", &token, dispatch_get_main_queue(), ^(__unused int t) {
            CALog(@"Received com.carair.runtime.dump notification, starting live dump...");
            [self performFullDump];
        });
    });
}

+ (void)performFullDump {
    @autoreleasepool {
        NSMutableString *out = [NSMutableString stringWithCapacity:512 * 1024];
        [out appendFormat:@"=== CarAir Live Runtime Dump (iOS %@) ===\n", [[UIDevice currentDevice] systemVersion]];

        NSArray<NSString *> *fws = @[
            @"/System/Library/PrivateFrameworks/DashBoard.framework/DashBoard",
            @"/System/Library/PrivateFrameworks/CarPlayServices.framework/CarPlayServices",
            @"/System/Library/PrivateFrameworks/CarPlaySupport.framework/CarPlaySupport",
            @"/System/Library/PrivateFrameworks/CarPlayUI.framework/CarPlayUI",
            @"/System/Library/PrivateFrameworks/CarKit.framework/CarKit",
            @"/System/Library/Frameworks/CarPlay.framework/CarPlay",
            @"/System/Library/PrivateFrameworks/FrontBoard.framework/FrontBoard",
            @"/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices",
            @"/System/Library/PrivateFrameworks/RunningBoardServices.framework/RunningBoardServices"
        ];
        [out appendString:@"\n=== 1. DLOPEN CHECK ===\n"];
        for (NSString *fw in fws) {
            void *h = dlopen(fw.UTF8String, RTLD_LAZY);
            [out appendFormat:@"%@ -> %p (err=%s)\n", fw, h, h ? "none" : (dlerror() ?: "unknown")];
        }

        // Live singletons inspection
        [out appendString:@"\n=== 2. LIVE SINGLETONS & ACTIVE SCENES ===\n"];
        id sbApp = [UIApplication sharedApplication];
        [out appendFormat:@"UIApplication.sharedApplication class: %@\n", NSStringFromClass([sbApp class])];

        Class fbSceneMgrCls = NSClassFromString(@"FBSceneManager");
        if (fbSceneMgrCls && [fbSceneMgrCls respondsToSelector:@selector(sharedInstance)]) {
            id sceneMgr = ((id (*)(id, SEL))objc_msgSend)(fbSceneMgrCls, @selector(sharedInstance));
            [out appendFormat:@"FBSceneManager.sharedInstance: %@\n", sceneMgr];

            SEL allScenesSel = NSSelectorFromString(@"allScenes");
            if ([sceneMgr respondsToSelector:allScenesSel]) {
                id scenes = ((id (*)(id, SEL))objc_msgSend)(sceneMgr, allScenesSel);
                [out appendFormat:@"FBSceneManager allScenes (%@): count=%lu\n",
                    NSStringFromClass([scenes class]),
                    (unsigned long)([scenes respondsToSelector:@selector(count)] ? [scenes count] : 0)];
                int idx = 0;
                for (id sc in scenes) {
                    if (idx++ < 8) {
                        [out appendFormat:@"  Scene[%d]: %@\n", idx, sc];
                        for (NSString *getter in @[@"identifier", @"definition", @"settings", @"clientProcess", @"specification", @"uiPresentationManager", @"workspaceIdentifier"]) {
                            SEL gSel = NSSelectorFromString(getter);
                            if ([sc respondsToSelector:gSel]) {
                                @try {
                                    id val = ((id (*)(id, SEL))objc_msgSend)(sc, gSel);
                                    [out appendFormat:@"    .%@ (%@) = %@\n", getter, NSStringFromClass([val class]), val];
                                } @catch (NSException *e) {
                                    [out appendFormat:@"    .%@ threw %@\n", getter, e];
                                }
                            }
                        }
                    }
                }
            }
        }

        Class fbDispMgrCls = NSClassFromString(@"FBDisplayManager");
        if (fbDispMgrCls && [fbDispMgrCls respondsToSelector:@selector(sharedInstance)]) {
            id dispMgr = ((id (*)(id, SEL))objc_msgSend)(fbDispMgrCls, @selector(sharedInstance));
            [out appendFormat:@"FBDisplayManager.sharedInstance: %@\n", dispMgr];
            for (NSString *getter in @[@"mainConfiguration", @"mainIdentity", @"displays"]) {
                SEL gSel = NSSelectorFromString(getter);
                if ([dispMgr respondsToSelector:gSel]) {
                    @try {
                        id val = ((id (*)(id, SEL))objc_msgSend)(dispMgr, gSel);
                        [out appendFormat:@"  .%@ = %@\n", getter, val];
                    } @catch (__unused NSException *e) {}
                }
            }
        }

        Class sbAppCtrlCls = NSClassFromString(@"SBApplicationController");
        if (sbAppCtrlCls && [sbAppCtrlCls respondsToSelector:@selector(sharedInstance)]) {
            id appCtrl = ((id (*)(id, SEL))objc_msgSend)(sbAppCtrlCls, @selector(sharedInstance));
            SEL appByIdSel = NSSelectorFromString(@"applicationWithBundleIdentifier:");
            if ([appCtrl respondsToSelector:appByIdSel]) {
                for (NSString *bid in @[@"com.google.ios.youtube", @"com.google.Maps"]) {
                    id appObj = ((id (*)(id, SEL, id))objc_msgSend)(appCtrl, appByIdSel, bid);
                    [out appendFormat:@"SBApplication(%@) = %@ (class=%@)\n", bid, appObj, NSStringFromClass([appObj class])];
                }
            }
        }

        // Targeted exact classes first
        [out appendString:@"\n=== 3. CORE SCENE & SPRINGBOARD CLASSES ===\n"];
        NSArray<NSString *> *exactClasses = @[
            @"FBSceneManager",
            @"FBSceneWorkspace",
            @"FBScene",
            @"FBSMutableSceneDefinition",
            @"FBSSceneDefinition",
            @"FBSMutableSceneParameters",
            @"FBSSceneParameters",
            @"FBSSceneIdentity",
            @"FBSSceneClientIdentity",
            @"RBSProcessIdentity",
            @"RBSAssertion",
            @"RBSTarget",
            @"RBSDomainAttribute",
            @"FBDisplayManager",
            @"FBSDisplayConfiguration",
            @"FBSDisplayIdentity",
            @"FBSMutableSceneSettings",
            @"UIMutableApplicationSceneSettings",
            @"UIApplicationSceneSettings",
            @"UIApplicationSceneSpecification",
            @"UIApplicationCarPlaySceneSpecification",
            @"CPTemplateApplicationSceneSpecification",
            @"FBSystemService",
            @"FBApplicationUpdateScenesTransaction",
            @"FBUpdateSceneTransaction",
            @"FBApplicationProcessLaunchTransaction",
            @"FBProcessManager",
            @"FBApplicationProcess",
            @"UIScenePresentationManager",
            @"_UIScenePresenter",
            @"_UISceneLayerHostContainerView",
            @"UIMutableScenePresentationContext",
            @"UIScenePresentationContext",
            @"SBApplicationController",
            @"SBApplication",
            @"SBApplicationInfo",
            @"SBSceneManagerCoordinator",
            @"SBMainDisplaySceneManager",
            @"SBDeviceApplicationSceneHandle",
            @"SBApplicationSceneEntity",
            @"SBWorkspace",
            @"SBMainWorkspace",
            @"SBLockScreenManager",
            @"SBBacklightController",
            @"CARSessionStatus",
            @"CARSession",
            @"CARScreenInfo",
            @"CRCarPlayAppPolicyEvaluator",
            @"CRCarPlayAppPolicy",
            @"CRCarPlayAppDeclaration",
            @"CRCarPlayAppBlacklist",
            @"CRSAppHistoryController",
            @"CRSIconLayoutController",
            @"CRSIconLayoutService",
            @"CRSIconLayoutState",
            @"CRSIconLayoutPage",
            @"LSApplicationWorkspace",
            @"LSApplicationProxy"
        ];
        for (NSString *cname in exactClasses) {
            Class c = NSClassFromString(cname);
            if (c) {
                CADumpClassToBuffer(c, out, nil);
            } else {
                [out appendFormat:@"\n// Class NOT FOUND: %@\n", cname];
            }
        }

        // SpringBoard filtered methods (car / dash / scene / lock / display)
        [out appendString:@"\n=== 4. SPRINGBOARD FILTERED METHODS/IVARS ===\n"];
        for (NSString *kw in @[@"car", @"dash", @"scene", @"display", @"lock"]) {
            [out appendFormat:@"\n--- SpringBoard filter: %@ ---\n", kw];
            CADumpClassToBuffer([sbApp class], out, kw);
        }

        // Enumerate all DB* (DashBoard) and CarPlay-related classes
        [out appendString:@"\n=== 5. ALL DASHBOARD (DB*) & CARPLAY CLASSES ===\n"];
        unsigned int allCount = 0;
        Class *allClasses = objc_copyClassList(&allCount);
        NSMutableArray<NSString *> *matchedNames = [NSMutableArray array];
        for (unsigned int i = 0; i < allCount; i++) {
            const char *cn = class_getName(allClasses[i]);
            if (!cn) continue;
            if ((cn[0] == 'D' && cn[1] == 'B' && cn[2] >= 'A' && cn[2] <= 'Z') ||
                strstr(cn, "CarPlay") != NULL ||
                (cn[0] == 'C' && cn[1] == 'R' && cn[2] >= 'A' && cn[2] <= 'Z')) {
                [matchedNames addObject:@(cn)];
            }
        }
        if (allClasses) free(allClasses);
        [matchedNames sortUsingSelector:@selector(compare:)];
        [out appendFormat:@"Matched %lu DashBoard/CarPlay classes.\n", (unsigned long)matchedNames.count];

        // List all matched class names first
        for (NSString *cn in matchedNames) {
            Class c = NSClassFromString(cn);
            Class sc = c ? class_getSuperclass(c) : nil;
            [out appendFormat:@"  class %@ : %s\n", cn, sc ? class_getName(sc) : "nil"];
        }

        // Dump full methods/ivars of the key DB* classes
        NSArray<NSString *> *keyDBPatterns = @[
            @"Dashboard", @"RootView", @"Workspace", @"StatusBar", @"Dock",
            @"Application", @"Icon", @"Scene", @"Environment", @"Session",
            @"Window", @"Screen", @"Display", @"Home", @"AppHistory", @"Portal",
            @"Policy", @"Declaration", @"Entity", @"Layout"
        ];
        for (NSString *cn in matchedNames) {
            BOOL isKey = NO;
            for (NSString *pat in keyDBPatterns) {
                if ([cn rangeOfString:pat options:NSCaseInsensitiveSearch].location != NSNotFound) {
                    isKey = YES;
                    break;
                }
            }
            if (isKey) {
                CADumpClassToBuffer(NSClassFromString(cn), out, nil);
            }
        }

        NSString *dumpPath = CADumpFilePath();
        NSError *err = nil;
        BOOL ok = [out writeToFile:dumpPath atomically:YES encoding:NSUTF8StringEncoding error:&err];
        CALog(@"Runtime dump finished: path=%@ ok=%d bytes=%lu err=%@",
              dumpPath, ok, (unsigned long)out.length, err);
    }
}

@end
