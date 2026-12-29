#!/bin/bash
# 在 Ubuntu 20.04 arm64（glibc 2.31，与麒麟 V10 SP1 arm64 基线一致）容器内
# 从源码编译 OpenSSL 3 + Qt 6.2.4 + lmc，并产出 setup/lmc_<版本>_arm64.deb。
# 由 .github/workflows/build-kylin-arm64.yml 调用；也可在任意 arm64 Linux 上：
#   docker run --rm -v "$PWD":/src -w /src -e VERSION=1.3.39 ubuntu:20.04 bash /src/setup/linux/kylin/build-in-container.sh

set -euxo pipefail

VERSION="${VERSION:-1.3.39}"
DEPS_PREFIX="${DEPS_PREFIX:-/opt/lmc-deps}"
QT_PREFIX="$DEPS_PREFIX/Qt"
QT_VERSION="6.2.4"
OPENSSL_VERSION="3.0.16"
SRC_DIR="/tmp/lmc-src"
BUILD_DIR="/tmp/lmc-bld"

export DEBIAN_FRONTEND=noninteractive
export LD_LIBRARY_PATH="$QT_PREFIX/lib:$DEPS_PREFIX/lib:${LD_LIBRARY_PATH:-}"

echo "== [1/8] 安装编译依赖 =="
apt-get update
apt-get install -y --no-install-recommends \
  build-essential cmake ninja-build pkg-config perl python3 \
  ca-certificates curl xz-utils patchelf file \
  libgl1-mesa-dev libglu1-mesa-dev libegl1-mesa-dev libgles2-mesa-dev \
  libx11-dev libx11-xcb-dev libxext-dev libxfixes-dev libxi-dev libxrender-dev \
  libxcomposite-dev libxdamage-dev libxrandr-dev libxcursor-dev libxshmfence-dev \
  libxcb1-dev libxcb-glx0-dev libxcb-icccm4-dev libxcb-image0-dev \
  libxcb-keysyms1-dev libxcb-randr0-dev libxcb-render-util0-dev \
  libxcb-shape0-dev libxcb-shm0-dev libxcb-sync-dev libxcb-xfixes0-dev \
  libxcb-xinerama0-dev libxcb-xinput-dev libxcb-xkb-dev \
  libxkbcommon-dev libxkbcommon-x11-dev \
  libfontconfig1-dev libfreetype6-dev libdbus-1-dev \
  libasound2-dev libpulse-dev libsqlite3-dev \
  zlib1g-dev libpng-dev libjpeg-dev libgif-dev libtiff-dev libwebp-dev \
  libavcodec-dev libavformat-dev libavutil-dev libavdevice-dev \
  libswscale-dev libswresample-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  xvfb x11-utils

mkdir -p "$SRC_DIR" "$BUILD_DIR" "$DEPS_PREFIX"

fetch() {
  local url="$1" out="$2"
  if [ ! -s "$out" ]; then
    echo "Downloading $url"
    curl -fL --retry 5 --retry-delay 3 --connect-timeout 30 -o "$out" "$url"
  fi
}

echo "== [2/8] 编译安装 OpenSSL ${OPENSSL_VERSION} 到 ${DEPS_PREFIX} =="
fetch "https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz" \
      "$SRC_DIR/openssl-${OPENSSL_VERSION}.tar.gz"
tar -xzf "$SRC_DIR/openssl-${OPENSSL_VERSION}.tar.gz" -C "$SRC_DIR"
(
  cd "$SRC_DIR/openssl-${OPENSSL_VERSION}"
  ./Configure linux-aarch64 shared --prefix="$DEPS_PREFIX" --openssldir="$DEPS_PREFIX/ssl"
  make -j"$(nproc)"
  make install_sw
)
rm -rf "$SRC_DIR/openssl-${OPENSSL_VERSION}" "$SRC_DIR/openssl-${OPENSSL_VERSION}.tar.gz"
"$DEPS_PREFIX/bin/openssl" version

echo "== [3/8] 下载 Qt ${QT_VERSION} 六个模块源码 =="
QT_BASE_URL="https://download.qt.io/archive/qt/6.2/${QT_VERSION}/submodules"
for mod in qtbase qtsvg qttools qtshadertools qttranslations qtmultimedia; do
  fetch "${QT_BASE_URL}/${mod}-everywhere-src-${QT_VERSION}.tar.xz" \
        "$SRC_DIR/${mod}-everywhere-src-${QT_VERSION}.tar.xz"
  tar -xJf "$SRC_DIR/${mod}-everywhere-src-${QT_VERSION}.tar.xz" -C "$SRC_DIR"
  rm -f "$SRC_DIR/${mod}-everywhere-src-${QT_VERSION}.tar.xz"
