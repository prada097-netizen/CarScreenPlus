// CarScreenPlus - iOS 15~17 rootless port of CarPlayEnable (carplay-cast) by Ethan Arbuckle.
// Original: https://github.com/EthanArbuckle/carplay-cast (Apache License 2.0)
#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <Block.h>

// Blocks created at runtime get an unsigned isa from this toolchain, and iOS 17 crashes as soon as
// Objective-C messages them. _Block_copy() makes a heap copy whose isa is signed by the system,
// so every block handed to an Objective-C API goes through this macro.
#define CPE_HEAP(...) ((__bridge_transfer id)_Block_copy((__bridge const void *)(__VA_ARGS__)))

#ifdef __cplusplus
#define CPE_EXTERN extern "C"
#else
#define CPE_EXTERN extern
#endif

// ---- Logging (written to a file so the user can copy it from Settings) ----
#define CPE_LOG_DIR @"/var/mobile/Library/Logs/CarScreenPlus"
CPE_EXTERN void CPELog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
CPE_EXTERN void CPEDumpDiagnostics(NSString *processTag);

// ---- Safe hooking helpers ----
// Hooks only if the class + method exist. Logs the result either way. Returns YES if hooked.
CPE_EXTERN BOOL CPEHookInstance(Class cls, NSString *selector, void *replacement, void **original);
CPE_EXTERN BOOL CPEHookClassMethod(Class cls, NSString *selector, void *replacement, void **original);
// Returns the first class that exists out of the candidate names
CPE_EXTERN Class CPEFirstClass(NSArray<NSString *> *names);

// ---- Dynamic message helpers ----
#define getIvar(object, ivar) [object valueForKey:ivar]
#define setIvar(object, ivar, value) [object setValue:value forKey:ivar]
#define RESPONDS(obj, sel) ((obj) != nil && [(id)(obj) respondsToSelector:NSSelectorFromString(sel)])

#define objcInvokeT(a, b, t) ((t (*)(id, SEL))objc_msgSend)(a, NSSelectorFromString(b))
#define objcInvoke(a, b) objcInvokeT(a, b, id)
#define objcInvoke_1(a, b, c) ((id (*)(id, SEL, typeof(c)))objc_msgSend)(a, NSSelectorFromString(b), c)
#define objcInvoke_2(a, b, c, d) ((id (*)(id, SEL, typeof(c), typeof(d)))objc_msgSend)(a, NSSelectorFromString(b), c, d)
#define objcInvoke_3(a, b, c, d, e) ((id (*)(id, SEL, typeof(c), typeof(d), typeof(e)))objc_msgSend)(a, NSSelectorFromString(b), c, d, e)

#define assertGotExpectedObject(obj, type) if (!obj || ![obj isKindOfClass:NSClassFromString(type)]) [NSException raise:@"UnexpectedObjectException" format:@"Expected %@ but got %@", type, obj]

#define DistCenter() ((NSNotificationCenter *)[objc_getClass("NSDistributedNotificationCenter") defaultCenter])

// ---- Notifications / preferences ----
#define LAUNCH_NOTIFICATION @"com.carplayenable17.launch"
#define ORIENTATION_NOTIFICATION @"com.carplayenable17.orientation"
#define PREFERENCES_PLIST_PATH @"/var/mobile/Library/Preferences/com.carplayenable17.preferences.plist"
#define PREFERENCES_CHANGED_NOTIFICATION @"com.carplayenable17.preferences.changed"
#define PREFERENCES_APP_DATA_NOTIFICATION @"com.carplayenable17.prefs.app_data"
#define kPrefsAppDataRequesting @"Requesting"
#define kPrefsAppDataReceiving @"Receiving"
#define kPrefsAppLibraryChanged @"appLibrary"
#define kPrefsDockAlignmentChanged @"dockAlignment"

#define CARPLAY_DOCK_WIDTH 40

// ---- Language: Korean when the iPhone's first preferred language is Korean, otherwise English ----
static inline BOOL CPEIsKorean(void)
{
    static int cached = -1;
    if (cached < 0)
    {
        NSString *lang = [[NSLocale preferredLanguages] firstObject];
        cached = (lang && [lang hasPrefix:@"ko"]) ? 1 : 0;
    }
    return cached == 1;
}
#define CPE_L(ko, en) (CPEIsKorean() ? (ko) : (en))

// ---- Preferences (plain C: this binary must not define any Objective-C classes,
// because iOS 17 requires signed class metadata that the Linux toolchain can't produce) ----
typedef NS_ENUM(NSInteger, CRDockAlignment) { CRDockAlignmentLeft = 0, CRDockAlignmentRight, CRDockAlignmentAuto };
typedef NS_ENUM(NSInteger, CRScaleMode) { CRScaleModeStretch = 0, CRScaleModeFill, CRScaleModeVideo };
CPE_EXTERN void CPEPrefsReload(void);
CPE_EXTERN void CPEPrefsSet(NSString *key, id value);
CPE_EXTERN NSArray *CPEExcludedApps(void);
CPE_EXTERN CRDockAlignment CPEDockAlignment(void);
CPE_EXTERN CRScaleMode CPEScaleMode(void);
CPE_EXTERN BOOL CPEStartFullscreen(void);
CPE_EXTERN BOOL CPETestOnMainScreen(void);

// ---- Hosted CarPlay window (CarplayWindow.m) ----
CPE_EXTERN void CPEWindowLaunch(NSString *bundleID);   // raises on failure
CPE_EXTERN void CPEWindowDismiss(void);
CPE_EXTERN BOOL CPEWindowIsActive(void);
CPE_EXTERN BOOL CPEWindowIsTestMode(void);
CPE_EXTERN id CPEWindowAppViewController(void);

// Runtime class helper
CPE_EXTERN void CPEAddMethod(Class cls, NSString *selector, void *imp, const char *types);

// SpringBoard globals (defined in SpringBoardHooks.m)
CPE_EXTERN NSMutableArray *gLockAssertionIdentifiers;
CPE_EXTERN int CPESetScreenBlanked(int blanked);
CPE_EXTERN id getCarplayCADisplay(void);
