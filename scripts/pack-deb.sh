#!/bin/sh
# 免 brew / 免 dpkg-deb：从 staging 目录用 tar(xz) + 手写 ar 组装 deb。
# 用法: sh scripts/pack-deb.sh <staging根目录> <输出.deb>
# staging 根目录应含 DEBIAN/control（缺失时从仓库根 control 复制）与数据文件（如 Library/...）。
# 保留 control 原有字段（含 Architecture），仅刷新 Installed-Size；包内属主统一 root:root。
set -eu

ROOT_DIR=${1:?usage: pack-deb.sh <staging-root> <out.deb>}
OUT=${2:?usage: pack-deb.sh <staging-root> <out.deb>}
[ -d "$ROOT_DIR" ] || { echo "staging 目录不存在: $ROOT_DIR"; exit 1; }

mkdir -p "$ROOT_DIR/DEBIAN"
if [ ! -f "$ROOT_DIR/DEBIAN/control" ]; then
    cp control "$ROOT_DIR/DEBIAN/control"
fi
chmod 0755 "$ROOT_DIR/DEBIAN"
chmod 0644 "$ROOT_DIR/DEBIAN/control"
for f in "$ROOT_DIR"/DEBIAN/postinst "$ROOT_DIR"/DEBIAN/prerm "$ROOT_DIR"/DEBIAN/postrm "$ROOT_DIR"/DEBIAN/preinst; do
    [ -f "$f" ] && chmod 0755 "$f"
done

# 刷新 Installed-Size（其余字段原样保留）
grep -v '^Installed-Size:' "$ROOT_DIR/DEBIAN/control" > "$ROOT_DIR/DEBIAN/control.new"
mv "$ROOT_DIR/DEBIAN/control.new" "$ROOT_DIR/DEBIAN/control"
printf 'Installed-Size: %s\n' "$(du -sk "$ROOT_DIR" | cut -f1)" >> "$ROOT_DIR/DEBIAN/control"
chmod 0644 "$ROOT_DIR/DEBIAN/control"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

if tar --version 2>/dev/null | grep -q 'GNU tar'; then
    TAR_OWN="--owner=0 --group=0 --numeric-owner"
else
    TAR_OWN="--uid 0 --gid 0"
fi
export XZ_OPT=-9
printf '2.0\n' > "$WORK/debian-binary"
(cd "$ROOT_DIR/DEBIAN" && COPYFILE_DISABLE=1 tar $TAR_OWN --format=ustar -cJf "$WORK/control.tar.xz" .)
(cd "$ROOT_DIR" && COPYFILE_DISABLE=1 tar $TAR_OWN --format=ustar --exclude='./DEBIAN' --exclude='./DEBIAN/*' -cJf "$WORK/data.tar.xz" .)

echo "--- deb 内容（data.tar.xz）---"
tar -tJf "$WORK/data.tar.xz"

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
# 手写 ar 归档：macOS 的 ar 会写 BSD 扩展名，dpkg 不认
python3 - "$OUT" "$WORK/debian-binary" "$WORK/control.tar.xz" "$WORK/data.tar.xz" <<'PY_AR'
import sys, os
out, members = sys.argv[1], sys.argv[2:]
with open(out, 'wb') as fp:
    fp.write(b'!<arch>\n')
    for path in members:
        data = open(path, 'rb').read()
        name = os.path.basename(path)
        header = ('%-16s%-12d%-6d%-6d%-8s%-10d`\n' % (name, 0, 0, 0, '100644', len(data))).encode()
        assert len(header) == 60, header
        fp.write(header)
        fp.write(data)
        if len(data) % 2:
            fp.write(b'\n')
PY_AR
echo "已生成 $OUT"
ls -la "$OUT"
