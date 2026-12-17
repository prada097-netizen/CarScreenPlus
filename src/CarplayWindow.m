// Hosts a real app on the CarPlay display (or, in test mode, rotated on the phone screen).
// Written without @implementation blocks on purpose: button targets / delegates use a class
// that is created at runtime (see CPEWindowTarget()).
#import "common.h"

#pragma mark - State (only one hosted app at a time)

static UIWindow *w_root;
static UIView *w_canvas;              // landscape drawing area (== CarPlay screen)
static UIView *w_dock;
static UIButton *w_exitButton;
static UIView *w_container;
static UIImageView *w_launchImage;
static id w_appViewController;
static id w_sceneMonitor;
static id w_application;
static id w_sessionStatus;
static NSMutableArray *w_observers;
static UITapGestureRecognizer *w_tap;
static UITapGestureRecognizer *w_showTap;
static NSUInteger w_hideGeneration;
static id w_gestureIdentity;
static id w_target;
static dispatch_source_t w_pollTimer;   // follows the hosted app's real orientation
static NSMutableArray *w_retiredControllers;   // never deallocated (iOS 17 asserts in -[SBAppViewController dealloc])
static int w_orientation;
static BOOL w_fullscreen;
static BOOL w_testMode;
static BOOL w_active;
static BOOL w_dismissing;

static void resizeApp(int orientation, BOOL fullscreen, BOOL force);
static void setupDock(void);

BOOL CPEWindowIsActive(void) { return w_active; }
BOOL CPEWindowIsTestMode(void) { return w_testMode; }
id CPEWindowAppViewController(void) { return w_appViewController; }

#pragma mark - Helpers

id getCarplayCADisplay(void)
{
    @try
    {
        id carplayAVDisplay = objcInvoke(objc_getClass("AVExternalDevice"), @"currentCarPlayExternalDevice");
        if (!carplayAVDisplay)
        {
            return nil;
        }
        NSString *carplayDisplayUniqueID = [objcInvoke(carplayAVDisplay, @"screenIDs") firstObject];
        for (id display in objcInvoke(objc_getClass("CADisplay"), @"displays"))
        {
            if ([carplayDisplayUniqueID isEqualToString:objcInvoke(display, @"uniqueId")])
            {
                return display;
            }
        }
    }
    @catch (NSException *e)
    {
        CPELog(@"getCarplayCADisplay: %@", e);
    }
    return nil;
}

static UIScreen *findCarScreen(void)
{
    for (UIScreen *screen in [UIScreen screens])
    {
        if (RESPONDS(screen, @"_isCarScreen") && objcInvokeT(screen, @"_isCarScreen", BOOL))
        {
            return screen;
        }
    }
    for (UIScreen *screen in [UIScreen screens])
    {
        if (screen != [UIScreen mainScreen])
        {
            return screen;
        }
    }
    return nil;
}

static CGSize sizeForOrientation(UIScreen *screen, int orientation)
{
    CGFloat w = [screen bounds].size.width, h = [screen bounds].size.height;
    if (UIInterfaceOrientationIsLandscape((UIInterfaceOrientation)orientation))
    {
        return CGSizeMake(MAX(w, h), MIN(w, h));
    }
    return CGSizeMake(MIN(w, h), MAX(w, h));
}

static NSString *hostedBundleID(void)
{
    return w_application ? objcInvoke(w_application, @"bundleIdentifier") : nil;
}

static void applySceneOrientation(int orientation)
{
    @try
    {
        id appScene = objcInvoke(objcInvoke(w_appViewController, @"sceneHandle"), @"sceneIfExists");
        if (appScene && RESPONDS(appScene, @"updateSettingsWithBlock:"))
        {
            void (^block)(id) = CPE_HEAP(^(id settings) {
                if (RESPONDS(settings, @"setInterfaceOrientation:"))
                {
                    ((void (*)(id, SEL, long long))objc_msgSend)(settings, NSSelectorFromString(@"setInterfaceOrientation:"), orientation);
                }
                // The car screen has no notch / Dynamic Island: drop the phone's safe-area margins
                for (NSString *name in @[ @"setSafeAreaInsetsPortrait:", @"setSafeAreaInsetsPortraitUpsideDown:",
                                          @"setSafeAreaInsetsLandscapeLeft:", @"setSafeAreaInsetsLandscapeRight:", @"setPeripheryInsets:" ])
                {
                    if (RESPONDS(settings, name))
                    {
                        ((void (*)(id, SEL, UIEdgeInsets))objc_msgSend)(settings, NSSelectorFromString(name), UIEdgeInsetsZero);
                    }
                }
            });
            objcInvoke_1(appScene, @"updateSettingsWithBlock:", block);
        }
    }
    @catch (NSException *e)
    {
        CPELog(@"applySceneOrientation: %@", e);
    }
}

