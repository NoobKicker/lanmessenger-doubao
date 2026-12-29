#!/bin/sh
set -e

# 生成麒麟系统 deb 包：
#   arm64       -> lmc_<版本>_arm64.deb
#   loongarch64 -> lmc_<版本>_loongarch64.deb
#   x86_64      -> lmc_<版本>_amd64.deb（顺带保留）
#
# 输出目录：setup/（与上游 package.sh 相同）
# 依赖：优先用 nfpm（任意 x86_64 机器上的 nfpm 都可，只需把本目录和 package/ 一起带上）；
#       本机没有 nfpm 时，自动改用 loongarch64/arm64 自带的 dpkg-deb 打包。

if [ -z "$1" ]; then
  echo "Usage: package-kylin.sh <App Version>   eg: package-kylin.sh 1.3.39"
  exit 1
fi
VERSION="$1"
cd "$(dirname "$0")"

if [ ! -d package/opt/lmc ]; then
  echo "还没有组装 package/opt/lmc，请先执行：sh ./stage-kylin.sh" >&2
  exit 1
fi

case "$(uname -m)" in
  aarch64|arm64)
    DEB_ARCH=arm64
    NFPM_ARCH=aarch64 ;;
  loongarch64|loong64)
    DEB_ARCH=loongarch64
    NFPM_ARCH=loong64 ;;
  x86_64|amd64)
    DEB_ARCH=amd64
    NFPM_ARCH=x86_64 ;;
  *)
    echo "unsupported arch: $(uname -m)" >&2
    exit 1 ;;
esac

OUT="../../lmc_${VERSION}_${DEB_ARCH}.deb"
rm -f "$OUT"

N="${NFPM:-nfpm}"
if command -v "$N" >/dev/null 2>&1; then
  echo "BUILDING DEB ($DEB_ARCH) with nfpm ..."
  LMC_ARCH="$NFPM_ARCH" LMC_VERSION="$VERSION" LMC_RELEASE="" \
    "$N" package -p deb -f nfpm-kylin.yaml -t "$OUT"
elif command -v dpkg-deb >/dev/null 2>&1; then
  echo "BUILDING DEB ($DEB_ARCH) with dpkg-deb ..."
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  cp -a package/. "$TMP/"
  mkdir -p "$TMP/DEBIAN"
  cat > "$TMP/DEBIAN/control" <<EOF
Package: lmc
Version: $VERSION
Architecture: $DEB_ARCH
Maintainer: LAN Messenger Project
Section: web
Priority: optional
Depends: libc6 (>= 2.28), libstdc++6, libgl1, libxkbcommon0, libxkbcommon-x11-0, libfontconfig1, libfreetype6, libdbus-1-3, libasound2, libpulse0, libxcb1, libxcb-icccm4, libxcb-image0, libxcb-keysyms1, libxcb-randr0, libxcb-render-util0, libxcb-shape0, libxcb-shm0, libxcb-sync1, libxcb-xfixes0, libxcb-xinerama0, libxcb-xinput0, libxcb-xkb1
Recommends: fonts-noto-color-emoji
Description: LAN Messenger is an instant messaging application for communication over a local network. It does not require a server.
Homepage: https://lanmessenger.github.io/
EOF
  chmod 644 "$TMP/DEBIAN/control"
  dpkg-deb --build --root-owner-group "$TMP" "$OUT"
else
  echo "既没有 nfpm 也没有 dpkg-deb，无法打包。" >&2
  exit 1
fi

echo "DONE: $OUT"
exit 0