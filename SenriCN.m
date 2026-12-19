// SenriCN —— Senri 简体中文汉化（运行时字符串替换）
// 目标进程：com.apple.Preferences
//
// 钩子清单与上游 Senri_CN.dylib 构造函数逐块对齐（反汇编确认）：
//   UILabel setText:
//   UIButton setTitle:forState:
//   UIBarButtonItem initWithTitle:style:target:action:
//   UIBarButtonItem setTitle:
//   UINavigationItem setTitle:
//   UIViewController setTitle:
//   UIAlertController alertControllerWithTitle:message:preferredStyle:
//   UIAlertController setMessage:
//   UIAlertAction actionWithTitle:style:handler:
//   UIAlertAction initWithTitle:style:handler:
//   UIContextualAction contextualActionWithStyle:title:handler:
//   UIAction actionWithTitle:identifier:handler:
//   UIAction initWithTitle:identifier:discoverabilityTitle:attributes:state:handler:
//   UIViewController viewDidAppear:
// 不依赖 CydiaSubstrate / Logos，只用 libobjc 的 method_setImplementation，
// rootless / roothide（/var/jb、.jbroot）下都能加载。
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

// 沿控制器链判定；presented / presenting 互相指向，必须带访问集合打破 A↔B 环，
// 否则弹窗出现后双向递归会在 presented/presented 间死循环，把主线程卡住。
static BOOL SNVCChainAllowedSeen(UIViewController *vc, int depth, NSMutableSet<UIViewController *> *seen);

static BOOL SNVCChainAllowed(UIViewController *vc, int depth) {
    return SNVCChainAllowedSeen(vc, depth, [NSMutableSet set]);
}

static BOOL SNVCChainAllowedSeen(UIViewController *vc, int depth, NSMutableSet<UIViewController *> *seen) {
    if (!vc || depth > 12) return NO;
    if ([seen containsObject:vc]) return NO;
    [seen addObject:vc];
    if (SNVCAllowed(vc)) return YES;
    if (SNVCChainAllowedSeen(vc.presentingViewController, depth + 1, seen)) return YES;
    if (SNVCChainAllowedSeen(vc.presentedViewController, depth + 1, seen)) return YES;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)vc;
        if (SNVCChainAllowedSeen(nav.visibleViewController, depth + 1, seen)) return YES;
        for (UIViewController *v in nav.viewControllers) if (SNVCChainAllowedSeen(v, depth + 1, seen)) return YES;
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tab = (UITabBarController *)vc;
        if (SNVCChainAllowedSeen(tab.selectedViewController, depth + 1, seen)) return YES;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIViewController *child in vc.childViewControllers) {
        if (SNVCChainAllowedSeen(child, depth + 1, seen)) return YES;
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

// 第三方 tweak 自己的设置控制器：既不是 Senri 页面，也不属于系统设置族。这类页面一律不翻译、不遍历。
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
    // 不再反查全窗口 / 最上层页面。那条回退只在链上根本没有控制器时才需要。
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
    // 只跑立即 + 0.12s 两拍兜底（覆盖页面出现后才布局完的 cell）；
    // 不再拉长尾多拍，避免中文延迟翻出、以及多遍全树复扫造成的主线程卡顿。
    static const double delays[] = {0.0, 0.12};
    for (int i = 0; i < 2; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            SNRescan();
        });
    }
}

#pragma mark - UILabel setText:

static void (*sn_orig_UILabel_setText)(id, SEL, NSString *);
static void sn_UILabel_setText(id self, SEL _cmd, NSString *text) {
    NSString *out = text;
    if (SNContextAllowed((UIView *)self)) out = SNTranslate(text);
    sn_orig_UILabel_setText(self, _cmd, out);
}

#pragma mark - UIButton setTitle:forState:

static void (*sn_orig_UIButton_setTitle)(id, SEL, NSString *, UIControlState);
static void sn_UIButton_setTitle(id self, SEL _cmd, NSString *title, UIControlState state) {
    NSString *out = title;
    if (SNContextAllowed((UIView *)self)) out = SNTranslate(title);
    sn_orig_UIButton_setTitle(self, _cmd, out, state);
}

#pragma mark - UIBarButtonItem

static id (*sn_orig_UIBarButtonItem_init)(id, SEL, NSString *, UIBarButtonItemStyle, id, SEL);
static id sn_UIBarButtonItem_init(id self, SEL _cmd, NSString *title, UIBarButtonItemStyle style, id target, SEL action) {
    // target 通常就是创建它的控制器；按 target 判定，不依赖窗口/当前页面时序。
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

#pragma mark - UINavigationItem setTitle:

static void (*sn_orig_UINavigationItem_setTitle)(id, SEL, NSString *);
static void sn_UINavigationItem_setTitle(id self, SEL _cmd, NSString *title) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UINavigationItem_setTitle(self, _cmd, title);
    sn_orig_UINavigationItem_setTitle(self, _cmd, SNTranslate(title));
}

