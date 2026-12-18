# RK3588 交叉编译脚本

## 验证环境

先按 [运行手册](../../run.md) 取得 4 个默认包，在宿主机仓库根目录执行。

```bash
./scripts/prepare.sh
./docker/docker.sh start './scripts/verify_cross_compile.sh /workspace P550'
./docker/docker.sh stop
```

- [setup-toolchain.sh](setup-toolchain.sh) 检查 GCC 10.3.1，在 `rk3588-sdk/compat-bin/` 下建立从 `aarch64-linux-gnu-*` 到 `aarch64-none-linux-gnu-*` 的命令链接。容器启动时自动执行。
- [board-protoc.sh](board-protoc.sh) 在 x86_64 容器中使用 QEMU 运行 sysroot 内的 AArch64 版 `protoc`。默认版本为 3.12.4。
- [verify_cross_compile.sh](../../scripts/verify_cross_compile.sh) 生成 `logs/rk3588-hello`，核对 AArch64 架构并运行。环境验证无需 `proj/` 或 `algorithm-thirdparty/`。

## 可选的业务入口

下面两个脚本仅适用于自行准备好 `proj/media-agent/`、子模块和匹配版本依赖的开发者。业务工程需自行支持 `RK3588_SDK_ROOT`、Ubuntu 22.04 sysroot 和 AArch64 构建。算法库的历史路径及软链接用途见[包清单](../../packages/README.md#算法依赖和软链接)。环境准备不会修改业务构建脚本，也不指定其构建类型。

| 脚本 | 调用的项目入口 | 日志 |
| --- | --- | --- |
| [run-media-agent-build.sh](run-media-agent-build.sh) | `scripts/build.sh --target aarch64 --jobs 8 --install` | `rk3588-sdk/artifacts/media-agent-build-aarch64.log` |
| [run-media-agent-package.sh](run-media-agent-package.sh) | `scripts/package_deb.sh --target aarch64 --jobs 8` | `rk3588-sdk/artifacts/media-agent-package-aarch64.log` |

仅在业务前提齐全时从宿主机仓库根目录使用。最后的数字为并发数，内存紧张时可以调低。打包脚本可能重建业务仓库的临时 `debian/` 和输出目录，请先保存相关工作。此处只生成安装包，不执行板端安装。

```bash
./docker/docker.sh start './rk3588-sdk/scripts/run-media-agent-build.sh 8'
./docker/docker.sh init './rk3588-sdk/scripts/run-media-agent-package.sh 8'
./docker/docker.sh stop
```
