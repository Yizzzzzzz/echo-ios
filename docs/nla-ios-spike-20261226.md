# Echo iOS 本地逐字对齐可行性验证

2026-12-26 · 方案第 3.5 节 · **No-Go，本批不集成**

缺少两项放行证据。其一，未在 iPhone 13 的 Release 构建中运行原模型，无法确认后端注册、实际输出和负载。其二，未取得可复跑的安卓逐阶段金标准，无法判定跨端逐字时间是否一致。任一缺口都足以阻止放行。此次没有观察到模型在 iOS 上执行失败，因为尚未在 iOS 上执行。

本轮仅做只读检查。Echo 继续使用已有行歌词、B 站 CC、QQ QRC 和网易云 YRC 等真实逐字来源。未接入运行时、模型、下载、开关、缓存或对齐入口，也未用字符均分生成时间。

## 资源与安卓实现

在 Linux 上读取 `~/workspace/echo-models/nla-v1/`。用 `wc -c`、`sha256sum` 和 Python 标准库分别核对实物、方案第 3.1 节、同目录 `nla-manifest.json` 及安卓 `NlaAlignmentManifest.DEFAULT`。两种配置 `light` 和 `standard` 共用同一模型，符号数为 127。

| 文件 | 实测字节 | 实测 SHA-256 | 与三处清单对照 |
|---|---:|---|---|
| `nla-t-v1.pte` | 2,427,000 | `3bcd668f11c152dd4aa02f4e1d1ef9a4cb164f80f189987c200a10d389106418` | 一致 |
| `nla-pron-v1.bin` | 4,249,485 | `abfd6ebf55ffe083e7ebd3e15e123df621db54eb2fb00c58a41130b38b97a5f5` | 一致 |

两文件合计 **6,676,485 字节**，运行时和安装增量另计。可在资源目录复查。

```sh
wc -c nla-t-v1.pte nla-pron-v1.bin
sha256sum nla-t-v1.pte nla-pron-v1.bin
strings -a -t d nla-t-v1.pte | grep -E 'Backend|aten::|forward'
od -An -tx1 -N16 nla-t-v1.pte
od -An -tx1 -N8 nla-pron-v1.bin
```

安卓基线为 `echo-neriplayer` 的 `ec8e3e7c22c1d765c034336d92266b1259929682`。核对了以下源码，未构建或运行 APK。

- `gradle/libs.versions.toml:68,161` 与 `modules/lyrics/build.gradle.kts:18–20` 声明 `org.pytorch:executorch-android:1.5.1`。运行时随 APK 引入。`NlaAlignmentManifest.kt:25–94` 的必需下载项只有模型和发音表。清单中的旧 ABI ZIP 不能用于 iOS。
- 以下 Kotlin 文件位于 `modules/lyrics/src/main/java/moe/ouom/neriplayer/lyrics/alignment/`。`NlaCoreContract.kt:8–42` 规定 16 kHz 单声道、20 秒块、16 秒步长、4 秒重叠，Mel 每帧 10 ms，logits 每帧 20 ms。`NlaWordAligner.kt:166–176,208–249` 加载模块、传入按频带展开的 Float32、调用 `forward` 并读取首个输出，最后释放模块。长度检查仅要求至少 127,000 个元素。
- 按 `NlaPronunciation.kt:20–61,115–149` 用 Python 逐段读取小端 `NPR1`。中文音节表 408 项，27,648 个映射索引均在界内，英文词表 124,926 项，规则 43 条，假名 96 项，日文条目 193,588 项。列长度与分段长度相符，正好读至文件末尾。发音选择和 UTF-16 区间仍需按样本比对。

## 原模型静态检查

`strings` 命中 83 处 `XnnpackBackend`，首处字节偏移为 23,184。`aten::split_with_sizes_copy`、`aten::expand_copy`、`forward` 各一处，偏移依次为 27,500、27,552、72,128。

