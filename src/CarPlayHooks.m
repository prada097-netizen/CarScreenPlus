// Injected into the CarPlay process (CarPlay.app / DashBoard).
// Makes every user app show up on the CarPlay home screen, and when one of those apps is tapped,
// asks SpringBoard to host the real app on the CarPlay display.
#import "common.h"

static NSMutableSet *gForcedApps;      // bundle IDs that were given a fake CarPlay declaration
static Class gAppInfoClass;            // CARApplicationInfo (iOS 14/15) or DBApplicationInfo (iOS 16+)
static Class gAppClass;                // CARApplication / DBApplication (the CarPlay UIApplication subclass)

static void setObjectIvar(id object, const char *ivarName, id value)
{
    Ivar ivar = class_getInstanceVariable(object_getClass(object), ivarName);
    if (ivar)
    {
        object_setIvar(object, ivar, value);
    }
    else
    {
        setIvar(object, [NSString stringWithUTF8String:ivarName], value);
    }
}

static id getObjectIvar(id object, const char *ivarName)
{
    Ivar ivar = class_getInstanceVariable(object_getClass(object), ivarName);
    if (ivar)
    {
        return object_getIvar(object, ivar);
    }
    return nil;
}

/*
Give every user app in the library a fake "CarPlay declaration" so it appears on the CarPlay dashboard.
Apps that already support CarPlay are left alone.
*/
static void addCarplayDeclarationsToAppLibrary(id appLibrary)
{
    if (!appLibrary || !RESPONDS(appLibrary, @"allInstalledApplications"))
    {
        CPELog(@"addCarplayDeclarations: library %@ has no allInstalledApplications", appLibrary);
        return;
    }

    NSArray *userExcludedApps = CPEExcludedApps();
    int added = 0;
    for (id appInfo in objcInvoke(appLibrary, @"allInstalledApplications"))
    {
        @try
        {
            if (getObjectIvar(appInfo, "_carPlayDeclaration") != nil)
            {
                continue;
            }

            NSString *appBundleID = objcInvoke(appInfo, @"bundleIdentifier");
            if (!appBundleID)
            {
                continue;
            }

            // Skip stock apps (jailbreak apps like Kodi are "System" but don't have com.apple. identifiers)
            NSString *bundleType = RESPONDS(appInfo, @"bundleType") ? objcInvoke(appInfo, @"bundleType") : nil;
            if (![bundleType isEqualToString:@"User"] && [appBundleID hasPrefix:@"com.apple."])
            {
                continue;
            }

            if ([userExcludedApps containsObject:appBundleID])
            {
                continue;
            }

            id carplayDeclaration = [[objc_getClass("CRCarPlayAppDeclaration") alloc] init];
            // Not template-driven. Without this, the template host process keeps crashing looking for a template
            objcInvoke_1(carplayDeclaration, @"setSupportsTemplates:", NO);
            objcInvoke_1(carplayDeclaration, @"setSupportsMaps:", YES);
            objcInvoke_1(carplayDeclaration, @"setBundleIdentifier:", appBundleID);
            if (RESPONDS(appInfo, @"bundleURL"))
            {
                objcInvoke_1(carplayDeclaration, @"setBundlePath:", objcInvoke(appInfo, @"bundleURL"));
            }
            setObjectIvar(appInfo, "_carPlayDeclaration", carplayDeclaration);
            [gForcedApps addObject:appBundleID];
            added++;
        }
        @catch (NSException *e)
        {
            CPELog(@"addCarplayDeclarations: failed for %@: %@", appInfo, e);
        }
    }
    CPELog(@"addCarplayDeclarations: added %d apps", added);
}

static void notifySpringBoardToLaunch(NSString *bundleID)
{
    CPELog(@"Requesting SpringBoard to host %@ on CarPlay", bundleID);
    [DistCenter() postNotificationName:LAUNCH_NOTIFICATION object:nil userInfo:@{@"identifier": bundleID}];
}