static BOOL useRightHandDock(void)
{
    switch (CPEDockAlignment())
    {
        case CRDockAlignmentLeft: return NO;
        case CRDockAlignmentRight: return YES;
        default:
        {
            @try
            {
                id session = RESPONDS(w_sessionStatus, @"session") ? objcInvoke(w_sessionStatus, @"session") : nil;
                if (RESPONDS(session, @"_endpointValueForKey:"))
                {
                    return [objcInvoke_1(session, @"_endpointValueForKey:", @"RightHandDrive") boolValue];
                }
            }
            @catch (NSException *e) {}
            return NO;
        }
    }
}

#pragma mark - Actions (IMPs for the runtime target class)

static void act_enterFullscreen(id self, SEL _cmd)
{
    if (UIInterfaceOrientationIsPortrait((UIInterfaceOrientation)w_orientation))
    {
        return;
    }
    [UIView animateWithDuration:0.2 animations:CPE_HEAP(^{ resizeApp(w_orientation, YES, NO); })];
}

// Fullscreen: the exit button fades out after a few seconds and comes back on a tap anywhere
static void showExitButtonBriefly(void)
{
    if (!w_fullscreen || !w_exitButton)
    {
        return;
    }
    [UIView animateWithDuration:0.2 animations:CPE_HEAP(^{ [w_exitButton setAlpha:0.6]; })];
    NSUInteger generation = ++w_hideGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), CPE_HEAP(^{
        if (generation == w_hideGeneration && w_fullscreen && w_exitButton)
        {
            [UIView animateWithDuration:0.4 animations:CPE_HEAP(^{ [w_exitButton setAlpha:0]; })];
        }
    }));
}

static void act_showControls(id self, SEL _cmd)
{
    showExitButtonBriefly();
}

static void act_exitFullscreen(id self, SEL _cmd)
{
    if (w_fullscreen)
    {
        [UIView animateWithDuration:0.2 animations:CPE_HEAP(^{ resizeApp(w_orientation, NO, NO); })];
    }
}

static void act_rotate(id self, SEL _cmd)
{
    int desired = UIInterfaceOrientationIsLandscape((UIInterfaceOrientation)w_orientation) ? UIInterfaceOrientationPortrait : UIInterfaceOrientationLandscapeRight;
    [DistCenter() postNotificationName:ORIENTATION_NOTIFICATION object:hostedBundleID() userInfo:@{@"orientation": @(desired)}];
    applySceneOrientation(desired);
    resizeApp(desired, UIInterfaceOrientationIsPortrait((UIInterfaceOrientation)desired) ? NO : w_fullscreen, NO);
}

static void act_dismiss(id self, SEL _cmd)
{
    CPEWindowDismiss();
}

static void act_sceneDestroyed(id self, SEL _cmd, id monitor, id scene)
{
    CPELog(@"Hosted app scene was destroyed");
    dispatch_async(dispatch_get_main_queue(), ^{ CPEWindowDismiss(); });
}

static id CPEWindowTarget(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = objc_allocateClassPair([NSObject class], "CPE17WindowTarget", 0);
        CPEAddMethod(cls, @"enterFullscreen", (void *)act_enterFullscreen, "v@:");
        CPEAddMethod(cls, @"exitFullscreen", (void *)act_exitFullscreen, "v@:");
        CPEAddMethod(cls, @"showControls", (void *)act_showControls, "v@:");
        CPEAddMethod(cls, @"handleRotate", (void *)act_rotate, "v@:");
        CPEAddMethod(cls, @"dismiss", (void *)act_dismiss, "v@:");
        CPEAddMethod(cls, @"sceneMonitor:sceneWasDestroyed:", (void *)act_sceneDestroyed, "v@:@@");
        objc_registerClassPair(cls);
    });
    if (!w_target)
    {
        w_target = [[cls alloc] init];
    }
    return w_target;
}

#pragma mark - Building the window

