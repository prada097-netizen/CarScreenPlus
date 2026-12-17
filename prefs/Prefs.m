// Settings pane for CarScreenPlus.
// No @implementation blocks: the controller classes are created at runtime when this bundle loads,
// because iOS 17 rejects unsigned Objective-C class metadata from the Linux toolchain.
#import "../src/common.h"

void CPELog(NSString *format, ...) {}   // the settings bundle doesn't log

// Donation links shown under "Support". Each entry: @[title, url]. Filled in from DonateLinks.h at build time.
#import "DonateLinks.h"
static NSArray *donateLinks(void)
{
    return WD_DONATE_LINKS;
}

typedef NS_ENUM(NSInteger, CPESection) {
    CPESectionLaunch = 0,
    CPESectionScale,
    CPESectionOptions,
    CPESectionDock,
    CPESectionDiagnostics,
    CPESectionSupport,
    CPESectionCount,
};

typedef NS_ENUM(NSInteger, CPEAppListMode) {
    CPEAppListModeLaunch = 0,
    CPEAppListModeDashboard,
};

static Class gRootClass, gRootSuper, gListClass;
static char kTableKey, kAppListKey, kModeKey;

static void postPrefsChanged(NSString *what)
{
    [DistCenter() postNotification:[NSNotification notificationWithName:PREFERENCES_CHANGED_NOTIFICATION object:what]];
}

static void requestAppList(void)
{
    [DistCenter() postNotification:[NSNotification notificationWithName:PREFERENCES_APP_DATA_NOTIFICATION object:kPrefsAppDataRequesting]];
}

static void showMessage(UIViewController *vc, NSString *title, NSString *message)
{
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:CPE_L(@"확인", @"OK") style:UIAlertActionStyleDefault handler:nil]];
    [vc presentViewController:alert animated:YES completion:nil];
}

static UITableView *tableOf(id self) { return objc_getAssociatedObject(self, &kTableKey); }
static NSArray *appListOf(id self) { return objc_getAssociatedObject(self, &kAppListKey); }

static UIViewController *makeAppList(NSArray *apps, CPEAppListMode mode);

#pragma mark - Root controller

