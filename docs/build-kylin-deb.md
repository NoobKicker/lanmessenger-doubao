---
title: 在银河麒麟（arm64 / loongarch64）上构建 deb 安装包
description: 麒麟 V10 SP1 arm64 与 loongarch64 的 Qt6 + OpenSSL3 自包含构建与 nfpm 打包步骤。
---

# 在银河麒麟（arm64 / loongarch64）上构建 deb 安装包

本文说明如何从本仓库源码生成两个安装包：

- `lmc_<版本>_arm64.deb`（飞腾 / 鲲鹏等 ARM64 麒麟桌面）
- `lmc_<版本>_loongarch64.deb`（龙芯 3A5000 / 3A6000 麒麟桌面）

## 一、先搞清楚卡点

上游 CI（`.github/workflows/build.yml`）只在 Ubuntu 22.04 x86_64 上打包，`setup/linux/package.sh` 里还硬编码了 `only x86_64`。但只改这两处并不够，真正的卡点有三个：

| 项目 | 上游打包假设 | 麒麟 V10 SP1 实际情况 |
|---|---|---|
| Qt | 系统自带 Qt ≥ 6.2（`nfpm.yaml` 依赖 `libqt6core6t64` 等） | 官方源自带 Qt 5.12.12（部分龙芯版本还有 4.8.7），没有 Qt6 |
| OpenSSL | 系统 `libssl3` | 官方源是 OpenSSL 1.1.1f（`libssl1.1`）；而 `src/core/crypto.h` 引用了 `<openssl/encoder.h>` / `<openssl/decoder.h>`，`crypto.cpp` 使用 `OSSL_ENCODER/OSSL_DECODER`，属于 OpenSSL 3.0 原生接口，1.1.1 编译不过 |
| CPU 架构 | 仅 x86_64 | 需要 aarch64（deb 名 `arm64`）与 loongarch64（deb 名 `loongarch64`） |

另外还要注意运行环境基线（V10 SP1 2403 / 2503 发布说明）：

- glibc：x86/ARM 为 2.31，龙芯 3A5000/3A6000 为 2.28
- gcc：x86/ARM 为 9.3.0，龙芯为 8.3.0

所以**不能用较新 Ubuntu（如 22.04 glibc 2.35）编译后拿到麒麟上跑**，必须在麒麟本机（或与麒麟同版本 glibc 的 rootfs 里）编译。

源码本身没有 x86 专用汇编/SIMD，架构移植风险主要在第三方依赖（Qt / OpenSSL）的编译。

## 二、总体思路

1. 在麒麟 arm64、龙芯麒麟各一台机器上原生编译（最稳妥）。
2. 在每台机器上把 OpenSSL 3.0.x 与 Qt 6.2.4 编译安装到 `/opt/lmc-deps`（不污染系统 `/usr`）。
3. 用 `-DCMAKE_PREFIX_PATH=/opt/lmc-deps/Qt -DOPENSSL_ROOT_DIR=/opt/lmc-deps` 编译 lmc，`package-local` 产出 `release/`。
4. 用本目录新增的 `setup/linux/kylin/` 脚本把 `release/` + Qt6 库 + OpenSSL3 库组装成自包含 `/opt/lmc` 目录树，并打成 deb（不再依赖目标机的 Qt6/OpenSSL3 包）。

> 为什么 Qt 版本选 6.2.4：项目最低要求 Qt 6.2；Qt 6.2 支持 gcc 8.3（对应龙芯 V10 SP1 的 gcc 8.3.0），且 Qt 6.5 起 xcb 平台插件额外依赖 `libxcb-cursor0`（麒麟 V10 SP1 源不一定有），6.2.4 可避开这两个问题。

---

## 三、准备源码包（可在能联网的 Windows 机器下载后摆渡）

在能上网的机器下载：

- OpenSSL 3.0.x LTS，例如 `openssl-3.0.16.tar.gz`
  - <https://github.com/openssl/openssl/releases>（或 <https://www.openssl.org/source/>）
- Qt 6.2.4 的 6 个模块源码包（只需这几个，不用下整个 qt-everywhere）：
  - <https://download.qt.io/archive/qt/6.2/6.2.4/submodules/>
  - 国内镜像：<https://mirrors.ustc.edu.cn/qtproject/archive/qt/6.2/6.2.4/submodules/>
  - 需要：`qtbase-everywhere-src-6.2.4.tar.xz`、`qtsvg-everywhere-src-6.2.4.tar.xz`、`qttools-everywhere-src-6.2.4.tar.xz`、`qtshadertools-everywhere-src-6.2.4.tar.xz`、`qttranslations-everywhere-src-6.2.4.tar.xz`、`qtmultimedia-everywhere-src-6.2.4.tar.xz`（`qtmultimedia` 依赖 `qtshadertools`）

