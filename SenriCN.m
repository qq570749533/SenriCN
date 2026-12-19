// SenriCN —— Senri 简体中文汉化（运行时字符串替换）
// 目标进程：com.apple.Preferences
//
// 判定方式与上游 Senri_CN.dylib 一致：只翻译“属于 Senri 自己控制器”的文字。
// 上游把 9 个控制器类名 + UIButtonLabel 存在 __cfstring 里做比对，这里用同样的名单，
// 但改用 containsString: 匹配（Swift 运行时类名带模块前缀，
// 形如 SenriPreferencesHook.NotificationDetailListViewController，全等比较永远不命中）。
//
// 不依赖 CydiaSubstrate / Logos，只用 libobjc 的 method_setImplementation，
// 因此 rootless / roothide（/var/jb、.jbroot）下都不会因 substrate 路径不匹配而加载失败。
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "SenriCNStrings.h"

#pragma mark - 词表

// 词表全是 ASCII；先按“含非 ASCII 直接放过”快筛，中文/emoji 一律不进哈希查找
static NSString *SNTranslate(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) return text;
    NSUInteger len = text.length;
    if (len == 0 || len > 120) return text;          // 词表最长 57 字符

    unichar buf[120];
    [text getCharacters:buf range:NSMakeRange(0, len)];
    for (NSUInteger i = 0; i < len; i++) {
        if (buf[i] > 127) return text;                // 非 ASCII，必然不在表里
    }

    static NSCache<NSString *, NSString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 256;
    });

    NSString *hit = [cache objectForKey:text];
    if (hit) return hit;

    NSString *key = text;
    unichar first = buf[0], last = buf[len - 1];
    if (first <= ' ' || last <= ' ') {                // 只有首尾有空白才 trim
        key = [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    key = key.lowercaseString;

    NSDictionary *map = SenriCNMap();
    NSString *out = map[key];

    if (!out) {                                       // "sort by…" / "remove…" 两种省略号写法都认
        NSString *alt = nil;
        if ([key hasSuffix:@"…"]) {
            alt = [[key substringToIndex:key.length - 1] stringByAppendingString:@"..."];
        } else if ([key hasSuffix:@"..."]) {
            alt = [[key substringToIndex:key.length - 3] stringByAppendingString:@"…"];
        }
        if (alt) out = map[alt];
    }
    if (!out) out = text;

    [cache setObject:out forKey:text];
    return out;
}

static NSAttributedString *SNTranslateAttr(NSAttributedString *attr) {
    if (![attr isKindOfClass:[NSAttributedString class]] || attr.length == 0) return attr;
    NSString *translated = SNTranslate(attr.string);
    if (translated == attr.string) return attr;
    NSMutableAttributedString *m = [attr mutableCopy];
    [m replaceCharactersInRange:NSMakeRange(0, m.length) withString:translated];
    return m;
}

#pragma mark - 控制器白名单（与上游 __cfstring 前 9 条完全一致）

static BOOL SNClassNameAllowed(NSString *name) {
    if (name.length == 0) return NO;

    // Swift 类名以模块名开头，模块名本身就是 SenriPreferencesHook，这一条兜住绝大多数情况
    if ([name containsString:@"Senri"]) return YES;

    static NSArray<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[ @"NotificationRecordsViewController",
                   @"NotificationDetailListViewController",
                   @"NotificationBlocklistViewController",
                   @"RNotificationBlocklistViewController",
                   @"SNRNotificationBlocklistViewController",
                   @"ApplicationSelectorViewController",
                   @"ImageViewerController",
                   @"BulletinBoardController",
                   @"PersonalOnboardingController" ];
    });
    for (NSString *n in names) {
        if ([name containsString:n]) return YES;
    }
    return NO;
}

