// Injected into SpringBoard. SpringBoard hosts the real app and draws it on the CarPlay display.
#import "common.h"
#import <substrate.h>

NSMutableArray *gLockAssertionIdentifiers = nil;

static int (*orig_BKSDisplayServicesSetScreenBlanked)(int) = NULL;

int CPESetScreenBlanked(int blanked)
{
    if (orig_BKSDisplayServicesSetScreenBlanked)
    {
        return orig_BKSDisplayServicesSetScreenBlanked(blanked);
    }
    void *fn = dlsym(RTLD_DEFAULT, "BKSDisplayServicesSetScreenBlanked");
    return fn ? ((int (*)(int))fn)(blanked) : 0;
}

static NSString *bundleIDForScene(id scene)
{
    @try
    {
        id client = RESPONDS(scene, @"client") ? objcInvoke(scene, @"client") : nil;
        id process = RESPONDS(client, @"process") ? objcInvoke(client, @"process") : nil;
        if (RESPONDS(process, @"bundleIdentifier"))
        {
            return objcInvoke(process, @"bundleIdentifier");
        }
        id clientProcess = RESPONDS(scene, @"clientProcess") ? objcInvoke(scene, @"clientProcess") : nil;
        if (RESPONDS(clientProcess, @"bundleIdentifier"))
        {
            return objcInvoke(clientProcess, @"bundleIdentifier");
        }
    }
    @catch (NSException *e) {}
    return nil;
}

#pragma mark - Launching

static void launchAppOnCarplay(NSString *identifier)
{
    CPELog(@"Launch request for %@", identifier);
    if (CPEWindowIsActive())
    {
        CPELog(@"Another app is already hosted - close it first (house button)");
        CPEWindowDismiss();
        return;
    }

    CPEPrefsReload();
    if (!CPETestOnMainScreen() && !getCarplayCADisplay())
    {
        CPELog(@"CarPlay is not connected - ignoring launch (turn on test mode to try on the phone screen)");
        return;
    }

    @try
    {
        CPEWindowLaunch(identifier);
    }
    @catch (NSException *exception)
    {
        CPELog(@"LAUNCH FAILED: %@ - %@\n%@", [exception name], [exception reason], [[exception callStackSymbols] componentsJoinedByString:@"\n"]);
        [gLockAssertionIdentifiers removeObject:identifier];
    }
}

static void sendInstalledAppListToPreferences(void)
{
    @try
    {
        id appController = objcInvoke(objc_getClass("SBApplicationController"), @"sharedInstance");
        NSMutableArray *appList = [[NSMutableArray alloc] init];
        for (id app in objcInvoke(appController, @"allInstalledApplications"))
        {
            NSString *identifier = objcInvoke(app, @"bundleIdentifier");
            if (!identifier)
            {
                continue;
            }
            NSString *bundleType = RESPONDS(app, @"bundleType") ? objcInvoke(app, @"bundleType") : nil;
            if (![bundleType isEqualToString:@"User"] && [identifier hasPrefix:@"com.apple."])
            {
                continue;
            }
            NSData *iconData = [NSData data];
            @try
            {
                UIImage *icon = ((id (*)(id, SEL, id, int, CGFloat))objc_msgSend)([UIImage class], NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:"), identifier, 0, [UIScreen mainScreen].scale);
                if (icon)
                {
                    iconData = UIImagePNGRepresentation(icon) ?: [NSData data];
                }
            }
            @catch (NSException *e) {}

            NSString *name = RESPONDS(app, @"displayName") ? objcInvoke(app, @"displayName") : identifier;
            [appList addObject:@{@"name": name ?: identifier, @"bundleID": identifier, @"iconImage": iconData}];
        }
        [DistCenter() postNotification:[NSNotification notificationWithName:PREFERENCES_APP_DATA_NOTIFICATION object:kPrefsAppDataReceiving userInfo:@{@"appList": appList}]];
        CPELog(@"Sent %lu apps to Settings", (unsigned long)[appList count]);
    }
    @catch (NSException *e)
    {
        CPELog(@"sendInstalledAppList failed: %@", e);
    }
}

#pragma mark - Keep the hosted app alive when the phone locks / other apps open

static BOOL (*orig_shouldBeBackgroundUnderLock)(id, SEL, id, id);
static BOOL hook_shouldBeBackgroundUnderLock(id self, SEL _cmd, id scene, id settings)
{
    BOOL shouldBackground = orig_shouldBeBackgroundUnderLock(self, _cmd, scene, settings);
    if (shouldBackground)
    {
        NSString *bundleID = bundleIDForScene(scene);
        if (bundleID && [gLockAssertionIdentifiers containsObject:bundleID])
        {
            return NO;
        }
    }
    return shouldBackground;
}

static BOOL settingsAreBackground(id settings)
{
    if (RESPONDS(settings, @"isForeground"))
    {
        return objcInvokeT(settings, @"isForeground", BOOL) == NO;
    }
    return NO;
}

static void (*orig_updateSettings3)(id, SEL, id, id, id);
static void hook_updateSettings3(id self, SEL _cmd, id settings, id context, id completion)
{
    if ([gLockAssertionIdentifiers count] == 0)
    {
        return orig_updateSettings3(self, _cmd, settings, context, completion);
    }
    NSString *bundleID = bundleIDForScene(self);
    if (bundleID && [gLockAssertionIdentifiers containsObject:bundleID] && settingsAreBackground(settings))
    {
        return;
    }
    orig_updateSettings3(self, _cmd, settings, context, completion);
}

static void (*orig_updateSettings2)(id, SEL, id, id);
static void hook_updateSettings2(id self, SEL _cmd, id settings, id context)
{
    if ([gLockAssertionIdentifiers count] == 0)
    {
        return orig_updateSettings2(self, _cmd, settings, context);
    }
    NSString *bundleID = bundleIDForScene(self);
    if (bundleID && [gLockAssertionIdentifiers containsObject:bundleID] && settingsAreBackground(settings))
    {
        return;
    }
    orig_updateSettings2(self, _cmd, settings, context);
}

static int hook_BKSDisplayServicesSetScreenBlanked(int blanked)
{
    if (blanked == 1 && CPEWindowIsActive() && !CPEWindowIsTestMode())
    {
        // The phone screen is turning off while an app is on CarPlay: let it turn off, then "unblank"
        // so the hosted app keeps rendering (this doesn't light up the phone screen)
        orig_BKSDisplayServicesSetScreenBlanked(1);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            orig_BKSDisplayServicesSetScreenBlanked(0);
        });
        return 0;
    }
    return orig_BKSDisplayServicesSetScreenBlanked(blanked);
}

