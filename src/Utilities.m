#import "common.h"
#import <substrate.h>
#import <mach-o/dyld.h>

static NSString *CPELogPath(void)
{
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *proc = [[NSProcessInfo processInfo] processName] ?: @"unknown";
        path = [CPE_LOG_DIR stringByAppendingPathComponent:[proc stringByAppendingString:@".log"]];
        [[NSFileManager defaultManager] createDirectoryAtPath:CPE_LOG_DIR withIntermediateDirectories:YES attributes:nil error:nil];
    });
    return path;
}

void CPELog(NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSLog(@"[CarScreenPlus] %@", message);

    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.carplayenable17.log", DISPATCH_QUEUE_SERIAL);
    });

    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    [formatter setDateFormat:@"MM-dd HH:mm:ss"];
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [formatter stringFromDate:[NSDate date]], message];

    dispatch_async(queue, ^{
        NSString *path = CPELogPath();
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:path])
        {
            [fm createFileAtPath:path contents:nil attributes:nil];
        }
        // Keep the log small
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if ([attrs fileSize] > 400 * 1024)
        {
            NSData *data = [NSData dataWithContentsOfFile:path];
            NSData *tail = [data subdataWithRange:NSMakeRange([data length] - 100 * 1024, 100 * 1024)];
            [tail writeToFile:path atomically:YES];
        }
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
        [handle seekToEndOfFile];
        [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [handle closeFile];
    });
}

Class CPEFirstClass(NSArray<NSString *> *names)
{
    for (NSString *name in names)
    {
        Class cls = objc_getClass([name UTF8String]);
        if (cls)
        {
            return cls;
        }
    }
    return nil;
}

BOOL CPEHookInstance(Class cls, NSString *selector, void *replacement, void **original)
{
    SEL sel = NSSelectorFromString(selector);
    if (!cls)
    {
        CPELog(@"HOOK SKIP (no class) -%@", selector);
        return NO;
    }
    if (!class_getInstanceMethod(cls, sel))
    {
        CPELog(@"HOOK SKIP (no method) -[%s %@]", class_getName(cls), selector);
        return NO;
    }
    MSHookMessageEx(cls, sel, (IMP)replacement, (IMP *)original);
    CPELog(@"HOOK OK -[%s %@]", class_getName(cls), selector);
    return YES;
}

BOOL CPEHookClassMethod(Class cls, NSString *selector, void *replacement, void **original)
{
    if (!cls)
    {
        CPELog(@"HOOK SKIP (no class) +%@", selector);
        return NO;
    }
    SEL sel = NSSelectorFromString(selector);
    if (!class_getClassMethod(cls, sel))
    {
        CPELog(@"HOOK SKIP (no method) +[%s %@]", class_getName(cls), selector);
        return NO;
    }
    MSHookMessageEx(object_getClass(cls), sel, (IMP)replacement, (IMP *)original);
    CPELog(@"HOOK OK +[%s %@]", class_getName(cls), selector);
    return YES;
}

static void CPEDumpMethods(NSString *className, NSArray<NSString *> *interesting)
{
    Class cls = objc_getClass([className UTF8String]);
    if (!cls)
    {
        CPELog(@"  [class] %@ : MISSING", className);
        return;
    }
    CPELog(@"  [class] %@ : present (image %s)", className, class_getImageName(cls) ?: "?");

    for (int pass = 0; pass < 2; pass++)
    {
        Class target = (pass == 0) ? cls : object_getClass(cls);
        unsigned int count = 0;
        Method *methods = class_copyMethodList(target, &count);
        NSMutableArray *matched = [NSMutableArray array];
        for (unsigned int i = 0; i < count; i++)
        {
            NSString *name = NSStringFromSelector(method_getName(methods[i]));
            for (NSString *keyword in interesting)
            {
                if ([name rangeOfString:keyword options:NSCaseInsensitiveSearch].location != NSNotFound)
                {
                    [matched addObject:name];
                    break;
                }
            }
        }
        free(methods);
        if ([matched count])
        {
            CPELog(@"    %@ %@", (pass == 0) ? @"-" : @"+", [matched componentsJoinedByString:@" | "]);
        }
    }
}

