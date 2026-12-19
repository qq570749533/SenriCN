// SenriCN —— Senri 简体中文汉化（运行时字符串替换，按控制器限定范围）
// 目标进程：com.apple.Preferences
//
// 与原包 Senri_CN.dylib 一致的实现方式：不依赖 CydiaSubstrate / Logos，只用 libobjc
// 的 method_setImplementation 保存原 IMP 再回调，链接 Foundation/UIKit 即可，
// rootless / roothide 下都能加载。
//
// 1.1.2 起翻译范围收紧到 Senri 自己的 9 个控制器子树（见 SNClassIsSenri），
// 设置 App 里其它系统页面一律不碰，避免把「通用 / 通知 / 日期 / 取消」这类通用词改掉。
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

#pragma mark - 只认 Senri 的控制器

// 这 9 个类名取自 SenriPreferencesHook.dylib 的 __cstring（Swift 侧真实类名）
static BOOL SNClassIsSenri(NSString *cls) {
    if (cls.length == 0) return NO;
    static NSArray<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[
            @"NotificationRecordsViewController",
            @"NotificationDetailListViewController",
            @"NotificationBlocklistViewController",
            @"RNotificationBlocklistViewController",
            @"SNRNotificationBlocklistViewController",
            @"ApplicationSelectorViewController",
            @"ImageViewerController",
            @"BulletinBoardController",
            @"PersonalOnboardingController",
        ];
    });
    for (NSString *name in names) {
        if ([cls containsString:name]) return YES;
    }
    return NO;
}

static BOOL SNVCNeedsTranslation(UIViewController *vc) {
    if (!vc) return NO;
    for (Class cls = [vc class]; cls; cls = class_getSuperclass(cls)) {
        if (SNClassIsSenri(NSStringFromClass(cls))) return YES;
    }
    return NO;
}

// 顺着 nextResponder 找到这个 view 所属的控制器
static UIViewController *SNOwningViewController(UIView *view) {
    UIResponder *responder = view;
    while (responder) {
        if ([responder isKindOfClass:[UIViewController class]]) return (UIViewController *)responder;
        responder = [responder nextResponder];
    }
    return nil;
}

static BOOL SNViewIsInSenri(UIView *view) {
    return SNVCNeedsTranslation(SNOwningViewController(view));
}

#pragma mark - 视图树翻译

static void SNWalkView(UIView *view);

static void SNTranslateOneView(UIView *view) {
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
        NSString *text = SNTranslate(header.textLabel.text);
        if (text != header.textLabel.text) header.textLabel.text = text;
    }
}

static void SNWalkView(UIView *view) {
    if (!view) return;
    SNTranslateOneView(view);
    for (UIView *sub in view.subviews) SNWalkView(sub);
}

static void SNTranslateBarItems(NSArray<UIBarButtonItem *> *items) {
    for (UIBarButtonItem *item in items) {
        NSString *translated = SNTranslate(item.title);
        if (translated != item.title) item.title = translated;
        SNWalkView(item.customView);
    }
}

static void SNTranslateNavigationItem(UINavigationItem *item) {
    if (!item) return;
    if (item.title.length) {
        NSString *translated = SNTranslate(item.title);
        if (translated != item.title) item.title = translated;
    }
    if (item.leftBarButtonItem) SNTranslateBarItems(@[item.leftBarButtonItem]);
    if (item.rightBarButtonItem) SNTranslateBarItems(@[item.rightBarButtonItem]);
    if (item.leftBarButtonItems) SNTranslateBarItems(item.leftBarButtonItems);
    if (item.rightBarButtonItems) SNTranslateBarItems(item.rightBarButtonItems);
}

// 翻一个 Senri 控制器子树（含它自己弹出的弹窗）
static void SNTranslateSenriSubtree(UIViewController *vc) {
    if (!vc) return;

    if (vc.title.length) {
        NSString *translated = SNTranslate(vc.title);
        if (translated != vc.title) vc.title = translated;
    }
    SNTranslateNavigationItem(vc.navigationItem);

    UINavigationBar *bar = vc.navigationController.navigationBar;
    if (bar) for (UINavigationItem *item in bar.items) SNTranslateNavigationItem(item);

    SNWalkView(vc.view);

    UIViewController *presented = vc.presentedViewController;
    if (presented) {
        if ([presented isKindOfClass:[UIAlertController class]]) {
            UIAlertController *alert = (UIAlertController *)presented;
            NSString *title = SNTranslate(alert.title);
            if (title != alert.title) alert.title = title;
            NSString *message = SNTranslate(alert.message);
            if (message != alert.message) alert.message = message;
        }
        SNWalkView(presented.view);
        for (UIViewController *child in presented.childViewControllers) SNTranslateSenriSubtree(child);
    }

    for (UIViewController *child in vc.childViewControllers) {
        SNTranslateSenriSubtree(child);
    }
}