static void addToRecentsAndRefreshDock(NSString *bundleID)
{
    @try
    {
        id sharedApp = [UIApplication sharedApplication];
        if (RESPONDS(sharedApp, @"_currentAppHistory"))
        {
            id appHistory = objcInvoke(sharedApp, @"_currentAppHistory");
            NSString *previousBundleID = nil;
            if (RESPONDS(appHistory, @"orderedAppHistory"))
            {
                NSArray *ordered = objcInvoke(appHistory, @"orderedAppHistory");
                if ([ordered count] > 0)
                {
                    previousBundleID = objcInvoke([ordered firstObject], @"bundleIdentifier");
                }
            }
            if (RESPONDS(appHistory, @"_bundleIdentifierDidBecomeVisible:previousBundleIdentifier:"))
            {
                ((void (*)(id, SEL, id, id))objc_msgSend)(appHistory, NSSelectorFromString(@"_bundleIdentifierDidBecomeVisible:previousBundleIdentifier:"), bundleID, previousBundleID);
            }
        }

        if (RESPONDS(sharedApp, @"_currentDashboard"))
        {
            id dashboard = objcInvoke(sharedApp, @"_currentDashboard");
            id rootController = RESPONDS(dashboard, @"rootViewController") ? objcInvoke(dashboard, @"rootViewController") : nil;
            id dockController = RESPONDS(rootController, @"appDockViewController") ? objcInvoke(rootController, @"appDockViewController") : nil;
            if (RESPONDS(dockController, @"_refreshAppDock"))
            {
                objcInvoke(dockController, @"_refreshAppDock");
            }

            // If a native CarPlay app is in the foreground, send a Home event to close it
            if (RESPONDS(dashboard, @"identifierToForegroundAppScenesMap") && RESPONDS(dashboard, @"handleEvent:"))
            {
                NSDictionary *foregroundScenes = objcInvoke(dashboard, @"identifierToForegroundAppScenesMap");
                if ([[foregroundScenes allKeys] count] > 0)
                {
                    Class eventClass = CPEFirstClass(@[@"DBEvent", @"CAREvent"]);
                    id homeEvent = ((id (*)(id, SEL, long long, id))objc_msgSend)(eventClass, NSSelectorFromString(@"eventWithType:context:"), 1, @"Close carplay app");
                    if (homeEvent)
                    {
                        objcInvoke_1(dashboard, @"handleEvent:", homeEvent);
                    }
                }
            }
        }
    }
    @catch (NSException *e)
    {
        CPELog(@"addToRecentsAndRefreshDock failed: %@", e);
    }
}

#pragma mark - +[CARApplication/DBApplication _newApplicationLibrary]

static id (*orig_newApplicationLibrary)(id, SEL);
static id hook_newApplicationLibrary(id self, SEL _cmd)
{
    @try
    {
        Class configClass = objc_getClass("FBSApplicationLibraryConfiguration");
        id allAppsConfiguration = [[configClass alloc] init];
        if (!gAppInfoClass || !RESPONDS(allAppsConfiguration, @"setApplicationInfoClass:") || !RESPONDS(allAppsConfiguration, @"setInstalledApplicationFilter:"))
        {
            CPELog(@"_newApplicationLibrary: configuration API changed, falling back to original + declarations");
            id lib = orig_newApplicationLibrary(self, _cmd);
            addCarplayDeclarationsToAppLibrary(lib);
            return lib;
        }

        objcInvoke_1(allAppsConfiguration, @"setApplicationInfoClass:", gAppInfoClass);
        if (RESPONDS(allAppsConfiguration, @"setApplicationPlaceholderClass:"))
        {
            objcInvoke_1(allAppsConfiguration, @"setApplicationPlaceholderClass:", objc_getClass("FBSApplicationPlaceholder"));
        }
        if (RESPONDS(allAppsConfiguration, @"setAllowConcurrentLoading:"))
        {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(allAppsConfiguration, NSSelectorFromString(@"setAllowConcurrentLoading:"), YES);
        }
        objcInvoke_1(allAppsConfiguration, @"setInstalledApplicationFilter:", CPE_HEAP(^BOOL(id appProxy, NSSet *arg2) {
            @try
            {
                if (RESPONDS(appProxy, @"appTags"))
                {
                    NSArray *appTags = objcInvoke(appProxy, @"appTags");
                    if ([appTags containsObject:@"hidden"])
                    {
                        return NO;
                    }
                }
            }
            @catch (NSException *e) {}
            return YES;
        }));

        id allAppsLibrary = objcInvoke_1([objc_getClass("FBSApplicationLibrary") alloc], @"initWithConfiguration:", allAppsConfiguration);
        addCarplayDeclarationsToAppLibrary(allAppsLibrary);

        // Make sure CarPlay's own system "apps" are still present
        NSArray *systemIdentifiers = @[@"com.apple.CarPlayTemplateUIHost", @"com.apple.MusicUIService", @"com.apple.springboard", @"com.apple.InCallService", @"com.apple.CarPlaySettings", @"com.apple.CarPlayApp"];
        if (RESPONDS(allAppsLibrary, @"addApplicationProxy:withOverrideURL:"))
        {
            for (NSString *systemIdent in systemIdentifiers)
            {
                id appProxy = objcInvoke_1(objc_getClass("LSApplicationProxy"), @"applicationProxyForIdentifier:", systemIdent);
                id appState = objcInvoke(appProxy, @"appState");
                if (objcInvokeT(appState, @"isValid", BOOL))
                {
                    objcInvoke_2(allAppsLibrary, @"addApplicationProxy:withOverrideURL:", appProxy, nil);
                }
            }
        }

        CPELog(@"_newApplicationLibrary: built library with all apps");
        return allAppsLibrary;
    }
    @catch (NSException *e)
    {
        CPELog(@"_newApplicationLibrary failed (%@), using original", e);
        return orig_newApplicationLibrary(self, _cmd);
    }
}