static UIViewController *SNTopVisibleVC(void) {
    if (![NSThread isMainThread]) return nil;
    UIWindow *key = nil, *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) key = w;
            if (!fallback || w.windowLevel > fallback.windowLevel) fallback = w;
        }
    }
    UIViewController *vc = (key ?: fallback).rootViewController;
    UIViewController *prev = nil;
    while (vc && vc != prev) {
        prev = vc;
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UIViewController *v = ((UINavigationController *)vc).visibleViewController;
            if (v && v != vc) { vc = v; continue; }
        }
        if ([vc isKindOfClass:[UITabBarController class]]) {
            UIViewController *v = ((UITabBarController *)vc).selectedViewController;
            if (v && v != vc) { vc = v; continue; }
        }
        if (vc.presentedViewController) { vc = vc.presentedViewController; continue; }
        break;
    }
    return vc;
}

// 控制器是否属于 Senri：先看类名，再看它承载的视图类名 / 直接子视图类名（覆盖 SwiftUI 容器）
static BOOL SNVCAllowed(UIViewController *vc) {
    if (!vc) return NO;

    static char kCacheKey;
    NSNumber *cached = objc_getAssociatedObject(vc, &kCacheKey);
    if (cached && cached.boolValue) return YES;   // 只缓存命中，判否的结果不缓存（页面可能还没建完）

    BOOL ok = NO;
    for (Class cls = [vc class]; cls; cls = class_getSuperclass(cls)) {
        if (SNClassNameAllowed(NSStringFromClass(cls))) { ok = YES; break; }
    }
    if (!ok && vc.isViewLoaded) {
        UIView *root = vc.view;
        if (root && SNClassNameAllowed(NSStringFromClass([root class]))) ok = YES;
        if (!ok && root) {
            for (UIView *sub in root.subviews) {
                if (SNClassNameAllowed(NSStringFromClass([sub class]))) { ok = YES; break; }
            }
        }
    }
    // SwiftUI 托管控制器：自身类名没有线索，交给“当前最上层页面”判断
    if (!ok && [NSStringFromClass([vc class]) containsString:@"HostingController"]) {
        UIViewController *top = SNTopVisibleVC();
        if (top) {
            for (Class cls = [top class]; cls; cls = class_getSuperclass(cls)) {
                if (SNClassNameAllowed(NSStringFromClass(cls))) { ok = YES; break; }
            }
        }
    }

    if (ok) objc_setAssociatedObject(vc, &kCacheKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return ok;
}

// 视图所属页面是否属于 Senri：沿 nextResponder 找到第一个非容器控制器即为结论；
// 完全不在视图层级里（cell 配置阶段）时，退回“当前最上层页面”。
static BOOL SNVCChainAllowed(UIViewController *vc, int depth) {
    if (!vc || depth > 12) return NO;
    if (SNVCAllowed(vc)) return YES;
    if (SNVCChainAllowed(vc.presentingViewController, depth + 1)) return YES;
    if (SNVCChainAllowed(vc.presentedViewController, depth + 1)) return YES;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)vc;
        if (SNVCChainAllowed(nav.visibleViewController, depth + 1)) return YES;
        for (UIViewController *v in nav.viewControllers) if (SNVCChainAllowed(v, depth + 1)) return YES;
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tab = (UITabBarController *)vc;
        if (SNVCChainAllowed(tab.selectedViewController, depth + 1)) return YES;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIViewController *child in vc.childViewControllers) {
        if (SNVCChainAllowed(child, depth + 1)) return YES;
    }
#pragma clang diagnostic pop
    return NO;
}

static BOOL SNVCIsSystemSettings(UIViewController *vc) {
    for (Class cls = [vc class]; cls; cls = class_getSuperclass(cls)) {
        NSString *n = NSStringFromClass(cls);
        if ([n hasPrefix:@"PS"] || [n containsString:@"PreferencesListController"] ||
            [n containsString:@"SettingsListController"]) {
            return YES;
        }
    }
    return NO;
}

// 第三方 tweak 自己的设置控制器：既不是 Senri 页面，也不属于系统设置族（PS* / 系统列表控制器）。
// 例如 MemTrim 的 MTPreferencesController / MTContactController。这类页面一律不翻译、不遍历，
// 避免汉化包误改动别的插件设置页，也避免在别的插件页面上做全窗口递归扫描。
static BOOL SNVCIsThirdPartyTweak(UIViewController *vc) {
    if (!vc) return NO;
    if (SNVCAllowed(vc)) return NO;
    if (SNVCIsSystemSettings(vc)) return NO;
    return YES;
}