把所有源码包和本项目源码目录拷到麒麟机器的同一目录（下文假设为 `~/lmc-build`）。

---

## 四、Step 1：系统检查与安装编译依赖（arm64 / loongarch64 相同）

在麒麟机器上执行：

```bash
uname -m                     # aarch64 或 loongarch64
cat /etc/os-release
gcc --version                # ARM 9.3.0 / 龙芯 8.3.0
cmake --version              # 需要 >= 3.16
python3 --version            # Qt 构建脚本需要 python3
apt-cache policy libqt6core6 # 预期查不到，确认系统源没有 Qt6
```

安装编译工具和 X11/多媒体开发包（麒麟源里包名可能与下面略有出入，缺哪个补哪个）：

```bash
sudo apt update
sudo apt install -y \
  build-essential make cmake ninja-build pkg-config perl python3 \
  xz-utils wget curl ca-certificates patchelf \
  libgl1-mesa-dev libglu1-mesa-dev \
  libx11-dev libxext-dev libxfixes-dev libxi-dev libxrender-dev \
  libxcb1-dev libxcb-glx0-dev libxcb-icccm4-dev libxcb-image0-dev \
  libxcb-keysyms1-dev libxcb-randr0-dev libxcb-render-util0-dev \
  libxcb-shape0-dev libxcb-shm0-dev libxcb-sync-dev libxcb-xfixes0-dev \
  libxcb-xinerama0-dev libxcb-xinput-dev libxcb-xkb-dev \
  libxkbcommon-dev libxkbcommon-x11-dev \
  libfontconfig1-dev libfreetype6-dev libdbus-1-dev \
  libasound2-dev libpulse-dev libsqlite3-dev \
  zlib1g-dev libpng-dev libjpeg-dev libgif-dev \
  libavcodec-dev libavformat-dev libavutil-dev libavdevice-dev \
  libswscale-dev libswresample-dev \
  xvfb x11-utils
```

说明：`libav*-dev` 是 Qt 6.2 的 QtMultimedia 后端需要的；如果麒麟源里没有，先用 `apt-cache search libavcodec` 确认实际包名，或者先跳过多媒体模块（见 Step 3 备注）。

---

## 五、Step 2：编译安装 OpenSSL 3

两种架构分别使用对应的 `Configure` 目标：

```bash
cd ~/lmc-build
tar xf openssl-3.0.16.tar.gz
cd openssl-3.0.16

# ARM64 用这个：
./Configure linux-aarch64 shared --prefix=/opt/lmc-deps --openssldir=/opt/lmc-deps/ssl
# LoongArch64 用这个（把上一行替换成）：
# ./Configure linux-loongarch64 shared --prefix=/opt/lmc-deps --openssldir=/opt/lmc-deps/ssl

make -j$(nproc)
sudo make install_sw
```

验证：

```bash
/opt/lmc-deps/bin/openssl version     # 应显示 3.0.x
ls /opt/lmc-deps/lib/libssl.so.3 /opt/lmc-deps/lib/libcrypto.so.3
```

> 如果 `lib/lib64` 路径不同（OpenSSL 有时装到 `lib64`），后面 `stage-kylin.sh` 两个目录都会找，不用改。

---

## 六、Step 3：编译安装 Qt 6.2.4 到 `/opt/lmc-deps/Qt`

解压 6 个模块源码包到同一目录：

```bash
cd ~/lmc-build
for f in qtbase qtsvg qttools qtshadertools qttranslations qtmultimedia; do
  tar xf ${f}-everywhere-src-6.2.4.tar.xz
done
```

### 3.1 先编译 qtbase

```bash
cd ~/lmc-build
mkdir -p qt-build-qtbase && cd qt-build-qtbase

../qtbase-everywhere-src-6.2.4/configure \
  -prefix /opt/lmc-deps/Qt \
  -release -opensource -confirm-license \
  -nomake examples -nomake tests \
  -openssl-linked -no-icu \
  -- \
  -DOPENSSL_ROOT_DIR=/opt/lmc-deps \
  -DOPENSSL_INCLUDE_DIR=/opt/lmc-deps/include \
  -DOPENSSL_CRYPTO_LIBRARY=/opt/lmc-deps/lib/libcrypto.so \
  -DOPENSSL_SSL_LIBRARY=/opt/lmc-deps/lib/libssl.so

cmake --build . --parallel $(nproc)
sudo cmake --install .
```

