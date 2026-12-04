# NightLift HDR / 画质开源库与算法调研（2026-12-04）

> 范围：本次围绕成片画质问题——**色彩断层（banding）、反差塌陷、彩度洗淡、细节被抹平**——检索 GitHub 上可对照的 iOS / Metal / 计算摄影开源实现，梳理可落地的色调映射、抖动、量化与多帧融合算法。
>
> 约定：**本文只做调研与参考算法整理，不改动任何 NightLift 源码**。文中代码为依据公开算法自行编写的参考实现，接入前需在真机自测；标注 GPL 的项目禁止拷贝代码，只能读思路后重写。

---

## 0. 本次痛点与实测基线

### 0.1 设备实测统计（0–255 亮度域，缩略图采样）

| 指标 | GCam 夜景 | GCam 白天 | 原生键盘 | NightLift 键盘 |
|---|---|---|---|---|
| 平均亮度 mean | 79.4 | 107.9 | 115.5 | **133.3**（偏亮） |
| 反差 std | 47.3 | 52.6 | 88.1 | **67.8**（塌陷） |
| 暗部 <20 占比 | 2.4% | 2.9% | 18.7% | **0%**（黑位上浮成灰） |
| 高光 >200 占比 | 2.4% | 4.3% | 29.9% | 28.0% |
| 饱和度 | 41.8% | 29.0% | 28.6% | **12.8%**（洗淡） |
| 相邻细节差分 | 8.15 | 13.34 | 9.47 | **6.44**（偏糊） |

> 两张 GCam 与键盘图不是同场景，亮度/反差不可直接横比；可横比的取向是：**NightLift 彩度近半被洗掉、黑位上浮、高频细节被抹平**。

### 0.2 断层（banding）成因链（按贡献排序）

1. **8 位低精度累加器**：真机多次会话走 `reducedPrecision`（uint8 / rgba8Unorm），累加和与权重都压到 256 级，渐变被粗码切碎。
2. **输出固定 RGBA8 且无量化抖动**：全链路此前没有 dithering，编码到 8 位时量化误差直接硬切，平滑区显断层。
3. **多帧对齐残差**：有效帧仅 2~3 帧，对齐不准时弧面边缘叠加同心晕环（halo）。
4. **曲线 / gamma 拉伸暗部**：有限色阶间距被拉大，暗部断层更显眼。
5. **JPEG 块效应**：0.9 质量在渐变区产生 8×8 块痕迹。

### 0.3 当前输出链路（`OutputService.makeCGImage`）

```
线性合成缓冲
  → CIColorClamp 0..1
  → CIExposureAdjust（EV = log2(exposureGain)）
  → CIToneCurve（5 点预设曲线）
  → CIGammaAdjust（1/2.2，转 sRGB 编码域）
  → [饱和度补偿 CIColorControls]   ← 本轮新增，强度 1.2，待验收
  → [量化抖动]                    ← 随机纹理版已摘除，待有序抖动重做
  → CIContext.createCGImage(.RGBA8, sRGB)
  → JPEG 0.9 编码 + EXIF/XMP
```

---

## 1. 许可前提（先于一切选型）

- NightLift 仓库为 **MIT License**（`LICENSE`，Copyright 2026 a2012s）。
- **MIT / BSD-3**：可借鉴代码、可链接，保留版权声明即可。
- **GPL-3.0**：强传染。**只能阅读算法思路后自行重写，禁止把代码复制进本项目**；若整体复用，NightLift 必须转为 GPL-3.0 开源。
- **Android / NDK / C++ 项目**：工程不可直接移植，仅作算法对照。

---

## 2. 开源库盘点

### 2.1 已收录在本地 `docs/reference/` 的项目

