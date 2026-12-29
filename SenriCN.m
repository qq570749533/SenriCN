// SenriCN —— Senri 简体中文汉化（运行时字符串替换）
// 目标进程：com.apple.Preferences
//
// 钩子清单与上游 Senri_CN.dylib 构造函数逐块对齐（反汇编 reference/Senri_CN_original.dylib 确认）：
//   UILabel setText:
//   UIButton setTitle:forState:
//   UIBarButtonItem initWithTitle:style:target:action:
//   UIBarButtonItem setTitle:
//   UINavigationItem setTitle:
//   UIViewController setTitle:              ← 比上游多这一条（1.3.2 为修 Records 标题延迟加的）
//   UIAlertController alertControllerWithTitle:message:preferredStyle:
//   UIAlertController setMessage:
//   UIAlertAction actionWithTitle:style:handler:
//   UIAlertAction initWithTitle:style:handler:
//   UIContextualAction contextualActionWithStyle:title:handler:
//   UIAction actionWithTitle:identifier:handler:
//   UIAction initWithTitle:identifier:discoverabilityTitle:attributes:state:handler:
//   UIViewController viewDidAppear:
// 所有钩子都只是“调原实现，把文案换成中文”，不改变控制流、不改返回值、不碰数据源。
//
// 1.3.5：判定全部加缓存。热路径（setText: 这类全进程每秒成百上千次的入口）
// 原来每次都要 NSStringFromClass + containsString + 沿控制器链递归，
// 列表首屏铺 cell 时会把主线程拖住，表现就是进列表偶尔一片空白。
// 现在：进程级门禁（Senri 不在就一条 BOOL 放行）→ Class 指针缓存 → 控制器“代”缓存 → 窗口反查 0.08s 复用。
//
// 不依赖 CydiaSubstrate / Logos，只用 libobjc 的 method_setImplementation，
// rootless / roothide（/var/jb、.jbroot）下都能加载。
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>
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

// SNTranslate 未命中返回原文；但负缓存命中时返回的是先前存入的等值串，
// 指针不一定相同，故未命中判定要带等值比较。
static BOOL SNIsMiss(NSString *out, NSString *text) {
    return out == text || [out isEqualToString:text];
}

// 属性串里带附件（图标/徽标/缩略图）时整串不碰：替换正文会把附件一起抹掉，表现就是该行空白。
static BOOL HasAttachment(NSAttributedString *t) {
    if (![t isKindOfClass:[NSAttributedString class]] || t.length == 0) return NO;
    __block BOOL found = NO;
    [t enumerateAttribute:NSAttachmentAttributeName
                  inRange:NSMakeRange(0, t.length)
                  options:0
               usingBlock:^(id value, NSRange range, BOOL *stop) {
        if (value) { found = YES; *stop = YES; }
    }];
    return found;
}

static NSAttributedString *SNTranslateAttr(NSAttributedString *attr) {
    if (![attr isKindOfClass:[NSAttributedString class]] || attr.length == 0) return attr;
    // 带附件的属性串整串跳过，避免替换正文把图标/徽标抹掉导致该行空白。
    if (HasAttachment(attr)) return attr;
    NSString *translated = SNTranslate(attr.string);
    if (translated == attr.string) return attr;
    NSMutableAttributedString *m = [attr mutableCopy];
    [m replaceCharactersInRange:NSMakeRange(0, m.length) withString:translated];
    return m;
}

#pragma mark - 进程级门禁：Senri 不在这个进程里，钩子一律放行

static BOOL sSenriLoaded = NO;
static NSTimeInterval sLastProbe = 0;
static NSTimeInterval sLastImageScan = 0;

static NSTimeInterval SNNow(void) { return CACurrentMediaTime(); }

// Swift 运行时类名带模块前缀（SenriPreferencesHook.NotificationRecordsViewController），
// 模块名不确定，所以定点查失败后再扫一次已加载镜像的路径，找 "Senri" 字样。
static const char * const kSenriClassNames[] = {
    "NotificationRecordsViewController",
    "NotificationDetailListViewController",
    "NotificationBlocklistViewController",
    "RNotificationBlocklistViewController",
    "SNRNotificationBlocklistViewController",
    "ApplicationSelectorViewController",
    "ImageViewerController",
    "BulletinBoardController",
    "PersonalOnboardingController",
    NULL
};

