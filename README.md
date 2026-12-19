# SenriCN —— Senri 简体中文汉化源码

把 Senri（`com.sini.senri`，Antoine / sini921 源）的通知记录、过滤、设置界面汉化。
**不是**改 bundle 的 `.strings`，而是运行时替换 UIKit 文本：Senri 的界面是 Swift + Cephei 编译的，
原包 `Senri_CN.dylib` 用的就是这个思路，本工程是它的可维护源码版。

## 目录

```
SenriCN/
├── Tweak.x                  # 全部 hook（UILabel / UIButton / 导航栏 / Alert / 右键菜单 / 视图树兜底）
├── SenriCNStrings.m/.h      # 词表（英文 → 中文），改词只改这里
├── strings.tsv              # 同上的对照表，方便批量校对
├── control                  # deb 元数据
├── Makefile                 # Theos（arm64e + arm64，安装后只重启 Preferences）
├── layout/
│   └── Library/MobileSubstrate/DynamicLibraries/SenriCN.plist   # Filter: com.apple.Preferences
├── reference/
│   └── Senri_CN_original.dylib   # 原包汉化 dylib，仅供 diff / 对照，不参与编译
└── .github/workflows/build.yml   # CI 出包
```

## 为什么不是改 .strings

Senri 的可执行是 Swift 编译产物，界面文案以字面量形式烤进 `SenriPreferencesHook.dylib`
（`Notification Details`、`Exclude selected apps`、`Applications can be removed by swiping.` 等），
没有 `en.lproj` / `zh-Hans.lproj` 可改。原包的做法是在 `com.apple.Preferences` 进程里挂一个
53 KB 的 dylib，把 `UILabel setText:` 这类入口拦下来换成中文——本工程就是把这套逻辑写回源码。

## 覆盖的字符串（36 条，见 strings.tsv）

通知 / 无标题 / 你有新消息 / 通知详细信息 / 标题 / 应用程序 / 日期 / 常规 / 内容 / 副标题 /
通知记录 / 过滤 / 启用过滤 / 取消 / 程序过滤类型 / 添加程序 / 程序可以通过滑动删除。/
排除选择的程序 / 仅允许选择的程序 / 排序 / 删除 / 删除所有 / 无通知 / 用户程序 / 系统程序 /
选择程序 / 记录 / 确定要移除所有通知记录吗？ / 此操作将删除全部记录以及所有附件。/
复制标题 / 复制副标题 / 复制正文 / 移除 / 应用 ID / 附件 / 全部删除

另补了 3 条报错文案（图片显示失败 / 无法保存图片 / 日志写入成功）。

## 编译

```bash
export THEOS=~/theos
make clean package
# 产物：packages/com.sini.senricn_1.0.0_iphoneos-arm64e.deb
```

本机没有 Theos/编译器，编译交给 CI（`.github/workflows/build.yml`，push 或手动触发，
跑 `macos-latest` + `theos`，产物在 Actions artifacts）。也可以直接 `make` 到设备上跑。

## 隐根（roothide）注意

原包里 `Senri.dylib.roothidepatch`、`SenriPreferencesHook.dylib.roothidepatch` 都是指向
`/usr/lib/DynamicPatches/AutoPatches.dylib` 的软链，这是 roothide 的补丁触发标记。
自己出包时如果目标是隐根，需要在打包后补：

```
ln -s /usr/lib/DynamicPatches/AutoPatches.dylib \
  $PKG/Library/MobileSubstrate/DynamicLibraries/SenriCN.dylib.roothidepatch
```

或在 `layout/` 里预先放好同名软链（Theos 会原样带上）。本工程只做纯字符串替换、不碰私有符号，
隐根下通常不需要打补丁也能加载。

## 新增词条

1. 在 `SenriCNStrings.m` 的字典里加一行 `@"english lower case" : @"中文",`
2. 同步 `strings.tsv`
3. 重新出包，`killall -9 Preferences` 或直接重开设置

查询用的是「去首尾空白 + 转小写」，所以大小写不用管；
`sort by...` 与 `sort by…` 两种省略号都做了兼容。
