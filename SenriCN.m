// SenriCN —— Senri 简体中文汉化（运行时字符串替换）
// 目标进程：com.apple.Preferences
//
// 实现方式与原包 Senri_CN.dylib 完全一致：不依赖 CydiaSubstrate / Logos，
// 只用 libobjc 的 method_setImplementation + imp，链接 Foundation/UIKit 即可。
// 这样在 rootless / roothide（/var/jb、.jbroot）环境下都不会因 substrate 路径
// 不匹配而加载失败。
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "SenriCNStrings.h"

#pragma mark - 词表

static NSString *SNTranslate(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return text;

    NSString *key = [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSDictionary *map = SenriCNMap();
    NSString *hit = map[key];
    if (hit) return hit;

    // "sort by…" / "remove…" 两种省略号写法都认
    NSString *alt = nil;
    if ([key hasSuffix:@"…"]) {
        alt = [[key substringToIndex:key.length - 1] stringByAppendingString:@"..."];
    } else if ([key hasSuffix:@"..."]) {
        alt = [[key substringToIndex:key.length - 3] stringByAppendingString:@"…"];
    }
    if (alt) {
        hit = map[alt];
        if (hit) return hit;
    }
    return text;
}

static NSAttributedString *SNTranslateAttr(NSAttributedString *attr) {
    if (![attr isKindOfClass:[NSAttributedString class]] || attr.length == 0) return attr;
    NSString *translated = SNTranslate(attr.string);
    if (translated == attr.string) return attr;
    NSMutableAttributedString *m = [attr mutableCopy];
    [m replaceCharactersInRange:NSMakeRange(0, m.length) withString:translated];
    return m;
}

#pragma mark - 系统设置页面判定（只排除，不限制）

// 判断一个控制器是不是“系统设置自己的页面”。只用于排除，避免把通用词改掉；
// 认不出来的控制器一律照翻（与上游一致），所以不会出现整片英文。
static BOOL SNClassIsSystemSettings(NSString *cls) {
    if (cls.length == 0) return NO;
    if ([cls hasPrefix:@"PS"]) return YES;                      // PSListController / PSUIPrefsListController 等
    if ([cls containsString:@"PreferencesListController"]) return YES;
    if ([cls containsString:@"SettingsListController"]) return YES;
    return NO;
}

static UIViewController *SNOwningViewController(UIView *view) {
    UIResponder *responder = view;
    while (responder) {
        if ([responder isKindOfClass:[UIViewController class]]) return (UIViewController *)responder;
        responder = [responder nextResponder];
    }
    return nil;
}

static BOOL SNViewIsSystemSettings(UIView *view) {
    UIViewController *vc = SNOwningViewController(view);
    if (!vc) return NO;
    for (Class cls = [vc class]; cls; cls = class_getSuperclass(cls)) {
        if (SNClassIsSystemSettings(NSStringFromClass(cls))) return YES;
    }
    return NO;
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

#pragma mark - 视图树兜底扫描

static void SNWalkView(UIView *view);

static void SNTranslateLabelsIn(UIView *view) {
    NSString *cls = NSStringFromClass([view class]);
    if ([cls isEqualToString:@"UILabel"] || [cls isEqualToString:@"UIButtonLabel"] || [view isKindOfClass:[UILabel class]]) {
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

        BOOL systemPage = NO;
        for (Class cls = [vc class]; cls; cls = class_getSuperclass(cls)) {
            if (SNClassIsSystemSettings(NSStringFromClass(cls))) { systemPage = YES; break; }
        }
        if (!systemPage) {
            if (vc.title.length) vc.title = SNTranslate(vc.title);
            SNTranslateNavigationItem(vc.navigationItem);

            UINavigationBar *bar = vc.navigationController.navigationBar;
            if (bar) for (UINavigationItem *item in bar.items) SNTranslateNavigationItem(item);

            SNWalkView(vc.view);
        }

        for (UIViewController *child in vc.childViewControllers) [queue addObject:child];
        if (vc.presentedViewController) [queue addObject:vc.presentedViewController];
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UINavigationController *nav = (UINavigationController *)vc;
            if (nav.visibleViewController) [queue addObject:nav.visibleViewController];
        }
        if ([vc isKindOfClass:[UITabBarController class]]) {
            UITabBarController *tab = (UITabBarController *)vc;
            if (tab.selectedViewController) [queue addObject:tab.selectedViewController];
        }
    }
}

static void SNRescanSoon(void) {
    static const double delays[] = {0.05, 0.30, 0.80, 1.60, 3.00};
    for (int i = 0; i < 5; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            SNRescan();
        });
    }
}

