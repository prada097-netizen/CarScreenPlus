#import "common.h"

void CPEInitSpringBoardHooks(void);
void CPEInitCarPlayHooks(void);
void CPEInitAppHooks(void);

__attribute__((constructor)) static void CarScreenPlusInit(void)
{
    @autoreleasepool
    {
        if ([[[UIDevice currentDevice] systemVersion] compare:@"15.0" options:NSNumericSearch] == NSOrderedAscending)
        {
            return;
        }

        NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
        NSString *bundlePath = [[NSBundle mainBundle] bundlePath];

        if ([bundleID isEqualToString:@"com.apple.springboard"])
        {
            CPELog(@"Loaded into SpringBoard");
            CPEInitSpringBoardHooks();
            // On some iOS versions the CarPlay dashboard may live inside SpringBoard
            if (objc_getClass("DBDashboardHomeViewController") || objc_getClass("_CARDashboardHomeViewController"))
            {
                CPELog(@"Dashboard classes found inside SpringBoard");
                CPEInitCarPlayHooks();
            }
        }
        else if ([bundleID isEqualToString:@"com.apple.CarPlayApp"])
        {
            CPELog(@"Loaded into CarPlay");
            CPEInitCarPlayHooks();
        }
        else if ([bundlePath hasSuffix:@".app"] && ![bundleID hasPrefix:@"com.apple."] && ([bundlePath containsString:@"/Bundle/Application/"] || [bundlePath containsString:@"/jb/"]))
        {
            CPEInitAppHooks();
        }
    }
}
