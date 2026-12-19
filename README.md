# SenriCN

Senri（`com.sini.senri`，iOS 通知记录插件）的简体中文汉化，注入 `com.apple.Preferences`。

Senri 是 Swift + Cephei 编译的，界面文案以字面量烤进 `SenriPreferencesHook.dylib`，没有
`zh-Hans.lproj` 可改。汉化走上游那套「运行时字符串替换」：钩子内同步翻译，按上游控制器白名单
定向，不做全局替换。

## 打包方式

`build.sh` 直接把 `reference/Senri_CN_original.dylib`（上游原版，53,024 B，逐字节一致）
拷进 deb，**不编译、不重签**，保留原版签名与链式重定位。这样行为与上游完全一致：
钩子内同步翻译、原版白名单定向，没有多拍延迟复扫，也没有额外的控制器链递归判定。

```
reference/Senri_CN_original.dylib  上游原版二进制（打包来源，勿改）
SenriCN.plist                      Filter → Bundles → com.apple.Preferences
control                            deb 元数据
build.sh                           拷贝原版二进制 + dpkg-deb 打包
.github/workflows/build.yml        CI：macos-latest，产物 artifact `SenriCN-deb`
```

## 目录里的源码文件（当前不参与编译）

`SenriCN.m` / `SenriCNStrings.h/.m` / `strings.tsv` 是早期用源码重编时留下的版本，
`build.sh` 现在不编译它们，仅作对照保留；改词以原版二进制内词表为准。

## 判定（上游原版行为）

上游 `Senri_CN.dylib` 的 `__cfstring` 前 10 条就是它的判定表：

```
NotificationRecordsViewController        NotificationDetailListViewController
NotificationBlocklistViewController      RNotificationBlocklistViewController
SNRNotificationBlocklistViewController   ApplicationSelectorViewController
ImageViewerController                    BulletinBoardController
PersonalOnboardingController             UIButtonLabel
```

## 编译 / 出包

```bash
brew install ldid dpkg
bash build.sh          # 产物 com.senrizh.cn_<Version>_iphoneos-arm64e.deb
```

CI 跑同一条命令，产物在 Actions 的 `SenriCN-deb` artifact 里。

## 已知约束

- 只注入 `com.apple.Preferences`；SpringBoard 侧的横幅文案不在此包范围。
- 原版二进制为 arm64 切片；arm64e 设备可原生运行。
- 早期记录里「原版 cfstring 指针未重定位会 SIGBUS」的判断经复核不成立：原版 `__cfstring`
  isa 指针同样是编码过的链式重定位指针，属链修复覆盖范围，与能正常加载的源码版一致。