#pragma mark - UILabel setText:

static void (*sn_orig_UILabel_setText)(id, SEL, NSString *);
static void sn_UILabel_setText(id self, SEL _cmd, NSString *text) {
    if (SNViewIsSystemSettings((UIView *)self)) {
        sn_orig_UILabel_setText(self, _cmd, text);
        return;
    }
    sn_orig_UILabel_setText(self, _cmd, SNTranslate(text));
}

#pragma mark - UIButton setTitle:forState:

static void (*sn_orig_UIButton_setTitle)(id, SEL, NSString *, UIControlState);
static void sn_UIButton_setTitle(id self, SEL _cmd, NSString *title, UIControlState state) {
    sn_orig_UIButton_setTitle(self, _cmd, SNTranslate(title), state);
}

#pragma mark - UIBarButtonItem

static id (*sn_orig_UIBarButtonItem_init)(id, SEL, NSString *, UIBarButtonItemStyle, id, SEL);
static id sn_UIBarButtonItem_init(id self, SEL _cmd, NSString *title, UIBarButtonItemStyle style, id target, SEL action) {
    return sn_orig_UIBarButtonItem_init(self, _cmd, SNTranslate(title), style, target, action);
}

static void (*sn_orig_UIBarButtonItem_setTitle)(id, SEL, NSString *);
static void sn_UIBarButtonItem_setTitle(id self, SEL _cmd, NSString *title) {
    sn_orig_UIBarButtonItem_setTitle(self, _cmd, SNTranslate(title));
}

#pragma mark - UINavigationItem

static void (*sn_orig_UINavigationItem_setTitle)(id, SEL, NSString *);
static void sn_UINavigationItem_setTitle(id self, SEL _cmd, NSString *title) {
    sn_orig_UINavigationItem_setTitle(self, _cmd, SNTranslate(title));
}

#pragma mark - UITabBarItem

static id (*sn_orig_UITabBarItem_init)(id, SEL, NSString *, UIImage *, NSInteger);
static id sn_UITabBarItem_init(id self, SEL _cmd, NSString *title, UIImage *image, NSInteger tag) {
    return sn_orig_UITabBarItem_init(self, _cmd, SNTranslate(title), image, tag);
}

static void (*sn_orig_UITabBarItem_setTitle)(id, SEL, NSString *);
static void sn_UITabBarItem_setTitle(id self, SEL _cmd, NSString *title) {
    sn_orig_UITabBarItem_setTitle(self, _cmd, SNTranslate(title));
}

#pragma mark - UIAlertController

static id (*sn_orig_UIAlertController_alert)(id, SEL, NSString *, NSString *, UIAlertControllerStyle);
static id sn_UIAlertController_alert(id self, SEL _cmd, NSString *title, NSString *message, UIAlertControllerStyle style) {
    return sn_orig_UIAlertController_alert(self, _cmd, SNTranslate(title), SNTranslate(message), style);
}

static void (*sn_orig_UIAlertController_setTitle)(id, SEL, NSString *);
static void sn_UIAlertController_setTitle(id self, SEL _cmd, NSString *title) {
    sn_orig_UIAlertController_setTitle(self, _cmd, SNTranslate(title));
}

static void (*sn_orig_UIAlertController_setMessage)(id, SEL, NSString *);
static void sn_UIAlertController_setMessage(id self, SEL _cmd, NSString *message) {
    sn_orig_UIAlertController_setMessage(self, _cmd, SNTranslate(message));
}

#pragma mark - UIAlertAction

static id (*sn_orig_UIAlertAction_action)(id, SEL, NSString *, UIAlertActionStyle, id);
static id sn_UIAlertAction_action(id self, SEL _cmd, NSString *title, UIAlertActionStyle style, id handler) {
    return sn_orig_UIAlertAction_action(self, _cmd, SNTranslate(title), style, handler);
}

static id (*sn_orig_UIAlertAction_init)(id, SEL, NSString *, UIAlertActionStyle, id);
static id sn_UIAlertAction_init(id self, SEL _cmd, NSString *title, UIAlertActionStyle style, id handler) {
    return sn_orig_UIAlertAction_init(self, _cmd, SNTranslate(title), style, handler);
}

#pragma mark - UIContextualAction

static id (*sn_orig_UIContextualAction_action)(id, SEL, UIContextualActionStyle, NSString *, id);
static id sn_UIContextualAction_action(id self, SEL _cmd, UIContextualActionStyle style, NSString *title, id handler) {
    return sn_orig_UIContextualAction_action(self, _cmd, style, SNTranslate(title), handler);
}