static BOOL SNScanImagesForSenri(void) {
    // 必须排除自身镜像：本 dylib 就叫 SenriCN.dylib，路径含 "Senri"，
    // 不排除则首次扫描必然命中自己，进程门禁恒开、全进程走上下文判定。
    Dl_info selfInfo;
    const char *selfPath = NULL;
    if (dladdr((const void *)SNScanImagesForSenri, &selfInfo) && selfInfo.dli_fname) {
        selfPath = selfInfo.dli_fname;
    }
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || !strstr(name, "Senri")) continue;
        if (selfPath && strcmp(name, selfPath) == 0) continue;
        const char *base = strrchr(name, '/');
        base = base ? base + 1 : name;
        if (strncmp(base, "SenriCN", 7) == 0) continue;   // 自身（改名/拷贝路径兜底）
        return YES;
    }
    return NO;
}

static BOOL SNSenriLoaded(void) {
    if (sSenriLoaded) return YES;

    NSTimeInterval now = SNNow();
    if (sLastProbe != 0 && now - sLastProbe < 0.2) return NO;
    sLastProbe = now;

    for (int i = 0; kSenriClassNames[i]; i++) {
        if (objc_getClass(kSenriClassNames[i])) { sSenriLoaded = YES; return YES; }
    }
    // 镜像扫描比定点查贵，1s 最多一次
    if (now - sLastImageScan >= 1.0) {
        sLastImageScan = now;
        if (SNScanImagesForSenri()) { sSenriLoaded = YES; return YES; }
    }
    return NO;
}

#pragma mark - 类名判定（按 Class 指针缓存）

enum {
    SNClassFlagAllowed = 1 << 0,     // 属于 Senri
    SNClassFlagSystem  = 1 << 1,     // 系统设置页族（PS*）
};

typedef struct {
    BOOL allowed;
    BOOL system;
} SNClassInfo;

static NSMapTable *SNClassInfoCache(void) {
    static NSMapTable *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = [NSMapTable mapTableWithKeyOptions:(NSPointerFunctionsOpaqueMemory | NSPointerFunctionsOpaquePersonality)
                                      valueOptions:NSPointerFunctionsStrongMemory];
    });
    return table;
}

static SNClassInfo SNClassInfoFor(Class cls) {
    SNClassInfo info = { NO, NO };
    if (!cls) return info;

    NSMapTable *cache = SNClassInfoCache();
    NSNumber *hit = [cache objectForKey:(id)cls];
    if (!hit) {
        unsigned bits = 0;
        const char *name = class_getName(cls);
        if (name) {
            if (strstr(name, "Senri")) {
                bits |= SNClassFlagAllowed;      // Swift 模块名前缀兜住绝大多数情况
            } else {
                for (int i = 0; kSenriClassNames[i]; i++) {
                    if (strstr(name, kSenriClassNames[i])) { bits |= SNClassFlagAllowed; break; }
                }
            }
            if ((name[0] == 'P' && name[1] == 'S') ||
                strstr(name, "PreferencesListController") || strstr(name, "SettingsListController")) {
                bits |= SNClassFlagSystem;
            }
        }
        hit = @(bits);
        [cache setObject:hit forKey:(id)cls];
    }

    unsigned bits = hit.unsignedIntValue;
    info.allowed = (bits & SNClassFlagAllowed) ? YES : NO;
    info.system  = (bits & SNClassFlagSystem) ? YES : NO;
    return info;
}

static BOOL SNClassNameAllowed(Class cls) {
    for (; cls; cls = class_getSuperclass(cls)) {
        if (SNClassInfoFor(cls).allowed) return YES;
    }
    return NO;
}

#pragma mark - 当前最上层页面（30ms 内复用）

static UIViewController *SNTopVisibleVCRaw(void) {
    if (![NSThread isMainThread]) return nil;
    @try {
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
    } @catch (NSException *e) {
        return nil;
    }
}

static UIViewController *SNTopVisibleVC(void) {
    if (![NSThread isMainThread]) return nil;
    static UIViewController *cached = nil;
    static NSTimeInterval at = 0;
    NSTimeInterval now = SNNow();
    if (cached && now - at < 0.03) return cached;
    at = now;
    cached = SNTopVisibleVCRaw();
    return cached;
}

#pragma mark - 控制器判定（按代缓存，正负都缓）

static NSUInteger sGeneration = 1;
static char kSNVCKey;