static void root_viewDidLoad(id self, SEL _cmd)
{
    struct objc_super sup = { self, gRootSuper };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, _cmd);

    UIViewController *vc = self;
    [vc setTitle:@"CarScreen+"];
    UITableView *table = [[UITableView alloc] initWithFrame:[[vc view] bounds] style:UITableViewStyleInsetGrouped];
    [table setAutoresizingMask:UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight];
    [table setDelegate:(id)self];
    [table setDataSource:(id)self];
    [[vc view] addSubview:table];
    objc_setAssociatedObject(self, &kTableKey, table, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Settings can't list installed apps itself; SpringBoard sends the list
    __weak id weakSelf = self;
    id observer = [DistCenter() addObserverForName:PREFERENCES_APP_DATA_NOTIFICATION object:kPrefsAppDataReceiving queue:[NSOperationQueue mainQueue] usingBlock:CPE_HEAP(^(NSNotification *note) {
        NSArray *list = [note userInfo][@"appList"];
        id strongSelf = weakSelf;
        if (list && strongSelf)
        {
            NSSortDescriptor *byName = [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES selector:@selector(localizedCaseInsensitiveCompare:)];
            objc_setAssociatedObject(strongSelf, &kAppListKey, [list sortedArrayUsingDescriptors:@[byName]], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    })];
    objc_setAssociatedObject(self, &kModeKey, observer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    requestAppList();
}

static void root_viewWillAppear(id self, SEL _cmd, BOOL animated)
{
    struct objc_super sup = { self, gRootSuper };
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, _cmd, animated);
    CPEPrefsReload();
    [tableOf(self) reloadData];
}

static NSInteger root_numberOfSections(id self, SEL _cmd, UITableView *tv)
{
    return CPESectionCount;
}

static NSInteger root_numberOfRows(id self, SEL _cmd, UITableView *tv, NSInteger section)
{
    switch (section)
    {
        case CPESectionLaunch: return 2;
        case CPESectionScale: return 3;
        case CPESectionOptions: return 2;
        case CPESectionDock: return 3;
        case CPESectionDiagnostics: return 2;
        case CPESectionSupport: return (NSInteger)[donateLinks() count];
    }
    return 0;
}

static NSString *root_header(id self, SEL _cmd, UITableView *tv, NSInteger section)
{
    switch (section)
    {
        case CPESectionLaunch: return CPE_L(@"앱", @"Apps");
        case CPESectionScale: return CPE_L(@"화면 맞춤", @"Screen Fit");
        case CPESectionOptions: return CPE_L(@"옵션", @"Options");
        case CPESectionDock: return CPE_L(@"버튼 막대 위치", @"Button Bar Position");
        case CPESectionDiagnostics: return CPE_L(@"진단", @"Diagnostics");
        case CPESectionSupport: return [donateLinks() count] ? CPE_L(@"후원", @"Support") : nil;
    }
    return nil;
}

static NSString *root_footer(id self, SEL _cmd, UITableView *tv, NSInteger section)
{
    switch (section)
    {
        case CPESectionLaunch: return CPE_L(@"CarPlay 홈 화면 아이콘이 안 보이면 '지금 CarPlay로 실행'에서 바로 띄울 수 있습니다.", @"If an app icon doesn't show on the CarPlay home screen, open it directly from 'Launch on CarPlay Now'.");
        case CPESectionScale: return CPE_L(@"늘리기: 화면을 꽉 채우고 옆으로 늘어납니다 (원래 CarPlayEnable 방식). 채우기: 비율을 유지하고 위아래가 잘립니다. 영상 꽉 채우기: 16:9 영상의 좌우 여백까지 없애고, 위아래가 많이 잘립니다.", @"Stretch: fills the screen and stretches sideways (original CarPlayEnable behavior). Fill: keeps the aspect ratio and crops the top and bottom. Video Fill: removes the side bars of 16:9 video too, cropping more of the top and bottom.");
        case CPESectionOptions: return CPE_L(@"테스트 모드를 켜면 CarPlay 대신 폰 화면에 가로로 띄웁니다. 전체 화면에서는 모서리의 작은 버튼으로 버튼 막대를 다시 불러옵니다.", @"Test mode shows the app sideways on the phone instead of CarPlay. In full screen, tap the small corner button to bring back the button bar.");
        case CPESectionDiagnostics: return CPE_L(@"문제가 있으면 '진단 로그 복사'를 누른 뒤 붙여넣어 보내주세요.\n\n원본: CarPlayEnable by Ethan Arbuckle (Apache 2.0)", @"Having trouble? Tap 'Copy Diagnostic Log' and paste it into a GitHub issue.\n\nBased on CarPlayEnable by Ethan Arbuckle (Apache 2.0)");
        case CPESectionSupport: return [donateLinks() count] ? CPE_L(@"CarScreen+는 무료입니다. 도움이 되셨다면 후원해 주세요. 운전 중에는 영상을 보지 마세요.", @"CarScreen+ is free. If it helps you, please consider supporting it. Never watch video while driving.") : nil;
    }
    return nil;
}

static UITableViewCell *root_cell(id self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath)
{
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    switch (indexPath.section)
    {
        case CPESectionLaunch:
            [[cell textLabel] setText:(indexPath.row == 0) ? CPE_L(@"지금 CarPlay로 실행", @"Launch on CarPlay Now") : CPE_L(@"CarPlay 홈 화면에 표시할 앱", @"Apps on CarPlay Home Screen")];
            [cell setAccessoryType:UITableViewCellAccessoryDisclosureIndicator];
            break;
        case CPESectionScale:
            [[cell textLabel] setText:@[ CPE_L(@"늘리기 (꽉 채움)", @"Stretch (fill completely)"), CPE_L(@"채우기 (비율 유지, 잘림)", @"Fill (keep ratio, crop)"), CPE_L(@"영상 꽉 채우기 (16:9 영상 좌우 끝까지)", @"Video Fill (16:9 video edge to edge)") ][indexPath.row]];
            [cell setAccessoryType:(CPEScaleMode() == indexPath.row) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone];
            break;
        case CPESectionOptions:
        {
            UISwitch *toggle = [[UISwitch alloc] initWithFrame:CGRectZero];
            [toggle setTag:indexPath.row];
            [toggle addTarget:self action:NSSelectorFromString(@"optionSwitchChanged:") forControlEvents:UIControlEventValueChanged];
            if (indexPath.row == 0)
            {
                [[cell textLabel] setText:CPE_L(@"전체 화면으로 시작", @"Start in Full Screen")];
                [toggle setOn:CPEStartFullscreen()];
            }
            else
            {
                [[cell textLabel] setText:CPE_L(@"테스트 모드 (폰 화면에 띄우기)", @"Test Mode (show on phone)")];
                [toggle setOn:CPETestOnMainScreen()];
            }
            [cell setAccessoryView:toggle];
            [cell setSelectionStyle:UITableViewCellSelectionStyleNone];
            break;
        }
        case CPESectionDock:
        {
            NSArray *titles = @[CPE_L(@"왼쪽", @"Left"), CPE_L(@"오른쪽", @"Right"), CPE_L(@"자동", @"Auto")];
            [[cell textLabel] setText:titles[indexPath.row]];
            [cell setAccessoryType:(CPEDockAlignment() == indexPath.row) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone];
            break;
        }
        case CPESectionDiagnostics:
            [[cell textLabel] setText:(indexPath.row == 0) ? CPE_L(@"진단 로그 복사", @"Copy Diagnostic Log") : CPE_L(@"로그 지우기", @"Clear Logs")];
            [[cell textLabel] setTextColor:[UIColor systemBlueColor]];
            break;
        case CPESectionSupport:
            [[cell textLabel] setText:donateLinks()[indexPath.row][0]];
            [[cell textLabel] setTextColor:[UIColor systemBlueColor]];
            [cell setAccessoryType:UITableViewCellAccessoryDisclosureIndicator];
            break;
    }
    return cell;
}

static void root_switchChanged(id self, SEL _cmd, UISwitch *sender)
{
    NSString *key = (sender.tag == 0) ? @"startFullscreen" : @"testOnMainScreen";
    CPEPrefsSet(key, @(sender.isOn));
    postPrefsChanged(key);
}

static void copyLogs(UIViewController *vc)
{
    NSMutableString *all = [NSMutableString string];
    [all appendFormat:@"CarScreen+ 1.0.3 / iOS %@ / %@\n", [[UIDevice currentDevice] systemVersion], [[UIDevice currentDevice] model]];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *files = [[fm contentsOfDirectoryAtPath:CPE_LOG_DIR error:nil] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *file in files)
    {
        NSString *contents = [NSString stringWithContentsOfFile:[CPE_LOG_DIR stringByAppendingPathComponent:file] encoding:NSUTF8StringEncoding error:nil];
        if (contents)
        {
            if ([contents length] > 40000)
            {
                contents = [contents substringFromIndex:[contents length] - 40000];
            }
            [all appendFormat:@"\n##### %@ #####\n%@", file, contents];
        }
    }
    if ([files count] == 0)
    {
        [all appendString:CPE_L(@"\n(로그 없음 - 설치 후 Userspace 재시작을 했는지 확인)", @"\n(no logs - did you do a userspace reboot after installing?)")];
    }
    [[UIPasteboard generalPasteboard] setString:all];
    showMessage(vc, CPE_L(@"복사됨", @"Copied"), [NSString stringWithFormat:CPE_L(@"로그 %lu개를 복사했습니다. 채팅에 붙여넣어 주세요.", @"Copied %lu log file(s). Paste them into your report."), (unsigned long)[files count]]);
}

static void root_didSelect(id self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath)
{
    [tv deselectRowAtIndexPath:indexPath animated:YES];
    UIViewController *vc = self;
    switch (indexPath.section)
    {
        case CPESectionLaunch:
        {
            NSArray *apps = appListOf(self);
            if (!apps)
            {
                showMessage(vc, nil, CPE_L(@"앱 목록을 불러오는 중입니다. 잠시 후 다시 눌러주세요.", @"Loading the app list. Please try again in a moment."));
                requestAppList();
                return;
            }
            [[vc navigationController] pushViewController:makeAppList(apps, indexPath.row == 0 ? CPEAppListModeLaunch : CPEAppListModeDashboard) animated:YES];
            return;
        }
        case CPESectionScale:
            CPEPrefsSet(@"scaleMode", @(indexPath.row));
            postPrefsChanged(@"scaleMode");
            break;
        case CPESectionDock:
            CPEPrefsSet(@"dockAlignment", @(indexPath.row));
            postPrefsChanged(kPrefsDockAlignmentChanged);
            break;
        case CPESectionDiagnostics:
            if (indexPath.row == 0)
            {
                copyLogs(vc);
            }
            else
            {
                NSFileManager *fm = [NSFileManager defaultManager];
                for (NSString *file in [fm contentsOfDirectoryAtPath:CPE_LOG_DIR error:nil])
                {
                    [fm removeItemAtPath:[CPE_LOG_DIR stringByAppendingPathComponent:file] error:nil];
                }
                showMessage(vc, nil, CPE_L(@"로그를 지웠습니다.", @"Logs cleared."));
            }
            break;
        case CPESectionSupport:
        {
            NSURL *url = [NSURL URLWithString:donateLinks()[indexPath.row][1]];
            if (url)
            {
                [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
            }
            break;
        }
    }
    [tv reloadData];
}

#pragma mark - App list controller

static CPEAppListMode modeOf(id self) { return (CPEAppListMode)[objc_getAssociatedObject(self, &kModeKey) integerValue]; }

static NSInteger list_numberOfRows(id self, SEL _cmd, UITableView *tv, NSInteger section)
{
    return [appListOf(self) count];
}

static NSString *list_footer(id self, SEL _cmd, UITableView *tv, NSInteger section)
{
    if (modeOf(self) == CPEAppListModeLaunch)
    {
        return CPE_L(@"앱을 누르면 CarPlay 화면(테스트 모드면 폰 화면)에 띄웁니다.", @"Tap an app to open it on the CarPlay screen (or on the phone in test mode).");
    }
    return CPE_L(@"체크된 앱이 CarPlay 홈 화면에 나타납니다. 바뀐 내용이 안 보이면 CarPlay를 다시 연결하세요.", @"Checked apps appear on the CarPlay home screen. Reconnect CarPlay if changes don't show up.");
}

static UITableViewCell *list_cell(id self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath)
{
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"app"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"app"];
    NSDictionary *app = appListOf(self)[indexPath.row];
    [[cell textLabel] setText:app[@"name"]];
    UIImage *icon = [UIImage imageWithData:app[@"iconImage"]];
    if (icon)
    {
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(29, 29)];
        icon = [renderer imageWithActions:CPE_HEAP(^(UIGraphicsImageRendererContext *ctx) {
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 29, 29) cornerRadius:6.5] addClip];
            [icon drawInRect:CGRectMake(0, 0, 29, 29)];
        })];
    }
    [[cell imageView] setImage:icon];
    if (modeOf(self) == CPEAppListModeDashboard)
    {
        BOOL enabled = ![CPEExcludedApps() containsObject:app[@"bundleID"]];
        [cell setAccessoryType:enabled ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone];
    }
    else
    {
        [cell setAccessoryType:UITableViewCellAccessoryNone];
    }
    return cell;
}