#pragma mark - UIAction

static id (*sn_orig_UIAction_action)(id, SEL, NSString *, id, id);
static id sn_UIAction_action(id self, SEL _cmd, NSString *title, id identifier, id handler) {
    return sn_orig_UIAction_action(self, _cmd, SNTranslate(title), identifier, handler);
}

static id (*sn_orig_UIAction_init)(id, SEL, NSString *, id, NSString *, NSUInteger, NSInteger, id);
static id sn_UIAction_init(id self, SEL _cmd, NSString *title, id identifier, NSString *discoverabilityTitle,
                           NSUInteger attributes, NSInteger state, id handler) {
    return sn_orig_UIAction_init(self, _cmd, SNTranslate(title), identifier, discoverabilityTitle, attributes, state, handler);
}

#pragma mark - UITableViewCell（清单类 cell 在 layout 后用配置渲染，这里再兜一遍）

static void (*sn_orig_UITableViewCell_layoutSubviews)(id, SEL);
static void sn_UITableViewCell_layoutSubviews(id self, SEL _cmd) {
    sn_orig_UITableViewCell_layoutSubviews(self, _cmd);
    if (SNViewIsSystemSettings((UIView *)self)) return;
    UIView *content = [(UITableViewCell *)self contentView];
    if (content) SNWalkView(content);
}

static void (*sn_orig_UITableView_willDisplayCell)(id, SEL, UITableViewCell *, NSIndexPath *);
static void sn_UITableView_willDisplayCell(id self, SEL _cmd, UITableViewCell *cell, NSIndexPath *indexPath) {
    sn_orig_UITableView_willDisplayCell(self, _cmd, cell, indexPath);
    if (!cell) return;
    if (SNViewIsSystemSettings((UIView *)cell)) return;
    SNWalkView(cell.contentView);
}

#pragma mark - UIViewController

static void (*sn_orig_UIViewController_setTitle)(id, SEL, NSString *);
static void sn_UIViewController_setTitle(id self, SEL _cmd, NSString *title) {
    sn_orig_UIViewController_setTitle(self, _cmd, SNTranslate(title));
}

static void (*sn_orig_UIViewController_viewDidAppear)(id, SEL, BOOL);
static void sn_UIViewController_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    sn_orig_UIViewController_viewDidAppear(self, _cmd, animated);
    SNRescanSoon();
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
    if (contextual) SNReplaceClass(contextual, @selector(contextualActionWithStyle:title:handler:), (IMP)sn_UIContextualAction_action, (IMP *)&sn_orig_UIContextualAction_action);

    Class actionCls = objc_getClass("UIAction");
    if (actionCls) {
        SNReplaceClass(actionCls, @selector(actionWithTitle:identifier:handler:), (IMP)sn_UIAction_action, (IMP *)&sn_orig_UIAction_action);
        SNReplaceInstance(actionCls, @selector(initWithTitle:identifier:discoverabilityTitle:attributes:state:handler:), (IMP)sn_UIAction_init, (IMP *)&sn_orig_UIAction_init);
    }

    Class cell = objc_getClass("UITableViewCell");
    if (cell) SNReplaceInstance(cell, @selector(layoutSubviews), (IMP)sn_UITableViewCell_layoutSubviews, (IMP *)&sn_orig_UITableViewCell_layoutSubviews);

    Class table = objc_getClass("UITableView");
    if (table) SNReplaceInstance(table, @selector(willDisplayCell:forRowAtIndexPath:), (IMP)sn_UITableView_willDisplayCell, (IMP *)&sn_orig_UITableView_willDisplayCell);

    Class vc = objc_getClass("UIViewController");
    if (vc) {
        SNReplaceInstance(vc, @selector(setTitle:), (IMP)sn_UIViewController_setTitle, (IMP *)&sn_orig_UIViewController_setTitle);
        SNReplaceInstance(vc, @selector(viewDidAppear:), (IMP)sn_UIViewController_viewDidAppear, (IMP *)&sn_orig_UIViewController_viewDidAppear);
    }

    // 载入标记：确认 dylib 真的被注入过（Filza 可见 /var/mobile/Library/Preferences/com.sini.senricn.plist）
    NSUserDefaults *marker = [[NSUserDefaults alloc] initWithSuiteName:@"com.sini.senricn"];
    [marker setObject:[NSDate date] forKey:@"loadedAt"];
    [marker setObject:@"1.1.3" forKey:@"version"];
    [marker synchronize];

    // 进程启动后先补扫几拍（覆盖启动即渲染 + Swift 异步回填）
    SNRescanSoon();
}
