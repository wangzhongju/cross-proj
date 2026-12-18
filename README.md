# cross-proj 双架构交叉编译环境

在同一个 Ubuntu 24.04 容器中为 ESWIN P550（RISC-V 64，Ubuntu 24.04）和 RK3588（AArch64，Ubuntu 22.04）交叉编译。默认流程编译两个独立的 C++ 程序，用 QEMU 运行并检查 ELF 架构。无需业务仓库或开发板。

## 从 GitHub 开始

普通克隆后切换到 **`arch_dev`**。在 x86_64 Linux 上使用 Bash、Git、GNU tar、zstd、GNU coreutils、awk、cmp 和带 Compose 的 Docker Engine。宿主用户需要 Docker 权限。容器使用特权模式并访问宿主设备，请使用可信主机和依赖包。

```bash
git clone https://github.com/wangzhongju/cross-proj.git
cd cross-proj
git switch arch_dev
./scripts/prepare.sh default --list
```

按照 [run.md 第 1 节](run.md#1-获取仓库和依赖包) 从项目所属者取得清单中的 **4 个包**（约 4.13 GiB），放到 `packages/`。已备齐时直接继续。

```bash
./scripts/prepare.sh
./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'
./docker/docker.sh stop
```

检查输出中的 `RK3588 OK` 和 `P550 OK`。首次启动会自动构建缺失的容器镜像，需要能访问 Docker 镜像源和 Ubuntu 软件源。多个检出共用一台主机时，先按[运行手册](run.md)设置独立容器名和 Compose 项目名。

## 目录和职责

| 路径 | 内容 |
| --- | --- |
| [packages/](packages/README.md) | 获取方式、上游链接及 [SHA-256 清单](packages/SHA256SUMS)。大包不入 Git |
| [scripts/](scripts/README.md) | 校验和解包、挂载目标系统、交叉编译验证、可选的 ESWIN 源码制镜 |
| [docker/](docker/Dockerfile) | 容器构建入口和 RISC-V 工具链。容器中的 `/workspace` 对应当前检出目录 |
| `eswin-sdk-202606-ubuntu/`、`eswin-sdk-20250730/` | 新版 Ubuntu 磁盘镜像和旧版 RockOS 分区镜像各自的 SDK 工作区 |
| [rk3588-sdk/](rk3588-sdk/scripts/README.md) | AArch64 GCC、兼容命令和目标 sysroot |
| `logs/` | 验证程序 `rk3588-hello` 和 `p550-hello` |
| `proj/` | 由开发者自行管理。环境准备和验证均不创建、拉取或修改其中的项目 |

手动挂载、旧版 SDK 验证、从源码制镜及项目接入见 [run.md](run.md)。历史研发记录中的业务构建命令对应当时的项目版本。
