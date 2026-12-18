# scripts 脚本速查

## 常用入口

[备好依赖包](../packages/README.md) 后，在宿主机项目根目录执行。引号内的命令由 Docker 在容器的 `/workspace` 运行。

| 任务 | 命令 |
| --- | --- |
| 首次准备双架构环境 | `./scripts/prepare.sh` |
| 验证 RK3588 和 P550 | `./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'` |
| 停止验证容器 | `./docker/docker.sh stop` |

## 调用关系

- [`prepare.sh`](prepare.sh) 在宿主机校验并解包，按模式准备工具链、依赖、镜像或 SDK 源码。
  - 只处理 SDK 相关路径，保留开发者的项目目录和依赖链接。使用 `./scripts/prepare.sh default --list` 可先查看所需文件。
- [`docker.sh start / init`](../docker/docker.sh) 初始化容器，再执行传入的命令。
  - [`prepare_desktop_build_env.sh`](prepare_desktop_build_env.sh) 自动准备 QEMU 和 loop 设备。
  - [`setup-toolchain.sh`](../rk3588-sdk/scripts/setup-toolchain.sh) 自动检查 RK3588 工具链并建立兼容链接。
  - [`verify_cross_compile.sh`](verify_cross_compile.sh) 分别编译并链接 C++ 示例、检查 ELF、通过 QEMU 运行。旧版仅验证 P550。
    - [`board-protoc.sh`](../rk3588-sdk/scripts/board-protoc.sh) 在新版验证中通过 QEMU 执行 RK3588 sysroot 内的 `protoc`。
    - [`riscv_env_setup.sh`](riscv_env_setup.sh) 管理挂载和目标依赖，验证退出时默认执行 `cleanup`。
      - [`chroot_mount.sh`](chroot_mount.sh) 按 `setup`、`status`、`cleanup` 的要求挂载、查询或卸载镜像。
      - [`use_rootfs_sysroot.sh`](use_rootfs_sysroot.sh) 将编译器指向目标根文件系统，结束时恢复。
      - [`install_chroot_deps.sh`](install_chroot_deps.sh) 在 `deps` 阶段检查并补装镜像内的开发依赖。
      - [`chroot_exec.sh`](chroot_exec.sh) 在目标系统内运行 `exec` 指定的命令。
    - [`source_sdk_env.sh`](source_sdk_env.sh) 选择板型，在当前 Shell 加载 SDK 环境。
- [`build_minimal_system.sh`](build_minimal_system.sh) 在容器内[从源码构建](../run.md#5-可选的-eswin-源码制镜)引导程序、内核和系统镜像。
  - [`patch_sdk_sources.sh`](patch_sdk_sources.sh) 在加载 `source_sdk_env.sh` 前后修补 SDK 源码和板级副本。

[`sdk_common.sh`](sdk_common.sh) 为上述 SDK 脚本统一解析版本和路径。[`repair_desktop_rootfs.sh`](repair_desktop_rootfs.sh) 修复旧版桌面镜像的软件包，按需调用 `chroot_mount.sh`。

[手动调试与清理](../run.md#31-risc-v) · [旧版 P550 验证](../run.md#4-切换旧版-eswin-202507) · [业务接入说明](../run.md#6-开发者接入业务项目)