void CPEDumpDiagnostics(NSString *processTag)
{
    CPELog(@"===== %@ diagnostics (iOS %@, %@) =====", processTag, [[UIDevice currentDevice] systemVersion], [[NSBundle mainBundle] bundleIdentifier]);

    NSDictionary<NSString *, NSArray *> *targets = nil;
    if ([processTag isEqualToString:@"CarPlay"])
    {
        targets = @{
            @"CARApplication": @[@"Library", @"launch"],
            @"DBApplication": @[@"Library", @"launch"],
            @"CARApplicationLaunchInfo": @[@"launchInfo"],
            @"DBApplicationLaunchInfo": @[@"launchInfo"],
            @"CARAppDockViewController": @[@"dock", @"refresh"],
            @"DBAppDockViewController": @[@"dock", @"refresh", @"pressed"],
            @"_CARDashboardHomeViewController": @[@"init", @"library", @"refresh"],
            @"DBDashboardHomeViewController": @[@"init", @"library", @"refresh", @"launch", @"icon"],
            @"CARIconView": @[@"init"],
            @"DBIconView": @[@"init"],
            @"CARApplicationInfo": @[@"declaration", @"tags"],
            @"DBApplicationInfo": @[@"declaration", @"tags", @"init"],
            @"DBDashboard": @[@"handleEvent", @"scene", @"launch", @"open", @"activate"],
            @"DBEvent": @[@"event"],
            @"CRCarPlayAppDeclaration": @[@"set"],
            @"FBSApplicationLibraryConfiguration": @[@"set"],
            @"FBSApplicationLibrary": @[@"init", @"installed", @"add"],
        };
        CPELog(@"  UIApplication class: %s", class_getName([[UIApplication sharedApplication] class] ?: [NSObject class]));
        Class appClass = NSClassFromString(@"DBApplication") ?: NSClassFromString(@"CARApplication");
        if (!appClass)
        {
            // Principal class of the CarPlay process
            NSString *principal = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSPrincipalClass"];
            CPELog(@"  NSPrincipalClass: %@", principal);
        }
    }
    else
    {
        targets = @{
            @"SBAppViewController": @[@"init", @"scene", @"mode", @"transaction"],
            @"SBApplicationSceneHandleRequest": @[@"request"],
            @"SBSceneManagerCoordinator": @[@"manager"],
            @"SBMainDisplaySceneManager": @[@"sceneIdentity", @"fetchOrCreate", @"layoutState", @"displayIdentity"],
            @"SBSceneManager": @[@"sceneIdentity", @"SceneHandle", @"displayIdentity"],
            @"SBDeviceApplicationSceneHandle": @[@"identifier", @"scene"],
            @"SBApplicationSceneHandle": @[@"identifier", @"sceneIfExists"],
            @"SBDeviceApplicationSceneEntity": @[@"init"],
            @"SBDeviceApplicationSceneView": @[@"displayMode", @"sceneHandle", @"background"],
            @"SBApplicationSceneView": @[@"AnimationFactory"],
            @"SBSceneView": @[@"referenceSize", @"displayMode"],
            @"SBSuspendedUnderLockManager": @[@"background"],
            @"SBMainSwitcherViewController": @[@"Orientation"],
            @"SBMainDisplaySceneLayoutViewController": @[@"mainDisplay", @"appViewControllers"],
            @"FBScene": @[@"updateSettings", @"client"],
            @"FBSceneMonitor": @[@"init"],
            @"FBSDisplayConfiguration": @[@"initWith"],
            @"UIRootSceneWindow": @[@"init"],
            @"UIScreen": @[@"car", @"displayConfiguration", @"displayIdentity"],
            @"AVExternalDevice": @[@"CarPlay", @"screenIDs"],
            @"CARSessionStatus": @[@"init", @"session"],
            @"_UISystemGestureManager": @[@"GestureRecognizer"],
            @"CRSUIWallpaperPreferences": @[@"wallpaper"],
            @"XBApplicationSnapshotManifest": @[@"init", @"snapshot"],
            @"SBApplication": @[@"snapshot"],
        };
        void *blank = dlsym(RTLD_DEFAULT, "BKSDisplayServicesSetScreenBlanked");
        CPELog(@"  BKSDisplayServicesSetScreenBlanked: %@", blank ? @"present" : @"MISSING");
    }

    for (NSString *className in [[targets allKeys] sortedArrayUsingSelector:@selector(compare:)])
    {
        @try
        {
            CPEDumpMethods(className, targets[className]);
        }
        @catch (NSException *e)
        {
            CPELog(@"  dump failed for %@: %@", className, e);
        }
    }
    CPELog(@"===== end diagnostics =====");
}
