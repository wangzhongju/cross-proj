# 依赖包下载与校验

首次验证只需 **4 个文件，约 4.13 GiB**。Git 在本目录中只管理本说明和 [SHA256SUMS](SHA256SUMS)。按 [run.md 的取包步骤](../run.md#取包) 向项目所属者索取网盘链接，下载原文件到 `packages/`，保持原名。网盘链接目前是占位符。

下表中的**原件**有直接下载地址。**项目包**由维护者按仓库的目录结构归档，链接指向对应厂商或开源项目的原始材料。即使版本相同，重新裁剪、添加依赖或压缩后，文件摘要也会变化。要通过当前校验，请从所属者取得与清单匹配的项目包。

## 按任务选包

在仓库根目录先查看清单，取齐后运行准备命令。`--list` 只打印文件名，未取包时也可使用。

```bash
mode=default
./scripts/prepare.sh "$mode" --list
# 将列出的文件放入 packages/ 后执行
./scripts/prepare.sh "$mode"
```

| 模式 | 任务 | 下表编号 | 合计 |
| --- | --- | --- | ---: |
| `default` | [双架构验证](../run.md#2-准备和验证交叉编译环境) | 1、2、3、4 | 4.13 GiB |
| `legacy` | [旧版 P550](../run.md#4-切换旧版-eswin-202507) | 1、2、5 | 4.33 GiB |
| `sources-202606` | [制作 Ubuntu 镜像](../run.md#5-可选的-eswin-源码制镜) | 1、2、3、6 | 1.43 GiB |
| `sources-202507` | 制作 RockOS 镜像 | 1、2、7 | 0.96 GiB |

## 默认环境

| 编号及文件 | 获取方式与上游地址 | 用途和安装位置 |
| --- | --- | --- |
| 1. `riscv64-glibc-ubuntu-24.04-gcc-nightly-2025.01.20-nightly.tar.xz`<br>557.3 MiB | **原件** · [RISC-V GNU 工具链直链](https://github.com/riscv-collab/riscv-gnu-toolchain/releases/download/2025.01.20/riscv64-glibc-ubuntu-24.04-gcc-nightly-2025.01.20-nightly.tar.xz) · [版本页](https://github.com/riscv-collab/riscv-gnu-toolchain/releases/tag/2025.01.20) | 复制到 `docker/`，由 [Dockerfile](../docker/Dockerfile) 解至容器 `/opt/riscv/` |
| 2. `rk3588-gcc-10.3.tar.zst`<br>195.2 MiB | **项目包** · [瑞芯微 RK3588 SDK 获取说明](https://www.rock-chips.com/a/cn/news/rockchip/2022/0310/1545.html) · [Arm GCC 10.3-2021.07 上游原包](https://developer.arm.com/-/media/Files/downloads/gnu-a/10.3-2021.07/binrel/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu.tar.xz) | SDK 中的完整 GCC 10.3.1 目录，版本 `adbb295a`，安装到 `rk3588-sdk/prebuilts/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu/` |
| 3. `rk3588-ubuntu22.04.tar.zst`<br>472.7 MiB | **项目包** · [瑞芯微固件下载](https://redmine.rock-chips.com/urllist) · [Ubuntu Base 22.04 arm64](https://cdimage.ubuntu.com/ubuntu-base/releases/22.04/release/) · [MPP](https://github.com/rockchip-linux/mpp) · [RGA](https://github.com/airockchip/librga) · [RKNN](https://github.com/airockchip/rknn-toolkit2) | 仅提取 `rk3588-sdk/sysroot/`，含头文件、目标库及 `protoc` 3.12.4。额外的算法依赖留在包内 |
| 4. `p550-202606.tar.zst`<br>2.94 GiB | **项目包** · [ESWIN 开发者社区](https://www.eswincomputing.com/community/h5/index.html#/devSport?tid=1)，查找 EIC7700、HiFive Premier P550 和 `EIC7X-26.06`。可用 6 号包[重新制镜](../run.md#5-可选的-eswin-源码制镜) | 已安装开发依赖和 `protoc` 3.21.12 的 Ubuntu 24.04 工作镜像，解至 `eswin-sdk-202606-ubuntu/eic7700-hifive-premier-p550/output/*.img` |

## 旧版、源码和可选文件

| 编号及文件 | 获取方式与上游地址 | 用途和安装位置 |
| --- | --- | --- |
| 5. `p550-20250730.tar.zst`<br>3.60 GiB | **项目包** · [ESWIN 开发者社区](https://www.eswincomputing.com/community/h5/index.html#/devSport?tid=1) · [ESWIN 20250730 发行页](https://github.com/eswincomputing/eic7x-images/releases/tag/Debian-v1.0.0-20250730) | P550 RockOS 工作镜像，解至 `eswin-sdk-20250730/P550/output/` 下的 `root-P550-*.ext4` 和 `boot-P550-*.ext4` |
| 6. `eswin-sdk-202606-ubuntu-sources.tar.zst`<br>237.6 MiB | **项目包** · `EIC7X-26.06` 的 [Linux](https://github.com/eswincomputing/linux-stable/tree/EIC7X-26.06)、[U-Boot](https://github.com/eswincomputing/u-boot/tree/EIC7X-26.06)、[OpenSBI](https://github.com/eswincomputing/opensbi/tree/EIC7X-26.06) | `eswin-sdk-202606-ubuntu/source/` |
| 7. `eswin-sdk-20250730-sources.tar.zst`<br>232.0 MiB | **项目包** · `EIC7X-2025.07` 的 [Linux](https://github.com/eswincomputing/linux-stable/tree/EIC7X-2025.07)、[U-Boot](https://github.com/eswincomputing/u-boot/tree/EIC7X-2025.07)、[OpenSBI](https://github.com/eswincomputing/opensbi/tree/EIC7X-2025.07) | `eswin-sdk-20250730/source/` |
| 8. `riscv-ubuntu24.04.tar.zst`<br>16.3 MiB | **项目包** · [OpenCV 4.12](https://github.com/opencv/opencv/releases/tag/4.12.0)、[OpenSSL](https://openssl-library.org/source/) 和 [yaml-cpp 0.8](https://github.com/jbeder/yaml-cpp/releases/tag/0.8.0) | 仅供需要 RISC-V 预编译依赖的算法项目使用，开发者自行管理 |
| 9. `supertuxkart_1.4+dfsg-4+b1rockos3_riscv64.deb`<br>4.4 MiB | **原件** · [RockOS 20250730 程序直链](https://mirror.iscas.ac.cn/rockos/20250730/rockos-gles/pool/main/s/supertuxkart/supertuxkart_1.4+dfsg-4+b1rockos3_riscv64.deb) | 保留在 `packages/`，旧版桌面制镜或修复使用 |
| 10. `supertuxkart-data_1.4+dfsg-4+b1rockos3_all.deb`<br>598.7 MiB | **原件** · [RockOS 20250730 数据直链](https://mirror.iscas.ac.cn/rockos/20250730/rockos-gles/pool/main/s/supertuxkart/supertuxkart-data_1.4+dfsg-4+b1rockos3_all.deb) | 保留在 `packages/`，与 9 号包配套 |

两个源码包均包含 `linux-eswin/`、`uboot-eswin/`、`opensbi-eswin/`。制镜还需联网获取软件包。工作镜像供编译使用，请勿直接刷板。8 至 10 号文件不在任何一种 `prepare.sh` 模式的清单内。

## 算法依赖和软链接

3 号包同时收录 `rk3588-sdk/algorithm-thirdparty/arm/ubuntu22.04/` 的目标库（含来自 edgeDeploy `f2009c43` 的板级依赖）和三个相对软链接。8 号包保留旧项目内部路径 `proj/media-agent/third_party/algorithm/3rdparty/riscv/ubuntu24.04/`。如需使用，请先校验，在空目录查看内容，再按业务工程的依赖约定接入。环境脚本不会展开这两组文件，也不会清理已有的目录或链接。

旧版 Algorithm 的 AArch64 工具链把 `THIRD_PARTY_PATH` 设为 `rk3588-sdk/algorithm-thirdparty`。其 CMake 查找模块在同一根目录下寻找平台库和公共头文件。`eigen3`、`json`、`spdlog` 分别链接到 `../../proj/media-agent/third_party/algorithm/3rdparty/` 下的同名目录，便于复用项目已有的头文件。在固定布局下可减少重复拷贝，但项目未检出或移动时链接会失效，版本也会随源码切换。

长期建议由业务工程分别声明公共头文件目录和目标平台库目录。工具链负责指定编译器及 `CMAKE_SYSROOT`，业务 CMake 用 `find_package` 和导入目标声明依赖。对于没有 CMake 配置的库，可在项目内定义导入目标并指定头文件与库路径。按架构、发行版和版本固定依赖包与校验值。限制 CMake 仅在目标 sysroot 和指定的目标依赖目录中查找库，避免误用宿主机的库。此方案需要配合调整业务工程。

## 校验和更新

- 准备脚本只校验所选包，缺包或摘要不符会在解包前停止。集齐 10 个包（约 8.79 GiB）后可在仓库根目录执行 `(cd packages && sha256sum -c SHA256SUMS)`。
- 维护者更新 `.tar.zst` 时，从工程根目录按上表路径打包，保留链接和执行权限。源码排除 `.git`，工作镜像先卸载。更换 sysroot 见 [run.md 附录 A](../run.md#附录-a-更换-rk3588-厂商镜像时)。
- 例如在已准备好 RK3588 工具链的仓库根目录生成候选包。输出写入新目录，不改已有文件。

```bash
stage=$(mktemp -d)
name=rk3588-gcc-10.3.tar.zst
base=rk3588-sdk/prebuilts/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu
tar --zstd --exclude=.git -cf "$stage/$name" "$base"
(cd "$stage" && sha256sum "$name")
printf '候选包路径 %s\n' "$stage/$name"
```

在新的测试检出中放好候选包和其他必需包，仅在该检出更新对应摘要，按 [run.md](../run.md) 复测。若内部路径或文件名改变，同步更新 [prepare.sh](../scripts/prepare.sh)。通过后由项目所属者更新网盘，Git 只提交校验清单、说明和必要的脚本。