// 控制器是否属于 Senri：先看类名，再看它承载的视图类名 / 直接子视图类名（覆盖 SwiftUI 容器）
static BOOL SNVCAllowed(UIViewController *vc) {
    if (!vc) return NO;
    @try {
        NSDictionary *cached = objc_getAssociatedObject(vc, &kSNVCKey);
        if (cached && [cached[@"gen"] unsignedIntegerValue] == sGeneration) {
            return [cached[@"ok"] boolValue];
        }

        BOOL ok = SNClassNameAllowed([vc class]);
        if (!ok && vc.isViewLoaded) {
            UIView *root = vc.view;
            if (root && SNClassNameAllowed([root class])) ok = YES;
            if (!ok && root) {
                for (UIView *sub in root.subviews) {
                    if (SNClassNameAllowed([sub class])) { ok = YES; break; }
                }
            }
        }
        // SwiftUI 托管控制器：自身类名没有线索，交给“当前最上层页面”判断
        if (!ok) {
            const char *name = class_getName([vc class]);
            if (name && strstr(name, "HostingController")) {
                UIViewController *top = SNTopVisibleVC();
                if (top && top != vc && SNClassNameAllowed([top class])) ok = YES;
            }
        }

        objc_setAssociatedObject(vc, &kSNVCKey, @{ @"gen": @(sGeneration), @"ok": @(ok) },
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return ok;
    } @catch (NSException *e) {
        return NO;
    }
}

// 当前最上层页面是否属于 Senri；alert / action / bar button 等无自身控制器的钩子统一走这个守卫。
static BOOL SNTopAllowed(void) {
    return SNVCAllowed(SNTopVisibleVC());
}

// 左滑动作专用：顶层页自身或其子控制器（嵌入式/SwiftUI 托管）属于 Senri 才算。
// 只往子控制器方向找，不查导航栈下层/presenting 链——Senri 页压在栈底时，
// 当前系统页的左滑动作不能跟着被译。
static BOOL SNVCOrChildAllowed(UIViewController *vc, int depth, int *budget) {
    if (!vc || depth > 6 || --(*budget) < 0) return NO;
    if (SNVCAllowed(vc)) return YES;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIViewController *child in vc.childViewControllers) {
        if (SNVCOrChildAllowed(child, depth + 1, budget)) return YES;
    }
#pragma clang diagnostic pop
    return NO;
}

static BOOL SNTopOrChildAllowed(void) {
    int budget = 32;
    return SNVCOrChildAllowed(SNTopVisibleVC(), 0, &budget);
}

// 沿控制器链判定；presented / presenting 互相指向，必须带访问集合打破 A↔B 环，
// 另外给访问预算，避免大控制器树上把主线程拖住。
static BOOL SNVCChainAllowedSeen(UIViewController *vc, int depth, int *budget,
                                 __unsafe_unretained UIViewController **seen, int *seenCount);

static BOOL SNVCChainAllowed(UIViewController *vc, int depth) {
    int budget = 32;
    __unsafe_unretained UIViewController *seen[64];   // 栈上小数组，不再每次判定分配 NSMutableSet
    int seenCount = 0;
    return SNVCChainAllowedSeen(vc, depth, &budget, seen, &seenCount);
}

static BOOL SNVCChainAllowedSeen(UIViewController *vc, int depth, int *budget,
                                 __unsafe_unretained UIViewController **seen, int *seenCount) {
    if (!vc || depth > 12) return NO;
    if (--(*budget) < 0) return NO;
    for (int i = 0; i < *seenCount; i++) if (seen[i] == vc) return NO;
    if (*seenCount < 64) seen[(*seenCount)++] = vc;
    if (SNVCAllowed(vc)) return YES;
    if (SNVCChainAllowedSeen(vc.presentingViewController, depth + 1, budget, seen, seenCount)) return YES;
    if (SNVCChainAllowedSeen(vc.presentedViewController, depth + 1, budget, seen, seenCount)) return YES;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)vc;
        if (SNVCChainAllowedSeen(nav.visibleViewController, depth + 1, budget, seen, seenCount)) return YES;
        for (UIViewController *v in nav.viewControllers) {
            if (SNVCChainAllowedSeen(v, depth + 1, budget, seen, seenCount)) return YES;
        }
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tab = (UITabBarController *)vc;
        if (SNVCChainAllowedSeen(tab.selectedViewController, depth + 1, budget, seen, seenCount)) return YES;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    for (UIViewController *child in vc.childViewControllers) {
        if (SNVCChainAllowedSeen(child, depth + 1, budget, seen, seenCount)) return YES;
    }
