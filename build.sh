#!/bin/bash
# 直接打包上游原版 Senri_CN.dylib（逐字节一致），不编译、不重签。
# 原版在钩子内同步翻译、按上游白名单定向：无多拍延迟复扫、无额外控制器链递归判定。
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(awk '/^Version:/{print $2}' control)
ARCH=arm64e
OUT="com.senrizh.cn_${VERSION}_iphoneos-arm64e.deb"

rm -rf build
mkdir -p build/root/Library/MobileSubstrate/DynamicLibraries build/root/DEBIAN

cp reference/Senri_CN_original.dylib build/root/Library/MobileSubstrate/DynamicLibraries/SenriCN.dylib
chmod 755 build/root/Library/MobileSubstrate/DynamicLibraries/SenriCN.dylib
cp SenriCN.plist build/root/Library/MobileSubstrate/DynamicLibraries/
cp control build/root/DEBIAN/control
chmod 644 build/root/DEBIAN/control
chmod 755 build/root/DEBIAN

dpkg-deb -Zxz -b build/root "$OUT"
echo "== built $OUT"
dpkg-deb -c "$OUT"