| 项目 | 仓库 | 语言/平台 | License | 定位 | 与 NightLift 适配度 |
|---|---|---|---|---|---|
| **Prism** | github.com/Luminoid/Prism | Swift / iOS 18+，SwiftPM，AVCaptureSession async/await + Metal/CI 管线 | MIT | 完整 iPhone 夜景管线：计划 → 堆叠 → 配准 → 融合 → 色调 | **最高**，架构规模与本项目最接近；Night/ 目录可逐文件对照 |
| **Firmament** | github.com/sinhaankur/Firmament | Swift / Apple | MIT | 夜景拍摄编排 + 设备能力探测 | 高：`NightCapture` 状态流转、`DeviceCaptureProfile` 参数清单可直接参考 |
| **long-exposures** | github.com/jameshou28/long-exposures | Swift / Metal + Vision | MIT | 长曝光融合：对齐、光流、曝光归一化、Metal 混合 | 高：补「帧间归一化」这一本项目缺失环节 |
| **hdr-plus-swift** | github.com/martin-marek/hdr-plus-swift | Swift / Metal，macOS，DNG/RAW | **GPL-3.0** ⚠️ | HDR+ 简化实现：空域/频域运动稳健合并、降噪、16bit 输出 | **仅读思路，勿拷代码**；逐块失配加权、Wiener 式权重可在空域自行重写 |

### 2.2 本次新检索项目

| 项目 | 仓库 | 语言/平台 | License | 定位与能力 | 适配判断 |
|---|---|---|---|---|---|
| **MetalPetal** | github.com/MetalPetal/MetalPetal | Swift/ObjC，Metal，iOS/macOS/tvOS/visionOS | **MIT** | 成熟 GPU 图像处理框架：类型安全滤镜连线、自定义 vertex/fragment、MRT、资源堆、MPS 封装 | 可作滤镜链/着色器基础设施参考；引入为依赖属架构级决策，当前 CI 链较轻量，暂不建议强依赖 |
| **Harbeth** | github.com/yangKJ/Harbeth | Swift，Metal，Apple 平台 | **MIT** | 纹理优先的 Metal 图像/视频/相机引擎，约 183 个滤镜；含 LUT/Cube、HDR 元数据、**输出量化**、YUV、滤镜管线与自定义 `.metal`/`.metallib` | 可对照其「输出量化」「HDR metadata」「LUT」模块；社区库，接入前需评估维护性与包体 |
| **GPUImage3** | github.com/BradLarson/GPUImage3 | Swift，Metal，iOS/macOS | **BSD-3** | 老牌 GPU 滤镜框架第三版（Metal 重写），约 2.9k star；自定义 shader、实时滤镜 | 算法与 shader 写法参考价值高；框架本身更新偏慢（2024-07），不建议整体依赖 |
| **swim** | github.com/t-ae/swim | 纯 Swift，跨平台 CPU（含 iOS `uiImage` 桥接） | **MIT** | 泛型图像库 `Image<PixelType, DataType>`；内置 **Dithering**、颜色量化（k-means）、Bayer demosaic、模板匹配、卷积/重采样 | **抖动与量化算法的纯 Swift 参考**最直接；CPU 实现，夜景全尺寸跑需改 Metal 或仅在小尺寸统计用 |
| **motioncam** | github.com/f0enix/motioncam | Android，NDK/C++，RAW | **LICENSE 待核对** | 替换整条相机管线：DIS 稠密逆光流对齐、高斯金字塔分通道融合、**exposure fusion** 色调映射、Bayer 去马赛克、带阈值的 USM 锐化 | 工程不可移植；**光流对齐、金字塔融合、exposure fusion** 思路可对照；落地前必须先核实其许可证 |

### 2.3 项目速览备注

- **Prism 色调映射（本地 `PRMNightTone.swift`）关键参数**：
  - 目标 log-平均亮度（key）`0.12` 线性；增益 `gainEV = clamp(log2(targetKey/key), 0, min(3, 1 + 0.5·log2(frames)))`——帧数翻倍噪声方差减半，折算半档。
  - 高光用 `CIToneMapHeadroom` 把增益推过白的部分压进肩区，而非直接裁切。
  - 降噪强度 `0.01·2^gainEV / √frames`，钳制 `0.005~0.04`。
  - 饱和用 **`CIVibrance` 0.15**（护肤色的自然饱和），不是 `CIColorControls` 的全局线性饱和。