static void createRootWindow(void)
{
    if (w_testMode)
    {
        UIWindowScene *mainScene = nil;
        for (UIScene *scene in [[UIApplication sharedApplication] connectedScenes])
        {
            if ([scene isKindOfClass:[UIWindowScene class]] && [(UIWindowScene *)scene screen] == [UIScreen mainScreen])
            {
                mainScene = (UIWindowScene *)scene;
                break;
            }
        }
        w_root = mainScene ? [[UIWindow alloc] initWithWindowScene:mainScene] : [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
        if (!mainScene)
        {
            CPELog(@"No main UIWindowScene found, using plain UIWindow");
        }
        [w_root setFrame:[[UIScreen mainScreen] bounds]];
        [w_root setWindowLevel:UIWindowLevelAlert + 100];
        [w_root setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.85]];

        CGSize landscape = sizeForOrientation([UIScreen mainScreen], UIInterfaceOrientationLandscapeRight);
        w_canvas = [[UIView alloc] initWithFrame:CGRectMake(0, 0, landscape.width, landscape.height)];
        [w_canvas setCenter:CGPointMake(CGRectGetMidX([w_root bounds]), CGRectGetMidY([w_root bounds]))];
        [w_canvas setTransform:CGAffineTransformMakeRotation(M_PI_2)];
    }
    else
    {
        UIScreen *carScreen = findCarScreen();
        id displayConfiguration = RESPONDS(carScreen, @"displayConfiguration") ? objcInvoke(carScreen, @"displayConfiguration") : nil;
        if (!displayConfiguration)
        {
            id carDisplay = getCarplayCADisplay();
            id config = [objc_getClass("FBSDisplayConfiguration") alloc];
            if (carDisplay && RESPONDS(config, @"initWithCADisplay:isMainDisplay:"))
            {
                displayConfiguration = ((id (*)(id, SEL, id, BOOL))objc_msgSend)(config, NSSelectorFromString(@"initWithCADisplay:isMainDisplay:"), carDisplay, NO);
            }
        }
        CPELog(@"carScreen=%@ displayConfiguration=%@", carScreen, displayConfiguration);
        if (!displayConfiguration)
        {
            [NSException raise:@"CarScreenPlus" format:@"CarPlay display not found (is CarPlay connected?)"];
        }

        id rootSceneWindow = [objc_getClass("UIRootSceneWindow") alloc];
        if (RESPONDS(rootSceneWindow, @"initWithDisplayConfiguration:"))
        {
            w_root = objcInvoke_1(rootSceneWindow, @"initWithDisplayConfiguration:", displayConfiguration);
        }
        else
        {
            CPELog(@"UIRootSceneWindow initWithDisplayConfiguration: missing, trying UIWindow on car screen");
            w_root = [[UIWindow alloc] initWithFrame:[carScreen bounds]];
            [w_root setScreen:carScreen];
        }
        w_canvas = [[UIView alloc] initWithFrame:[w_root bounds]];
        [[w_canvas layer] setCornerRadius:13.0f];
    }

    [[w_canvas layer] setMasksToBounds:YES];
    [w_canvas setBackgroundColor:[UIColor blackColor]];
    [w_root addSubview:w_canvas];
}

static void setupWallpaper(void)
{
    @try
    {
        CGRect bounds = [w_canvas bounds];
        UIImageView *wallpaper = [[UIImageView alloc] initWithFrame:bounds];
        [wallpaper setContentMode:UIViewContentModeScaleAspectFill];
        id defaultWallpaper = objcInvoke(objc_getClass("CRSUIWallpaperPreferences"), @"defaultWallpaper");
        if (RESPONDS(defaultWallpaper, @"wallpaperImageCompatibleWithTraitCollection:"))
        {
            [wallpaper setImage:objcInvoke_1(defaultWallpaper, @"wallpaperImageCompatibleWithTraitCollection:", nil)];
        }
        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
        [blur setFrame:bounds];
        [wallpaper addSubview:blur];
        [w_canvas addSubview:wallpaper];
    }
    @catch (NSException *e)
    {
        CPELog(@"Wallpaper unavailable: %@", e);
    }
}

static UIButton *makeButton(NSString *symbol, NSString *action, CGFloat x, CGFloat y, CGFloat size)
{
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightRegular];
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setImage:[UIImage systemImageNamed:symbol withConfiguration:config] forState:UIControlStateNormal];
    [button addTarget:CPEWindowTarget() action:NSSelectorFromString(action) forControlEvents:UIControlEventTouchUpInside];
    [button setFrame:CGRectMake(x, y, size, size)];
    [button setTintColor:[UIColor whiteColor]];
    return button;
}

static void setupDock(void)
{
    [w_dock removeFromSuperview];
    [w_exitButton removeFromSuperview];

    CGRect bounds = [w_canvas bounds];
    BOOL right = useRightHandDock();
    CGFloat dockX = right ? bounds.size.width - CARPLAY_DOCK_WIDTH : 0;
    w_dock = [[UIView alloc] initWithFrame:CGRectMake(dockX, 0, CARPLAY_DOCK_WIDTH, bounds.size.height)];
    [w_dock setBackgroundColor:[UIColor colorWithWhite:0.08 alpha:0.92]];

    CGFloat size = 34, inset = (CARPLAY_DOCK_WIDTH - size) / 2;
    [w_dock addSubview:makeButton(@"arrow.up.left.and.arrow.down.right", @"enterFullscreen", inset, 10, size)];
    [w_dock addSubview:makeButton(@"rotate.right", @"handleRotate", inset, 10 + size + 12, size)];
    [w_dock addSubview:makeButton(@"house.fill", @"dismiss", inset, bounds.size.height - size - 10, size)];
    [w_dock setAlpha:w_fullscreen ? 0 : 1];
    [w_canvas addSubview:w_dock];

    // Always reachable in fullscreen: brings the button bar back
    w_exitButton = makeButton(@"arrow.down.right.and.arrow.up.left", @"exitFullscreen", dockX + inset, 6, size);
    [w_exitButton setBackgroundColor:[UIColor colorWithWhite:0 alpha:0.45]];
    [[w_exitButton layer] setCornerRadius:size / 2];
    [w_exitButton setAlpha:w_fullscreen ? 0.6 : 0];
    [w_canvas addSubview:w_exitButton];
}

