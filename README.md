# SenriCN

Senri（`com.sini.senri`，iOS 通知记录插件）的简体中文汉化，注入 `com.apple.Preferences`。

不是改 bundle 的 `.strings`——Senri 是 Swift + Cephei 编译的，界面文案以字面量烤进
`SenriPreferencesHook.dylib`，没有 `zh-Hans.lproj` 可改。本工程把上游那套“运行时字符串替换”
写成了可维护源码，且不依赖 CydiaSubstrate / Logos，只用 `libobjc` 的
`method_setImplementation`，因此 rootless / roothide（`/var/jb`、`.jbroot`）下都能加载。

## 为什么不用 Theos

Theos + Logos 生成的 dylib 硬链接 `/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate`，
roothide 上该路径不存在，包能装但**运行时根本不加载**（早期 1.0.x 全踩在这）。
现在改用 clang 直编 + 原生 swizzle，依赖只剩 UIKit / Foundation / libobjc / libSystem。

## 目录

```
SenriCN.m            hook 与判定逻辑
SenriCNStrings.h/.m  词表（36 对，改词只改这里）
strings.tsv          词表源文件（对照 / 批量校对用）
SenriCN.plist        Filter → Bundles → com.apple.Preferences
control              deb 元数据
build.sh             clang 编译 + dpkg-deb 打包
.github/workflows/build.yml   CI：macos-latest，产物 artifact `SenriCN-deb`
```

## 判定：只翻 Senri 自己的页面

上游 `Senri_CN.dylib` 的 `__cfstring` 前 10 条就是它的判定表，这里照抄
（改用 `containsString:` 匹配，因为 Swift 运行时类名带模块前缀，
形如 `SenriPreferencesHook.NotificationDetailListViewController`，全等比较永远不命中）：

```
NotificationRecordsViewController        NotificationDetailListViewController
NotificationBlocklistViewController      RNotificationBlocklistViewController
SNRNotificationBlocklistViewController   ApplicationSelectorViewController
ImageViewerController                    BulletinBoardController
PersonalOnboardingController             UIButtonLabel
```

三级判定，任一命中即翻译：

1. `SNVCAllowed(vc)`：类名含 `Senri` 或命中上表；命中结果用关联对象缓存。
   **只缓存命中、不缓存判否**——判否缓存会把还没建完的页面永久锁成英文。
2. `SNVCChainAllowed(vc)`：沿 `presenting` / `presented` / `visibleViewController` /
   `childViewControllers` 递归（深度 ≤ 12），覆盖弹窗与容器控制器。
3. `SNContextAllowed(view)`：走视图的 `nextResponder` 链；链上没有控制器就反查所有窗口的
   `rootViewController`；如果链上第一个控制器是 `PS*`（系统设置页族）直接拒绝。

## Hook 清单

| 入口 | 用途 |
|---|---|
| `UILabel setText:` | 正文、分组标题 |
| `UIButton setTitle:forState:` | 按钮 |
| `UIBarButtonItem initWithTitle:style:target:action:` | 导航栏按钮，**按 target 判定**，与页面时序无关 |
| `UIBarButtonItem setTitle:` / `UINavigationItem setTitle:` | 标题回写 |
| `UINavigationBar layoutSubviews` | 每次重排把 item 标题重清一遍，压掉英文回写 |
| `UITabBarItem initWithTitle:image:tag:` / `setTitle:` | 标签栏 |
| `UIAlertController` 类方法 + `setTitle:` / `setMessage:` | 弹窗 |
| `UIAlertAction` 类方法 + `initWithTitle:style:handler:` | 弹窗按钮 |
| `UIContextualAction` 类方法 + `initWithStyle:title:handler:` | 左滑菜单项 |
| `UISwipeActionsConfiguration configurationWithActions:` | 组装时直接改 action 的 `_title` ivar |
| `UITableViewCell layoutSubviews` / `UITableView willDisplayCell:` | cell 渲染后兜底 |
| `UIView didMoveToWindow` | 新视图挂载即翻，只翻未打标的子树（父子不重复遍历） |
| `UIViewController viewDidAppear:` | 整页 BFS 复扫，0 / 0.08 / 0.25 / 0.6 / 1.2 / 2.5 秒六拍 |

## 性能

- `SNTranslate` 先做 ASCII 快筛：含非 ASCII（中文、emoji）直接返回，不进哈希查找；
  结果走 `NSCache`（countLimit 256），`setText:` 高频调用下不重复 transform。
- 判定结果按 VC 关联对象缓存，只存命中。
- 视图挂载翻译会给子树打标，父视图整棵翻过的部分子视图不再重复走。
- 编译带 `-O2 -fvisibility=hidden`，产物 `strip -x`。

## 词表策略

36 对里 12 条是通用短词（`cancel`、`body`、`general`、`date`、`title`、`application`、
`subtitle`、`filter`、`records`、`attachments`、`remove`、`delete all`），它们只在 Senri
页面内翻译；任何“全局替换 / 长句免判定”的做法都会撞系统页（`Cancel`、`Body` 都实测误伤过）。

## 编译

```bash
brew install ldid dpkg
bash build.sh          # 产物 com.sini.senricn_<Version>_iphoneos-arm64e.deb
```

CI 跑同一条命令，产物在 Actions 的 `SenriCN-deb` artifact 里。

## 已知约束

- 上游原版 `Senri_CN.dylib`（53,024 B）**不能直接复用**：它带 `LC_DYLD_CHAINED_FIXUPS`
  且没有 `.roothidepatch` 软链，被 roothide 映射到 `TweakInject/` 后 `__DATA.__cfstring`
  指针未重定位，进设置必崩（SIGBUS，`objc_msgSend(retain)` 里读到野 isa）。必须用本工程编译的产物。
- 只注入 `com.apple.Preferences`；SpringBoard 侧的横幅文案不在此包范围。

## 新增词条

1. `SenriCNStrings.m` 字典里加一行 `@"english lower case" : @"中文",`
2. 同步 `strings.tsv`
3. 重新出包，`killall -9 Preferences` 或重开设置

查询是「去首尾空白 + 转小写」，大小写不用管；`sort by...` 与 `sort by…` 两种省略号都兼容。