#pragma mark - +[CARApplicationLaunchInfo/DBApplicationLaunchInfo launchInfoForApplication:withActivationSettings:]

static id (*orig_launchInfo)(id, SEL, id, id);
static id hook_launchInfo(id self, SEL _cmd, id application, id activationSettings)
{
    NSString *bundleID = nil;
    @try
    {
        bundleID = RESPONDS(application, @"bundleIdentifier") ? objcInvoke(application, @"bundleIdentifier") : nil;
    }
    @catch (NSException *e) {}

    if (bundleID && [gForcedApps containsObject:bundleID])
    {
        // A "forced" app was tapped on the dashboard: SpringBoard hosts it instead of CarPlay
        notifySpringBoardToLaunch(bundleID);
        addToRecentsAndRefreshDock(bundleID);
        return nil;
    }
    return orig_launchInfo(self, _cmd, application, activationSettings);
}

#pragma mark - -[CARAppDockViewController/DBAppDockViewController _dockButtonPressed:]

static void (*orig_dockButtonPressed)(id, SEL, id);
static void hook_dockButtonPressed(id self, SEL _cmd, id button)
{
    orig_dockButtonPressed(self, _cmd, button);
    @try
    {
        NSString *bundleID = RESPONDS(button, @"bundleIdentifier") ? objcInvoke(button, @"bundleIdentifier") : nil;
        if (bundleID && [gForcedApps containsObject:bundleID] && RESPONDS(self, @"setDockEnabled:"))
        {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(self, NSSelectorFromString(@"setDockEnabled:"), YES);
        }
    }
    @catch (NSException *e)
    {
        CPELog(@"_dockButtonPressed: %@", e);
    }
}

#pragma mark - Dashboard home view controller (app installs / preference changes)

static void (*orig_handleAppLibraryRefresh)(id, SEL);
static void hook_handleAppLibraryRefresh(id self, SEL _cmd)
{
    @try
    {
        id appLibrary = RESPONDS(self, @"library") ? objcInvoke(self, @"library") : getObjectIvar(self, "_library");
        addCarplayDeclarationsToAppLibrary(appLibrary);
    }
    @catch (NSException *e)
    {
        CPELog(@"_handleAppLibraryRefresh: %@", e);
    }
    orig_handleAppLibraryRefresh(self, _cmd);
}

static __weak id gHomeViewController;

static id (*orig_homeInitWithEnvironment)(id, SEL, id);
static id hook_homeInitWithEnvironment(id self, SEL _cmd, id environment)
{
    id _self = orig_homeInitWithEnvironment(self, _cmd, environment);
    gHomeViewController = _self;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try
        {
            id home = gHomeViewController;
            id library = RESPONDS(home, @"library") ? objcInvoke(home, @"library") : nil;
            addCarplayDeclarationsToAppLibrary(library);
            if (RESPONDS(home, @"_handleAppLibraryRefresh"))
            {
                objcInvoke(home, @"_handleAppLibraryRefresh");
            }
        }
        @catch (NSException *e)
        {
            CPELog(@"post-init library refresh: %@", e);
        }
    });
    return _self;
}

static void registerPreferenceObserver(void)
{
    [DistCenter() addObserverForName:PREFERENCES_CHANGED_NOTIFICATION object:nil queue:[NSOperationQueue mainQueue] usingBlock:CPE_HEAP(^(NSNotification *note) {
        CPEPrefsReload();
        if (![note.object isEqualToString:kPrefsAppLibraryChanged])
        {
            return;
        }
        id home = gHomeViewController;
        @try
        {
            if (home && gAppClass && RESPONDS(home, @"setLibrary:") && RESPONDS(home, @"_handleAppLibraryRefresh"))
            {
                id updatedLibrary = objcInvoke(gAppClass, @"_newApplicationLibrary");
                objcInvoke_1(home, @"setLibrary:", updatedLibrary);
                objcInvoke(home, @"_handleAppLibraryRefresh");
                CPELog(@"App library reloaded after preference change");
            }
            else
            {
                CPELog(@"App list changed - reconnect CarPlay to apply");
            }
        }
        @catch (NSException *e)
        {
            CPELog(@"Reloading app library failed: %@", e);
        }
    })];
}