说明：
- 传 CMake 变量必须放在 `--` 之后；直接写 `-DOPENSSL_ROOT_DIR=...` 会被 Qt configure 当成 `QT_EXTRA_DEFINES`，导致找不到 `/opt/lmc-deps` 里的 OpenSSL 3。
- `-openssl-linked` 让 QtNetwork 直接链接 `/opt/lmc-deps/lib` 下的 OpenSSL 3（`stage-kylin.sh` 会把 `libssl.so.3/libcrypto.so.3` 一起打包并改 RPATH）。
- `-no-icu` 关闭 ICU，避免 Ubuntu 20.04 的 `libicu66` 与麒麟自带 ICU 版本不一致；本机也不要装 `libicu-dev`。
- 若 cmake 版本太老（<3.16）或 configure 报缺其他 X11 库，按报错补装对应 `-dev` 包。

### 3.2 再依次编译 qtsvg、qttools、qtshadertools、qttranslations、qtmultimedia

Qt 6 子模块统一用 `qt-configure-module`（额外 CMake 参数同样放在 `--` 之后）：

```bash
export PATH=/opt/lmc-deps/Qt/bin:$PATH
export LD_LIBRARY_PATH=/opt/lmc-deps/Qt/lib:$LD_LIBRARY_PATH

for mod in qtsvg qttools qtshadertools qttranslations qtmultimedia; do
  cd ~/lmc-build
  rm -rf qt-build-$mod && mkdir qt-build-$mod && cd qt-build-$mod
  /opt/lmc-deps/Qt/bin/qt-configure-module ../${mod}-everywhere-src-6.2.4 \
    -- \
    -DCMAKE_PREFIX_PATH=/opt/lmc-deps/Qt \
    -DOPENSSL_ROOT_DIR=/opt/lmc-deps
  cmake --build . --parallel $(nproc)
  sudo cmake --install .
done
```

> 如果龙芯机器编译 `qtmultimedia` 因 gcc 8.3 或 ffmpeg 头文件报错，可以先只保留已装好的 qtbase/qtsvg/qttools/qttranslations，把项目 `src/CMakeLists.txt` 里 `UNIX` 下的 `find_package(Qt6 6.2 REQUIRED COMPONENTS Multimedia)` 与 `target_link_libraries(... Qt6::Multimedia)` 临时注释掉再编 lmc（代价是提示音功能不可用，聊天/文件传输不受影响）。

验证 Qt 与翻译文件：

```bash
ls /opt/lmc-deps/Qt/lib/libQt6Core.so.6 /opt/lmc-deps/Qt/bin/lrelease
ls /opt/lmc-deps/Qt/translations/qtbase_de.qm    # lmc 配置阶段强制检查翻译文件，必须存在
ls /opt/lmc-deps/Qt/plugins/platforms/libqxcb.so
ls /opt/lmc-deps/Qt/plugins/sqldrivers/libqsqlite.so
```

> `qtbase_de.qm` 必须存在，否则 lmc 的 CMake 配置会直接报 “Qt's own translations (qtbase_*.qm) were not found”。它由 `qttranslations` 模块安装产生；若你的 Qt 版本放在别的子目录，配置 lmc 时用 `-DLMC_QT_TRANSLATIONS_DIR=<实际路径>` 指定。

---

## 七、Step 4：编译 lmc

把项目源码放到 `~/lmc-build/lanmessenger`（或直接使用你本机的项目目录），执行：

```bash
cd ~/lmc-build/lanmessenger

cmake -S . -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DLMC_RELEASE_DIR="$PWD/release" \
  -DLMC_VERSION="1.3.39" \
  -DCMAKE_PREFIX_PATH=/opt/lmc-deps/Qt \
  -DOPENSSL_ROOT_DIR=/opt/lmc-deps \
  -DLMC_QT_TRANSLATIONS_DIR=/opt/lmc-deps/Qt/translations

cmake --build build --config Release --target package-local --parallel $(nproc)
```

产物在 `./release/`：`lmc`、`lmc.rcc`、`lang/`、`sounds/`、`COPYING`。

> `LMC_VERSION` 与 `CMakeLists.txt` 里 `set(LMC_VERSION "1.3.39" ...)` 保持一致即可；正式发版填对应版本号。

冒烟测试（有桌面会话直接跑，无桌面用 xvfb）：

```bash
cd release
./lmc /loopback /noconfig /quit; echo "exit=$?"
# 或：xvfb-run -a ./lmc /loopback /noconfig /quit
```

---

## 八、Step 5：组装并生成 deb

本仓库新增了 `setup/linux/kylin/` 目录，不修改上游原有脚本：

