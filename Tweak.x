// SenriCN —— Senri 简体中文汉化（运行时字符串替换）
// 目标进程：com.apple.Preferences（Senri 的通知记录 / 过滤 / 设置界面都在这里）
// 机制：不走 .strings 本地化，直接 hook 各 UIKit 文本入口 + 视图树兜底扫描
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "SenriCNStrings.h"

#pragma clang diagnostic ignored "-Wunguarded-availability"
#pragma clang diagnostic ignored "-Wunguarded-availability-new"

static NSString *SNTranslate(NSString *text);

#pragma mark - 词表查询

static NSString *SNTranslate(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return text;

    // 去掉首尾空白与换行，统一小写后查表
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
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

// NSAttributedString 版本：保留原有属性，只换字符
static NSAttributedString *SNTranslateAttributed(NSAttributedString *attr) {
    if (![attr isKindOfClass:[NSAttributedString class]] || attr.length == 0) return attr;
    NSString *translated = SNTranslate(attr.string);
    if (translated == attr.string) return attr;
    NSMutableAttributedString *m = [attr mutableCopy];
    [m replaceCharactersInRange:NSMakeRange(0, m.length) withString:translated];
    return m;
}

#pragma mark - 视图树兜底扫描

static void SNTranslateView(UIView *view);

static void SNTranslateViewController(UIViewController *vc) {
    if (!vc) return;

    NSString *t = SNTranslate(vc.title);
    if (t != vc.title) vc.title = t;

    NSString *navTitle = SNTranslate(vc.navigationItem.title);
    if (navTitle != vc.navigationItem.title) vc.navigationItem.title = navTitle;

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
        if (label.attributedText.length) label.attributedText = SNTranslateAttributed(label.attributedText);
        else label.text = SNTranslate(label.text);
    } else if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        NSString *title = [button titleForState:UIControlStateNormal];
        if (title) [button setTitle:SNTranslate(title) forState:UIControlStateNormal];
        NSAttributedString *attr = [button attributedTitleForState:UIControlStateNormal];
        if (attr.length) [button setAttributedTitle:SNTranslateAttributed(attr) forState:UIControlStateNormal];
    } else if ([view isKindOfClass:[UITextField class]]) {
        UITextField *field = (UITextField *)view;
        field.placeholder = SNTranslate(field.placeholder);
    } else if ([view isKindOfClass:[UISearchBar class]]) {
        UISearchBar *bar = (UISearchBar *)view;
        bar.placeholder = SNTranslate(bar.placeholder);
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

// 有些界面是异步填充的（Swift 侧数据回来才 setText），出现后多补扫几次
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
    // Swift 列表数据是异步回来的，分几拍补扫，覆盖「先出骨架、后填文字」
    static const double delays[] = {0.05, 0.30, 0.80, 1.60, 3.00};
    for (int i = 0; i < 5; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            SNRescan();
        });
    }
}

#pragma mark - Hooks: 标签 / 按钮 / 输入框

%hook UILabel
- (void)setText:(NSString *)text {
    %orig(SNTranslate(text));
}
- (void)setAttributedText:(NSAttributedString *)attributedText {
    %orig(SNTranslateAttributed(attributedText));
}
%end

%hook UIButton
- (void)setTitle:(NSString *)title forState:(UIControlState)state {
    %orig(SNTranslate(title), state);
}
- (void)setAttributedTitle:(NSAttributedString *)title forState:(UIControlState)state {
    %orig(SNTranslateAttributed(title), state);
}
%end

// iOS 15+ 的 UIButtonConfiguration：Senri 的按钮走这条，不经过 setTitle:forState:
%hook UIButtonConfiguration
- (void)setTitle:(NSString *)title {
    %orig(SNTranslate(title));
}
%end

%hook UITextField
- (void)setPlaceholder:(NSString *)placeholder {
    %orig(SNTranslate(placeholder));
}
%end

%hook UISearchBar
- (void)setPlaceholder:(NSString *)placeholder {
    %orig(SNTranslate(placeholder));
}
%end

// 设置风格 cell：Senri 的记录 / 过滤列表用的是这个
%hook UIListContentConfiguration
- (void)setText:(NSString *)text {
    %orig(SNTranslate(text));
}
- (void)setSecondaryText:(NSString *)text {
    %orig(SNTranslate(text));
}
%end

%hook UISegmentedControl
- (void)setTitle:(NSString *)title forSegmentAtIndex:(NSUInteger)segment {
    %orig(SNTranslate(title), segment);
}
%end

%hook UITextView
- (void)setText:(NSString *)text {
    %orig(SNTranslate(text));
}
- (void)setAttributedText:(NSAttributedString *)attributedText {
    %orig(SNTranslateAttributed(attributedText));
}
%end

%hook UIRefreshControl
- (void)setAttributedTitle:(NSAttributedString *)title {
    %orig(SNTranslateAttributed(title));
}
%end

#pragma mark - Hooks: 导航 / 标签栏

%hook UIViewController
- (void)setTitle:(NSString *)title {
    %orig(SNTranslate(title));
}
- (void)viewDidAppear:(BOOL)animated {
    %orig(animated);
    SNRescanSoon();
}
%end

%hook UINavigationItem
- (void)setTitle:(NSString *)title {
    %orig(SNTranslate(title));
}
- (void)setBackButtonTitle:(NSString *)title {
    %orig(SNTranslate(title));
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

%hook UITabBarItem
- (instancetype)initWithTitle:(NSString *)title image:(UIImage *)image tag:(NSInteger)tag {
    return %orig(SNTranslate(title), image, tag);
}
- (void)setTitle:(NSString *)title {
    %orig(SNTranslate(title));
}
%end

#pragma mark - Hooks: 弹窗 / 菜单 / 右键菜单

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

%hook UIMenu
+ (instancetype)menuWithTitle:(NSString *)title children:(NSArray<UIMenuElement *> *)children {
    return %orig(SNTranslate(title), children);
}
+ (instancetype)menuWithTitle:(NSString *)title image:(UIImage *)image identifier:(UIMenuIdentifier)identifier options:(UIMenuOptions)options children:(NSArray<UIMenuElement *> *)children {
    return %orig(SNTranslate(title), image, identifier, options, children);
}
%end

#pragma mark - 启动补扫

%ctor {
    // 进程起来先扫一遍，覆盖启动即渲染的界面
    SNRescanSoon();
}