#pragma mark - UIAlertController

static id (*sn_orig_UIAlertController_alert)(id, SEL, NSString *, NSString *, UIAlertControllerStyle);
static id sn_UIAlertController_alert(id self, SEL _cmd, NSString *title, NSString *message, UIAlertControllerStyle style) {
    if (!SNVCAllowed(SNTopVisibleVC())) return sn_orig_UIAlertController_alert(self, _cmd, title, message, style);
    return sn_orig_UIAlertController_alert(self, _cmd, SNTranslate(title), SNTranslate(message), style);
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

#pragma mark - UIContextualAction

static id (*sn_orig_UIContextualAction_action)(id, SEL, UIContextualActionStyle, NSString *, id);
static id sn_UIContextualAction_action(id self, SEL _cmd, UIContextualActionStyle style, NSString *title, id handler) {
    // 左滑动作的浮层挂在独立窗口上，responder 链不可靠；action 只可能出现在当前页面的左滑菜单里，
    // 这里不做页面判定，直接翻（词表里只有 36 条，不匹配就原样返回）。
    return sn_orig_UIContextualAction_action(self, _cmd, style, SNTranslate(title), handler);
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

#pragma mark - UIViewController

static void (*sn_orig_UIViewController_setTitle)(id, SEL, NSString *);
static void sn_UIViewController_setTitle(id self, SEL _cmd, NSString *title) {
    if ([self isKindOfClass:[UINavigationController class]] ||
        [self isKindOfClass:[UITabBarController class]]) {
        sn_orig_UIViewController_setTitle(self, _cmd, title);
        return;
    }
    if (SNVCAllowed((UIViewController *)self)) {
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

    Class alert = objc_getClass("UIAlertController");
    if (alert) {
        SNReplaceClass(alert, @selector(alertControllerWithTitle:message:preferredStyle:), (IMP)sn_UIAlertController_alert, (IMP *)&sn_orig_UIAlertController_alert);
        SNReplaceInstance(alert, @selector(setMessage:), (IMP)sn_UIAlertController_setMessage, (IMP *)&sn_orig_UIAlertController_setMessage);
    }

    Class alertAction = objc_getClass("UIAlertAction");
    if (alertAction) {
        SNReplaceClass(alertAction, @selector(actionWithTitle:style:handler:), (IMP)sn_UIAlertAction_action, (IMP *)&sn_orig_UIAlertAction_action);
        SNReplaceInstance(alertAction, @selector(initWithTitle:style:handler:), (IMP)sn_UIAlertAction_init, (IMP *)&sn_orig_UIAlertAction_init);
    }

    Class contextual = objc_getClass("UIContextualAction");
    if (contextual) SNReplaceClass(contextual, @selector(contextualActionWithStyle:title:handler:), (IMP)sn_UIContextualAction_action, (IMP *)&sn_orig_UIContextualAction_action);

    Class actionCls = objc_getClass("UIAction");
    if (actionCls) {
        SNReplaceClass(actionCls, @selector(actionWithTitle:identifier:handler:), (IMP)sn_UIAction_action, (IMP *)&sn_orig_UIAction_action);
        SNReplaceInstance(actionCls, @selector(initWithTitle:identifier:discoverabilityTitle:attributes:state:handler:), (IMP)sn_UIAction_init, (IMP *)&sn_orig_UIAction_init);
    }

    Class vc = objc_getClass("UIViewController");
    if (vc) {
        SNReplaceInstance(vc, @selector(setTitle:), (IMP)sn_UIViewController_setTitle, (IMP *)&sn_orig_UIViewController_setTitle);
        SNReplaceInstance(vc, @selector(viewDidAppear:), (IMP)sn_UIViewController_viewDidAppear, (IMP *)&sn_orig_UIViewController_viewDidAppear);
    }

    // 载入标记：确认 dylib 真的被注入过（Filza 可见 /var/mobile/Library/Preferences/com.senrizh.cn.plist）
    NSUserDefaults *marker = [[NSUserDefaults alloc] initWithSuiteName:@"com.senrizh.cn"];
    [marker setObject:[NSDate date] forKey:@"loadedAt"];
    [marker setObject:@"1.3.2" forKey:@"version"];
    [marker synchronize];

    SNRescanSoon();
}