- **hdr-plus-swift 合并目录结构**（GPL，仅看思路）：`align/`（对齐）、`merge/spatial`（空域运动稳健合并）、`merge/frequency`（频域合并，接近原论文）、`denoise.swift`、`texture/`、`exposure/`、`io_dng/`。

---

## 3. NightLift 现状链路 × 参考做法 × 缺口

| 环节 | NightLift 当前实现 | 参考项目做法 | 缺口 / 待办 |
|---|---|---|---|
| 采集计划 | `ExposurePlanBuilder` 按 EV/时长推导；默认 EV 0.8 | Prism 按 log-average key + 帧数封顶增益；快门按 3/焦距 | 默认增益偏激进，暗部被整体抬高；key 自适应可再校准 |
| 帧对齐 | Vision 平移估计；锐度门拉普拉斯方差中位数基准 | Prism 先单应后平移、1/4 降采样配准、A/B 兜底；long-exposures 光流 | 纯平移对旋转/缩放表达不足；halo 与对齐残差相关 |
| 帧融合 | 多帧加权平均；累加器 standard=float16 / reduced=uint8 | Prism 单累加器半精度、累加期不归一化；HDR+ 逐块失配加权（Wiener 式） | uint8 降级是断层主源之一；缺逐块运动权重 |
| 降噪 | `CINoiseReduction`，强度随 ISO/帧数，上限 0.04 | Prism 降噪随 gain↑、帧数↓；HDR+ 噪声按 ISO 连续建模 | 强度曲线可再对照；避免过度抹平高频 |
| 色调映射 | 5 点 `CIToneCurve` 三套预设 + gamma 1/2.2 | Prism headroom 高光压缩；Reinhard/Drago/Mantiuk 算子；exposure fusion | 缺独立高光肩区压缩；曲线暗段上抬压低反差 |
| 饱和 | 本轮新增 `CIColorControls` 1.2（待验收） | Prism 用 `CIVibrance` 0.15 | 全局线性饱和易放大彩色噪点/偏色，可评估 Vibrance 式方案 |
| 量化输出 | 固定 `RGBA8`，此前无抖动 | swim 有序抖动/误差扩散；Harbeth 输出量化模块 | **抖动未落地**；位深降级策略待复核 |
| 元数据 | EXIF/TIFF/XMP | Harbeth HDR metadata 路径 | 可补 HDR/增益/帧数溯源字段（当前已有部分） |

---

## 4. 可落地算法与参考代码

> 以下代码为依据公开算法自行编写的参考片段，不是任何 GPL/BSD 项目的代码拷贝。接入 NightLift 前需在真机验证性能、内存与色彩一致性。

### 4.1 色调映射算子（线性光 L ∈ [0, ∞) → 显示域 [0,1]）

#### 4.1.1 Reinhard 全局调映射（最简单，适合做基线对照）

`t = L / (1 + L)`，高亮线性压入 1，暗部近似线性。

```swift
/// Reinhard 全局色调映射（输入线性光亮度，返回 0..1）。
func reinhard(_ luma: Float) -> Float {
    luma / (1 + luma)
}
```

#### 4.1.2 Drago 对数映射（偏注重高光保留，可调偏置 b）

> 原始论文：Drago et al., *Adaptive Logarithmic Exposure Tone Mapping*, 2003。下面只给对数压缩的示意骨架，**偏置与归一化常数需对照原论文校准**，不要直接当作可用实现。

```swift
/// 示意：对数压缩 + 偏置 b 控制高光压回程度（b ∈ (0,1)，越小高光越狠）。
/// 正式实现请按 Drago 原论文的自适应偏置与 L_max 归一化重写。
func dragoSkeleton(_ luma: Float, bias b: Float = 0.5) -> Float {
    guard luma > 0 else { return 0 }
    return log(1 + b * luma) / log(1 + b)
}
```

#### 4.1.3 对数平均亮度（key / 场景亮度）——避免被高光单帧带偏