static void setupLaunchImage(void)
{
    @try
    {
        id manifest = [objc_getClass("XBApplicationSnapshotManifest") alloc];
        if (!RESPONDS(manifest, @"initWithApplicationInfo:") || !RESPONDS(w_application, @"info"))
        {
            return;
        }
        manifest = objcInvoke_1(manifest, @"initWithApplicationInfo:", objcInvoke(w_application, @"info"));
        id snapshot = nil;
        if (RESPONDS(manifest, @"_allSnapshotGroups"))
        {
            for (id group in objcInvoke(manifest, @"_allSnapshotGroups"))
            {
                for (id candidate in objcInvoke(group, @"snapshots"))
                {
                    long long o = objcInvokeT(candidate, @"interfaceOrientation", long long);
                    if (UIInterfaceOrientationIsLandscape((UIInterfaceOrientation)o))
                    {
                        snapshot = candidate;
                        break;
                    }
                    if (!snapshot)
                    {
                        snapshot = candidate;
                    }
                }
            }
        }
        if (!snapshot)
        {
            return;
        }
        UIImage *image = objcInvoke_1(snapshot, @"imageForInterfaceOrientation:", (long long)1);
        w_launchImage = [[UIImageView alloc] initWithFrame:[w_container bounds]];
        [w_launchImage setImage:image];
        [w_launchImage setContentMode:UIViewContentModeScaleAspectFill];
        [w_container addSubview:w_launchImage];
    }
    @catch (NSException *e)
    {
        CPELog(@"Launch image unavailable: %@", e);
    }
}

static id sceneIdentityFor(id application, id manager)
{
    for (NSString *selector in @[@"_sceneIdentityForApplication:createPrimaryIfRequired:", @"sceneIdentityForApplication:createPrimaryIfRequired:"])
    {
        if (RESPONDS(manager, selector))
        {
            return ((id (*)(id, SEL, id, BOOL))objc_msgSend)(manager, NSSelectorFromString(selector), application, YES);
        }
    }
    [NSException raise:@"CarScreenPlus" format:@"No scene identity API on %@", manager];
    return nil;
}