// 任意窗口的最上层页面里是否有 Senri（左滑动作的浮层可能挂在一个没有 rootViewController 的独立窗口上，
// responder 链断掉，只能反查全窗口）
static BOOL SNAnyWindowHasSenri(void) {
    if (![NSThread isMainThread]) return NO;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            UIViewController *root = w.rootViewController;
            if (root && SNVCChainAllowed(root, 0)) return YES;
        }
    }
    return NO;
}

static BOOL SNContextAllowed(UIView *view) {
    UIResponder *responder = view;
    int guard = 0;
    UIViewController *firstVC = nil;
    while (responder && guard++ < 64) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            if (!firstVC) firstVC = (UIViewController *)responder;
            if (SNVCChainAllowed((UIViewController *)responder, 0)) return YES;
        }
        responder = [responder nextResponder];
    }
    // 链上能定位到控制器时：系统页拒绝；第三方 tweak 控制器（非 Senri）直接拒绝，
    // 不再反查全窗口 / 最上层页面。那条回退只在链上根本没有控制器（cell 配置阶段、
    // 浮层挂独立窗口）时才需要，避免在别的插件页面上做全窗口递归扫描。
    if (firstVC) {
        if (SNVCIsSystemSettings(firstVC)) return NO;
        if (SNVCIsThirdPartyTweak(firstVC)) return NO;
    }
    if (SNAnyWindowHasSenri()) return YES;
    return SNVCChainAllowed(SNTopVisibleVC(), 0);
}

#pragma mark - Hook 工具

static void SNReplaceInstance(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    if (origOut) *origOut = method_getImplementation(m);
    method_setImplementation(m, newImp);
}

static void SNReplaceClass(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    Method m = class_getClassMethod(cls, sel);
    if (!m) return;
    if (origOut) *origOut = method_getImplementation(m);
    method_setImplementation(m, newImp);
}

#pragma mark - 视图树扫描

static void SNWalkView(UIView *view);

static void SNTranslateLabelsIn(UIView *view) {
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        if (label.attributedText.length) {
            NSAttributedString *attr = SNTranslateAttr(label.attributedText);
            if (attr != label.attributedText) label.attributedText = attr;
        } else {
            NSString *text = SNTranslate(label.text);
            if (text != label.text) label.text = text;
        }
        return;
    }
    if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        NSString *title = [button titleForState:UIControlStateNormal];
        if (title.length) {
            NSString *translated = SNTranslate(title);
            if (translated != title) [button setTitle:translated forState:UIControlStateNormal];
        }
        return;
    }
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
        header.textLabel.text = SNTranslate(header.textLabel.text);
    }
}

static void SNWalkView(UIView *view) {
    if (!view) return;
    SNTranslateLabelsIn(view);
    for (UIView *sub in view.subviews) SNWalkView(sub);
}

static void SNTranslateBarItems(NSArray<UIBarButtonItem *> *items) {
    for (UIBarButtonItem *item in items) {
        item.title = SNTranslate(item.title);
        SNWalkView(item.customView);
    }
}

static void SNTranslateNavigationItem(UINavigationItem *item) {
    if (!item) return;
    if (item.title.length) item.title = SNTranslate(item.title);
    if (item.leftBarButtonItem) SNTranslateBarItems(@[item.leftBarButtonItem]);
    if (item.rightBarButtonItem) SNTranslateBarItems(@[item.rightBarButtonItem]);
    if (item.leftBarButtonItems) SNTranslateBarItems(item.leftBarButtonItems);
    if (item.rightBarButtonItems) SNTranslateBarItems(item.rightBarButtonItems);
}

