#!/bin/sh
set -e

# 把 release/ 产物和自编译的 Qt6 + OpenSSL3 组装成麒麟系统可用的包目录树：
#   package/opt/lmc/{bin,lib,plugins,share}  自包含的 Qt6/OpenSSL3 运行环境
#   package/usr/bin/lmc                      启动脚本（设置 LD_LIBRARY_PATH 后启动）
#   package/usr/share/...                    桌面入口、图标、metainfo（沿用上游）
#
# 用法（在麒麟 arm64 / loongarch64 本机、完成 lmc 编译后执行）：
#   sh ./stage-kylin.sh
# 可用环境变量覆盖路径：
#   QT_ROOT=/opt/lmc-deps/Qt  OPENSSL_ROOT=/opt/lmc-deps  RELEASE_DIR=../../../release

cd "$(dirname "$0")"

QT_ROOT=${QT_ROOT:-/opt/lmc-deps/Qt}
OPENSSL_ROOT=${OPENSSL_ROOT:-/opt/lmc-deps}
RELEASE_DIR=${RELEASE_DIR:-../../../release}
STAGE=package

if [ ! -x "$RELEASE_DIR/lmc" ]; then
  echo "找不到 $RELEASE_DIR/lmc，请先在项目根目录编译：cmake --build build --target package-local" >&2
  exit 1
fi
if [ ! -f "$QT_ROOT/lib/libQt6Core.so.6" ]; then
  echo "找不到 $QT_ROOT/lib/libQt6Core.so.6，请先编译安装 Qt6 到 $QT_ROOT" >&2
  exit 1
fi

echo "== 1/5 复制 lmc 程序与运行数据 =="
rm -rf "$STAGE/opt" "$STAGE/usr"
mkdir -p "$STAGE/opt/lmc/bin" "$STAGE/opt/lmc/lib" "$STAGE/opt/lmc/plugins" \
         "$STAGE/opt/lmc/share/lmc" "$STAGE/usr/bin" "$STAGE/usr/share"
cp -f "$RELEASE_DIR/lmc" "$STAGE/opt/lmc/bin/lmc"
chmod 755 "$STAGE/opt/lmc/bin/lmc"
cp -f "$RELEASE_DIR/lmc.rcc" "$STAGE/opt/lmc/share/lmc/"
cp -f "$RELEASE_DIR/COPYING" "$STAGE/opt/lmc/share/lmc/COPYING"
cp -rf "$RELEASE_DIR/lang" "$RELEASE_DIR/sounds" "$STAGE/opt/lmc/share/lmc/"

echo "== 2/5 复制 Qt6 库与插件 =="
cp -a "$QT_ROOT"/lib/libQt6*.so* "$STAGE/opt/lmc/lib/"
cp -a "$QT_ROOT"/plugins/. "$STAGE/opt/lmc/plugins/"

echo "== 3/5 复制 OpenSSL 3 运行库 =="
for d in "$OPENSSL_ROOT/lib" "$OPENSSL_ROOT/lib64"; do
  if [ -d "$d" ]; then
    cp -a "$d"/libssl.so.3* "$d"/libcrypto.so.3* "$STAGE/opt/lmc/lib/" 2>/dev/null || true
  fi
done
if [ ! -f "$STAGE/opt/lmc/lib/libcrypto.so.3" ]; then
  echo "警告：$OPENSSL_ROOT 下没找到 libcrypto.so.3，请确认 OpenSSL 3 安装前缀" >&2
fi

echo "== 4/5 复制 ICU（QtCore 的文本/编码依赖，避免目标机版本不一致）=="
for f in /usr/lib/*-linux-gnu/libicu*.so.*; do
  [ -e "$f" ] && cp -L "$f" "$STAGE/opt/lmc/lib/" || true
done

echo "== 5/5 写入启动脚本、qt.conf、桌面文件 =="
cat > "$STAGE/usr/bin/lmc" <<'EOF'
#!/bin/sh
LD_LIBRARY_PATH=/opt/lmc/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export LD_LIBRARY_PATH
exec /opt/lmc/bin/lmc "$@"
EOF
chmod 755 "$STAGE/usr/bin/lmc"

cat > "$STAGE/opt/lmc/bin/qt.conf" <<'EOF'
[Paths]
Prefix = ..
Plugins = plugins
EOF

# 上游的 desktop / 图标 / metainfo / pixmaps
cp -a ../package/usr/share/. "$STAGE/usr/share/"

# 给主程序写入相对 RPATH，作为不依赖启动脚本时的兜底
if command -v patchelf >/dev/null 2>&1; then
  patchelf --set-rpath '$ORIGIN/../lib' "$STAGE/opt/lmc/bin/lmc"
  for so in "$STAGE"/opt/lmc/lib/*.so.*; do
    patchelf --set-rpath '$ORIGIN' "$so" 2>/dev/null || true
  done
else
  echo "提示：未安装 patchelf，已由 /usr/bin/lmc 启动脚本设置 LD_LIBRARY_PATH，不影响运行。"
fi

echo "== 自检：检查缺失的动态库 =="
if command -v ldd >/dev/null 2>&1; then
  missing=$(LD_LIBRARY_PATH="$STAGE/opt/lmc/lib" ldd "$STAGE/opt/lmc/bin/lmc" \
              "$STAGE/opt/lmc/plugins/platforms/libqxcb.so" \
              "$STAGE/opt/lmc/plugins/sqldrivers/libqsqlite.so" 2>/dev/null \
            | grep 'not found' || true)
  if [ -n "$missing" ]; then
    echo "以下动态库在目标机上缺失，请安装对应 deb 包或把它补进 lib/：" >&2
    echo "$missing" >&2
  else
    echo "动态库依赖完整。"
  fi
fi

echo "DONE. 下一步执行：sh ./package-kylin.sh 1.3.39"
exit 0