static void setupLiveAppView(void)
{
    NSString *appIdentifier = hostedBundleID();
    [gLockAssertionIdentifiers addObject:appIdentifier];

    id manager = objcInvoke(objc_getClass("SBSceneManagerCoordinator"), @"mainDisplaySceneManager");
    id layoutManager = nil;
    for (NSString *sel in @[@"layoutStateManager", @"_layoutStateManager"])
    {
        if (RESPONDS(manager, sel))
        {
            layoutManager = objcInvoke(manager, sel);
            break;
        }
    }

    // iOS 16/17: the entity creates (or finds) the app's main-display scene handle by itself
    id entity = nil;
    id sceneHandle = nil;
    id sceneIdentity = nil;
    id entityAlloc = [objc_getClass("SBDeviceApplicationSceneEntity") alloc];
    if (RESPONDS(entityAlloc, @"initWithApplicationForMainDisplay:"))
    {
        entity = objcInvoke_1(entityAlloc, @"initWithApplicationForMainDisplay:", w_application);
        sceneHandle = RESPONDS(entity, @"sceneHandle") ? objcInvoke(entity, @"sceneHandle") : nil;
        CPELog(@"step: entity(main display)=%@ sceneHandle=%@", entity, sceneHandle);
    }
    else
    {
        // iOS 14/15 path (original CarPlayEnable)
        id displayIdentity = objcInvoke(manager, @"displayIdentity");
        sceneIdentity = sceneIdentityFor(w_application, manager);
        id request = objcInvoke_3(objc_getClass("SBApplicationSceneHandleRequest"), @"defaultRequestForApplication:sceneIdentity:displayIdentity:", w_application, sceneIdentity, displayIdentity);
        assertGotExpectedObject(request, @"SBApplicationSceneHandleRequest");
        sceneHandle = objcInvoke_1(manager, @"fetchOrCreateApplicationSceneHandleForRequest:", request);
        entity = objcInvoke_1([objc_getClass("SBDeviceApplicationSceneEntity") alloc], @"initWithApplicationSceneHandle:", sceneHandle);
        CPELog(@"step: entity(legacy)=%@ sceneHandle=%@", entity, sceneHandle);
    }
    assertGotExpectedObject(entity, @"SBDeviceApplicationSceneEntity");

    w_appViewController = objcInvoke_2([objc_getClass("SBAppViewController") alloc], @"initWithIdentifier:andApplicationSceneEntity:", appIdentifier, entity);
    assertGotExpectedObject(w_appViewController, @"SBAppViewController");
    CPELog(@"step: appViewController=%@", w_appViewController);

    @try { ((void (*)(id, SEL, BOOL))objc_msgSend)(w_appViewController, NSSelectorFromString(@"setIgnoresOcclusions:"), NO); }
    @catch (NSException *e) { CPELog(@"setIgnoresOcclusions: %@", e); }
    @try { setIvar(w_appViewController, @"_currentMode", @(2)); }
    @catch (NSException *e) { CPELog(@"_currentMode: %@", e); }
    @try { objcInvoke(getIvar(w_appViewController, @"_activationSettings"), @"clearActivationSettings"); }
    @catch (NSException *e) { CPELog(@"clearActivationSettings: %@", e); }

    id transaction = ((id (*)(id, SEL, id, BOOL))objc_msgSend)(w_appViewController, NSSelectorFromString(@"_createSceneUpdateTransactionForApplicationSceneEntity:deliveringActions:"), entity, YES);
    assertGotExpectedObject(transaction, @"SBApplicationSceneUpdateTransaction");
    CPELog(@"step: transaction=%@", transaction);

    NSMutableArray *transactions = nil;
    @try { transactions = getIvar(w_appViewController, @"_activeTransitions"); }
    @catch (NSException *e) { CPELog(@"_activeTransitions: %@", e); }

    __weak id weakTransaction = transaction;
    objcInvoke_1(transaction, @"setCompletionBlock:", CPE_HEAP(^void(int result) {
        @try
        {
            id t = weakTransaction;
            if (t)
            {
                [transactions removeObject:t];
            }
            id launch = getIvar(t, @"_processLaunchTransaction");
            id process = RESPONDS(launch, @"process") ? objcInvoke(launch, @"process") : nil;
            void (^afterLaunch)(void) = CPE_HEAP(^{
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                    [w_launchImage removeFromSuperview];
                });
                if (w_active)
                {
                    [DistCenter() postNotificationName:ORIENTATION_NOTIFICATION object:appIdentifier userInfo:@{@"orientation": @(w_orientation)}];
                    applySceneOrientation(w_orientation);
                }
                CPELog(@"App process launched");
            });
            if (RESPONDS(process, @"_executeBlockAfterLaunchCompletes:"))
            {
                objcInvoke_1(process, @"_executeBlockAfterLaunchCompletes:", afterLaunch);
            }
            else
            {
                dispatch_async(dispatch_get_main_queue(), afterLaunch);
            }
        }
        @catch (NSException *e)
        {
            CPELog(@"transaction completion: %@", e);
        }
    }));

    [transactions addObject:transaction];
    objcInvoke(transaction, @"begin");
    objcInvoke(w_appViewController, @"_createSceneViewController");

    id factory = objcInvoke(objc_getClass("SBApplicationSceneView"), @"defaultDisplayModeAnimationFactory");
    id appView = objcInvoke(w_appViewController, @"appView");
    ((void (*)(id, SEL, long long, id, id))objc_msgSend)(appView, NSSelectorFromString(@"setDisplayMode:animationFactory:completion:"), 4, factory, nil);
    [[w_appViewController view] setBackgroundColor:[UIColor clearColor]];
    CPELog(@"step: live app view requested");

    @try
    {
        NSString *sceneID = nil;
        if (RESPONDS(layoutManager, @"primarySceneIdentifierForBundleIdentifier:"))
        {
            sceneID = objcInvoke_1(layoutManager, @"primarySceneIdentifierForBundleIdentifier:", appIdentifier);
        }
        if (!sceneID && RESPONDS(sceneIdentity, @"identifier"))
        {
            sceneID = objcInvoke(sceneIdentity, @"identifier");
        }
        if (!sceneID && RESPONDS(sceneHandle, @"sceneIdentifier"))
        {
            sceneID = objcInvoke(sceneHandle, @"sceneIdentifier");
        }
        id monitor = [objc_getClass("FBSceneMonitor") alloc];
        if (sceneID && RESPONDS(monitor, @"initWithSceneID:"))
        {
            w_sceneMonitor = objcInvoke_1(monitor, @"initWithSceneID:", sceneID);
            objcInvoke_1(w_sceneMonitor, @"setDelegate:", CPEWindowTarget());
        }
    }
    @catch (NSException *e)
    {
        CPELog(@"Scene monitor unavailable: %@", e);
    }
}

static void forEachMainScreenSceneViewOfHostedApp(void (^block)(id sceneView))
{
    @try
    {
        id handle = objcInvoke(w_appViewController, @"sceneHandle");
        Class layoutClass = objc_getClass("SBMainDisplaySceneLayoutViewController");
        if (!RESPONDS(layoutClass, @"mainDisplaySceneLayoutViewController"))
        {
            return;
        }
        id layout = objcInvoke(layoutClass, @"mainDisplaySceneLayoutViewController");
        for (id controller in objcInvoke(layout, @"appViewControllers"))
        {
            id sceneView = objcInvoke(objcInvoke(controller, @"_applicationSceneViewController"), @"_sceneView");
            if ([objcInvoke(sceneView, @"sceneHandle") isEqual:handle])
            {
                block(sceneView);
            }
        }
    }
    @catch (NSException *e)
    {
        CPELog(@"main screen scene views: %@", e);
    }
}