done

echo "== [4/8] 编译安装 qtbase =="
mkdir -p "$BUILD_DIR/qtbase"
(
  cd "$BUILD_DIR/qtbase"
  "$SRC_DIR/qtbase-everywhere-src-${QT_VERSION}/configure" \
    -prefix "$QT_PREFIX" \
    -release -opensource -confirm-license \
    -nomake examples -nomake tests \
    -openssl-linked -no-icu \
    -- \
    -DOPENSSL_ROOT_DIR="$DEPS_PREFIX" \
    -DOPENSSL_INCLUDE_DIR="$DEPS_PREFIX/include" \
    -DOPENSSL_CRYPTO_LIBRARY="$DEPS_PREFIX/lib/libcrypto.so" \
    -DOPENSSL_SSL_LIBRARY="$DEPS_PREFIX/lib/libssl.so"
  cmake --build . --parallel "$(nproc)"
  cmake --install .
)
rm -rf "$BUILD_DIR/qtbase" "$SRC_DIR/qtbase-everywhere-src-${QT_VERSION}"

export PATH="$QT_PREFIX/bin:$PATH"

echo "== [5/8] 编译安装 qtsvg / qttools / qtshadertools / qttranslations / qtmultimedia =="
for mod in qtsvg qttools qtshadertools qttranslations qtmultimedia; do
  echo "---- building $mod ----"
  mkdir -p "$BUILD_DIR/$mod"
  (
    cd "$BUILD_DIR/$mod"
    "$QT_PREFIX/bin/qt-configure-module" "$SRC_DIR/${mod}-everywhere-src-${QT_VERSION}" \
      -- \
      -DCMAKE_PREFIX_PATH="$QT_PREFIX" \
      -DOPENSSL_ROOT_DIR="$DEPS_PREFIX"
    cmake --build . --parallel "$(nproc)"
    cmake --install .
  )
  rm -rf "$BUILD_DIR/$mod" "$SRC_DIR/${mod}-everywhere-src-${QT_VERSION}"
done

test -f "$QT_PREFIX/lib/libQt6Core.so.6"
test -f "$QT_PREFIX/translations/qtbase_de.qm"
test -f "$QT_PREFIX/plugins/platforms/libqxcb.so"
test -f "$QT_PREFIX/plugins/sqldrivers/libqsqlite.so"
test -x "$QT_PREFIX/bin/lrelease"

echo "== [6/8] 编译 lmc ${VERSION} =="
cd /src
rm -rf build release
cmake -S . -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DLMC_RELEASE_DIR=/src/release \
  -DLMC_VERSION="$VERSION" \
  -DCMAKE_PREFIX_PATH="$QT_PREFIX" \
  -DOPENSSL_ROOT_DIR="$DEPS_PREFIX" \
  -DLMC_QT_TRANSLATIONS_DIR="$QT_PREFIX/translations"
cmake --build build --config Release --target package-local --parallel "$(nproc)"
ls -la /src/release

echo "== [7/8] 冒烟测试 + 组装 + 打 deb =="
# 冒烟测试：headless 启动后立刻退出；若卡住超时（如弹出 SSL 警告框），这里会失败并暴露问题
(
  cd /src/release
  timeout 120 xvfb-run -a ./lmc /loopback /noconfig /quit
)

cd /src/setup/linux/kylin
rm -rf package
sh ./stage-kylin.sh
sh ./package-kylin.sh "$VERSION"

echo "== [8/8] 校验 deb 与解包后再跑一次 =="
cd /src/setup
ls -lh "lmc_${VERSION}_arm64.deb"
dpkg-deb -I "lmc_${VERSION}_arm64.deb"
dpkg-deb -c "lmc_${VERSION}_arm64.deb" | grep -E \
  'opt/lmc/(bin/lmc|bin/qt.conf|lib/libQt6Core\.so\.6|lib/libssl\.so\.3|lib/libcrypto\.so\.3|plugins/platforms/libqxcb\.so|plugins/sqldrivers/libqsqlite\.so)|usr/bin/lmc'

rm -rf /tmp/reloc && mkdir -p /tmp/reloc
dpkg-deb -x "lmc_${VERSION}_arm64.deb" /tmp/reloc
LD_LIBRARY_PATH=/tmp/reloc/opt/lmc/lib timeout 120 xvfb-run -a \
  /tmp/reloc/opt/lmc/bin/lmc /loopback /noconfig /quit

echo "ALL DONE: /src/setup/lmc_${VERSION}_arm64.deb"