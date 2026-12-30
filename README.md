# Senri简体中文包

Senri简体中文包：Senri 设置界面简体中文汉化（thin arm64e / RootHide）

## 基本信息

- 包名：`com.senrizh.cn`
- 当前版本：`1.3.8`
- 架构：`iphoneos-arm64e`
- 依赖：`mobilesubstrate, firmware (>= 14.0)`
- 构建：GitHub Actions，Intel 免 brew（macos-15-intel）

## 详细说明

Senri（`com.sini.senri`，iOS 通知记录插件）的简体中文汉化，注入 `com.apple.Preferences`。

Senri 是 Swift + Cephei 编译的，界面文案以字面量烤进 `SenriPreferencesHook.dylib`，没有
`zh-Hans.lproj` 可改。汉化走上游那套「运行时字符串替换」：钩子内同步翻译，按上游控制器白名单
定向，不做全局替换。

## 打包方式

`build.sh` 用 clang 编单切片 **arm64e** dylib（libobjc 原生 method_setImplementation，不链接
CydiaSubstrate / Logos），再手搓 deb。不直接复用上游 53KB 原版二进制：那份是旧 arm64e ABI 产物，
在本机 iOS 16.5 roothide 上需要额外装 Legacy arm64e Support 依赖才能加载，故改为源码重编。

```
SenriCN.m            hook 与判定逻辑
SenriCNStrings.h/.m  词表（改词只改这里）
strings.tsv          词表源文件（对照 / 批量校对用）
SenriCN.plist        Filter → Bundles → com.apple.Preferences
control              deb 元数据
build.sh             clang 编译 + codesign 签名 + pack-deb 打包
scripts/pack-deb.sh  免 brew/dpkg 打包
.github/workflows/build.yml   CI：macos-15-intel 免 brew，产物 artifact `SenriCN-deb`
reference/           上游原版二进制存档（不参与打包，仅对照）
```

## 判定（上游原版行为）

上游 `Senri_CN.dylib` 的 `__cfstring` 前 10 条就是它的判定表：

```
NotificationRecordsViewController        NotificationDetailListViewController
NotificationBlocklistViewController      RNotificationBlocklistViewController
SNRNotificationBlocklistViewController   ApplicationSelectorViewController
ImageViewerController                    BulletinBoardController
PersonalOnboardingController
```

## 性能 / 延迟口径

- 钩子内同步翻译；复扫只跑立即 + 0.12s 两拍兜底，不拉长尾多拍，避免中文延迟翻出和多遍全树复扫卡顿。
- 控制器链递归带访问集合打破 presented/presented 环，弹窗后不再死循环。
- 判定结果按 VC 关联对象缓存，只存命中；`SNTranslate` 先做 ASCII 快筛 + NSCache。
- `SNTranslateAttr` 先检测 `NSTextAttachment`，带附件的属性串整串跳过、原样返回，避免替换正文把图标/徽标抹掉导致该行空白。

## 编译 / 出包

```bash
brew install ldid dpkg
bash build.sh          # 产物 packages/com.senrizh.cn_<Version>_iphoneos-arm64e.deb
```

CI 跑同一条命令，产物在 Actions 的 `SenriCN-deb` artifact 里。

## 已知约束

- 只注入 `com.apple.Preferences`；SpringBoard 侧的横幅文案不在此包范围。
- 直接复用上游客制二进制会触发旧 ABI 依赖（Legacy arm64e Support），本包用源码重编规避。