static void setupTapToExitFullscreen(void)
{
    if (w_testMode)
    {
        return;
    }
    @try
    {
        w_tap = [[UITapGestureRecognizer alloc] initWithTarget:CPEWindowTarget() action:NSSelectorFromString(@"exitFullscreen")];
        [w_tap setNumberOfTapsRequired:2];
        id manager = objcInvoke(objc_getClass("_UISystemGestureManager"), @"sharedInstance");
        id config = RESPONDS(w_root, @"displayConfiguration") ? objcInvoke(w_root, @"displayConfiguration") : nil;
        id identity = RESPONDS(config, @"identity") ? objcInvoke(config, @"identity") : nil;
        if (identity && RESPONDS(manager, @"addGestureRecognizer:toDisplayWithIdentity:"))
        {
            objcInvoke_2(manager, @"addGestureRecognizer:toDisplayWithIdentity:", w_tap, identity);
            w_gestureIdentity = identity;

            // Single tap anywhere: bring the exit button back. Never swallow the app's own touches.
            w_showTap = [[UITapGestureRecognizer alloc] initWithTarget:CPEWindowTarget() action:NSSelectorFromString(@"showControls")];
            [w_showTap setNumberOfTapsRequired:1];
            [w_showTap setCancelsTouchesInView:NO];
            [w_showTap setDelaysTouchesBegan:NO];
            [w_showTap setDelaysTouchesEnded:NO];
            objcInvoke_2(manager, @"addGestureRecognizer:toDisplayWithIdentity:", w_showTap, identity);
        }
        else
        {
            w_tap = nil;
        }
    }
    @catch (NSException *e)
    {
        CPELog(@"setupTapToExitFullscreen: %@", e);
        w_tap = nil;
    }
}

static void resizeApp(int orientation, BOOL fullscreen, BOOL force)
{
    if (!force && orientation == w_orientation && fullscreen == w_fullscreen)
    {
        return;
    }
    @try
    {
        UIView *hostView = nil;
        @try
        {
            id sceneView = getIvar(getIvar(w_appViewController, @"_deviceAppViewController"), @"_sceneView");
            hostView = getIvar(sceneView, @"_sceneContentContainerView");
        }
        @catch (NSException *e)
        {
            CPELog(@"_sceneContentContainerView lookup failed: %@", e);
        }

        CGSize canvas = [w_canvas bounds].size;
        CGFloat dockWidth = fullscreen ? 0 : CARPLAY_DOCK_WIDTH;
        CGSize display = CGSizeMake(canvas.width - dockWidth, canvas.height);
        CGSize app = sizeForOrientation([UIScreen mainScreen], orientation);

        CGFloat sx = display.width / app.width, sy = display.height / app.height;
        BOOL portrait = UIInterfaceOrientationIsPortrait((UIInterfaceOrientation)orientation);
        if (portrait || CPEScaleMode() == CRScaleModeFill)
        {
            CGFloat s = portrait ? MIN(sx, sy) : MAX(sx, sy);
            sx = sy = s;
        }
        else if (CPEScaleMode() == CRScaleModeVideo)
        {
            // A 16:9 video is fitted to the phone's height with bars at the sides; zoom until it reaches the car screen's edges
            CGFloat videoWidth = MIN(app.width, app.height * 16.0 / 9.0);
            sx = sy = MAX(display.width / videoWidth, display.height / app.height);
        }

        // The app view keeps the app's own point size; one transform scales it into the display,
        // centred. (Scaling the inner host view drifted off-centre on small screens like the EV9's 640x240.)
        [hostView setTransform:CGAffineTransformIdentity];
        UIView *appView = [w_appViewController view];
        [appView setTransform:CGAffineTransformIdentity];
        [appView setBounds:CGRectMake(0, 0, app.width, app.height)];
        [appView setCenter:CGPointMake(display.width / 2, display.height / 2)];
        [appView setTransform:CGAffineTransformMakeScale(sx, sy)];

        BOOL right = useRightHandDock();
        [w_container setFrame:CGRectMake(right ? 0 : dockWidth, 0, display.width, display.height)];
        [w_launchImage setFrame:[w_container bounds]];
        [w_dock setAlpha:fullscreen ? 0 : 1];
        if (!fullscreen)
        {
            w_hideGeneration++;
            [w_exitButton setAlpha:0];
        }
        [w_canvas bringSubviewToFront:w_dock];
        [w_canvas bringSubviewToFront:w_exitButton];

        w_orientation = orientation;
        w_fullscreen = fullscreen;
        if (fullscreen)
        {
            dispatch_async(dispatch_get_main_queue(), CPE_HEAP(^{ showExitButtonBriefly(); }));
        }
        CPELog(@"Resized: orientation=%d fullscreen=%d canvas=%@ app=%@ scale=(%.3f, %.3f) hostView=%@", orientation, fullscreen, NSStringFromCGSize(canvas), NSStringFromCGSize(app), sx, sy, hostView ? @"yes" : @"NO");
    }
    @catch (NSException *e)
    {
        CPELog(@"resizeApp failed: %@", e);
    }
}