#pragma clang diagnostic pop
    return NO;
}

static BOOL SNVCIsSystemSettings(UIViewController *vc) {
    for (Class cls = [vc class]; cls; cls = class_getSuperclass(cls)) {
        if (SNClassInfoFor(cls).system) return YES;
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
// responder 链断掉，只能反查全窗口）。结果 0.08s 内复用，避免每个 label 都全窗口遍历一遍。
static BOOL SNAnyWindowHasSenriRaw(void) {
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

static BOOL SNAnyWindowHasSenri(void) {
    if (![NSThread isMainThread]) return NO;
    static BOOL cached = NO;
    static BOOL valid = NO;
    static NSTimeInterval at = 0;
    NSTimeInterval now = SNNow();
    if (valid && now - at < 0.08) return cached;
    at = now;
    valid = YES;
    cached = SNAnyWindowHasSenriRaw();
    return cached;
}

static BOOL SNContextAllowed(UIView *view) {
    if (!view) return NO;
    @try {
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
    } @catch (NSException *e) {
        return NO;
    }
}

#pragma mark - Hook 工具

// 方法归属校验：class_getInstanceMethod/class_getClassMethod 会返回继承来的方法，
// 对它直接 method_setImplementation 改的是超类实现，污染全体子类
// （如 UIBarButtonItem 的 setTitle: 实际归 UIBarItem，UITabBarItem 也会被挂上）。
// 归属本类才原地替换；继承来的用 class_addMethod 在本类加垫层，orig 仍指向超类实现。
// orig 已有值说明装过一次，直接返回防 orig 指向自己的钩子造成递归。
static BOOL SNClassOwnsMethod(Class cls, SEL sel) {
    unsigned int n = 0;
    Method *ms = class_copyMethodList(cls, &n);
    BOOL found = NO;
    for (unsigned int i = 0; i < n; i++) {
        if (method_getName(ms[i]) == sel) { found = YES; break; }
    }
    free(ms);
    return found;
}

static void SNReplaceInstance(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    if (!cls || (origOut && *origOut)) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    if (!orig || orig == newImp) return;
    if (SNClassOwnsMethod(cls, sel)) {
        if (origOut) *origOut = orig;
        method_setImplementation(m, newImp);
    } else if (class_addMethod(cls, sel, newImp, method_getTypeEncoding(m))) {
        if (origOut) *origOut = orig;
    }
    // 垫层加不上就不装，绝不退回去改超类；钩子没装上 orig 也不会被调用
}

static void SNReplaceClass(Class cls, SEL sel, IMP newImp, IMP *origOut) {
    if (!cls || (origOut && *origOut)) return;
    Method m = class_getClassMethod(cls, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    if (!orig || orig == newImp) return;
    Class meta = object_getClass(cls);
    if (SNClassOwnsMethod(meta, sel)) {
        if (origOut) *origOut = orig;
        method_setImplementation(m, newImp);
    } else if (class_addMethod(meta, sel, newImp, method_getTypeEncoding(m))) {
        if (origOut) *origOut = orig;
    }
}

#pragma mark - 视图树扫描

static void SNWalkView(UIView *view, int depth);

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
            if (!SNIsMiss(translated, title)) [button setTitle:translated forState:UIControlStateNormal];
        }
        return;
    }
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
        if (header.textLabel.text.length) header.textLabel.text = SNTranslate(header.textLabel.text);
    }
}

static void SNWalkView(UIView *view, int depth) {
    if (!view || depth > 40) return;
    SNTranslateLabelsIn(view);
    for (UIView *sub in view.subviews) SNWalkView(sub, depth + 1);
}

