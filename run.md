# 双架构交叉编译运行手册

**首次使用只执行第 1、2 节。** 验证目标为 P550（ESWIN 202606，Ubuntu 24.04 riscv64）和 RK3588（Ubuntu 22.04 aarch64）。验证程序随脚本提供，`proj/` 可以不存在。第 3 至 6 节是按需选择的独立操作。

## 1. 获取仓库和依赖包

在 Linux x86_64 宿主机的 Bash 中执行。需要 Git 读取权限、GNU tar、zstd、GNU coreutils、awk、cmp、Docker Engine 和 Compose。使用能运行 Docker 的普通用户。此容器需要特权模式、loop 设备和 binfmt，请只在可信构建主机上使用可信镜像。默认的 4 个包和解包结果合计约 14 GiB，另需预留 Docker 镜像、构建缓存和日志空间。

### 克隆后切换分支

GitHub 默认分支为 `main`。下列手册和脚本在 **`arch_dev`**。已有该分支工作区时，直接进入仓库根目录。

```bash
git clone https://github.com/wangzhongju/cross-proj.git
cd cross-proj
git switch arch_dev
```

### 取包

```bash
./scripts/prepare.sh default --list
```

从[项目所属者网盘](https://example.invalid/cross-proj/packages/)（**占位地址，暂不可用，请向项目所属者索取实际链接或文件**）取得下列 4 个文件，原名放入仓库根目录的 `packages/`。已有文件可跳过下载。无需手动解压，请勿覆盖 Git 中的 `SHA256SUMS`。

- `riscv64-glibc-ubuntu-24.04-gcc-nightly-2025.01.20-nightly.tar.xz`
- `rk3588-gcc-10.3.tar.zst`
- `rk3588-ubuntu22.04.tar.zst`
- `p550-202606.tar.zst`

自行下载时见 [packages/README.md](packages/README.md) 的逐包链接。上游原件可以直接按摘要校验。项目定制的 `.tar.zst` 包含裁剪过的 sysroot、特定目录结构或已经安装开发依赖的镜像，需要取项目版。厂商原包改名后无法通过校验。

## 2. 准备和验证交叉编译环境

以下命令均在宿主机仓库根目录执行。若同一台机器另有本仓库的容器，先在当前终端设置独立名称，例如 `export COMPOSE_PROJECT_NAME=cross-check-$$ CONTAINER_NAME=cross-check-$$`，并在同一终端执行到 `stop`。

```bash
./scripts/prepare.sh
./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'
./docker/docker.sh stop
```

1. `prepare.sh` 先核对全部选中包的 SHA-256，再复制 RISC-V 工具链、解包 AArch64 GCC、RK3588 sysroot 和 P550 工作镜像。成功时显示 `Ready: default`。不访问业务仓库，不写入 `proj/`，也不检查算法库软链接。
2. `start` 自动构建缺失的容器镜像，首次构建需能访问 Docker 镜像源和 Ubuntu 软件源。更新 Dockerfile 或工具链后，可在 `start` 之前执行 `./docker/docker.sh compile`。验证会运行目标版 `protoc`，交叉编译并链接 C++ 程序，检查 ELF 并通过 QEMU 运行。P550 额外检查目标系统的软件包状态，退出时自动恢复工具链、卸载镜像并释放 loop 设备。
3. 确认验证命令退出码为 0 且两行成功标志均出现。`stop` 移除本次容器，保留本地镜像和产物。

| 目标 | ELF Machine | QEMU 输出 | 宿主机产物 |
| --- | --- | --- | --- |
| RK3588 | `AArch64` | `RK3588 OK` | `logs/rk3588-hello` |
| P550 | `RISC-V` | `P550 OK` | `logs/p550-hello` |

**重复运行。** 准备脚本保留已有的解包目录和可写镜像。遇到 `Missing` 或 `FAILED`，按清单补齐或重新获取对应文件后重试。若已有目录不完整、切换依赖版本或需要还原原始镜像，请在新目录检出并重新准备，避免覆盖本地数据。QEMU 验证范围限于编译、链接和用户态运行，板端外设和 NPU 需要另行测试。

## 3. 可选的容器内分步检查

已执行 `./scripts/prepare.sh` 后，在宿主机用 `./docker/docker.sh start` 进入容器，已有运行中的容器可用 `./docker/docker.sh init`。以下命令均在容器中执行。手动挂载期间不要同时运行第 2 节自动验证。

### 3.1 RISC-V

```bash
cd /workspace
export SDK_VERSION=202606
./scripts/riscv_env_setup.sh /workspace P550 setup
./scripts/riscv_env_setup.sh /workspace P550 status
./scripts/riscv_env_setup.sh /workspace P550 deps
./scripts/riscv_env_setup.sh /workspace P550 exec 'dpkg --audit && apt-get check && protoc --version'
source ./scripts/source_sdk_env.sh P550
riscv64-unknown-linux-gnu-g++ -dumpmachine
./scripts/riscv_env_setup.sh /workspace P550 cleanup
```

- `setup` 挂载磁盘分区、绑定必要的系统目录，将 `/opt/riscv/sysroot` 指向目标根文件系统。`status` 中 202606 查看 `disk image`，202507 查看 `root image` 和 `boot image`。另一种镜像显示 `not found` 可忽略。
- `deps` 检查 FFmpeg、Protobuf、yaml-cpp、OpenSSL 和 ESWIN 开发包等。预置镜像依赖齐全时无需刷新源。缺包时会在 chroot 内联网安装，改动保留在工作镜像中。
- 手动流程中断后，在同一容器和 SDK 版本下执行 `cd /workspace && ./scripts/riscv_env_setup.sh /workspace P550 cleanup`，再切换 SDK、重启或停止容器。请勿直接删除挂载目录。
- 调试自动验证时，`SKIP_DEPS=1` 跳过新版的 `deps`，仍检查 dpkg 和 apt。`KEEP_MOUNT=1` 保留挂载，之后需手动执行 `cleanup`。

### 3.2 RK3588

该目标使用已解包的 `/workspace/rk3588-sdk/sysroot`，无需挂载。容器启动时已经在 `compat-bin/` 建立编译器兼容命令，以下命令可重复执行。

```bash
cd /workspace
./rk3588-sdk/scripts/setup-toolchain.sh
aarch64-linux-gnu-g++ -dumpmachine
./rk3588-sdk/scripts/board-protoc.sh --version
```

预期编译器目标为 `aarch64-none-linux-gnu`，目标 Protobuf 版本为 `libprotoc 3.12.4`。输入 `exit` 返回宿主机，再执行 `./docker/docker.sh stop`。

## 4. 切换旧版 ESWIN 202507

`202507` 对应 `eswin-sdk-20250730/`。旧版 RockOS / Debian 使用独立 root 和 boot 分区。本节仅验证 P550。宿主机先运行 `./scripts/prepare.sh legacy --list`，按第 1 节取得列出的 3 个包，再执行以下命令。

```bash
./scripts/prepare.sh legacy
SDK_VERSION=202507 ./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'
./docker/docker.sh stop
```

预期输出含 `Machine: RISC-V` 和 `P550 OK`。停止后按第 2 节可恢复新版环境。

## 5. 可选的 ESWIN 源码制镜

仅当需要重新生成系统镜像时使用。建议用独立检出目录，避免与第 2 节的工作镜像混放。挂载脚本会按文件名选择最新镜像。制镜会重新生成板级工作目录，还会通过网络访问发行版、软件种子和厂商仓库。源包不含完整的 apt 仓库缓存。日常构建用第 1 节的预置镜像即可。

宿主机选择一个版本，旧版将第一行改为 `version=202507`。先执行前两行查看清单，按第 1 节取齐文件后再继续。

```bash
version=202606
./scripts/prepare.sh "sources-$version" --list
./scripts/prepare.sh "sources-$version"
SDK_VERSION="$version" ./docker/docker.sh start
```

以下命令在刚启动的容器内执行。202606 可用 `APT_UBUNTU_PORTS_MIRROR` 指定可访问的 Ubuntu Ports 镜像站。旧版的 `SDK_JOBS` 控制内核并行数。构建脚本会自行调用 `patch_sdk_sources.sh`。

```bash
cd /workspace
export APT_UBUNTU_PORTS_MIRROR=http://mirrors.tuna.tsinghua.edu.cn/ubuntu-ports
export SDK_JOBS=8
./scripts/build_minimal_system.sh P550
```

| 版本 | 输出路径 |
| --- | --- |
| 202606 | `eswin-sdk-202606-ubuntu/eic7700-hifive-premier-p550/output/*.img` |
| 202507 | `eswin-sdk-20250730/P550/output/root-P550-*.ext4`、`boot-P550-*.ext4` |

制镜日志位于 `logs/build-P550-*.log`。新镜像首次使用时需联网补开发包。202606 可直接在当前容器内执行 `./scripts/verify_cross_compile.sh /workspace P550`。202507 在当前旧版容器中执行下列命令，不要把 SDK_VERSION 改成 202606。

```bash
cd /workspace
./scripts/riscv_env_setup.sh /workspace P550 setup
./scripts/riscv_env_setup.sh /workspace P550 deps
./scripts/riscv_env_setup.sh /workspace P550 exec 'dpkg --audit && apt-get check'
./scripts/riscv_env_setup.sh /workspace P550 cleanup
./scripts/verify_cross_compile.sh /workspace P550
```

完成后用 `exit` 返回宿主机，再执行 `./docker/docker.sh stop`。旧版桌面制镜中断时，在容器内执行 `./scripts/prepare_desktop_build_env.sh status`。`recover` 会按路径匹配挂载和 loop 设备，范围可能包含旧工程。确认构建已结束、相关设备均可释放后，才执行 `./scripts/prepare_desktop_build_env.sh recover`。普通交叉编译中断按第 3.1 节清理即可。

## 6. 开发者接入业务项目

第 2 节完成后，开发者自行选择源码版本，准备 `proj/` 下的项目、子模块、第三方依赖和构建参数。工作区会挂载到容器的 `/workspace`。RISC-V 项目在第 3.1 节加载 SDK 环境后、执行 `cleanup` 前编译。AArch64 项目可使用 `RK3588_SDK_ROOT` 指向的工具链和 sysroot。

已有的 [RK3588 业务脚本](rk3588-sdk/scripts/README.md) 只适用于已备好兼容版本的 `media-agent`。项目构建、打包和算法依赖维护由开发者负责。历史依赖包布局与软链接用途见 [包清单](packages/README.md#算法依赖和软链接)。

## 附录 A 更换 RK3588 厂商镜像时

这部分仅供维护 SDK 包时参考。第 2 节准备的 `rk3588-sdk/sysroot` 是裁剪后的编译目录，不含完整操作系统，不能在它上面执行 chroot。若要制作新的 sysroot，请在**另一个工作区**使用与开发板 ABI 匹配的官方 rootfs 副本。当前目标使用 Ubuntu 22.04、glibc 2.35。完整 GCC 源目录在官方 SDK 的 `prebuilts/gcc/linux-x86/aarch64/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu/`，需要连同内部 include、libexec 和 specs 一起复制。

1. 在容器内将 `RK_SYSROOT` 指向空目录。独立 ext4 可执行 `sudo mount -o loop "$RK_ROOTFS_IMAGE" "$RK_SYSROOT"`。完整磁盘镜像使用 `loopdev=$(sudo losetup --find --show -P "$RK_ROOTFS_IMAGE")` 和 `lsblk -f "$loopdev"` 识别实际根分区，将该分区挂载到空目录。请勿将镜像直接挂在已有 sysroot 上。
2. 为完整 rootfs 准备 QEMU。挂载 `dev`、`proc`、`sys`、`run` 并将 DNS 绑定到根分区内的实际目标。若 `etc/resolv.conf` 为绝对符号链接，解析时须以目标根分区为根。使用 `sudo chroot "$RK_SYSROOT" /usr/bin/qemu-aarch64-static /bin/bash` 前将静态模拟器复制到目标 `usr/bin/`，并确认 AArch64 binfmt 已注册，便于执行 chroot 的子进程。
3. 在目标系统安装 `build-essential cmake pkg-config protobuf-compiler libprotobuf-dev libssl-dev libyaml-cpp-dev libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libswresample-dev`。确认 `usr/bin/protoc` 可执行，`usr/lib/aarch64-linux-gnu/` 内有 `libprotobuf.so` 和指向 `libstdc++.so.6` 的 `libstdc++.so`。另行提供匹配板级 SDK 的 MPP、RGA、RKNN 和 Algorithm 平台依赖。
4. 退出 chroot，反向卸载 DNS、run、sys、proc、dev、根分区，最后解除本次分配的磁盘 loop。只收集编译需要的目录，保留链接。在新工作区复测目标 protoc、双架构验证程序和相应项目的依赖后再更新校验清单。
