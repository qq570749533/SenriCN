#!/bin/bash
# SenriCN 构建脚本
# 直接用 clang 编单切片 arm64e dylib，再手搓 deb（Intel 免 brew 入口）。
# 签名用系统 codesign 代 ldid，打包用 scripts/pack-deb.sh 代 dpkg-deb。
# 不用 Theos / Logos，因此不链接 CydiaSubstrate —— rootless / roothide（/var/jb、.jbroot）下都能加载。
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(awk '/^Version:/{print $2}' control)
ARCH=arm64e
OUT="com.senrizh.cn_${VERSION}_iphoneos-arm64e.deb"

rm -rf build
mkdir -p build/root/Library/MobileSubstrate/DynamicLibraries build/root/DEBIAN

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
echo "SDK: $SDK"

xcrun --sdk iphoneos clang \
  -dynamiclib -arch ${ARCH} -miphoneos-version-min=14.0 \
  -fobjc-arc -fblocks -Os -dead_strip -fvisibility=hidden \
  -isysroot "$SDK" \
  -framework UIKit -framework Foundation -framework QuartzCore \
  -install_name "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/SenriCN.dylib" \
  -o build/SenriCN.dylib \
  SenriCN.m SenriCNStrings.m

strip -x build/SenriCN.dylib
codesign -f -s - --digest-algorithm sha256 -i SenriCN.dylib build/SenriCN.dylib
chmod 755 build/SenriCN.dylib

cp build/SenriCN.dylib SenriCN.plist build/root/Library/MobileSubstrate/DynamicLibraries/
cp control build/root/DEBIAN/control
chmod 644 build/root/DEBIAN/control
chmod 755 build/root/DEBIAN

# 免 brew/dpkg：pack-deb.sh 用 tar+ar 组装（codesign 重签，失败即退出）
STAGE_DIR=build/root sh scripts/pack-deb.sh
echo "== built packages/$OUT"
ls -la packages/