static void SNRescanTree(UIViewController *vc) {
    if (!vc) return;
    if (SNVCNeedsTranslation(vc)) {
        SNTranslateSenriSubtree(vc);
        return;
    }
    for (UIViewController *child in vc.childViewControllers) SNRescanTree(child);
    if (vc.presentedViewController) SNRescanTree(vc.presentedViewController);
    if ([vc isKindOfClass:[UINavigationController class]]) {
        SNRescanTree(((UINavigationController *)vc).visibleViewController);
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        SNRescanTree(((UITabBarController *)vc).selectedViewController);
    }
}

static void SNRescan(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            SNRescanTree(window.rootViewController);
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

#pragma mark - Hook 工具

static void SNReplaceInstance(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    if (origOut) *origOut = method_getImplementation(m);
    method_setImplementation(m, newImp);
}

#pragma mark - UILabel

static void (*sn_orig_UILabel_setText)(id, SEL, NSString *);
static void sn_UILabel_setText(id self, SEL _cmd, NSString *text) {
    if (SNViewIsInSenri((UIView *)self)) text = SNTranslate(text);
    sn_orig_UILabel_setText(self, _cmd, text);
}

static void (*sn_orig_UILabel_setAttributedText)(id, SEL, NSAttributedString *);
static void sn_UILabel_setAttributedText(id self, SEL _cmd, NSAttributedString *text) {
    if (SNViewIsInSenri((UIView *)self)) text = SNTranslateAttr(text);
    sn_orig_UILabel_setAttributedText(self, _cmd, text);
}

#pragma mark - UITableViewCell / UITableView

static void (*sn_orig_UITableViewCell_layoutSubviews)(id, SEL);
static void sn_UITableViewCell_layoutSubviews(id self, SEL _cmd) {
    sn_orig_UITableViewCell_layoutSubviews(self, _cmd);
    UITableViewCell *cell = (UITableViewCell *)self;
    if (!SNViewIsInSenri(cell)) return;
    SNWalkView(cell.contentView);
}

static void (*sn_orig_UITableView_willDisplayCell)(id, SEL, UITableViewCell *, NSIndexPath *);
static void sn_UITableView_willDisplayCell(id self, SEL _cmd, UITableViewCell *cell, NSIndexPath *indexPath) {
    sn_orig_UITableView_willDisplayCell(self, _cmd, cell, indexPath);
    if (!SNViewIsInSenri(cell)) return;
    SNWalkView(cell.contentView);
}

#pragma mark - UIViewController

static void (*sn_orig_UIViewController_viewDidAppear)(id, SEL, BOOL);
static void sn_UIViewController_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    sn_orig_UIViewController_viewDidAppear(self, _cmd, animated);
    UIViewController *vc = (UIViewController *)self;
    if (SNVCNeedsTranslation(vc)) {
        SNTranslateSenriSubtree(vc);
        SNRescanSoon();
    }
}

#pragma mark - 安装

__attribute__((constructor)) static void SNInstallHooks(void) {
    Class label = objc_getClass("UILabel");
    if (label) {
        SNReplaceInstance(label, @selector(setText:), (IMP)sn_UILabel_setText, (IMP *)&sn_orig_UILabel_setText);
        SNReplaceInstance(label, @selector(setAttributedText:), (IMP)sn_UILabel_setAttributedText, (IMP *)&sn_orig_UILabel_setAttributedText);
    }

    Class cell = objc_getClass("UITableViewCell");
    if (cell) SNReplaceInstance(cell, @selector(layoutSubviews), (IMP)sn_UITableViewCell_layoutSubviews, (IMP *)&sn_orig_UITableViewCell_layoutSubviews);

    Class table = objc_getClass("UITableView");
    if (table) SNReplaceInstance(table, @selector(willDisplayCell:forRowAtIndexPath:), (IMP)sn_UITableView_willDisplayCell, (IMP *)&sn_orig_UITableView_willDisplayCell);

    Class vc = objc_getClass("UIViewController");
    if (vc) SNReplaceInstance(vc, @selector(viewDidAppear:), (IMP)sn_UIViewController_viewDidAppear, (IMP *)&sn_orig_UIViewController_viewDidAppear);

    // 加载标记（Filza 可见 /var/mobile/Library/Preferences/com.sini.senricn.plist）
    NSUserDefaults *marker = [[NSUserDefaults alloc] initWithSuiteName:@"com.sini.senricn"];
    [marker setObject:[NSDate date] forKey:@"loadedAt"];
    [marker setObject:@"1.1.2" forKey:@"version"];
    [marker synchronize];

    SNRescanSoon();
}