- `stage-kylin.sh`：把 `release/` + Qt6 + OpenSSL3 + ICU 组装到 `setup/linux/kylin/package/`（`/opt/lmc` + `/usr/bin/lmc` 启动脚本 + 桌面图标）
- `package-kylin.sh`：生成 `setup/lmc_<版本>_arm64.deb` 或 `setup/lmc_<版本>_loongarch64.deb`
- `nfpm-kylin.yaml`：自包含版本的 nfpm 配置（不依赖目标机 Qt6/OpenSSL3 包）

在麒麟机器项目根目录执行：

```bash
cd setup/linux/kylin
sh ./stage-kylin.sh
sh ./package-kylin.sh 1.3.39
```

生成结果（在 `setup/` 目录）：

```text
lmc_1.3.39_arm64.deb          # 在 arm64 麒麟机器上生成
lmc_1.3.39_loongarch64.deb    # 在 loongarch64 麒麟机器上生成
```

### 关于 nfpm

- nfpm 是跨架构打包器：即使你在 loongarch64 机器上，也可以不装 nfpm——本脚本会自动检测：有 `nfpm` 就把 `LMC_ARCH=loong64` 交给它（nfpm 会映射为 deb 架构 `loongarch64`）；没有 `nfpm` 就直接用系统自带的 `dpkg-deb` 打包。
- 也可以把 `setup/linux/`（含 `kylin/package/` 目录树）整体拷回 x86_64 机器，用上游同版本 nfpm（x86_64 二进制）打包，只需保证 `package-kylin.sh` 里传入的架构映射正确：
  - arm64 对应 `LMC_ARCH=aarch64` → deb `arm64`
  - loongarch64 对应 `LMC_ARCH=loong64` → deb `loongarch64`

检查包内架构与依赖：

```bash
dpkg-deb -I ../lmc_1.3.39_arm64.deb        # 看 Architecture / Depends
dpkg-deb -c ../lmc_1.3.39_arm64.deb | head # 看文件列表
```

---

## 九、Step 6：在麒麟目标机安装与验证

```bash
sudo apt install ./lmc_1.3.39_arm64.deb     # 或 loongarch64 包；也可 sudo dpkg -i 后补依赖

# 验证动态库全部可解析（不能有 not found）
ldd /opt/lmc/bin/lmc | grep 'not found' || echo OK
ldd /opt/lmc/plugins/platforms/libqxcb.so | grep 'not found' || echo OK
ldd /opt/lmc/lib/libQt6Network.so.6 | grep -E 'ssl|crypto'

# 启动冒烟（桌面会话或 xvfb-run）
xvfb-run -a lmc /loopback /noconfig /quit; echo "exit=$?"
```

若启动报 `Could not load the Qt platform plugin "xcb"`，按以下顺序排查：

1. `ldd /opt/lmc/plugins/platforms/libqxcb.so | grep 'not found'`，缺哪个 xcb 库就 `sudo apt install` 对应包；
2. 确认 `/opt/lmc/bin/qt.conf` 存在且内容为 `Prefix = ..`、`Plugins = plugins`；
3. 确认执行的是 `/usr/bin/lmc` 启动脚本（它会导出 `LD_LIBRARY_PATH=/opt/lmc/lib`）。

若启动弹出 “Qt is compiled with QT_NO_SSL / QSslSocket::supportsSsl()” 相关提示：检查 `/opt/lmc/lib` 下是否有 `libssl.so.3`、`libcrypto.so.3`，并确认 Qt 是用 `-openssl-linked` 编译、`libQt6Network` 的 RPATH/`LD_LIBRARY_PATH` 能找到它们。

卸载：

```bash
sudo apt remove lmc
```

---

## 十、没有真机时的替代路线

### 10.1 直接用 GitHub Actions（arm64 托管 runner + Ubuntu 20.04 容器）

仓库已加入 `.github/workflows/build-kylin-arm64.yml` 和 `setup/linux/kylin/build-in-container.sh`，在 GitHub 托管 arm64 runner（`ubuntu-22.04-arm`）上启动 `ubuntu:20.04`（arm64，glibc 2.31）容器，自动完成：装依赖 → 编译 OpenSSL 3.0.16 → 编译 Qt 6.2.4（qtbase/qtsvg/qttools/qtshadertools/qttranslations/qtmultimedia）→ 编译 lmc → 冒烟测试 → 组装自包含 `/opt/lmc` → 生成 `lmc_<版本>_arm64.deb` 并作为 artifact 上传。

使用步骤：

