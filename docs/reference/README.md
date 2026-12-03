---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: 52d7cbed3339caa07e492f0e7eefab0d_fadfc593eef911f1a20652540072b1e8
    ReservedCode1: lB1hIfOa4fZtoDcVkyKmAiViB3IyyxXIjQS89tO5WQxWnVSpz2864Co69H8jT0TPYxy2a1QO1sGKJ8uJRDIMSUhneHgd8SNe6hBY0EKN3cb0aHQdqepcxp3LvCoWcQwXgB0p0hnsYTQbDFfaBb5uZoR5dHEyL6GA6qnrwFvUfVPlYozvWKCUiWN0NG0=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: 52d7cbed3339caa07e492f0e7eefab0d_fadfc593eef911f1a20652540072b1e8
    ReservedCode2: lB1hIfOa4fZtoDcVkyKmAiViB3IyyxXIjQS89tO5WQxWnVSpz2864Co69H8jT0TPYxy2a1QO1sGKJ8uJRDIMSUhneHgd8SNe6hBY0EKN3cb0aHQdqepcxp3LvCoWcQwXgB0p0hnsYTQbDFfaBb5uZoR5dHEyL6GA6qnrwFvUfVPlYozvWKCUiWN0NG0=
---

# 开源参考项目索引

本目录收录与 NightLift（夜景提亮相机）技术路线相关的开源项目核心源码，仅供开发阶段对照参考。

> **重要：源码许可差异必须先看。** 不同项目的 License 决定了你能怎么用它的代码。

## 许可总览（务必遵守）

| 项目 | License | 可否直接拷贝代码进本项目 | 说明 |
|---|---|---|---|
| Prism | **MIT** | ✅ 可以 | 保留版权声明即可商用 |
| Firmament | **MIT** | ✅ 可以 | 保留版权声明即可商用 |
| long-exposures | **MIT** | ✅ 可以 | 保留版权声明即可商用 |
| hdr-plus-swift | **GPL-3.0** | ❌ **不可以** | 传染性协议。只能**阅读其算法思路后自己重写实现**，禁止把代码复制进本项目。若坚持复用，整个 NightLift 必须以 GPL-3.0 开源 |

`hdr-plus-swift` 目录下的文件仅作**算法阅读材料**，请勿 import、勿复制。若要落地其思路（motion-robust merge），请依据 Google HDR+ 原始论文重新实现。

---

## 目录结构

```
reference/
├── Prism/                   MIT
│   ├── Night/               ← 核心参考：夜景多帧合成全链路
│   │   ├── PRMNightTypes.swift         (114 行) 数据结构定义
│   │   ├── PRMNightPlanner.swift       (85 行)  拍摄计划/帧数决策
│   │   ├── PRMNightStacker.swift       (320 行) 帧堆叠
│   │   ├── PRMNightRegistration.swift  (212 行) 帧对齐 ★重点
│   │   ├── PRMNightMerger.swift        (222 行) 帧融合
│   │   ├── PRMNightMerge.metal         (84 行)  GPU 融合着色器
│   │   └── PRMNightTone.swift          (119 行) 色调映射
│   └── LICENSE
├── hdr-plus-swift/          GPL-3.0 ⚠️ 只读参考，勿复制
│   ├── align/
│   │   ├── align.swift                 (261 行) 帧对齐
│   │   └── align.metal                 (708 行) 对齐 GPU 实现
│   ├── merge/
│   │   ├── spatial.swift               (184 行) 空间域 motion-robust merge
│   │   ├── spatial.metal               (60 行)
│   │   ├── frequency.swift             (472 行) 频域 merge（更接近 HDR+ 原论文）
│   │   └── frequency.metal             (1013 行)
│   ├── denoise.swift                   (363 行) 降噪
│   ├── constants.h
│   └── LICENSE
├── Firmament/               MIT
│   ├── CameraEngine/
│   │   ├── NightCapture.swift          (435 行) 夜景拍摄流程 ★重点
│   │   ├── FrameStacker.swift          (68 行)  帧堆叠
│   │   ├── DeviceCaptureProfile.swift  (94 行)  设备能力探测 ★重点
│   │   └── CapturePreset.swift         (62 行)  拍摄预设
│   ├── DESIGN.md                       架构设计文档，值得通读
│   └── LICENSE
└── long-exposures/          MIT
    ├── Engine/
    │   ├── BlendEngine.swift           (453 行) Metal 混合引擎
    │   └── BlendKernels.metal          (112 行) 混合着色器
    ├── Services/
    │   ├── RegistrationService.swift   (102 行) Vision 帧对齐 ★与需求 4.1 直接对应
    │   ├── OpticalFlowService.swift    (131 行) 光流估计
    │   ├── NormalizationService.swift  (121 行) 曝光归一化（解决帧间亮度闪烁）
    │   └── CaptureService.swift        (275 行) 采集服务
    └── LICENSE
```