static void SNRescan(void) {
    NSMutableArray<UIViewController *> *queue = [NSMutableArray array];
    NSMutableSet<UIViewController *> *seen = [NSMutableSet set];

    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.rootViewController) [queue addObject:window.rootViewController];
        }
    }

    while (queue.count > 0) {
        UIViewController *vc = [queue lastObject];
        [queue removeLastObject];
        if ([seen containsObject:vc]) continue;
        [seen addObject:vc];

        if (SNVCAllowed(vc)) {
            if (vc.title.length) vc.title = SNTranslate(vc.title);
            SNTranslateNavigationItem(vc.navigationItem);

            UINavigationBar *bar = vc.navigationController.navigationBar;
            if (bar) for (UINavigationItem *item in bar.items) SNTranslateNavigationItem(item);

            if (vc.isViewLoaded) SNWalkView(vc.view);
        }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        for (UIViewController *child in vc.childViewControllers) [queue addObject:child];
#pragma clang diagnostic pop
        if (vc.presentedViewController) [queue addObject:vc.presentedViewController];
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UINavigationController *nav = (UINavigationController *)vc;
            for (UIViewController *v in nav.viewControllers) [queue addObject:v];
        }
        if ([vc isKindOfClass:[UITabBarController class]]) {
            UITabBarController *tab = (UITabBarController *)vc;
            for (UIViewController *v in tab.viewControllers) [queue addObject:v];
        }
    }
}

static void SNRescanSoon(void) {
    static const double delays[] = {0.0, 0.08, 0.25, 0.60, 1.20, 2.50};
    for (int i = 0; i < 6; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            SNRescan();
        });
    }
}

// 左滑动作的浮层视图（类名各家不一），它们的 responder 链不可靠且视图会被复用，
// 所以对这类视图不做页面判定：它们只可能出现在当前页面的左滑菜单里。
static BOOL SNIsSwipeOverlay(UIView *view) {
    UIView *v = view;
    int guard = 0;
    while (v && guard++ < 8) {
        NSString *n = NSStringFromClass([v class]);
        if ([n containsString:@"ContextualAction"] || [n containsString:@"SwipeAction"] ||
            [n containsString:@"SwipeButton"] || [n containsString:@"SwipeActionsPullView"]) {
            return YES;
        }
        v = v.superview;
    }
    return NO;
}

#pragma mark - UILabel setText:

static void (*sn_orig_UILabel_setText)(id, SEL, NSString *);
static void sn_UILabel_setText(id self, SEL _cmd, NSString *text) {
    NSString *out = text;
    if (SNIsSwipeOverlay((UIView *)self) || SNContextAllowed((UIView *)self)) out = SNTranslate(text);
    sn_orig_UILabel_setText(self, _cmd, out);
}

#pragma mark - UIButton setTitle:forState:

static void (*sn_orig_UIButton_setTitle)(id, SEL, NSString *, UIControlState);
static void sn_UIButton_setTitle(id self, SEL _cmd, NSString *title, UIControlState state) {
    NSString *out = title;
    if (SNIsSwipeOverlay((UIView *)self) || SNContextAllowed((UIView *)self)) out = SNTranslate(title);
    sn_orig_UIButton_setTitle(self, _cmd, out, state);
}

#pragma mark - UIBarButtonItem

static id (*sn_orig_UIBarButtonItem_init)(id, SEL, NSString *, UIBarButtonItemStyle, id, SEL);
static id sn_UIBarButtonItem_init(id self, SEL _cmd, NSString *title, UIBarButtonItemStyle style, id target, SEL action) {
    // target 通常就是创建它的控制器；这里直接按 target 判定，不依赖窗口/当前页面，避免时序问题
    BOOL allow = NO;
    if ([target isKindOfClass:[UIViewController class]]) {
        allow = SNVCChainAllowed((UIViewController *)target, 0);
    } else {
        allow = SNVCChainAllowed(SNTopVisibleVC(), 0);
    }
    return sn_orig_UIBarButtonItem_init(self, _cmd, allow ? SNTranslate(title) : title, style, target, action);
}

static void (*sn_orig_UIBarButtonItem_setTitle)(id, SEL, NSString *);
static void sn_UIBarButtonItem_setTitle(id self, SEL _cmd, NSString *title) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UIBarButtonItem_setTitle(self, _cmd, title);
    sn_orig_UIBarButtonItem_setTitle(self, _cmd, SNTranslate(title));
}

#pragma mark - UINavigationItem

static void (*sn_orig_UINavigationItem_setTitle)(id, SEL, NSString *);
static void sn_UINavigationItem_setTitle(id self, SEL _cmd, NSString *title) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UINavigationItem_setTitle(self, _cmd, title);
    sn_orig_UINavigationItem_setTitle(self, _cmd, SNTranslate(title));
}

