// SenriCN —— Senri 简体中文汉化（运行时字符串替换）
// 目标进程：com.apple.Preferences（Senri 的通知记录 / 过滤 / 设置界面都在这里）
// 机制：不走 .strings 本地化，直接 hook 各 UIKit 文本入口 + 视图树兜底扫描
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "SenriCNStrings.h"

static NSString *SNTranslate(NSString *text);

#pragma mark - 词表查询

static NSString *SNNormalize(NSString *s) {
    // 去掉首尾空白与换行，统一小写，兼容 "..." 与 "…"
    NSString *t = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return t;
}

static NSString *SNTranslate(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return text;

    NSString *trimmed = SNNormalize(text);
    NSString *key = [trimmed lowercaseString];

    NSDictionary *map = SenriCNMap();
    NSString *hit = map[key];
    if (hit) return hit;

    // "sort by…" 这类省略号两种写法都试
    if ([key hasSuffix:@"…"]) {
        NSString *alt = [[key substringToIndex:key.length - 1] stringByAppendingString:@"..."];
        hit = map[alt];
        if (hit) return hit;
    }
    if ([key hasSuffix:@"..."]) {
        NSString *alt = [[key substringToIndex:key.length - 3] stringByAppendingString:@"…"];
        hit = map[alt];
        if (hit) return hit;
    }
    return text;   // 没命中就原样返回（中文再翻译会自然 miss，不会循环）
}

#pragma mark - 视图树兜底扫描

static void SNTranslateView(UIView *view);

static void SNTranslateViewController(UIViewController *vc) {
    if (!vc) return;
    // 标题 / 返回按钮
    NSString *t = SNTranslate(vc.navigationItem.title);
    if (t != vc.navigationItem.title) vc.navigationItem.title = t;

    for (UIBarButtonItem *item in vc.navigationItem.leftBarButtonItems)  item.title = SNTranslate(item.title);
    for (UIBarButtonItem *item in vc.navigationItem.rightBarButtonItems) item.title = SNTranslate(item.title);

    SNTranslateView(vc.view);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIViewController *child in vc.childViewControllers) SNTranslateViewController(child);
#pragma clang diagnostic pop
    SNTranslateViewController(vc.presentedViewController);
}

static void SNTranslateView(UIView *view) {
    if (!view) return;

    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        label.text = SNTranslate(label.text);
    } else if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        NSString *title = SNTranslate([button titleForState:UIControlStateNormal]);
        if (title) [button setTitle:title forState:UIControlStateNormal];
    } else if ([view isKindOfClass:[UITextField class]]) {
        UITextField *field = (UITextField *)view;
        field.placeholder = SNTranslate(field.placeholder);
    } else if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
        header.textLabel.text = SNTranslate(header.textLabel.text);
    } else if ([view isKindOfClass:[UISegmentedControl class]]) {
        UISegmentedControl *seg = (UISegmentedControl *)view;
        for (NSUInteger i = 0; i < seg.numberOfSegments; i++) {
            NSString *title = SNTranslate([seg titleForSegmentAtIndex:i]);
            if (title) [seg setTitle:title forSegmentAtIndex:i];
        }
    } else if ([view isKindOfClass:[UITabBar class]]) {
        for (UITabBarItem *item in ((UITabBar *)view).items) item.title = SNTranslate(item.title);
    }

    for (UIView *sub in view.subviews) SNTranslateView(sub);
}

// 有些界面是异步填充的（Swift 侧数据回来才 setText），出现后再补扫两次
static void SNRescan(void) {
    UIWindow *target = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (!w.rootViewController) continue;
            if (w.isKeyWindow) { target = w; break; }
            if (!target) target = w;   // 兜底：没有 keyWindow 就取第一个有根控制器的窗口
        }
        if (target.isKeyWindow) break;
    }
    if (!target) return;

    SNTranslateViewController(target.rootViewController);
}

static void SNRescanSoon(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SNRescan();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SNRescan();
    });
}

#pragma mark - Hooks

%hook UILabel
- (void)setText:(NSString *)text {
    %orig(SNTranslate(text));
}
%end

%hook UIButton
- (void)setTitle:(NSString *)title forState:(UIControlState)state {
    %orig(SNTranslate(title), state);
}
%end

%hook UIBarButtonItem
- (instancetype)initWithTitle:(NSString *)title style:(UIBarButtonItemStyle)style target:(id)target action:(SEL)action {
    return %orig(SNTranslate(title), style, target, action);
}
- (void)setTitle:(NSString *)title {
    %orig(SNTranslate(title));
}
%end

%hook UINavigationItem
- (void)setTitle:(NSString *)title {
    %orig(SNTranslate(title));
}
%end

%hook UITabBarItem
- (instancetype)initWithTitle:(NSString *)title image:(UIImage *)image tag:(NSInteger)tag {
    return %orig(SNTranslate(title), image, tag);
}
- (void)setTitle:(NSString *)title {
    %orig(SNTranslate(title));
}
%end

%hook UIAlertAction
+ (instancetype)actionWithTitle:(NSString *)title style:(UIAlertActionStyle)style handler:(void (^)(UIAlertAction *))handler {
    return %orig(SNTranslate(title), style, handler);
}
- (instancetype)initWithTitle:(NSString *)title style:(UIAlertActionStyle)style handler:(void (^)(UIAlertAction *))handler {
    return %orig(SNTranslate(title), style, handler);
}
%end

%hook UIAlertController
- (void)setTitle:(NSString *)title {
    %orig(SNTranslate(title));
}
- (void)setMessage:(NSString *)message {
    %orig(SNTranslate(message));
}
%end

%hook UIContextualAction
+ (instancetype)contextualActionWithStyle:(UIContextualActionStyle)style title:(NSString *)title handler:(UIContextualActionHandler)handler {
    return %orig(style, SNTranslate(title), handler);
}
%end

%hook UIAction
+ (instancetype)actionWithTitle:(NSString *)title image:(UIImage *)image identifier:(UIActionIdentifier)identifier handler:(UIActionHandler)handler {
    return %orig(SNTranslate(title), image, identifier, handler);
}
- (instancetype)initWithTitle:(NSString *)title image:(UIImage *)image identifier:(UIActionIdentifier)identifier handler:(UIActionHandler)handler {
    return %orig(SNTranslate(title), image, identifier, handler);
}
%end

%hook UIViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig(animated);
    SNRescanSoon();
}
%end

%ctor {
    // 进程起来先扫一遍，覆盖启动即渲染的界面
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SNRescan();
    });
}
