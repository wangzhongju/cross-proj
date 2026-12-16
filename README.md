# cross-proj 双架构交叉编译环境

在一套 Ubuntu 24.04 容器内构建 EIC7700（RISC-V 64）和 RK3588（AArch64）的 `media-agent`。日常编译使用已装好目标依赖的镜像和 sysroot，重建 ESWIN 系统镜像另有入口。操作步骤见 [运行手册](run.md)，各脚本的用途和调用顺序见 [脚本使用指南](scripts/README.md)。

## 从 GitHub 开始

使用 Linux x86_64 主机，准备 Bash、Git、GNU tar、zstd、sha256sum、rsync、Docker Engine 和 Compose。宿主用户需要能运行 Docker。请用可信的构建主机和包，容器使用特权模式，能访问宿主的设备和 loop。首次拉取源码需要这几个 GitHub 仓库的读取权限，首次构建 Docker 镜像还需访问 Ubuntu 软件源。

本流程在 **`arch_dev`** 分支。GitHub 默认分支可能不同。选择一个新的目录执行，主机路径不限，容器内统一为 `/workspace`。

```bash
git clone --branch arch_dev --single-branch --depth 1 git@github.com:wangzhongju/cross-proj.git
cd cross-proj

# 从 92 取默认的 5 个包，约 4.2 GiB。已备好包时跳过 rsync。
./scripts/prepare.sh default --list | rsync -avP --files-from=- \
  cdky@192.168.88.92:/home/cdky/workspace/github/save/cross-proj/packages/ packages/
./scripts/prepare.sh

# 构建并检查两个目标，命令均从宿主机项目根目录执行
./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'
./docker/docker.sh init './rk3588-sdk/scripts/run-media-agent-build.sh 8'
./docker/docker.sh stop
```

92 上的包源目录是 `/home/cdky/workspace/github/save/cross-proj/packages/`。在 92 的其他检出目录取包时，可将上面 rsync 的 `cdky@192.168.88.92:` 前缀去掉。正在该包源工程内操作时直接执行 `./scripts/prepare.sh`。无法访问 92 时，从维护者取得相同文件名和 SHA-256 的包，放入项目根目录的 `packages/`。无需访问旧工程。

## 大文件清单

Git 只跟踪 [SHA256SUMS](packages/SHA256SUMS)、准备脚本、源码版本和补丁。下表中的原包均留在 `packages/`，解包后还要为工作镜像、工具链、构建输出及 Docker 留足空间。所有 `.tar.zst` 内已带工程相对路径，应从**工程根目录**展开。优先让 `./scripts/prepare.sh` 按需校验、复制和解包，保留可执行位与符号链接。