#pragma mark - Scene view fixes

static void (*orig_updateReferenceSize)(id, SEL, CGSize, long long);
static void hook_updateReferenceSize(id self, SEL _cmd, CGSize size, long long orientation)
{
    // Scene views don't support face-up/face-down orientations
    if (orientation > 4)
    {
        orientation = UIInterfaceOrientationLandscapeRight;
    }
    orig_updateReferenceSize(self, _cmd, size, orientation);
}

static void (*orig_updateContentViewInterfaceOrientation)(id, SEL, long long);
static void hook_updateContentViewInterfaceOrientation(id self, SEL _cmd, long long orientation)
{
    if (CPEWindowIsActive())
    {
        long long deviceOrientation = [[UIDevice currentDevice] orientation];
        if (deviceOrientation >= 1 && deviceOrientation <= 4)
        {
            orientation = deviceOrientation;
        }
    }
    orig_updateContentViewInterfaceOrientation(self, _cmd, orientation);
}

static BOOL isMainScreenCounterpartToLiveCarplayApp(id sceneView)
{
    if (!CPEWindowIsActive() || CPEWindowIsTestMode())
    {
        return NO;
    }
    @try
    {
        id liveAppViewController = CPEWindowAppViewController();
        id carplaySceneHandle = objcInvoke(liveAppViewController, @"sceneHandle");
        if ([carplaySceneHandle isEqual:objcInvoke(sceneView, @"sceneHandle")])
        {
            id carplaySceneView = getIvar(getIvar(liveAppViewController, @"_deviceAppViewController"), @"_sceneView");
            return carplaySceneView && ![sceneView isEqual:carplaySceneView];
        }
    }
    @catch (NSException *e) {}
    return NO;
}

static char kPlaceholderKey;