#pragma mark - UITabBarItem

static id (*sn_orig_UITabBarItem_init)(id, SEL, NSString *, UIImage *, NSInteger);
static id sn_UITabBarItem_init(id self, SEL _cmd, NSString *title, UIImage *image, NSInteger tag) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UITabBarItem_init(self, _cmd, title, image, tag);
    return sn_orig_UITabBarItem_init(self, _cmd, SNTranslate(title), image, tag);
}

static void (*sn_orig_UITabBarItem_setTitle)(id, SEL, NSString *);
static void sn_UITabBarItem_setTitle(id self, SEL _cmd, NSString *title) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UITabBarItem_setTitle(self, _cmd, title);
    sn_orig_UITabBarItem_setTitle(self, _cmd, SNTranslate(title));
}

#pragma mark - UIAlertController

static id (*sn_orig_UIAlertController_alert)(id, SEL, NSString *, NSString *, UIAlertControllerStyle);
static id sn_UIAlertController_alert(id self, SEL _cmd, NSString *title, NSString *message, UIAlertControllerStyle style) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UIAlertController_alert(self, _cmd, title, message, style);
    return sn_orig_UIAlertController_alert(self, _cmd, SNTranslate(title), SNTranslate(message), style);
}

static void (*sn_orig_UIAlertController_setTitle)(id, SEL, NSString *);
static void sn_UIAlertController_setTitle(id self, SEL _cmd, NSString *title) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UIAlertController_setTitle(self, _cmd, title);
    sn_orig_UIAlertController_setTitle(self, _cmd, SNTranslate(title));
}

static void (*sn_orig_UIAlertController_setMessage)(id, SEL, NSString *);
static void sn_UIAlertController_setMessage(id self, SEL _cmd, NSString *message) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UIAlertController_setMessage(self, _cmd, message);
    sn_orig_UIAlertController_setMessage(self, _cmd, SNTranslate(message));
}

#pragma mark - UIAlertAction

static id (*sn_orig_UIAlertAction_action)(id, SEL, NSString *, UIAlertActionStyle, id);
static id sn_UIAlertAction_action(id self, SEL _cmd, NSString *title, UIAlertActionStyle style, id handler) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UIAlertAction_action(self, _cmd, title, style, handler);
    return sn_orig_UIAlertAction_action(self, _cmd, SNTranslate(title), style, handler);
}

static id (*sn_orig_UIAlertAction_init)(id, SEL, NSString *, UIAlertActionStyle, id);
static id sn_UIAlertAction_init(id self, SEL _cmd, NSString *title, UIAlertActionStyle style, id handler) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UIAlertAction_init(self, _cmd, title, style, handler);
    return sn_orig_UIAlertAction_init(self, _cmd, SNTranslate(title), style, handler);
}

static void SNForceActionTitle(id action);

#pragma mark - UIContextualAction

static id (*sn_orig_UIContextualAction_action)(id, SEL, UIContextualActionStyle, NSString *, id);
static id sn_UIContextualAction_action(id self, SEL _cmd, UIContextualActionStyle style, NSString *title, id handler) {
    // 左滑动作的浮层挂在独立窗口上，responder 链不可靠；但 action 只可能出现在当前页面的
    // 左滑菜单里，所以这里不做页面判定，直接翻（词表里只有 36 条，不匹配就原样返回）。
    id action = sn_orig_UIContextualAction_action(self, _cmd, style, SNTranslate(title), handler);
    SNForceActionTitle(action);
    return action;
}

static id (*sn_orig_UIContextualAction_init)(id, SEL, UIContextualActionStyle, NSString *, id);
static id sn_UIContextualAction_init(id self, SEL _cmd, UIContextualActionStyle style, NSString *title, id handler) {
    id action = sn_orig_UIContextualAction_init(self, _cmd, style, SNTranslate(title), handler);
    SNForceActionTitle(action);
    return action;
}

#pragma mark - 直接改 UIContextualAction 的标题（视图层追不上，只能改源头）