static void retireAppViewController(void)
{
    if (!w_appViewController)
    {
        return;
    }
    @try
    {
        if (RESPONDS(w_appViewController, @"_destroySceneViewController"))
        {
            objcInvoke(w_appViewController, @"_destroySceneViewController");
        }
    }
    @catch (NSException *e)
    {
        CPELog(@"_destroySceneViewController: %@", e);
    }
    @try
    {
        [[w_appViewController view] removeFromSuperview];
    }
    @catch (NSException *e) {}
    if (!w_retiredControllers)
    {
        w_retiredControllers = [NSMutableArray array];
    }
    [w_retiredControllers addObject:w_appViewController];
    CPELog(@"Retired app view controller (%lu kept alive)", (unsigned long)[w_retiredControllers count]);
}

static long long currentAppOrientation(void)
{
    @try
    {
        id scene = objcInvoke(objcInvoke(w_appViewController, @"sceneHandle"), @"sceneIfExists");
        id clientSettings = RESPONDS(scene, @"clientSettings") ? objcInvoke(scene, @"clientSettings") : nil;
        if (RESPONDS(clientSettings, @"interfaceOrientation"))
        {
            return objcInvokeT(clientSettings, @"interfaceOrientation", long long);
        }
    }
    @catch (NSException *e) {}
    return 0;
}

static void stopOrientationPolling(void)
{
    if (w_pollTimer)
    {
        dispatch_source_cancel(w_pollTimer);
        w_pollTimer = nil;
    }
}

static void startOrientationPolling(void)
{
    stopOrientationPolling();
    w_pollTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(w_pollTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), (uint64_t)(0.2 * NSEC_PER_SEC), (uint64_t)(0.05 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(w_pollTimer, ^{
        if (!w_active || w_dismissing)
        {
            return;
        }
        long long actual = currentAppOrientation();
        if (actual >= 1 && actual <= 4 && actual != w_orientation)
        {
            CPELog(@"App orientation is now %lld", actual);
            // Hide the half-rotated frames, resize, then resize once more after the app has settled
            UIView *appView = [w_appViewController view];
            [appView setAlpha:0];
            resizeApp((int)actual, w_fullscreen, YES);
            int settled = (int)actual;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), CPE_HEAP(^{
                if (!w_active || w_dismissing)
                {
                    return;
                }
                if (w_orientation == settled)
                {
                    resizeApp(settled, w_fullscreen, YES);
                }
                [UIView animateWithDuration:0.2 animations:CPE_HEAP(^{ [[w_appViewController view] setAlpha:1]; })];
            }));
        }
    });
    dispatch_resume(w_pollTimer);
}

static void resetState(void)
{
    stopOrientationPolling();
    retireAppViewController();
    [w_root setHidden:YES];
    w_root = nil; w_canvas = nil; w_dock = nil; w_exitButton = nil; w_container = nil; w_launchImage = nil;
    w_appViewController = nil; w_sceneMonitor = nil; w_application = nil; w_sessionStatus = nil;
    w_tap = nil; w_showTap = nil; w_gestureIdentity = nil;
    w_active = NO;
    w_dismissing = NO;
}

#pragma mark - Public

void CPEWindowLaunch(NSString *bundleID)
{
    CPEPrefsReload();
    w_testMode = CPETestOnMainScreen();
    w_observers = [NSMutableArray array];
    w_orientation = UIInterfaceOrientationLandscapeRight;
    w_fullscreen = NO;
    w_dismissing = NO;
    CPELog(@"Launching %@ (testOnMainScreen=%d)", bundleID, w_testMode);

    @try
    {
        @try
        {
            id session = [objc_getClass("CARSessionStatus") alloc];
            if (RESPONDS(session, @"initForCarPlayShell"))
            {
                w_sessionStatus = objcInvoke(session, @"initForCarPlayShell");
            }
        }
        @catch (NSException *e)
        {
            CPELog(@"CARSessionStatus unavailable: %@", e);
        }

        w_application = objcInvoke_1(objcInvoke(objc_getClass("SBApplicationController"), @"sharedInstance"), @"applicationWithBundleIdentifier:", bundleID);
        assertGotExpectedObject(w_application, @"SBApplication");

        createRootWindow();
        CPELog(@"Root window created: %@ canvas=%@", w_root, NSStringFromCGRect([w_canvas bounds]));

        setupWallpaper();
        setupDock();
        setupLiveAppView();

        CGRect bounds = [w_canvas bounds];
        w_container = [[UIView alloc] initWithFrame:CGRectMake(CARPLAY_DOCK_WIDTH, 0, bounds.size.width - CARPLAY_DOCK_WIDTH, bounds.size.height)];
        [w_container setBackgroundColor:[UIColor clearColor]];
        [w_container setClipsToBounds:YES];
        [w_canvas addSubview:w_container];

        setupLaunchImage();
        [w_container addSubview:[w_appViewController view]];
        w_active = YES;
        resizeApp(w_orientation, CPEStartFullscreen(), YES);
    }
    @catch (NSException *exception)
    {
        [gLockAssertionIdentifiers removeObject:bundleID];
        resetState();
        @throw;
    }

    [w_root setAlpha:0];
    [w_root setHidden:NO];
    if (!w_testMode)
    {
        CPESetScreenBlanked(0);
    }
    [UIView animateWithDuration:0.6 animations:CPE_HEAP(^{ [w_root setAlpha:1]; })];

    if (!w_testMode)
    {
        forEachMainScreenSceneViewOfHostedApp(^(id sceneView) {
            if (RESPONDS(sceneView, @"cpe_drawCarplayPlaceholder"))
            {
                objcInvoke(sceneView, @"cpe_drawCarplayPlaceholder");
            }
        });
    }

    id observer = [DistCenter() addObserverForName:PREFERENCES_CHANGED_NOTIFICATION object:nil queue:[NSOperationQueue mainQueue] usingBlock:CPE_HEAP(^(NSNotification *note) {
        if (!w_active)
        {
            return;
        }
        CPEPrefsReload();
        setupDock();
        resizeApp(w_orientation, w_fullscreen, YES);
    })];
    [w_observers addObject:observer];

    setupTapToExitFullscreen();
    startOrientationPolling();
    CPELog(@"CarPlay window ready");
}