static void cpe_drawCarplayPlaceholder(id self, SEL _cmd)
{
    @try
    {
        UIView *backgroundView = objcInvoke(self, @"backgroundView");
        if (!backgroundView)
        {
            return;
        }
        if (!objc_getAssociatedObject(backgroundView, &kPlaceholderKey))
        {
            UILabel *label = [[UILabel alloc] initWithFrame:[backgroundView bounds]];
            [label setAutoresizingMask:UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight];
            [label setText:CPE_L(@"CarPlay 화면에서 실행 중", @"Running on CarPlay")];
            [label setTextAlignment:NSTextAlignmentCenter];
            [label setTextColor:[UIColor whiteColor]];
            [label setFont:[UIFont systemFontOfSize:22 weight:UIFontWeightSemibold]];
            [backgroundView addSubview:label];
            objc_setAssociatedObject(backgroundView, &kPlaceholderKey, label, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (RESPONDS(backgroundView, @"setWallpaperStyle:"))
        {
            ((void (*)(id, SEL, long long))objc_msgSend)(backgroundView, NSSelectorFromString(@"setWallpaperStyle:"), 18);
        }
        id animationFactory = objcInvoke(objc_getClass("SBApplicationSceneView"), @"defaultDisplayModeAnimationFactory");
        ((void (*)(id, SEL, long long, id, id))objc_msgSend)(self, NSSelectorFromString(@"setDisplayMode:animationFactory:completion:"), 1, animationFactory, nil);
    }
    @catch (NSException *e)
    {
        CPELog(@"drawCarplayPlaceholder: %@", e);
    }
}

static void (*orig_setDisplayMode)(id, SEL, long long, id, id);
static void hook_setDisplayMode(id self, SEL _cmd, long long mode, id factory, id completion)
{
    if (mode == 4 && isMainScreenCounterpartToLiveCarplayApp(self))
    {
        // The app is opened on the phone while it is running on CarPlay: show the placeholder instead
        mode = 1;
    }
    orig_setDisplayMode(self, _cmd, mode, factory, completion);
}

#pragma mark - Init

static void handleCarplayConnectionChanged(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (CPEWindowIsActive() && !CPEWindowIsTestMode() && !getCarplayCADisplay())
        {
            CPELog(@"CarPlay disconnected - closing hosted app");
            CPEWindowDismiss();
        }
    });
}

void CPEInitSpringBoardHooks(void)
{
    gLockAssertionIdentifiers = [[NSMutableArray alloc] init];

    CPEHookInstance(objc_getClass("SBSuspendedUnderLockManager"), @"_shouldBeBackgroundUnderLockForScene:withSettings:", (void *)hook_shouldBeBackgroundUnderLock, (void **)&orig_shouldBeBackgroundUnderLock);
    CPEHookInstance(objc_getClass("FBScene"), @"updateSettings:withTransitionContext:completion:", (void *)hook_updateSettings3, (void **)&orig_updateSettings3);
    CPEHookInstance(objc_getClass("FBScene"), @"updateSettings:withTransitionContext:", (void *)hook_updateSettings2, (void **)&orig_updateSettings2);
    CPEHookInstance(objc_getClass("SBSceneView"), @"_updateReferenceSize:andOrientation:", (void *)hook_updateReferenceSize, (void **)&orig_updateReferenceSize);
    CPEHookInstance(objc_getClass("SBMainSwitcherViewController"), @"_updateContentViewInterfaceOrientation:", (void *)hook_updateContentViewInterfaceOrientation, (void **)&orig_updateContentViewInterfaceOrientation);

    Class sceneViewClass = objc_getClass("SBDeviceApplicationSceneView");
    if (sceneViewClass)
    {
        class_addMethod(sceneViewClass, NSSelectorFromString(@"cpe_drawCarplayPlaceholder"), (IMP)cpe_drawCarplayPlaceholder, "v@:");
        CPEHookInstance(sceneViewClass, @"setDisplayMode:animationFactory:completion:", (void *)hook_setDisplayMode, (void **)&orig_setDisplayMode);
    }

    void *blankFn = dlsym(RTLD_DEFAULT, "BKSDisplayServicesSetScreenBlanked");
    if (blankFn)
    {
        MSHookFunction(blankFn, (void *)hook_BKSDisplayServicesSetScreenBlanked, (void **)&orig_BKSDisplayServicesSetScreenBlanked);
        CPELog(@"HOOK OK BKSDisplayServicesSetScreenBlanked");
    }

    // Launch requests from the CarPlay dashboard or from Settings
    [DistCenter() addObserverForName:LAUNCH_NOTIFICATION object:nil queue:[NSOperationQueue mainQueue] usingBlock:CPE_HEAP(^(NSNotification *note) {
        NSString *identifier = [note userInfo][@"identifier"];
        if (identifier)
        {
            launchAppOnCarplay(identifier);
        }
    })];

    // Settings asks for the installed app list (it can't read it itself)
    [DistCenter() addObserverForName:PREFERENCES_APP_DATA_NOTIFICATION object:kPrefsAppDataRequesting queue:[NSOperationQueue mainQueue] usingBlock:CPE_HEAP(^(NSNotification *note) {
        sendInstalledAppListToPreferences();
    })];

    [[NSNotificationCenter defaultCenter] addObserverForName:@"CarPlayIsConnectedDidChange" object:nil queue:nil usingBlock:CPE_HEAP(^(NSNotification *note) {
        handleCarplayConnectionChanged();
    })];

    // Write the diagnostics a few seconds after boot, when all frameworks are loaded
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        CPEDumpDiagnostics(@"SpringBoard");
    });
}