// UIContextualAction.title 是 readonly，但它内部存在 _title 实例变量里；
// 视图复用时系统直接读这个值渲染，所以必须把它本身换掉，而不是去改 label。
static void SNForceActionTitle(id action) {
    if (!action) return;
    NSString *title = nil;
    @try { title = [action valueForKey:@"title"]; } @catch (__unused NSException *e) { return; }
    if (![title isKindOfClass:[NSString class]] || title.length == 0) return;
    NSString *cn = SNTranslate(title);
    if (cn == title || [cn isEqualToString:title]) return;

    Ivar iv = NULL;
    for (Class cls = [action class]; cls && !iv; cls = class_getSuperclass(cls)) {
        iv = class_getInstanceVariable(cls, "_title");
    }
    if (iv) {
        @try { object_setIvar(action, iv, cn); } @catch (__unused NSException *e) {}
        return;
    }
    @try { [action setValue:cn forKey:@"title"]; } @catch (__unused NSException *e) {}
}

static id (*sn_orig_UISwipeActionsConfiguration_config)(id, SEL, NSArray<UIContextualAction *> *);
static id sn_UISwipeActionsConfiguration_config(id self, SEL _cmd, NSArray<UIContextualAction *> *actions) {
    for (id a in actions) SNForceActionTitle(a);
    return sn_orig_UISwipeActionsConfiguration_config(self, _cmd, actions);
}

#pragma mark - UIAction

static id (*sn_orig_UIAction_action)(id, SEL, NSString *, id, id);
static id sn_UIAction_action(id self, SEL _cmd, NSString *title, id identifier, id handler) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UIAction_action(self, _cmd, title, identifier, handler);
    return sn_orig_UIAction_action(self, _cmd, SNTranslate(title), identifier, handler);
}

static id (*sn_orig_UIAction_init)(id, SEL, NSString *, id, NSString *, NSUInteger, NSInteger, id);
static id sn_UIAction_init(id self, SEL _cmd, NSString *title, id identifier, NSString *discoverabilityTitle,
                           NSUInteger attributes, NSInteger state, id handler) {
    if (!SNVCAllowed(SNTopVisibleVC())) {
        return sn_orig_UIAction_init(self, _cmd, title, identifier, discoverabilityTitle, attributes, state, handler);
    }
    return sn_orig_UIAction_init(self, _cmd, SNTranslate(title), identifier, discoverabilityTitle, attributes, state, handler);
}

#pragma mark - UITableViewCell（cell 在 layout 后才渲染，这里按 cell 所属页面再兜一遍）

static void (*sn_orig_UITableViewCell_layoutSubviews)(id, SEL);
static void sn_UITableViewCell_layoutSubviews(id self, SEL _cmd) {
    sn_orig_UITableViewCell_layoutSubviews(self, _cmd);
    if (!SNContextAllowed((UIView *)self)) return;
    UIView *content = [(UITableViewCell *)self contentView];
    if (content) SNWalkView(content);
}

static void (*sn_orig_UITableView_willDisplayCell)(id, SEL, UITableViewCell *, NSIndexPath *);
static void sn_UITableView_willDisplayCell(id self, SEL _cmd, UITableViewCell *cell, NSIndexPath *indexPath) {
    sn_orig_UITableView_willDisplayCell(self, _cmd, cell, indexPath);
    if (!cell) return;
    if (!SNContextAllowed((UIView *)cell)) return;
    SNWalkView(cell.contentView);
}

#pragma mark - UINavigationBar（每次布局都把 item 标题重清一遍，压掉英文回写）

static void (*sn_orig_UINavigationBar_layoutSubviews)(id, SEL);
static void sn_UINavigationBar_layoutSubviews(id self, SEL _cmd) {
    sn_orig_UINavigationBar_layoutSubviews(self, _cmd);
    UINavigationBar *bar = (UINavigationBar *)self;
    if (!SNVCChainAllowed(SNTopVisibleVC(), 0)) return;
    for (UINavigationItem *item in bar.items) {
        if (item.title.length) item.title = SNTranslate(item.title);
        SNTranslateNavigationItem(item);
    }
}

#pragma mark - UIViewController