```swift
/// 由线性亮度样本求几何均值（log-average key），下限保护防除近零。
func logAverageLuminance(_ samples: [Float], floor: Float = 1e-4) -> Float {
    let valid = samples.filter { $0.isFinite && $0 > 0 }
    guard !valid.isEmpty else { return floor }
    let sum = valid.reduce(Float(0)) { $0 + log(max($1, floor)) }
    return exp(sum / Float(valid.count))
}

/// 场景自适应增益：把 key 抬到目标中灰，按帧数封顶。
func gainEV(key: Float, frameCount: Int, targetKey: Float = 0.12) -> Float {
    guard key.isFinite, key > 0 else { return 0 }
    let cap = min(3, 1 + 0.5 * log2(Float(max(frameCount, 1))))
    return min(max(log2(targetKey / key), 0), cap)
}
```

#### 4.1.4 高光肩区压缩（headroom）思路

增益推过白的区域不要直接裁切：先估计 99.5 分位高光 `highlight`，推算超出 headroom，再用一条平滑肩区曲线（或 CoreImage `CIToneMapHeadroom`）把超白分量压回 [0,1]，保留路灯/窗户细节。伪流程：

```
headroom = max(1, highlight · 2^gainEV)
若 headroom > 1.01：对图像做 headroom → 1 的肩区压缩；否则不处理。
```

#### 4.1.5 Mantiuk / exposure fusion（仅作方向记录，不在本轮实现）

- **Mantiuk 对比度归一化**：按感知对比度曲线重映射动态范围，复杂度高，适合作为长期上限参考。
- **Mertens exposure fusion**：不先合成 HDR，直接对多曝光图按「对比度 + 饱和度 + 曝光良好度」三权重融合（motioncam 即此路线，并用欠曝图补高光）。NightLift 当前是单帧曲线路线，exposure fusion 属管线级独立专项。

### 4.2 自然饱和（Vibrance）思路，对照全局 Saturation

- `CIColorControls.inputSaturation`：对所有颜色等比例远离灰度，**已饱和的颜色会被进一步推到溢出**，肤色与彩色噪点易放大。
- Vibrance：只对低饱和像素补色，高饱和像素少动，护肤色。CoreImage 有 `CIVibrance`（Prism 用 0.15）。
- 参考式（逐像素，sRGB 域）：

```swift
/// 简化 Vibrance：按当前饱和度自适应补偿，已饱和部分少加。
func vibrance(r: Float, g: Float, b: Float, amount: Float) -> (r: Float, g: Float, b: Float) {
    let mx = max(r, g, b), mn = min(r, g, b)
    let sat = mx > 0 ? (mx - mn) / mx : 0          // 0..1
    let boost = amount * (1 - sat)                  // 越不饱和补得越多
    let gray = 0.299 * r + 0.587 * g + 0.114 * b
    return (
        gray + (r - gray) * (1 + boost),
        gray + (g - gray) * (1 + boost),
        gray + (b - gray) * (1 + boost)
    )
}
```

### 4.3 量化抖动（消除 banding）

抖动应放在 **gamma 之后、写入 8 位之前**的 sRGB 编码域；幅度取半个 8 位步长（`0.5/255 ≈ 0.00196`）。

#### 4.3.1 Ordered Bayer 4×4 有序抖动（首选：无随机纹理缓冲，内存友好）

4×4 Bayer 阈值矩阵（标准排列，值 0..15，加 0.5 后除以 16 归一化到 `[0,1)`）：

```
  0  8  2 10
 12  4 14  6
  3 11  1  9
 15  7 13  5
```

Metal fragment 参考实现（按像素坐标取阈值，不生成额外随机图）：

