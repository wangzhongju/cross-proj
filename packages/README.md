# packages 依赖包清单

**日常编译 P550 和 RK3588 只需 5 个包，约 4.15 GiB。** 全部 10 个包约 8.79 GiB。本目录由 Git 管理的文件只有本说明和 [SHA256SUMS](SHA256SUMS)，大包由 92 服务器提供。

## 按需取包

在 Linux 宿主机的项目根目录执行。已在 92 的包源工程中工作，或本地已备齐对应包时，跳过 `rsync`。

```bash
mode=default
./scripts/prepare.sh "$mode" --list | rsync -avP --files-from=- \
  cdky@192.168.88.92:/home/cdky/workspace/github/save/cross-proj/packages/ packages/
./scripts/prepare.sh "$mode"
```

| `mode` | 适用场景 | 包数 | 压缩包总量 |
| --- | --- | ---: | ---: |
| `default` | [双架构业务编译](../run.md#2-宿主机执行双架构构建)，使用预置 Ubuntu 镜像 | 5 | 4.15 GiB |
| `legacy` | [旧版 P550 验证](../run.md#4-切换旧版-eswin-202507)，使用预置 RockOS 镜像 | 3 | 4.33 GiB |
| `sources-202606` | [从源码制作 Ubuntu 镜像](../run.md#5-可选的-eswin-源码制镜) | 5 | 1.44 GiB |
| `sources-202507` | 从源码制作旧版 RockOS 镜像 | 3 | 0.96 GiB |

[`prepare.sh`](../scripts/prepare.sh) 的 `--list` 只列文件名。去掉该选项后，脚本先校验所选包，再复制或解包。原包留在 `packages/`。下表列出压缩大小和相对于项目根目录的解包位置。源码制镜还需联网获取系统软件包。

## 日常编译的 5 个包

| 文件 | 来源和用途 | 准备后的位置 |
| --- | --- | --- |
| `riscv64-glibc-ubuntu-24.04-gcc-nightly-2025.01.20-nightly.tar.xz`<br>557.3 MiB | [RISC-V GNU 工具链 2025.01.20](https://github.com/riscv-collab/riscv-gnu-toolchain/releases/download/2025.01.20/riscv64-glibc-ubuntu-24.04-gcc-nightly-2025.01.20-nightly.tar.xz)，编译 P550 程序 | 原包复制到 `docker/`，由 [Dockerfile](../docker/Dockerfile) 解至容器 `/opt/riscv/` |
| `rk3588-gcc-10.3.tar.zst`<br>195.2 MiB | RK3588 SDK 的 AArch64 GCC 10.3.1，工具链提交 `adbb295a` | `rk3588-sdk/prebuilts/gcc-arm-10.3-2021.07-x86_64-aarch64-none-linux-gnu/` |
| `rk3588-ubuntu22.04.tar.zst`<br>472.7 MiB | RK3588 Ubuntu 22.04 编译用 sysroot、目标 `protoc` 3.12.4 和算法依赖，含取自 edgeDeploy `f2009c43` 的 RKNN、RGA 等库 | `rk3588-sdk/sysroot/` 和 `rk3588-sdk/algorithm-thirdparty/` |
| `riscv-ubuntu24.04.tar.zst`<br>16.3 MiB | Algorithm 的 RISC-V 预编译依赖，含 OpenCV 4.12、OpenSSL 和 yaml-cpp 0.8 | `proj/media-agent/third_party/algorithm/3rdparty/riscv/ubuntu24.04/` |
| `p550-202606.tar.zst`<br>2.94 GiB | ESWIN 202606 的 Ubuntu 24.04 工作镜像，含目标 `protoc` 3.21.12 和开发库。挂载后用作 RISC-V sysroot | `eswin-sdk-202606-ubuntu/eic7700-hifive-premier-p550/output/*.img` |

所有模式都需要前两套工具链。`sources-202606` 使用前四个包和新版源码包。旧版只需两套工具链，再按模式取下表中的镜像包或源码包。

## 旧版、制镜和桌面修复

| 文件 | 使用场景 | 准备后的位置 |
| --- | --- | --- |
| `p550-20250730.tar.zst`<br>3.60 GiB | `legacy`，P550 的 RockOS / Debian 根分区和启动分区 | `eswin-sdk-20250730/P550/output/` 下的 `root-P550-*.ext4` 和 `boot-P550-*.ext4` |
| `eswin-sdk-202606-ubuntu-sources.tar.zst`<br>237.6 MiB | `sources-202606`，SDK 版本 `EIC7X-26.06` | `eswin-sdk-202606-ubuntu/source/` |
| `eswin-sdk-20250730-sources.tar.zst`<br>232.0 MiB | `sources-202507`，SDK 版本 `EIC7X-2025.07` | `eswin-sdk-20250730/source/` |
| `supertuxkart_1.4+dfsg-4+b1rockos3_riscv64.deb`<br>4.4 MiB | 旧版 RockOS 桌面的 RISC-V 游戏程序 | 保留在 `packages/` |
| `supertuxkart-data_1.4+dfsg-4+b1rockos3_all.deb`<br>598.7 MiB | 同版本的游戏资源，用本地包修复桌面安装问题 | 保留在 `packages/` |

两版源码包都包含 `linux-eswin/`、`uboot-eswin/` 和 `opensbi-eswin/`。两个 deb 由旧版桌面制镜脚本和 [桌面修复脚本](../scripts/repair_desktop_rootfs.sh) 直接读取，四种模式的 `--list` 均不包含它们。镜像用于交叉编译，勿直接刷板。

## 校验和更新

- 准备时遇到缺包或 SHA-256 不符，按清单重新获取对应文件。集齐 10 个包后可在项目根目录执行 `(cd packages && sha256sum -c SHA256SUMS)` 做全量校验。
- 更新时保留上游 `.tar.xz` 和 `.deb` 的原始格式。`.tar.zst` 从工程根目录按上表的相对路径打包，保留符号链接和执行权限。SDK 源码排除 `.git`，镜像先卸载，再选取[清单中的具体文件](../README.md#大文件清单)打包。更换 sysroot 参考 [运行手册附录 A](../run.md#附录-a更换-rk3588-厂商镜像时)。

以更新 RISC-V 算法库为例，先确认目标目录只含 `opencv/`、`openssl/` 和 `yaml-cpp/`。在工程根目录执行，候选包写入临时目录。

```bash
stage=$(mktemp -d)
name=riscv-ubuntu24.04.tar.zst
base=proj/media-agent/third_party/algorithm/3rdparty/riscv/ubuntu24.04
tar --zstd -cf "$stage/$name" "$base"
(cd "$stage" && sha256sum "$name")
printf '候选包路径 %s\n' "$stage/$name"
```

在测试检出目录的 `packages/` 放入候选包和其他必需包，用新摘要替换校验清单中对应的一行。按 [运行手册](../run.md) 在该新目录复测，避免脚本复用旧目录和工作镜像。若包名或内部路径变化，同步更新 [准备脚本](../scripts/prepare.sh) 和[根目录清单](../README.md#大文件清单)。验证通过后将大包放回 92 包源，Git 提交校验值、文档和相关脚本。