static void (*sn_orig_UIViewController_setTitle)(id, SEL, NSString *);
static void sn_UIViewController_setTitle(id self, SEL _cmd, NSString *title) {
    if (![self isKindOfClass:[UINavigationController class]] &&
        ![self isKindOfClass:[UITabBarController class]] &&
        SNVCAllowed((UIViewController *)self)) {
        sn_orig_UIViewController_setTitle(self, _cmd, SNTranslate(title));
        return;
    }
    sn_orig_UIViewController_setTitle(self, _cmd, title);
}

static void (*sn_orig_UIViewController_viewDidAppear)(id, SEL, BOOL);
static void sn_UIViewController_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    sn_orig_UIViewController_viewDidAppear(self, _cmd, animated);
    if (SNVCAllowed((UIViewController *)self)) SNRescanSoon();
}

#pragma mark - 左滑动作按钮（手指划开才建视图，挂到窗口的瞬间就翻）

static char kSNViewTranslatedKey;

// 只翻还没翻过的视图，翻过就打标：父视图挂载时整棵子树已翻，子视图挂载时不会重复走
static void SNWalkUnmarked(UIView *view) {
    if (!view) return;
    if (objc_getAssociatedObject(view, &kSNViewTranslatedKey)) return;
    objc_setAssociatedObject(view, &kSNViewTranslatedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SNTranslateLabelsIn(view);
    for (UIView *sub in view.subviews) SNWalkUnmarked(sub);
}

static void (*sn_orig_UIView_didMoveToWindow)(id, SEL);
static void sn_UIView_didMoveToWindow(id self, SEL _cmd) {
    sn_orig_UIView_didMoveToWindow(self, _cmd);
    UIView *view = (UIView *)self;
    if (!view.window) return;
    if (objc_getAssociatedObject(view, &kSNViewTranslatedKey)) return;

    // 左滑动作浮层的类名各家不同（ContextualAction / SwipeAction …），这类不按页面判定；
    // 其余视图按所在控制器判定，命中 Senri 才翻。
    NSString *cls = NSStringFromClass([view class]);
    BOOL overlay = [cls containsString:@"ContextualAction"] || [cls containsString:@"SwipeAction"] ||
                   [cls containsString:@"SwipeButton"];
    if (!overlay && !SNContextAllowed(view)) return;
    SNWalkUnmarked(view);
}

#pragma mark - 安装

__attribute__((constructor)) static void SNInstallHooks(void) {
    Class label = objc_getClass("UILabel");
    if (label) SNReplaceInstance(label, @selector(setText:), (IMP)sn_UILabel_setText, (IMP *)&sn_orig_UILabel_setText);

    Class button = objc_getClass("UIButton");
    if (button) SNReplaceInstance(button, @selector(setTitle:forState:), (IMP)sn_UIButton_setTitle, (IMP *)&sn_orig_UIButton_setTitle);

    Class barItem = objc_getClass("UIBarButtonItem");
    if (barItem) {
        SNReplaceInstance(barItem, @selector(initWithTitle:style:target:action:), (IMP)sn_UIBarButtonItem_init, (IMP *)&sn_orig_UIBarButtonItem_init);
        SNReplaceInstance(barItem, @selector(setTitle:), (IMP)sn_UIBarButtonItem_setTitle, (IMP *)&sn_orig_UIBarButtonItem_setTitle);
    }

    Class navItem = objc_getClass("UINavigationItem");
    if (navItem) SNReplaceInstance(navItem, @selector(setTitle:), (IMP)sn_UINavigationItem_setTitle, (IMP *)&sn_orig_UINavigationItem_setTitle);

    Class tabItem = objc_getClass("UITabBarItem");
    if (tabItem) {
        SNReplaceInstance(tabItem, @selector(initWithTitle:image:tag:), (IMP)sn_UITabBarItem_init, (IMP *)&sn_orig_UITabBarItem_init);
        SNReplaceInstance(tabItem, @selector(setTitle:), (IMP)sn_UITabBarItem_setTitle, (IMP *)&sn_orig_UITabBarItem_setTitle);
    }

    Class alert = objc_getClass("UIAlertController");
    if (alert) {
        SNReplaceClass(alert, @selector(alertControllerWithTitle:message:preferredStyle:), (IMP)sn_UIAlertController_alert, (IMP *)&sn_orig_UIAlertController_alert);
        SNReplaceInstance(alert, @selector(setTitle:), (IMP)sn_UIAlertController_setTitle, (IMP *)&sn_orig_UIAlertController_setTitle);
        SNReplaceInstance(alert, @selector(setMessage:), (IMP)sn_UIAlertController_setMessage, (IMP *)&sn_orig_UIAlertController_setMessage);
    }

    Class alertAction = objc_getClass("UIAlertAction");
    if (alertAction) {
        SNReplaceClass(alertAction, @selector(actionWithTitle:style:handler:), (IMP)sn_UIAlertAction_action, (IMP *)&sn_orig_UIAlertAction_action);
        SNReplaceInstance(alertAction, @selector(initWithTitle:style:handler:), (IMP)sn_UIAlertAction_init, (IMP *)&sn_orig_UIAlertAction_init);
    }

    Class contextual = objc_getClass("UIContextualAction");
    Class swipeConfig = objc_getClass("UISwipeActionsConfiguration");
    if (swipeConfig) {
        SNReplaceClass(swipeConfig, @selector(configurationWithActions:), (IMP)sn_UISwipeActionsConfiguration_config, (IMP *)&sn_orig_UISwipeActionsConfiguration_config);
    }

    if (contextual) {
        SNReplaceClass(contextual, @selector(contextualActionWithStyle:title:handler:), (IMP)sn_UIContextualAction_action, (IMP *)&sn_orig_UIContextualAction_action);
        SNReplaceInstance(contextual, @selector(initWithStyle:title:handler:), (IMP)sn_UIContextualAction_init, (IMP *)&sn_orig_UIContextualAction_init);
    }

    Class actionCls = objc_getClass("UIAction");
    if (actionCls) {
        SNReplaceClass(actionCls, @selector(actionWithTitle:identifier:handler:), (IMP)sn_UIAction_action, (IMP *)&sn_orig_UIAction_action);
        SNReplaceInstance(actionCls, @selector(initWithTitle:identifier:discoverabilityTitle:attributes:state:handler:), (IMP)sn_UIAction_init, (IMP *)&sn_orig_UIAction_init);
    }

    Class cell = objc_getClass("UITableViewCell");
    if (cell) SNReplaceInstance(cell, @selector(layoutSubviews), (IMP)sn_UITableViewCell_layoutSubviews, (IMP *)&sn_orig_UITableViewCell_layoutSubviews);

    Class table = objc_getClass("UITableView");
    if (table) SNReplaceInstance(table, @selector(willDisplayCell:forRowAtIndexPath:), (IMP)sn_UITableView_willDisplayCell, (IMP *)&sn_orig_UITableView_willDisplayCell);

    Class uiView = objc_getClass("UIView");
    if (uiView) SNReplaceInstance(uiView, @selector(didMoveToWindow), (IMP)sn_UIView_didMoveToWindow, (IMP *)&sn_orig_UIView_didMoveToWindow);

    Class navBar = objc_getClass("UINavigationBar");
    if (navBar) SNReplaceInstance(navBar, @selector(layoutSubviews), (IMP)sn_UINavigationBar_layoutSubviews, (IMP *)&sn_orig_UINavigationBar_layoutSubviews);

    Class vc = objc_getClass("UIViewController");
    if (vc) {
        SNReplaceInstance(vc, @selector(setTitle:), (IMP)sn_UIViewController_setTitle, (IMP *)&sn_orig_UIViewController_setTitle);
        SNReplaceInstance(vc, @selector(viewDidAppear:), (IMP)sn_UIViewController_viewDidAppear, (IMP *)&sn_orig_UIViewController_viewDidAppear);
    }

    // 载入标记：确认 dylib 真的被注入过（Filza 可见 /var/mobile/Library/Preferences/com.senrizh.cn.plist）
    NSUserDefaults *marker = [[NSUserDefaults alloc] initWithSuiteName:@"com.senrizh.cn"];
    [marker setObject:[NSDate date] forKey:@"loadedAt"];
    [marker setObject:@"1.2.1" forKey:@"version"];
    [marker synchronize];

    SNRescanSoon();
}