---

## 按需求模块对照查阅

| 需求模块 | 优先参考 | 参考什么 |
|---|---|---|
| **帧对齐 / 丢帧判断** | `long-exposures/Services/RegistrationService.swift`<br>`Prism/Night/PRMNightRegistration.swift` | Vision 请求封装方式、位移估计与阈值判断。注意：两者都只做平移估计，与评审报告风险 R1 一致 |
| **多帧合成 / 降噪** | `Prism/Night/PRMNightStacker.swift`<br>`Prism/Night/PRMNightMerger.swift` | 加权平均、帧选取策略、GPU 合成流程 |
| **motion-robust merge 算法** | `hdr-plus-swift/merge/frequency.swift` + `.metal` | 运动区域如何处理鬼影（**只读思路，勿复制代码**） |
| **提亮 / tone mapping** | `Prism/Night/PRMNightTone.swift` | 曝光补偿、高光压制、tone curve 实现 |
| **设备能力探测** | `Firmament/CameraEngine/DeviceCaptureProfile.swift` | 运行时读取 supportedMaxPhotoDimensions / ISO 上限 / 曝光范围，直接对应 M0 预研的设备探测任务 |
| **夜景拍摄编排** | `Firmament/CameraEngine/NightCapture.swift` | 从触发快门到输出的完整状态流转，对应 CameraViewModel 设计 |
| **整体架构** | `Firmament/DESIGN.md`<br>`Prism/README.md`（见上游仓库） | 分层方式、Engine 职责划分 |
| **曝光归一化** | `long-exposures/Services/NormalizationService.swift` | 解决连拍帧间自动测光造成的亮度跳变——需求文档未提及但实际必需 |

---

## 关键结论（结合评审报告）

1. **Prism 是与本项目最接近的实现**，Night 模式就是「从 live stream 取帧 → 对齐 → 提亮 → 合成」，其 `PRMNightRegistration` 用的同样是 Vision 平移估计，印证了评审报告 R1 的判断：想要更稳的手持对齐，需要自己升级到仿射模型。
2. **long-exposures 补齐了需求文档的盲区**：它有独立的 `NormalizationService` 处理帧间曝光差异，这一环在你的需求文档里完全没写，但连拍时自动测光必然导致亮度闪烁，必须解决。
3. **hdr-plus-swift 是最接近 Google Night Sight 算法本体的开源实现**，但 GPL-3.0 要求你只能读不能抄，落地时按论文重写。
4. **Firmament 的 DeviceCaptureProfile** 正是 M0 预研要产出的东西，可以先读它了解要探测哪些设备参数。

---

## 上游仓库地址

| 项目 | 地址 | 本地克隆位置 |
|---|---|---|
| Prism | https://github.com/Luminoid/Prism | temp/repos/Prism |
| hdr-plus-swift | https://github.com/martin-marek/hdr-plus-swift | temp/repos/hdr-plus-swift |
| Firmament | https://github.com/sinhaankur/Firmament | temp/repos/Firmament |
| long-exposures | https://github.com/jameshou28/long-exposures | temp/repos/long-exposures |

> 完整仓库（含 Xcode 工程、资源、测试）保留在会话临时目录，需要时可重新 clone。本目录只保留核心算法源码，共 26 个文件、约 6070 行。
*（内容由AI生成，仅供参考）*
