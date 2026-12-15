# cross-proj 更新日志

本文件统一记录 `cross-proj` 及 `proj` 下各工程的功能变更、问题修复、构建验证和板端验证状态。

- 日期按从新到旧排列，每个日期只使用一个二级标题。
- 同一日期的不同事项使用编号三级标题；事项内部统一使用四级标题描述根因、修改和验证。
- 同一问题存在多轮定位时按阶段连续记录，并明确后续方案是否取代前一方案；不再创建重复日期标题。
- 每项记录应覆盖所有受影响工程、最终采用方案、构建环境、部署位置及验证结论，避免只在子工程保留零散说明。

## 2026-12-10

### 1. 复核模型 key 更新后的双路处理流程

#### 当前任务和实例

- 11:06 核对 127、79 的正式进程，两板仍映射 12 月 9 日发布的新版推理库。A 路在 127、79 上分别为 `spu5aw2`、`sp49qv8`，事件为区域入侵、人群聚集、安全帽、人员跌倒。B 路分别为 `sp4ip6q`、`sp4xs7f`，事件为烟火、安全帽、人员跌倒、区域入侵、人员离开，入侵与离开各有一个 ROI。两板均为双路 2560×1440 HEVC，`inference_frame_interval=0`。
- 两板均使用 `model: + SHA256(JSON([model_type, model_name]))` 生成结果标识。板端 PKG 与 91 的发布包校验一致。入侵、聚集、离开的 `model_type` 均为 `yolov8_det`，在各自平台内三包具有相同模型名、权重摘要和执行签名。127 的 COCO 模型 key 前缀为 `model:15827988a469`，79 为 `model:c82fd1a87d3e`，对应的模型名分别为 `coco_detect_cls80_yolov8s_640_eic7700.model`、`coco_detect_cls80_yolov8s_512_rk3588_int8.rknn`。127 的离开已使用 640×640 的 `1_7` 包。79 同组模型的运行时输入也是 640×640。 [公共模型标识](../proj/media-agent/third_party/algorithm/common/inference/model_identity.h#L33)
- 执行签名由平台、去除业务字段后的模型运行配置和实际资产摘要计算，排除 `event_name`、`event_type`、`target_labels` 等。事件模块继续按各自的事件配置判断，RK3588 按绑定保留 `class_names_output`。权重、输入布局或实际量化资产发生变化会更新执行签名。每路按执行签名归并，所以两板 A 路 4 个事件提交 3 份模型作业，B 路 5 个事件提交 4 份。两路共有 COCO、安全帽、姿态三个模型，各自处理各路视频帧。 [EIC7700 归并](../proj/media-agent/third_party/algorithm/eic7700Infer/src/edgeInfer.cpp#L90) · [RK3588 归并](../proj/media-agent/third_party/algorithm/rk3588Infer/src/edgeInfer.cpp#L89)
- 127 每个执行签名的实例池上限为 3，满后按较少持有者和轮转选已有实例。79 每个执行签名与核编号的组合最多 1 个实例，首个唯一模型按 `hash(executor_key) % 3` 选起始核，后续按顺序轮转。三个共有模型在 127 分别取得两份实例，在 79 分别绑定到不同核。本次核对每板的七个工作线程均存活。检测器热更新期间新旧实例可能同时持有，旧绑定在引用释放后撤销。 [EIC7700 模型池](../proj/media-agent/third_party/algorithm/eic7700Infer/model/model_service.cpp#L14) · [RK3588 模型池](../proj/media-agent/third_party/algorithm/rk3588Infer/model/model_service.cpp#L13)

| 模型与输入 | 127 A（TID） | 127 B（TID） | 79 A（NPU 核 / TID） | 79 B（NPU 核 / TID） |
|---|---:|---:|---|---|
| COCO 640×640 | 1749870 | 1749856 | Core0 / 1739449 | Core2 / 1739445 |
| 安全帽 640×640 | 1749926 | 1749802 | Core1 / 1739450 | Core0 / 1739443 |
| 跌倒姿态 640×640 | 1749927 | 1749803 | Core2 / 1739451 | Core1 / 1739444 |
| 烟火 512×512 | — | 1749781 | — | Core2 / 1739442 |

```mermaid
%%{init: {"flowchart":{"nodeSpacing":24,"rankSpacing":30,"wrappingWidth":230}}}%%
flowchart TD
    cfg["平台下发 MSG_CONFIG"] --> inbox["IPC 按 stream_id 入队"]
    inbox -.-> ack["ACK 确认接收"]
    inbox --> change{"配置线程比较变更"}
    change -->|"新增"| create["建立流上下文和检测器"]
    change -->|"停用或需重建"| close["移出调度，停止流<br/>释放旧模型绑定"]
    close -->|"需要重建"| create
    change -->|"事件配置变化"| update["原流准备新检测器"]
    create --> packs["逐事件读取 PKG<br/>保留事件绑定"]
    update --> packs
    packs --> id["计算模型 key 和执行签名"]
    id --> local["同路按执行签名归并<br/>A 3 组，B 4 组"]
    local --> eic["127 按执行签名取池<br/>每个签名最多 3 个实例"]
    local --> rk["79 按执行签名和核取池<br/>每个签名每个核 1 个实例"]
    eic --> ready["每板 7 个实际实例<br/>各路启用各自的检测器"]
    rk --> ready
```

#### 媒体代理公共流程

- 每路独立拉流、解码、跟踪、事件判断和推流。进程设 3 个共享推理线程，同一路只允许 1 帧在途，本次两路最多同时处理 2 帧。自适应选帧从每路最新候选帧轮询。新帧可替换尚未选中的旧候选帧，已被选中帧的 DMA 引用留到任务完成。 [轮询调度](../proj/media-agent/src/pipeline/InferScheduler.cpp#L149) · [帧槽及发布结果缓存](../proj/media-agent/src/pipeline/StreamBuffer.cpp#L36)
- 类型化推理结果保留通过过滤的来源路径。媒体代理将本路有效目标和姿态点交给跟踪及事件处理。事件模块按平台绑定的事件配置读取标签、置信度、ROI 等规则，分别判断各事件。发布线程在出队后保留 10 个视频包，按 `frame_id` 注入已有的目标和 OSD，超出原包发布时序的结果丢弃。 [目标格式化](../proj/media-agent/src/detector/FmtInferPostStep.cpp#L55) · [事件请求](../proj/media-agent/src/detector/EventPostStep.cpp#L249) · [发布](../proj/media-agent/src/pipeline/Pipeline.cpp#L704)

```mermaid
%%{init: {"flowchart":{"nodeSpacing":24,"rankSpacing":30,"wrappingWidth":230}}}%%
flowchart TD
    src["各路拉 RTSP<br/>解复用音视频"] --> packets["缓存本路原始音视频包"]
    src -->|"视频包"| decode["127 VDEC 或 79 MPP<br/>输出 NV12 DMA-BUF"]
    decode --> latest["本路保留最新可推理帧"]
    latest --> sched["3 个共享线程轮询<br/>每路最多 1 帧在途"]
    sched --> enabled{"有有效事件？"}
    enabled -->|"有"| infer["本路提交 3 或 4 个模型作业"]
    enabled -->|"无"| skip["跳过推理，释放在途标记"]
    infer --> format["同帧结果汇合并格式化"]
    format --> track["本路 ByteTrack"]
    track --> event["按事件规则及 ROI 判断"]
    event -->|"告警"| alarm["抓拍、录像、IPC 上报"]
    event --> cache["按 frame_id 缓存<br/>释放在途标记"]
    packets --> pub["出队后保留 10 个视频包<br/>按 frame_id 注入 SEI<br/>目标框、ROI、耗时 OSD"]
    cache --> pub
    pub --> serve["RTMP 写媒体服务<br/>平台读回推 RTSP"]
```

#### EIC7700 帧内处理

- 每个执行器各持有 1 个 worker、1 个模型加载实例、1 个 SDK context 和 1 个 SDK stream，等待队列容量为 1。按完整 VPS 输入签名，每个 A 帧生成一份 640×640 DMA，每个 B 帧生成一份 640×640 DMA 加一份烟火用的 512×512 DMA。同一份输入在 SDK 执行段持映射互斥锁，A 当前帧最多占 1 个名额，B 当前帧最多占 2 个名额。两路共同受 Device 0 的 3 个 SDK 在途名额限制。 [同帧前处理复用](../proj/media-agent/third_party/algorithm/eic7700Infer/src/edgeInfer.cpp#L202) · [DMA 映射锁](../proj/media-agent/third_party/algorithm/eic7700Infer/infer/src/common/model_inference.cpp#L123) · [SDK 提交与报告](../proj/media-agent/third_party/algorithm/eic7700Infer/infer/src/common/eic7700_infer.cpp#L433)
- 11:10 读取 `/proc/esnpu/info` 共 120 次，`npu0` 执行中作业数为 0–1，等待队列为 0–2。11:05 的 12 个五秒统计中，两路合计推理为 22.6 FPS（中位数），收流、解码、推流中位数均约 50 FPS。

```mermaid
%%{init: {"flowchart":{"nodeSpacing":24,"rankSpacing":30,"wrappingWidth":230}}}%%
flowchart TD
    a["A 路当前帧"] --> a640["VPS 640×640<br/>一份 DMA 输入"]
    b["B 路当前帧"] --> b640["VPS 640×640<br/>一份 DMA 输入"]
    b --> b512["VPS 512×512<br/>一份 DMA 输入"]
    a640 --> a3["3 个作业<br/>COCO 供入侵与聚集<br/>安全帽、跌倒"]
    b640 --> b3["3 个作业<br/>COCO 供入侵与离开<br/>安全帽、跌倒"]
    b512 --> b1["烟火作业"]
    a3 --> worker["每实例 1 个 worker<br/>等待队列容量 1<br/>同一份 DMA 在 SDK 执行段互斥"]
    b3 --> worker
    b1 --> worker
    worker --> gate["Device 0 最多 3 个请求在途<br/>设备 API 加锁，异步提交"]
    gate --> npu["npu0 驱动队列<br/>硬件逐个执行"]
    npu --> result["取报告，释放名额<br/>张量后处理及来源过滤"]
    result --> join_a["A 收齐 3 个作业结果"]
    result --> join_b["B 收齐 4 个作业结果"]
```

#### RK3588 帧内处理

- 每个执行器各持有 1 个 worker 和 1 个 RKNN context，等待队列容量为 8。同帧先向各执行器提交，worker 分别做 RGA 前处理并调用同步 `rknn_run`，从绑定的核取回输出并解析。共享执行使用所需的最低候选阈值，返回前再按各绑定的类别白名单和阈值过滤。A 和 B 各收齐自己的结果。 [提交与汇合](../proj/media-agent/third_party/algorithm/rk3588Infer/src/edgeInfer.cpp#L149) · [来源过滤](../proj/media-agent/third_party/algorithm/rk3588Infer/platform/rk3588/rk3588_backend.cpp#L139)
- 11:10 读取 `/sys/kernel/debug/rknpu/load` 共 120 次，Core0、Core1、Core2 负载中位数分别为 56%、64%、82%。11:05 的 12 个五秒统计中，两路合计推理为 19.0 FPS（中位数），收流、解码、推流中位数均约 50 FPS。

```mermaid
%%{init: {"flowchart":{"nodeSpacing":24,"rankSpacing":30,"wrappingWidth":230}}}%%
flowchart TD
    a["A 路当前帧<br/>3 个作业"] --> jobs["各作业进入各自的执行器<br/>各自做 RGA 前处理"]
    b["B 路当前帧<br/>4 个作业"] --> jobs
    jobs --> c0["Core0<br/>A COCO、B 安全帽"]
    jobs --> c1["Core1<br/>A 安全帽、B 跌倒"]
    jobs --> c2["Core2<br/>A 跌倒<br/>B 烟火、B COCO"]
    c0 --> out["绑定核上执行 rknn_run<br/>取输出并按绑定过滤"]
    c1 --> out
    c2 --> out
    out --> join_a["A 收齐 3 个作业结果"]
    out --> join_b["B 收齐 4 个作业结果"]
```

### 2. RK3588 单事件实时推理定位与前处理解耦

#### 双板复现

- 采用 91 的 `vision-pipeline/server` 模拟下发。两板使用 `test5` 烟火、`test6` 区域入侵、`test7` 安全帽，输入分别为 1920×1080 H.264 30、25、30 FPS。逐路启用，置信度统一设为 `0.45`，`inference_frame_interval=0`，保留推流和告警判断，关闭模拟任务的抓图与录像。统计稳态五秒窗口的中位数。两板的发布包按业务选择对应平台的 INT8 模型，实际输入分别为 512×512、640×640、640×640。两平台模型的训练来源和输出张量布局存在差异，跨板数字对应各自发布包的完整处理链路。RK3588 新旧版使用同一份 PKG。

| 任务 | 解码 FPS | EIC7700 推理 FPS | RK3588 原版 | RK3588 仅分核 | RK3588 分核＋前处理解耦 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 烟火 | 30 | 30.0 | 28.8 | — | 30.0 |
| 烟火＋入侵 | 55 | 55.0 | 52.5 | — | 54.2 |
| 烟火＋入侵＋安全帽 | 约 85 | 84.8 | 59.1 | 77.2 | 79.5 |

- 历史正式任务中的独立窗口显示，79 对 30 FPS 烟火流约完成 24–25 FPS 推理，混合三路约 53/85 FPS。模拟复现采用独立进程和相同模型包，素材接入路径、抓图与录像设置与正式运行有差异。同模型三路补测中，RK3588 由单执行器约 31 FPS 提升到三个独立执行器约 84.6 FPS，再加入前处理解耦后达到 85.0 FPS。上表的 RK3588 数据均在 14:43 重启后取得，用实际加载路径和日志确认所用构建。

#### 耗时与根因

- RK3588 单路烟火的 `RGA / rknn_run / 张量后处理` 中位数分别为 2.88、31.05、0.57 ms，逐帧三段之和为 34.49 ms，P95 为 37.74 ms。`rknn_run` 包含 RKNN 运行时的 CPU 开销和等待时间，其中线程 CPU 时间中位数为 7.25 ms。30 FPS 的帧间隔为 33.3 ms。双核和三核联合 mask、SRAM 开关在该包上没有观察到稳定提升。 [RKNN API](https://github.com/airockchip/rknn-toolkit2/blob/v2.3.0/rknpu2/runtime/Linux/librknn_api/include/rknn_api.h)
- 混合三路基线将区域入侵与安全帽均绑定 Core0，烟火绑定 Core2。稳态 `Core0/Core1/Core2` 利用率中位数为 `80%/0%/61%`，入侵和安全帽的 `rknn_run` 中位数均约 67 ms。等价模型的跨流绑定也会指向同一个执行器，三个烟火任务因此在一个工作线程上串行。分核后两种 640×640 模型仍有约 40 ms 的单帧处理开销。媒体代理每路保留一个最新候选帧，推理忙时该帧可能被后续解码帧替换。 [帧槽](../proj/media-agent/src/pipeline/StreamBuffer.cpp#L36) · [RK3588 执行](../proj/media-agent/third_party/algorithm/rk3588Infer/infer/src/yolov8_det/yolov8DetEngine.cpp)
- 127 对三种模型均选中了三个融合输出头的 DSP 后处理。EIC7700 将 NV12 DMA 交给 VPS 做缩放与补边，同帧相同输入签名可复用 VPS 结果，模型 worker 处理已准备的输入。SDK 采用有界异步提交，输出由 DSP 后处理。RK3588 已有 RGA 和 RKNN 原生输入输出 DMA，软件收益来自分开准备与执行，并降低共享执行器排队。 [EIC7700 前处理与提交](../proj/media-agent/third_party/algorithm/eic7700Infer/src/edgeInfer.cpp#L202) · [EIC7700 DSP 后处理](../proj/media-agent/third_party/algorithm/eic7700Infer/postProcess/yolov8_det/yolov8_postprocessor.cpp)

#### 软件修改和验证状态

- `algorithm` 的 RK3588 模型服务按核统计执行器持有数，优先选择持有数较少的核。相同执行签名在每核共用一个执行器。同帧模型去重和事件阈值仍由原绑定逻辑处理。79 的隔离版使用实际加载路径复核了混合三路的 `Core2/Core0/Core1` 分布，三个烟火任务也各取一个核。板端 API 检查覆盖同模型三核分配、满三个核后复用、阈值隔离、重建失败回退与最后一个持有者释放。 [分核策略](../proj/media-agent/third_party/algorithm/rk3588Infer/model/model_service.cpp)
- `media_agent` 的 MPP 解码回调在单执行器 YOLOv8 检测场景提交 RGA 前处理。两个预处理 DMA 槽随帧和模型执行器持有，模型 worker 绑定已准备的输入并执行同步 `rknn_run`。跟踪与事件处理沿用原来的单路顺序。槽满、DMA 不支持或模型更新后签名不匹配时，当前帧走同步前处理。OSD 的推理计时加回已完成的 RGA 阶段。 [解码交接](../proj/media-agent/src/pipeline/Pipeline.cpp) · [DMA 缓冲和模型执行](../proj/media-agent/third_party/algorithm/rk3588Infer/infer/src/yolov8_det/yolov8DetEngine.cpp)
- 使用正式烟火包内同一份 512×512 INT8 RKNN 和四个 1080p NV12 输入帧，分别循环 120 帧。隔离探针的串行平均帧间隔为 32.48 ms，RGA 双缓冲与同步 RKNN 重叠后为 29.45 ms（30.79→33.95 FPS）。实时流三路混合任务的五秒窗口为 78.2–80.6 FPS。诊断进程绑到 79 的 Cortex-A76 后，混合三路中位数为 81.0 FPS。79 的双缓冲检查覆盖两个槽的占用上限、释放复用、错误帧关联回退、60 次 RGA 与同步 RKNN 重叠和正常关闭。全部实时对照结束后，板端回到一个平台进程，三核负载归零。
- 92 的 SDK 202606 容器已分别完成 aarch64 与 riscv64 的 `media_agent`、`algorithm` 构建安装。79 的试验使用独立 socket、独立应用目录和原 PKG。127 的 SDK 在直接迁移可执行文件启动路径时可复现 DSP 描述生成错误，原二进制和新编译二进制均可触发。使用私有挂载命名空间按原绝对路径启动新编译产物后，单路为 30.0 FPS，混合三路为 85.0 FPS，DSP 错误计数为零。测试退出后复核了 127 的正式进程和文件 SHA-256。构建产物、检查工具、`rk3588-evidence.tar.gz` 和 `eic-evidence.tar.gz` 在 92 的 `outputs/rk3588-realtime-20261210-01a25e8f/`。
- 14:29:52，隔离进程的 RKNN 非阻塞提交触发 RKNPU 复位，内核在任务清理栈中记录 Oops。14:43 板卡重启。后续先做单模型双缓冲检查，再逐路增加，并逐轮核对内核日志。同步版复测期间无新增 RKNPU 超时、复位或 Oops。

#### 正式交叉编译安装

- 将 `media_agent` 和 `algorithm` 的 26 个源文件同步到 92 的 `/home/cdky/workspace/github/cross-proj`，逐文件 SHA-256 与本地及此前板端验证源码一致。使用 `cross-proj-cdky` 容器的 SDK 202606 完成两个工程的 aarch64 和 riscv64 编译安装。`media_agent` 沿用 `RelWithDebInfo`，`algorithm` 沿用 `Release` 并构建板端测试程序。
- 产物位于两个工程各自的 `build-aarch64/install/`、`build-riscv64/install/`。核验了主程序、推理库和测试程序共 10 个 ELF 文件的架构及 SHA-256。编译日志和 `installed.sha256` 保存在 `outputs/rk3588-realtime-20261210-01a25e8f/formal-sync-20261210/`。

### 3. 实测双板平台三任务推理差距

- 15:23 起独立读取两板 56 秒的应用统计和设备计数，随后采集推流中的耗时 SEI 及 H.264 VCL 指纹。三个事件的原始视频分别对应 91 的 `test5`、`test6`、`test7`，两板收到的 H.264 视频载荷一致。运行库的 SHA-256 和主程序的 `.text`、`.rodata` 等 ELF 段与 92 对应安装产物一致。两板收流、解码、推流中位数均为 85.0 FPS，推理中位数分别为 RK3588 **66.8 FPS**（66.2–69.2）和 EIC7700 **84.1 FPS**（83.6–84.6）。推流 SEI 会沿用上一次推理耗时，以下耗时分位数按推流帧统计，吞吐采用应用计数或驱动提交次数。 [推流 SEI](../proj/media-agent/src/pipeline/Pipeline.cpp#L739)

| 事件 | 输入 FPS / 帧预算 | RK3588 推理 P50 / P95 | EIC7700 推理 P50 / P95 | RK3588 逐路推理估计 |
| --- | ---: | ---: | ---: | ---: |
| 烟火 | 30 / 33.3 ms | 34 / 38 ms | 20 / 34 ms | 26.1 FPS |
| 区域入侵 | 25 / 40.0 ms | 48 / 52 ms | 26 / 37 ms | 18.5 FPS |
| 安全帽 | 30 / 33.3 ms | 44 / 48 ms | 26 / 36 ms | 22.3 FPS |

- 79 的安全帽、入侵、烟火分别绑定 Core0、Core1、Core2。NPU 保持 950 MHz，三核利用率中位数分别为 67.0%、57.5%、54.0%。15:30 对三个模型线程采集 22.09 秒静态 ioctl tracepoint。烟火、区域入侵、安全帽每帧分别有 55、56、55 次同步 NPU 提交。首个提交到末次返回的 `P50 / P95` 分别为 `29.27 / 34.78`、`39.90 / 45.67`、`38.66 / 44.05` ms，区间包含驱动执行、等待及提交间隙。提交次数换算的总吞吐为 66.80 FPS，与应用计数相符。两路 640×640 在进入 CPU 后处理前已用完或超过各自的帧预算；每路一个在途推理和一个最新候选帧的调度会在过载时跳过已解码帧。 [RKNN 同步执行](../proj/media-agent/third_party/algorithm/rk3588Infer/infer/src/yolov8_det/yolov8DetEngine.cpp#L510) · [帧调度](../proj/media-agent/src/pipeline/InferScheduler.cpp#L149) · [驱动提交](https://github.com/rockchip-linux/kernel/blob/develop-5.10/drivers/rknpu/rknpu_job.c)
- 静态事件中模型线程发出同步 RGA blit 的帧占比分别约为烟火 15%、入侵 35%、安全帽 34%，每次系统调用中位数约 1.7–1.9 ms。当前解码回调先尝试取得空闲预处理槽，再替换最新候选帧。运行帧和待选帧可能同时持有两个槽，导致新帧回退到模型线程执行 RGA。各回退分支的占比还需独立计数。入侵的 COCO 80 类后处理在 RK3588 的 CPU 上执行分数筛选、DFL 和 NMS。解码耗时 P50 为 79 的 3 ms、127 的 2 ms，事件处理 P95 均约 1 ms。 [RGA 槽与回退](../proj/media-agent/third_party/algorithm/rk3588Infer/infer/src/yolov8_det/yolov8DetEngine.cpp#L65) · [RK3588 后处理](../proj/media-agent/third_party/algorithm/rk3588Infer/postProcess/yolov8_det/postprocess.cc#L357)
- 127 三路通过 VPS 准备 DMA 输入，NPU SDK 有界异步提交，融合的三路输出头由 DSP 执行 `DetectionOut`。同一采样窗的驱动以约 84.0 次/秒完成 NPU 作业，忙时占比约 89.5%，每次约 10.7 ms 忙时。两平台的 NPU 模型均为 INT8，输入分别为 512×512、640×640、640×640。烟火和安全帽的发布权重不同。三种检测器的包内置信度依次为 0.55、0.25、0.55，127 下发的烟火 `0.45` 用于 DSP 后的结果筛选。吞吐数据对应各平台的在用模型与运行链路。 [EIC7700 提交](../proj/media-agent/third_party/algorithm/eic7700Infer/infer/src/common/eic7700_infer.cpp#L485) · [DSP 后处理](../proj/media-agent/third_party/algorithm/eic7700Infer/postProcess/yolov8_det/yolov8_postprocessor.cpp#L836) · [EIC7700 结果筛选](../proj/media-agent/third_party/algorithm/eic7700Infer/src/edgeInfer.cpp#L258)
- 本轮保留正式进程与任务，核查结束时两板三个任务均在运行，79 内核日志无新增 RKNPU 复位、超时或 Oops。原始数据和校验清单在 92 的 `outputs/rk3588-realtime-20261210-01a25e8f/platform-live-20261210/`。

### 4. 优化 RK3588 RGA 前处理与量化后处理

#### 分阶段定位与方案筛选

- 固定 79 上的 RKNN Runtime 2.3.0、RKNPU 0.9.8、三个 INT8 发布包、512×512/640×640/640×640 模型输入、30/25/30 FPS 视频和包内置信度。结合前次驱动提交采样，将性能评估拆到 RGA 前处理、同步 RKNN、DFL/NMS 和媒体流水线。保留原生 INT8 输出和 DMA 绑定，先对准固定输入下的裸模型时间，再对照模型输出、候选框和实时流统计。 [RKNN C API](https://github.com/airockchip/rknn-toolkit2/blob/v2.3.2/rknpu2/runtime/Linux/librknn_api/include/rknn_api.h) · [Rockchip YOLOv8 模型示例](https://github.com/airockchip/rknn_model_zoo/tree/main/examples/yolov8)
- 每个原模型在单核隔离条件下分别执行 18 次同步推理。Runtime 2.3.0→2.3.2 的烟火、入侵、安全帽 P50 分别为 33.84→33.70、45.13→45.38、43.56→43.36 ms，固定输入的有效 INT8 输出摘要逐个一致。版本差对这一组模型的收益未达可辨别的量级，正式交付保留已验证的 2.3.0。对照原生 INT8 直通时，固定帧输出也一致，计入 CPU 转换后吞吐收益未能稳定复现，继续沿用现有 RGB 绑定方式。
- 安全帽单帧 `RKNN_QUERY_PERF_DETAIL` 报告的算子累计耗时为 43.30 ms，其中融合卷积与 SiLU 为 32.29 ms，占 74.6%，Concat 和 Split 合计约 6.59 ms。算子级采集本身影响耗时，吞吐对比使用普通同步模式。单模型安全帽约 43.6 ms 的普通 `rknn_run` 中位数已超过 33.3 ms 的预算。后续缩小主差距需要对照同权重、同尺寸 INT8 编译图，重点测卷积与内存流量，结合原场景精度与驱动提交数验收。 [RKNN 逐层性能说明](https://github.com/airockchip/rknn-toolkit2/blob/v2.3.2/rknpu2/runtime/Linux/librknn_api/include/rknn_api.h)

#### 代码修改与像素等价验证

- YOLOv8 检测前处理为正在执行、待选和解码新帧各预留一个 DMA 槽。复用每个槽的 RGA 目标导入句柄，在释放 RKNN DMA 内存前归还句柄。对全宽的 packed RGB 缩放区域，仅写上、下补边，RGA 覆盖有效区域。其他路径沿用完整补边和原同步回退。 [DMA 槽](../proj/media-agent/third_party/algorithm/rk3588Infer/infer/include/yolov8_det/prepared_input.h#L25) · [RGA 调用](../proj/media-agent/third_party/algorithm/rk3588Infer/preProcess/image_utils.c#L738) · [Rockchip RGA 开发指南](https://github.com/airockchip/librga/blob/main/docs/Rockchip_Developer_Guide_RGA_EN.md)
- NC1HWC2 量化输出的三个尺度各自缓存 256 个 DFL 指数值，沿用原量化参数、阈值、求和顺序和 NMS。79 上对 6/9 路输出、张量带 stride、不同候选密度共 1920 次检查，候选框、类别和置信度逐项一致。每头提交 90 个合成候选时，三个计划内输入的 CPU 后处理 P50 约下降 24%–29%。空场景的收益接近零。 [原生输出 DFL](../proj/media-agent/third_party/algorithm/rk3588Infer/postProcess/yolov8_det/postprocess.cc#L446)
- 在各自固定的两个 RGA3 核上，以原 1080p NV12 样本对照 512×512 和 640×640，共 192 次的有效 RGB 与补边逐字节一致。Core0 的 P50 分别从 3.90 降至 2.97 ms、从 4.25 降至 3.17 ms。自动调度时观察到的像素差可在旧代码的 RGA3 对 RGA2 对照中复现，固定核验证用于控制硬件舍入变量。正式代码沿用设备原来的 RGA 调度。

#### 三路对照与交叉编译

- 在 79 使用相同主程序、发布包和三路原始 RTSP 素材，保持事件及抓图录像开启，交替选择两版推理库并验证进程映射。以三路正常、收流/解码/推流均约 85 FPS 的 5 秒窗统计，旧版中位数 **77.6 FPS**（77.2–77.8，5 窗），新版 **78.0 FPS**（77.4–79.2，6 窗）。整链路提升约 0.5%，测量范围重叠。该结果对应模拟下发，三路尚未达到 85 FPS 推理。
- 本轮在 92 的 `cross-proj-cdky` 容器使用 SDK 202606，完成 aarch64 的 `algorithm`（Release、构建测试程序）和 `media_agent`（RelWithDebInfo）编译安装。源码归档、构建日志、安装产物校验清单和板端采样保存在 `outputs/rk3588-software-opt-20261210/`。79 已恢复原正式进程与三个任务，测试期间内核无新增 RKNPU 超时、复位或 Oops。

### 5. RK3588 安全帽与区域入侵 640 模型编译对照

#### 原图、校准和候选

- 使用 79 的安全帽 `hardhat_detection_rk3588_1_6` 和区域入侵 `area_intrusion_rk3588_1_5` 作为基线。区域入侵包内模型名含 `512`，模型和板端张量均为 640×640。安全帽使用与发布包对应的 ONNX（SHA-256 前缀 `ddedbda4`）、原 200 张校准图和 Toolkit2 2.3.2。入侵的历史归档 RKNN 与发布包逐字节一致。以输出名称和顺序一致的 Rockchip Model Zoo YOLOv8s 640 九输出图、官方 20 张 COCO 校准素材和 Toolkit2 2.3.0 重编译，对齐 63 个原 COCO 卷积。两模型锁定原权重、640×640、W8A8、逐通道量化、原包内阈值和 NMS 参数。 [Rockchip YOLOv8 转换](https://github.com/airockchip/rknn_model_zoo/blob/main/examples/yolov8/python/convert.py) · [COCO 校准素材清单](https://github.com/airockchip/rknn_model_zoo/blob/main/datasets/COCO/coco_subset_20.txt)
- 实验改图在每个 C2f 的 Concat 开头用完整输入替换顺序相邻的 Split 输出，剩余单路消费者用固定通道 Slice。两图分别合并 8 处，保留原初始化张量。各四张固定帧的浮点输出分别有 24 和 36 个张量逐值一致。板端逐层报告仍显示每模型 13 个 Concat 和 8 个 Split，静态追踪仍为安全帽 55、入侵 56 次驱动提交每帧。每帧读写统计均仅增加约 0.06 KB。INT8 对照中，改图的安全帽 54 帧有 10 帧业务检测完全一致，入侵 120 帧有 54 帧完全一致，两组各少 1 个真阳性。改图保留为实验，正式转换继续使用原图。 [试验变换](../proj/media-agent/third_party/vision-pipeline/platforms/rk3588/quantize/optimize_yolov8_graph.py) · [ONNX Split](https://onnx.ai/onnx/operators/onnx__Split.html)
- 单独验证权重压缩和单核编译。安全帽单核版缩小约 237 KB，54 张留出样本的有效 INT8 输出和业务检测逐项一致。入侵压缩版的包大小与原包近似，120 张样本的 235 个人员及车辆检测框全部匹配，框坐标一致，置信度平均绝对差约 `6.6e-8`，TP/FP/FN 保持 186/49/82。入侵重编译版在 96/120 张样本的有效 INT8 张量与发布版一致，24 张存在输出摘要差异。六个分数相关头的量化 scale 最多相差约 `3.0e-9`，压缩版和单核版均与重编译版一致。 [RKNN SDK 变更记录](https://github.com/airockchip/rknn-toolkit2/blob/master/CHANGELOG.md)

#### 79 单模型及混合三路对照

- 在 79 用 Runtime 2.3.0、RKNPU 0.9.8 和同步 `rknn_run`，短时独占 NPU。性能计时固定 CPU6，安全帽固定 NPU Core0，入侵固定 Core1，按原版、候选、候选、原版交错，各条件 52 次有效采样。逐层性能在独立的性能采集模式测量，提交数使用每线程静态 ioctl 事件计数。 [RKNN C API](https://github.com/airockchip/rknn-toolkit2/blob/v2.3.2/rknpu2/runtime/Linux/librknn_api/include/rknn_api.h)

| 79 模型与候选 | 普通 `rknn_run` P50 / P95（ms） | 卷积组（ms） | Concat（ms） | Split（ms） | 每帧 NPU 提交 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 安全帽，原版 → 单核编译 | 40.36 / 42.14 → 39.87 / 41.56 | 32.18 → 31.38 | 3.94 → 3.77 | 1.97 → 1.98 | 55 → 55 |
| 区域入侵，原版 → 权重压缩 | 41.73 / 43.72 → 40.55 / 43.54 | 34.92 → 33.57 | 4.32 → 4.01 | 1.94 → 2.11 | 56 → 56 |

- 隔离模拟下发沿用 91 的 `test5`、`test6`、`test7`，输入分别 30、25、30 FPS。两个 640 候选只替换包内 RKNN 文件，运行 `model.json` 逐字节一致，烟火包与主程序一致，三模型在两组测试中的分核一致。以三路成功且收流、解码、推流均在 84–86 FPS 的五秒窗统计，原版 9 窗 **77.6 FPS**（76.2–79.0），候选 4 窗 **77.8 FPS**（77.2–77.8）。三路收益处于采样波动范围内。
- 79 已恢复原正式进程及三个任务，测试期间无新增 RKNPU 超时、复位、IOMMU 故障或 Oops。候选包与全部逐层、提交计数、检测和混合三路原始记录归档至 92 的 `outputs/rk3588-compile-graph-20261210/`，正式包保持现网版本。

### 6. 复核 RK3588 Model Zoo YOLOv8s 单核基准

#### 计时口径与差异定位

- Model Zoo v2.5.0 的 640×640 INT8 YOLOv8s 单核为 38.6 FPS，折算 `rknn_run` 平均 **25.91 ms**。v2.3.0 和 v2.3.2 的表格为 38.0 FPS。官方 RK3588 定频脚本关闭 CPU 的深度空闲状态，将 A76、NPU、DDR 目标分别设为 2.256 GHz、1 GHz、2.112 GHz。79 的固件最高档为 A76 2.016 GHz、A55 1.704 GHz、NPU 950 MHz，`scmi_clk_ddr` 读数为 2.112 GHz。 [官方基准](https://github.com/airockchip/rknn_model_zoo/blob/v2.5.0/README.md#model-performance-benchmarkfps) · [官方计时口径](https://github.com/airockchip/rknn_model_zoo/blob/main/FAQ.md#15-model-inference-performance-does-not-meet-reference-performance) · [定频脚本](https://github.com/airockchip/rknn_model_zoo/blob/main/scaling_frequency.sh)
- 在 79 用 RKNPU 0.9.8、Runtime 2.3.0、单 NPU 核和 CPU6，以同一份预处理后的 640×640 RGB 帧测试 91 存档的 Model Zoo 原图重编译产物和两个正式模型。每条件预热 6 次并测量 18 次，按 `rknn_run` 平均耗时计算 FPS。参考模型采用官方基准的 `rknn_inputs_set` 一次后连续执行口径。默认功耗策略下，正式入侵模型的普通输入 API 两轮平均为 40.69/39.94 ms，DMA 绑定连续执行为 38.19 ms。参考模型改用 2.3.2 Runtime 的短测平均为 42.61 ms。
- 79 的三个 NPU IRQ 实际均由 CPU0 处理。CPU0 和 CPU6 的 `cpu-sleep` 标称退出延迟为 220 µs。每帧入侵和安全帽分别有 56 和 55 次同步提交与对应中断。对照使用测试进程持有的 `/dev/cpu_dma_latency` 请求 1 µs 空闲退出上限，限制深度休眠。以 24 次运行的取样区间计，参考模型的 CPU0/CPU6 深度休眠进入次数由 1181/970 或 1350/1159 降至 21/6，三种模型的 NPU 中断次数每帧保持 56/56/55。 [Linux CPU 空闲管理](https://docs.kernel.org/admin-guide/pm/cpuidle.html#power-management-quality-of-service-for-cpus) · [RKNPU 同步等待](https://github.com/rockchip-linux/kernel/blob/develop-5.10/drivers/rknpu/rknpu_job.c#L166)

#### 79 单核结果

| 模型与 I/O | 默认策略平均耗时 | 限制 CPU 深度休眠 | CPU 最高档 | 同时限制休眠并使用 CPU 最高档 |
| --- | ---: | ---: | ---: | ---: |
| Model Zoo 原图，普通 API | 41.47 ms / 24.12 FPS | 30.85 ms / 32.42 FPS | 32.49 ms / 30.78 FPS | 28.08 ms / 35.61 FPS |
| 区域入侵正式模型，DMA 绑定 | 42.00 ms / 23.81 FPS | 30.39 ms / 32.91 FPS | — | 28.01 ms / 35.69 FPS |
| 安全帽正式模型，DMA 绑定 | 41.62 ms / 24.02 FPS | 29.16 ms / 34.30 FPS | — | 26.98 ms / 37.06 FPS |

- 同时约束空闲唤醒并使用 CPU 固件最高档，参考模型减少 13.39 ms，覆盖默认策略对官方基准耗时差的约 86%。NPU 950 MHz 条件下仍差 2.17 ms。79 的 CPU 和 NPU 最高档低于官方脚本目标，本次重编译使用 SDK 2.3.0。剩余差距尚未做逐项分离。现有卷积与 Concat/Split 报告对应原功耗策略下的路径，软件触发和完成等待需结合本节对照解读。
- 共完成 23 组单核测量。诊断结束后 CPU 调速恢复为 `interactive`，79 三个正式任务均继续运行，稳定窗口解码约 85 FPS、推理约 67–69 FPS。内核日志无新增 RKNPU 超时、复位、IOMMU 故障或 Oops。原始数据、采样程序与编译产物归档在 92 的 `outputs/rk3588-model-zoo-benchmark-20261210/`。

#### SoC 分档与定频复测

- 79 的 CPU 三个集群和 NPU 启动日志均为 `bin=2`。活动设备树中，官方脚本目标 NPU 1 GHz、A76 2.256 GHz、A55 1.8 GHz 的 OPP 首级掩码均为 `0xf9`，与分档位 `0x04` 无交集。Linux 的有效 OPP 表确认这三档均被过滤，定频接口可用上限为 NPU 950 MHz、A76 2.016 GHz、A55 1.704 GHz。 [Rockchip OPP 分档实现](https://github.com/rockchip-linux/kernel/blob/develop-5.10/drivers/soc/rockchip/rockchip_opp_select.c#L1447) · [官方定频脚本](https://github.com/airockchip/rknn_model_zoo/blob/main/scaling_frequency.sh#L179)
- 复用同一 Model Zoo RKNN 模型及固定的 640×640 输入，CPU6 和 NPU Core1 单核执行，测量期间限制 CPU 深度休眠。8 组共 144 次有效推理，NPU 工作期间 devfreq 与 SCMI 两路回读一致，DDR 读数 2.112 GHz，每次推理仍有 56 次 NPU 完成中断。保持 CPU 最高有效档时，NPU 700/800/950 MHz 的平均耗时分别为 **33.05/30.53/28.04 ms**。NPU 固定 950 MHz 时，CPU6 降至 1.608 GHz 增加约 0.10 ms，CPU0 降至 1.416 GHz 增加约 0.06 ms。
- 依据三档 NPU 实测对频率倒数拟合，外推 NPU 1 GHz、CPU 频率保持测试值时约为 **27.34 ms / 36.57 FPS**。该档位是估算值。测试后 CPU 调速恢复为 `interactive`，NPU 调速恢复为 `rknpu_ondemand`，所有最高频率限制回读与测试前一致，三路正式任务已恢复。内核日志无新增 RKNPU 超时、复位、IOMMU 故障或 Oops。原始记录归档至 92 的 `outputs/rk3588-frequency-20261210/`。

## 2026-12-09

### 1. 发布 EIC7700 原始 COCO 640×640 事件包

#### vision-pipeline

- 以包内 `.model` 摘要核对原始 COCO 模型的使用范围。区域入侵、区域徘徊、人群聚集、人员离开、人员奔跑、车辆违停和车辆逆行的 `1_4` 包共用同一份 512×512 模型，七个整包的 SHA-256 也一致。原包公开 `person(0)`、`car(2)`、`bus(5)`、`truck(7)`。
- 在 91 使用已有的 Ultralytics 官方 YOLOv8s COCO 权重缓存，核对其 SHA-256 为 `1f47a78bf100391c2a140b7ac73a1caae18c32779be7d310658112f7ac9aa78a`。权重与 640 导出配置归档到 `weights/train/coco/640/`。ONNX 显式导出为 `1×3×640×640`，三个原始检测头为 `1×144×80×80`、`1×144×40×40` 和 `1×144×20×20`。 [官方权重发布](https://github.com/ultralytics/assets/releases/expanded_assets/v8.3.0)
- 在 91 按转换文档使用 200 张 COCO train 图像校准、20 张图像做逐层误差分析。EsQuant 采用逐通道 `mse_eic` INT8，三个输出头保留 INT16，EsAAC 编译后校验输出顺序和量化表。新模型归档到 `weights/eic7700/coco/640/1_7/`，`.model` SHA-256 为 `b9f62324bf46478efabc01ae6b07556569660d4726917206ac95c2f2f5d1970a`。 [转换与发布流程](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md#6-eic7700-与-rk3588-转换)
- 正式发布目录为 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/weights/eic7700_platform/<事件>/`。七个 `1_7` 包沿用原四类及类别 ID，并以各自的事件定义生成发布清单。发布前后复核了 468 个既有文件的 SHA-256，覆盖旧 COCO 权重、编译产物和平台包。
- 模型目录提供全 80 类评估包 `coco_detect_eic7700_640_1_7.pkg` 和四类共享包 `coco_shared_eic7700_640_1_7.pkg`。同一路的多个事件使用同一个共享包路径时，EIC7700 可按整包摘要复用一次模型执行。

#### 板端验证

- 在 127 的 `/home/ubuntu/workspace/test/coco640-eic7700-20261209-d16e06` 使用 SDK 202606 推理工具测试。七个正式事件包与共享包逐包通过四张固定图像测试，检测结果完全一致。将七个绑定指向同一个共享包时，类型化 API 返回一次模型结果。板端七个版本包的 SHA-256 与正式发布清单一致。
- 在同一 200 张 COCO val 图像上，640×640 官方 PT 的 mAP50:95 为 46.71%，127 的量化模型为 46.32%，下降 0.39 个百分点。mAP50 为 63.73% 和 63.65%。发布清单和精度报告保存在 91 的 `runs/coco640-eic7700-20261209-d16e06/release-index.json` 和 `runs/coco640-eic7700-20261209-d16e06/quality/metrics.json`。

### 2. 合并 RK3588 同帧重复模型推理

#### algorithm

- RK3588 使用实际加载的 RKNN 载荷摘要及引擎配置识别可复用的执行器。包内模型文件改名、事件名、事件描述和事件目标标签均与执行器标识分离。前处理、类别表、NMS 等引擎配置参与匹配，复合 OCR 仍按其外部资产和来源路径识别。
- 同一帧的相同模型只提交一次。各绑定保留自己的输出类别和置信度阈值。类型化 API 按目标实际通过的筛选条件填充 `source_aliases`，兼容接口返回通过任一绑定的目标并集。多个绑定通过同一个目标时只输出一份观测。 [执行器标识](../proj/media-agent/third_party/algorithm/rk3588Infer/model/model_config.cpp) · [结果路由](../proj/media-agent/third_party/algorithm/rk3588Infer/platform/rk3588/rk3588_backend.cpp)
- 区域入侵与人群聚集的发布包 RKNN 载荷 SHA-256 同为 `224c46ac112416e51b24e9c4161baeebcdeb4a811a6618c174c355ca2a15c91d`。区域入侵输出 `person/car`，人群聚集还输出 `bus/truck`，两套筛选均作用于同一次执行的结果。

#### 构建与板端验证

- 在 92 的 SDK 202606 容器编译并安装 aarch64 `media_agent`、`algorithm` 及测试工具。79 的隔离测试目录为 `/home/firefly/workspace/rk3588-shared-model-20261209-ef8ada`，主程序、推理库和测试程序的 SHA-256 与 92 安装产物一致。
- 使用 12 张固定交通图像逐帧对照。图像宽度为 1918 像素，两版走同一 CPU 前处理路径。仅在测试进程内统计 `rknn_run` 调用。现有板端业务进程在测试窗口持续运行。

| 任务 | 每帧 RKNN 调用数 | 固定图像推理中位数 |
|---|---:|---:|
| 区域入侵与人群聚集 | 2 → 1 | 120.39 → 112.57 ms |
| 加入安全帽与人员跌倒 | 4 → 3 | 189.59 → 105.50 ms |

- 两组测试共 24 帧，新版每帧的目标均与旧版去重后的对象一致。类型化接口验证了两个事件的类别筛选和阈值隔离，且更名后的同权重配置仍只使用一个执行器。改动 IoU 的对照保持两次执行。模型工厂和跨实例共享执行器测试通过。
- 四事件另用 1280×720 H.264 视频验证 MPP 解码后的推理路径。12 帧实际调用 `rknn_run` 共 36 次，三个模型分别绑定三个 NPU 核。板端结果保存在 `checks/validation.json` 和 `checks/video/video-results.json`。

### 3. 定位 media_agent 无改动时重复链接

#### 触发条件

- `media_agent` 的 `scripts/build.sh` 每次先运行 CMake 配置。配置时使用当前时间重写 `build-<arch>/src/generated/build_info.h`，其中的 `BUILD_TIMESTAMP` 用于 `--version` 和启动日志。`main.cpp` 依赖该头文件，时间戳变化就会重新编译 `main.cpp.o` 并链接主程序。 [构建脚本](../proj/media-agent/scripts/build.sh#L236) · [时间戳生成](../proj/media-agent/cmake/MediaAgentBuildInfo.cmake#L13) · [版本输出](../proj/media-agent/src/main.cpp#L121)
- `algorithm` 的脚本也会重新配置，依赖图中没有这个生成头。两种架构的第二轮构建均直接复用已有产物。 [algorithm 构建脚本](../proj/media-agent/third_party/algorithm/scripts/build.sh#L147)

#### 增量构建验证

- 在 92 的 SDK 202606 容器内以 `cdky` 用户连续执行两次 `./scripts/build.sh --target <arch> --jobs 16 --install`，沿用已有的 `RelWithDebInfo` 构建目录。两种架构的 Git 提交号均为 `d070ffa67938`。第二轮的 `BUILD_TIMESTAMP` 变化，均只重新编译 `main.cpp.o` 并执行一次主程序链接。

| 架构 | `main.cpp` 开始编译至开始链接 | 链接至目标完成 | `media_agent` 第二轮总耗时 | `algorithm` 第二轮总耗时 |
|---|---:|---:|---:|---:|
| aarch64 | 7.63 s | 0.64 s | 8.55 s | 0.12 s |
| riscv64 | 7.25 s | 1.68 s | 9.15 s | 0.13 s |

- 在相同的已配置构建目录直接执行 `cmake --build` 和 `cmake --install`，两种架构均未触发编译或链接。切换执行用户后的首轮 riscv64 `algorithm` 构建重新链接了一次 `libcdky_eic7700_infer.so`，随后两轮均复用已有产物。原始计时在 92 的 `outputs/media-agent-relink-20261209-629878/cdky/builds.json`。

### 4. 排查单通道四事件下 RK3588 推理耗时波动

#### 板端复现与计时范围

- 79 和 127 均运行 `media_agent 2.20.0`，各处理一路 2560×1440、25 FPS 的 HEVC 视频。任务均为区域入侵、人群聚集、安全帽和人员跌倒，`inference_frame_interval=0`。北京时间 14:43:17–14:43:53，经 RTSP 读取两板输出视频的 SEI，各取得 901 个 `infer` OSD 值。发布帧会沿用最近一次推理结果，因此 OSD 样本可重复使用同一次推理的计时。推理帧率取同一窗口内七条 5 秒日志的中位数。

| 板端 | OSD 最小–最大 | P05 | P50 | P95 | 推理帧率 |
|---|---:|---:|---:|---:|---:|
| RK3588（79） | 47–91 ms | 53 ms | 66 ms | 85 ms | 14.8 FPS |
| EIC7700（127） | 57–66 ms | 58 ms | 59 ms | 61 ms | 16.6 FPS |

- 两板收流、解码、推流的帧率中位数均为 25 FPS。`infer` 从已解码帧进入推理后端开始，到同帧模型结果齐备结束，包含后端前处理、执行、取输出和张量解析。媒体代理随后执行跟踪和事件判断。 [计时位置](../proj/media-agent/src/detector/Detector.cpp#L84) · [OSD 取值](../proj/media-agent/src/pipeline/Pipeline.cpp#L733)

#### RK3588 耗时分解

- 79 的四个事件共用三个执行器。入侵和聚集共用 COCO，安全帽和跌倒各用独立执行器，三个 RKNN context 分别绑定 Core0、Core1、Core2。14:44 通过临时 uprobe 和调度事件得到 248 个完整帧，三个 `rknn_run` 调用同时在途的时长中位数为 34.4 ms，每一帧均由跌倒姿态模型最后返回。14:45 仅用函数探针复测 377 帧，全部仍由姿态模型最后返回，后端耗时中位数为 70.0 ms、P95 为 87.7 ms。 [模型提交与收集](../proj/media-agent/third_party/algorithm/rk3588Infer/src/edgeInfer.cpp#L182) · [Linux uprobe](https://kernel.org/doc/html/v6.14/trace/uprobetracer.html)

| 同一批 248 帧的计时项 | 最快 20% 的中位数 | 最慢 20% 的中位数 |
|---|---:|---:|
| 推理后端总耗时 | 57.8 ms | 86.9 ms |
| 姿态 RGA 前处理 | 6.0 ms | 8.3 ms |
| 姿态 `rknn_run` | 42.9 ms | 56.3 ms |
| 姿态 `rknn_outputs_get` | 6.6 ms | 17.9 ms |

- 姿态引擎为四路输出设置 `want_float=1`。248 次取输出中有 246 次全程在 Cortex-A55 上运行。A55 的 `interactive` 策略下，约 408、600、1008 MHz 对应的取输出中位数分别为 17.9、12.0、6.6 ms，线程实际运行时间分别为 17.9、12.0、6.6 ms。`rknn_run` 的快慢组差值也包含约 6.4 ms 的 CPU 运行时间、2.0 ms 的就绪等待和 4.6 ms 的阻塞等待。 [姿态取输出](../proj/media-agent/third_party/algorithm/rk3588Infer/infer/src/yolov8_pose/yolov8PoseEngine.cpp#L224) · [RKNN 浮点输出接口](https://github.com/airockchip/rknn-toolkit2/blob/v2.3.0/rknpu2/runtime/Linux/librknn_api/include/rknn_api.h#L388)
- 两轮共 67 次 NPU 频率读数均为 950 MHz，`trans_stat` 频率切换计数全程为 0，NPU 温度为 37.0–37.9 °C。248 个完整帧均各执行三次 RGA 前处理，CPU 前处理入口计数为 0。长帧主要来自姿态模型的 RKNN 调用和受 A55 调频影响的浮点取输出，RGA 前处理贡献较小。

#### 两个平台的耗时差异

- 127 实际加载四个 640×640 执行器。两个 `1_7` COCO 事件包内的 `.model` 摘要一致，EIC7700 按整包摘要区分执行器。四个模型的 VPS 输入签名相同，同帧共享一次 VPS 前处理生成的 DMA 缓冲。同期 `/proc/esnpu/stat` 在 35.37 秒完成 2349 个 NPU 任务，约每推理帧四次，折合每四次约 50.9 ms 的 NPU 忙时。 [EIC7700 执行器标识](../proj/media-agent/third_party/algorithm/eic7700Infer/model/model_key.cpp#L58) · [VPS 结果复用](../proj/media-agent/third_party/algorithm/eic7700Infer/src/edgeInfer.cpp#L202)
- RK3588 的三个模型并发执行，整帧仍由姿态分支的 RGA 前处理、RKNN 执行和浮点取输出决定。姿态模型取输出的中位数约 12 ms，慢时约 18 ms。EIC7700 的姿态后处理直接读取 SDK 提供的输出 DMA 缓冲。以上差值反映各板当前的视频流、模型包和推理实现。采样结束后清理了临时探针，两板沿用原进程继续处理平台任务。 [EIC7700 输出处理](../proj/media-agent/third_party/algorithm/eic7700Infer/infer/src/common/model_inference.cpp#L130)



### 6. 统一 EIC7700 与 RK3588 的模型 key

#### algorithm

- 两个后端共用 `ModelResult.model_key` 计算函数。将配置中的 `model_type`、`model_name` 按顺序序列化成 JSON 数组，计算 SHA-256 后加 `model:` 前缀。两个字段都相同就得到同一个模型 key。 [公共模型标识](../proj/media-agent/third_party/algorithm/common/inference/model_identity.h#L33)
- 执行器按平台、模型载荷摘要和运行配置识别。计算时去除打包写入的 `event_name`、`event_type`、`target_labels`、`target_label_count`、标签描述和 `class_names_output`，保留模型类别表、输入、输出布局及 NMS 等运行字段。EIC7700 还校验实际加载的量化表和输出顺序表。同名模型替换权重后保有原模型 key，新的载荷摘要使模型池建立对应的新执行器。 [EIC7700 执行器标识](../proj/media-agent/third_party/algorithm/eic7700Infer/model/model_key.cpp#L70) · [RK3588 执行器标识](../proj/media-agent/third_party/algorithm/rk3588Infer/model/model_config.cpp#L187)
- EIC7700 对同路同帧的等效包只提交一次模型作业。类型化结果按各来源的置信度阈值填充 `source_aliases`，多个事件接受同一目标时仅输出一份观测。RK3588 按执行器签名和核编号从进程池取实例，模型文件更名后仍可复用等效执行器，结果 key 对应 `source_path` 的配置。 [EIC7700 绑定](../proj/media-agent/third_party/algorithm/eic7700Infer/src/edgeInfer.cpp#L90) · [RK3588 结果来源](../proj/media-agent/third_party/algorithm/rk3588Infer/platform/rk3588/rk3588_backend.cpp#L139)

#### 构建和板端验证

- 在 92 的 SDK 202606 容器对 `algorithm` 执行 `--target riscv64` 和 `--target aarch64` 两套交叉编译及安装，均启用 `--build-tests`。验证构建位于 92 的 `outputs/model-key-20261209-8c3415/algorithm/build-<架构>/install`。
- 在 127 的 `/home/ubuntu/workspace/test/model-key-20261209-8c3415` 使用入侵、聚集、离开的三个正式 640×640 PKG 和固定测试图验证。三份整包得到同一模型 key，每帧记录一次 `ES_NPU_SubmitAsync`，五个目标按来源阈值正确返回。按两路当前的事件清单分别测试，每帧模型作业数为 A 路 3 个、B 路 4 个。另以同名模型检验权重字节变更和同一路径重新初始化，确认模型 key 保持一致且测试输入从 512 切换到 640。
- 在 79 的 `/home/firefly/workspace/model-key-20261209-8c3415` 完成同帧共享、跨实例复用、类别过滤和置信度回归。入侵与聚集的两个绑定共用一个执行器，改变聚集配置中的 RKNN 文件名后仍共用同一执行器。两块板均在隔离测试进程验证新库，线上任务由原进程处理。

#### 完整 media_agent 安装包与双路板端测试

- 将 22 个模型 key 相关文件同步到 92 上的正式 `proj/media-agent/third_party/algorithm` 工程并逐个校验 SHA-256。在 SDK 202606 容器中构建并安装 `riscv64` 和 `aarch64` 两版 `media_agent`。两个安装包、校验文件和构建日志位于 92 的 `/home/cdky/workspace/github/cross-proj/outputs/ma-model-key-20261209-e6c7f0`。
- 安装包解压到 127 的 `/home/ubuntu/workspace/test/ma-model-key-20261209-e6c7f0` 和 79 的 `/home/firefly/workspace/ma-model-key-20261209-e6c7f0`。两板的完整测试进程通过独立 IPC 接收 A、B 两路现有事件配置，推理间隔设为 20 帧，并关闭测试进程的告警和留档。两板上 A 路 4 个事件对应 3 个模型执行器，B 路 5 个事件对应 4 个，进程合计 7 个。127 的绑定日志同时确认聚集、离开与各自任务内的入侵共用模型 key，使用的聚集和离开包均为 640×640 的 `1_7` 版。
- 79 的两路测试回推均读到推理 OSD，分别为 101 和 100 个含耗时的包。127 的测试进程启动时一次 VDEC 组创建冲突，自动重连后双路均完成推理和推流，并正常退出。127 隔离回推的一路初次采样未读到推理 OSD，随后在正式进程的两路回推各读到至少 125 个含推理耗时的包。79 的正式回推也通过同样检查。
- 检查时，两板正式进程实际映射的推理库均与相应安装包中的推理库 SHA-256 一致，正式主程序与本次测试包主程序的 SHA-256 各不相同。正式双路近期连续 6 条五秒统计中，每板合计解码及推流约 50 FPS。推理合计为 127 的 22.4–22.8 FPS 和 79 的 18.6–19.0 FPS。逐板证据保存在 92 安装包目录中的 `board-127.json`、`board-79.json`。

## 2026-12-08

### 1. RK3588 单通道四事件推理性能排查

#### 板端实测

- 79 和 127 板端的 `media_agent` 均为 `2.20.0`，两块板的主程序和推理库 SHA-256 分别与 92 对应架构的安装产物一致。两板各运行一路 2560×1440 视频，平台均下发区域入侵、人群聚集、安全帽和人员跌倒，且 `inference_frame_interval=0`。两路视频来自同一 RTSP 主机的不同流路径。
- 北京时间 15:23–15:28，每板取 `log/media_agent.log` 中 60 条 5 秒统计。两板收流、解码和推流的中位数均为 25.0 FPS。RK3588 推理为 4.6 FPS（4.4–5.0），EIC7700 为 21.6 FPS（18.6–21.8），EIC7700 现场 OSD 显示约 45 ms。
- OSD 的 `infer` 取 `AlgoDetector` 对推理后端的调用耗时，含模型前处理、执行和张量后处理。解码以及上层跟踪、事件判断在计时区间之外。 [计时位置](../proj/media-agent/src/detector/Detector.cpp) · [OSD 取值位置](../proj/media-agent/src/pipeline/Pipeline.cpp)

#### RK3588 耗时分解

- 在运行中的 79 板进程上用临时 uprobe 采集 48 个完整推理帧。端到端中位数为 218.98 ms，P95 为 241.86 ms。每帧四次 `rknn_run` 按下表顺序执行，采样中调用之间均无重叠。每帧四次调用总耗时中位数为 170.57 ms，约占端到端的 78%。

| 事件 | 模型处理耗时中位数 | `rknn_run` 中位数 |
|---|---:|---:|
| 区域入侵 | 48.41 ms | 41.01 ms |
| 人群聚集 | 51.20 ms | 42.98 ms |
| 安全帽 | 47.67 ms | 41.85 ms |
| 人员跌倒 | 79.81 ms | 52.66 ms |

- 四次 RGA 前处理合计中位数为 19.79 ms。采样捕获 195 次 RGA 入口，CPU 前处理入口计数为 0。姿态模型的 `rknn_outputs_get` 另花费 17.74 ms（中位数），该模型对全部输出请求浮点格式。 [姿态推理和取输出](../proj/media-agent/third_party/algorithm/rk3588Infer/infer/src/yolov8_pose/yolov8PoseEngine.cpp)
- RK3588 使用 RKNN Runtime `2.3.0` 和 RKNPU 驱动 `0.9.8`。44 次读数中，NPU 频率均为 950 MHz，Core0 负载为 57–68%，Core1 和 Core2 均为 0%。模型初始化沿用 RKNN 默认核选择，`EdgeInfer::inferEachModel()` 在下发下一模型前同步等待当前执行器返回。采样结束后移除了临时探针，两板进程持续运行。 [RK3588 模型调度](../proj/media-agent/third_party/algorithm/rk3588Infer/src/edgeInfer.cpp) · [执行器阻塞等待](../proj/media-agent/third_party/algorithm/common/inference/model_executor.h)

#### 重复执行与平台差异

- 在 91 校验两个发布包与 79 部署包的 SHA-256 一致。`area_intrusion_rk3588_1_5.pkg` 和 `crowd_gather_rk3588_1_2.pkg` 内的 RKNN 权重 SHA-256 均为 `224c46ac112416e51b24e9c4161baeebcdeb4a811a6618c174c355ca2a15c91d`。用包内配置与资产摘要重算出 79 日志中的两个执行器 key。剩余差异来自 `event_name`、`event_type`、中英文描述、标签描述和目标标签等业务元数据，这些字段进入执行器 key，导致同一帧执行两次 COCO 网络。`class_names_output` 已由每个任务绑定独立保留。 [RK3588 执行器标识](../proj/media-agent/third_party/algorithm/rk3588Infer/model/model_config.cpp)
- 79 上两个 COCO 包的文件名带 `512`，运行时输入实际为 640×640。127 上前两个事件共用同一 512×512 COCO 包，初始化显示四个事件对应三个模型。127 的安全帽、跌倒模型还具有相同的 640×640 VPS 前处理签名，可以复用同帧前处理结果。 [EIC7700 模型去重与前处理复用](../proj/media-agent/third_party/algorithm/eic7700Infer/src/edgeInfer.cpp)

### 2. 核对 EIC7700 单 NPU 多模型调度

#### 历史记录与官方接口

- 历史压测将三路同模型业务从约 52.5 FPS 提升到 75.089 FPS，NPU 忙时从约 66.8% 提升到 96.620%。三路执行器让驱动持续有任务可取，前后处理引起的 NPU 空闲时间缩短。 [历史实测 §4.3](EIC7700边缘设备npu计算能力实测.md#43-media-agent-饱和压测与修复)
- ENNP 开发者手册 §1.1 描述 Stream 的任务顺序，§3.3.1.31 和 §3.3.1.36 定义异步提交和完成查询。ENNP 用户手册 §4.1 将 Device 定义为一个物理 NPU 执行单元，并明确不同 Device 上的任务可并行执行。 [ENNP 开发者手册 v1.0](../proj/pipeline_20260630/file/ENNP开发者手册_CN_v1.0.pdf) · [ENNP 用户手册 v3.0](../proj/pipeline_20260630/file/ENNP用户手册_CN_v3.0.pdf)

#### 驱动与板端核验

- 127 板为 HiFive Premier P550，运行 `6.6.138-2026-eic7700`。平台设备和 `/proc/esnpu/stat` 均只显示 `npu0` 对应的物理设备。板上驱动模块 `eic7700_npu` 为 `1.1.0`，已加载模块与磁盘文件的 Build ID 均为 `16c440ff47fc680a98e4ec4ee8ff75db81aa7ab0`。
- SDK 202606 的 `npu_frame_schedule()` 要求两个交替槽位都空闲才向 E31 下发一个 `FRAME_READY`。前一任务收到 `FRAME_DONE` 后，驱动清空槽位并重新调度队列。对 127 板模块反汇编，确认实际加载的版本同样会检查两个槽位。单个 `npu0` 因而逐个执行模型任务。应用的 `npu_max_inflight=3` 允许多个请求在途并等待该设备。 [下发条件](https://github.com/eswincomputing/linux-stable/blob/fc6038c00e006226e3bd504d2679c534eabf5503/drivers/soc/eswin/ai_driver/npu/scheduler.c#L133-L145) · [完成处理](https://github.com/eswincomputing/linux-stable/blob/fc6038c00e006226e3bd504d2679c534eabf5503/drivers/soc/eswin/ai_driver/npu/scheduler.c#L263-L305)
- SDK 20250730 的旧驱动只检查即将使用的一个槽位，允许第二个任务提前下发到固件。这段历史源码能确认下发深度，两个模型的实际计算是否重叠仍需固件调度或硬件时间线证据。 [旧 SDK 调度代码](https://github.com/eswincomputing/linux-stable/blob/21d51d57d6ede8638cb971133d42d680ff6f421f/drivers/soc/eswin/ai_driver/npu/scheduler.c#L143-L157)
- 同一视频帧可以在应用层分发给多个模型，异步入队并按帧汇合各自结果。采用 127 当前驱动时，可能缩短的部分是 NPU 排队空隙和前后处理等待，模型的 NPU 执行时间仍逐个累加。此次核验基于历史数据、SDK 和板端模块的只读检查。

### 3. 验证 RK3588 同帧多模型跨核并发

#### 板端对照

- 在 79 板使用已部署的 RKNN Runtime `2.3.0` 和 RKNPU 驱动 `0.9.8`。独立测试进程用板端两个生产包中的 COCO 和安全帽模型各建一个 RKNN context，分别绑定 `RKNN_NPU_CORE_1` 和 `RKNN_NPU_CORE_2`。两模型收到同一张 640×640 RGB 合成帧。生产 `media_agent` 持续在 Core0 处理平台任务。
- 两个 context 的模型和绑核方式保持相同，预热后交错执行串行与并发，每种方式各 8 轮。计时从首个模型开始 `rknn_run` 到最后一个模型完成 `rknn_outputs_get`。两个输出就绪的中位数从 **91.38 ms** 降到 **43.91 ms**。并发时两个执行区间的重叠中位数为 **43.12 ms**。Core1 和 Core2 的中断计数分别增加 1120 和 1100，两模型的输出字节校验值在各轮一致。测试结束后清理了板端临时目录。

#### 调度结论

- RKNN 可按 context 选择独立的 Core0、Core1 或 Core2。公开 RKNPU 调度代码按核维护任务队列，79 板对照验证了同一设备的两个核心可同时计算同帧的不同模型。 [RKNN 2.3.0 核选择接口](https://github.com/airockchip/rknn-toolkit2/blob/v2.3.0/rknpu2/runtime/Linux/librknn_api/include/rknn_api.h) · [RKNPU 按核调度](https://github.com/rockchip-linux/kernel/blob/develop-5.10/drivers/rknpu/rknpu_job.c#L494-L525)
- 优化前，RK3588 `EdgeInfer::inferEachModel()` 在帧内逐个等待模型执行器。此次对照给出了两个模型的 RKNN 执行与取输出耗时，正式整帧收益还取决于预处理、输出转换和后处理。下面的第 4 项记录了程序改动和整帧实测。

### 4. 跨平台共享帧内推理调度与 RK3588 三核并发

#### algorithm

- 公共模型执行器新增异步提交。两平台先提交同一帧的模型任务，再按模型顺序收集结果。提前退出时也等待已提交任务，确保借用的帧内存和 DMA 缓冲在模型完成前保持有效。 [公共帧内调度](../proj/media-agent/third_party/algorithm/common/inference/frame_model_jobs.h)
- RK3588 按模型顺序将 RKNN context 轮流绑定到三个 NPU 核。多于三个模型时，多个 context 复用同一个核，由驱动排队。相同模型列表使用一致的核分配，在相同核上继续共享执行器。最终版保留原有模型分组，四事件中的两个 COCO 包继续使用各自的执行器和结果。 [模型分配](../proj/media-agent/third_party/algorithm/rk3588Infer/src/edgeInfer.cpp) · [RKNN context 初始化](../proj/media-agent/third_party/algorithm/rk3588Infer/infer/src/model_base.cpp)
- EIC7700 沿用同帧 VPS 结果复用和现有设备队列。应用层可在 NPU 执行前一项时准备其他模型的输入或处理已完成的输出。共享同一预处理 DMA 缓冲的 SDK 调用受同一把锁保护，NPU 仍逐项执行。 [EIC7700 帧内调度](../proj/media-agent/third_party/algorithm/eic7700Infer/src/edgeInfer.cpp)

#### 构建与板端验证

- 将源码同步到 92 的正式交叉编译目录。在 `cross-proj-cdky` 容器使用 SDK 202606，完成 `media_agent` 与 `algorithm` 测试程序的 aarch64 和 riscv64 编译安装。拷贝到隔离测试目录并校验主程序、推理库和测试程序的 SHA-256。79 使用 `/home/firefly/workspace/inference-concurrency-20261208-adcdf268/media-final` 和同级 `algorithm-final`，127 使用 `/home/ubuntu/workspace/test/inference-concurrency-20261208-adcdf268/media` 和同级 `algorithm`。
- 使用模拟平台下发单通道四事件任务。每块板的新旧版使用同一 2560×1440、25 FPS RTSP 源和同一组模型包，各丢弃 6 帧预热后取 60 个已完成的推理帧。推理帧率按该窗口的帧完成时间戳计算。

| 板端 | 推理中位数 | 推理 P95 | 实测推理帧率 |
|---|---:|---:|---:|
| RK3588（79） | 220 → 103 ms | 240 → 115 ms | 4.54 → 9.74 FPS |
| EIC7700（127） | 45 → 39 ms | 45 → 40 ms | 21.71 → 24.56 FPS |

- 79 的最终版日志显示 4 个执行器使用核掩码 `1, 2, 4, 1`，有 41 次采样读到三个核都有负载，旧版只读到 Core0 有负载。四模型以及加上火焰检测的五模型测试各输入 12 张有目标的固定图像，每组新旧版逐帧输出全部一致。五模型使用核掩码 `1, 2, 4, 1, 2`，该固定图像测试的推理中位数从 349.27 ms 降至 123.56 ms。模型共享、工厂接口和独立阈值测试通过。
- 79 的旧版在默认 RGA 路径重复处理同一组图像时，12 张中有 3 张的模型输出有差异。固定图像对照使用宽度 1918 像素的图像触发 CPU 前处理。Rockchip 文档记录了 RGA2 与 RGA3 的缩放采样差异。实况性能测试沿用板端默认 RGA 路径。 [Rockchip RGA FAQ Q2.22](https://github.com/airockchip/librga/blob/main/docs/Rockchip_FAQ_RGA_CN.md)
- 127 初次隔离启动出现堆分配错误，按安装包默认库搜索路径复测后新旧版正常退出。独立推理工具使用固定 H.264 录像验证 32 帧，128 条模型结果全部一致。此次测试使用隔离实例，平台模拟关闭对外告警、抓拍和录像。

## 2026-12-07

### 1. 将 RK3588 推理接入 algorithm

#### algorithm

- 新增 `rk3588Infer`，以 `edgeDeploy` 的 `d53f99c` 为迁移基线，复用 RGA 前处理、RKNN 模型执行及模型后处理。兼容入口保留每个任务绑定的阈值和类别过滤，以及 Pose 关键点、旋转框、分割掩码和 OCR 字段。模型包加载和日志使用 `algorithm` 的公共实现。
- 新增 `create_rk3588_backend()`，支持检测和姿态的类型化结果、模型来源及逐模型状态。提供独立的 `rk3588_infer_api_test`，覆盖工厂契约和图片推理。
- `algorithm::inference` 按构建目标选择 EIC7700 或 RK3588。RK3588 可通过 `ALGORITHM_RK3588_DEPS_ROOT` 指定离线 SDK 资源，兼容现有 `edgeDeploy/3rdparty` 布局。安装阶段交付 RKNN Runtime 和推理所需的 OpenCV 依赖。 [构建和板端测试说明](../proj/media-agent/third_party/algorithm/README_CN.md#rk3588-板端模型测试)

#### media_agent

- 两种架构均通过 `algorithm::inference` 链接目标推理库。`AlgoDetector` 使用现有 `EdgeInfer` 接口接收结果，随后执行格式转换、跟踪及事件判断。

#### 构建与验证

- 在 92 的 SDK 202606 容器中，以 `media-agent` 的 `4c93d9c` 和 `algorithm` 的 `a1a6daa` 为基线构建。`algorithm` 的 aarch64 独立构建及 API 测试程序通过，`media_agent` 的 aarch64 与 riscv64 整包构建及安装通过。aarch64 构建的配置、跟踪和事件测试在 QEMU 中通过。
- 79 板隔离验证目录为 `/home/firefly/workspace/rk3588-infer-validation.m7BcOX`。安全帽加密包在兼容和类型化入口均检出 2 个目标。带 stride 的 NV12 DMA-BUF 输入与旧库的类别、分数及框坐标一致。Pose 两个入口均检出 4 个人体，兼容入口为每个人体输出 17 点。交换同引擎两个绑定的 `0.8` 和 `0.5` 阈值顺序后，仍输出 4 个独立目标。新整包通过 `ldd` 和 `--version` 检查。
- 127 板使用新整包中的 EIC7700 推理库，在 `/home/ubuntu/workspace/test/rk3588-integration-eic-regression.0EXXLC` 完成 84 张安全帽图片回归，生成 84 条结果。两板均使用隔离目录进行验证。RK3588 独立视频解码及持续流回放工具留待后续扩展。

### 2. 对齐 RK3588 流测试架构与共享模型执行器

#### algorithm

- `rk3588Infer` 按 `infer`、`preProcess`、`postProcess`、`model` 和 `platform/rk3588` 组织推理代码，并增加 `avDemux` 和 `vdec` 测试模块。独立 `--build-tests` 生成 `rk3588_stream_infer_test`，支持图片、目录、H.264/H.265 视频文件和 RTSP，可输出逐帧 JSONL、标注图和 MPP 编码的带标注裸流。
- 参考 EIC7700 的 `b7f5e2360a` 实现进程级 `ModelService` 和 `ModelExecutor`。执行器按模型资产摘要及有效运行配置复用，在 worker 上创建和释放 RKNN context，并通过有界队列串行执行请求。各实例独立保留原有阈值和类别筛选；最后一个引用退出后释放模型资源。

#### media_agent

- aarch64 通过原有 `EdgeInfer` 接口使用共享执行器。解封装、MPP 编解码和流测试源文件由独立测试目标管理。构建对象与 ELF 动态依赖检查确认，`libcdky_rk3588_infer` 的生产构建仅包含推理所需文件和依赖。

#### 构建与验证

- 在 92 的 SDK 202606 容器中完成 `algorithm` aarch64 带测试构建和 `media_agent` aarch64 整包安装。79 板使用上一版已编译的 API 测试程序加载新库，安全帽样图仍检出 2 个目标。
- 在 79 的 `/home/firefly/workspace/rk3588-stream-validation.uJlonG` 完成图片、H.264 MP4、H.265 MP4 和本机 RTSP/TCP 流测试。H.264 完整读取并编码 18 帧，H.265 按帧上限读取并编码 5 帧。RTSP/TCP 重复运行两次，每次均输出 6 帧检测和 6 帧 H.264，实际输出码流用 `ffprobe` 核对帧数。Pose JSON 配置通过类型化入口检出 4 人。并发 API 试验中两个实例复用同一个执行器，不同阈值分别得到 2 和 0 个目标，释放实例后模型执行器退出。 [复测命令](../proj/media-agent/third_party/algorithm/README_CN.md#rk3588-板端模型测试)

### 3. 同步到 92 并在正式工程目录构建

#### 同步与验证

- 将 `media-agent` 的 RK3588 接入、`algorithm` 的推理模块和独立测试，以及本日相关日志同步到 92 的 `/home/cdky/workspace/github/cross-proj`。同步后逐文件核对 SHA-256。
- 在 SDK 202606 容器中从 `/workspace/proj/media-agent` 和 `/workspace/proj/media-agent/third_party/algorithm` 构建。两个工程的 aarch64 和 riscv64 共四套产物均安装到各自的 `build-<架构>/install`。aarch64 使用目标 sysroot 在 QEMU 运行工厂冒烟测试和流测试帮助命令。ELF 检查确认两套 `media_agent` 分别链接 RK3588 和 EIC7700 推理库。
- 上一版安装目录保留为各构建目录下的 `install.before-rk3588-sync-*`，原地构建日志保存在 `build-<架构>/rk3588-sync-*.log`。

### 4. 对齐 RK3588 模型插件层

#### algorithm

- 在 `rk3588Infer/model` 增加 `ModelPlugin`、`ModelPluginRegistry` 和按模型族划分的 `plugins/`。注册表承接原执行器中的 13 个模型类型及兼容别名，并为公开后端提供检测和姿态的类型信息。
- `ModelExecutor` 通过插件接口在共享 worker 上加载模型、执行推理及释放资源。插件沿用现有 RKNN 引擎、RGA 前处理和模型后处理。上层继续使用 `EdgeInfer` 或类型化后端。

#### 构建与验证

- 在 92 的 SDK 202606 容器中，从正式工程目录完成 `algorithm` aarch64 带测试构建和 `media_agent` aarch64 整包构建及安装。QEMU 工厂测试覆盖全部注册项。ELF 检查确认 `media_agent` 链接 `libcdky_rk3588_infer.so`，该推理库仅链接推理依赖。
- 在 79 的 `/home/firefly/workspace/rk3588-plugin-validation.uoyjZO` 完成实板回归。安全帽加密包通过兼容接口检出 2 个目标，并发请求共用同一执行器且阈值隔离。Pose 类型化入口和重复配置绑定均输出 4 人，后者每人有 17 个关键点。H.264 流输出 4 条含检测结果的逐帧记录及 4 帧编码码流。

### 5. 统一平台推理接口与模型执行器

#### algorithm

- 将 EIC7700 的 YOLOv5、YOLOv8 检测、YOLO26、YOLOv8 姿态和分类各自放入 `infer/src/`。插件目录登记模型类型与工厂，模型实现复用 VPS 前处理和 ENNP 推理基类。
- 新增平台无关的 `create_inference_backend()`。两个后端共用帧描述、模型阈值、输出类型和结果状态。RK3588 的旋转框、分割掩码、人脸和 OCR 字段通过同一结果协议返回。
- 将有界队列、worker 启停和进程级模型池放入 `common/inference/`。EIC7700保留多 lane 调度和帧内预处理复用，RK3588 对等效模型资产使用单 lane。

#### media_agent

- 检测器通过统一推理工厂初始化和执行。模型置信度按配置路径顺序传入，姿态关键点通过统一结果传给事件模块。流内原始帧格式、帧号和时间戳均通过公开帧描述交付。

#### 构建与验证

- 在 92 的 SDK 202606 容器内，从两个正式工程目录分别构建并安装 aarch64 和 riscv64 产物。ELF 符号检查确认两种 `media_agent` 均调用 `create_inference_backend()`。两板的 `media_agent --version` 检查均通过。
- 127 板在 `/home/ubuntu/workspace/test/algorithm-unified-validation.s3VpKW` 完成 YOLOv8 安全帽检测、姿态、分类和 YOLO26 的统一接口回归。重复绑定安全帽模型只产生一组结果。安全帽与反光衣模型共享同帧预处理。逐模型阈值和兼容流入口通过。YOLOv5 本轮验证到 riscv64 编译。
- 79 板在 `/home/firefly/workspace/algorithm-unified-validation.LygrBa` 完成检测、姿态、分割、OCR 和人脸模型的接口回归。安全帽并发请求共用一个执行器，两个阈值分别得到 2 个和 0 个目标。统一接口通过逐模型阈值验证，H.264 样例输出 4 帧检测和 4 帧编码。现有 OBB 零拷贝后处理要求 INT8 输出，仓库里的 FP16 样例返回模型推理失败。

### 6. 按模型拆分 EIC7700 前处理、推理和后处理

#### algorithm

- `infer/src/` 和 `infer/include/eic7700_infer/` 按 YOLOv5、YOLOv8 检测、YOLO26、YOLOv8 姿态和分类建立对应目录。模型配置加载、ENNP 执行和共享检测流程归入公共实现，模型注册指向各自的推理类。
- `postProcess/` 按模型建立对应目录。YOLOv5 的锚框读取、INT8 张量解码和 NMS 从推理文件移入独立后处理。YOLOv8 和 YOLO26 共用检测后处理接口，各自校验和解析自己的输出张量。
- `preProcess/yolov8_cls/` 包含分类的 RGB 默认值和居中裁剪实现。`preProcess/yolov8_det/` 包含旧图片入口的 CPU 前处理。VPS 执行和通用缩放几何由 `preProcess/common/` 复用。

#### 构建与验证

- 在 92 的 SDK 202606 容器内，从正式工程目录完成 `algorithm` 和 `media_agent` 的 riscv64 构建及安装。生产构建包含五种模型各自的推理和后处理文件。启用 OpenCV 的旧图片兼容目标在独立构建目录通过编译和链接检查。
- 在 127 的 `/home/ubuntu/workspace/test/eic7700-model-layout.3CyCcY` 回归安全帽检测、姿态、分类、YOLO26 和多模型复用。五组 API 输出与拆分前一致，兼容图片流输出的类别、分数和框坐标逐项一致。逐模型阈值和 `media_agent --version` 检查均通过。
- YOLOv5 使用三组板端合成 INT8 DMA 张量验证锚框解码、归一化坐标和 NMS。两个重叠候选合并为一个目标。该用例覆盖后处理，完整模型推理仍需对应的 YOLOv5 模型包。

## 2026-12-03

### 1. 保留低置信难例并简化 LabelMe 审核

#### vision-pipeline

- 草稿默认沿用入选帧的原有框。对原框显式设预填阈值时，整帧被过滤会回退保留原框，摘要分别记录空草稿和回退帧。补齐教师 PT 与类别映射参数，烟火实操和自动验证使用 `--rename-class fire=other`。
- 新批次使用同级 `draft/` 与 `approved/`。人工审核直接回传所选 JSON，验证用 `cp -a` 直接复制草稿。YOLO 导出读取实际批准文件并关联草稿来源，跳审通过 `--validation-only` 保留流程证据。移除了原审核提交脚本。 [烟火操作](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi_fire.md) · [安全帽操作](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi_hardhat.md)
- 脚本参数按入口分别列出必填项、可选项、枚举、范围、默认值与用途，并补充条件必填关系。 [参数总手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md)

#### 验证

- 91 的 `test_2026120309` 处理 20 张烟火样图和一段 10 分钟山西安全帽录像。阈值为 0.95 时，9 份烟火和 2 份安全帽草稿均保留原框。烟火草稿有 12 个 `fire` 框改标为 `other`。两种模型分别运行了教师 PT 预标注。
- 回归覆盖仅回传选定 JSON、跳审复制、历史批次导出和标注复用。实际样本完成跳审导出、训练、三平台转换和四份候选 PKG 校验，四份包的清单均保留跳审标记。汇总可查 91 上的 `runs/project/shanxi/validation/test_2026120309/verification.json`。

### 2. 按模型 ID 选择抽帧覆盖策略

#### vision-pipeline

- 抽帧命令省略 `--coverage-profile` 时，`--model ppe5` 自动选择 `hardhat`，其他模型默认 `generic`。显式指定的策略优先。命令帮助与参数手册同步更新。

#### 验证

- 本地通过 6 组参数解析与策略选择检查，覆盖默认值、显式指定和关闭覆盖模式的情况。

## 2026-12-02

### 1. 缩小 LabelMe 审核文件并统一 PPE 五类模型目录

#### 审核标注

- 在 91 核对 SCJJ 场景的 3273 份基础审核 JSON。其中 819 份 `imageData` 是 Base64 编码的完整图片，解码后与 `imagePath` 所指原图字节一致。将它们设为 `null` 后，JSON 文件总大小从 1.88 GiB 降至 9.77 MiB。逐份核对图片仍可读取。 [LabelMe 文件读取实现](https://github.com/wkentaro/labelme/blob/v7.2.0/labelme/_label_file.py#L279-L294)

#### 训练数据与模型

- 五类模型 ID 统一为 `ppe5`，类别顺序为 `person,hardhat,vest,no_hardhat,no_vest`。场景 `scjj` 的原片仍由 `data/project/scjj/origin/` 管理。基础审核材料位于 `data/project/scjj/labelme/ppe5/legacy-base-review/reviewed/`，其训练集位于 `data/dataset/ppe5/`。训练与三平台的活跃模型目录、任务配置及对应的山西批次引用同步迁移。
- 核对后转为相对符号链接的训练图片共 11403 个路径。SCJJ 场景的基础训练集有 3273 张，山西烟火有 250 张现场图和 4325 张基础图，山西 PPE 有 309 张现场图和 3246 张基础图。现场图直达各自 `reviewed/images/`，基础图回到原始数据所在目录。山西的图片链接释放约 4.35 GiB 文件系统空间。基础 PPE 图片原先通过硬链接共享文件内容，改用相对符号链接增加约 12.8 MiB 的链接开销。
- 调整基础 LabelMe 转换及项目数据混合脚本，后续训练集使用相对图片链接和独立的 YOLO 标签。手册记录 LabelMe 外置图片保存方式与训练集下载打包命令。 [工作流程](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md) [山西操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi.md)

#### 验证

- 在 91 的训练容器重新转换 3273 份基础审核标注，并使用 Ultralytics 校验三套训练集的图片路径和 YOLO 标签路径。划分、样本顺序、重复采样和类别顺序比对一致。用一份山西审核样本验证提交、导出、混合和下载解包。EIC7700 以 `--tasks ppe5 --dry-run` 通过量化命令验证。
- 两个已发布的 RK3588 包 `fire_detection_rk3588_1_3.pkg`、`hardhat_detection_rk3588_1_6.pkg` 及来源 RKNN 的 SHA-256 与原发布记录一致，`release.json` 指向可读取的训练元数据、校准构建记录和量化模型。迁移及验证记录位于 91 的 `runs/ppe5-migration/20261202/`。

### 2. 山西全量原片验证与多场景训练组合

#### 流程与代码

- 将山西烟火和安全帽拆成独立的验证命令，使用同一个按北京时间小时生成的批次名 `test_2026120212`。两条链递归读取场景 `origin`，以两秒间隔覆盖原片并保留逐源时间戳。原片抽帧、难例、跳审标注、现场 YOLO 数据和训练混合快照按模型、场景和批次定位。 [山西操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi.md)
- TRT 抽帧器对本地视频只在命中采样时间时读取 BGR 像素，利用现有资源探测并行处理源文件。两条链共用 GPU 锁，训练限制数据加载进程。用同一 10 分钟录像比较改动前后，300 条采样记录一致，实际用时 43.72 秒和 17.20 秒。
- 新增 `compose_datasets`。配方显式选择基础集、多个场景及批次，支持抽样预算、按类别重复训练、按录像或点位隔离、独立验证与测试集。检查同图、同帧重叠及冲突标签，保留独立的 YOLO 标签和审核图片链接。训练入口支持早停、冻结层和余弦学习率，手册说明固定评估划分和回归指标的对照微调方式。 [多场景配方](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md#多场景检测数据配方)

#### 数据核验

- 烟火基础集有 54 组内容相同、标签不同的训练图片。本次配方以 `label_conflicts: exclude_train` 隔离 108 个训练条目，记录在混合集的 `label_conflicts.jsonl`。PPE 人工审核数据组合复核了 1800 张基础训练图、201 张山西训练图、685 张验证图和 54 张留出测试图。

#### 验证

- 两条链均覆盖 11 段原片。每种模型的解码总数为 2,389,517，逐源与 FFprobe 的视频包计数一致，各采样 47,804 帧。抽帧耗时烟火 12 分 18 秒、安全帽 14 分 46 秒。
- 烟火现场数据有 836 项，混合训练和验证名单为 1220、192 项。安全帽现场数据有 440 项，混合名单为 824、192 项。比较在各自固定的验证集上完成，mAP50 分别为 0.1944 → 0.1322 和 0.9685 → 0.9567。本次烟火验证集的烟雾真值为 0。
- 两条链均通过三平台转换、TRT 单图推理、RKNN 加载及模拟器推理，四份候选包通过产物及来源校验。127 的烟火、安全帽任务均成功加载，分别记录三次单路成功心跳及 45 帧回放输出。79 SSH 超时，实板回放待验证。证据目录为 91 上的 `runs/project/shanxi/validation/test_2026120212/`。

### 3. 复用事件配置并验证山西模型优化流程

#### 配置、手册和发布

- vision-pipeline 打包直接读取 `configs/Event.yaml`，根据事件类型、目标类和告警描述生成包配置并记录 SHA-256。山西验证批次复用该文件，板端测试代理直接引用安装目录中的 `config/Event.yaml`。
- 山西手册补齐烟火与安全帽的逐步命令，统一使用北京时间小时批次 `test_YYYYMMDDHH`。包含人工审核回传和跳审、基础集与多场景批次配方、官方预训练与基础 PT 微调、同划分对比、三平台转换与评估，以及两个平台的候选打包、模拟下发和正式发布。 [山西操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi.md)
- RK3588 的独立推理程序可以导出逐图 JSONL。三平台和候选 PT 使用同一验证图片和真值评估。发布命令校验版本、配置、载荷及训练来源，已用历史审核批次在独立发布目录验证入库和版本冲突。

#### 完整流程验证

- 91 上的 `test_2026120215` 对两个模型分别采样 47,804 帧，逐片复核 11 段录像的解码覆盖。将烟火 836 份、安全帽 440 份草稿复制到各自的跳审标签目录，核对标签内容及图片后完成组集、基础 PT 微调、三平台转换和打包。两个模型的固定验证集各为 192 张。基础到候选 PT 的 mAP50 分别为 0.1944 → 0.1322 和 0.9685 → 0.9567。
- 六组板端及 TRT 精度对照全部收齐。127 和 79 分别加载两种事件包，四次运行均收到成功 ACK、三次成功心跳及 45 帧回推，安全帽各触发两次告警。烟火候选在已知火焰正片及现场负片的告警均为 0 次。现有烟火发布包在同一正片上分别触发 6 次和 5 次告警。本轮烟雾真值为 0。
- 四个验证包保存在 `runs/project/shanxi/validation/test_2026120215/weights/` 并带有 `validation_only` 标记。评估、模拟下发、复跑和校验汇总见同批次的 `verification.json`。

### 4. 拆分山西烟火和安全帽操作手册

#### 文档

- 将抽帧、挖掘、标注、组集、训练与评估拆成两份独立的模型手册。命令直接写出模型、批次和路径，并注明执行位置、用途、关键参数及产物。 [山西烟火操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi_fire.md) · [山西安全帽操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi_hardhat.md)
- TensorRT、RK3588 和 EIC7700 分节说明转换与评估，两个板端各自列出打包、模拟下发及发布命令。总手册维护参数说明，原山西手册作为入口保留验证结果及历史记录。 [参数手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md) · [山西验证与历史记录](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi.md)

## 2026-12-01

### 1. 按模型与批次归档山西数据、训练和量化产物

#### 目录与脚本

- 在 91 将 `fire_shanxi` 归入 `fire/shanxi/20261124-legacy-rk3588-1_3`，将 `hardhat_shanxi` 归入五类模型 `scjj/shanxi/20261124-legacy-rk3588-1_6`。历史数据集使用实体图片和标签，保留原划分及重复采样名单。原始量化输入 PT、ONNX、RKNN 和校准文件进入各自的权重目录。对应训练试验按 PT 内的参数定位后进入 `runs/train`。
- 两份历史 RKNN 的 SHA-256 与 `fire_detection_rk3588_1_3.pkg`、`hardhat_detection_rk3588_1_6.pkg` 的包内载荷一致。对应 `.release.json` 关联量化件、PT、训练试验和数据集。历史权重与发布清单同步至本地。
- 抽帧和标注按模型 ID 与批次写路径，安全帽覆盖策略由参数指定。混合数据集支持冻结快照及实体文件导出。PT 归档和 EIC7700 转换接收显式的项目输入和输出。RKNN 校准保留样本路径扩展名。加密打包校验量化与 PT 的来源并写发布清单，跳审标记随流程保留。 [参数手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md)

#### 实测

- 91 用山西既有录像完成烟火和安全帽抽帧、挖掘、跳审提交、混合、训练、对照评估和三平台转换。烟火基础验证集与测试集有重复样本，本次选用 `train,val`。可移植数据归档逐对校验通过。TRT 两个 engine 完成单图推理，四份候选 PKG 的载荷和发布清单通过摘要验证。
- 127 通过模拟平台下发两份 EIC7700 候选包，烟火和安全帽均收到成功 ACK，回放拉流为 280、284 帧。79 恢复后下发两份 RK3588 候选包，均收到成功 ACK，稳定推理约 15 帧/秒，回放拉流为 295、311 帧，安全帽触发 `no_hardhat` 告警。两份跳审训练的指标与两块板的验收日志见 91 的 `runs/project/shanxi/validation/20261201-structure-smoke/`。 [山西操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi.md)

### 2. 简化 LabelMe 目录和审核数据链接

#### 实现与验证

- 将 `draft/`、`reviewed/` 以及跳审验证使用的 `validation/` 定位到 `labelme/<model_id>/<run_id>/` 的直属层。91 上烟火和安全帽的现有验证批次已迁移草稿及跳审结果，并修正相对路径。
- 组集使用审核目录的相对链接。现场图片链接到 `reviewed/images/`，由审核 JSON 生成的 YOLO 标签放在 `reviewed/yolo/labels/` 供链接。提交与导出按路径和标注结构检查文件。
- 在 91 使用已有人工审核结果验证烟火 4 对、安全帽 2 对训练链接，并验证草稿、跳审、YOLO 导出及原验证训练集读取。 [山西操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi.md)

### 3. 迁移 SCJJ 基础和山西历史审核数据

#### 实现与验证

- 将 SCJJ 场景的基础审核数据迁入 `data/project/scjj/labelme/scjj/legacy-base-review/reviewed/`。按已发布的 RK3588 历史批次，将山西烟火 250 对和安全帽 309 对审核样本迁入 `data/project/shanxi/labelme` 下对应模型的 `reviewed/`。整理按点位保存的图像、LabelMe JSON 和原片引用。
- 更新三套数据的 `source_manifest.csv`、转换报告以及关联的来源记录，共 8 个文件。逐项核对训练、验证和测试名单的样本顺序、重复采样和图像标签配对。SCJJ 基础审核集共 3273 对，训练容器可以按新默认路径读入。
- 核对 `data/project/scjj/origin/` 的 16 段原片及 `data/project/shanxi/origin/` 的 11 段原片。旧顶层目录移出 `data/`，剩余历史材料与回退记录归档于 91 的 `runs/legacy-review-migration/20261201/`。 [历史审核数据路径](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md#历史审核数据)

## 2026-11-30

### 1. 按模型阶段整理 vision-pipeline 权重与事件发布

#### 实现与资产迁移

- `weights/train` 的 13 份 PT 描述根据 checkpoint 重建，核对类 ID、输入和 SHA-256。量化目录按数据集与训练目录对应，事件目标从 algorithm 的 `Event.yaml` 取得。事件包生成时校验推理可见类、包版本和载荷摘要，并写同版本的 `unpacked`。历史量化目录中的 PKG 及平台目录松散副本归档为 `weights/backups/pre-workflow-20261130`。
- 本地与 91 补齐 13 套 TensorRT ONNX、engine 和对应 JSON，EIC7700 补齐 OBB 和分割，RK3588 补齐 6 个缺失任务并重建 COCO 和两类安全帽模型。13 个训练任务在三个量化目录均有对应产物。TensorRT 的 13 个 engine 在 91 的 4090 D 上完成反序列化验证，烟火和安全帽基线再用新版抽帧器回放。47 个历史平台包均解包，并逐文件核对摘要。
- 增加 LabelMe 审核提交和经过评估的 PT 归档。模拟平台服务改从指定平台和事件目录选取数字版本最高的 PKG，构建 RISC-V 和 ARM64 版本。操作与参数分别维护在山西手册和流程文档，移除旧批量打包、重复的 EIC7700 部署手册及相关过期入口。原 EIC7700 手册的历史实测可从 vision-pipeline 的 `44f5c8a:docs/use.md` 查阅。 [山西操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi.md) · [参数手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md)

#### 山西全流程与板端验证

- 91 的 `workflow-shanxi-r05` 批次对烟火采样 150 帧、归档 15 张、挖掘 4 张，对安全帽采样 120 帧、归档 115 张、挖掘 44 张。抽样目视复核并提交 4 张与 2 张。训练 3 轮并在同一划分对照，烟火 mAP50 从 0.1801 到 0.2761，安全帽从 0.9657 到 0.9639。烟火测试划分缺少烟雾真值。三平台转换和四个候选 PKG 校验均完成。
- 127、79、67 均完成通过模拟服务发任务、加载候选包、确认 ACK 和持续推理。每块板收到 6 次火焰告警、2 次安全帽告警，烟火现场负片段均为 0 次。67 使用其独立 AArch64 加载器。127 的原运行库发生无效释放，启动回溯定位到 SDK 的 `libes_hae` 初始化。随后用板上较新 algorithm 安装的库路径独立复测安全帽，收到 2 次告警。候选包和实测摘要位于 91 的 `runs/project/shanxi/validation/workflow-shanxi-r05`。
- 79 原生编译独立 RKNN 诊断程序，使用显式 `--config` 载入安全帽候选包并完成单图推理。另为历史 RK3588 垃圾包生成与 Event.yaml 对齐的 `garbage-overflow` 候选和解包结果，位于验证批次的 `catalog-candidates`，完成摘要及类别检查。
- 91 原 TRT 容器再次出现 NVML 不可用。前期使用独立 GPU 容器验证，确认原容器空闲后重启，恢复 GPU 探测并核对新版烟火 TRT 配置的类别。

### 2. 保留山西工作流图片原名并拆分操作命令

#### 实现与验证

- 难例、LabelMe 和 YOLO 数据集沿用原图文件名和扩展名。现场导出保留归档的相对目录，混合集按现场与历史来源分目录。同名和同标签名冲突以子目录隔离，标签与图片路径对应。EIC7700 样例补齐也沿用原图名。
- 在 91 用 r05 归档复跑难例挖掘、草稿和提交，按新命名导出现场数据并重建两组混合集。烟火混合集 951 张，安全帽 770 张。核对原图名、SHA-256、Ultralytics 标签路径、标签内容和数据划分。另验证同名、大小写、扩展名冲突、训练列表重采样和样例硬链接。原批次的训练、评估与打包记录保留用于追溯。
- 山西手册按阶段分别列出烟火和安全帽命令，批次、模型、数据集和板端路径均直接写入命令。用 r05 量化产物校验候选包生成、解包和传输归档，再用 r05 候选包复测板端启动方式。127、79、67 均确认任务下发并收到两类正样本告警。127 的 RISC-V 加载器优先使用实测通过的 algorithm 库目录，67 使用独立 AArch64 加载器。 [山西操作手册](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow_shanxi.md)

### 3. 修复 EIC7700 烟火与玩手机检测框偏大

#### 根因

- 问题出在编译产物归档到事件包的阶段。两个 `1_4` 包中的 `.model` 在 127 上均实际暴露三组 INT8 框和分类张量，共六个输出。包内量化表和运行配置对应三个融合 INT16 输出，源 FP32 ONNX 同样为三头结构。CPU 后处理选中了六输出路径，却按三头量化表读取尺度，导致 DFL 框回归失真，并产生大量置信度集中在 0.5 附近的候选。
- 用同一批图片对照 PT、FP32 ONNX、旧包及匹配的三头模型。PT 与 ONNX 的框位置一致。保留旧包量化表和配置，仅换成与其匹配的历史 EsAAC 编译产物后，板端大框现象消失。

#### 修复与部署

- `vision-pipeline` 用现有 PT、每个任务 200 张训练校准图和 SDK 202606 重做 EsQuant INT8 量化与 EsAAC 编译，输出三个融合 INT16 tensor。编译脚本要求本轮生成的模型、输出顺序表及编译元数据，按同名元数据核对实际输出形状、顺序和精度。量化目录保存模型、输出顺序和量化表摘要，审计及打包核对摘要，打包同时复核加密载荷。
- `algorithm` 加载 YOLOv8 时拒绝量化表输出数与模型实际输出数不符的组合。92 服务器按 SDK 202606 交叉编译并安装通过。127 使用隔离加载路径验证两份旧包均报出三对六冲突，两份新包均可推理。
- 本地和 91 的 `weights/eic7700` 已替换两套量化产物，`weights/eic7700_platform` 已归档烟火 `1_6`、玩手机 `1_5` 和对应解包内容。127 的新包位于 `/home/ubuntu/workspace/test/weights/eic7700_platform`。91 在 `weights/backups/eic7700-localization-20261130` 保留旧资产副本。烟火版本号避开山西 r05 已使用的候选版本 `1_5`。

#### 实测

| 事件目标 | 测试图 | 与 PT 的匹配框数（IoU ≥ 0.5） | 相对 PT 的框面积比中位数 |
| --- | ---: | ---: | ---: |
| 火焰 | 72 | 24/83 → 72/83 | 1.57 → 1.00 |
| 玩手机 | 50 | 15/50 → 47/50 | 3.05 → 0.98 |

- 匹配比较采用同类、置信度 ≥ 0.25。面积比使用修复前后均匹配到同一个 PT 参考框的交集，火焰 58 框，玩手机 43 框，单次配对的最低 IoU 为 0.10。72 张烟火测试图中缺少烟雾真值。
- 两份新包分别处理 640×384 H.264 回放 30 帧，目标均在全部 30 帧检出。加密包解包及摘要核验通过，COCO 与安全帽量化源包通过新增审计。攀爬旧量化目录的输出顺序表也列出六个独立输出，已由新增审计报出冲突。复测数据、逐帧输出和同图对照保存在 91 的 `runs/eic7700-localization-20261130`。

### 4. 复核其余 EIC7700 模型的定位框

- 在 91 校验烟火和玩手机之外的 25 个 EIC7700 事件包，覆盖 19 个事件，并检查 11 份量化源配置。127 读取 12 个去重后的 `.model` 的实际输出。攀爬量化源和当前下发的 `climb-detection_eic7700_1_4.pkg` 都将六路 INT8 模型与三路融合 INT16 量化表混配。其余模型的张量数量和精度与各自量化表一致。
- 攀爬在 63 张图上复现。固定置信度 0.25，旧包每张触及 300 框上限，同类框对齐 PT 的 IoU≥0.5 匹配为 35/67，AP50 为 0.191。隔离对照沿用包内配置和量化表，仅换用匹配的三路编译产物后，匹配为 66/67，AP50 为 0.897。两轮共同匹配到的 64 个 PT 框中，面积达到 PT 1.5 倍的从 24 个降到 0 个。带 ABI 校验的测试库能拒绝 `1_4` 并加载对照模型。
- COCO、垃圾、安全帽两类、SCJJ 五类（安全帽与反光衣）、睡觉、PPE 11 类和姿态人员框均在 127 完成同图 PT 对照。各组同类配对框的面积比中位数为 0.993～1.002。同一模型和量化表的重复事件包按推理设置选代表包复测。对齐时按各侧实际解码尺寸将坐标还原到像素，127 对奇数边长的 JPEG 最多取整一像素。
- 旋转框和分割模型通过 NPU 输出数量及精度检查，现有 `eic7700Infer` 加载入口返回 `unknown model_type`，定位框比对未覆盖这两类。分类模型输出类别分数。机器可读结果、逐框数据和测试日志见 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/runs/eic7700-other-model-box-audit-20261130`。

### 5. 修复攀爬检测 EIC7700 量化输出混配

- 在 91 使用原始 `climb_detect_cls1_yolov8s_512.pt` 和 200 张训练校准图，按 SDK 202606 重新执行 EsQuant 量化及 EsAAC 编译。新 `.model`、输出顺序和量化表的 SHA-256 写入量化配置。127 确认模型实际输出 `1×65×64×64`、`1×65×32×32`、`1×65×16×16` 三个融合 INT16 张量。
- 本地和 91 已更新 `weights/eic7700/climb`，发布 `climb-detection_eic7700_1_5.pkg` 及对应解包内容。打包前后均核对量化产物摘要，事件目标按 `Event.yaml` 设为 `climb`。127 测试包位于 `/home/ubuntu/workspace/test/weights/eic7700_platform/climb-detection`，模拟 `server` 在两个版本并存时选中 `1_5`。旧资产副本在 91 的 `weights/backups/eic7700-climb-fix-20261130`。
- 127 复用了 63 张审计图和 60 个真值。在置信度 0.25 下，与 PT 的 IoU≥0.5 匹配从 35/67 升到 66/67。修复前后共同配对的 64 个框中，面积达到 PT 1.5 倍的从 24 个降到 0 个。AP50 从 0.1907 升到 0.8883。用板上原运行库按包内阈值完成单图推理，H.264 回放 30 帧均检出目标。实测数据与日志在 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/runs/eic7700-climb-fix-20261130`。

## 2026-11-27

### 1. 恢复 TensorRT 抽帧容器的 GPU 访问

#### 定位与修复

- 91 主机能识别 RTX 4090 D，`trt-infer-cdky` 内 NVML 初始化失败，抽帧器在 `cudaSetDevice` 报告找不到 CUDA 设备。服务日志记录了故障前的 systemd 重载，现象符合 NVIDIA 记录的容器 GPU 访问丢失。重启空闲的 TRT 容器后，容器内的 NVML 和 CUDA 设备探测均恢复。 [NVIDIA 故障说明](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/troubleshooting.html#containers-losing-access-to-gpus-with-error-failed-to-initialize-nvml-unknown-error)
- `vision-pipeline` 将底层抽帧器的具体错误带到终端和 `status.json`，完整输出写入 `run.log`。已同步脚本至 91，并用隔离的 CUDA 不可见进程验证错误提示。

#### 山西原命令验证

- 使用变梁 `01010000827000000.mp4` 的 0 至 1000 秒，每 2 秒采样，保留未触发帧并启用图像去重。批次 `workflow-reference-r01` 完成，共推理 500 帧、图像去重 488 帧、保存 12 对图片与标签，其中 7 帧命中。核对了原片坐标、图像 SHA-256 与 LabelMe 引用。

### 2. 修复 TRT 容器初始化时的只读目录报错

#### 根因与修复

- `docker.sh start` 启动 Compose 服务后以 root 执行 `env.sh`。`/workspace/third_party/TensorRT-10.13.2.6` 是绝对符号链接，容器内的只读挂载点解析至 `/home/cdky/workspace/github/cdky_proj/third_party/x86/TensorRT-10.13.2.6`。原先初始化递归调整用户主目录归属，访问该挂载时逐文件报 `Read-only file system` 并中止。
- `configure_shell` 仅对新写入的 `.trt_env.bash` 和本次追加配置的 `.bashrc` 设置归属。

#### 91 验证

- 在隔离 Compose 容器中复现同路径类型的报错，修复后 `start` 和重复 `init` 均成功。核对了 Shell 配置的归属、SDK 只读挂载及构建和输出目录可写。
- 同步正式脚本后执行 `docker.sh start`，`trt-infer-cdky` 初始化成功。核对了 TensorRT 只读挂载、头文件可读和 GPU 可见性。

### 3. 分阶段优化抽帧与难例去重

#### 抽帧与原片索引

- `vision-pipeline` 的 TRT 抽帧器为每次实际推理采样输出记录。Python 默认使用 `coverage` 策略，分别保存目标区域、局部变化和稳定背景代表。弱混淆框留在 `samples.jsonl` 中，图片和同名标签继续实时保存至批次点位目录。
- 难例挖掘在证据排序后按点位及证据区域去重。新版批次可先读取完整索引，再用原始帧号和媒体时间补取候选图片。程序沿用原文件名并独立保存入选图片与标签，同时兼容旧批次的归档清单。

#### 91 隔离验证

- 在 `trt-infer-cdky` 容器编译抽帧器，并用隔离目录跑完巨创两段可解码录像。每 2 秒采样，累计 6,870 个索引和 627 对保存文件，其中稳定背景 46 张，26 张烟火触发帧中保留 22 张。
- 同一 300 秒录像中，整图去重和新版分别保留 2 张及 5 张烟火触发帧，总保存数分别为 7 张及 14 张。使用同帧检测阈值对照，验证原片第 123250 帧补取后与直接归档的 JPEG 哈希一致，且能进入 LabelMe 草稿流程。
- 巨创烟火挖掘从 402 张具备证据的帧中选出 12 张，其中补取 4 张。改为按原片顺序读取和回取后，校验排序清单、图片哈希和汇总统计均一致。
- 安全帽新版短片验证索引 60 帧、抽帧保存 44 张，挖掘输出 8 张并从原片补取 1 张。使用旧归档另验证白、蓝和黑色安全帽线索。

#### 91 全流程验证

- 将新版代码和山西操作文档同步到 91 正式工作树，重编译 TRT 抽帧器。批次 `workflow-shanxi-r02` 的烟火和安全帽分别采样 150 帧和 60 帧，保存 15 张和 45 张，分别审核并导出 4 张和 8 张难例。安全帽有 1 张从原片补取。
- 两个模型均完成 10 轮训练、基线对照及使用 128 张训练图的 RK3588 INT8 校准。候选 `fire_detection_rk3588_1_4.pkg`、`hardhat_detection_rk3588_1_7.pkg` 均通过解包、类别映射和 SHA-256 校验。已发布的四个 PKG 哈希均与验证前一致。
- 烟火和安全帽的 mAP50 分别由 0.7041 降至 0.6823、由 0.9666 降至 0.9638。烟火测试划分无烟雾真值。本次验证产物保留在 91 的 `data/project/shanxi`、`data/dataset`、`runs/project/shanxi` 对应批次下，汇总为 `data/.shanxi-r02-validation-25LLNH/verification.json`。

#### 难例挖掘使用抽帧归档

- 马韩录像回取时，按帧号跳转读出的时间比抽帧索引提前 920 毫秒。按媒体时间取帧的图像哈希与抽帧记录一致，定位到回取寻位差异。
- 根据流程要求，`vision-pipeline` 的难例挖掘改为从抽帧批次的 `manifest.jsonl` 和归档图片读取候选。教师索引继续提供同帧预测，挖掘结果沿用原文件名并生成配套 LabelMe JSON。已同步 91。
- 使用山西全点位烟火批次 `workflow-shanxi-r02` 执行原命令，从 2,326 张归档图片挖掘出 357 张难例，逐个核对了图片哈希和标签引用。

#### 难例挖掘进度条

- 交互终端原位显示读取归档、证据排序、特征提取、去重和写入五个阶段的进度和图片处理速度。完成后批次内保留 `run.log`，失败或中断保留批次同级日志。
- 同步 91 后使用容器交互终端验证。山西烟火批次的 2,326 张输入、566 个候选、209 个去重项及 357 张入选图片均与原清单一致。

### 4. 优化安全帽抽帧及难例质量

#### 根因与调整

- 山西安全帽 `workflow-shanxi-r02` 有 11,659 张抽帧归档和 4,190 张入选候选，其中 3,412 张仅由近阈值置信度入选。通用抽帧策略还会保留高分服装框和与头部无关的局部变化。原去重要求固定框重叠并比较整幅画面，巨创同一构件反复触发并占据大量候选。抽检还发现宽头部区域将头发、衣物和反光误当作帽色。
- `vision-pipeline` 为 `hardhat-detection` 的 `coverage` 增加头部关联、短时外观归并和稀疏背景取样，为重复离头框保留佐证图。安全帽挖掘使用定向帽色、类别冲突、静态离头框和同帧参考误差。相似证据按时间或固定位置合并。代表性高分帽色样本可通过 `--hardhat-include-color-coverage` 收录。 [安全帽几何匹配](https://ascelibrary.org/doi/10.1061/%28ASCE%29CO.1943-7862.0000974) · [目标检测误差分析](https://arxiv.org/abs/2008.08115)

#### 91 验证与同步

- 使用同一 TRT 模型对照山西 4 个时间窗。480 次推理的时间、帧号及预测一致，抽帧归档由 365 张降至 284 张。使用相同的 11,659 张安全帽归档复跑，入选候选由 4,190 张降至 415 张。巨创黄色构件所在时段由 52 张候选降至 5 张。抽检确认新版保留了黄色构件、蓝白安全帽弱检及类别冲突的代表。
- 用文件访问跟踪确认挖掘只打开归档图片。复跑烟火原批次，357 张入选记录的帧坐标、图像摘要和入选理由一致。正式同步后的双 worker 测试处理 8 段录像，共记录 32 帧，保存 25 对图片和标签。验证结果保存在 91 的 `data/.hardhat-quality-AGh8R8/verification.json`。

## 2026-11-26

### 1. 抽帧文件按原视频坐标命名

- 文件名采用 `源文件名主体__t媒体毫秒__f原始帧号`，源视频扩展名和写入时刻从命名中移除。JPEG 和 LabelMe 标签共用主体。同点位下源文件主体相同且扩展名不同的输入放入独立子目录。抽帧器直接重跑到同一目录遇到冲突时停止写入。
- 在 91 重编译抽帧器，使用山西变梁 `01010000827000000.mp4` 验证。对比 `395–401` 秒和 `401–407` 秒两个时间窗与 `395–407` 秒单次抽取，24 帧的文件名、媒体时间、原始帧号和图片 SHA-256 均一致。第二段首帧为 `01010000827000000__t0000401000__f0000010025.jpg`。

### 2. 抽帧结果按点位和视频归档

#### 批次目录

- `vision-pipeline` 将本地视频抽帧产物写入批次内 `images/<点位>/<视频文件名主体>/` 和 `labels/<点位>/<视频文件名主体>/`。点位路径相对于 `origin`，适用于全目录、单点位和单视频。遇到同名输入时用编号区分子目录，清单保留原视频路径和扩展名。

#### 编译与验证

- 在 91 的 `trt-infer-cdky` 容器编译并更新抽帧器，验证全目录串行、两 worker 并行、单点位和 TensorRT 直接入口。核对同名输入、LabelMe 相对路径及难例挖掘读取。在部署后从变梁原片的 395 至 397 秒抽取 4 对图片和标签，首帧位于 `images/bianliang/01010000827000000/01010000827000000__t0000395000__f0000009875.jpg`。

### 3. 同一点位集中保存抽帧结果

#### 目录与命名

- `vision-pipeline` 的新批次按 `images/<点位>/` 和 `labels/<点位>/` 保存该点位的各段视频抽帧。帧文件名保留源视频名主体、原片时间戳和帧号。同点位发生源文件名主体冲突时，在时间戳前加编号。`manifest.jsonl` 保存实际产物路径和带扩展名的原视频路径。

#### 编译与验证

- 在 91 服务器编译并更新 TensorRT 抽帧器。串行、并行及 TensorRT 直接入口的输出路径一致。变梁同一原片两个时间窗的 8 对图片与标签的文件名和图片哈希与一次抽取一致。部署后用变梁点位的三段原视频验证，6 对图片与标签分别写入 `images/bianliang/` 和 `labels/bianliang/`，LabelMe 引用及难例挖掘读取通过。

### 4. 难例挖掘支持事件专项策略

#### 统一入口与专项方法

- `vision-pipeline` 将通用证据、候选筛选和事件策略拆分，统一由 `scripts.hard_example_mining.mine_candidates` 调用。通过 `--profile` 组合通用与专项规则，通过 `--event-only` 选择专项证据。新事件策略在 `strategies` 中实现和注册。
- 安全帽策略可按指定颜色筛查帽框、未戴帽框和人员头部候选。烟火策略筛查高亮低饱和区域、同源重复的相似检测区域及与易混淆框的重叠。摘要记录每种理由和颜色覆盖的入选帧数。

#### 91 部署与已有数据验证

- 使用山西 `workflow-reference-r01` 已抽取的数据完成对照。通用策略及默认安全帽策略各取 60 张时，入选清单与拆分前一致。专项安全帽从 1,303 张筛出 60 张，蓝色线索覆盖 39 张，白色线索覆盖 34 张。专项烟火从 606 张筛出 33 张，固定相似区域线索覆盖 26 张，易混淆框重叠覆盖 10 张，高亮线索覆盖 3 张。每帧可包含多条线索。
- 两个模型的专项结果保存至 `data/project/shanxi/hard_negative_mining/<model>/event-mining-20261126-r01`。已验证图像哈希、原图软链接和 LabelMe 草稿，候选保留待人工复核状态。

### 5. 难例图片保留原名并独立保存

#### 文件名与存储

- `vision-pipeline` 的难例批次复制入选图片，沿用抽帧的文件名和点位路径，写入配对的同名 JSON。发生路径冲突时使用独立子目录。复制完成后核对 SHA-256，并在清单中记录来源和哈希。
- LabelMe 草稿批次沿用难例路径，引用对应的难例图片。合并已审批次时，训练导出按图片哈希生成训练文件名，避免同名样本覆盖。

#### 91 验证

- 使用既有山西抽帧数据生成 `event-mining-20261126-r02`。烟火 33 张、安全帽 60 张均为独立图片文件，原名、点位路径、图片哈希和配套标签核对通过，入选帧与上一批一致。
- 验证了同名路径冲突、历史哈希命名批次读取、嵌套目录的 LabelMe 引用和标注复用，以及同名样本的训练集导出。

### 6. 按证据挖掘难例并支持黑色安全帽

#### 通用筛选与专项策略

- `vision-pipeline` 移除候选总数、单源数量、固定时间间隔和对照帧配额参数。通用策略按同帧人工复核误差、教师分歧及近工作阈值的预测记录候选理由，标记背景误检、重复检测、类别混淆、定位误差、联合误差及漏检。
- 按证据来源和分数排定审核优先级。默认 `roi` 模式先查 SHA-256，再比较同一源的画面、检测框及证据区域。只合并证据一致的相似帧，保留各具证据的样本。摘要记录候选、去重和入选数量。
- 安全帽策略增加 `black`。在帽框中按亮度和饱和度筛查黑色，从人员头部或未戴帽框推测时还检查中心与两侧的明暗差。火焰、烟雾与其他事件继续通过同一策略接口扩展。

#### 山西数据验证与部署

- 在已有 `workflow-reference-r01` 抽帧数据上验证，606 张烟火图得到 54 张通用近阈值候选和 49 张烟火专项候选。1,303 张安全帽图得到 228 张蓝白黑相关候选，其中 36 张含黑色线索。单独选择黑色的批次同样得到 36 张。
- 构造样例覆盖了六类参考误差、工作阈值两侧的候选、证据相同或不同的相似帧、无数量上限以及空批次。实测烟火专项与黑帽专项可生成 LabelMe 草稿。
- 正式版本已同步至 91，烟火与蓝白黑安全帽结果分别保存在模型下的 `evidence-mining-20261126-r01`。核对了清单、原名、独立图片、SHA-256 和配对标签。

### 7. LabelMe 预标注格式与批量类别改名

#### 标签格式与交付

- TRT 抽帧与通用草稿使用 LabelMe `5.0.0` 格式。预标注在图像和检测框中记录 `prelabel=true`，检测框写入 `mask: null` 与置信度及模型说明，图片使用可解析的相对路径。
- `prepare_labelme` 接受已完成的抽帧和难例批次，保留 PT 预标注和空草稿。重复传入 `--rename-class 旧类名=新类名` 可同时改名，保留原始类别说明。标签复用由 `--reuse-labels` 显式指定，训练集导出由提交的批次清单决定。

#### 91 构建与验证

- 重编译并部署 TensorRT 抽帧器。以变梁原片 395 至 407 秒的 24 帧验证版本、相对路径、预标注字段、同时改名、空草稿、标签复用与训练集导出。使用现有烟火 PT 在两张图上生成 12 个框，核对模型名和改名说明。

## 2026-11-25

### 1. 现场数据驱动的模型优化流程标准化

#### 工程与数据结构

- `vision-pipeline` 使用 `data/project/<project>/origin/<点位>` 归档 NVR 原始数据。抽帧、难例挖掘和 LabelMe 复核按项目、模型、批次隔离。只有抽帧阶段写入图片实体，后续阶段以相对软链接使用原图。草稿和复核标注各写独立 JSON，只导出确认已复核的样本。
- 新增 `scripts/project` 的抽帧、难例挖掘、复核交接、数据导出、历史样本混合、权重对照和版本化打包入口。TensorRT 抽帧器新增类别阈值、数量规则和帧级清单。按源视频或显式场景组划分，混合时校验跨划分图片哈希。训练支持显式随机种子，EIC7700 量化与编译入口支持从软链接数据集发现图片。
- 统一操作说明位于 [从原始视频到板端事件包](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md)。移除旧的 `pipeline_from_data_to_model.md`、`pt_to_eic7700_deployment.md`，更新 README 与 EIC7700 说明入口。

#### 山西单视频验证

- 在 91 使用 `maohan/01010002353000000.mp4`、SCJJ ep86 TensorRT FP16 和单视频前 60 个采样点验证。60 张有效抽帧中筛出 42 张候选。复用与来源帧及图像 SHA-256 完全相同的 7 份历史人工复核标注，35 份仍待审。逐项核对了抽帧、挖掘、复核、导出和混合的清单、图像、标签及链接。
- 现场样本只进训练，和 64 张旧训练图组成 71 张训练图，使用独立的 32 张旧验证图。从 SCJJ ep86 微调一轮，mAP50 为 94.8900% → 94.9343%，mAP50–95 为 76.4460% → 76.3643%。本次指标用于验证对照流程，现场泛化需用独立来源评估。
- 在训练容器用 RKNN Toolkit2 2.3.2 和 32 张训练组图片生成 RK3588 INT8，`load_rknn=0`。加密候选 `hardhat_detection_rk3588_1_7.pkg` 的 SHA-256 为 `a082ed9f5b0c69d22b4ac2e9d737785fe3c4cc467fef621a58aa29fbba9b48ce`，验包通过。91 产物和报告在 `runs/project/shanxi/hardhat-detection/workflow-20261125.2aLorx/`。EIC7700 和 TensorRT 使用既有量化产物验证打包接口。RK3588 候选待现场和板端验收。

### 2. 模型优化脚本按阶段整理

#### 目录与入口

- `vision-pipeline/scripts` 按 `data_extraction`、`hard_example_mining`、`annotation`、`dataset`、`training`、`evaluation`、`packaging` 分组。跨阶段输入输出和检测框工具放在 `common`。量化、编译和平台推理继续使用 `platforms/<平台>` 下原有入口。
- `scripts/training` 只保留 `train_yolov8.py`。`prepare_dataset.py` 仍由训练和 EIC7700 流程调用，`labelme_to_coco.py` 提供标注转换能力，两者移至 `scripts/dataset`。修改了所有工作入口和指南中的命令与引用。
- 山西 11 个专项脚本覆盖补采、筛选、混合配比和专项选模，已从工作目录清理。时段补采、训练清单加权、固定置信度下的误报与蓝白帽对照归入通用阶段。独立 PT 预标注脚本并入 `annotation/prepare_labelme.py`，复核图仍使用软链接。旧 `scripts/project` 目录已清理。早期记录中的专项脚本名保留用于追溯当时的实验。

#### 91 回归验证

- 同步新目录，重新编译 TensorRT 抽帧器。从原山西视频 15 至 24 秒抽出 9 帧，核对时间戳、原始帧号和图片哈希与先前整段抽帧一致。难例和 PT 预标注生成 9 份链接草稿，复用 3 份同帧人工复核标注。
- 一轮训练验证 11 张唯一训练图对应 15 个训练条目，另用 8 张独立历史图验证。在 32 张历史验证图上完成 0.45、0.55 两档固定阈值比较，旧山西验证清单的已核对蓝白帽标签也可直接评估。
- 用既有 RKNN 验证新打包入口生成 `1_7` 候选并通过解密和清单校验。回归记录放在 91 的 `runs/project/shanxi/hardhat-detection/workflow-20261125.2aLorx/layout-verification/`。

### 3. 通用抽帧参数、批量并行与数据回归

#### 流程与可追溯性

- `vision-pipeline` 的[模型优化指南](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md)统一采用逐项注释的 Bash 参数模板，提供山西烟火和安全帽的类表、输入尺寸、评估类和事件映射。烟火只用 `fire,smoke` 判断命中，保留 `other` 框用于难例挖掘与草稿标注。
- TensorRT 抽帧按本地视频文件并行，默认根据 CUDA 可用显存、CPU、内存与文件数选 worker。逐源推理和候选上限支持并行。源级进度、命中、去重以及配置和模型哈希随运行归档。单源失败时保留诊断日志，批次产物在完成后统一写入。
- 难例工具增加易混淆类和分层对照。LabelMe 交接可按源、时间、帧号、尺寸和图像哈希复用已审标注；导出增加点位分组和类别覆盖统计，混合保留已知来源。训练校验类别顺序，PT 对照可指定必测类。各阶段增加日志，候选包报告记录量化文件与运行时配置哈希。

#### 91 回归验证

- 山西同点位两段原视频各采样 8 帧，自动使用 2 个 TRT worker。并行与串行的 16 帧来源、时间、帧号及图像哈希一致；该次短测分别用时 3.03 秒与 5.65 秒。火焰时段记录 10 次命中，损坏视频失败并保留日志。
- 两段内容相同的并行输入验证整批去重，8 帧去重后保留 4 帧。全图和 ROI 感知去重保留了不同画面，合并了哈希不同的相似画面。模拟 RTSP 无响应时按配置超时退出，日志中的凭据已脱敏。用现有烟火 PT 在独立目录导出 ONNX、重建 TensorRT FP16 engine，并成功抽帧。
- 烟火共筛出 51 份待审草稿，含模型的 `other` 线索。现有 `fire_shanxi` 的 244 张测试图中，`fire` 有 95 个真值框、`smoke` 为 0，`--require-classes fire,smoke` 在加载权重前退出。本轮烟火验证至抽帧、候选、复核草稿和评估覆盖检查。
- 安全帽从 9 帧复用 3 份人工标注，6 份待审。3 张现场训练图与 64 张历史训练图混合，32 张独立历史图用于验证。一次训练的 mAP50 为 94.89% → 86.42%，仅用于链路回归。RKNN 使用 32 张训练图完成 INT8 量化，候选 `hardhat_detection_rk3588_1_7.pkg` 已解密验包，SHA-256 为 `a38df91adb4e67ca1cb48412d49ee6851fb89a134d723e7c975a26633c24a92c`。日志和候选在 `runs/project/shanxi/workflow-20261125-batch.Lm2Whj/`，待正式现场和板端验收后再晋级。

### 4. 模型优化指南命令格式

- [模型优化指南](../proj/media-agent/third_party/vision-pipeline/docs/vision_pipeline_workflow.md)使用带占位符的独立续行命令，各参数按命令顺序说明。抽帧、标注、训练、量化和打包均显式填写路径和参数，适用于不同检测任务。

### 5. 抽帧逐帧保存与中断清理

- `vision-pipeline` 从启动时创建最终批次目录。通过校验和去重的图片与标签逐帧提交，清单和命中记录即时写入。`status.json` 记录运行、完成、中断或失败，难例挖掘仍从完整批次读取。跨源去重按提交顺序决定保留样本。
- Python 统一处理终端的 `Ctrl+C`，并核对 PID 与启动时间后清理本批次的容器进程。进程超过退出时限时执行强制清理。宿主机的 Docker 客户端退出后，仍会核对容器内进程。已提交的图、标签、清单和日志保留在批次目录。
- 91 回归中，双 worker 运行时可读到最终目录的数据，中断后保留 6 张、进程无残留、退出码为 `130`。强制清理、Docker 客户端异常退出和本地进程退出均通过。火焰短片完整执行保留 24 帧、命中 10 次。跨源去重验收为采样 8 帧、保留 4 帧。

### 6. 并行抽帧终端进度条

- `vision-pipeline` 在交互终端为每个抽帧 worker 原位刷新进度条、已保存图片数和处理 FPS。媒体时长和采样上限用于计算进度，FPS 按实际解码帧数与处理耗时统计。详细进度和命中写入 `run.log`。
- 在 91 重新编译 TensorRT 抽帧器并通过终端验证。两段山西视频各保存 64 张，两个 worker 分别显示 100% 和各自的 FPS。交互式中断退出码为 130，保留已提交的数据，进程无残留。重定向输出时，火焰片段的 24 张图片和 10 条命中日志均完整保留。

## 2026-11-24

### 1. SCJJ 蓝白帽训练数据融合可行性核查

#### 类别与数据分布

- 复核 91 服务器两套数据的 `dataset.yaml` 与 `labels/train`。`hardhat` 的 `0: hat` 可转换为 SCJJ 的 `1: hardhat`，`1: person` 表示未戴帽头部，应转换为 SCJJ 的 `3: no_hardhat`。SCJJ 的 `0: person`、`2: vest` 和 `4: no_vest` 由补充样本按现有规则补标。补标时同时复核旧头部框的区域和佩戴状态。
- `hardhat/train` 的 6,075 张图有 7,158 个戴帽框和 88,218 个未戴帽头部框。`scjj/train` 的 2,588 张图有 3,546 个戴帽框和 2,303 个未戴帽头部框。按图像等比缩放到 640 输入后统计，戴帽框短边中位数分别为 54.3 和 13.5 像素。旧集的蓝白帽样本需要按现场的目标尺寸和视角筛选，避免大框和未戴帽样本大量占用训练样本。
- 按图像 SHA-256 核对，`hardhat/train` 与 `hardhat/val` 有 12 个相同的图像内容哈希，`hardhat/train` 与 `scjj/val` 的完全相同内容交集为 0。新划分应先排除重复和近重复图片，现场视频按摄像头、片段和人员轨迹分组。

#### 1. 冻结基线并复现问题

- 以 91 的 SCJJ `ep86` 五类 PT 为训练和评估基线，复核的 SHA-256 前缀为 `e1a5e7bc`。核对线上任务实际加载的 `.pkg`、模型 SHA-256、输入尺寸、任务阈值和事件配置。EIC7700 的 SCJJ `1_8` 可以作为已知板端对照。
- 从蓝白帽误报片段、同机位正常戴帽视频和真实未戴帽视频提取原始帧，并保留整段视频和时间戳。用同样的帧比较 PT 和板端检测框，再与 `media_agent` 告警对齐。记录无戴帽框、出现未戴帽框以及事件触发三种现象。若 PT 可正确识别而板端出现差异，先检查 RGB/BGR、等比缩放和补边、量化前后置信度、类别映射和任务阈值。

#### 2. 选样与划分

- 保留原 SCJJ 2,588 张训练图。首轮可从 `hardhat/train` 和现场训练组补充约 300–500 张经复核的去重图片，具体数量按可获得样本的多样性确定。优先选两种颜色的远景小框、白帽反光和浅色背景、蓝帽暗光和深色背景、侧背面、遮挡与压缩模糊。保留其他颜色、真实未戴帽、普通帽子和同一帧佩戴状态不同的样本。
- 对每个可辨认的戴帽实例记录 `blue`、`white`、`other` 或 `unknown`，同时记录来源、摄像头、片段、时间戳、轨迹以及 640 输入上的框短边。优先覆盖 `<16 px` 和 `16–32 px`，并按现场实际框尺寸分布补齐。帽色作为清单和评估属性，YOLO 训练使用五类佩戴状态标签。
- 先按来源去掉同图与近重复图，再按摄像头和完整片段或人员轨迹分组切分。涉及同一轨迹的帧放到同一集合。单独留出蓝白帽现场验证组和最终测试组，原 SCJJ 的 685 张验证图用于回归。统计每种颜色的独立轨迹数和各条件覆盖。

#### 3. 对齐五类标注与生成训练数据

- 导入前读取两套 `dataset.yaml`，抽查标注框并比对 PT 的 `names`。91 实际旧集使用 `0: hat` 和 `1: person`，当前 SCJJ PT 使用 `0: person, 1: hardhat, 2: vest, 3: no_hardhat, 4: no_vest`。用语义映射生成 LabelMe 初稿，旧戴帽框进入 `hardhat`，旧未戴帽头部框进入 `no_hardhat`。加载其他版本时，按其实际 YAML 和抽查结果建立映射。
- 复用 `scripts/annotation/prepare_labelme.py` 的 `--prelabel-weights` 辅助预标注整人和反光衣状态。以人工复核为准，重画与 SCJJ 口径不一致的框、补漏框并去掉冲突框。同一可辨认头部在 `hardhat` 与 `no_hardhat` 中选一个状态，完全不可辨认的头部需标记为无法核验并从该状态的指标中排除。`person` 画整人，`no_vest` 画符合现有规则的可见上身。
- 使用 `scripts/dataset/labelme_to_coco.py` 分别转换各已划分组，指定五类顺序和 `--val-ratio 0 --test-ratio 0 --image-mode symlink`。将每组生成的图片和 YOLO 标签放入 `data/dataset/scjj_blue_white_v1/images/{train,val,test}` 及对应的 `labels/{train,val,test}`。保留来源清单、每组样本计数和文件哈希。
- 单独建立 `registry.yaml`，`managed_root` 设为 `/workspace/data/dataset`，任务 `scjj_blue_white_v1` 的 `names` 采用上述五类顺序，`sources` 为三组明确的 `split/images/labels`。在训练容器执行独立校验，确认 `stats.json` 里缺标签、坏行、坏类别和坏框均为 0。验证集和测试集按复核好的目录生成。

```bash
cd /workspace
trial_data=/workspace/data/dataset/scjj_blue_white_v1
python3 scripts/dataset/prepare_dataset.py \
  --registry "$trial_data/registry.yaml" --task scjj_blue_white_v1 \
  --strict --no-test-from-val
```

#### 4. 对照微调

- 保留原始 `ep86` 为基线。A 组用原 SCJJ 训练列表，B 组用融合训练列表。两组共用融合任务下的验证列表，训练期间按共同的验证口径选候选权重。将融合 `dataset.yaml` 复制为 `control.yaml`，把其中的 `train` 改为 `/workspace/data/dataset/scjj/train.txt` 即可作为 A 组入口。
- 在 91 的 `cdkyvison-cdky` 容器内，以同一 PT 初始化两组训练，使用 640、batch 16、AdamW、学习率 `0.0002` 和 3 轮 warmup 作为首轮参数。以下以融合组 40 轮为参考，按两组训练图片数使 batch 数近似一致。记录随机种子、实际训练步数、参数、权重哈希和各色验证指标。

```bash
cd /workspace
trial_data=/workspace/data/dataset/scjj_blue_white_v1
scjj_pt=/workspace/weights/train/scjj/scjj_detect_cls5_yolov8s_ep86_p09559_map5009675_map509507598_20260902_190437_640.pt
set -e
test -s "$trial_data/control.yaml"
test -s "$trial_data/dataset.yaml"
control_batches=$(( ($(wc -l < /workspace/data/dataset/scjj/train.txt) + 15) / 16 ))
fusion_batches=$(( ($(wc -l < "$trial_data/train.txt") + 15) / 16 ))
control_epochs=$(( (40 * fusion_batches + control_batches - 1) / control_batches ))
for trial in control fusion; do
  data_yaml="$trial_data/dataset.yaml"
  epochs=40
  if [[ "$trial" == control ]]; then
    data_yaml="$trial_data/control.yaml"
    epochs="$control_epochs"
  fi
  python3 scripts/training/train_yolov8.py \
    --task scjj --data "$data_yaml" --model "$scjj_pt" \
    --imgsz 640 --batch 16 --epochs "$epochs" --workers 8 --device 0 \
    --optimizer AdamW --lr0 0.0002 --warmup-epochs 3 \
    --project /workspace/runs/train/scjj_blue_white_v1 --name "$trial" --no-export
done
```

#### 5. PT 验收与模型选择

- 对原始 PT、A 组和 B 组用相同原图导出预测，使用 `YOLO.predict(imgsz=640, rect=False, conf=0.001, iou=0.45, max_det=300)` 固定方形预处理和低置信度候选。工作点评估先用置信度 0.55 和 IoU ≥ 0.5 进行同类一对一匹配。部署阈值若需调整，在验证组确定后再用于独立测试组。
- 分别统计蓝帽、白帽的戴帽框召回及同头部的未戴帽误判。视频按人工标注的人员轨迹统计戴帽误报率和真未戴帽事件召回率，分母是可判定且进入任务 ROI、达到判定时长的轨迹。模型选择优先比较同等未戴帽事件召回下的蓝白帽误报。原 SCJJ 验证集复测五类 AP、召回与精确率，尤其关注 `person`、`vest` 和 `no_vest`。
- 同时记录每种颜色的样本数与误报数。用验证组的漏报和误报定位仍需补充的尺寸、光照或遮挡条件。冻结候选模型和阈值后执行独立测试与原类别回归，按预先明确的告警和回归指标决定是否进入量化。

#### 6. 量化与板端验收

- 候选 PT 通过评估后，将其放在 `weights/train/scjj_blue_white_v1/scjj_blue_white_v1_detect_cls5_yolov8s_640.pt`，该候选任务目录只放选中的一个 PT。从训练子集按色彩、光照和尺寸选约 200 张校准图，放在候选数据集的 `images/calib`，核对每张图的来源和列表内容。校准数量按实际准备的图片数传入。
- 在 91 宿主机用 EsQuant 和 EsAAC 生成 RGB 640 模型，采用 INT8 主体、三路 INT16 检测输出。命令以 200 张校准图为例，产物位于 `weights/eic7700/scjj_blue_white_v1`。

```bash
cd /home/cdky/workspace/gitlab/vision-pipeline
bash platforms/eic7700/quantize/run_all.sh \
  --task scjj_blue_white_v1 --imgsz 640 --calib-splits calib \
  --calib-count 200 --analysis-count 20 --quantized-dtype int8 \
  --output-dtype int16 --input-format RGB --conf-thresh 0.55 \
  --iou-thresh 0.45 --topk 100 --no-simulate
```

- 复制 `configs/eic7700_pipeline.json` 到 `output/scjj_blue_white_v1/manifest.json`。在副本中复制 `models.scjj` 为 `models.scjj_blue_white_v1`，把 `hardhat-detection` 和 `vest-detection` 交给该候选任务，并将副本里的 `models.scjj.events` 设为 `[]`。打包时验证 `num_class=5`、全量类别 ID、输出布局和 `.pkg` 哈希。包版本号按发布记录分配，以下用 `1_9` 举例。

```bash
python3 scripts/eic7700/package.py \
  --manifest output/scjj_blue_white_v1/manifest.json \
  --event-config server/config/Event.yaml --model-task scjj_blue_white_v1 \
  --event hardhat-detection --event vest-detection --package-version 1_9 \
  --platform-root output/scjj_blue_white_v1/eic7700_platform
```

- 在 127 板先用 `eic7700_stream_infer_test` 在相同原图上对比新旧包，并用生产库验证 DSP DetectionOut。随后用平台任务明确指定板端候选 `.pkg`，保持对照任务的 ROI、事件阈值和视频一致，记录蓝帽和白帽误报、真未戴帽召回、反光衣回归、延迟与多路吞吐。若使用 79 板，则用同一候选 PT 和训练子集校准图生成 RKNN，按各自生产运行时执行相同的验收。灰度时记录新旧包和任务映射，保留原包作为回滚版本。

#### 准备验证

- 在 91 用临时目录验证三组标签生成和严格检查，确认五类顺序及划分数量。用已导出的 SCJJ ONNX 验证独立候选任务的 EsQuant 配置能从 `images/calib` 取图并生成 RGB 640 五类运行配置。候选 manifest 的两条事件路由通过现有打包函数校验。融合训练收益和板端告警结果待实际蓝白帽样本完成复核后验证。

### 2. 山西现场视频安全帽与烟火预标注抽帧

#### 输入与模型

- 在 91 的 `/home/cdky/workspace/gitlab/vision-pipeline` 处理更正后的 `data/shanxi/origin`。按 SHA-256 核对共 11 个独立视频，`bianliang` 3 段、`juchuang` 2 段、`maohan` 6 段，视频流时长约 26.56 小时。
- 在训练容器从已发布的 SCJJ `ep86` PT 导出静态 batch 1、opset 12 ONNX，在 TensorRT 10.13.2.6 容器构建 FP16 引擎。ONNX、引擎和配置位于 `weights/trt/scjj`，输入为 `[1,3,640,640]`，输出为 `[1,9,8400]`。SCJJ ONNX、SCJJ 引擎和既有 `weights/trt/fire` FP16 引擎的 SHA-256 前缀分别为 `a3686aec`、`fc0b748f`、`3e685c0e`。

#### 运行与结果

- 两个任务共享每段视频的解码，分别进行媒体时间采样，复用 `trt_frame_extractor` 的推理、触发判断及 LabelMe 输出逻辑。对 720p 和 1080p 样本作对照，抽帧图片与对应的标注内容均与单独运行原工具一致。对 `bianliang` 的三段长视频采用经过同口径验证的第二次运行结果。
- 安全帽使用 `person,hardhat,no_hardhat`，合计至少 2 框，每 1 秒采样。烟火使用 `fire,smoke`，合计至少 1 框，每 2 秒采样。两者置信度均为 0.45，均保存原分辨率 JPEG 和同名 LabelMe JSON。

| 点位 | 安全帽图片与标注对数 | 烟火图片与标注对数 |
| --- | ---: | ---: |
| bianliang | 350 | 285 |
| juchuang | 4,753 | 0 |
| maohan | 13,015 | 3 |
| 合计 | 18,118 | 288 |

- 安全帽共推理 95,599 帧，结果位于 `data/shanxi/frame_extractor`。烟火共推理 47,804 帧，结果位于 `data/shanxi/frame_extractor_fire`。烟火预标注包含 290 个 `fire` 框，`smoke` 命中为 0。
- 11 段共解码 2,389,517 帧，各段计数与 `ffprobe` 读取的视频包数逐段一致。逐一核对图片与 JSON 配对、相对路径、分辨率、触发类别、置信度和矩形框。两套结果按 `<点位>/{images,labels}` 发布，逐段统计、输入哈希和模型配置保存在各输出根目录的 `source_manifest.json`。运行及验证日志位于 91 的 `output/shanxi-frame-extract-20261124.aMzPLS`。

#### 蓝白帽候选筛选核查

- 91 上的 18,118 张安全帽抽帧图中，1,045 张出现 `no_hardhat`，1,427 张出现人员框且整帧无 `hardhat`，两组存在重叠。23,952 个 `hardhat` 预标注框中，19,857 个（82.9%）换算到 640 输入后短边小于 16 像素，3,134 个框的置信度在 `[0.45, 0.55)`。
- 以原图的戴帽框上部、未戴帽头部及未匹配到帽框的人员头部区域做 HSV 粗排，按点位及时间间隔抽查 99 个候选。可见 `juchuang`、`maohan` 的蓝帽和 `juchuang` 的白帽被预标为 `no_hardhat`。候选也包含蓝色工服、浅色地面和弧光，颜色得分用于安排复核顺序，最终佩戴状态和帽色由人工确认。
- 先复核 `no_hardhat` 及同一头部前后帧状态不一致的样本，再补未匹配帽框的人员和低分蓝白帽。按点位、源片段、轨迹和头部尺度控制重复，保留全图进行 SCJJ 五类复核。对原抽帧覆盖较少的时段，适合补充单框、低置信度采样及独立时间采样。当前完成了统计和候选抽查。

### 3. 山西蓝白帽优先复核数据集

#### 筛选与补采

- 在 91 对已有 18,118 张图进行候选排序。使用 `no_hardhat`、未匹配戴帽框的人体头部、低置信度戴帽框，以及同一视频内人体框和头部位置均匹配的前后帧状态差异。用头部中心与周边的 HSV 颜色差和红色占比重排，抽查 227 个头部候选，优先纳入裁图中可确认的蓝帽和白帽。
- 从 11 段原视频的 32 个窗口按视频时间每 2 秒采样，得到 163 张补采或定时抽查候选。使用现有 SCJJ TensorRT 引擎检查 `person,hardhat,no_hardhat`，置信度 0.25，最少 1 框，共 84 张触发。最终选入 23 张单框补采和 22 张定时抽查图。
- 同一视频相邻候选至少间隔 3 秒，每 30 秒最多 4 张，并用头部位置、局部图像指纹和全图 SHA-256 排除近帧及完全相同的重复图片。最终保留 309 张，涵盖 11 段原视频，其中 142 张优先排查疑似误判或漏检，27 张属于低置信度蓝白帽候选。

#### 发布与验证

- 结果在 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/data/shanxi/frame_extractor_hardhat`，按 `<点位>/{images,labels}` 保存。点位数量为 `bianliang` 13、`juchuang` 68、`maohan` 228。颜色候选为蓝 107、白 118、待确认 84，其中裁图目视确认的蓝帽 50 张、白帽 23 张。
- 用已发布的 SCJJ `ep86` 五类 PT，以 640 输入和置信度 0.25 生成 309 份 LabelMe 预标注。逐张核对图像可解码、分辨率、文件哈希、同名 JSON、矩形框和相对图片路径。10 张定时抽查图保留空预标注供人工补框。
- `selection_manifest.jsonl` 记录每张图的筛选原因、帽色复核状态、原视频和时间戳。按原视频分组标记 255 张训练候选及来自两段视频的 54 张留出候选。统计和参数见 `source_manifest.json`，筛选与发布日志位于 `output/shanxi-hardhat-priority-20261124.eCe8BX`。

### 4. 固化安全帽有效数据筛选工具

- 在 `proj/media-agent/third_party/vision-pipeline/scripts/training` 新增 `extract_hardhat_candidates.py` 和原视频补采模块 `hardhat_frame_supplement.py`，支持配置输入数据、补采模型、裁图复核、同视频去重、整段视频留出和 LabelMe 成果发布。工具和指南已同步到 91 服务器的 vision-pipeline 工程。
- `pipeline_from_data_to_model.md` 第 4.4 节补充首轮 SCJJ TensorRT 候选排序、按视频时间补采、人工确认帽色、选择样本以及复用 `prelabel_to_labelme.py` 生成完整五类预标注的命令。
- 在 91 的隔离运行目录验证 11 段山西现场视频。读取 18,118 组首轮候选，补采 31 个窗口的 152 张图，其中 82 张触发 SCJJ TensorRT。生成并验证 369 组原图和 LabelMe JSON，含 65 张整段视频留出样本和 17 份空预标注，通过图片哈希、抽样间隔、留出分组和拒绝覆盖检查。

### 5. 山西烟火误报数据复采与去重

- 汇总首轮 288 张触发图。对 11 段山西原视频按每 5 分钟一帧补采 320 张，使用与首轮 SHA-256 一致的 `weights/trt/fire` FP16 引擎，以置信度 0.25 复检，5 张触发，实际媒体时间与计划时间最大偏差 41 毫秒。
- 按触发框位置、局部外观和场景相似度合并重复。反复出现的相似区域在同一视频中至少间隔 5 分钟，保留明显变化和孤立触发，并按全图哈希与局部外观继续去重。发布 33 组原图和 LabelMe JSON 到 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/data/shanxi/frame_extractor_fire1`，包含 19 张首轮图、3 张低阈值触发补采和 11 张无触发对照。点位分布为 `bianliang` 23、`juchuang` 2、`maohan` 8。
- 将输出的 24 个 `fire` 框改成待复核的 `other`。逐一核对原图哈希、解码尺寸、同名 JSON、相对路径、原框坐标和标签映射。本批模型无 `smoke` 触发。`selection_manifest.jsonl` 保留原检测标签、置信度和源视频时间。
- 新增 `extract_fire_candidates.py` 与 `fire_frame_grid.py`，在 `pipeline_from_data_to_model.md` 第 4.5 节补充复用命令和 LabelMe 复核方式。脚本和指南已同步到 91。

### 6. 山西烟火复核数据扩充

- 对 11 段原视频按 20 秒间隔抽取 4,780 帧，用同一烟火 TensorRT 引擎以置信度 0.12 复检，4,286 帧检出 `fire`、`smoke` 或 `other`。扩充优先选择新触发的 `fire`、`smoke`，再按源视频轮换筛选置信度至少 0.25 的 `other`。
- 新增 `expand_fire_candidates.py`，逐一检查全部候选。用全图哈希、媒体时间、画面相似度和同位置局部外观排除重复。新增样本与同源已选图至少间隔 30 秒，相似反复区域仍执行 5 分钟间隔，并比较跨视频的固定反光和设备区域。第 4.5.1 节记录复用方法，脚本和指南已同步到 91。
- `data/shanxi/frame_extractor_fire1` 最终有 250 组原图与 LabelMe JSON，含 239 组有框预标注和 11 张原有空标签对照。原批 33 组的图片和 JSON 保留，新增 217 组均包含检测框。点位分布为 `bianliang` 86、`juchuang` 21、`maohan` 143。核对了文件哈希、配对、尺寸、时间间隔、区域去重和 `fire` 转 `other` 的映射。

### 7. 山西烟火标注转换与模型重训

- 在 91 将 `data/shanxi/labelme_fire` 的 250 张人工标注图按指南第 6 步转换为 COCO 和 YOLO，输出至 `data/dataset/fire_shanxi`。类别顺序为 `fire,smoke,other`。按整段视频分开 158 张训练图、42 张验证图和 50 张测试图。现场 `smoke` 图进入训练，现场 `fire` 图留在测试。
- 旧数据验证和测试原为镜像，合并后重新按来源组划分。旧数据按来源和图片哈希保留代表图，排除 54 张内容相同但标注有冲突的图片。合并后的训练清单含 3,937 张旧图和 158 张现场图，旧火焰图重复 5 倍，现场图重复 8 倍，共 6,077 条，现场占比 20.8%。验证 236 张，测试 244 张。核对了 Ultralytics 加载行数、图像和标签配对、跨集合图像哈希与现场源视频隔离。
- `prepare_fire_shanxi.py` 和 `evaluate_fire_shanxi.py` 已同步到 91，指南第 6.3 节补充了混合清单与评估离线流程。从官方 `weights/pretrained/yolov8s.pt` 初始化，输入 512，batch 64，AdamW 初始学习率 0.001，训练日志和检查点保存在 `output/fire-shanxi-20261124.cYxCGI`。
- 完成 60 轮训练，按验证集误报和火焰召回选择 `last.pt`，发布至 `weights/train/fire_shanxi/fire_shanxi_detect_cls3_yolov8s_512.pt`，同时输出 `fire_shanxi_detect_config.json` 和 `training_report.json`。发布权重 SHA-256 为 `8dad49aaadd9e368f0deff2800eb83b4f2922ebcb77f32bcff95efc8581e34597`。重新加载发布权重复测，结果与报告一致。
- 混合测试集 mAP50 从 0.184 提升至 0.704，mAP50–95 从 0.081 提升至 0.375。置信度 0.45 时，山西 49 张无烟火图的误报从 5 张降至 0 张，唯一标注火焰由旧模型命中、新模型漏检。两个测试子集的烟雾标注数量为 0，训练集有 1 张烟雾原图。

### 8. 山西安全帽标注转换与模型重训

- 在 91 将 `data/shanxi/labelme_hardhat` 的 309 张标注图按指南第 6 步转换至 `data/dataset/hardhat_shanxi`，类别顺序为 `person,hardhat,vest,no_hardhat,no_vest`。按原视频分出 201 张训练、54 张验证和 54 张测试，保留预先指定的两段测试视频。
- SCJJ 既有验证集按源视频拆为验证和测试。源视频内距离既有评估图不足 12 秒的 27 张旧训练图从合并清单中排除。混合训练包含 2,561 张旧图和 201 张现场图，一般现场图列 7 次，40 张能与人工框对应的已确认蓝白帽图列 8 次，共 4,008 条，现场占比 36.1%。验证 399 张，测试 394 张。通过 Ultralytics 实际加载计数、集合间哈希和现场视频隔离检查。
- 使用官方 `weights/pretrained/yolov8s.pt` 初始化，输入 640，batch 48，AdamW 初始学习率 0.001。在查看模型预测前复核现场独立测试集的 103 个安全帽框，确认 21 顶蓝帽和 32 顶白帽。训练记录及复核清单保存在 `output/hardhat-shanxi-20261124.Dx4Flc`。
- 完成 60 轮训练。依据验证组的蓝白帽检出、真实未戴帽召回以及旧数据头部召回选出 `epoch15.pt`，发布为 `weights/train/hardhat_shanxi/hardhat_shanxi_detect_cls5_yolov8s_640.pt`，并生成配置和 `training_report.json`。发布文件 SHA-256 为 `90599dedd1b65e6c89e7baea77b2bf2c077a530128ce739154c70364eddce7b19`，重新加载复测与报告一致。
- 置信度 0.45 时，山西独立测试集的蓝帽检出从 9/21 到 19/21，白帽从 6/32 到 27/32，全部安全帽由 24/103 到 69/103。戴帽被报为未戴帽由 27 降至 0，两个真实未戴帽框由旧模型命中、新模型均漏检。混合测试 mAP50 从 0.928 到 0.934，mAP50–95 从 0.726 到 0.673。复用步骤见指南第 6.4 节，脚本和指南已同步到 91。

### 9. 山西安全帽定位精度与未戴帽召回复核

#### 微调对照

- 上轮发布权重在混合测试集上的 mAP50–95 为 67.27%，现场评估在置信度 0.45、匹配 IoU 0.50 下命中蓝帽 19/21、白帽 27/32，命中真实未戴帽 0/2。山西训练集只有 6 张含真实未戴帽的图像。
- 在 91 的 `cdkyvison-cdky` 容器用上轮训练后期的 YOLOv8s `best.pt` 初始化两个分支。两组各训练 14 轮，使用 640 输入、AdamW、`lr0=0.0002`、`box=8.5`、`dfl=1.75`，关闭 Mosaic 和 MixUp，并缩小尺度、平移与颜色扰动。
- 对照组使用原始训练清单。加权组用 `scripts/training/rebalance_hardhat_shanxi.py` 在固定的 4,008 个训练条目中，将真实未戴帽图像的抽样次数从 42 增至 138，已复核蓝白帽样本的抽样次数为 320。验证集、测试集和两组训练图像的身份一致。
- 第三组沿用对照组的数据、超参和 14 轮训练，只将初始化换成原 SCJJ `ep86`。验证集选出 `last.pt`，混合 mAP50–95 为 77.45%，在 0.45 置信度下命中蓝帽 5/5、白帽 7/7、真实未戴帽 6/9，戴帽误报数为 0。
- 用 `scripts/training/evaluate_hardhat_refinement.py` 比较原发布权重、各微调起点和训练检查点。验证组先约束蓝白帽检出、戴帽误报、总戴帽命中和旧数据头部召回。真实未戴帽召回允许比验证集最佳者少命中 1 个框，再按混合验证集 mAP50–95 选模。用于复测的 394 张混合测试图来自上一轮，包含 54 张山西现场图。

#### 原测试集复测

| 权重 | 混合 mAP50–95 | 山西蓝帽 | 山西白帽 | 真实未戴帽 | 戴帽报未戴帽 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 原 SCJJ | 72.63% | 9/21 | 6/32 | 2/2 | 27 |
| 山西上轮发布权重 | 67.27% | 19/21 | 27/32 | 0/2 | 0 |
| 上轮后期 `best.pt` | 73.22% | 18/21 | 27/32 | 0/2 | 0 |
| 原清单微调 `epoch12.pt` | 73.67% | 18/21 | 24/32 | 0/2 | 0 |
| 现场未戴帽加权 `epoch2.pt` | 72.45% | 17/21 | 17/32 | 0/2 | 4 |
| 原 SCJJ 热启动 `last.pt` | 74.08% | 17/21 | 26/32 | 0/2 | 0 |

- 表中现场指标的置信度为 0.45，匹配 IoU 为 0.50。原清单微调 `epoch12.pt` 由验证集选出，权重及报告位于 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/weights/train/hardhat_shanxi_refined`。与初始化相比，原清单微调的混合测试 mAP50–95 高 0.45 个百分点，白帽少命中 3 个框。现场未戴帽加权组出现更多现场戴帽误报。
- 原 SCJJ 热启动组的混合测试 mAP50 为 94.72%，mAP50–95 较山西上轮发布权重提高 6.81 个百分点。标签为 `no_hardhat` 的混合测试 AP50–95 从 59.75% 提升到 64.90%，两例现场真实未戴帽仍漏检。0.55 置信度下现场蓝帽命中 17/21，白帽 23/32。板端效果待实测。
- 热启动候选、配置和完整报告位于 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/weights/train/hardhat_shanxi_scjj_warmstart`。候选文件为 `hardhat_shanxi_refined_detect_cls5_yolov8s_640.pt`，SHA-256 为 `24874d6c2d2820da564579455446cf82a8d4b4d192691c9e859fcc1c7e797770a`。两种导出候选均重新加载并复跑 394 张回归图，显示的类别计数、颜色计数及戴帽误报与报告一致。
- 真实未戴帽测试框来自同一段视频，按 640 输入缩放后短边均约 6.5 像素。原 SCJJ 对两个框的置信度分别约为 0.61、0.54，山西上轮权重和原清单微调权重在 0.005 置信度下均无 IoU ≥ 0.50 的未戴帽框。现场训练集的 6 个未戴帽框中只有 2 个短边小于 8 像素。
- 同一 YOLOv8s 训练轨迹上，对上轮发布权重和两个后期权重做了 25%、50%、75% 三档插值。六个插值权重均未通过 0.55 置信度下的真实未戴帽召回约束。现场验证组上以 640、800、960 输入复测，原清单微调组的真实未戴帽分别命中 6/9、2/9、3/9。更高分辨率多命中了部分戴帽框，真实未戴帽召回未改善。

#### 现场补标样本

- 从 7 段训练视频的 686 张历史 `no_hardhat` 触发图筛到 75 张候选，去掉与既有标注重复或处于已标注帧前后 5 秒内的图像，并做时间间隔采样。查看头部和上半身后整理 13 张五类 LabelMe 预标注到 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/data/shanxi/labelme_hardhat_refine_review`。其中有 7 张疑似真实未戴帽、3 张白帽误报、2 张红帽误报和 1 张佩戴状态待核验。逐张核对整图标注后可加入训练组。
- 后续优先补不同视频、点位和人员轨迹中的远景真未戴帽，以及弱光蓝帽、反光白帽。抽样时统计 640 输入上短边小于 8 像素和 8 至 16 像素的头框数量，按原视频和人员轨迹给新数据分组，另留包含真实未戴帽的现场视频进行独立评估。

### 10. 山西烟火与安全帽 RK3588 模型包发布

- 在 91 的训练容器用现有 `platforms/rk3588/quantize/convert_train_pt_to_rknn.sh` 导出 ONNX 并量化为 RK3588 INT8。使用项目固定的 RKNN Toolkit2 2.3.2。每个模型从训练集选用 128 张旧图、72 张山西图进行校准，并按板端等比缩放和填充值 114 预处理。烟火输入为 512×512，安全帽输入为 640×640，均保留三尺度的 6 路框和分类输出。
- 用 `tools/model_pkg.py single` 加密打包。烟火使用 `fire_shanxi` 优化权重，事件目标为 `fire`、`smoke`。安全帽使用 `hardhat_shanxi_scjj_warmstart` 优化权重，保留五类，输出过滤为 `hardhat`、`no_hardhat`，事件目标为 `no_hardhat`。
- 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/weights/rk3588/fire-detection` 新增 `fire_detection_rk3588_1_3.pkg`，SHA-256 为 `6971cdcc7bbf1672d9198a706fda0503bba2b9d73d81e1627cabfacf9420fa5c`。同根目录的 `hardhat-detection` 新增 `hardhat_detection_rk3588_1_6.pkg`，SHA-256 为 `becee4ac1b3128cbcf16e218bc946f93df2667bd1b41d35ca73c9818215f1995`。旧烟火 `1_2` 和旧安全帽 `1_5` 包及两目录原有配置、裸 RKNN 的发布前后哈希一致。本地工程中的同名事件目录已同步两个新包。
- 在 79 的 RK3588 板使用板上 `edgeDeploy` 和 RKNN Runtime 2.3.0 直接加载加密包。烟火 7 张、安全帽 8 张均完成推理，旧包也通过同批样图。现场抽测仍复现 1 例火焰和 2 例未戴帽漏检。新包已存入板端 `/home/firefly/workspace/test/weights/rk3588` 下对应事件目录，并核对 SHA-256。
- 量化与验包记录位于 91 的 `/home/cdky/workspace/gitlab/vision-pipeline/output/rk3588-shanxi-20261124.ghvdhU`。板端推理日志位于 `/home/firefly/workspace/test/rk3588-shanxi-20261124.AHxyYV`。

### 11. 烟火事件时空确认与 RK3588 67 板验证

#### 事件规则

- `media_agent` 的 `algorithm/eventEdge` 为 `fire-detection` 新增 `smoke_fire` 判定类型。火焰和烟雾分别按摄像头、类别和区域关联检测框，使用有效帧数、命中比例、时间跨度和最大命中间隔确认。同一区域持续事件只报一次，独立位置可单独触发。同一区域高度重叠的烟火共用告警生命周期，两类证据各自累计。
- 随安装交付的 `config/Event.yaml` 中，火焰默认确认置信度为 0.55，在 2.2 秒窗口内至少命中 4 帧，首末命中跨度至少 650 毫秒。烟雾为 0.50，在 3.2 秒窗口内至少命中 5 帧，跨度至少 1.2 秒。两类命中比例均至少 60%。确认后用较低阈值维持事件，持续失去证据才解除。规则使用检测框、置信度和时间。
- `media_agent` 将解码帧的 PTS 时间、包到达时间和解码代次接入烟火事件。重复时间戳不累计，重连、明显回退或时钟切换时重置烟火证据。旧事件库入口和其他事件的计时方式继续兼容。使用自定义 `Event.yaml` 的设备需要将 `fire-detection` 改用 `smoke_fire` 配置才启用新规则。

#### 构建与部署

- 在 92 的 SDK 202606 容器，用隔离源码执行 `./scripts/build.sh --target aarch64 --jobs 8 --install --cmake-arg -DBUILD_TEST=ON`。首次增量构建因同步包保留源文件时间，复用了依赖旧 `FrameBundle` 布局的对象，导致 67 板首轮 RTSP 解码崩溃。移出该构建和交付目录后，重新解包并从空构建目录编译，核对了解码、事件入口和流水线重新编译。
- 最终交付目录为 92 的 `/home/cdky/workspace/github/cross-proj/outputs/rk3588-smoke-fire-20261124/`，包含安装目录、压缩包、构建日志和校验清单。主程序 SHA-256 为 `5f1ff3654a4a1c80cc0b0315c65ccc41ff8bb5f796ef9db04a035f88e1f5eda3`。67 板在 `/home/linaro/workspace/fire-event-20261124.BlmkTg/install/` 使用已配备的兼容动态加载器和独立 IPC socket 验证。压缩包、主程序、事件库、事件配置和测试程序哈希均通过校验。
- 板端明确加载 91 新生成的 `fire_detection_rk3588_1_3.pkg` 与 `hardhat_detection_rk3588_1_6.pkg`，两包哈希和量化发布记录一致。aarch64 的 `event_api_test --smoke-fire-only` 与完整 `event_api_test` 均通过，覆盖跨位置误累计、烟火独立触发、不同火点、重复帧、断流、命中比例、重复告警和区域合并。

#### 67 板 RTSP 对照

- 使用 IPC 11200 和同一路 1280×720 RTSP，烟火与安全帽两个新包同时加载，任务阈值均为 0.2。有效用例的平台心跳均为 1 路成功，稳定推理为 17.0～18.0 FPS。无火的 `hat2.mp4` 片段观察 18 秒，烟火误报从 1 次降至 0 次，旧规则误报框置信度为 0.356。场地干扰片段的两版烟火上报均为 0 次。
- 用量化验包的有标签样图循环成流，持续火焰在 14 秒内由 3 次上报降至 1 次，首报置信度约 0.890。仅烟雾用例收到 1 次 `smoke` 告警，置信度 0.813。未戴安全帽用例收到 1 次 `hardhat-detection` 告警，目标为 `no_hardhat`，置信度 0.903。
- 山西标注火焰、山西标注烟雾及 `fire_person.mp4` 大火片段在两版中均未产生烟火告警。循环样图验证了推理到 IPC 的阳性链路，现场片段结果仍需纳入召回评估。
- 测试程序和推流均退出，67 的 `media-agent.service` 仍为 `active`，主进程 PID 为 632603。测试明细和原始日志保存在 `outputs/rk3588-smoke-fire-20261124/board-67/`。

## 2026-11-23

### 1. 蓝色、白色安全帽识别问题排查与优化方案

#### 数据与模型核对

- 在 91 的 `vision-pipeline` 核对 `data/dataset/hardhat`。训练集 6,075 张，包含 7,158 个 `hat` 框和 88,218 个 `person` 框，未戴帽头部框是戴帽框的约 12.3 倍。`val` 与 `test` 的 1,506 张图片和对应标签逐文件一致。训练标签记录佩戴状态，颜色覆盖通过抽查核对。96 个随机训练戴帽框中可见蓝帽和白帽，各颜色的完整分布及其现场代表性待核对。
- 核对本地与 91 的旧权重 SHA-256 一致。`hardhat_detect_cls2_yolov8s_512.pt` 为 YOLOv8s 512，两类依次为 `hat` 和 `person`，其中 `person` 表示未戴帽的头部。解包确认 EIC7700 `hardhat-detection` 的 `1_4` 对应这套两类 512 模型，`1_5` 和 `1_8` 对应 SCJJ 五类 640 模型。SCJJ 的 `person` 表示整人，`no_hardhat` 对应未戴帽事件。RK3588 `1_1` 和 `1_2` 的旧模型 ID 1 分别映射为 `person` 和 `nohat`。现场任务以实际加载的包、运行配置和事件标签为准。

#### 离线对照

- 在 91 的 `vision-pipeline:dev` 容器使用 Ultralytics 8.3.203 对同一批 685 张 SCJJ 历史验证图片运行两个 PT。旧两类模型使用 512，SCJJ `ep86` 使用 640。固定置信度 0.55、NMS IoU 0.45，按佩戴状态分别以 IoU ≥ 0.5 进行一对一匹配。戴帽框召回为 `367/786` 和 `727/786`，未戴帽头部召回为 `104/674` 和 `534/674`。同口径下，戴帽真值框匹配到了 `0` 和 `9` 个未戴帽预测。该批图片也是 SCJJ 的历史验证集，随机抽查的 120 个戴帽框以黄帽为主，蓝帽、白帽现场误报率待专项复测。

#### 同尺寸 PT 验证

- 在同一 91 容器读取两个数据集原有的 `val.txt`。`hardhat/val` 有 1,506 张图、1,889 个戴帽框和 23,296 个未戴帽头部框。`scjj/val` 有 685 张图、786 个戴帽框和 674 个未戴帽头部框。评估统一为戴帽和未戴帽头部两类。旧模型使用 ID 0/1，SCJJ 使用 ID 1/3。
- 两个 PT 分别以 512 和 640 方形输入完整跑两套验证集。Ultralytics 推理固定候选置信度 0.001、分类别 NMS IoU 0.45、每图最多输出 300 框。复用 `evaluation/yolov8_det_quantization/evaluate.py` 计算 COCO AP 和置信度 0.55、匹配 IoU 0.5 的工作点指标。

| 验证集 | 输入尺寸 | `hardhat` mAP50 / mAP50–95 | `scjj` mAP50 / mAP50–95 |
| --- | ---: | ---: | ---: |
| `scjj/val` | 512 | 45.54% / 20.48% | 90.11% / 61.45% |
| `scjj/val` | 640 | 64.98% / 31.57% | 94.27% / 68.71% |
| `hardhat/val` | 512 | 93.95% / 67.38% | 25.77% / 12.87% |
| `hardhat/val` | 640 | 95.61% / 68.99% | 25.16% / 11.94% |

- `scjj/val` 在 640、置信度 0.55 时，旧模型和 SCJJ 的戴帽召回分别为 66.67%（524/786）和 92.62%（728/786），未戴帽召回分别为 31.60%（213/674）和 79.67%（537/674），未戴帽精确率分别为 99.53%（213/214）和 97.11%（537/553）。
- 两个输入尺寸下，SCJJ 在 `scjj/val` 领先，旧模型在 `hardhat/val` 领先。当前类似 SCJJ 的工业现场优先以 SCJJ 为基线。两套验证集各自来自相应的训练数据体系，现场泛化及蓝帽、白帽告警表现仍需独立视频验收。

#### 优化与验收方案

- 用实际报警视频和同机位正常视频补标蓝帽、白帽、其他颜色及真未戴帽样本，优先覆盖远距离、反光、背光、遮挡和普通帽子等易混淆目标。按摄像头、视频片段和人员轨迹去重分组，留出独立测试集。颜色用于采样和评估，佩戴状态沿用相应模型的类别与标注框定义。
- 在新数据版本上复用实际部署模型的权重和输入尺寸做微调，与旧权重同集比较。EIC7700 可用现有 SCJJ `1_8` 作为候选基线，训练对应的 SCJJ PT 时同时保留反光衣等原有五类样本。旧两类包先以对应的 YOLOv8s PT 做 512 对照，远距离小框召回仍不足时再评估同数据的 640 方案和板端吞吐。
- 用同一批原始帧逐层比对 PT、量化包和 `media_agent` 告警，核对颜色通道、缩放补边、类别 ID、阈值及事件触发。校准图片从训练集选取，覆盖目标颜色、照明和目标尺寸。以蓝帽和白帽各自的戴帽召回、戴帽人员误报率、真未戴帽事件召回及板端延迟验收。本次完成数据、包和 PT 离线对照。新模型训练、重新量化及现场板端验证待专项样本齐备后进行。

## 2026-11-19

### 1. P550 RISC-V sysroot 挂载失败修复

#### 根因与修改

- 在 92 服务器的 SDK 202606 容器内复现 `./scripts/riscv_env_setup.sh /workspace P550 setup` 报错 `ext4 root partition not found in /dev/loop26`。宿主机重启后，P550 输出目录的 `.cross_proj_loop` 仍记录 `/dev/loop26`，该设备编号已被宿主机的 Snap 镜像复用。旧脚本只检查 loop 是否已分配，导致在错误的设备上查找根分区。
- `scripts/chroot_mount.sh` 通过 `losetup --associated` 核对缓存编号是否仍关联当前 `.img`。缓存失效时重新分配 loop 并更新记录。清理由同一校验确认可卸载的 loop，并移除过期记录。同一输出目录的磁盘镜像挂载和卸载共用目录锁。写入记录失败时释放刚分配的 loop。

#### 验证

- 本地和 92 的 `/home/cdky/workspace/github/cross-proj` 均已应用修复。默认 `cross-proj-cdky` 容器中原命令成功，重复执行复用同一个 loop。实际根分区和 EFI 分区分别挂载为 ext4 和 vfat，`/opt/riscv/sysroot` 中可读取 RISC-V 的 `crt1.o`，原 `/dev/loop26` 仍关联宿主机 Snap 镜像。
- 使用隔离挂载命名空间和临时镜像验证过期记录清理、并发挂载复用、正确卸载 SDK loop，以及 SDK 202507 的独立 root/boot ext4 挂载和清理。
- 在 92 容器中以 `./scripts/build.sh --target riscv64 --jobs 8 --install` 完成 `media-agent`、`algorithm`（加 `--build-tests`）和 `pipeline_20260630` 的构建安装，三者均退出 0。主程序、推理共享库、推理测试程序和 `espl_launch` 均通过 RISC-V ELF 检查。产物位于各工程的 `build-riscv64/install`，构建日志位于 92 的 `/home/cdky/workspace/github/cross-proj/tmp/riscv-p550-setup-20261119.cRTOIo/`。

## 2026-11-18

### 1. RK3588 YOLOv8 Pose 接入 media_agent 事件判断

#### 代码修改

- `media_agent` 在格式化检测结果时记录原始结果索引。事件步骤通过该索引读取 RK3588 的 `landmarks` 或 EIC7700 的 `pose_keypoints`，将完整 COCO-17 的归一化坐标、逐点置信度及目标跟踪 ID 交给 `event_object_t`。检测框重叠、无效框被过滤时，关键点仍对应原始目标。事件继续使用 EventEdge 自身的时间基准，避免 RTSP 相对 PTS 从零起步或重新计时影响告警。
- `edgeDeploy` 对同一姿态模型引擎的多任务绑定合并通过筛选的结果，每个目标只送入跟踪和事件模块一次。各绑定继续使用自己的类别和置信度筛选。
- aarch64 工具链将 RK3588 sysroot 中的目标 `protoc` ELF 交给 `FindProtobuf.cmake` 校验，再由后者生成 QEMU 执行包装。

#### 模型包与任务配置

- 在 92 服务器使用 `edgeDeploy/tools/model_pkg.py single` 打包仓库自带的 `yolov8s_pose_rk3588_i8.json` 和同名 RKNN 模型。包保留示例配置的 640×640 输入、`person` 类别、0.5 置信度阈值和 0.4 IoU 阈值。两套 C++ 包解析器均通过读取校验，解包载荷与原始 RKNN 逐字节一致。
- 本地和 92 上的模型包相对路径为 `outputs/rk3588-pose-20261118/models/yolov8s_pose_rk3588_i8.pkg`。SHA-256 为 `5657c92147186e8207dbde5b2e0b6716a3575b63686540a5e70c596a635f30f5`。
- 平台任务的 `model_config_name` 使用该包的板端绝对路径，`model_scenario_code` 使用 `Event.yaml` 中的 `people-falling`、`abnormal-posture`、`fight-detection`、`help-gesture`、`posture-state`、`prolonged-lying` 或 `dangerous-zone-posture`。危险区域任务需要有效 ROI。91 的模拟服务内置映射指向 EIC7700 包路径，RK3588 模拟任务需指定对应模型包。

#### 构建与验证

- 在 92 服务器的 SDK `202606` 容器内使用隔离源码目录，执行 `./scripts/build.sh --target aarch64 --type Release --jobs 8 --install`。全量构建和事件时间修正后的增量构建均退出 0。最终安装目录为 `/home/cdky/workspace/github/cross-proj/outputs/rk3588-pose-20261118/install`，构建日志 `build.log` 和 `rebuild.log` 位于 `/home/cdky/workspace/github/cross-proj/tmp/rk3588-pose-20261118-verify.QvEWfG/`。
- 主程序和 20 个共享库均为 AArch64 ELF，24 个相对符号链接均能在安装目录内解析。QEMU 核对主程序动态依赖并成功执行 `media_agent --version`，输出 `2.19.0`。安装的 `config/Event.yaml` 包含七个已启用的姿态事件。
- 使用合成推理结果，验证两套平台头文件下的格式化、跟踪和事件输入。覆盖重叠目标、无效检测被过滤、五点人脸、COCO-17 顺序与置信度、跟踪 ID 和空帧。另以 QEMU 运行构建后的 `libedgeDeploy.so`，加载交付的加密模型包并模拟 NPU 输出。交换两个任务的 0.8 与 0.5 阈值顺序后，每帧仍只调用一次推理，两个满足阈值的检测各输出一次。
- 在 Linux 容器中用实际 `libcdky_event`、`Event.yaml` 和交付的模型包验证 `help-gesture`。合成站立姿态和未达到持续时长的举手均无告警，持续举手约 1.1 秒后产生告警，后续帧通过去重。
- 主程序 SHA-256 为 `255b1f5296b8f508b1b93d5679adb75fdbb0dd15796633f9e9d1703fdeef5ab2`。
- 安装产物和模型包已保留在交叉编译服务器。67 板上的 NPU 推理、模拟平台任务下发及告警验证见同日第 2 项。

### 2. RK3588 67 板人员摔倒端到端测试

#### 测试环境

- 在 `192.168.88.67` 核对 `/home/linaro/workspace/rk3588-pose-20261118/` 下的 `media_agent` 及 `yolov8s_pose_rk3588_i8.pkg`，哈希与交付产物一致。板端为 Ubuntu 20.04、glibc 2.31，直接运行基于 Ubuntu 22.04 构建的产物缺少所需的 GLIBC 和 GLIBCXX 符号。测试通过同一 SDK 的 glibc 2.35 动态加载器和运行库在隔离目录启动，`media_agent --version` 输出 `2.19.0`。
- 按用户要求停止 `media-agent.service`。在同一板端目录的 `fall-test-20261118.Ps14c9/` 中，以独立 Unix socket 用模拟平台下发 `people-falling`，使用交付的 `Event.yaml` 和模型包，任务阈值 0.5。输入和回推使用 91 的独立测试流名。
- 正样本取自 GMDCSA24 的 `Subject 1/Fall/07.mp4`，在原始动作前加入 3 秒站立预播。正样本 8.16 秒，站立对照使用同场景的站立首帧。两段流均为 1280×720、25 FPS、H.264 Constrained Baseline、无 B 帧。 [GMDCSA24 数据集](https://doi.org/10.5281/zenodo.13354453)

#### 验证结果

- 完整回推配置下，正样本 33 秒观测窗口内，模拟平台收到配置成功应答和 4 条 `people-falling` 告警。告警约每 8.16 秒出现一次，与正样本循环周期相符，目标为 `person`，置信度约 0.899。EventEdge 日志包含对应的 `behavior=fall`、`posture=lying` 判定。站立对照 20 秒观测窗口内收到配置成功应答和 0 条告警，持续有人员推理结果。
- 两组完整测试的平台心跳均为 1 路成功、0 路失败。稳态拉流、解码和回推约 25 帧每秒，推理约 23 帧每秒。RKNPU 驱动为 `v0.9.8`，正样本运行期间采样 Core0 负载为 76%，测试退出后恢复至 0%。
- 试验程序、模拟平台和输入推流均已退出。原 `media-agent.service` 处于 `inactive`，`MainPID=0`。本地日志保存在 `outputs/rk3588-pose-20261118/board-67-fall/`，其中 `positive-rtsp.platform.jsonl` 和 `standing.platform.jsonl` 分别保留正样本及站立对照的配置应答、心跳和告警记录。

### 3. RK3588 IPC 协议 11200 交付构建

- 真实平台消息标记为 `11200`，早先交付的 RK3588 二进制在 IPC 入口要求 `11400`。本次在独立构建目录复用已通过 67 板摔倒测试的源码，采用 92 常规源码中的 `version.proto`。消息字段布局采用 92 当前的 `media-agent.proto`，其内容与上次构建一致。
- 在 92 的 SDK `202606` 容器执行 `./scripts/build.sh --target aarch64 --type Release --jobs 8 --install`，全量构建与安装成功。生成的 `version.pb.h` 中 `PROTO_VERSION_CURRENT = 11200`。安装产物通过 AArch64 ELF、依赖解析与 QEMU `--version` 检查。
- 在 QEMU 中用独立 Unix socket 验证真实进程的 IPC。发送 `11200` 的空流配置成功，ACK 与随后心跳均使用 `11200`，另验证 `11400` 配置在任务分发前被拒绝。67 板的真实平台联调待验证。
- 安装目录为 `/home/cdky/workspace/github/cross-proj/outputs/rk3588-pose-20261118-11200/install`。主程序 SHA-256 为 `d667e764a31367bedd3d42558277b134dba59572c6f3a895235079cb843ac7ad`。`build.log`、`elf-check.log` 和 `ipc-smoke.log` 位于 `/home/cdky/workspace/github/cross-proj/tmp/rk3588-pose-20261118-11200.Tx5je1/`。

## 2026-09-21

### 1. media_agent 及 algorithm 多模型路由与可选跟踪 V2 架构设计

#### 问题与决策

- 根据当前 `AlgoDetector -> EdgeInfer -> FmtInferPostStep -> TrackPostStep -> EventPostStep` 代码链路完成 V2 架构设计。确认 `EdgeInfer` 内部已产生带 `model_key/source_aliases` 的类型化 `ModelResult`，但旧 `object_result` 兼容转换与上层扁平化会丢失模型来源，导致多模型同名标签进入同一跟踪器并被广播给全部事件。
- 新设计引入类型化 `ChannelGraph`、`ObservationStreamKey`、`TrackDomainKey` 和 `EventInstanceKey`。默认按“通道 + 图版本 + 模型观测流 + 跟踪配置”隔离跟踪域；只有显式配置 `LabelMap + Fusion` 才允许跨模型共跟踪。
- 跟踪改为可选图节点，支持按模型/标签/事件配置 `disabled/selected_labels/all_detections`。车牌 OCR、人脸识别、分类等链路可不创建通用 tracker；如需防重，使用业务键去重或专用 association。
- 事件改为强类型输入端口，只消费显式绑定的 raw/tracked/recognized/joined 结果；同模型同跟踪配置的多事件可共享 tracker，但事件状态按 `event_id` 隔离。

#### 文档与验证边界

- 新增 `docs/媒体代理及算法模块目标架构设计V2.md`，包含责任边界、强制约束、图节点、跟踪/事件域、兼容配置编译、C++ 接口草案、异常语义、可观测性、分阶段迁移、测试与验收标准。
- 新增 `outputs/architecture/media_agent_algorithm_architecture_v2_20260921_rev2.pptx`，将 V2 设计重组为 16 页架构评审演示文件。总体架构、跟踪域隔离、事件输入、无跟踪级联、热更新和迁移路线均使用可编辑的 PowerPoint 图形和连接线，验收矩阵使用原生表格。
- PPTX 已通过包完整性、16:9 布局、标题与文本适配、微软雅黑字体策略、原生表格和一次 Artifact Tool 回导校验，并逐页渲染检查。
- 本次交付物只涉及架构文档、架构评审 PPTX 和统一更新日志，未修改 media_agent、algorithm、edgeDeploy 或平台协议代码，因此不执行交叉编译和板端测试。

## 2026-09-20

### 1. RK3588 官方 SDK aarch64 交叉编译环境

#### 环境与工程修改

- 容器入口统一回 `docker/`：删除 `rk3588-sdk` 内的独立 Dockerfile、`.dockerignore` 和 `container.sh`，`docker/docker.sh start` 现在创建单一 `cross-proj-<user>` 容器，同时暴露 RISC-V 工具链和瑞芯微 aarch64 工具链。默认 `SDK_VERSION=202606`；`SDK_VERSION=202507` 映射到 `eswin-sdk-20250730` 并在同一容器上重建环境，aarch64 能力保持可用。
- `rk3588-sdk/scripts` 从 13 个脚本精简为 `setup-toolchain.sh`、`board-protoc.sh`、`run-media-agent-build.sh` 和 `run-media-agent-package.sh`；删除密码读取、目录传输、板端验证、独立容器及 RagFlow 管理脚本。根目录 `README.md` 和新建的 `run.md` 统一记录 RISC-V `.ext4`/`.img` 挂载、chroot 扩展、RK3588 rootfs 的等价实现和 media-agent 双架构构建方式；删除 `rk3588-sdk/README.md`、`rk3588-sdk/run.md` 和旧 `run.readme`。
- `rk3588-sdk/` 集中保存官方 SDK GCC 10.3.1、79 板 Ubuntu 22.04 编译 sysroot、ARM 平台依赖和编译入口；容器由根目录 `docker/` 统一提供。SDK 工具链固定提交 `adbb295a970c4b39dc487c95226fe84d2c460072`，两套编译器在统一容器中分别报告 `aarch64-none-linux-gnu` 和 `riscv64-unknown-linux-gnu`。
- 79 板为 Ubuntu 22.04.5、aarch64、glibc 2.35。92 对板端开发头文件和库只读同步到 `rk3588-sdk/sysroot`，algorithm 的 `arm/ubuntu22.04` 预编译依赖同步到 `rk3588-sdk/algorithm-thirdparty`；未生成或挂载系统镜像。板端 protobuf 3.12.4 由 QEMU 调用同版本 `protoc`；链接使用板端 `libstdc++.so.6` 以满足 `GLIBCXX_3.4.29`。
- `media-agent` 的 aarch64 CMake toolchain 按 `RK3588_SDK_ROOT` 选择 SDK GCC、板端 sysroot、Ubuntu 22.04 algorithm 依赖和多架构头文件；未设置时保留原发行版交叉编译默认值。Debian 打包入口也以 8 并发通过，但本任务交付物是 `build-aarch64/install` 目录，不使用 `.deb`。RISC-V 分支未修改。

#### 验证状态

- 默认 `./docker/docker.sh start` 已在 92 重建统一容器，容器内 `SDK_VERSION=202606`，两套编译器分别报告 `riscv64-unknown-linux-gnu` 和 `aarch64-none-linux-gnu`，目标 `protoc` 为 3.12.4。`SDK_VERSION=202507 ./docker/docker.sh start` 已验证同一容器切换为内部版本 `20250730`，两套编译器仍同时可用；验证后恢复默认 202606。
- 查明 `libcdky_event.so` 约 60 MiB、`libcdky_track.so` 约 24 MiB 的主要原因是 `build.sh` 实际默认使用 `RelWithDebInfo`，安装库包含完整 DWARF 调试信息且未 strip。临时副本执行 `--strip-debug` 后分别约 1.4 MiB、722 KiB。将脚本默认值修正为帮助文本声明的 `Release` 后，在统一容器以 `--jobs 8 --clean --install` 完整构建成功；最终两库分别为 1,414,056 和 741,032 bytes，SHA-256 为 `10d283179ec7661c91afaa8e2a26ffc252ab5d404e781c7cb59280715739b6c7`、`f8265f97680438f9344d5e4ae83cd9d150ef7fbcb764d060c1ebccf78e34960e`。
- 92 总内存约 14 GiB。16 并发曾触及 10 GiB 容器限额后中止；后续统一使用 8 并发，并在编译窗口按根目录 `run.md` 记录的 Compose 命令暂停、恢复 RagFlow。`build-aarch64/install` 最初为 254 MiB，含 21 个 AArch64 ELF；主程序 SHA-256 为 `b461855da9f88e9b6f64399615d236f4faae95c6fb83f3d032927f7b2dac4e19`。
- `./scripts/package_deb.sh --target aarch64 --jobs 8 --install` 也通过，用于验证工程原有打包入口；生成的 `.deb` 曾在 79 的测试目录临时解包检查，未安装，随后清理。实际交付使用 rsync 将整个安装目录复制至 79 的 `/home/firefly/workspace/test/install`。
- 79 上核对主程序 SHA-256 一致，24 个符号链接全部可解析且留在安装目录内，21 个 AArch64 ELF 的 `ldd` 依赖均无缺失，主程序解释器为 `/lib/ld-linux-aarch64.so.1`。本次只检查文件和动态链接，不运行新程序；原 `/opt/media_agent/media_agent` 仍在运行，未停止或替换。
- 完整复现步骤、RagFlow 停止与恢复流程、`.deb` 的构建和后续部署边界，以及两种架构 rootfs 的镜像、挂载和 chroot 流程统一见根目录 `run.md`。79 已有运行中的 `/opt/media_agent`；`.deb` 的维护脚本可能停止服务、删除旧安装目录并启动新服务，故本次不执行正式安装或升级。RagFlow 五项服务已恢复，四项带健康检查的服务均为 healthy；本次没有执行 RK3588 镜像生成、挂载、chroot 或刷机。

## 2026-09-15

### 1. SCJJ EIC7700 完整 INT8 算子量化、评估与打包

#### 量化配置与工具链

- 在 91 服务器 `/home/cdky/workspace/gitlab/vision-pipeline` 固定使用 `scjj_detect_cls5_yolov8s_ep86_p09559_map5009675_map509507598_20260902_190437_640.pt`，训练/验证集分别为 2588/685 张，量化校准和分析分别使用 200/20 张训练图片。
- `vision-pipeline/configs/eic7700_pipeline.json` 的 SCJJ 配置改为 `quantized_dtype=int8`、`output_dtype=int16`，且 `nodes_i8/nodes_i16/nodes_fp16` 均为空。所有可量化算子使用 INT8，三个 YOLOv8 检测输出仅为兼容当前 `ES_AK_DSP_DetectionOut` ABI 保持 INT16。
- `vision-pipeline/scripts/eic7700/quantize.sh` 增加 `output_dtype`、`nodes_i16`、`nodes_fp16` 的校验与透传，并修复空节点列表在 shell 字段解析时的位置保持问题。部署文档新增全局精度、按 ONNX 节点覆盖和输出精度的优先级及示例，明确混合量化配置为全局 INT16、`/model.0/conv/Conv` INT8、三个输出 INT16。
- 额外验证严格的 `quantized_dtype=int8, output_dtype=int8`：EsQuant 和 EsAAC 均成功，板端 NPU-only 达 40.919 FPS；统一流水线随后按预期拒绝 INT8 三输出的 DetectionOut ABI。因此 `1_7` 只保留为研究对照，不能作为当前 algorithm 部署包。

#### 可部署包与精度评估

- 最终生成并检查通过模型级包 `weights/eic7700/scjj/scjj_detect_eic7700_1_8.pkg`，SHA-256 为 `2786e5c1244f396739054a53821c57731c56b950133c57835667e966a0572d6e`；包内 `.model` 和量化表 SHA-256 分别为 `aed445e936db00be75031f4e1e0e26ae0df8439dfc3437a7e8f2500ac1376c98`、`d2fd0fe0a94fe0ec71880607bff9ec9440c4a6b0b03a8d0740b15bf08f3a688e`。量化评估阶段只生成模型级包，未生成或覆盖平台事件包。
- PT 与 EIC7700 使用完全相同的 685 张验证图片及 `confidence=0.001, iou=0.7, max_det/topk=300` 导出条件。PT/板端 mAP50-95 为 `0.729074/0.709784`，差值 `-0.019290`；mAP50 为 `0.950991/0.946465`。固定阈值 0.55 的 F1 为 `0.941680/0.940195`，同类框保留率 `98.523%`、平均 IoU `0.952291`。
- 默认阈值扫描点中，PT 与板端最佳 F1 均位于 0.30，分别为 `0.946965/0.944664`；是否调整生产阈值需结合现场误报成本，不自动改动 0.55 配置。
- 评估前 127 在线 `media_agent`（PID 765813）占用全局 DSP 状态，生产库冒烟返回 `0xa014602c`；本轮未停止或重启该进程。板端全量评估使用独立目录及临时隔离构建库，在 DSP DetectionOut 初始化失败后走 CPU YOLOv8 后处理，共处理 685/685 张、退出码 0；92 临时源码改动已恢复，未覆盖板端生产 `bin/` 或 `lib/`。评估完成后的状态检查已不再看到 `media_agent` 进程，其退出不是本轮主动操作，未在未知平台任务状态下擅自拉起。正式发布前仍需在 DSP 空闲窗口补做生产库 DetectionOut 冒烟与平台任务验收。
- 完整流程、哈希、分项精度和复现边界记录于 `proj/media-agent/third_party/vision-pipeline/docs/pt_to_eic7700_deployment.md` 第 14 节；91 服务器证据目录为 `evaluation/yolov8_det_quantization/work/scjj_full_int8_20260915_145444`。

#### 官方模型输出基准与平台事件包发布

- 在 127 EIC7700 板端使用官方 NPU Runtime 读取 `pipeline_20260630/models/yolov5s_git_1x3x416x416.model`（SHA-256 `68ffdf69d5b0bf1149ffdc007248f875217f00d2ff8eba1131a1c48a307ac11b`）描述符：输入 `[1,3,416,416]` 为 INT8，三路输出 `[1,255,13,13]`、`[1,255,26,26]`、`[1,255,52,52]` 均为 INT16。该官方基准进一步确认 algorithm 可部署的检测模型应采用 INT8 量化主体、INT16 输出边界；部署文档补充了该结论及 `.model`/运行时 JSON/DetectionOut 三层验收要求。
- 部署文档扩展 `nodes_i8/nodes_i16/nodes_fp16` 节点名获取方法：按 ONNX 拓扑打印 `op_type/node.name/input/output`、筛选常见可量化算子、从 tensor 名反查生产者/消费者，并明确图输出 tensor 由 `output_dtype` 管理，不能作为节点名填入覆盖列表。
- 在 91 服务器以已评估的 SCJJ `1_8` 模型发布 `hardhat-detection_eic7700_1_8.pkg` 和 `vest-detection_eic7700_1_8.pkg`，两者大小均为 14,468,261 bytes、SHA-256 均为 `ba4a329aa83074a3c1656d86f6b9afaa231f4d95a85705cf8d8c1f552eed6081`。逐包解密校验确认完整保留 `0:person, 1:hardhat, 2:vest, 3:no_hardhat, 4:no_vest`，三路输出均为 INT16，包内模型和量化表哈希与模型级 `1_8` 包一致；未覆盖 `1_4/1_5/1_6` 历史版本。
- 本次只发布平台事件包，未部署或重启板端业务；仍需在 DSP 空闲窗口完成两个事件包的 production algorithm DetectionOut 冒烟和真实平台任务验收。

### 2. Media Agent 同事件六路推理并发修复重新部署

- 127 板端原部署在 6 路相同事件下总吞吐固定约 56 FPS、NPU 使用率约 70%。旧日志确认所有相同 pkg key 只复用一个单 worker `ModelExecutor`，且部署配置仍为 `npu_max_inflight=1`，同模型任务因此在单 lane 串行执行。
- `algorithm/eic7700Infer` 的 `ModelService` 改为按模型 key 维护最多 `npu_max_inflight` 个 executor lane；新流先创建 lane，达到上限后按最少使用者轮转复用。`EdgeInfer` 在申请 executor 前按模型 key 去重，随包 `EsInfer.yaml` 将并发上限设为 3，与 Media Agent 的三个推理线程一致；配置缺失或非法时仍回退为 1。
- 本地补丁仅同步至 92 的 `/home/cdky/workspace/github/cross-proj` 对应文件；在 SDK 202606 容器 `cross-proj-202606-cdky` 内分别执行 Algorithm `--target riscv64 --jobs 16 --install --build-tests` 和 Media Agent `--target riscv64 --jobs 16 --install`，两项构建退出码均为 0。
- 停止 127 原进程后，仅替换 `/home/ubuntu/workspace/test/media_agent` 下的主程序、`lib/libcdky_eic7700_infer.so` 和 `config/EsInfer.yaml`，未覆盖现场平台连接配置。三项 SHA-256 分别为 `f819a2e229ca4ae4d4a18262077fe2ad237194f3652b3116f90f9ba0fcb99ea8`、`e2561ae667161f2d99d3092276b910ed736d7dab3ef1142d48d82ee4a68b09ed`、`ac7fb6d440a875dadf28ea562088558fcb27e308e17fd4cc84994752f89f3a65`；旧文件备份于 `/home/ubuntu/workspace/test/backups/media_agent_before_same_model_pool_20260915_222223/`。
- 重启后平台自动恢复 6 路 hardhat 同模型任务，日志确认依次创建 3 个 lane，后 3 路均匀复用，任务状态为 `6/6/0/0`。独立 30.019 秒驱动计数窗口完成 2199 次推理，吞吐 73.253 FPS、NPU busy 92.764%；业务日志稳态 72.6～73.8 FPS，未发现推理/NPU 错误。相较原 56 FPS/约 70%，同模型串行瓶颈已解除；4～6 路继续受该模型约 75～79 FPS 的板端物理吞吐上限约束，不应按输入路数继续线性增长。

## 2026-09-14

### 1. Algorithm 测试参数核对与官方 YOLOv5s 基线入口恢复

#### Algorithm 参数结论

- 核对 `algorithm/eic7700Infer/tests/eic7700_stream_infer_test.cpp` 与 127 板端已部署程序的 `--help`：工具支持图片、图片目录、本地视频和 RTSP，参数覆盖模型选择、设备/VDEC、阈值、固定时长压测、仅预处理和硬件可视化输出。
- 当前源码的图片与流路径都会在 `EdgeInfer::init` 前解包 pkg、解析运行配置并写入临时覆盖配置，因此 `--iou-thresh` 和 `--topk` 在视频、RTSP 与图片模式下都会被接受并写入配置。实际消费取决于后处理插件：`--iou-thresh` 在 YOLOv8 DSP/CPU、YOLOv5、YOLOv26 和 Pose 后处理中生效；`--topk` 在 YOLOv8 CPU、YOLOv5、YOLOv26、Pose 和分类后处理中生效，但当前 YOLOv8 DSP DetectionOut 只读取 confidence/IoU 与 DSP 最大框数，未读取 `config.topk`，所以该组合下 `--topk` 实际不生效。`--confidence` 同时覆盖模型后处理阈值和最终结果过滤阈值。
- 127 板端 `/home/ubuntu/workspace/test/algorithm/bin/eic7700_stream_infer_test` 已显示上述参数，SHA-256 为 `841f7013de9274623996f34dd43fa7a174116d38c423c6a4d29635e63cb88d7b`。

#### Pipeline 测试入口修正

- `pipeline_20260630/case/run.md` 的无显示 infer/OD 示例与 `case/es_run_model/README.md` 的纯模型示例不再引用已删除的 `coco_detect_cls80_yolov8s_512_eic7700.model`，统一改用工程随附的 `models/yolov5s_git_1x3x416x416.model`。
- `case/od/od_headless_pressure.sh` 现在核对官方模型 SHA-256 `68ffdf69...`，匹配后自动使用 6,943,179,776 OPS/帧的稠密卷积 MAC=2 口径，并在 `summary.json` 保存模型绝对路径和哈希；非官方模型必须显式提供配套运行时 JSON，避免误用 YOLOv5s 的 416×416、BGR 和 DetectionOut 参数。
- `case/es_run_model/run_benchmark.sh` 新增官方 YOLOv5s 纯模型一键压测：执行 NPU 独占与模型哈希检查、短测、预热、正式计时和可选真实输入/输出张量核对，保存原始性能 JSON、环境与 NPU 状态并生成统一 `summary.json`；`case/run.md` 和目录 README 已补充使用方法。127 板端以工具生成输入完成 20 次短测、100 次预热和 1000 次正式计时，min/max/avg 为 4.2630/4.6660/4.2866 ms，233.2866 FPS，约 1.6198 等效 TOPS；NPU 完成计数增量 1140，与短测及正式阶段含预热的总任务数完全一致。
- 127 板端同名官方模型哈希核对一致；最终压测在无其他 NPU 进程、计数稳定的窗口执行，结果保留于板端 `/home/ubuntu/workspace/test/pipeline_20260630/result_output/es_run_model_yolov5s_416_20260914_verified/`，并同步至本地 `outputs/diagnostics/es-run-model-yolov5s-20260914/`。临时上传到 `/tmp` 的脚本已删除，业务目录未被覆盖；历史官方模型基线证据仍位于 `outputs/diagnostics/official-od-20260910/`。

### 2. Pipeline 25 路无显示 OD 的 ERROR 修复与退出问题暂缓

#### ERROR 现象、根因与已保留修复

- 127 板端执行官方 YOLOv5s 25 路无显示 OD 压测后，原结果目录
  `result_output/yolov5s_official_od_25ch` 的 `pipeline.log` 达 565 MB，应用层约有
  2,804,447 条 ERROR。其中 `ES_VDEC_SendStream failed`、上层音频/视频
  `ProcessAndTransmit error` 各约 934,815 条，19 个 VDEC 组重复报错。
- SDK 日志首先出现 `_VB_GetBlock errno 24`、`dmabuf_heap_alloc_fdflags errno=24` 和
  `SYS_MemAlloc ... Too many open files`；`0xa0036014` 按 SDK 头文件解码为
  `VDEC_ERR_FATAL=20`。板端普通用户和 `sudo` 进程的 `RLIMIT_NOFILE` 软限制均为 1024，
  25 路 VDEC 的设备 FD、DMA-BUF 和 Pipeline FD 超过该上限，这是大量 ERROR 的直接原因。
- `case/od/od_headless_pressure.sh` 现默认把进程 `nofile` 软限制提高到 65536，并按
  `1024 + streams * 128` 计算最低需求；无法达到最低值时在启动前失败。脚本同时修复长进程名
  检查，运行期定时扫描 Pipeline ERROR，发现错误立即保存 `detected_errors.txt` 并终止；
  `summary.json` 增加软/硬限制、ERROR 总数、VDEC 送流错误和 FD 耗尽错误字段。
- 提高限制后的 25 路短测完成 1501 次推理，约 220.09 FPS、NPU busy 93.38%；
  `pipeline.log` 约 7.1 KB，ERROR、`ES_VDEC_SendStream failed` 和
  `Too many open files` 均为 0。该结果证明本次用户反馈的大量 ERROR 已由 FD 限制修复。

#### 尚未解决的正常退出问题

- ERROR 消失后暴露出独立的停止阶段问题：25 路进程收到 SIGINT 后，30 秒内不能正常退出；
  将等待时间临时扩展至 80 秒仍不能退出，脚本最终发送 SIGKILL。1 路相同链路可以正常退出，
  因此该问题与 25 路并发下的 VDEC 停止路径相关，而不是模型、DetectionOut 或 FD 耗尽。
- GDB 确认主线程阻塞于 `pthread_join -> VdecElement::Wait ->
  CPipeLine::WaitForFinish`；25 个 `decoderN_get_frame` 线程均停在厂商
  `/lib/libes_vdec.so.1` 的 `ES_VDEC_GetFrame` 条件等待中。Demux 送流线程已退出，
  Queue/Infer 线程仍在等待下游 EOS。测试阶段没有 Pipeline ERROR，卡住发生在测量结束后的收尾阶段。
- 已尝试但未解决的方法包括：把停止等待从 30 秒延长到 80 秒；在取帧循环检查
  `PIPELINE_STOPPING`；调整 `StopRecvStream` 与 get-frame join 的先后顺序；销毁前有界排空并
  `ES_VDEC_ResetGrp`；把 `GetFrame` 等待参数分别改为 0 和 1；移除无显示链路未消费的 PP1；
  使用普通及异步 `pthread_cancel`；通过 GDB 单独调用 `ES_VDEC_ResetGrp`、
  `ES_VDEC_CloseFd` 和 `ES_VDEC_Deinit`。Reset/CloseFd 可返回成功但不能可靠唤醒取帧线程，
  Deinit 返回错误，线程取消在厂商调用内不生效。
- 按本次决定，正常退出问题暂缓，不再继续修改通用 VDEC 生命周期代码。后续若重启处理，
  应优先向 SDK 厂商确认 `ES_VDEC_GetFrame` 的超时/取消语义及 25 路推荐停机顺序，并以
  “25 路、无 ERROR、SIGINT 后 30 秒内退出、无残留 VDEC 组”为验收条件。

#### 回滚与恢复状态

- 所有为正常退出问题做的实验性修改均已撤销：本地和 92 服务器
  `src/elements/vdecElement/vdecElement.cpp` 恢复为原始版本，SHA-256 为
  `cbfc205e81e685bcf206ca62d2323944402a2b0dfba1064fd4a5e0e18aed5801`；92 在
  SDK_VERSION=202606 容器重新交叉编译安装成功，恢复后的 `libes_plvdec.so.1.0` SHA-256 为
  `3568f3f1191b69b75494d0b893ceecdf3cde1c7c804f47477fb51f64f1f71b94`。
- 127 板端已从部署前备份恢复同一 SHA-256 的 VDEC 库；为退出问题临时加入的 PP1 删除和
  动态 80 秒等待也已从压测脚本撤销。板端当前没有残留 `espl_launch` 或压测脚本进程。
- FD 限制、启动前资源校验、运行期 ERROR 快速失败和结果统计属于原始 ERROR 问题的正式修复，
  不在本次回滚范围内。

### 3. vehicle-parking 告警目标与按轨迹单次报警修复

#### 根因

- `vehicle_parking` 触发时只填写事件名称、描述和扩展字段，没有把当前命中车辆写入
  `EventInfo.objects`，因此 Media Agent 生成的告警缺少事件目标；`area-intrusion` 使用的
  `target_detection` 路径则会返回对应目标。
- `VehicleParkingConfig` 和工厂解析此前均未定义 `track_id_filter_enabled`，所以即使在
  `Event.yaml` 为 `vehicle-parking` 添加该字段也会被忽略。原实现还只维护一份全局在区状态，
  无法按车辆轨迹分别计时、锁存和重新布防。

#### 修改

- `vehicle_parking` 普通模式触发时返回当前命中车辆，保留其类别、置信度、边界框和
  `tracker_id`，告警目标行为与 `area-intrusion` 对齐。
- 新增 `track_id_filter_enabled` 和 `track_exit_grace_ms` 配置解析。开启过滤后，每个有效
  `tracker_id` 独立累计 `parking_time_threshold`，一次连续入区仅报警一次；明确看到同 ID
  离开 ROI 时立即重新布防，同 ID 再进入并重新满足停车时长后可再次报警。
- 区内低置信度帧不会被误判为离区；轨迹完全缺失超过 `track_exit_grace_ms`（默认 2000 ms）
  才重新布防，避免短时漏跟踪造成重复报警。过滤模式下没有有效 `tracker_id` 的车辆不参与判定。
- `algorithm/config/Event.yaml` 与 `vision-pipeline/server/config/Event.yaml` 的
  `vehicle-parking` 均启用 `track_id_filter_enabled: true`，并配置 2000 ms 离区宽限；中英文
  EventEdge README 同步补充语义说明。
- `event_api_test` 新增告警目标字段断言，以及同 ID 连续在区不重复报警、不同 ID 独立报警、
  低置信度恢复不重复报警、离区重入重新报警的覆盖。

#### 验证

- 92 服务器 `cross-proj-202606-cdky` 容器中，Algorithm 执行
  `./scripts/build.sh --target riscv64 --jobs 16 --install --build-tests` 交叉编译安装通过。
- 同一容器执行原生 `./scripts/build.sh --target native --jobs 16 --build-tests`，随后
  `ctest --test-dir build --output-on-failure`，`common_config_test`、`event_api_test`、
  `tracker_api_test` 共 3 项全部通过。
- Media Agent 执行 `./scripts/build.sh --target riscv64 --jobs 16 --install` 集成交叉编译安装通过，
  新版 `libcdky_event.so`、`Event.yaml` 和 `media_agent` 已生成于 92 服务器对应安装目录。
- 91 服务器 `/home/cdky/workspace/gitlab/vision-pipeline/server/config/Event.yaml` 已同步相同的
  `vehicle-parking` 跟踪过滤配置并通过 `git diff --check`；本次未重新量化或打包模型。
- 92 生成的 RISC-V `event_api_test` 与 `libcdky_event.so` 使用临时目录上传到 127 板端执行，
  输出 `[event_api_test] PASS`；测试后已删除板端及本地临时文件。
- 本次未覆盖 127 板端现有部署，也未下发真实 `vehicle-parking` 平台任务；生产部署与真实视频
  验证状态保持不变。

## 2026-09-11

### 1. YOLOv8s 640 INT8 量化、区域入侵发布与 EIC7700 多路径算力实测

#### 模型、量化与精度

- 使用 Ultralytics 标准 YOLOv8s COCO 80 类权重，显式导出为 640×640、batch=1；源 PT SHA-256 为 `1f47a78b...`。按既有 `pt_to_eic7700_deployment.md` 流程，以 200 张 train 图片校准、20 张分析，全局 INT8、三个输出头 INT16，EsAAC 编译成功；未新增量化脚本。
- 编译模型 SHA-256 为 `2af2c4f2...`，稠密卷积按 MAC=2 OPS 为 28.602624 GOP/帧。项目冻结的 200 张 COCO val 全量评估中，PT/板端 mAP50:95 为 46.707%/46.527%，下降 0.181 个百分点；mAP50 为 63.716%/63.886%。完整 AP/AR、类别明细与一致性结果见 `docs/EIC7700边缘设备npu计算能力实测.md`。

#### 发布与板端结果

- 新增独立清单 `vision-pipeline/configs/eic7700_yolov8s_int8_benchmark.json`，91 发布模型级 `coco_detect_eic7700_1_6.pkg` 和区域入侵 `area-intrusion_eic7700_1_6.pkg`。事件包只公开 person/car，SHA-256 为 `05c238d3...`；已复制到 127 的 `/home/ubuntu/workspace/test/models/eic7700_platform/area-intrusion/`，保留原 `1_5`。
- 127 实测：`es_run_model` 78.232 FPS/2.238 等效 TOPS；Algorithm 纯 NPU 76.779 FPS，含 DMA 预处理与 DSP 后处理 54.762 FPS；官方基线 Pipeline 无显示 infer/OD 为 78.635/78.575 FPS；Media Agent 单路为 24.995 FPS，三路饱和为 75.089 FPS/2.148 等效 TOPS、NPU busy 96.620%；官方历史版本 Pipeline 的十路业务链路为 75.862 FPS，比官方基线 OD 低 3.45%。13.3 TOPS 对比采用当前模型卷积等效口径，不代表芯片所有算子的物理利用率。
- 更正工程归属：`pipeline` 是 `pipeline_20260630` 的官方历史版本，并叠加了与 Media Agent 大致相同的业务代码，不再称为“自研 Pipeline”。其十路运行阶段 NPU 99.551%、无 critical error，但停止阶段 45 秒内仍有 8 个 worker，脚本按设计报失败，随后进程全部退出；该吞吐可用于性能比较，退出超时作为稳定性问题保留。

#### Algorithm 与 Media Agent 性能定位

- Algorithm `npu` 只计已经预处理好的输入张量进入 runtime 的循环；`pipeline` 每帧同步包含 VPS/DMA 预处理、NPU、DSP DetectionOut 和结果过滤。两模式的驱动 NPU busy/次分别为 12.6882/12.6892 ms，54.762 FPS 的根因是约 5.236 ms 同步前后处理空窗，不是 NPU 推理变慢。200 图分段均值为预处理 2.7998 ms、NPU 13.1338 ms、后处理 3.8616 ms。
- 官方 Pipeline `infer` 包含解码和预处理，但不含 EsPostProcess；`od` 在其后增加 DSP DetectionOut。异步 Queue 隐藏后处理，二者只差 0.061 FPS（0.077%）；纯模型基线仍以 `es_run_model` 为准。
- Media Agent 原先按 pkg SHA-256 将同模型合并到唯一单 worker `ModelExecutor`，多流仍只能约 52.5 FPS、NPU busy 66.8%。`ModelService` 现按 `npu_max_inflight` 建立同模型 executor 池，配置为 3 以匹配三个推理线程；模拟任务服务新增 `--events` 与 `-s` 联用的同源多流模式，并把区域入侵映射统一到 `area-intrusion_eic7700_1_6.pkg`。三路 100 FPS 输入的 60.008 秒实测完成 4506 次推理，稳态业务 infer 74.6～75.2 FPS，无推理失败。
- 92 服务器 SDK 202606 容器内重新执行 Algorithm 和 Media Agent 的标准 riscv64 install 构建均成功；板端部署前的 Media Agent、推理库和 EsInfer 配置已备份到 `/home/ubuntu/workspace/test/backups/media_agent_before_executor_pool_20260911/`。

#### Pipeline 用例与证据

- `pipeline_20260630/case/od/od_headless_pressure.sh` 新增无显示 infer/OD 模式、NPU 独占检查、运行时配置适配、硬件采样、哈希和 JSON 汇总；修复官方 PostProcess 配置含两个 `labelfile-path` 时的适配。`case/run.md` 已补充命令。
- 新增 `pipeline_20260630/case/es_run_model/README.md`，记录模型核对、预热、1000 次计时、真实输入校验和结果口径；按板端实测记录 `-s` 固定生成 `model_perf_data.json` 的行为。
- 92 SDK 202606 容器内 Algorithm（含测试）和 `pipeline_20260630` 交叉构建安装均成功；本地原始证据保存于 `outputs/diagnostics/yolov8s-int8-20260911/`。

## 2026-09-09

### 1. 92 服务器重启后 SDK 202606 交叉编译失败恢复

#### 现象与根因

- 在 `cross-proj-202606-cdky` 容器的 `/workspace/proj/media-agent` 原样执行 `./scripts/build.sh --target riscv64 --jobs 16 --install`，CMake 的 C 编译器检查失败；实际错误是链接器 `cannot find crt1.o: No such file or directory`，尚未进入业务源码编译。
- 92 宿主机启动时间为 `2026-09-09 16:06:05 CST`，容器启动时间为当天 `16:12:32 CST`。排查时 SDK rootfs 未挂载、挂载目录为空，也没有该 SDK 镜像的 loop 映射；`/opt/riscv/sysroot` 仍保留指向 `/workspace/eswin-sdk-202606-ubuntu/eic7700-hifive-premier-p550/output/rootfs` 的软链接。重启后软链接保留，但镜像挂载没有恢复，导致 C 运行时启动文件和目标库不可见。
- `docker/docker.sh` 的 `start/init` 调用 `prepare_desktop_build_env.sh setup`，该步骤只准备 QEMU binfmt 和 loop 节点，不执行 rootfs 挂载；业务工程的 `scripts/build.sh` 则直接使用现有 sysroot。这一启动流程缺口造成此次错误。

#### 恢复方法与变更范围

- 在 SDK 202606 容器内执行以下命令，复用现有镜像和依赖，无需重建 Docker 镜像、重新安装 libc 开发包或修改业务代码：

```bash
cd /workspace
export SDK_VERSION=202606
./scripts/riscv_env_setup.sh /workspace P550 setup
test -f /opt/riscv/sysroot/usr/lib/riscv64-linux-gnu/crt1.o

cd /workspace/proj/media-agent
./scripts/build.sh --target riscv64 --jobs 16 --install
```

- 已在 92 服务器完成恢复；镜像根分区当次挂载为 `/dev/loop26p3`，`crt1.o` 恢复可见。loop 编号由系统分配，后续使用脚本自动查找，不应固定该编号。
- 服务器或容器重启、重建，以及执行挂载清理之后，进入容器应先运行上述 `setup`。本次重复执行验证为 `already mounted`，可以作为日常编译前置步骤。仅设置 `SDK_VERSION`、查看软链接或执行 `source_sdk_env.sh` 不能代替挂载。
- 本次只恢复编译环境挂载、重新构建安装并补充文档，未修改任何工程源码或构建脚本；保留本地及服务器已有未提交修改。没有执行依赖更新、镜像重建或板端部署。

#### 验证与日志

- `media-agent`、`media-agent/third_party/algorithm`、`pipeline`、`pipeline_20260630` 均在同一容器内使用原命令 `./scripts/build.sh --target riscv64 --jobs 16 --install` 成功完成构建与安装，退出码均为 0。media-agent 从失败的配置阶段恢复并完成源码编译；其余工程为现有构建目录上的增量验证，未执行 `--clean`。
- 安装产物位于各工程 `build-riscv64/install`；`file` 确认 `media_agent`、`libcdky_eic7700_infer.so` 和两个 pipeline 的 `espl_launch` 均为 RISC-V ELF。
- 恢复挂载后原 16 并发命令直接成功，证明此次故障无需通过降低并发解决。media-agent 当前脚本实际默认构建类型为 `RelWithDebInfo`，与帮助文本及历史日志中的 Release 描述不一致；此次按原命令验证，未调整优化策略。
- 失败日志及四个工程的成功日志保存到本地和 92 服务器项目的 `outputs/diagnostics/sysroot-20260909/`。本次验证范围是交叉编译与安装，未连接 91/127/57，也未执行板端业务或模型推理测试。

### 2. EIC7700 单路 SCJJ 实际算力与 NPU 63% 占用率分析

#### 现场核对与量化口径

- 127 板端实际单路推理约 25 FPS，安全帽和反光衣共享同一个 SCJJ 执行器；不是同帧重复执行两遍模型。NPU 在最高可用频率 1040 MHz 工作，温度约 49°C。
- 91 量化日志确认当前 SCJJ YOLOv8s 640×640 五类模型为 `dtype=int16 nodes_i8=/model.0/conv/Conv`，以 INT16 为主；官方 INT8 13.3 TOPS 不能直接作为这一模型的同精度基准，官方 INT16 峰值为 6.65 TOPS。板端模型与 91 编译模型 SHA-256 均为 `2dd90c9991a88b30ea93b4fcd57642c6c0ed5b4a49526e96fdd44664d398aecf`。
- 编译图包含 95 个卷积节点（4 个首层 INT8 切片、91 个 INT16）、76 个 DSP0 `lut_act`、144 个 EDMA、176 个 SDP 等。模型任务时间包含多引擎和调度影响，监控占用率不能换算成 MAC 阵列效率。

#### 采样结果与结论边界

- `es_hw_watcher -i 2 -c 5` 稳态 NPU 占用为 63.47%～63.98%。独立读取 `/proc/esnpu/stat`：20.0091 秒完成 500 次任务，24.9886 次/秒，忙时占比 63.5744%，平均 25.4414 ms/次。
- 使用真实模型导出日志中的 28.4 GFLOPs，当前模型等效吞吐约 0.710 TOPS；忙时线性归一化约 39.3 次/秒、1.12 TOPS。后两者是当前模型与软件方案的外推结果，尚非饱和压测，更不是芯片物理峰值测量。
- 当前一路 25 FPS 已验证；两路各 25 次/秒按现有耗时会超过容量。建议后续分别验证逐算子耗时、INT8/混合精度及准确率、激活/搬运融合，再做离线饱和和多路容量测试。
- 完整分析见 `docs/EIC7700边缘设备npu计算能力实测.md#scjj-yolov8s`；证据保存在 `outputs/diagnostics/npu-scjj-20260909/`。本次没有修改源码、业务配置或模型，没有重启业务进程，也没有执行竞争性推理压测。

### 3. YOLOv5s INT8 全量精度评估、区域入侵发布与 NPU 算力实测

#### 模型、量化与算法适配

- 91 下载 Ultralytics 官方 v7.0 `yolov5s.pt` 至 `weights/train/yolov5s_det`，固定源码 commit `915bbf294bb74c859f0b41f1c23bc395014ea679`；模型为经典 YOLOv5s、COCO 80 类、640×640、batch=1。
- vision-pipeline 新增 `tools/yolov5_eic7700.py`、COCO JSONL 评估及一致性/操作量验证工具；扩展 `eic7700_pipeline.py` 支持 `yolov5_det` 三头 INT8 ABI、anchors 元数据、CPU 后处理配置和输出精度校验。固定倍率 Resize 替换动态 sizes，解决 EsQuant 的 NoneType 图融合错误；补齐无 ONNX Python 依赖时的 YOLOv5 输出名，避免错误套用 YOLOv8 输出名。
- 使用 COCO train2017 的 200 张图片进行 INT8 校准、20 张进行逐层余弦分析；val2017 的 5,000 张全部保留用于独立验证。编译图全部卷积输入/权重为 INT8，包含 67 个卷积节点、50 个 DSP 激活节点。EsSimulator 不在镜像中，仿真被跳过，真实板端验证另行完成。
- algorithm 新增 `yolov5_det` 模型插件，支持 anchors、obj×class、三头 stride/量化尺度解码、class-aware NMS 和原图坐标还原；现有流测试增加固定帧 `npu`/`pipeline` 压测模式。新增 `scripts/eic7700_yolov5_pressure.py` 收集重复/持续测试、watcher、频率、温度和驱动计数。

#### 构建与精度验证

- 92 在 SDK 202606 容器交叉构建测试程序。首次增量产物在完整算法初始化/退出中出现堆释放异常；完整重建并明确 sysroot 依赖路径后，RelWithDebInfo/Release 的 20 张试跑均通过，正式 Release 完成 5,000 张、5,000 次推理并正常退出。最初内存异常的精确触发机制未由现有证据完全确定；ASan 自身初始化异常，未作为通过项。
- 修复前后 ONNX 三组随机输入输出差异为 0；50 张真实图片 PT/ONNX 对比最大框误差 0.007385 像素，最大概率误差 8.5533e-6。
- COCO 全量 FP32 AP50:95=37.3948%、INT8 板端=35.0471%，下降 2.3478 个百分点；AP50 从 56.1586% 降为 54.3670%，下降 1.7916 个百分点。保留原始 crowd/area 标注，另提供 80 类明细、区域入侵类别及工作阈值 P/R/F1。部署损失包含 NV12 与硬件预处理差异，不全部归因于量化。
- 打包现有 CPU 测试 8 项通过、1 项真实 SCJJ 可选测试跳过；新事件包解密核对 class_id=0/2、num_class=80、anchors 和模型哈希均正确。

#### 发布与实测状态

- 91 发布 `weights/eic7700_platform/area-intrusion/area-intrusion_eic7700_1_5.pkg`，SHA-256 `dfbd301f3ea03382ec399e7447c25a71401e7fe941e606f1aeebeb7f86736784`；保留原 `1_4`。独立清单 `configs/eic7700_yolov5s_benchmark.json` 指定事件映射及 person/car 白名单；模型级包保留 80 类。
- 127 使用 `/home/ubuntu/workspace/test/yolov5s_int8_20260909/runtime_release` 独立运行库，media_agent 保持停止。8 轮压测全部通过：三轮 60 秒平均 NPU 路径 113.872 FPS、前后处理路径 73.695 FPS；各 600 秒持续测试分别 114.080 FPS/1.874734 TOPS 与 73.760 FPS/1.212132 TOPS。驱动完成数逐轮一致，NPU 均保持 1040 MHz；pipeline 最大单次延迟 206.990 ms，未据平均 FPS 承诺实时上限。新事件包 20 张图片验证通过，仅输出 person/car，已复制至板端 `models/eic7700_platform/area-intrusion/`。
- 正式文档：`docs/EIC7700边缘设备npu计算能力实测.md#algorithm-yolov5s`；完整证据：`outputs/diagnostics/yolov5s-int8-20260909/`，包含编译日志、量化表/编译图、精度指标、预测记录、包哈希与压力测试原始计数。

## 2026-09-03

### 1. SCJJ 安全帽与反光衣 EIC7700 平台事件包发布

#### 事件语义与模型映射

- SCJJ 五类模型已经直接输出 `no_hardhat` 和 `no_vest`，因此将 `hardhat-detection`、`vest-detection` 的模型来源统一由历史 `hardhat`/`ppe_safety` 切换为已完成 685 图精度验证的 `scjj` 量化模型；历史量化产物保留，但不再作为这两个事件的新包来源。
- `server/config/Event.yaml` 中 `hardhat-detection` 使用 `target_detection + target_labels: [no_hardhat]`；`vest-detection` 由 `nested_absence_detection` 改为 `target_detection + target_labels: [no_vest]`，删除 `primary_labels` 和 `secondary_labels`，不再通过 person 与 vest 二级框关系判断未穿反光衣。反光衣事件保留 `track_id_filter_enabled: true` 的去重行为。

#### 版本保护与打包实现

- `configs/eic7700_pipeline.json` 的包版本提升为 `1_5`，SCJJ 映射两个 PPE 事件，原 `hardhat`、`ppe_safety` 事件列表置空。
- 修正 `scripts/eic7700/package.py` 原有“事件目录非空即失败、`--force` 清空整个目录”的行为：事件目录现在允许多版本共存；默认只在同名版本文件存在时失败，`--force` 也只替换该同名文件，不删除其他历史版本。
- 使用 `--model-task scjj --event hardhat-detection --event vest-detection --package-version 1_5` 且不加 `--force` 完成发布，同时生成 `weights/eic7700/scjj/scjj_detect_eic7700_1_5.pkg`。

#### 发布产物与校验

- 新平台包为 `weights/eic7700_platform/hardhat-detection/hardhat-detection_eic7700_1_5.pkg` 和 `weights/eic7700_platform/vest-detection/vest-detection_eic7700_1_5.pkg`，SHA-256 均为 `7d09f95034d305dfceabc460e80d098f3cdf7fad260d5a44aca180d02a9c8b09`。二者共享同一个 SCJJ 模型和运行时配置，事件差异由目录名及 `Event.yaml` 的 `no_hardhat`/`no_vest` 过滤规则定义。
- 解包验证确认根配置为 `scjj_detect_eic7700.json`、RGB 输入、完整五类；包内 `.model`/量化表 SHA-256 为 `2dd90c9991a88b30ea93b4fcd57642c6c0ed5b4a49526e96fdd44664d398aecf`/`04f7fbc716db389f6ac321a33e0742b5fe90b91c8759fdbd552fcaa287341592`。
- 原 `hardhat-detection_eic7700_1_4.pkg` 和 `vest-detection_eic7700_1_4.pkg` 仍在原目录，发布前后 SHA-256 分别保持 `048d02bc0a7a198003827c7e8d0e2a0668b44aa7fdf1a45afd2ec307998a0858` 和 `8bba99c402e046b4ff41deb25964c166ecba99a85c9510875da7c9a8139223ca`。同版本二次发布按预期失败且新包哈希不变，验证没有覆盖历史或当前版本。
- 完整映射、命令、版本保护和校验方法已追加到 `vision-pipeline/docs/scjj_pt_to_eic7700_deployment.md`。本次完成量化服务器平台目录发布，未重启板端业务进程，也未执行真实平台任务或长稳验收。

### 2. media_agent 多模型同类目标重复告警修复

#### 根因与方案边界

- 确认同一通道多个模型均输出 `person` 时，旧推理兼容结果在扁平化后丢失模型来源，media_agent 会把全部模型的目标送入同一个 ByteTrack 和每一个事件检测器；跨模型框可能竞争轨迹并污染事件输入。
- `TrackPostStep` 原来在零目标帧提前返回，ByteTrack 的 `max_age` 没有推进；`target_detection`/`nested_absence_detection` 却会在 `track_exit_grace_ms` 后清除已报警状态。目标再次出现时 tracker 可能沿用原 ID，而事件已重新武装，形成同一 ID 重复告警。
- 仅修改 algorithm 无法在来源被上层丢弃后可靠恢复模型归属。最终采用 media_agent 最小来源透传、按模型跟踪和事件路由，algorithm 负责精确类别匹配、存活轨迹查询及事件锁存生命周期；未修改平台协议、告警 protobuf、事件阈值或模型输出。

#### 代码修改

- `algorithm/eic7700Infer` 与 `edgeDeploy` 的兼容 `object_result` 增加模型唯一键、来源路径和别名；RK3588 侧同步补齐 Pose 字段。`FmtInferPostStep` 将来源及原始结果索引保存在进程内元数据，不对外上报。
- `TrackPostStep` 改为每个模型独立维护 tracker，并在该模型零检测帧继续推进；ByteTrack 匹配从历史大类调整为模型内精确 `class_id`。新增 `tracker_list_live_track_ids()` 返回包含短暂漏检轨迹在内的未删除确认 ID。
- `EventPostStep` 依据任务 `model_config_name` 只向事件传入匹配模型的目标和存活 ID；Pose 关键点按原始结果索引精确回填。多事件场景不再把未知来源目标广播给所有事件，单事件旧后端保留兼容回退。
- `target_detection` 和 `nested_absence_detection` 在获得完整 tracker 生命周期时，短暂漏检不解除单次入区告警锁存；仅明确离开 ROI 或 tracker 确认删除 ID 时重新武装。未提供生命周期的新编译调用方仍回退 `track_exit_grace_ms`；日志新增 `explicit_outside`、`tracker_deleted`、`missing_timeout` 和 `event_reset` 原因。

#### 构建与验证

- algorithm 顶层 CMake 原来通过 `*/CMakeLists.txt` 自动扫描模块，服务器内 `eic7700Infer_save`、`eventEdge_save`、`tests_save` 会被误当成正式模块并重复声明 target。最终改为 `byteTrack`、`eic7700Infer`、`eventEdge`、`tests` 固定白名单；其他任意命名的备份、实验或临时目录均不会参与正式构建，也无需移动或删除这些目录。
- 在 92 服务器 SDK 202606 容器中以标准命令 `./scripts/build.sh --target riscv64 --jobs 4 --install` 完成重新配置、algorithm 相关静态/共享库、media_agent RISC-V 整包编译与安装。CMake 配置只加载四个白名单模块，重复 target 错误消失。
- 在 127 板端隔离目录 `/home/ubuntu/workspace/test/algorithm/tmp_event_fix_validation_20260903` 以临时库执行：`tracker_api_test`、`event_api_test` 均 PASS。覆盖不同类别不共用 ID、零目标帧推进、漏检超过 2 秒但 tracker 仍存活时不重复告警、tracker 删除后重新建立告警窗口。
- 完整根因、实现、兼容性和验证记录见 `docs/media_agent多模型同类目标重复告警修复与验证记录.md`。本次未替换板端生产二进制或共享库，未重启现有 media_agent；正式部署后的真实多模型任务验证仍待执行。

### 3. media_agent 新版本推理帧率回退定位、构建修复与部署

#### 分阶段定位及最终根因（2026-09-04 更正）

> 更正：本节早期把大幅回退主要归因于 media_agent 根工程把 Release 从 `-O3` 覆盖为
> `-O2`，这个构建问题真实存在，但“RGB 平面转换没有改变、与回退无关”的描述错误。
> 当时被比较的新旧库还同时包含不同的 RGB 处理实现，没有完成单变量 A/B。SCJJ 精度
> 初版修复在每帧对无缓存 DMA tensor 执行 `mmap + 409600 次 std::swap + munmap`，是另一个
> 独立热路径。最终结论必须同时包含构建优化等级和颜色转换实现，不能再表述为 O2 单一根因。

- 对 127 板端 `/home/ubuntu/workspace/test/media_agent` 与 `media_agent_old` 做受控切换验证。六路任务的新版本初始聚合推理约 `8～10 帧/秒`、进程 CPU 约 `165～179%`；旧版本同机同任务约 `30～31 帧/秒`、CPU 约 `115～124%`。CPU 百分比按单核 100% 口径，推理指标是六路合计，不是每路帧率。
- 首轮只指定 `--type Release` 重编译后仍为 `8.4～9.4 帧/秒`、CPU `171～179%`，证明仅切换构建类型名称不能解决问题。根工程 `CMakeLists.txt` 将 `CMAKE_CXX_FLAGS_RELEASE` 强制设为 `-O2 -DNDEBUG`，该普通变量也覆盖了 CMakeCache 中显示的默认 `-O3`；必须查看实际 `flags.make` 或编译命令，不能只凭缓存或二进制调试符号判断优化等级。
- 同时发现 `scripts/build.sh` 帮助文本称默认 Release，但实际初始化为 `RelWithDebInfo`，两者不一致。algorithm 独立构建的 Release 原本使用 `-O3`，随 media_agent 嵌入构建时却继承根工程 `-O2`，导致相同推理代码生成不同机器码。
- 逐模型 DEBUG 耗时曾定位到 DMA 图像预处理：回退版本约 `113～140 ms`，NPU 通常 `8～30 ms`、后处理约 `2～6 ms`；上层 track/event 通常 `0～1 ms`。改为真实 `-O3` 后，当时任务配置下聚合推理恢复约 `30～32 帧/秒`、CPU 约 `116～124%`，证明 `-O2` 是重要因素；但该对照没有隔离后来加入的 RGB CPU 平面交换，不能据此排除颜色修复的性能影响。
- EventPostStep 的逐目标路径规范化是额外开销，但不是此次大幅降速的主因：原 `readlinkat` 约 `928 次/秒`，缓存优化后短采样为 0，单独应用该优化时推理仍约 `9 帧/秒`。以上分阶段实测取代“指定 Release 即可恢复”或“事件路由是主要瓶颈”的初步判断。
- 对初版 RGB 精度修复单独检查确认：每帧 640×640×3 tensor 在 VPS 完成后仍由 CPU 映射无缓存 DMA，逐字节交换 B/R 两个 409600 字节平面。该实现恢复了精度，却把颜色适配放进每模型、每帧的 CPU 热路径；用户回退该提交后帧率恢复，原因不是 RGB 契约本身，而是实现方式。

#### 最终代码修改

- `media-agent/scripts/build.sh` 实际默认值统一为 Release；根 `CMakeLists.txt` 的 Release C++ 优化改为 `-O3 -DNDEBUG`。以后仍可使用原命令 `./scripts/build.sh --target riscv64 --jobs 16 --install`，不要求额外添加 `--type Release`；显式指定仅用于记录构建意图。
- `media-agent/src/detector/AlgoWorkflow.h`、`EventPostStep.cpp`：对模型路径规范化增加实例级缓存，优先原始路径/别名字符串匹配；每帧按模型组织目标和存活轨迹，将同模型的多个事件合并调用，重复事件名在初始化时去重。保留跨模型隔离、单事件旧接口兼容和原始 Pose 索引映射。
- 无目标、无 tracker 状态的事件仍接收空帧，保证离岗等时间型判定持续推进；多事件场景未知来源目标不会借此广播到其他模型。显式为空的存活 ID 集合仍与“未提供生命周期”区分。
- `algorithm/eic7700Infer/src/edgeInfer.cpp` 新增 DEBUG 级逐模型预处理、推理、后处理及预处理复用耗时，便于后续定位；部署完成已恢复两份运行日志配置为 `info`。未调整平台任务阈值、ROI、模型包、追踪参数或告警去重策略，未修改 91 主机系统环境。
- `algorithm/eic7700Infer` 保留 `input_format` 契约：顶层字段优先于 `preprocess.input_format`，检测模型未声明时默认 BGR，分类模型未声明时默认 RGB，颜色顺序进入预处理复用签名。最终实现继续使用 SDK 202606 支持的 `B8G8R8I_PLANAR`，RGB 模型仅把 VPS 目标 B/R plane offset 反向绑定，使硬件直接写出连续 RGB tensor；已删除帧级 CPU `mmap/std::swap/munmap`。
- `eic7700_stream_infer_test` 新增 `--preprocess-only`、`--dump-preprocessed` 和 `--dsp-id`，可在不运行 NPU/DSP 后处理时定量回归预处理耗时和输入字节，也可在板端 DSP 设备状态允许时选择独立 DSP 做完整评估。

#### 构建与定向回归

- 92 服务器 SDK 202606 容器 `cross-proj-202606-cdky` 中，不传 `--type`，使用 `./scripts/build.sh --target riscv64 --jobs 4 --install` 完成默认 Release 编译和安装；降低并发仅用于本次验证。实际 media_agent 和 `cdky_eic7700_infer` 的 `flags.make` 均确认包含 `-O3 -DNDEBUG`。
- 2026-09-04 在同一 SDK 202606 容器对最终 algorithm 执行 `./scripts/build.sh --target riscv64 --type Release --jobs 16 --clean --build-tests --install`，干净构建及安装成功。最终库 SHA-256 为 `c4c67c676c4078d0e0b3f8bcec420fcc3d22e01d606c91145ee289fe7ebcedc2`，测试程序为 `93a585f65f8e2188683ddb40d88214523adf3d00af7f86d88358ba240ae24a27`。
- 同一首帧分别使用旧 CPU-swap 库和最终 VPS-offset 库导出 NPU 输入，两份 1,228,800 字节文件 SHA-256 均为 `0162063e93ed1133d84724c99a29093b5d97a044957052ef4ac2f56efadfb03d`，`cmp` 无差异。最终 tensor 与 RGB letterbox 的相关系数为 `0.999321`，与 BGR 为 `0.903378`，证明颜色正确且与已完成 685 图精度复评的旧修复数值等价。
- 30 图 ABBA 预处理专测：旧 CPU-swap 两轮平均 `16.033/15.879 ms`（`62.37/62.98 FPS`），最终 VPS-offset 两轮为 `2.442/2.449 ms`（`409.45/408.40 FPS`）；最终实现预处理约快 `6.51×`，两轮仅差 `0.006 ms`，不再存在 CPU 通道交换造成的帧率回退。
- 新增 `media-agent/tests/detector/event_route_test.cpp` 与可选构建目标，默认关闭，不安装进业务包。启用方式：`./scripts/build.sh --target riscv64 --jobs 4 --cmake-arg -DMEDIA_AGENT_BUILD_EVENT_ROUTE_TEST=ON`，产物为 `build-riscv64/bin/event_route_test`。
- 在 127 隔离目录 `/home/ubuntu/workspace/test/algorithm/tmp_event_fix_validation_20260903` 执行 `LD_LIBRARY_PATH=/home/ubuntu/workspace/test/media_agent/lib ./event_route_test`，全部 PASS：同类目标按模型隔离、同模型多事件合并、重复事件去重、短暂漏检与已删除轨迹、启动零目标空帧、多事件未知来源隔离、Pose 原始索引、告警拷贝、单事件兼容、共享模型别名及路径缓存。该测试使用事件 C API 桩，不启动 NPU/VDEC 或业务事件实例。
- 同目录 `tracker_api_test`、`event_api_test` 使用当前正式目录的共享库再次全部 PASS。以上为定向逻辑及性能回归，不等同于重新完成四类模型全量精度评估或长期真实事件验收。

#### 部署、备份与运行状态

- 2026-09-03 的 media_agent O3 主程序、事件路由和空帧补丁部署记录仍作为历史阶段保留，其不同任务配置下的 `30～32` 与 `23～25 帧/秒` 只说明 O2 构建问题已修复，不能再用于证明初版 RGB CPU-swap 没有开销。
- 2026-09-04 在确认 `media_agent` 完全停止后，将最终 `libcdky_eic7700_infer.so` 原子部署到 `/home/ubuntu/workspace/test/algorithm/lib` 和 `/home/ubuntu/workspace/test/media_agent/lib`，两处 SHA-256 均为 `c4c67c676c4078d0e0b3f8bcec420fcc3d22e01d606c91145ee289fe7ebcedc2`；测试程序部署到 `algorithm/bin`，SHA-256 为 `93a585f65f8e2188683ddb40d88214523adf3d00af7f86d88358ba240ae24a27`。
- 替换前 algorithm 库 `8971b876...`、media_agent 库 `f4b8886b...` 和测试程序 `351152a2...` 已备份到 `/home/ubuntu/workspace/test/backups/algorithm-rgb-vps-offset-20260904_1518`。部署后 `--preprocess-only` 3 图冒烟为 `2.542 ms/张`；按用户要求未启动 media_agent，最终检查无 `media_agent` 进程。
- 板端当前 DSP driver 对 DSP 0～3 的独立 `DetectionOut` 均返回 `0xa014602c`，内核记录 `process_id=0 shouldn't load_op`；该错误在旧 CPU-swap 和最终 VPS-offset 两版相同，且出现在颜色预处理与 NPU 已完成之后，不是本次代码引入。为避免擅自重启共享开发板，本次使用“输入 tensor 字节完全一致 + 既有 685 图预测重新评估”的等价性闭环；恢复 DSP 全局状态后仍应补跑一次最终库的 685 图完整推理，但不影响当前颜色与性能根因结论。

### 4. vision-pipeline EIC7700 打包支持稀疏输出标签白名单

#### 根因与语义

- 91 服务器 SCJJ 运行时 JSON 删除 `class_names["0"] = "person"` 后，`package.py` 将输出白名单误当作完整训练类别表，因缺少 ID 0 报 `source class_names is sparse`。algorithm 已支持稀疏映射，缺失 ID 在 CPU/DSP 后处理中被过滤；模型真实维度仍由 `num_class=5` 定义，不能修改为 4 或重编号其他类别。

#### 修改与兼容

- 修改本地及 91 的 `vision-pipeline/scripts/eic7700/package.py`：允许非连续及空输出白名单，保留原 ID，不按剩余数量重排或补回标签；旧数组允许空/null 槽位。保留字段类型、非负/越界 ID、模型文件、量化表及版本保护校验。
- 模型级包与事件包都遵从源配置白名单；COCO 平台公开类别清单取交集，不恢复源配置禁用的类别。只检查本次选择事件的标签依赖，缺失依赖由硬错误改为 WARNING，不将运行时输出策略作为拒绝打包的依据。
- 保留 91 已有“多版本共存、--force 仅替换同名文件”及“只生成模型包时不需要 Event.yaml”的行为。本地脚本同步这些既有能力，没有用本地旧版本覆盖服务器逻辑。
- 在 91 当前已更名的 `docs/pt_to_eic7700_deployment.md` 第 13 节补充字段语义、原 `1_6` 发布命令、精度评估边界和测试方法，并同步本地同名文档。全五类评估必须使用完整白名单，否则 person 被过滤导致的指标下降不是量化误差。

#### 验证与部署边界

- 新增 `scripts/eic7700/tests/test_package.py`。在 91 用 `EIC7700_SMOKE_SOURCE=weights/eic7700/scjj python3 -B -m unittest discover -s scripts/eic7700/tests -v` 执行 9 项测试全部通过，耗时约 5.4 秒；不使用 GPU/NPU，不安装依赖。
- 真实 SCJJ 在临时目录完成模型包及两个事件包加密打包、解包验证：类别为原始 ID 1/2/3/4，`num_class=5`，`.model`/量化表哈希不变，两个事件包字节一致。另验证缺失事件标签仅警告、未选模型无配置也不阻塞、同版本拒绝覆盖及历史版本保留。
- 用户源 JSON SHA-256 保持 `6b40eabad99f50f8db0e23afddf58ec290fae6b2b9cc79a9f03ecd34ab7737cf`，正式目录既有模型包与事件包均未改变。本次只修复脚本并做临时冒烟，未正式发布 `1_6`，未修改 algorithm/media_agent 或板端进程，也未修改 91 主机系统环境。原脚本与测试日志保存在 91 项目 `.codex-tmp/package-sparse-20260903`。

## 2026-09-02

### 1. SCJJ 五类模型 EIC7700 量化、模型级打包与精度评估

#### 范围与模型边界

- 量化输入固定为 91 服务器 `vision-pipeline/weights/train/scjj/scjj_detect_cls5_yolov8s_ep86_p09559_map5009675_map509507598_20260902_190437_640.pt`，输入 640×640、类别顺序为 `person/hardhat/vest/no_hardhat/no_vest`，PT SHA-256 为 `e1a5e7bc7fbe30e9d3c81f6f23c8d4a66eb21598de6d663bee1f74de0d9fadb9`。
- `weights/train/scjj_v3` 是输入 960×960 的预标注模型，与本次量化无关。按要求等待其 100 轮训练进程自然退出并释放显存后才启动量化，没有终止训练，也没有把 v3 权重用于导出、校准、打包或评估。
- 数据集固定为 `data/dataset/scjj`，训练/验证图片分别为 2588/685 张；量化校准和分析只从训练集确定性选取 200/20 张，验证集只用于独立精度评估。

#### 流程支持与量化产物

- `vision-pipeline/configs/eic7700_pipeline.json` 新增 `scjj` 任务；`scripts/eic7700/quantize.sh` 支持从任务清单向通用量化流程传递 `quantized_dtype` 和 `nodes_i8`。SCJJ 采用全局 INT16、首层 `/model.0/conv/Conv` INT8、三个检测输出 INT16 的精度优先配置。
- `scripts/eic7700/package.py` 将 `--event-config` 调整为仅在生成事件包时必需，允许 `--model-task scjj --skip-event-packages` 只生成独立推理/精度评估所需的模型级包；同时禁止模型包和事件包同时跳过。
- ONNX 导出、EsQuant 155 算子量化与 20 图逐层分析、EsAAC 编译均成功。EIC7700 ONNX、`.model`、量化表和运行时配置均位于 `weights/eic7700/scjj`；`.model` SHA-256 为 `2dd90c9991a88b30ea93b4fcd57642c6c0ed5b4a49526e96fdd44664d398aecf`，`esquant/table.json` 为 `04f7fbc716db389f6ac321a33e0742b5fe90b91c8759fdbd552fcaa287341592`。
- 模型级包 `weights/eic7700/scjj/scjj_detect_eic7700_1_4.pkg` 通过内容和根配置自检，保留全部五类，SHA-256 为 `b1cc7204158581ade434977a45e7063e397b1851fce7b1312f9888ab7a0b1146`。本次 `weights/eic7700_platform` 新增文件数为 0，未生成或发布事件/平台包。

#### 板端推理与量化前后评估

- 因验证图片位于点位子目录，按 `val.txt` 建立带点位前缀的 685 图/685 标签相对软链接视图，避免 Ultralytics 目录输入不递归造成漏图，并保证 PT、板端与真值按同名文件严格对齐。PT 和板端均使用 `confidence=0.001`、`IoU=0.7`、`max-det/topk=300` 导出候选，不保存全量可视化图片。
- pkg 和验证视图部署到 127 板端 `/home/ubuntu/workspace/test/algorithm/evaluation/scjj_20260902_201500`。在不停止现有 `media_agent` PID 19595 的条件下，`eic7700_stream_infer_test` 完成 685/685 张图片且退出码为 0；耗时 180.633 秒、约 3.792 图/秒、峰值 RSS 139,648 KiB。该吞吐包含现有业务并发，不作为空闲板性能基线。
- `vision-pipeline/evaluation/yolov8_det_quantization` 同集评估结果：PT/EIC7700 的 mAP50-95 为 `0.7291/0.4655`，mAP50 为 `0.9510/0.7357`，mAP75 为 `0.8420/0.5049`；small/medium/large AP 分别由 `0.4317/0.6857/0.8256` 降至 `0.1224/0.3919/0.5587`。
- person、hardhat、vest、no_hardhat、no_vest 的 mAP50-95 分别由 `0.7781/0.7327/0.8157/0.6410/0.6778` 降至 `0.6627/0.3753/0.4806/0.3634/0.4454`。0.55 阈值下 PT/EIC7700 F1 为 `0.9417/0.7530`；阈值扫描的最佳总体 F1 分别为 PT 0.9470（0.30）和板端 0.7903（0.20）。降低板端阈值不能弥补 AP、定位质量和小/中目标召回损失。
- 结论为量化、编译、打包和板端功能验证成功，但当前模型存在明显量化精度损失，尤其是 hardhat、vest 和小目标，不满足直接发布条件。完整命令、路径、哈希、指标、阈值扫描及后续优化约束记录于 `vision-pipeline/docs/scjj_pt_to_eic7700_deployment.md`；评估原始结果保存在 `evaluation/yolov8_det_quantization/work/scjj_20260902_201500`。

#### 阶段补充：量化精度损失根因定位与 RGB 输入修复

- 进一步检查 EsQuant 图级输出相似度、EsAAC 编译输出和板端原始 NPU 输出后，确认量化模型三个检测头仍为 INT16，图级余弦相似度为 `99.993%`～`99.999%`。对同一图片独立解码 NPU 原始输出，所得框、类别和置信度与现有 DSP 后处理逐项一致，排除了量化表、编译、pkg 打包和 DSP 后处理作为本次大幅损失的主因。
- 对板端实际送入 NPU 的 640×640 平面张量进行导出比对：修复前其与 BGR letterbox 的相关系数为 `0.999348`、MAE 为 `0.392696`，与 RGB 的相关系数仅为 `0.903411`、MAE 为 `4.346139`。SCJJ 训练、ONNX 导出和量化配置约定输入为 RGB，但 EIC7700 VPS 只能输出 `B8G8R8I_PLANAR`；原硬件预处理仅为分类模型交换 B/R 平面，检测模型因而实际接收 BGR。安全帽、反光衣等小目标对颜色更敏感，表现为置信度和召回大幅下降。
- `algorithm/eic7700Infer` 新增显式 `preprocess.input_format` 输入颜色契约：兼容旧检测包的默认值仍为 BGR，分类模型保留原 RGB 默认；SCJJ 等显式声明 RGB 的模型在 JPEG 和 DMA 两条硬件预处理路径中统一交换 B/R 平面。预处理复用签名同时加入颜色顺序，避免 RGB/BGR 模型错误复用输入张量。
- 92 服务器使用 SDK 202606、`--target riscv64 --jobs 8 --build-tests` 完成交叉编译。由于仓库中已有用户备份目录会造成重复 CMake target，构建期间只将其临时移到工程外并通过 trap 恢复，没有删除或修改这些目录；安装阶段仍受已有 include 文件权限限制，但目标库和带安装 RPATH 的测试程序均已成功生成。
- 修复后对相同 685 张验证集重新执行板端推理，处理 685/685、退出码 0，耗时 205.417 秒、约 3.335 图/秒；该数据仍包含运行中的 `media_agent` 并发负载。结果保存在板端 `evaluation/scjj_20260902_201500/results_rgb_fix/image_results.jsonl`，并回传到量化服务器同名评估目录的 `board_rgb_fix`，分析产物位于 `analysis_rgb_fix` 和 `thresholds_board_rgb_fix`。
- 修复后 PT/EIC7700 的 mAP50-95 为 `0.729074/0.726127`，差值从 `-0.263606` 收敛到 `-0.002947`；mAP50 为 `0.950991/0.948889`，mAP75 为 `0.841972/0.839006`。0.55 阈值下 PT/板端 precision、recall、F1 分别为 `0.975874/0.909800/0.941680` 和 `0.974441/0.910030/0.941135`。匹配框保留率为 `0.994830`、平均 IoU 为 `0.977593`、置信度 MAE 为 `0.004530`，证明剩余差异属于可接受的量化/数值误差。
- person、hardhat、vest、no_hardhat、no_vest 的修复后板端 mAP50-95 分别为 `0.776381/0.731483/0.812443/0.636187/0.674141`，对应 PT 为 `0.778084/0.732711/0.815706/0.641036/0.677834`。此前“pkg 存在明显量化精度损失、不满足发布条件”的结论由本阶段结果取代；pkg 本身无需重新量化或重新打包，本次仍未发布到 `weights/eic7700_platform`。
- 修复版库已原子部署到 `/home/ubuntu/workspace/test/algorithm/lib/libcdky_eic7700_infer.so` 和实际生产加载路径 `/home/ubuntu/workspace/test/media_agent/lib/libcdky_eic7700_infer.so`，二者 SHA-256 均为 `8971b87600dab7470cb30b922f384370909b33566126ec54b320e28505b3f866`；测试程序 `algorithm/bin/eic7700_stream_infer_test` 的 SHA-256 为 `351152a25247ef33f8e8dc5111d3ac1b949a38ef6cc67457ef033a6b1430a394`。替换前文件保存在同目录的 `.before-rgb-input-fix` 备份，其中生产旧库 SHA-256 为 `a5bf99ec044fba5474bded2df5322e510fd7f0b96830a3588bf4c930b97b1103`。部署使用临时文件加原子重命名，没有停止 PID 19595；`/proc/19595/maps` 确认该进程继续映射已删除的旧 inode，业务不中断。需在业务允许时受控重启后才会加载生产路径上的修复库，本次未擅自重启。

## 2026-09-01

### 1. EIC7700 五路事件端到端 CPU 与长时内存深度分析

#### 调用链与模型共享

- 梳理 `RTSPPuller -> AsyncVideoDecoder/VDEC -> RoundRobinInferScheduler -> AlgoDetector -> EdgeInfer -> Fmt/Track/Event -> Recorder/Snapshotter -> IpcClient` 的完整生产路径，确认 algorithm 测试程序的 FFmpeg/OpenCV/可视化代码不进入上层调用。
- 当前 5 路任务共 17 个事件绑定，但按解密模型内容键去重后只有 6 个模型执行器。area/crowd 共享区域模型，fall/prolonged-lying/help/posture/dangerous-zone 共享人员 Pose；fight 使用独立 Pose 模型。
- 上层帧级推理约 42.4/s；按当前流-模型共享关系估算底层模型运行约 93.2/s。报告已明确该值是推算而非分模型生产计数，避免将 17 个事件的模型 CPU 重复相加。

#### CPU 实测与热点

- 60 秒 `pidstat` 中进程平均 88.77% 单核（user/system=44.29/44.48%）。六个模型执行器合计 37.71%，三个上层 infer/track/event 线程合计 5.32%，VPS/NPU 辅助线程约 6.70%，拉流、解码、发布和活跃截图线程分别约 7.25%、21.88%、5.00% 和 1.72%。
- 独立 60 秒 `perf stat` 记录约 9,885 context-switch/s、748.5 migration/s、5,851.9 page-fault/s，IPC 为 0.556。120 秒 cpu-clock 采样无丢失，证明当前同时存在重后处理标量读取和 DMA/IOMMU/cache 同步开销。
- 共享人员 Pose、区域 detect、打架 Pose、火焰 detect、反光衣 YOLO26 和手机 detect 执行器分别约占 9.95%、7.97%、6.87%、6.03%、4.73% 和 2.17% 单核。区域执行器以 system CPU 为主，热栈为跨核 cache flush、SMMU 和 DMA-BUF map/unmap。
- Pose `tensor_decode::read_value` 占全进程 perf 样本 8.70%；YOLO26 的 `expf`/私有 `read_value` 分别占 1.58%/1.53%。YOLOv8 CPU 后处理还在逐帧用 `std::regex` 解析不变输出名，perf 可见 locale/regex/string 和分配开销。
- `libcdky_event`/`libcdky_track` 直接叶子样本换算只约 0.90%/0.39% 单核。已找到 Pose IoU 回配、告警框二次匹配、tracker/event 逐帧 vector/set 分配等无效开销，但其优化优先级低于模型后处理。

#### 长时内存新结论

- 不中断当前进程，对已连续运行约 14 小时的 PID 157023 做只读检查；任务仍为 `5/5/0/0`，最终 algorithm 库 SHA-256 仍为 `a5bf99ec044fba5474bded2df5322e510fd7f0b96830a3588bf4c930b97b1103`。
- RSS/PSS 首个长时样本为 799,656/796,323 KiB，其中 18 个大型匿名映射合计 RSS/dirty 758,208 KiB，大小和 64 MiB 地址对齐特征符合 glibc 多线程 malloc arena。30 秒四个样本 RSS 不变、FD 在 288～292 间波动，但约 16 分钟后 RSS/PSS 又增至 807,812/804,476 KiB，大型 arena RSS 增至 765,816 KiB。因此无秒级快速线性泄漏证据，但高水位仍在分钟级阶跃上移，不能宣布长时内存已稳定。
- 当前进程期间累计约 7,621 次截图、3,428 次录像启动，且有 3 路任务拆除/重建。`ModelService` 只保存 `weak_ptr` 并会清理过期执行器，暂未找到 algorithm 永久强引用泄漏；当前证据更支持大块截图/FFmpeg/模型重建分配使 arena 保留高水位，但必须用 24 小时受控 A/B 分离归因。

#### 优化方案与变更边界

- P0 先实施 Pose typed reader/索引预计算、YOLO26 先求最大 logit 后单次 sigmoid、模型 open 时固化输出 descriptor 和有上限 scratch buffer。这些优化不改变 SDK 资源生命周期，但必须逐框/逐关键点验证。
- P1 再用单模型小步 A/B 验证输出持久 mmap；NPU prepare/unprepare 持久化风险更高，必须通过模型重载、强制 kill 和断电冷启动后才可采用。不恢复优化 VPS 全局锁，其实测等待仅约 0.01% 单核。
- 内存先做默认 allocator 与 `MALLOC_ARENA_MAX=4` 的 24 小时对照，并分离“保留推理、关闭截图/录像”负载。Snapshotter 固定 job buffer 池属于 media_agent 后续优化，不与 algorithm 首批 CPU 补丁混合。
- P2 再传递 raw index/关键点以消除 EventPostStep O(n²) 匹配，并复用 track/event scratch buffer。完整调用链、实测表、内存边界、分批方案和验收门槛已记录到 `docs/EIC7700边缘设备npu计算能力实测.md#production-resources`。本阶段仅做只读生产剖析和文档固化，未重启进程、未更换板端库、未修改生产代码。

### 2. algorithm 历史轨迹状态内存泄漏最小修复

#### 根因与修改

- 实测确认 `TargetDetectionEventDetector::m_trackStates` 与 `NestedAbsenceDetectionEventDetector::m_trackStates` 会为递增的 `tracker_id` 插入节点，但离区或超过 `track_exit_grace_ms` 后只重置 value、不删除 map key。历史 ID 因此在 event handle 生命周期内永久保留，并使每帧清理遍历成本持续增长。
- 最终只修改两个事件 `.cpp`：把清理循环改为 iterator 遍历，在非入区旧状态、明确位于 ROI 外、超过离区容忍时间三种情况下执行 `erase(it)`。保留区内刷新和漏检容忍逻辑；同 ID 重入仍由原路径创建新状态，没有修改事件阈值、ABI、跟踪、推理、NPU/VPS、media_agent 或系统恢复代码。
- 复核 algorithm 推理、前后处理、ModelService、ModelExecutor 队列、DMA 输出池、ByteTrack、running/reverse/Pose 状态和 event handle 生命周期，没有发现第二处随帧或历史 ID 无界持有的生产对象。供应商 NPU/VPS/VDEC 内部不在 x86 sanitizer 覆盖范围，结论边界已明确记录。

#### 定向 A/B 与测试

- 原生同一 event handle 连续生成并淘汰 10,000 个唯一 ID：target/nested 修复前仍持有 7,840,704/7,996,000 B，修复后仅增加 2,320/608 B；耗时由 274/266 ms 降为 5/6 ms。
- 原生 Release 的 `common_config_test`、`event_api_test`、`tracker_api_test` 全部通过；ASan/LSan/UBSan Debug 构建运行相同 3 项也全部通过且无报告。SDK 202606 RISC-V 显式测试构建和安装通过。
- 板端临时库执行 `event_api_test` PASS；相同 10,000 ID 压测残留为 2,320/656 B。最终 `libcdky_event.so` SHA-256 为 `2aa6a28d0b8e66c8f8b3da6f3650d0b9c4cf9c5c98cbece8f6bef0bbe20c41f5`。

#### 部署与短稳

- 修复库已部署到 127 的 algorithm 与 media_agent `lib` 目录；旧库备份位于 `/home/ubuntu/workspace/test/backups/algorithm-track-state-leak-20260901_171539`。
- 板端 `media_agent` PID 19595 五路任务达到 `5/5/0/0`，稳定窗口 `recv/dec/pub≈129/s`、`infer≈32/s`，事件告警、截图和录像正常；约 7 分钟时线程 71、FD 291、DMA-BUF 约 240，NPU/VPS/inference failed、`bad_alloc` 和段错误均为 0。
- 中途 `sp00ct3`、`sp4sa1b`、`sppnecd` 三路上游 RTSP 源曾持续返回 `Invalid data found when processing input`，任务短暂变为 `5/2/3/0`，剩余两路仍持续推理；随后现有自动重连恢复，最终重新稳定为 `5/5/0/0`、`infer≈32/s`。全过程未见 algorithm/NPU/VPS 错误；本轮仅记录，未扩大范围修改拉流逻辑。
- 总进程 RSS 在启动和密集告警期间仍呈 malloc arena/媒体大块缓冲高水位阶跃，不能与已定向证明消除的 map 持有泄漏混为一谈。完整代码审计、A/B 数据、构建部署和结论边界见 `docs/algorithm_trackStates内存泄漏修复与验证记录.md`。

## 2026-08-31

### 1. EIC7700 异常重启后 media_agent 冷启动与系统时间修复

#### 问题与根因

- 127 板卡异常重启后 `es_media_srv` 不存在，直接执行 `sudo ./media_agent` 时出现 `Bad file descriptor`、`BMS_Bootup`、`IPCSK_InitClient`、`SYSEVENT`、`vpsBind fd=-1` 和 `ES_VPS_Init failed`。先运行非 sudo 的 algorithm 测试程序可恢复，是因为该程序以 `ubuntu` 用户启动了 `es_media_srv`，并非模型推理本身修复了 VPS。
- `strace` 确认 root 路径失败于 `openat("/var/tmp/bms.lock", O_RDONLY|O_CREAT, 0444) = -1 EACCES`。`/var/tmp` 是 sticky 目录、锁文件属于 `ubuntu`，板卡 `fs.protected_regular=2`；SDK 守护进程由 sudo/root 启动时，带 `O_CREAT` 打开其他用户的文件会被内核拒绝。重复 `ES_SYS_Init`/`ES_SYS_Exit` 不能解决该 UID 所有权约束。
- 未采用删除 `/var/tmp/bms.lock`、更改其属主或关闭 `fs.protected_regular` 的方案，避免破坏健康 BMS 实例的锁所有权或降低系统级安全保护。
- 重启后时间回退的原因不是 `systemd-timesyncd` 未重复安装，而是平台软件包固定安装并启用了 `chrony`、同时移除了 `systemd-timesyncd`；现有 chrony 配置只 include 一个空的 `/etc/chrony/conf.d/99-smart-guard-managed.conf`，导致服务 active 但没有任何 NTP source。

#### algorithm

- 新增公共接口 `infer/eic7700_runtime.h`：`ensure_system_runtime_ready()` 和 `release_system_runtime()`，在进入并发 VDEC/VPS 初始化前统一管理 EIC7700 SYS/BMS 生命周期。
- `ensure_system_runtime_ready()` 以 `/proc/net/unix` 中处于监听状态的 `@es_bms_abstract` 作为真实就绪条件，不再把 `ES_SYS_Init == ES_SUCCESS` 误判为后台服务已可用；超时会配对清理并让调用方快速失败。
- 当进程由 sudo/root 启动、BMS 尚未就绪且存在合法 `SUDO_USER` 时，仅通过 `/usr/sbin/runuser` 将 `/usr/bin/es_media_srv` 以 sudo 原始用户启动；标准输入输出重定向到 `/dev/null` 并与主进程解耦。随后 root 主进程再执行自己的 `ES_SYS_Init`。这样同时满足 `bms.lock` 的 UID 约束和平台 root socket 的访问要求。
- 保留非 sudo algorithm 程序的原有路径：普通用户直接调用该接口时不会进行身份切换。

#### media-agent

- EIC7700 构建在 `Pipeline` 创建工作线程之前调用 algorithm 的运行时就绪接口；失败时记录 critical 日志并退出，避免在无效 IPC fd 上继续并发初始化 VDEC/VPS。
- Pipeline 启动失败或正常停止后配对调用运行时释放接口。除这一启动/退出挂钩外，未修改 media_agent 业务、解码、推理或事件代码。

#### 板端时间同步

- 保留平台选定的 chrony，未继续安装与其冲突的 `systemd-timesyncd`。
- 在 `/etc/chrony/conf.d/98-cross-proj-default.conf` 增加 `pool ntp.ubuntu.com iburst maxsources 4`，并在 `/etc/chrony/chrony.conf` 显式 include；原配置备份为 `/etc/chrony/chrony.conf.pre_cross_proj_20260831`。
- 冷重启实测：板载 RTC 初始仍为错误时间，网络就绪后 chrony 自动切换为 Stratum 3、`Leap status: Normal`，系统时间校正到 `2026-08-31`，无需再次执行 apt 安装。

#### 构建、部署与验证

- 92 服务器 SDK `202606` 容器中，algorithm 与 media-agent 均执行 `./scripts/build.sh --target riscv64 --jobs 16 --install` 并通过。92 的 protocol 子模块版本落后于 media-agent 源码，首次干净生成 protobuf 会缺少 `active_periods`；构建时临时使用本地匹配的 `media-agent.proto`，结束后恢复服务器原文件，未把该无关差异混入修复。
- 最终产物 SHA-256：`media_agent` 为 `809653e6685795c47d30196abe1bad84405b4ba68840cb2f6879e325d9c06e75`，`libcdky_eic7700_infer.so` 为 `43257cdf99075d4fb807f0771b2c405a66a832e2d01352e3f72874c735243327`；共享库已同时部署到板端 media_agent 和 algorithm 安装目录。
- 最终冷启动前确认新 `boot_id=e2a1f76f-6add-4c81-bb02-201cacab5446`、`es_media_srv` 不存在、BMS socket 数量为 0，且未运行 algorithm 测试程序。直接执行 `sudo ./media_agent` 后日志显示 `EIC7700 BMS service started as sudo user=ubuntu`、`ES_SYS_Init bootstrap ret=0x0 errno=0` 和 `EIC7700 SYS/BMS runtime ready`。
- 35 秒真实平台任务验证达到 `total/suc/fail/disable=5/5/0/0`，完成 RTSP 解码、推理、告警、截图和录像；TERM 后 5 个 VDEC group、全局 VDEC、Pipeline 均正常释放并 clean exit。应用日志及本次 journal 中目标错误关键字均为 0。
- 同一 boot 内再次执行 20 秒启动验证同样达到 `5/5/0/0`，只保留 1 个 `ubuntu` 所属的 `es_media_srv`，没有重复拉起或资源泄漏。
- 使用最终 algorithm 共享库执行安全帽模型图片推理，20/20 张处理完成、退出码为 0；`ldd` 无缺失依赖，运行时接口导出符号检查通过。

### 2. algorithm EIC7700 生产依赖收敛、资源分析与前处理优化

#### 问题与结论

- `media_agent` 的生产链路向 algorithm 传入 VDEC 解码后的 NV12 DMA fd，只调用 `EdgeInfer -> ModelExecutor -> Eic7700ModelPluginBase`，不使用 OpenCV 图片加载、CPU resize、画框或保存图片；这些功能只属于 `eic7700_stream_infer_test` 的图片输入与可视化路径。
- 五路真实任务的函数级 CPU time 表明：模型后处理约占 23.5% 单核，tensor padding 约 6.4%，NPU 调用的 CPU 部分约 4.2%，VPS 约 2.5%；NPU run 的约 24.7 ms wall time 主要是硬件等待，不是 CPU 计算。输入 DMA 每帧分配+释放只约 0.85% 单核，不足以支持引入会增加常驻内存和异常清理复杂度的 DMA 池。
- 同一帧多模型已有完整签名缓存，输入 tensor 和预处理契约完全一致时只执行一次前处理；测试专属输入准备和可视化不会进入上层调用。

#### 最小修改

- algorithm `scripts/build.sh` 默认由构建测试改为 `BUILD_TEST=OFF`；需要 API、单元和完整流测试时显式使用 `--build-tests`。algorithm 顶层 CMake 也声明默认关闭的 `BUILD_TEST`，确保作为 media-agent 子目录编译时行为一致。
- OpenCV 改为仅在显式测试或显式开启 `EIC7700_BUILD_LEGACY_IMAGE_API` 时查找；生产共享库移除 OpenCV include/link 和未使用的 `detection_utils.cpp`，遗留 `YoloV8Det` 图片/文件接口默认不编译但保留可选兼容开关。
- `eic7700_stream_infer_test` 的 JSONL 每个模型结果新增 `preprocess/inference/postprocess` 毫秒值及 `shared_preprocess`，用于不启用可视化的阶段统计；未修改 media_agent 业务代码、VPS/NPU 参数、模型处理算法和结果结构。
- 增加默认关闭的 algorithm 函数剖析器：设置 `EIC7700_PROFILE=1` 或 `profile=true` 时，使用线程 CPU 时钟和 wall 时钟每 30 秒汇总 DMA 分配/释放、padding、VPS 锁等待、VPS normalization、RGB plane 交换、整段前处理、NPU run 和模型后处理。固定原子计数器无逐帧分配，生产默认配置不输出剖析日志。
- 根据热点数据只修改 `fill_tensor_padding`：先计算 VPS 最终有效 `dst_rect`，只写 VPS 不会覆盖的 letterbox 边框和对齐尾部；VPS 覆盖整个对齐 tensor 时跳过 mmap/padding。保留各 plane 原量化 padding 值，不改变 tensor ABI、VPS 参数、模型、后处理、NPU 并发和 media_agent 业务。
- 完整分析、测试方法和后续优化约束记录在 `docs/EIC7700边缘设备npu计算能力实测.md#algorithm-yolov8`。

#### 构建与板端验证

- 92 的 SDK 202606 容器中，algorithm 默认干净构建显示 `BUILD_TESTS=0`，安装目录没有测试程序，生产 `libcdky_eic7700_infer.so` 无 OpenCV `DT_NEEDED` 和遗留 `YoloV8Det` 动态符号；显式 `--build-tests` 后两个 EIC7700 测试程序均构建成功，只有测试二进制依赖 OpenCV，共享库仍不依赖。
- media-agent 默认干净配置为 `BUILD_TEST:BOOL=OFF`，目标列表没有 algorithm API/完整流测试；完整 riscv64 构建安装通过，`media_agent` 及其 algorithm 推理库均无 OpenCV ELF 依赖。
- 127 使用 hardhat 1.4 模型、`hat2.mp4`、关闭可视化测试 300 帧：稳定段 280 帧的前处理/推理/后处理平均耗时分别为 1.531/7.427/1.792 ms，P95 为 1.560/7.445/1.846 ms，三阶段平均合计 10.750 ms；处理吞吐 51.52 FPS，进程平均 CPU 37%，峰值 RSS 88,704 KiB。
- 单路新旧库严格 A/B 中，稳定段前处理平均/P50/P95 由 1.520/1.507/1.546 ms 降至 0.836/0.816/0.872 ms，平均下降 45.0%；300/300 帧的目标框、类别、置信度及其他输出元数据一致，NPU 推理和后处理耗时无实质变化。
- 五路开启同样函数剖析的对照中，tensor padding 单次 CPU 由 1278 μs 降至 593 μs（-53.6%），完整 DMA 前处理由 1788 μs 降至 1095 μs（-38.8%），进程 CPU 由 71.04% 降至 65.89%。优化后默认生产配置为 65.59%，原生产基线为 68.19%；接收保持约 135.03 帧/s，algorithm 推理保持约 36.13 次/s。
- 优化后默认生产进程在约 7、20、31 分钟时 RSS 分别为 401,224、407,816、410,200 KiB，但约 35 分钟密集告警录像后 RSS/PSS 阶跃到 444,980/441,665 KiB（约 434.6/431.3 MiB），与原基线相当。增量几乎全部来自新扩展的单个匿名分配器 arena，日志同时显示 `Recorder start/finish`、cached packets 和 snapshot，不是 algorithm 共享库/剖析计数器增长。因此只结论为“本次修改无常驻内存回退”；minor faults/s 下降约 55.5% 说明 CPU 触页减少，不等同于长时 RSS 同比下降。
- 最终共享库 SHA-256 为 `a5bf99ec044fba5474bded2df5322e510fd7f0b96830a3588bf4c930b97b1103`，已部署到板端 algorithm 与 media_agent 目录；默认生产进程保持 `5/5/0/0`，测试窗口剖析日志为 0，应用/algorithm 错误关键字为 0。完整报告见 `docs/EIC7700边缘设备npu计算能力实测.md#algorithm-yolov8`，板端原始数据保存在 `/home/ubuntu/workspace/test/algorithm/perf/20260831_*`。

## 2026-08-28

### 1. PPE Safety EIC7700 反光衣严重漏检定位与修复

#### 根因与不可行路径

- 量化前基准固定使用 91 上原始权重
  `weights/train/ppe_safety/ppe_safety_detect_cls11_yolo26s_640.pt.original`，SHA-256 为
  `551820d500036b59771c341838939597725edebcb79aa8a803df04a8efeff62d`；未再把经过图改写的
  `.pt` 当作浮点基准。
- 原始 PT 在 `Clothing.mp4`、confidence=0.25 下输出 3378 个检测，其中 Person 1166、
  vest 1158、helmet 1052。旧生产 PT 为绕过 EsAAC 不支持的 PSA Attention MatMul，将两个
  Attention 替换成零初始化 1x1 Conv；其输出只有 2991 个，同类别 IoU>=0.5 的总体保留率
  仅 0.7395，Person 匹配 623、漏 543，说明主要精度损失在量化之前已经产生。
- 已验证“不改 Attention/导出图直接量化”路径：原始六输出 ONNX 的 FP16 编译在
  400x32x400 的 QK MatMul tiling 阶段失败；调整 mapper、SRAM、优化选项、DSP 路径，以及
  对 MatMul 做等价分块/K padding 均不能通过。INT16 可由 EsQuant 生成，但 EsAAC 仍崩溃或
  超时。因此 SDK 202606 下不能直接发布原始 Attention 的 FP16/INT16 板端模型。

#### 修复

- 新增 `scripts/eic7700/distill_yolo26_attention.py`：冻结其余网络，用原始 PT 作为 teacher，
  只训练两个可编译的 3x3 空间卷积 Attention 替代层。训练集由 300 张通用图片和
  `Clothing.mp4` 前半段采样 87 帧组成，通用验证集 60 张；视频后半段 433 帧只用于盲测，
  不参与训练或量化校准。正式蒸馏 PT SHA-256 为
  `28034c46050a1f89f38dc66c4c423da777a706ebe4bc2fa320439bc3cfa0b2b5`，同时完整保留
  `.pt.original`。
- `eic7700_pipeline.py` 为 YOLO26 自动插入带显式零 bias 的恒等 1x1 输入适配器；只将该
  DMA 边界量化为 INT8，所有学习算子保持 INT16。直接 INT16 输入不被板端 DMA 接受；无 bias
  的恒等 Conv 又会触发 EsAAC 在 INT8->INT16 BiasAdd 边界缺少 `auxAttr`，显式零 bias
  同时保持数学等价并解决编译失败。
- `yolov26_postprocessor.cpp` 不再按输出数组位置套用 `table.json` 的 scale，而是根据输出
  tensor 的 box/score 语义和分支解析 `cv2.*`/`cv3.*` scale。实际 EsAAC ofmap 顺序为
  `box0,score0,box1,score1,box2,score2`，量化表顺序为
  `box0,box1,box2,score0,score1,score2`；旧代码使 6 个输出中的 4 个使用错误 scale，是候选
  模型初次上板出现漏检和误检的直接原因。
- PPE Safety 默认工作阈值经盲测扫描从 0.25 调整为 0.15；评估工具新增视频帧区间、默认
  分辨率以及旧 PT JSONL 行序帧号兼容，确保训练视频前后半段严格隔离。

#### 验证与部署

- `Clothing.mp4` 后半段 433 帧，相对原始 `.pt.original` 0.25 参考、板端阈值 0.15：总体
  1857 个参考框中匹配 1680、漏 177、额外 233，保留率 0.9047、Precision 0.8782、F1
  0.8912、平均 IoU 0.9113；vest 保留率 0.9332、Precision 0.9360、F1 0.9346；Person
  保留率 0.8981、Precision 0.9381、F1 0.9177。
- 相对蒸馏 PT 0.20 参考，板端总体保留率 0.9399、Precision 0.8829、F1 0.9105；vest
  保留率 0.9452，Person 保留率 0.9689。完整 866 帧板端运行平均 22.90 FPS。
- 92 的 SDK 202606 容器内 algorithm 交叉编译通过；修正库 SHA-256 为
  `2b6125c3703ae9c4bdfaddb80041c4600037cca7aeb0c181304046d8f4be4d7a`。91 上模型与事件包
  已重新打包并通过全量 EIC7700 审计；正式 vest 事件包 SHA-256 为
  `8bba99c402e046b4ff41deb25964c166ecba99a85c9510875da7c9a8139223ca`，model 为
  `91490411fc85b4b50c4c6108442dbbbd8c2d5eaa297b9b77353f8915b591db4f`，量化表为
  `b579fa5dda036e17a06b8be3209112db07122d9e8f59e183ce28eca69e8e86ad`。
- 正式包已部署到 127 的平台 recordings 与 seed 目录，修正库已部署到 `/opt/media_agent`
  及 `/home/ubuntu/workspace/test`。使用平台正式包短测 60 帧成功，输出 51 个框
  （helmet 27、vest 24）。91 备份位于
  `evaluation/yolov8_det_quantization/work/ppe_clothing/formal_backup_20260828_092839`；127 备份
  位于 `/home/ubuntu/workspace/test/ppe_clothing_eval/backups/formal_20260828_093203`。
- 测试结束后 `smart-guard-edge.service` 为 `active`，真实平台 socket
  `/opt/smart-guard/run/media-agent/media_agent.sock` 存在并处于 LISTEN；模拟测试未遗留假
  socket。

### 2. 事件 C 接口 ABI/空指针防护与 RK3588 `strlen` 崩溃修复

#### 根因

- RK3588 回溯显示 `libcdky_event.so!event_process` 在 `__strlen_generic` 中崩溃。现有接口对
  真正的空字符串指针已有判空，但无法识别“非空、地址已失效”的指针。
- `event_object_t` 曾追加 COCO-17 关键点数组，`event_request_t` 也曾追加
  `config_path`、`event_interval_ms`。这两个结构体都以数组形式跨动态库边界传递；当
  `media_agent` 与 `libcdky_event.so` 来自不同版本时，调用方和库使用的数组步长不同，第二个
  目标或第二个事件的 `class_name/event_name` 会被解释成无效地址，随后构造字符串时崩在
  `strlen`。这也解释了问题只在部分 RK3588 部署和多目标/多事件场景暴露。

#### 修改

- `media_agent_event.h` 新增 `EVENT_API_ABI_VERSION`、`event_api_layout_t` 和
  `event_process_v2`。调用方传入 ABI 版本及 frame/object/request/alarm 各结构体尺寸；事件库
  在解引用任何数组前完成一致性校验，不一致返回 `-2` 并记录实际/期望尺寸。
- 保留原 `event_process` 符号用于旧调用方兼容；本仓库 `EventPostStep` 已切换为
  `event_process_v2`，后续 RK3588 重新编译时会自动启用保护。
- 两个处理入口都在参数检查前将 `out_alarms=nullptr`、`out_alarm_count=0`，错误返回不会把
  旧输出留给调用方；`camera_id/class_name/event_name/config_path` 的空指针分别按默认相机、
  空类别、跳过空事件和无请求配置处理。
- `EventPostStep` 不再把 protobuf 字符串直接跨接口传递：事件名、模型配置路径、检测类别名
  和相机 ID 都由当前调用栈或成员容器显式持有，且预留容量后再绑定 `c_str()`，消除容器移动
  或配置对象生命周期造成的悬空风险。

#### 验证与部署

- 新增事件 API 回归：伪造 `event_object_t` 尺寸不匹配时返回 `-2` 且输出清零；camera、类别、
  事件名均为 `nullptr` 时安全返回。92 的 SDK 202606 容器内 algorithm 和完整 media_agent
  均以 riscv64 目标编译安装通过；127 板端 `event_api_test` 完整通过。
- 新的 `media_agent` 与 `libcdky_event.so` 已成对部署到
  `/home/ubuntu/workspace/test/media_agent`，SHA-256 分别为
  `158719eb2a64aadf06b12d169e1696193b61339b9ff6cbf57e24d352074a5219` 和
  `7a99f546db3df4bbb465b16a734d03394eaa29c87cf4bac88c9581ee29bbccd9`；旧文件备份在
  `/home/ubuntu/workspace/test/backups/media_agent_before_event_abi_20260828_1358`。
- 替换后真实平台任务自动恢复，区域入侵、聚集、打架和火焰事件均产生告警，未出现
  `event_process_v2` ABI 拒绝或进程崩溃。`smart-guard-edge.service` 未重启，真实平台 socket
  `/opt/smart-guard/run/media-agent/media_agent.sock` 保持存在。

## 2026-08-27

### 1. 反光衣反例事件与按跟踪 ID 的单次入区报警

#### 目标

- `vest-detection` 从“检测到 vest 报警”改为“检测到人员后，在人员框内未找到 vest 时报警”。
- `target_detection` 和新的反光衣事件类型均可选择按 `tracker_id` 过滤：同一目标连续处于 ROI 内只报警一次，离开 ROI 后即使 ID 不变，再进入仍重新报警。

#### algorithm

- 新增独立事件类型 `nested_absence_detection`，通过 `primary_labels`、`secondary_labels` 配置两级标签。二级目标框中心位于一级目标框内即认为匹配；无匹配的一级目标进入与 `target_detection` 一致的滑动窗口，报警证据对象为一级目标。
- `target_detection` 与 `nested_absence_detection` 新增 `track_id_filter_enabled`。开启后按正数 `tracker_id` 独立维护窗口及入区生命周期；明确检测到目标在 ROI 外时立即重新武装，短时漏检继续使用 `confidence_grace_ms`，`tracker_id == 0` 不参与该过滤模式。
- 默认配置保持该开关关闭以兼容旧事件；`area-intrusion` 和 `vest-detection` 显式开启。
- `vest-detection` 改用 `primary_labels: ["Person"]` 与 `secondary_labels: ["vest"]`；`Person` 大小写与 `ppe_safety` 模型实际类别名一致。中文描述改为“未穿反光衣”。
- `event_api_test` 增加两级框内匹配、二级框在一级框外、无二级目标、滑动窗口、连续入区去重、不同 ID 独立报警和同 ID 离区重入等回归用例。

#### vision-pipeline

- `server/config/Event.yaml` 与 algorithm 配置保持一致。
- `scripts/eic7700/package.py` 的事件标签校验按事件类型执行：`target_detection` 校验 `target_labels`，`nested_absence_detection` 联合校验 `primary_labels` 和 `secondary_labels`，避免 `vest-detection` 平台包重新生成时被旧的单层标签约束拒绝。
- 变更已同步到 91 服务器 `/home/cdky/workspace/gitlab/vision-pipeline`，Python 语法与命令入口检查通过；本次未重新量化或生成模型包。

#### 构建、部署与验证

- 92 服务器 SDK `202606` 容器：`algorithm` 执行 `./scripts/build.sh --target riscv64 --jobs 16 --install` 通过。
- 同一容器：`media-agent` 执行 `./scripts/build.sh --target riscv64 --jobs 16 --install` 通过。
- 127 EIC7700 板端：RISC-V `event_api_test` 使用 algorithm 独立安装库及 media_agent 最终安装库分别运行通过。
- `media_agent`、`libcdky_event.so` 和 `config/Event.yaml` 已部署到 `/home/ubuntu/workspace/test/media_agent`；`ldd` 无缺失依赖，`--help` 可运行，5 秒启动/TERM 冒烟测试完成并正常退出。非 sudo 冒烟测试因既有目录权限无法写日志或连接平台 socket，程序自动回退控制台日志，不影响进程启动与优雅退出。
- 按任务说明，本次未以 EIC7700 `ppe_safety` 模型的 `Person` 检测效果作为深度验收项。

### 2. YOLOv8 检测模型 PT/EIC7700 量化精度损失评估

> 本事项按“基线评估 → 类别字典修复 → 未过滤输出与阈值分析 → 高置信度量化修复”的顺序推进；最终发布结论以最后一个阶段为准，0.15 阈值方案已被后续 INT16 量化方案取代。

#### 目标与统一口径

- 使用 91 服务器 `data/dataset/coco/images/val` 的完整 200 张带标签数据，在 PT 和
  EIC7700 最终 pkg 上执行同批样本评估；共有 1535 个 GT 框、77 个实际出现类别。
- 两端统一输入 512、候选导出置信度 0.001、NMS IoU 0.7、max detections 300。
- 使用 pycocotools 的 COCO bbox 口径计算 mAP50-95、mAP50、mAP75、APs/APm/APl、
  AR@1/10/100 和 ARs/ARm/ARl；另在生产置信度 0.55 下计算 P/R/F1。
- 无标签 `car.mp4` 共对齐 617 帧，在相同 0.25 置信度下按同类别、IoU 不低于 0.5
  一对一匹配，计算保留率、PT-only、Board-only、框 IoU 和置信度偏差。

#### vision-pipeline

- 扩展 `scripts/inference/test_yolov8.py`：`--source` 支持图片、目录、视频、RTSP
  和摄像头；增加 `--iou`、`--max-det`、`--frame-limit`、`--vid-stride`、
  `--output-dir`、`--jsonl`、`--save-txt` 等参数。
- PT 结果保存版本化 `predictions.jsonl` 和包含模型 SHA-256、推理参数、记录数的
  `run_metadata.json`；可同时保存带框图片或视频。
- 新增独立目录
  `evaluation/yolov8_det_quantization`，包含统一结果解析、COCOeval、固定阈值指标、
  无标签一致性、三栏图片/双栏视频渲染、报告生成、91/127 执行脚本和完整使用手册。
- 明确 JSONL 坐标契约：PT 为 `xyxy_pixels`，板端为 `xywh_normalized`，必须携带
  原图宽高。修复旧 `calculate/evaluate_results.py` 一类流程可能把板端归一化
  `[x,y,w,h]` 误当像素 `[x1,y1,x2,y2]` 的风险；本次未复用该旧结果。
- 版本化报告和证据保存在
  `evaluation/yolov8_det_quantization/reports/2026-08-27`；完整大文件保存在 91
  服务器同目录的 `work` 下。

#### algorithm

- `eic7700_stream_infer_test` 的图片、视频和 RTSP JSONL 增加 schema 版本、原图宽高、
  source_name、frame_index 和明确的 `xywh_normalized` 坐标格式。
- JSON 输出改用 nlohmann/json 构造，避免路径或类别名特殊字符破坏 JSONL。
- `--save-visuals` 在视频/RTSP 下默认生成
  `output-dir/visualized.h264`；图片目录继续保存逐图 JPEG。
- 板端实测确认 EIC7700 VPS 单帧矩形硬件上限为 8：8 框完整处理 617 帧，9 框返回
  `ES_VPS_Rectangle` 错误。因此默认值由 128 修正为 8，并对参数范围 0 至 8 做校验。
  完整候选框仍全部写入 JSONL，不受硬件可视化上限影响。

#### 实测结果

- PT 模型 SHA-256：
  `1f47a78bf100391c2a140b7ac73a1caae18c32779be7d310658112f7ac9aa78a`。
- EIC7700 pkg SHA-256：
  `88da955f240793e77fb83f0ed2fe1fe8a3c259612dd90698ea17dd6cbdee57e8`。
- 200 张带标签集：
  - PT：mAP50-95=0.4474，mAP50=0.6136，AP small=0.1594。
  - EIC7700：mAP50-95=0.0248，mAP50=0.0321，AP small=0.0071。
  - 差值分别为 -0.4226、-0.5815、-0.1524；生产阈值 recall 从 0.3954 降至
    0.1427，small recall 从 0.0694 降至 0.0184。
  - 0.25 阈值下 PT 输出覆盖 74 类，EIC7700 仅覆盖 4 类：person、car、bus、truck。
    匹配框平均 IoU 为 0.9232，但总体保留率仅 0.2936，说明框位置不是主要矛盾。
- `car.mp4`：617 帧全部对齐；EIC7700 相对 PT 总体框保留率 0.5048，小目标保留率
  为 0，PT-only 4966，Board-only 127，匹配框平均 IoU 0.9594。
- 结论：当前包并非只有小目标轻微精度损失，而是量化/编译/DSP 后处理链路存在整体
  类别召回塌缩，不满足发布条件。阈值调整不能恢复缺失类别；下一步应按相同样本分别
  检查量化 ONNX、EsAAC 三个 int16 输出头、144 通道的 DFL/class 排列、ofmap 顺序和
  DSP sigmoid/class 参数。

#### 构建与运行验证

- 92 服务器 SDK 202606 容器内
  `./scripts/build.sh --target riscv64 --jobs 16 --install` 交叉编译安装通过。
- 127 开发板带标签目录 200/200 张处理完成，平均 13.59 张/秒。
- 127 开发板 `car.mp4` 指标采集 617/617 帧完成，平均 56.89 FPS；8 框硬件可视化
  617/617 帧完成，平均 54.75 FPS，生成约 13 MB H.264。
- 91 服务器 PT 带标签推理 200/200 张完成，无标签视频 617/617 帧完成；COCOeval、
  逐框 CSV、200 张三栏图片、617 帧双栏 MP4 和中文报告全部生成。

#### 阶段补充：`class_names` 根因修复与同批数据复测

- 最终根因不是 NPU 只产生 4 类，也不是 DSP 只支持 4 类。旧
  `weights/eic7700/coco/coco_detect_eic7700_1_4.pkg` 的 `num_class=80`，但包内
  `class_names` 字典仅包含 `0/2/5/7`。运行时已按 80 类完成 NPU/DSP 解码，其他
  76 类在 `EdgeInfer` 公共结果边界因类别名为空而被过滤，所以观测结果固定只剩
  person、car、bus、truck。
- 问题来源为 `scripts/eic7700/package.py`：模型级包错误复用了 COCO 事件级公开
  类别裁剪规则。现已分离两类契约：
  - `weights/eic7700/<task>` 的源 JSON 和模型级 pkg 使用字符串类 ID 到标签名的
    字典，并完整包含 `0..num_class-1`，用于独立推理和量化精度评估；
  - `weights/eic7700_platform` 的事件级 pkg 同样使用字典格式，COCO 事件包仍只
    公开 `0/2/5/7`，保持既有 media_agent 事件输出范围。
- `platforms/eic7700/quantize/eic7700_pipeline.py` 从生成源头改为输出字典格式；当前
  `weights/eic7700` 下 10 个模型类型的运行时 JSON 已全部转换为完整字典。
- `scripts/eic7700/audit.py` 新增强制回归：源 JSON 必须是完整字典；模型级 pkg
  必须包含全量 ID；事件级 pkg 独立检查允许公开 ID，防止两套规则再次混用。
- 91 服务器已重新生成全部 10 个模型级包和 21 个可用事件级包，并通过全量审计。
  新 COCO 模型级 pkg SHA-256 为
  `2924d94f0b81a296d836a8e1497ddf26258792048406400b2c224ad5ce93e8e8`；包内
  `class_names` 为字典且含 80 个键 `0..79`。COCO 平台事件包仍为字典键
  `0/2/5/7`，同源事件包摘要一致。
- 新 COCO 包已部署到 127 板端，并复用原 200 张 val 与 617 帧 car.mp4 重跑：
  - EIC7700 在置信度 0.25 下的类别覆盖由 4 类恢复至 73 类，PT 为 74 类；
  - EIC7700 mAP50-95 从 0.0248 恢复至 0.3900，mAP50 从 0.0321 恢复至
    0.5349，AP small 从 0.0071 恢复至 0.1176；
  - 相对 PT 的真实剩余差值为 mAP50-95 `-0.0574`、mAP50 `-0.0787`、
    AP small `-0.0418`；一致性保留率由 0.2936 提升至 0.7267，小目标保留率由
    0.2427 提升至 0.5097；
  - car.mp4 的结果不变：场景在比较阈值下本来就主要只有 person/car/bus/truck，
    因而不能单独暴露标签裁剪缺陷，也不能代替带标签多类别数据集评估。
- 修复后板端 200/200 张完成，平均 12.92 img/s；car.mp4 617/617 帧完成，平均
  56.34 FPS；`smart-guard-edge` 测试后已恢复为 active。
- 报告、机器可读指标、逐框差异 CSV 与更新后的对比图片保存在
  `evaluation/yolov8_det_quantization/reports/2026-08-27`；91 的完整结果分别位于
  `work/analysis_labeled_full_labels` 与 `work/analysis_car_full_labels`。

#### 阶段补充：`car.mp4` 未过滤输出修复、阈值扫描与小目标优化

- 继续检查旧 `car.mp4` 结果发现，`run_board.sh car` 虽传入
  `--confidence 0.001 --iou-thresh 0.7 --topk 300`，但旧
  `eic7700_stream_infer_test` 仅在图片模式调用 `prepare_evaluation_configs()`；视频和
  RTSP 直接用 pkg 初始化。结果是命令行 confidence 只在最终列表再次过滤，DSP 已按
  pkg 内 `conf_thresh=0.55` 不可逆地删除低分候选，旧 JSONL 不能代表未过滤输出。
- `algorithm/eic7700Infer/tests/eic7700_stream_infer_test.cpp` 已统一图片、目录、视频和
  RTSP：先解包模型、解析实际路径、把 confidence/IoU/topk 写入临时运行配置，再初始化
  `EdgeInfer`。帮助文本同步明确三个参数均覆盖模型后处理配置。
- 92 服务器 SDK `202606` 容器重新执行 algorithm 交叉编译安装成功；新测试程序 SHA-256
  为 `9d903ece161bb5136360f3a8f336eb998843761bddd401ff9d556b1d8932ba09`，已部署到
  127 的 `/home/ubuntu/workspace/test/algorithm/bin/eic7700_stream_infer_test`。
- 修复后以 confidence `0.001`、NMS IoU `0.7`、topk `300` 重跑 617 帧，板端导出
  123045 个候选（旧结果仅 5190 个）。固定 PT 参考 confidence=0.25 后：
  - 板端阈值 0.001：总体保留率 0.9788，小目标 55/55、保留率 1.0000；
  - 板端阈值 0.15：总体保留率 0.9095，小目标保留率 0.8182；
  - 板端阈值 0.25：总体保留率 0.8427，小目标保留率 0.6000；
  - 原阈值 0.55：总体保留率 0.5048，小目标保留率 0。
- 新增 `analyze_consistency_thresholds.py`，固定 PT 参考集合后扫描板端阈值，并输出总体、
  small/medium/large 的保留率、一致性 Precision/F1、IoU 和置信度偏移 JSON/CSV；新增
  `analyze_operating_thresholds.py`，用真实 YOLO 标签分别扫描 PT 和板端 P/R/F1。
- 200 张有标签集的板端阈值扫描显示：总体 F1 在 0.20 至 0.25 附近最高；小目标优先时
  0.15 的 small recall=0.2143、small F1=0.2796，优于 0.25 的 0.1633/0.2556。
  结合 `car.mp4` 小目标保留率从 0.6000 提升至 0.8182，本次将通用 COCO 模型级 pkg
  默认 `conf_thresh` 从 0.55 校准为 0.15。事件级 pkg 仍使用 Event.yaml 中各事件的
  业务阈值，没有随模型级评估包改变。
- `configs/eic7700_pipeline.json` 为 coco 固化 `conf_thresh=0.15`；
  `scripts/eic7700/quantize.sh` 现在把 manifest 中每个模型的 conf/iou/topk 传给量化配置
  生成步骤，避免重新量化时退回全局默认 0.55。
- 最终通用 COCO pkg SHA-256 为
  `b5d7efabf9752f374fdad6a245423469da47f017bc9308dbc0ae5cb7894d8fe9`，包内
  `class_names` 是完整字典 `0..79`，`conf_thresh=0.15`。无命令行阈值覆盖的板端默认
  pkg 回归完整处理 617 帧、平均 56.59 FPS；相对 PT 0.25 参考集合总体保留率 0.9072、
  小目标保留率 0.8182。
- COCO 标准 AP 仍使用 0.001 未过滤候选计算，未通过工作阈值掩盖量化误差：PT/板端
  mAP50-95 分别为 0.4474/0.3900，mAP50 为 0.6136/0.5349，AP small 为
  0.1594/0.1176。阈值优化解决的是置信度偏移导致的部署漏检，不会改变这些 AP 结论。
- 完整 JSONL、阈值扫描和指标保存在 91
  `/home/cdky/workspace/gitlab/vision-pipeline/evaluation/yolov8_det_quantization/work`；可提交的
  报告与 JSON/CSV 证据保存在 `reports/2026-08-27`。板端测试结束后
  `smart-guard-edge` 已恢复为 `active`。

#### 阶段补充：YOLOv8 检测高置信度量化根因修复（取代 0.15 阈值方案）

- 前一节将模型级 pkg 的生产阈值从 0.55 调到 0.15，只能绕过置信度下偏，不能修复量化
  数值误差。本节正式取代该发布方案：通用 COCO 模型级 JSON/pkg 已恢复
  `conf_thresh=0.55`，低阈值只保留为 AP 导出和诊断手段。
- EsQuant 精度分析显示，旧 INT8 的单层 reset cosine 约 0.9999，但 graphwise cosine
  随网络逐层累积，最差在 `/model.6/m.1/cv2/conv/Conv` 附近降至 0.82559。匹配框 IoU
  较高但分类置信度整体负偏，小目标的弱分类响应最先跌破 0.55，这是高阈值保留率下降的
  根本原因；输入预处理、类别映射和 DSP 阈值覆盖问题均已独立排除。
- `platforms/eic7700/quantize/eic7700_pipeline.py` 新增全局 `--quantized-dtype`、
  `--nodes-i8`、`--nodes-fp16`、optimization/bias 选项及精度节点互斥校验；默认校准来源改为
  train-only，禁止默认混用 val。`run_all.sh` 和 Docker 包装同步透传这些参数，并修复容器
  `/workspace` 默认误挂载到 quantize 子目录的问题。
- 正式 COCO 方案使用 train 200 张校准、全局 INT16，输入与第一个 Conv 保持 INT8 兼容
  VPS，三个检测输出头为 INT16，校准采用 `mse_eic` 和默认 requant `mean`。
- 同一 COCO val 200 张：mAP50-95 `0.389957 -> 0.397005`，mAP50
  `0.534868 -> 0.547527`，AP small `0.117624 -> 0.143335`；PT 分别为
  `0.447394/0.613566/0.159446`。
- PT 与板端同为 0.55：有标签总体保留率 `0.791483 -> 0.813510`，小目标
  `0.486486 -> 0.594595`，置信度偏差 `-0.027257 -> -0.011025`；`car.mp4` 总体
  `0.823949 -> 0.866910`，small `0/2 -> 2/2`，medium `0.697434 -> 0.805043`，
  置信度偏差 `-0.013286 -> +0.002264`。所有改进均未降低 0.55。
- FP16 主干图可以量化，但 SDK 202606 EsAAC 在 `AllocateMemoryPass.cc:354` 因 BiasAdd
  缺少 `auxAttr` 编译失败；`requant_mode=max` 对 car 保留率仅提高约 0.00055，均未采用。
- 新 INT16 正式包以包内默认 0.55 直测 `car.mp4` 617/617 帧，平均 34.11 FPS
  （实验运行为 29.92 FPS）、约 25 MB；仍存在 PTQ 残差。若验收门限更严格，应扩充
  train 校准集到约 1000 张并覆盖小目标/密集/逆光分布，仍不足时采用 QAT，禁止再次用
  低生产阈值代偿。
- 正式 pkg SHA-256：
  `aff967d6ee2e6af01aeceabb65a9587bc044f826d7352680fcc6ab661f2931ae`；model：
  `cd646cfcce0730ca7684f610dc751c2d6efb3775eda676f8934d3f963cc2a802`；量化表：
  `a9fdf6f18080c29ad63deaae8d1a1bbd1a015d8b96f248b7713e36812f6fed12`。
- 7 个依赖 COCO 的事件包已用同一 INT16 模型重新打包并部署，统一 SHA-256 为
  `1b99145efc759f56ce95addf121025144988be06c6fa0560f4bbdcb7c3abfded`；91 全量模型级与
  事件级包审计通过，127 测试后 `smart-guard-edge` 已恢复为 `active`。
- 完整报告与机器可读指标保存在
  `evaluation/yolov8_det_quantization/reports/2026-08-27`；91 完整运行目录为
  `work/analysis_labeled_train_i16_mse` 和 `work/analysis_car_train_i16_mse_same055`。

### 3. 区域入侵跟踪 ID 漏报、重复报警与多目标告警节流修复

#### 根因

- ByteTrack 用历史模型的固定类别编号 `3/4/5` 选择 person/motorbike 初始化阈值，无法适配
  COCO `person=0` 等新模型类别表；默认初始化阈值又高于 media_agent 实际保留检测结果的
  0.25 阈值，导致 0.25～0.5 的持续目标始终无法建立轨迹、`tracker_id` 长时间为 0。
- ByteTrack 已完成检测框与轨迹的内部匹配后，`MediaAgentTracker` 又用固定 IoU 0.3 做第二次
  贪心匹配。密集目标中第二次匹配可能丢失或错配内部已经确定的 ID。
- 事件模块把“同 ID 已检测到但置信度暂时低于 ROI 阈值”当作“目标已离开 ROI”，立即清除
  已报警锁存；置信度恢复后同一 ID 会再次报警。
- 跟踪过滤分支没有调用全局 `event_interval_ms`，多个目标同时满足窗口时可在连续帧快速报警。

#### 修改

- 跟踪初始化完全移除历史 `3/4/5` 类别分支，统一使用模型无关的通用阈值；旧的
  person/motorbike 字段只保留接口兼容。media_agent 明确将 tracker 的
  `min/high/person/motorbike` 阈值与推理输出最低保留阈值 0.25 对齐，持续低分目标仍需满足
  `n_init=3` 才确认。`EsTracker.yaml` 和内置默认值同步为 0.25。
- ByteTrack 在内部关联完成后直接返回每个 detection 的准确 track ID，删除上层第二次 IoU
  重匹配，避免密集目标中 ID 丢失或串配。
- `target_detection` 与 `nested_absence_detection` 将 ROI 几何关系和置信度判断分离：同 ID
  在区域内发生置信度抖动时不累计有效帧，但保留当前入区及已报警状态；明确检测到 ROI 外
  立即重新武装；完全漏检超过新增 `track_exit_grace_ms`（默认 2000 ms）才视为离区。
- 跟踪过滤事件的所有 ID 共用一个 `event_interval_ms`。每次间隔最多按 ID 顺序消费一个当前
  帧仍有效且滑动窗口仍满足的目标；等待期间消失或窗口失效的 ID 不延迟补报。
- 修复事件时间戳倒退时无符号减法溢出的边界行为。

#### 验证与部署

- 新增回归覆盖：class_id=0、置信度 0.30 的目标在 0.25 阈值下确认并保持准确 ID；同 ID
  区域内低置信度后恢复不重复报警；显式离区再进入可重新报警；ID 1/2/3 同时就绪时按
  500 ms 间隔依次消费，第三个 ID 在轮到前消失则不报警。EIC7700 板端
  `tracker_api_test`、`event_api_test` 均通过。
- 92 服务器 SDK 202606 容器内，algorithm 与 media_agent 均按
  `./scripts/build.sh --target riscv64 --jobs 16 --install` 交叉编译安装通过。
- 127 板端使用 91 的循环 `car.mp4` 做完整链路测试，最终版本日志确认 tracker 以
  `min_thresh=0.25 high_thresh=0.25` 初始化；区域入侵报警从 22:02:52 起严格按约 5 秒输出，
  告警 ID 依次为 4、35、62、86、120、167、186、210、246、267 等，同一连续入区 ID
  未重复消费。
- 对长视频 P1.mp4 未等待完整 1960 秒，而是直接使用 91 已循环推送的当前有效片段进行约
  4 分钟验证；人员目标在 20 秒内建立正 ID 并产生告警，后续仅在仍满足窗口时按 5 秒或
  更长间隔输出。最终 0.25 跟踪阈值版本又做了约 30 秒短片段回归，告警 ID 为 2、3、9、11，
  未出现全程 ID 0 导致的完全漏报。
- 最终部署文件 SHA-256：`media_agent`
  `6157c989435bb9616d4abc7cd3bda11ab4295b668a7fb1d7516b8c1221f0ce61`；
  `libcdky_track.so`
  `73c12db08d7237701038e41d4e9fee0830e0b4cdbb555be8e47e721be492f279`；
  `libcdky_event.so`
  `d8414fb322997b54e67cc725bacd9e99837c90336a5e9066ad5cf9687e5ed902`。
- 部署前版本已备份到 127：
  `/home/ubuntu/workspace/test/backups/media-agent-track-interval-20260827-2148`。

## 2026-08-26

### 1. EIC7700 YOLOv8 Pose 七类行为事件

#### 目标

依据 `proj/media-agent/third_party/algorithm/算法研发进度表.xlsx` 的“事件支持”页，实现 YOLOv8 Pose COCO-17 相关事件，并按事件编码生成独立 EIC7700 平台模型包。事件包括：

- `people-falling`
- `abnormal-posture`
- `fight-detection`
- `help-gesture`
- `posture-state`
- `prolonged-lying`
- `dangerous-zone-posture`

#### algorithm

- 扩展 `event_object_t`，增加固定容量的 COCO-17 关键点数组与数量字段；内部 `ObjectMeta` 同步携带关键点。
- EIC7700 兼容推理接口将 typed Pose 结果转换为旧 `object_result` 时保留 17 个关键点，避免关键点在兼容层丢失。
- 新增通用 `pose_behavior` detector。所有 Pose 事件共享关键点校验、人体尺度归一化、姿态分类、跟踪状态和时序窗口，通过 YAML `behavior` 选择具体规则，新增同类事件不再需要复制工厂分支。
- 摔倒采用“站立前态 + 躯干转水平 + 髋部下降 + 倒地持续”的时序规则；静态躺卧不直接判为摔倒。
- 异常姿态、姿态状态和危险区域动作采用躯干角度、膝关节角度、髋膝相对位置和框宽高比联合判断，并进行持续时间确认。
- 举手求助采用手腕相对肩部的归一化高度与持续时间判断。
- 长时间倒地增加持续躺卧及人体中心稳定性判断。
- 打架采用多人接近、肢体归一化速度、肢体到对方躯干接近三类线索及持续时间联合判断；当前为 Pose 时序启发式实现，为后续专用时序模型保留同一事件编码和替换边界。
- 危险区域动作默认要求存在有效 ROI；无 ROI 时拒绝触发，防止全画面误报。
- `config/Event.yaml` 增加 `event_type_defaults.pose_behavior` 和七个事件配置，关键点阈值、姿态阈值、时间窗、位移、多人交互等参数均可配置。
- `Event.yaml` 已为所有新增 Pose 公共字段和事件专用字段补充行内注释，明确单位、归一化方式、坐标方向、合法取值及触发语义。
- 单元测试增加七类 Pose 事件的正向和关键时序覆盖。

#### media-agent

- `EventPostStep` 根据 IoU 将原始 Pose 推理对象和跟踪后对象匹配，把 COCO-17 关键点及帧时间戳送入事件模块；跟踪 ID 继续用于跨帧状态管理。
- `tests/server` 增加七个事件编码到模型包路径的映射。
- 模拟器增加 `--events`、`--rtsp-url`、`--output-rtsp-url` 和 `--model-root` 参数，可从命令行构造单路、多事件测试任务，无需修改 Go 源码。
- 新增 `proj/media-agent/docs/Pose事件模拟任务下发与板端验证.md`，记录模型打包、Go 模拟器构建、板端部署、单/多事件任务下发、危险区 ROI 和验收过程。

#### vision-pipeline

- `configs/eic7700_pipeline.json` 将七个事件映射到 `yolov8_pose` 模型源。
- `scripts/eic7700/package.py` 在生成事件包时合并 `event_type_defaults` 与事件级配置，使继承的 `target_labels` 也能正确参与打包。
- 生成以下 `1_4` 事件包：

```text
weights/eic7700_platform/people-falling/people-falling_eic7700_1_4.pkg
weights/eic7700_platform/abnormal-posture/abnormal-posture_eic7700_1_4.pkg
weights/eic7700_platform/fight-detection/fight-detection_eic7700_1_4.pkg
weights/eic7700_platform/help-gesture/help-gesture_eic7700_1_4.pkg
weights/eic7700_platform/posture-state/posture-state_eic7700_1_4.pkg
weights/eic7700_platform/prolonged-lying/prolonged-lying_eic7700_1_4.pkg
weights/eic7700_platform/dangerous-zone-posture/dangerous-zone-posture_eic7700_1_4.pkg
```

- 七个事件包复用相同 Pose 模型；同一次打包中的七个包摘要一致。加入最终事件配置并重新打包后，91 服务器七个包的 SHA-256 均为 `9e92b64ec363b2893110cb8a97fdb0cde1502a4e53f119005d7c2d169c2aa6b3`。
- `docs/use.md` 更新 EIC7700 Pose 事件映射和平台事件数量。

#### 验证结果

- 92 服务器、SDK `202606` 容器：`algorithm` 执行 `./scripts/build.sh --target riscv64 --jobs 16 --install` 通过。
- 同一容器：`media-agent` 执行 `./scripts/build.sh --target riscv64 --jobs 16 --install` 通过，验证新关键点 ABI 与主工程集成。
- 92 服务器容器原生构建：`ctest --output-on-failure` 共 3 项全部通过，其中 `event_api_test` 覆盖七类 Pose 事件。
- 91 服务器 Go 工具链：`make server` 和 `go test ./server ./proto ./cmd/server` 通过；新增的事件编码解析/去重/非法输入测试通过，并成功生成静态链接的 RISC-V `server_riscv64`。
- 模拟任务服务、protobuf、事件配置及验证文档已统一放置在 91 服务器 `/home/cdky/workspace/gitlab/vision-pipeline/server`。
- 本地 `proj/media-agent/third_party/vision-pipeline/server` 同步保存同一套可版本化源码；`bin/` 和生成的 `pb/*.pb.go` 由 `.gitignore` 排除。
- `vision-pipeline`：七个事件包生成成功；`scripts/eic7700/audit.py` 全量审计通过。`mask-detection`、`smoking-detection` 仍按既有规则标记为无可发布权重，与本次变更无关。
- EIC7700 板端真实 RTSP 的首轮验证结果见下方“板端告警修复与实测补充”；后续仍应使用现场摄像头样本持续标定阈值。

#### 阶段补充：板端告警修复与实测补充

- 根因定位：事件层此前直接丢弃 `tracker_id == 0` 的 Pose 对象；主跟踪器阈值高于事件阈值，且遮挡场景会发生 ID 跳变，导致时序条件无法累计。条件偶发失败时也未使用 `confidence_grace_ms`，单帧漏点会立即清零。
- `pose_behavior` 增加内部人体空间关联：优先复用外部跟踪 ID，未确认或 ID 跳变时通过框 IoU 与人体尺度归一化中心距离继承状态。新增 `pose_match_iou_threshold`、`pose_match_center_distance_ratio`，均已在 `Event.yaml` 注释单位与含义。
- 所有单人 Pose 行为使用 `confidence_grace_ms` 容忍短时漏检；打架的交互对状态同样保留宽限窗口。跌倒转变被短时锁存，在倒地确认阶段不再要求每一帧都重新找到站立历史。
- 关键点特征允许单侧肩或髋被遮挡，只要有效关键点总数达标；降低侧视、遮挡场景漏报。
- 下蹲由原来的“膝角或髋膝距离”改为“膝角/髋膝距离 + 腿部收缩 + 人体框垂直压缩”联合判断，新增 `crouching_max_leg_extension_ratio`、`crouching_min_aspect_ratio`，消除交叉腿正常站姿误报。
- 事件告警日志增加姿态、躯干角、框宽高比、腿伸展率和举手数，便于现场阈值标定。
- 单元回归新增：空跟踪 ID、ID 跳变、短时漏点、跌倒锁存、单侧肩遮挡、交叉腿负样本和真实下蹲正样本；EIC7700 板端 `event_api_test` 全部通过。
- 真实链路验证：91 模拟任务服务向 127 板端下发任务，七类事件均经 Pose 推理和事件模块产生 `MSG_ALARM`。正常直立单人负样本连续 30 秒无告警。
- 测试码流兼容性：原始 1080p H.264 直接复制会使板端 VDEC 返回 `mem_err=1`；转为 1280x720、Constrained Baseline、无 B 帧、单参考帧后解码与推理稳定。相关 FFmpeg 参数和日志目录权限处理已写入 `vision-pipeline/server/Pose事件模拟任务下发与板端验证.md`。
- 最终验证：92 的 SDK `202606` 容器中 `algorithm` 与 `media-agent` 交叉编译安装通过；板端七类正样本告警通过，正常站姿负样本通过。
- 91 服务器按最终 `server/config/Event.yaml` 重新生成七个事件包并完成全量审计；最终包已同步到 127 板端，使用新包复测 `prolonged-lying` 告警通过，任务心跳显示 `success=1 failed=0`。
