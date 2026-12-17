// Injected into user apps. Lets SpringBoard force the hosted app into landscape (or back) while it is on CarPlay.
#import "common.h"
#import <substrate.h>

static long long gOrientationOverride = -1;

static UIInterfaceOrientationMask maskForOrientation(long long orientation)
{
    if (UIInterfaceOrientationIsLandscape((UIInterfaceOrientation)orientation))
    {
        return UIInterfaceOrientationMaskLandscape;
    }
    return UIInterfaceOrientationMaskPortrait;
}

static UIInterfaceOrientationMask (*orig_supportedForWindow)(id, SEL, id);
static UIInterfaceOrientationMask hook_supportedForWindow(id self, SEL _cmd, id window)
{
    if (gOrientationOverride > 0)
    {
        return maskForOrientation(gOrientationOverride);
    }
    return orig_supportedForWindow(self, _cmd, window);
}

static UIInterfaceOrientationMask (*orig_vcSupported)(id, SEL);
static UIInterfaceOrientationMask hook_vcSupported(id self, SEL _cmd)
{
    if (gOrientationOverride > 0)
    {
        return maskForOrientation(gOrientationOverride);
    }
    return orig_vcSupported(self, _cmd);
}

static BOOL (*orig_shouldAutorotate)(id, SEL);
static BOOL hook_shouldAutorotate(id self, SEL _cmd)
{
    if (gOrientationOverride > 0)
    {
        return YES;
    }
    return orig_shouldAutorotate(self, _cmd);
}

// Safe area: the car screen has no Dynamic Island, so landscape apps shouldn't leave side margins.
static BOOL zeroSafeArea(void)
{
    return gOrientationOverride > 0 && UIInterfaceOrientationIsLandscape((UIInterfaceOrientation)gOrientationOverride);
}

static UIEdgeInsets (*orig_viewSafeArea)(id, SEL);
static UIEdgeInsets hook_viewSafeArea(id self, SEL _cmd)
{
    return zeroSafeArea() ? UIEdgeInsetsZero : orig_viewSafeArea(self, _cmd);
}

static UIEdgeInsets (*orig_windowSceneSafeArea)(id, SEL, BOOL);
static UIEdgeInsets hook_windowSceneSafeArea(id self, SEL _cmd, BOOL includeStatusBar)
{
    return zeroSafeArea() ? UIEdgeInsetsZero : orig_windowSceneSafeArea(self, _cmd, includeStatusBar);
}

static UIEdgeInsets (*orig_windowNormalizedSafeArea)(id, SEL);
static UIEdgeInsets hook_windowNormalizedSafeArea(id self, SEL _cmd)
{
    return zeroSafeArea() ? UIEdgeInsetsZero : orig_windowNormalizedSafeArea(self, _cmd);
}

static void hookSafeArea(void)
{
    MSHookMessageEx([UIView class], @selector(safeAreaInsets), (IMP)hook_viewSafeArea, (IMP *)&orig_viewSafeArea);
    SEL s1 = NSSelectorFromString(@"_sceneSafeAreaInsetsIncludingStatusBar:");
    if (class_getInstanceMethod([UIWindow class], s1))
    {
        MSHookMessageEx([UIWindow class], s1, (IMP)hook_windowSceneSafeArea, (IMP *)&orig_windowSceneSafeArea);
    }
    SEL s2 = NSSelectorFromString(@"_normalizedSafeAreaInsets");
    if (class_getInstanceMethod([UIWindow class], s2))
    {
        MSHookMessageEx([UIWindow class], s2, (IMP)hook_windowNormalizedSafeArea, (IMP *)&orig_windowNormalizedSafeArea);
    }
}

static void refreshSafeArea(void)
{
    for (UIScene *scene in [[UIApplication sharedApplication] connectedScenes])
    {
        if (![scene isKindOfClass:[UIWindowScene class]])
        {
            continue;
        }
        for (UIWindow *window in [(UIWindowScene *)scene windows])
        {
            SEL upd = NSSelectorFromString(@"_updateSafeAreaInsets");
            if ([window respondsToSelector:upd])
            {
                ((void (*)(id, SEL))objc_msgSend)(window, upd);
            }
            [window setNeedsLayout];
            [[window rootViewController].view setNeedsLayout];
        }
    }
}

static void applyOrientation(void)
{

    long long orientation = gOrientationOverride;
    if (orientation <= 0)
    {
        orientation = MAX(1, (long long)[[UIDevice currentDevice] orientation]);
        if (orientation > 4)
        {
            orientation = 1;
        }
    }

    for (UIScene *scene in [[UIApplication sharedApplication] connectedScenes])
    {
        if (![scene isKindOfClass:[UIWindowScene class]])
        {
            continue;
        }
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in [windowScene windows])
        {
            UIViewController *root = [window rootViewController];
            if ([root respondsToSelector:@selector(setNeedsUpdateOfSupportedInterfaceOrientations)])
            {
                [root setNeedsUpdateOfSupportedInterfaceOrientations];
            }
            if (RESPONDS(window, @"_setRotatableViewOrientation:duration:force:"))
            {
                ((void (*)(id, SEL, long long, double, BOOL))objc_msgSend)(window, NSSelectorFromString(@"_setRotatableViewOrientation:duration:force:"), orientation, 0, YES);
            }
        }
        Class geometryClass = NSClassFromString(@"UIWindowSceneGeometryPreferencesIOS");
        if (geometryClass && [windowScene respondsToSelector:@selector(requestGeometryUpdateWithPreferences:errorHandler:)])
        {
            id prefs = ((id (*)(id, SEL, NSUInteger))objc_msgSend)([geometryClass alloc], @selector(initWithInterfaceOrientations:), maskForOrientation(orientation));
            [windowScene requestGeometryUpdateWithPreferences:prefs errorHandler:CPE_HEAP(^(NSError *error) {
                CPELog(@"Geometry update refused: %@", error);
            })];
        }
    }
}

void CPEInitAppHooks(void)
{
    NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
    [DistCenter() addObserverForName:ORIENTATION_NOTIFICATION object:bundleID queue:[NSOperationQueue mainQueue] usingBlock:CPE_HEAP(^(NSNotification *note) {
        static dispatch_once_t hookOnce;
        dispatch_once(&hookOnce, ^{
            // Only hook once this app is actually being shown on CarPlay
            MSHookMessageEx([UIApplication class], @selector(supportedInterfaceOrientationsForWindow:), (IMP)hook_supportedForWindow, (IMP *)&orig_supportedForWindow);
            MSHookMessageEx([UIViewController class], @selector(supportedInterfaceOrientations), (IMP)hook_vcSupported, (IMP *)&orig_vcSupported);
            MSHookMessageEx([UIViewController class], @selector(shouldAutorotate), (IMP)hook_shouldAutorotate, (IMP *)&orig_shouldAutorotate);
            hookSafeArea();

        });
        gOrientationOverride = [[note userInfo][@"orientation"] longLongValue];
        CPELog(@"%@: orientation override -> %lld", bundleID, gOrientationOverride);
        applyOrientation();
        refreshSafeArea();
        // Apps often swap their view controllers right after launch: apply again a little later
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ applyOrientation(); refreshSafeArea(); });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ applyOrientation(); refreshSafeArea(); });
    })];

}