#pragma mark - iOS 16/17: library filters + setLibrary

// The dashboard builds its app library with filters that only let CarPlay-capable apps through.
// Replace them with filters that accept everything; apps without a CarPlay declaration still don't
// show, and addCarplayDeclarationsToAppLibrary gives user apps one.
static id permissiveFilter(void)
{
    return CPE_HEAP(^BOOL(id a, id b, id c) { return YES; });
}

static void (*orig_setInstalledFilter)(id, SEL, id);
static void hook_setInstalledFilter(id self, SEL _cmd, id filter)
{
    orig_setInstalledFilter(self, _cmd, filter ? permissiveFilter() : filter);
}

static void (*orig_setIdentityFilter)(id, SEL, id);
static void hook_setIdentityFilter(id self, SEL _cmd, id filter)
{
    orig_setIdentityFilter(self, _cmd, filter ? permissiveFilter() : filter);
}

static void (*orig_setLibrary)(id, SEL, id);
static void hook_setLibrary(id self, SEL _cmd, id library)
{
    addCarplayDeclarationsToAppLibrary(library);
    orig_setLibrary(self, _cmd, library);
}

#pragma mark - Init

void CPEInitCarPlayHooks(void)
{
    gForcedApps = [NSMutableSet set];

    CPEDumpDiagnostics(@"CarPlay");

    gAppInfoClass = CPEFirstClass(@[@"DBApplicationInfo", @"CARApplicationInfo"]);
    NSString *principal = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSPrincipalClass"];
    NSMutableArray *appClassCandidates = [@[@"DBApplication", @"CARApplication"] mutableCopy];
    if (principal)
    {
        [appClassCandidates insertObject:principal atIndex:0];
    }
    gAppClass = nil;
    for (NSString *name in appClassCandidates)
    {
        Class c = objc_getClass([name UTF8String]);
        if (c && class_getClassMethod(c, NSSelectorFromString(@"_newApplicationLibrary")))
        {
            gAppClass = c;
            break;
        }
    }
    CPELog(@"CarPlay process: appInfoClass=%s appClass=%s principal=%@", gAppInfoClass ? class_getName(gAppInfoClass) : "nil", gAppClass ? class_getName(gAppClass) : "nil", principal);

    CPEHookClassMethod(gAppClass, @"_newApplicationLibrary", (void *)hook_newApplicationLibrary, (void **)&orig_newApplicationLibrary);
    CPEHookClassMethod(CPEFirstClass(@[@"DBApplicationLaunchInfo", @"CARApplicationLaunchInfo"]), @"launchInfoForApplication:withActivationSettings:", (void *)hook_launchInfo, (void **)&orig_launchInfo);
    CPEHookInstance(CPEFirstClass(@[@"DBAppDockViewController", @"CARAppDockViewController"]), @"_dockButtonPressed:", (void *)hook_dockButtonPressed, (void **)&orig_dockButtonPressed);

    Class homeClass = CPEFirstClass(@[@"DBDashboardHomeViewController", @"_CARDashboardHomeViewController"]);
    CPEHookInstance(homeClass, @"_handleAppLibraryRefresh", (void *)hook_handleAppLibraryRefresh, (void **)&orig_handleAppLibraryRefresh);
    CPEHookInstance(homeClass, @"initWithEnvironment:", (void *)hook_homeInitWithEnvironment, (void **)&orig_homeInitWithEnvironment);
    CPEHookInstance(homeClass, @"setLibrary:", (void *)hook_setLibrary, (void **)&orig_setLibrary);

    if (!gAppClass)
    {
        Class configClass = objc_getClass("FBSApplicationLibraryConfiguration");
        CPEHookInstance(configClass, @"setInstalledApplicationFilter:", (void *)hook_setInstalledFilter, (void **)&orig_setInstalledFilter);
        CPEHookInstance(configClass, @"setApplicationIdentityFilter:", (void *)hook_setIdentityFilter, (void **)&orig_setIdentityFilter);
    }

    registerPreferenceObserver();
}