```metal
// 有序抖动：在 8 位量化前叠加半个步长的 Bayer 偏移。
fragment float4 orderedDitherBayer4(
    FragmentIn in,
    texture2d<float, access::sample> tex,
    constant float &step
) {
    constexpr uint bayer[16] = {
         0,  8,  2, 10,
        12,  4, 14,  6,
         3, 11,  1,  9,
        15,  7, 13,  5
    };
    uint2 p = in.xy;
    uint idx = (p.y % 4) * 4 + (p.x % 4);
    float threshold = (float(bayer[idx]) + 0.5) / 16.0;   // 0..1
    float4 c = tex.sample(in.sampler, in.uv);
    // 偏移映射到 [-0.5, 0.5] 个步长
    c.rgb += (threshold - 0.5) * step;
    c.rgb = clamp(c.rgb, 0.0, 1.0);
    return c;
}
```

纯 Swift CPU 对照实现（用于小尺寸统计或测试，不全尺寸跑）：

```swift
let bayer4: [[Float]] = [
    [ 0,  8,  2, 10],
    [12,  4, 14,  6],
    [ 3, 11,  1,  9],
    [15,  7, 13,  5],
]

/// 对单通道 0..1 值做 Bayer 有序抖动后再量化到 0..255。
func ditherBayer8(value: Float, x: Int, y: Int) -> UInt8 {
    let step: Float = 1.0 / 255.0
    let t = (bayer4[y % 4][x % 4] + 0.5) / 16.0   // 0..1
    let dithered = value + (t - 0.5) * step
    let q = round(clamp(dithered, 0, 1) * 255)
    return UInt8(min(255, max(0, Int(q))))
}
```

#### 4.3.2 Floyd–Steinberg 误差扩散（质量最好，需逐像素回写，CPU/计算着色器）

误差按权重扩散到右、右下、下、左下邻域：

```
        ·   7/16
  3/16  5/16  1/16
```

Swift CPU 参考骨架（全尺寸应改 Metal/计算内核，避免 CPU 回写带宽）：

```swift
/// Floyd–Steinberg 误差扩散（灰度通道示例，0..1 输入）。
func floydSteinberg(_ gray: inout [Float], width: Int, height: Int) {
    let denom: Float = 16
    for y in 0..<height {
        for x in 0..<width {
            let i = y * width + x
            let old = gray[i]
            let q = round(clamp(old, 0, 1) * 255) / 255
            let err = old - q
            gray[i] = q
            if x + 1 < width { gray[i + 1] += err * 7 / denom }
            if y + 1 < height {
                if x > 0     { gray[i - width + 1] += err * 3 / denom }
                gray[i + width]         += err * 5 / denom
                if x + 1 < width { gray[i + width + 1] += err * 1 / denom }
            }
        }
    }
}
```

#### 4.3.3 均匀随机抖动（本轮已回退的方案，备忘）

此前用 `CIRandomGenerator` 生成全尺寸随机图，经 `CIColorMatrix` 映射到 ±0.5 步长、`CIColorAdd` 叠加。回退原因：真机上该随机纹理链疑似导致输出渲染失败（待日志确证）。若复用随机方案，需先在真机验证 CIContext Metal 渲染与内存；优先改用 4.3.1 的 Bayer 有序抖动（无随机纹理缓冲）。

### 4.4 量化位深与断层对策对照

| 环节 | 低精度风险 | 对策参考 |
|---|---|---|
| 合成累加器 | uint8 累加暗部掉次正规精度、码位粗 | 优先保持 float16（rgba16Float）；复核内存降级阈值，避免不必要地退 uint8 |
| 累加期归一化 | 每帧除帧数把暗部推进次正规区间 | 累加期保持未归一化，最后一步再除帧数（Prism 同款要点） |
| 输出编码 | RGBA8 量化硬切 | 编码前有序抖动；必要时评估输出 16bit/HEIF 的路径 |
| 曲线/gamma | 暗部拉伸放大色阶间距 | 暗段曲线斜率收敛；抖动放在 gamma 之后 |

### 4.5 多帧融合权重（空域可落地的简化版）

HDR+ 频域合并的核心权重是 Wiener 式：`w = signal² / (signal² + noise²)`，信号强（有结构）权重近 1，噪声主导趋近 0；**逐块**再按局部失配度降权，抑制鬼影。8 位/JPEG 路径不必上频域，可在空域按小块实现：