1. 在 GitHub 新建一个仓库（**必须 public 才能免费使用 arm64 托管 runner**；private 仓库需要 Team/Enterprise 计划）。不要直接往上游 `lanmessenger/lanmessenger` 推。
2. 把本项目目录推送上去（含 `.github/workflows/build-kylin-arm64.yml`）：
   ```bash
   cd lanmessenger-master-doubao
   git init -b main
   git add .
   git commit -m "add kylin arm64 build workflow"
   git remote add origin https://github.com/<你的用户名>/<仓库名>.git
   git push -u origin main
   ```
3. 打开仓库 **Actions → Build Kylin arm64 deb → Run workflow**，version 留空会自动读取 `CMakeLists.txt` 的 `LMC_VERSION`。
4. 运行约 40–90 分钟（主要耗在源码编译 Qt）；成功后在该次运行的页面底部 **Artifacts** 下载 `lmc-kylin-arm64-deb`，里面就是 `lmc_<版本>_arm64.deb`。

注意：

- 该 workflow 只解决 arm64；GitHub 托管 runner 没有 loongarch64，龙芯仍需要真机或 QEMU。
- **不要直接用 Ubuntu 22.04 系统 apt 的 Qt6.2 打包后给麒麟 V10 SP1**：Ubuntu 22.04 的 glibc 2.35 高于麒麟的 2.31，程序会报 `GLIBC_2.32/2.34 not found`。所以 workflow 特意用 `ubuntu:20.04` 容器 + 源码编译 Qt。
- container 内 /opt 的构建依赖不会保留到下一次运行，每次运行都会完整重编；如需加速可自行给 `/opt/lmc-deps` 加 `actions/cache`。
- 若日志里某一步失败（例如某个 `-dev` 包在 Ubuntu 20.04 里名字不同、qtmultimedia 编译依赖问题），把失败步骤日志贴出来再调整 `build-in-container.sh` 即可。

### 10.2 loongarch64：只能在真机或 QEMU 里编

- GitHub 没有 loongarch64 托管 runner；nfpm 官方也没有 loongarch64 版二进制，但这不影响打包（用 x86 的 nfpm 或目标机 dpkg-deb 即可，见 Step 5）。
- 没有龙芯机器时：x86 Linux 安装 `qemu-user-static` + 从麒麟 loongarch64 安装镜像提取 rootfs，chroot 后编译。Qt 源码在 QEMU 用户态模拟下编译可能需要数小时到十几小时，仅建议作为备选。
- 交叉编译（x86 上用 `loongarch64-linux-gnu-gcc` + 麒麟 sysroot 编 OpenSSL/Qt/lmc）可行但配置量大，不推荐首次尝试。

---

## 十一、常见坑速查

| 现象 | 原因 | 处理 |
|---|---|---|
| `crypto.h: openssl/encoder.h: No such file` | 使用了系统 OpenSSL 1.1.1 | 用 Step 2 编出的 OpenSSL 3，并传 `-DOPENSSL_ROOT_DIR=/opt/lmc-deps` |
| `Could not find Qt6...` / 版本 5.12.12 | 麒麟源只有 Qt5 | 用 `-DCMAKE_PREFIX_PATH=/opt/lmc-deps/Qt` |
| CMake 报未找到 `qtbase_de.qm` | 没编译 qttranslations | 编译安装 qttranslations，或 `-DLMC_QT_TRANSLATIONS_DIR=` 指向正确目录 |
| 目标机运行报 `GLIBC_2.xx not found` | 编译环境 glibc 比麒麟新 | 必须在麒麟本机或同 glibc 版本 rootfs 编译 |
| 启动报缺 xcb 插件/库 | plugins 目录或 xcb 依赖缺失 | 检查 qt.conf、`ldd libqxcb.so`、安装 Depends 中 xcb 包 |
| 历史记录功能异常 | 未带 Qt SQLite 驱动插件 | 确认 `/opt/lmc/plugins/sqldrivers/libqsqlite.so` 存在 |
| Qt 6.5+ 报 `xcb-cursor0 is needed` | Qt 6.5 起新依赖 `libxcb-cursor0` | 用 Qt 6.2.4，或在目标机补装 libxcb-cursor0 并加入 Depends |
| 龙芯上 Qt 6.2.4 编译报架构相关错误 | gcc 8.3 较老 / 上游对 loongarch 支持有限 | 优先用龙芯适配过的 Qt 6 源码/补丁，或在麒麟源安装更高版本 gcc 后尝试 Qt 6.5+ |
| 龙芯机器上 `nfpm: command not found` | nfpm 无 loongarch64 官方二进制 | 直接跑 `package-kylin.sh`，自动走 `dpkg-deb` 分支 |