进一步按 [v1.5.1 的程序格式](https://raw.githubusercontent.com/pytorch/executorch/v1.5.1/schema/program.fbs) 和 [标量类型定义](https://raw.githubusercontent.com/pytorch/executorch/v1.5.1/runtime/core/portable_type/scalar_type.h)，用 Python `struct` 读取小端 FlatBuffer。文件标识为 `ET12`，`Program.version` 为 0，只有一个 `forward` 执行计划。沿 `inputs/outputs → values → Tensor` 读取张量，沿 `chains → instructions` 按索引分别回查 `operators`、`delegates`，得到下表。

| 静态字段 | 实测声明或指令数 |
|---|---|
| 输入，值索引 108 | 标量 6（Float32），形状 `[1,80,2000]`，维序 `[0,1,2]` |
| 输出，值索引 581 | 标量 6（Float32），形状 `[1,1000,127]`，维序 `[0,1,2]` |
| 委托 | 83 个 `XnnpackBackend` 条目，83 条委托调用指令 |
| 非委托算子 | `aten::expand_copy.out` 132 条，`aten::split_with_sizes_copy.out` 16 条 |

静态形状符合安卓契约。上述数字仅描述序列化程序。它们无法证明实际导出工具的精确版本、委托内部量化内核可用性、运行时注册、实测张量布局、数值有限性或 20 ms 帧距的准确性。安卓构建注释声称导出版本锁定到 1.5.1，仍需导出记录佐证。

## iOS 运行时与许可

- Echo 的 `project.yml` 以 iOS 17 为最低版本。可访问的 [ExecuTorch 官方 iOS 文档](https://docs.pytorch.org/executorch/stable/using-executorch-ios.html) 以 `swiftpm-1.5.1` 为 SPM 分支示例，说明提供预构建的 Debug 和 Release XCFramework、设备和模拟器支持，以及 Swift 和 Objective-C 接口。[XNNPACK 文档](https://docs.pytorch.org/executorch/stable/ios-xnnpack.html) 列出 iOS ARM64 CPU 支持。
- [v1.5.1 发布页](https://github.com/pytorch/executorch/releases/tag/v1.5.1) 标示源码提交 `3b60683`。[发布附件列表](https://github.com/pytorch/executorch/releases/expanded_assets/v1.5.1) 可见 pack、pdsc 和源码，未见可独立确认的 iOS XCFramework 压缩包。源码标签与 SPM 分支须分别锁定。
- 网页查询可读官方文档，但未能读取该分支的 `Package.swift` 或分支 API。终端 `git ls-remote` 连接代理失败。本机没有 Swift、Xcode 或 Apple SDK。**只确认文档提供接入路径**，未确认 SPM 分支修订、包解析、二进制校验值、实际切片、链接注册、调用或安装增量。未验证可信同版 CocoaPods 制品。
- 本地 `nla-NOTICE.txt:1–26` 单列模型为 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/)，注明非商业限制和训练来源 GTSinger、M4Singer、FMA 与 ZIPA。发音表来源分别为 pypinyin 和 pinyin-data（MIT）、CMUdict（BSD 类）、经 unidic-lite 引入的 UniDic（BSD-3-Clause）。后文列出 pypinyin、CMUdict 和 UniDic 的许可文本，发布前还要核对 pinyin-data 适用版本的独立版权声明是否齐全。安卓合并提示不足以替代逐项核查。
- [ExecuTorch v1.5.1 许可](https://github.com/pytorch/executorch/blob/v1.5.1/LICENSE) 为 BSD 条款。安卓 ZIP 中的第三方清单不能代替实际 iOS 制品的依赖审计。分发前须核实用途、署名、来源、许可链接、修改说明、第三方声明、重新导出是否构成改编、适用的相同方式共享义务和渠道附加限制。授权未明确前不分发。

## 复测与放行条件

1. 在独立 iOS 17 试验目标锁定 1.5.1 的 SPM 修订、制品摘要、Xcode 和系统版本，保存解析记录。检查 iPhone arm64 和模拟器切片、Swift 或 Objective-C 调用、Release 链接图和包体增量。必要时改用经核验的同版 XCFramework。先核实 `executorch`、`backend_xnnpack`、上述两个 `.out` 算子及所需优化和量化内核，检查静态注册和 `-force_load` 或 `-all_load` 的实际需要。
2. 在 iPhone 13 上用原文件、固定输入及安卓真实 Mel 验证加载、`forward`、形状、类型、维序、有限值、重复推理和释放，记录失败阶段与缺失符号。先补齐同版内核和注册。若委托不兼容或 CPU 负载超标，只有取得授权源模型、权重和导出配置后才考虑重新导出 portable CPU 或 Core ML 版本，另设 ID 和摘要，记录量化配置并重跑全套测试。[后端分区在导出时完成](https://docs.pytorch.org/executorch/stable/backends-overview.html)，改链接库无法将原图转为 ANE 执行。Core ML 方案须用设备分析工具核实实际计算单元。
3. 用有测试权的中、英、日及混合样本固定音频、原始歌词、实际送入 CTC 的行、资源摘要和版本。覆盖静音、立体声、44.1/48 kHz、短于及恰好 20 秒、跨 18 秒裁剪点、尾块、长歌、CC 停顿和真实行尾。先测安卓重复误差，导出 PCM、Mel、逐块及拼接 logits、音素与路径、估计标记、YRC 和指纹。iOS 分别从相同 PCM、Mel 和 logits 起跑，再做 AVFoundation 端到端对照。检查首帧、编码延迟、下混、重采样、补零、中心裁剪、重复音素、未知词及末行，使用 Echo 的 `LyricsClient.parseYRC` 回读并抽听标注起点。
4. 评估运行时随应用、资源按需下载与资源内置两种方案的首次可用时间、离线复用、安装增量和更新成本。下载应使用可验证的 HTTPS 来源、临时写入、大小和 SHA-256 双校验及成功后替换，验证失败重试。安卓 HTTP 备用源仍需单独评估。完成上述许可和渠道审查。

以下为方案建议的首轮门槛，**各项均无跨端实测结果**。须先记录安卓重复误差并冻结阈值。

| 项目 | 待验证门槛 |
|---|---|
| PCM、Mel | 时间零点、采样数、顺序和填充一致。同 PCM 下 Mel 绝对误差 P99 ≤ 0.0001，另报压缩音频解码差异。 |
| logits | 维度、有效帧数一致且无 NaN 或 Inf。同 Mel 下至少 99.9% 元素满足 `abs(iOS − Android) ≤ 0.001 + 0.001 × abs(Android)`，另报最大值、P99 和峰值帧差。 |
| CTC、YRC | 同 logits 下音素、路径、区间和 YRC 一致。端到端文本、分词、行边界及成功或估计状态逐条核对，词起止误差 P95 ≤ 20 ms、最大 ≤ 40 ms。单列缺词、漏行、失败及估计行，不剔除失败样本。 |
| iPhone 13 Release | 冷启动、热运行、连续三轮及播放中对齐。记录各阶段耗时、实时率、峰值和释放后内存、热状态及卡顿。3～5 分钟歌曲处理耗时低于音频时长，相对仅播放新增峰值 ≤ 200 MiB，内存无持续增长，无 serious 或 critical 热状态、内存警告或播放中断。长音频验证取消和回收。 |

只有可复现构建、原模型或授权替代模型的真机运行记录、安卓金标准及跨端对照、iPhone 13 负载记录、可行的授权分发方案全部齐备且达标，才重新评审 Go。