static void SNTranslateBarItems(NSArray<UIBarButtonItem *> *items) {
    for (UIBarButtonItem *item in items) {
        if (item.title.length) item.title = SNTranslate(item.title);
        SNWalkView(item.customView, 0);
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
    if (!SNSenriLoaded()) return;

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

            if (vc.isViewLoaded) SNWalkView(vc.view, 0);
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
    sGeneration++;               // 让缓存里的“否”重新有机会变“是”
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
    // 门禁关 / 非主线程直接放行；文本命中前置：未命中词表零上下文遍历，
    // 命中才判页面（SNTranslate 未命中返回原文指针本身）。
    if (!SNSenriLoaded() || ![NSThread isMainThread]) return sn_orig_UILabel_setText(self, _cmd, text);
    NSString *out = SNTranslate(text);
    if (SNIsMiss(out, text) || !SNContextAllowed((UIView *)self)) out = text;
    sn_orig_UILabel_setText(self, _cmd, out);
}

#pragma mark - UIButton setTitle:forState:

static void (*sn_orig_UIButton_setTitle)(id, SEL, NSString *, UIControlState);
static void sn_UIButton_setTitle(id self, SEL _cmd, NSString *title, UIControlState state) {
    if (!SNSenriLoaded() || ![NSThread isMainThread]) return sn_orig_UIButton_setTitle(self, _cmd, title, state);
    NSString *out = SNTranslate(title);
    if (SNIsMiss(out, title) || !SNContextAllowed((UIView *)self)) out = title;
    sn_orig_UIButton_setTitle(self, _cmd, out, state);
}

#pragma mark - UIBarButtonItem

static id (*sn_orig_UIBarButtonItem_init)(id, SEL, NSString *, UIBarButtonItemStyle, id, SEL);
static id sn_UIBarButtonItem_init(id self, SEL _cmd, NSString *title, UIBarButtonItemStyle style, id target, SEL action) {
    // target 通常就是创建它的控制器；按 target 判定，不依赖窗口/当前页面时序。
    NSString *out = title;
    if (SNSenriLoaded()) {
        NSString *translated = SNTranslate(title);
        if (!SNIsMiss(translated, title)) {
            BOOL allow = [target isKindOfClass:[UIViewController class]]
                ? SNVCChainAllowed((UIViewController *)target, 0)
                : SNVCChainAllowed(SNTopVisibleVC(), 0);
            if (allow) out = translated;
        }
    }
    return sn_orig_UIBarButtonItem_init(self, _cmd, out, style, target, action);
}

static void (*sn_orig_UIBarButtonItem_setTitle)(id, SEL, NSString *);
static void sn_UIBarButtonItem_setTitle(id self, SEL _cmd, NSString *title) {
    if (!SNSenriLoaded()) return sn_orig_UIBarButtonItem_setTitle(self, _cmd, title);
    NSString *out = SNTranslate(title);
    if (SNIsMiss(out, title) || !SNTopAllowed()) out = title;
    sn_orig_UIBarButtonItem_setTitle(self, _cmd, out);
}

#pragma mark - UINavigationItem setTitle:

static void (*sn_orig_UINavigationItem_setTitle)(id, SEL, NSString *);
static void sn_UINavigationItem_setTitle(id self, SEL _cmd, NSString *title) {
    if (!SNSenriLoaded()) return sn_orig_UINavigationItem_setTitle(self, _cmd, title);
    NSString *out = SNTranslate(title);
    if (SNIsMiss(out, title) || !SNTopAllowed()) out = title;
    sn_orig_UINavigationItem_setTitle(self, _cmd, out);
}

#pragma mark - UIAlertController

static id (*sn_orig_UIAlertController_alert)(id, SEL, NSString *, NSString *, UIAlertControllerStyle);
static id sn_UIAlertController_alert(id self, SEL _cmd, NSString *title, NSString *message, UIAlertControllerStyle style) {
    if (!SNSenriLoaded()) return sn_orig_UIAlertController_alert(self, _cmd, title, message, style);
    NSString *t = SNTranslate(title), *m = SNTranslate(message);
    if ((SNIsMiss(t, title) && SNIsMiss(m, message)) || !SNTopAllowed()) {
        return sn_orig_UIAlertController_alert(self, _cmd, title, message, style);
    }
    return sn_orig_UIAlertController_alert(self, _cmd, t, m, style);
}

static void (*sn_orig_UIAlertController_setMessage)(id, SEL, NSString *);
static void sn_UIAlertController_setMessage(id self, SEL _cmd, NSString *message) {
    if (!SNSenriLoaded()) return sn_orig_UIAlertController_setMessage(self, _cmd, message);
    NSString *out = SNTranslate(message);
    if (SNIsMiss(out, message) || !SNTopAllowed()) out = message;
    sn_orig_UIAlertController_setMessage(self, _cmd, out);
}

#pragma mark - UIAlertAction

static id (*sn_orig_UIAlertAction_action)(id, SEL, NSString *, UIAlertActionStyle, id);
static id sn_UIAlertAction_action(id self, SEL _cmd, NSString *title, UIAlertActionStyle style, id handler) {
    if (!SNSenriLoaded()) return sn_orig_UIAlertAction_action(self, _cmd, title, style, handler);
    NSString *out = SNTranslate(title);
    if (SNIsMiss(out, title) || !SNTopAllowed()) out = title;
    return sn_orig_UIAlertAction_action(self, _cmd, out, style, handler);
}

static id (*sn_orig_UIAlertAction_init)(id, SEL, NSString *, UIAlertActionStyle, id);
static id sn_UIAlertAction_init(id self, SEL _cmd, NSString *title, UIAlertActionStyle style, id handler) {
    if (!SNSenriLoaded()) return sn_orig_UIAlertAction_init(self, _cmd, title, style, handler);
    NSString *out = SNTranslate(title);
    if (SNIsMiss(out, title) || !SNTopAllowed()) out = title;
    return sn_orig_UIAlertAction_init(self, _cmd, out, style, handler);
}

#pragma mark - UIContextualAction

static id (*sn_orig_UIContextualAction_action)(id, SEL, UIContextualActionStyle, NSString *, id);
static id sn_UIContextualAction_action(id self, SEL _cmd, UIContextualActionStyle style, NSString *title, id handler) {
    // 左滑动作创建时当前页就是发起滑动的那页（浮层挂独立窗口只影响显示，不影响创建时机），
    // 所以按顶层页判定：不判的话 Preferences 里所有页面的 Remove/Delete 等通用词都会被译。
    if (!SNSenriLoaded()) return sn_orig_UIContextualAction_action(self, _cmd, style, title, handler);
    NSString *out = SNTranslate(title);
    if (SNIsMiss(out, title) || !SNTopOrChildAllowed()) out = title;
    return sn_orig_UIContextualAction_action(self, _cmd, style, out, handler);
}

#pragma mark - UIAction

static id (*sn_orig_UIAction_action)(id, SEL, NSString *, id, id);
static id sn_UIAction_action(id self, SEL _cmd, NSString *title, id identifier, id handler) {
    if (!SNSenriLoaded()) return sn_orig_UIAction_action(self, _cmd, title, identifier, handler);
    NSString *out = SNTranslate(title);
    if (SNIsMiss(out, title) || !SNTopAllowed()) out = title;
    return sn_orig_UIAction_action(self, _cmd, out, identifier, handler);
}

static id (*sn_orig_UIAction_init)(id, SEL, NSString *, id, NSString *, NSUInteger, NSInteger, id);
static id sn_UIAction_init(id self, SEL _cmd, NSString *title, id identifier, NSString *discoverabilityTitle,
                           NSUInteger attributes, NSInteger state, id handler) {
    if (!SNSenriLoaded()) {
        return sn_orig_UIAction_init(self, _cmd, title, identifier, discoverabilityTitle, attributes, state, handler);
    }
    NSString *out = SNTranslate(title);
    if (SNIsMiss(out, title) || !SNTopAllowed()) out = title;
    return sn_orig_UIAction_init(self, _cmd, out, identifier, discoverabilityTitle, attributes, state, handler);
}

#pragma mark - UIViewController

static void (*sn_orig_UIViewController_setTitle)(id, SEL, NSString *);
static void sn_UIViewController_setTitle(id self, SEL _cmd, NSString *title) {
    NSString *out = title;
    if (SNSenriLoaded()) {
        NSString *translated = SNTranslate(title);
        if (!SNIsMiss(translated, title) &&
            ![self isKindOfClass:[UINavigationController class]] &&
            ![self isKindOfClass:[UITabBarController class]] &&
            SNVCAllowed((UIViewController *)self)) {
            out = translated;
        }
    }
    sn_orig_UIViewController_setTitle(self, _cmd, out);
}

// 页面出现时是“自愈点”：哪怕进程门禁因为时序没打开，只要这里是 Senri 页面，立刻放行并补一遍翻译。
static void (*sn_orig_UIViewController_viewDidAppear)(id, SEL, BOOL);
static void sn_UIViewController_viewDidAppear(id self, SEL _cmd, BOOL animated) {
    sn_orig_UIViewController_viewDidAppear(self, _cmd, animated);
    if (SNVCAllowed((UIViewController *)self)) {
        sSenriLoaded = YES;
        SNRescanSoon();
    }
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

    SNSenriLoaded();      // 先探一次，Senri 早于本 dylib 加载时立刻打开门禁
    SNRescanSoon();
}