void CPEWindowDismiss(void)
{
    if (!w_active || w_dismissing)
    {
        return;
    }
    w_dismissing = YES;
    stopOrientationPolling();
    CPELog(@"Dismissing CarPlay window");

    @try { objcInvoke(w_sceneMonitor, @"invalidate"); } @catch (NSException *e) {}
    for (id observer in w_observers)
    {
        [DistCenter() removeObserver:observer];
    }
    [w_observers removeAllObjects];

    @try
    {
        if (w_tap && w_gestureIdentity)
        {
            id manager = objcInvoke(objc_getClass("_UISystemGestureManager"), @"sharedInstance");
            objcInvoke_2(manager, @"removeGestureRecognizer:fromDisplayWithIdentity:", w_tap, w_gestureIdentity);
            if (w_showTap)
            {
                objcInvoke_2(manager, @"removeGestureRecognizer:fromDisplayWithIdentity:", w_showTap, w_gestureIdentity);
            }
        }
    }
    @catch (NSException *e) {}

    void (^cleanup)(void) = CPE_HEAP(^{
        NSString *hostedID = hostedBundleID();
        @try
        {
            [DistCenter() postNotificationName:ORIENTATION_NOTIFICATION object:hostedID userInfo:@{@"orientation": @(-1)}];
            [w_root setHidden:YES];
            @try { ((void (*)(id, SEL, long long))objc_msgSend)(w_appViewController, NSSelectorFromString(@"_setCurrentMode:"), 0); }
            @catch (NSException *e) { CPELog(@"_setCurrentMode: %@", e); }

            forEachMainScreenSceneViewOfHostedApp(^(id sceneView) {
                ((void (*)(id, SEL, long long, id, id))objc_msgSend)(sceneView, NSSelectorFromString(@"setDisplayMode:animationFactory:completion:"), 4, nil, nil);
            });

            if (hostedID)
            {
                [gLockAssertionIdentifiers removeObject:hostedID];
            }
            id sharedApp = [UIApplication sharedApplication];
            id appScene = objcInvoke(objcInvoke(w_appViewController, @"sceneHandle"), @"sceneIfExists");
            if (appScene)
            {
                id frontmost = RESPONDS(sharedApp, @"_accessibilityFrontMostApplication") ? objcInvoke(sharedApp, @"_accessibilityFrontMostApplication") : nil;
                BOOL onMainScreen = frontmost && [objcInvoke(frontmost, @"bundleIdentifier") isEqualToString:hostedID];
                if (!onMainScreen && RESPONDS(appScene, @"updateSettingsWithBlock:"))
                {
                    void (^block)(id) = CPE_HEAP(^(id settings) {
                        if (RESPONDS(settings, @"setForeground:"))
                        {
                            ((void (*)(id, SEL, BOOL))objc_msgSend)(settings, NSSelectorFromString(@"setForeground:"), NO);
                        }
                    });
                    objcInvoke_1(appScene, @"updateSettingsWithBlock:", block);
                }
            }

            if (!w_testMode && RESPONDS(sharedApp, @"isLocked") && objcInvokeT(sharedApp, @"isLocked", BOOL))
            {
                void *getBacklight = dlsym(RTLD_DEFAULT, "BKSHIDServicesGetBacklightFactor");
                if (getBacklight && ((float (*)(void))getBacklight)() < 0.2)
                {
                    CPESetScreenBlanked(1);
                }
            }
        }
        @catch (NSException *e)
        {
            CPELog(@"dismiss cleanup: %@", e);
        }
        resetState();
    });

    [UIView animateWithDuration:0.4 animations:CPE_HEAP(^{ [w_root setAlpha:0]; }) completion:CPE_HEAP(^(BOOL finished) { cleanup(); })];
}
