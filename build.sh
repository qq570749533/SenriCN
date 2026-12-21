#!/bin/bash
# SenriCN 构建脚本
# 直接用 clang 编单切片 arm64e dylib，再手搓 deb。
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

COMMON=(-dynamiclib -arch ${ARCH} -miphoneos-version-min=14.0
        -fobjc-arc -fblocks -O2 -fvisibility=hidden
        -isysroot "$SDK"
        -framework UIKit -framework Foundation -framework QuartzCore
        -install_name "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/SenriCN.dylib"
        -o build/SenriCN.dylib
        SenriCN.m SenriCNStrings.m)

# roothide 上带 LC_DYLD_CHAINED_FIXUPS 的 dylib 需要同名 .roothidepatch 软链才能被 AutoPatches 重定位。
# 优先用经典链接器产出经典 bind 表（无 chained fixups），就不需要软链；失败再回退默认链接器。
if ! xcrun --sdk iphoneos clang "${COMMON[@]}" -Wl,-ld_classic 2>/dev/null; then
  echo "ld_classic 不可用，回退默认链接器"
  xcrun --sdk iphoneos clang "${COMMON[@]}"
fi

strip -x build/SenriCN.dylib
ldid -S build/SenriCN.dylib
chmod 755 build/SenriCN.dylib

cp build/SenriCN.dylib SenriCN.plist build/root/Library/MobileSubstrate/DynamicLibraries/
cp control build/root/DEBIAN/control
chmod 644 build/root/DEBIAN/control
chmod 755 build/root/DEBIAN

dpkg-deb -Zxz -b build/root "$OUT"
echo "== built $OUT"
dpkg-deb -c "$OUT"