static void list_didSelect(id self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath)
{
    [tv deselectRowAtIndexPath:indexPath animated:YES];
    NSString *bundleID = appListOf(self)[indexPath.row][@"bundleID"];
    if (modeOf(self) == CPEAppListModeLaunch)
    {
        [DistCenter() postNotificationName:LAUNCH_NOTIFICATION object:nil userInfo:@{@"identifier": bundleID}];
        return;
    }
    NSMutableArray *excluded = [CPEExcludedApps() mutableCopy];
    if ([excluded containsObject:bundleID])
    {
        [excluded removeObject:bundleID];
    }
    else
    {
        [excluded addObject:bundleID];
    }
    CPEPrefsSet(@"excludedApps", excluded);
    postPrefsChanged(kPrefsAppLibraryChanged);
    [tv reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
}

static UIViewController *makeAppList(NSArray *apps, CPEAppListMode mode)
{
    UITableViewController *vc = [(UITableViewController *)[gListClass alloc] initWithStyle:UITableViewStyleInsetGrouped];
    objc_setAssociatedObject(vc, &kAppListKey, apps, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(vc, &kModeKey, @(mode), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [vc setTitle:(mode == CPEAppListModeLaunch) ? CPE_L(@"CarPlay로 실행", @"Launch on CarPlay") : CPE_L(@"홈 화면에 표시할 앱", @"Apps on Home Screen")];
    return vc;
}

#pragma mark - Class registration

__attribute__((constructor)) static void registerPrefsClasses(void)
{
    gRootSuper = objc_getClass("PSViewController") ?: [UIViewController class];
    if (!objc_getClass("CPERootController"))
    {
        Class c = objc_allocateClassPair(gRootSuper, "CPERootController", 0);
        CPEAddMethod(c, @"viewDidLoad", (void *)root_viewDidLoad, "v@:");
        CPEAddMethod(c, @"viewWillAppear:", (void *)root_viewWillAppear, "v@:B");
        CPEAddMethod(c, @"numberOfSectionsInTableView:", (void *)root_numberOfSections, "q@:@");
        CPEAddMethod(c, @"tableView:numberOfRowsInSection:", (void *)root_numberOfRows, "q@:@q");
        CPEAddMethod(c, @"tableView:titleForHeaderInSection:", (void *)root_header, "@@:@q");
        CPEAddMethod(c, @"tableView:titleForFooterInSection:", (void *)root_footer, "@@:@q");
        CPEAddMethod(c, @"tableView:cellForRowAtIndexPath:", (void *)root_cell, "@@:@@");
        CPEAddMethod(c, @"tableView:didSelectRowAtIndexPath:", (void *)root_didSelect, "v@:@@");
        CPEAddMethod(c, @"optionSwitchChanged:", (void *)root_switchChanged, "v@:@");
        Protocol *ds = objc_getProtocol("UITableViewDataSource"), *dg = objc_getProtocol("UITableViewDelegate");
        if (ds) class_addProtocol(c, ds);
        if (dg) class_addProtocol(c, dg);
        objc_registerClassPair(c);
        gRootClass = c;
    }

    if (!objc_getClass("CPE17AppListController"))
    {
        Class c = objc_allocateClassPair([UITableViewController class], "CPE17AppListController", 0);
        CPEAddMethod(c, @"tableView:numberOfRowsInSection:", (void *)list_numberOfRows, "q@:@q");
        CPEAddMethod(c, @"tableView:titleForFooterInSection:", (void *)list_footer, "@@:@q");
        CPEAddMethod(c, @"tableView:cellForRowAtIndexPath:", (void *)list_cell, "@@:@@");
        CPEAddMethod(c, @"tableView:didSelectRowAtIndexPath:", (void *)list_didSelect, "v@:@@");
        objc_registerClassPair(c);
        gListClass = c;
    }
    else
    {
        gListClass = objc_getClass("CPE17AppListController");
    }
}