| 模式 | `packages/` 下的文件 | 准备后的工程路径与用途 |
| --- | --- | --- |
| 全部 | `riscv64-glibc-ubuntu-24.04-gcc-nightly-2025.01.20-nightly.tar.xz` | 原样复制到 `docker/` 同名文件，由 Dockerfile 解至容器 `/opt/riscv/` [上游下载](https://github.com/riscv-collab/riscv-gnu-toolchain/releases/download/2025.01.20/riscv64-glibc-ubuntu-24.04-gcc-nightly-2025.01.20-nightly.tar.xz) |
| 全部 | `rk3588-gcc-10.3.tar.zst` | `rk3588-sdk/prebuilts/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu/`，完整工具链 `adbb295a970c4b39dc487c95226fe84d2c460072` |
| 默认、sources-202606 | `rk3588-ubuntu22.04.tar.zst` | `rk3588-sdk/sysroot/` 和 `rk3588-sdk/algorithm-thirdparty/`，含目标 protoc、库、头文件和 `arm/ubuntu22.04/rk3588/` 下的 RKNN、RGA、TurboJPEG、stb |
| 默认、sources-202606 | `riscv-ubuntu24.04.tar.zst` | `proj/media-agent/third_party/algorithm/3rdparty/riscv/ubuntu24.04/` 下的 yaml-cpp、OpenSSL 和 OpenCV |
| 默认 | `p550-202606.tar.zst` | `eswin-sdk-202606-ubuntu/eic7700-hifive-premier-p550/output/eic7700-hifive-premier-p550-ubuntu-24.04-preinstalled-server-riscv64-20260715-174215.img`，含开发依赖和目标 protoc |
| legacy | `p550-20250730.tar.zst` | `eswin-sdk-20250730/P550/output/` 下的 `root-P550-20260707-180927.ext4` 和 `boot-P550-20260707-180927.ext4` |
| sources-202606 | `eswin-sdk-202606-ubuntu-sources.tar.zst` | `eswin-sdk-202606-ubuntu/source/` 下的 `linux-eswin/`、`uboot-eswin/`、`opensbi-eswin/` |
| sources-202507 | `eswin-sdk-20250730-sources.tar.zst` | `eswin-sdk-20250730/source/` 下的 `linux-eswin/`、`uboot-eswin/`、`opensbi-eswin/` |
| 可选旧版桌面 | `supertuxkart_1.4+dfsg-4+b1rockos3_riscv64.deb`、`supertuxkart-data_1.4+dfsg-4+b1rockos3_all.deb` | 保持在 `packages/`，旧版 `mkrootfs.sh` 从 `/workspace/packages/` 读取。日常编译和 minimal 制镜均不需要 |

`./scripts/prepare.sh <模式> --list` 列出该模式用到的包。准备脚本检查选中的每个包，缺包或校验失败会停止。集齐全部 10 个包后还可运行 `(cd packages && sha256sum -c SHA256SUMS)`。请勿用外部清单覆盖 Git 中的校验值。镜像副本供交叉编译使用，勿直接刷板。

## 哪些文件由 Git 提供

[scripts/prepare_projects.sh](scripts/prepare_projects.sh) 从 GitHub 取固定提交，缺失才拉取。SSH 克隆会沿用 SSH，HTTPS 克隆默认走 HTTPS。也可设置 `CROSS_GIT_BASE=git@github.com:wangzhongju` 指定业务仓库地址前缀。

| 工程位置 | Git 来源与版本 |
| --- | --- |
| `proj/media-agent/` | `wangzhongju/media-agent` 的 `6ad72183b53f921471d2e171bc7014c3f6d73c43` |
| `proj/media-agent/third_party/protocol/` | 上述提交记录的 `wangzhongju/protocol` 版本 `98082666a1bde2cdb9419cb7000a7b722e325b5c` |
| `proj/media-agent/third_party/algorithm/` | `wangzhongju/algorithm` 的 `5f461dc563eb5c54d3ec2711eb591cc6f87079d2`，含双架构工具链配置 |
| `scripts/patches/media-agent.patch` | 本仓库管理的构建补丁，统一 RK3588 工具链、Release 默认值和 Debian 交叉打包 |

`media-agent` 原来记录的 algorithm 提交较早。脚本会将干净的旧版子模块切到表中版本，并应用构建补丁。此后在内层仓库看到补丁改动和 algorithm 指针变化是预期行为。脚本在 algorithm 的本地 Git 排除文件中忽略解包目录和构建输出。不要在里面递归更新子模块或把这些改动和大文件整体提交。训练用的 vision-pipeline 不参与构建。RK3588 依赖中只取了 edgeDeploy `f2009c43f55cea36f0c26c2bba973f5415160b55` 的目标头文件和库，无需克隆整个项目。

## 构建产物

- `proj/media-agent/build-riscv64/install/` 和 `proj/media-agent/build-aarch64/install/` 中分别是程序 `media_agent`、`lib/` 和 `config/`。
- `proj/media-agent/third_party/algorithm/build-aarch64/install/` 是 Algorithm 独立安装目录。
- `proj/media-agent/package/debian/output/` 存放可选的 ARM64 Debian 包。构建不会安装到设备。

可继续阅读 [运行手册](run.md)、[RK3588 脚本](rk3588-sdk/scripts/README.md) 和 [研发记录](docs/update.md)。
