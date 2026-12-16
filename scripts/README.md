# scripts 脚本使用指南

**日常编译用到本目录的两个入口。** 宿主机上的 [`prepare.sh`](prepare.sh) 准备两套工具链、源码和依赖。容器里的 [`verify_cross_compile.sh`](verify_cross_compile.sh) 负责 P550（RISC-V）的编译与验证。RK3588（AArch64）的编译和打包入口在 [rk3588-sdk/scripts](../rk3588-sdk/scripts/README.md)。

## 按任务选入口

首次克隆请先按 [运行手册第 1 节](../run.md#1-宿主机准备) 取得所需的包。以下命令都在 **Linux 宿主机的项目根目录** 输入。`docker.sh` 会在容器的 `/workspace` 执行引号内的命令，该目录对应当前项目根目录。

| 我要做什么 | 宿主机命令 | 如何确认结果 |
| --- | --- | --- |
| [列出所需的包](#准备工具链和源码) | `./scripts/prepare.sh default --list` | 只列出所需的 5 个文件名，供对照 `packages/` |
| 准备双架构编译环境 | `./scripts/prepare.sh` | 看到 `Ready: default`，可以启动容器 |
| [编译并验证 P550](#验证过程) | `./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'` | 输出含 `Machine:` 和 `RISC-V` |
| 编译 RK3588 | `./docker/docker.sh init './rk3588-sdk/scripts/run-media-agent-build.sh 8'` | 查看 `proj/media-agent/build-aarch64/install/media_agent` |
| [检查 P550 镜像和挂载](#手动调试) | `./docker/docker.sh init './scripts/riscv_env_setup.sh /workspace P550 status'` | 查看 SDK、镜像路径和挂载点 |
| [从源码制作系统镜像](#从源码制作系统镜像) | 按 [运行手册第 5 节](../run.md#5-可选的-eswin-源码制镜) 选择 `sources-202606` 或 `sources-202507` | 查看板级目录下的 `output/` 和项目的 `logs/` |

环境准备好后可直接编译。`docker.sh compile` 构建 Docker 镜像，`docker.sh status` 查看容器状态。编译结果看上表中的输出和产物。正常结束后在宿主机运行 `./docker/docker.sh stop`。

## 准备工具链和源码

| 宿主机脚本 | 何时运行 | 读取和写入的内容 |
| --- | --- | --- |
| [`prepare.sh`](prepare.sh) | 首次准备或切换用途时手动执行 | 依据 [SHA256SUMS](../packages/SHA256SUMS) 校验本地包，将 RISC-V 工具链原包复制到 `docker/`，将其余包解压到相应工程目录。缺包或校验失败会停止，已有工作镜像会保留。 |
| [`prepare_projects.sh`](prepare_projects.sh) | `default` 和 `sources-202606` 自动调用 | 按固定提交准备 `media-agent`、`protocol` 和 `algorithm`，将 [构建补丁](patches/media-agent.patch) 应用到 `proj/media-agent/`。内层仓库出现补丁改动和子模块指针变化属于预期。 |

`./scripts/prepare.sh <模式> --list` 只打印清单，去掉 `--list` 才会校验和准备文件。大包需事先放入 `packages/`，具体文件名、来源和解压位置见 [大文件清单](../README.md#大文件清单)。首次获取业务源码需要相应的 GitHub 仓库读取权限。若遇到版本不符或补丁冲突，先保留本地修改，参照 [源码版本表](../README.md#哪些文件由-git-提供) 核对检出版本。

| 模式 | 用途 | 除两套工具链外还会准备 |
| --- | --- | --- |
| `default`（省略模式时使用） | 编译两种架构的业务程序 | 双架构依赖、业务源码、P550 Ubuntu 24.04 工作镜像 |
| `legacy` | 验证旧版编译器和 QEMU | P550 旧版系统的 root 和 boot 两个 ext4 镜像 |
| `sources-202606` | 重建 Ubuntu 镜像 | 双架构依赖、业务源码、202606 版 SDK 源码 |
| `sources-202507` | 重建旧版镜像 | 20250730 版 SDK 源码 |

## 验证过程

[`verify_cross_compile.sh`](verify_cross_compile.sh) 的两个参数分别是工作区和板型，默认为 `/workspace` 和 `P550`。它调用 [`riscv_env_setup.sh`](riscv_env_setup.sh) 管理挂载和目标系统。下表按执行顺序列出各步骤和负责的脚本，自动验证时无需逐个执行。

**rootfs** 是从镜像挂载出的目标系统根目录。**sysroot** 是交叉编译器查找目标头文件和库的根目录。`setup` 将这两者关联起来，`cleanup` 恢复工具链原来的目录。

| 步骤 | 负责的脚本 | 具体操作 |
| --- | --- | --- |
| 1. 选择 SDK | [`sdk_common.sh`](sdk_common.sh) | 供各脚本加载的函数库。解析版本、板名和输出路径。`SDK_VERSION` 默认是 `202606`（兼容 `20260630`），板名 `P550` 对应 `eic7700-hifive-premier-p550`。旧版 `202507` 对应 `20250730`。 |
| 2. `setup` 挂载镜像 | [`chroot_mount.sh`](chroot_mount.sh) | 按文件名排序取最后一个匹配的镜像。新版通过 loop 设备挂载 `.img` 分区，旧版按需扩容并挂载两个 ext4。绑定设备、系统目录、DNS 和工作区。`status` 可查看实际路径。 |
| 3. `setup` 切换工具链 | [`use_rootfs_sysroot.sh`](use_rootfs_sysroot.sh) | 备份工具链原有目录，将 `/opt/riscv/sysroot` 链接到挂载的 rootfs。 |
| 4. `deps` 准备依赖 | [`install_chroot_deps.sh`](install_chroot_deps.sh) | 202606 默认检查 FFmpeg、Protobuf、OpenSSL 和 ESWIN 等开发包。缺包时联网安装，检查目标 `protoc` 并补齐头文件链接。改动保存在工作镜像中。 |
| 5. `exec` 检查包状态 | [`chroot_exec.sh`](chroot_exec.sh) | 在已挂载的目标系统内以 root 身份执行命令。验证脚本会检查 `dpkg --audit` 和 `apt-get check`，交互终端中省略命令可进入目标系统。 |
| 6. 加载环境 | [`source_sdk_env.sh`](source_sdk_env.sh) | 自动选择 SDK 的板型菜单，加载 `setenv.sh`。手动使用时执行 `source ./scripts/source_sdk_env.sh P550`，使变量和函数在当前 Bash 中生效。 |
| 7. 编译并检查 | [`verify_cross_compile.sh`](verify_cross_compile.sh) | 根据版本选择下方的验证目标，用 `file` 和 `readelf` 检查生成的 ELF 文件。 |
| 8. `cleanup` 退出清理 | [`riscv_env_setup.sh`](riscv_env_setup.sh) | 先恢复 sysroot，再卸载文件系统、释放对应的 loop 设备。验证脚本默认在退出时执行，普通报错也会触发。 |

- **202606** 进入 `proj/media-agent/`，默认执行 `./scripts/build.sh --target riscv64 --jobs 8 --install`。`--install` 将程序、库和配置放在工程的 `proj/media-agent/build-riscv64/install/` 下，主程序名为 `media_agent`。
- **202507** 仅编译 `logs/p550-hello` 并通过 QEMU 运行，预期显示 `P550 OK`。切换示例见 [运行手册第 4 节](../run.md#4-切换旧版-eswin-202507)。

## 手动调试

仅在需要检查目标系统、补依赖或重复编译时使用。先在宿主机执行 `./docker/docker.sh init` 进入容器。以下命令在 **同一容器、同一 SDK 版本** 下逐条执行，示例使用默认的 202606。

```bash
cd /workspace
./scripts/riscv_env_setup.sh /workspace P550 status
./scripts/riscv_env_setup.sh /workspace P550 setup
./scripts/riscv_env_setup.sh /workspace P550 deps
./scripts/riscv_env_setup.sh /workspace P550 exec 'protoc --version'
source ./scripts/source_sdk_env.sh P550
```

查看 `status` 时，先核对 `sdk` 和 `output dir`，再看当前版本使用的镜像字段。

- **202606** 查看 `disk image` 对应的 `.img`。`root image` 和 `boot image` 显示 `not found` 属于正常情况。
- **202507** 查看 `root image` 和 `boot image` 对应的两个 `.ext4`。`disk image` 显示 `not found` 属于正常情况。

此时可按 [运行手册第 3.1 节](../run.md#31-risc-v) 增量编译。若软件源连接超时，可在容器内设置 `APT_UBUNTU_PORTS_MIRROR` 后重试 `deps`。缺包时脚本默认使用清华 Ubuntu Ports 镜像源并强制使用 IPv4。

**手动调试结束或中途失败时**，如果进入过交互式 chroot，先用 `exit` 退出。接着在容器中执行以下命令，确认 `status` 不再列出该 rootfs 的挂载记录后，再停止容器或切换 SDK。不要直接删除挂载目录。

```bash
cd /workspace
./scripts/riscv_env_setup.sh /workspace P550 cleanup
./scripts/riscv_env_setup.sh /workspace P550 status
```

`mount` 和 `umount` 只管理挂载，`sysroot-link` 和 `sysroot-restore` 只管理链接。平时成对使用 `setup` 和 `cleanup` 即可。

自动验证也支持以下选项。把变量放在**容器内的命令**前，例如宿主机执行 `./docker/docker.sh start 'JOBS=4 ./scripts/verify_cross_compile.sh /workspace P550'`。

| 选项 | 何时使用 | 影响 |
| --- | --- | --- |
| `JOBS=4` | 内存不足 | 将新版业务编译的并发数从 8 降至 4 |
| `SKIP_DEPS=1` | 已确认新版镜像依赖齐全 | 跳过 `deps`，仍检查 dpkg 和 apt 状态 |
| `KEEP_MOUNT=1` | 验证后继续调试 | 跳过退出时的自动清理，即使验证失败也需手动 `cleanup` |

## 从源码制作系统镜像

日常编译可直接使用预置镜像。只有需要修改内核或重新生成镜像时，才按 [运行手册第 5 节](../run.md#5-可选的-eswin-源码制镜) 准备对应版本的源码包并启动容器。制镜会联网下载软件包、重建板级工作目录，建议使用独立的检出目录。

| 容器脚本 | 何时运行 | 作用和输出 |
| --- | --- | --- |
| [`build_minimal_system.sh`](build_minimal_system.sh) | 在 `/workspace` 执行 `./scripts/build_minimal_system.sh P550` | 加载 SDK 环境并调用 `make_all` 构建引导程序、内核和系统镜像。新版输出 `.img`，旧版输出 root 和 boot 两个 `.ext4`，日志写入 `logs/build-P550-*.log`。 |
| [`patch_sdk_sources.sh`](patch_sdk_sources.sh) | 制镜脚本在加载 SDK 环境前后自动调用，也可单独执行 | 直接修改 SDK 的 `setenv.sh`、U-Boot、内核和制镜脚本及已有板级副本，处理编译兼容性和依赖安装问题。 |

## 容器初始化和旧版桌面修复

| 容器脚本 | 何时运行 | 作用和注意事项 |
| --- | --- | --- |
| [`prepare_desktop_build_env.sh`](prepare_desktop_build_env.sh) | [`docker.sh`](../docker/docker.sh) 的 `start` 和 `init` 自动调用 `setup` | 注册 QEMU 的 RISC-V 执行支持，补齐 loop 设备节点。桌面制镜中断时用 `status` 查看进程、挂载和 loop 设备。 |
| [`repair_desktop_rootfs.sh`](repair_desktop_rootfs.sh) | 旧版桌面镜像的 locale 或软件包配置失败时手动执行 `./scripts/repair_desktop_rootfs.sh P550` | 需要 `packages/` 下两个 SuperTuxKart deb。按需挂载并修改镜像，修复语言环境、安装本地包和依赖。完成后在同一旧版容器中执行 `./scripts/riscv_env_setup.sh /workspace P550 cleanup`。详见 [问题记录](../ESWIN_LOG.md)。 |

**旧版桌面制镜中断**时，先执行 `./scripts/prepare_desktop_build_env.sh status`。确认构建已经结束且列出的设备均可释放后，才使用 `./scripts/prepare_desktop_build_env.sh recover`。`recover` 会先调用清理逻辑，按路径匹配卸载目录、释放 loop 设备，再初始化环境。默认匹配范围包含旧工程路径，共用主机时要核对其他工作区。普通交叉编译中断时用 [手动调试](#手动调试) 中的 `cleanup`。
