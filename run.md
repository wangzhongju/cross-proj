# 双架构交叉编译运行手册

默认组合为 ESWIN 202606（P550 / EIC7700，Ubuntu 24.04 riscv64）和 RK3588（Ubuntu 22.04 aarch64）。首次执行按第 1、2 节操作即可。第 3 节是相同流程的交互式分步命令，第 4 节切换旧 SDK，第 5 节用于更换内核或从源码制镜。各节是独立入口。各脚本的功能和调用关系见 [脚本速查](scripts/README.md)。

## 1. 宿主机准备

先确认 [宿主机工具](README.md#从-github-开始) 和 [依赖包清单](packages/README.md)。下面的命令在 Linux 宿主机执行。已有 `arch_dev` 工作区时，进入该工作区，跳过克隆。若在 92 的 `/home/cdky/workspace/github/save/cross-proj` 本身执行，跳过 rsync。

```bash
git clone --depth 1 --branch arch_dev git@github.com:wangzhongju/cross-proj.git
cd cross-proj
./scripts/prepare.sh default --list | rsync -avP --files-from=- \
  cdky@192.168.88.92:/home/cdky/workspace/github/save/cross-proj/packages/ packages/
./scripts/prepare.sh
```

脚本先核对 5 个包的 SHA-256，再准备两个工具链、两个架构的依赖、P550 镜像和 Git 业务源码。再次执行会保留已有目录和可写镜像。若报告版本不符或补丁冲突，先保留本地工作，在新目录复现。不要在 `proj/media-agent` 内递归更新子模块。使用 HTTPS 克隆但本机代理不可用时，可执行 `CROSS_GIT_BASE=git@github.com:wangzhongju ./scripts/prepare.sh`。

## 2. 宿主机执行双架构构建

从工程根目录逐条执行。`start` 自动构建缺失的 Docker 镜像。首次构建或 Dockerfile 改动后也可显式执行 `compile`。带命令参数时 `start` 和 `init` 都会在容器内执行命令后返回宿主机，省略命令时在终端进入交互式 Bash。

```bash
./docker/docker.sh compile
./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'
./docker/docker.sh status
./docker/docker.sh init './rk3588-sdk/scripts/run-media-agent-build.sh 8'
./docker/docker.sh init 'cd /workspace/proj/media-agent/third_party/algorithm && ./scripts/build.sh --target aarch64 --jobs 8 --install'

# 检查已安装程序的架构和编译类型
file proj/media-agent/build-{riscv64,aarch64}/install/media_agent
grep '^CMAKE_BUILD_TYPE:' proj/media-agent/build-{riscv64,aarch64}/CMakeCache.txt
```

第一个程序应显示 RISC-V，第二个应显示 ARM aarch64。两个构建目录应显示 `Release`。RISC-V 验证入口执行挂载、依赖检查、chroot 检查、环境加载、编译与安装，检查 ELF 后自动恢复 sysroot 并卸载。RK3588 直接使用已解包的 sysroot，无需挂载设备。编译日志在 `rk3588-sdk/artifacts/`。

可选的 Debian 打包也从宿主机触发。`package_deb.sh` 接受 `--target` 和 `--jobs`，不接受 `--install`。它会重建自己的临时 `debian/` 和打包输出目录。

```bash
./docker/docker.sh init './rk3588-sdk/scripts/run-media-agent-package.sh 8'
dpkg-deb -f proj/media-agent/package/debian/output/media-agent_*_arm64.deb Package Version Architecture Depends
```

包架构应为 `arm64`。只生成安装包，不在板端执行安装。安装脚本有停止服务、替换安装目录和启动 systemd 服务的行为。

本次构建结束后在宿主机执行。

```bash
./docker/docker.sh stop
```

## 3. 在容器内分步检查和编译

宿主机执行 `./docker/docker.sh start` 进入容器，容器已在运行时执行 `./docker/docker.sh init`。统一容器提供 QEMU user mode、binfmt、loop、chroot、CMake 和 Debian 工具。`/workspace` 对应当前检出目录。多个检出共用一台机器时，先清理并停止旧容器，或同时指定不同的 `COMPOSE_PROJECT_NAME` 和 `CONTAINER_NAME`。

### 3.1 RISC-V

在容器内执行。先挂载，再编译，最后清理。需要多次增量编译时，可在清理之前重复执行构建命令。

```bash
cd /workspace
export SDK_VERSION=202606
./scripts/riscv_env_setup.sh /workspace P550 setup
./scripts/riscv_env_setup.sh /workspace P550 status
./scripts/riscv_env_setup.sh /workspace P550 deps
./scripts/riscv_env_setup.sh /workspace P550 exec 'dpkg --audit && apt-get check && protoc --version'
source ./scripts/source_sdk_env.sh P550

cd /workspace/proj/media-agent
./scripts/build.sh --target riscv64 --jobs 8 --install
file build-riscv64/install/media_agent

cd /workspace
./scripts/riscv_env_setup.sh /workspace P550 cleanup
```

- `status` 中，202606 看 `disk image` 指向的 `.img`，202507 看 `root image` 和 `boot image` 指向的 `.ext4`。未使用的镜像类型显示 `not found` 属于正常情况。
- `setup` 为完整镜像建立 loop 分区，或扩容并挂载独立 ext4。它绑定设备、proc、sys、临时目录、DNS 和工作区，备份工具链 sysroot，再将 `/opt/riscv/sysroot` 指向目标根分区。
- `deps` 核对编译器、FFmpeg、Protobuf、yaml-cpp、OpenSSL 和 ESWIN 软件包。全部已安装时直接检查包状态和目标 `protoc`，不刷新源。缺包时通过 chroot 联网安装，修改会保存在镜像里。要额外安装包，可在挂载期间执行 `./scripts/riscv_env_setup.sh /workspace P550 exec 'apt-get install -y libyaml-cpp-dev'`。
- 编译器前缀为 `/opt/riscv/bin/riscv64-unknown-linux-gnu-`。`cleanup` 先恢复工具链，再卸载绑定目录、文件系统和对应的 loop。手动流程中断后，在同一容器和 SDK 版本下执行 `cd /workspace && ./scripts/riscv_env_setup.sh /workspace P550 cleanup`，再切换 SDK、重启或停止容器。不要直接删除挂载目录。

自动验证可在容器内的命令前设置变量，例如在宿主机执行 `./docker/docker.sh start 'JOBS=4 ./scripts/verify_cross_compile.sh /workspace P550'` 可降低编译并发。确认依赖齐全时，`SKIP_DEPS=1` 会跳过新版的 `deps`，仍检查 dpkg 和 apt。`KEEP_MOUNT=1` 会保留挂载，验证失败时也需手动执行上述 `cleanup`。

### 3.2 RK3588

仍在容器内执行。`RK3588_SDK_ROOT=/workspace/rk3588-sdk`。`setup-toolchain.sh` 在容器启动时自动建立 `compat-bin/`，不会改动 RISC-V 工具链。目标 protoc 由 QEMU 执行，版本需与 sysroot 内的 libprotobuf 一致。

```bash
cd /workspace
./rk3588-sdk/scripts/setup-toolchain.sh
./rk3588-sdk/scripts/board-protoc.sh --version

cd /workspace/proj/media-agent
./scripts/build.sh --target aarch64 --jobs 8 --install
file build-aarch64/install/media_agent
file build-aarch64/install/lib/libcdky_{event,track}.so

cd third_party/algorithm
./scripts/build.sh --target aarch64 --jobs 8 --install
```

可选打包命令为 `cd /workspace/proj/media-agent && ./scripts/package_deb.sh --target aarch64 --jobs 8`。执行 `exit` 返回宿主机。需要重新创建容器时，在清理后从宿主机执行 `./docker/docker.sh restart`。

## 4. 切换旧版 ESWIN 202507

`202507` 映射到 `eswin-sdk-20250730/`。该版本为 RockOS / Debian，root 与 boot 使用独立 ext4。这里使用旧版开发镜像验证编译器和 QEMU，业务双架构构建仍按第 2 节使用 202606。宿主机在项目根目录执行。

```bash
./scripts/prepare.sh legacy --list | rsync -avP --files-from=- \
  cdky@192.168.88.92:/home/cdky/workspace/github/save/cross-proj/packages/ packages/
./scripts/prepare.sh legacy
SDK_VERSION=202507 ./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'
SDK_VERSION=202507 ./docker/docker.sh status
./docker/docker.sh stop
```

预期输出含 `P550 OK` 和 `Machine: RISC-V`。再次执行不带版本参数的 `start` 将恢复默认版本。

## 5. 可选的 ESWIN 源码制镜

仅当需要重新生成系统镜像时使用。建议用独立检出目录，避免与第 2 节的工作镜像混放。挂载脚本会按文件名选择最新镜像。制镜会重新生成板级工作目录，还会通过网络访问发行版、软件种子和厂商仓库。源包不含完整的 apt 仓库缓存。日常构建用第 1 节的预置镜像即可。

宿主机选择一个版本，使用下列命令取对应的源码包并进入容器。旧版将第一行改为 `version=202507`。

```bash
version=202606
./scripts/prepare.sh "sources-$version" --list | rsync -avP --files-from=- \
  cdky@192.168.88.92:/home/cdky/workspace/github/save/cross-proj/packages/ packages/
./scripts/prepare.sh "sources-$version"
SDK_VERSION="$version" ./docker/docker.sh start
```

以下命令在刚启动的容器内执行。202606 可用 `APT_UBUNTU_PORTS_MIRROR` 指定可访问的 Ubuntu Ports 镜像站。旧版的 `SDK_JOBS` 控制内核并行数。

```bash
cd /workspace
export APT_UBUNTU_PORTS_MIRROR=http://mirrors.tuna.tsinghua.edu.cn/ubuntu-ports
export SDK_JOBS=8
./scripts/patch_sdk_sources.sh
./scripts/build_minimal_system.sh P550
```

| 版本 | 输出路径 |
| --- | --- |
| 202606 | `eswin-sdk-202606-ubuntu/eic7700-hifive-premier-p550/output/*.img` |
| 202507 | `eswin-sdk-20250730/P550/output/root-P550-*.ext4`、`boot-P550-*.ext4` |

制镜日志位于 `logs/build-P550-*.log`。新镜像首次使用时需联网补开发包。202606 继续执行第 3.1 节。202507 在当前旧版容器中执行下列命令，不要把 SDK_VERSION 改成 202606。

```bash
cd /workspace
./scripts/riscv_env_setup.sh /workspace P550 setup
./scripts/riscv_env_setup.sh /workspace P550 deps
./scripts/riscv_env_setup.sh /workspace P550 exec 'dpkg --audit && apt-get check'
./scripts/riscv_env_setup.sh /workspace P550 cleanup
./scripts/verify_cross_compile.sh /workspace P550
```

旧版桌面制镜中断时，在容器内执行 `./scripts/prepare_desktop_build_env.sh status`。`recover` 会按路径匹配挂载和 loop 设备，范围可能包含旧工程。确认构建已结束、相关设备均可释放后，才执行 `./scripts/prepare_desktop_build_env.sh recover`。普通交叉编译中断按第 3.1 节清理即可。

## 6. 复现 Release 库体积

`RelWithDebInfo` 会把调试段带入共享库，旧版 `libcdky_event.so` 和 `libcdky_track.so` 曾分别达到约 60 MiB 和 24 MiB。默认 Release 构建无需手动 strip。若需要从空缓存重新生成，在容器中执行下列命令。`--clean` 会移除选中架构的已有构建目录。

```bash
cd /workspace/proj/media-agent
./scripts/build.sh --target aarch64 --type Release --jobs 8 --clean --install
stat -c '%n %s' build-aarch64/install/lib/libcdky_{event,track}.so
sha256sum build-aarch64/install/lib/libcdky_{event,track}.so
```

本仓库固定输入的参考结果如下。

| 文件 | 字节 | SHA-256 |
| --- | ---: | --- |
| `libcdky_event.so` | 1,414,056 | `10d283179ec7661c91afaa8e2a26ffc252ab5d404e781c7cb59280715739b6c7` |
| `libcdky_track.so` | 741,032 | `f8265f97680438f9344d5e4ae83cd9d150ef7fbcb764d060c1ebccf78e34960e` |

内存紧张时可把 `--jobs 8` 调低至 `--jobs 4`，验证入口传 `JOBS=4 ./scripts/verify_cross_compile.sh /workspace P550`。手工准备厂商 rootfs 和 92 上的临时资源处理见下方附录。

## 附录 A　更换 RK3588 厂商镜像时

这部分仅供维护 SDK 包时参考。第 1 节的 `rk3588-sdk/sysroot` 是裁剪后的编译目录，不含完整操作系统，不能在它上面执行 chroot。若要制作新的 sysroot，请在**另一个工作区**使用与开发板 ABI 匹配的官方 rootfs 副本。当前目标使用 Ubuntu 22.04、glibc 2.35。完整 GCC 源目录在官方 SDK 的 `prebuilts/gcc/linux-x86/aarch64/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu/`，需要连同内部 include、libexec 和 specs 一起复制。

1. 在容器内将 `RK_SYSROOT` 指向空目录。独立 ext4 可执行 `sudo mount -o loop "$RK_ROOTFS_IMAGE" "$RK_SYSROOT"`。完整磁盘镜像使用 `loopdev=$(sudo losetup --find --show -P "$RK_ROOTFS_IMAGE")` 和 `lsblk -f "$loopdev"` 识别实际根分区，将该分区挂载到空目录。请勿将镜像直接挂在已有 sysroot 上。
2. 为完整 rootfs 准备 QEMU。挂载 `dev`、`proc`、`sys`、`run` 并将 DNS 绑定到根分区内的实际目标。若 `etc/resolv.conf` 为绝对符号链接，解析时须以目标根分区为根。使用 `sudo chroot "$RK_SYSROOT" /usr/bin/qemu-aarch64-static /bin/bash` 前将静态模拟器复制到目标 `usr/bin/`，并确认 AArch64 binfmt 已注册，便于执行 chroot 的子进程。
3. 在目标系统安装 `build-essential cmake pkg-config protobuf-compiler libprotobuf-dev libssl-dev libyaml-cpp-dev libavformat-dev libavcodec-dev libavutil-dev libswscale-dev libswresample-dev`。确认 `usr/bin/protoc` 可执行，`usr/lib/aarch64-linux-gnu/` 内有 `libprotobuf.so` 和指向 `libstdc++.so.6` 的 `libstdc++.so`。另行提供匹配板级 SDK 的 MPP、RGA、RKNN 和 Algorithm 平台依赖。
4. 退出 chroot，反向卸载 DNS、run、sys、proc、dev、根分区，最后解除本次分配的磁盘 loop。只收集编译需要的目录，保留链接。在新工作区复测目标 protoc、双架构构建和包依赖后再更新校验清单。

## 附录 B　92 上内存紧张时

先降低并发。若维护窗口允许暂停 RagFlow，应先记录 `/home/cdky/workspace/github/ragflow/docker` 内 Compose 项目 `ragflow-v0272` 正在运行的服务。使用 `docker-compose.yml` 和 `docker-compose.local92.yml`，仅对记录的服务执行 `stop` 和后续的 `start`，用 `ps` 确认恢复。不要运行 `down -v`。本项目脚本不会停止 RagFlow 或删除它的数据卷。