```swift
/// 逐块可信度权重（0..1）：由局部信号能量与噪声水平估计。
func blockWeight(signalEnergy: Float, noiseEnergy: Float, mismatch: Float) -> Float {
    let snrWeight = signalEnergy / (signalEnergy + noiseEnergy + 1e-6)
    // mismatch ∈ [0,1]，越大越像运动，软过渡降权
    let motionWeight = 1 - mismatch
    return clamp(snrWeight * motionWeight, 0, 1)
}
```

> 失配度：对齐后帧与参考帧在该块的绝对差，用块内噪声 RMS 归一化；阈值随 ISO 升高放宽（高 ISO 噪声大，误判为运动的宽容度要提高）。

---

## 5. 落地优先级建议（仅建议，待真机验收后再动代码）

| 优先级 | 事项 | 对应缺口 | 参考 |
|---|---|---|---|
| P0 | 输出编码前落地 **Bayer 有序抖动**（Metal，无随机缓冲） | banding 直接对策 | 4.3.1 / swim |
| P0 | 确证本次「成片生成失败」根因：按 reason 日志区分降噪渲染 / 编码 / 内存；再决定是否恢复抖动链 | 输出稳定性 | 任务 #47 |
| P1 | 复核内存降级阈值，减少不必要的 uint8 累加器降级 | 粗码断层、暗部精度 | Prism 单累加器要点 |
| P1 | 高光肩区压缩（headroom）替代单纯曲线压高光 | 高光死白、反差塌陷 | 4.1.4 / Prism `PRMNightTone` |
| P1 | 评估以 Vibrance 替代全局 Saturation，或降低饱和补偿强度 | 彩度洗淡但避免放大噪点 | 4.2 |
| P2 | 逐块失配度加权的空域鬼影抑制 | halo、局部运动拖影 | 4.5 / hdr-plus 思路（重写） |
| P2 | 帧间逐通道曝光归一化（对齐后、合成前） | 连拍亮度/白平衡闪烁 | long-exposures `NormalizationService` |
| P3 | Mantiuk / exposure fusion 作为长期管线方向 | 动态范围上限 | 4.1.5 |

---

## 6. 待核对事项

1. **motioncam 许可证**：本次检索未取到仓库 LICENSE 文本，复用任何思路前必须先核实其开源条款（Android/NDK 工程本身不可直接移植到 iOS）。
2. **`CIToneMapHeadroom` 可用性**：Prism 使用该内置滤镜；NightLift 需确认当前 iOS 27 / CIContext 下该滤镜是否可用，不可用时回退自定义肩区曲线。
3. **有序抖动真机性能**：4032×3024 全尺寸 Bayer 抖动在 Metal fragment 上的耗时与内存，需真机基线测量；误差扩散（4.3.2）更适合计算着色器，不建议 CPU 回写全尺寸。
4. **饱和方案对照**：`CIColorControls` 与 `CIVibrance` 在同一夜景样本上的彩度、肤色、彩色噪点差异，需出片后用像素统计对比。

---

## 7. 参考链接

- Prism：https://github.com/Luminoid/Prism
- Firmament：https://github.com/sinhaankur/Firmament
- long-exposures：https://github.com/jameshou28/long-exposures
- hdr-plus-swift（GPL-3.0，只读思路）：https://github.com/martin-marek/hdr-plus-swift
- MetalPetal（MIT）：https://github.com/MetalPetal/MetalPetal
- Harbeth（MIT）：https://github.com/yangKJ/Harbeth
- GPUImage3（BSD-3）：https://github.com/BradLarson/GPUImage3
- swim（MIT）：https://github.com/t-ae/swim
- motioncam（License 待核对）：https://github.com/f0enix/motioncam
- Google HDR+ 论文：*Burst photography for high dynamic range and low-light imaging on mobile cameras*

*本文为调研整理，所有参考代码需在接入前独立自测；第三方项目许可以其仓库 LICENSE 为准。*
