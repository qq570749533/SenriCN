#!/bin/bash
# 直接用 clang 编译单切片 arm64e dylib，再手搓 deb
# 不用 Theos / Logos，因此不会链接 CydiaSubstrate —— 与上游 Senri_CN.dylib 的依赖完全一致，
# rootless / roothide（/var/jb、.jbroot）下都能正常加载。
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(awk '/^Version:/{print $2}' control)
ARCH=arm64e
OUT="com.sini.senricn_${VERSION}_iphoneos-arm64e.deb"

rm -rf build
mkdir -p build/root/Library/MobileSubstrate/DynamicLibraries build/root/DEBIAN

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
echo "SDK: $SDK"

MODE="${1:-source}"

if [ "$MODE" = "upstream" ]; then
  echo "== 使用上游原版二进制（行为与原包逐字节一致）"
  cp reference/Senri_CN_original.dylib build/SenriCN.dylib
else
xcrun --sdk iphoneos clang \
  -dynamiclib -arch ${ARCH} -miphoneos-version-min=14.0 \
  -fobjc-arc -fblocks -O2 \
  -isysroot "$SDK" \
  -framework UIKit -framework Foundation \
  -install_name "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/SenriCN.dylib" \
  -o build/SenriCN.dylib \
  SenriCN.m SenriCNStrings.m
strip -x build/SenriCN.dylib || true
fi

if [ "$MODE" = "source" ]; then
  ldid -S build/SenriCN.dylib
fi
chmod 755 build/SenriCN.dylib

cp build/SenriCN.dylib SenriCN.plist build/root/Library/MobileSubstrate/DynamicLibraries/
cp control build/root/DEBIAN/control
chmod 644 build/root/DEBIAN/control
chmod 755 build/root/DEBIAN

dpkg-deb -Zxz -b build/root "$OUT"
echo "== built $OUT"
dpkg-deb -c "$OUT"
