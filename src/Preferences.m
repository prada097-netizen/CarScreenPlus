#import "common.h"

static NSDictionary *gPrefs;

void CPEPrefsReload(void)
{
    NSDictionary *prefs = [[NSDictionary alloc] initWithContentsOfFile:PREFERENCES_PLIST_PATH];
    gPrefs = prefs ?: @{};
}

static id prefValue(NSString *key, id fallback)
{
    if (!gPrefs)
    {
        CPEPrefsReload();
    }
    return [gPrefs objectForKey:key] ?: fallback;
}

void CPEPrefsSet(NSString *key, id value)
{
    if (!gPrefs)
    {
        CPEPrefsReload();
    }
    NSMutableDictionary *copy = [gPrefs mutableCopy];
    copy[key] = value;
    gPrefs = copy;
    [gPrefs writeToFile:PREFERENCES_PLIST_PATH atomically:YES];
}

NSArray *CPEExcludedApps(void)
{
    return prefValue(@"excludedApps", @[@"com.netflix.Netflix", @"com.hulu.plus", @"com.amazon.aiv.AIVApp"]);
}

CRDockAlignment CPEDockAlignment(void)
{
    return (CRDockAlignment)[prefValue(@"dockAlignment", @(CRDockAlignmentAuto)) integerValue];
}

CRScaleMode CPEScaleMode(void)
{
    return (CRScaleMode)[prefValue(@"scaleMode", @(CRScaleModeStretch)) integerValue];
}

BOOL CPEStartFullscreen(void)
{
    return [prefValue(@"startFullscreen", @YES) boolValue];
}

BOOL CPETestOnMainScreen(void)
{
    return [prefValue(@"testOnMainScreen", @NO) boolValue];
}

void CPEAddMethod(Class cls, NSString *selector, void *imp, const char *types)
{
    SEL sel = NSSelectorFromString(selector);
    if (!class_addMethod(cls, sel, (IMP)imp, types))
    {
        class_replaceMethod(cls, sel, (IMP)imp, types);
    }
}
