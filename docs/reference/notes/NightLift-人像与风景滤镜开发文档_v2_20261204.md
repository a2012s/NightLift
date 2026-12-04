# NightLift 人像 / 风景滤镜开发文档 v2（2026-12-04）

> 范围：为 NightLift（iOS 夜景提亮相机，MIT License）增补人像美颜与风景增强两类滤镜，给出技术选型、可落地算法与代码接入点。
>
> **v2 修订**：对照仓库代码逐条核对 v1 后重写。修订项见 §12。v1 保留在同目录 `..._20261204.md`。
>
> 约定：「已内置」为 Apple CoreImage 现成滤镜；标注「参考」的代码为依据公开算法自写，接入前须真机自测。GPL/AGPL 项目**只读思路，禁止拷代码**；Apache-2.0 / MIT / BSD 可在遵守署名条款前提下借鉴。
>
> 关联文档：`NightLift-HDR开源库与算法调研_20261204.md`（色调映射 / 抖动 / 量化 / 多帧融合）。本文只覆盖**色彩风格与局部美化**。

---

## 0. 背景与边界

### 0.1 现有增强链（按代码实况，v1 此处有误）

`Render/Output/OutputService.swift:makeCGImage` 的真实顺序：

```
CVPixelBuffer → CIImage
:108  CIColorClamp(0…1)                          ← v1 漏
      applyEnhancement(plan)  :174
        ├ CIColorMatrix(白平衡增益)                 线性域
        ├ CIExposureAdjust(用户 EV)
        ├ CIColorClamp(0…1)
        └ CIToneCurve(五点曲线，含高光肩部滚降)        线性域
:119  CIGammaAdjust(inputPower: 1/2.2)             ← 域切换点
:125  CIVibrance(vibrance)                        非线性域
:132  CISharpenLuminance(sharpenAmount, radius)   非线性域
:149  CIColorClamp(blackFloor 7级 … ceiling 244级)  ← 白点 250 − 编码余量 6
:158  OrderedDither.apply(±0.5 级)                 ← v1 漏（当日已落地）
      createCGImage(.RGBA8, sRGB) → JPEG 0.9
```

三条必须记住的域事实：

1. **白平衡、曝光、色调曲线跑在 linear 域；Vibrance 与锐化跑在 gamma 之后**（v1 §3.3 把 Vibrance 写成 gamma 前，错误）。
2. **抖动在最终 clamp 之后、量化之前**，任何新增滤镜必须落在 clamp 之前，否则抖动被再削一遍。
3. `CIContext` 在 `OutputService.swift:34` 用 `CIContext(mtlDevice:)` 构造，**未显式指定 `workingFormat`**，走默认 `RGBAh`（half-float）。中间域能存负值，是磨皮细节层算法成立的前提（§4.3）。

### 0.2 本文要回答的问题

1. 人像（磨皮 / 肤色 / 提亮）与风景（通透 / 去雾 / 蓝天绿植 / 暗角 / LUT）各自借鉴哪些开源实现？
2. 哪些用 CoreImage 原生拼、哪些必须自写 kernel？
3. 参数挂在 `StyleRecipe` / `EnhancementPlan` 的哪层、场景如何分流？

### 0.3 边界（本轮不做）

- 关键点驱动的瘦脸 / 大眼：依赖 landmarks，独立专项。
- AI 分割（人像抠图、天空替换）：需模型与权重，不在纯滤镜方案内。
- 本文档配套的代码实现只覆盖 §7 的 P0 + P1-a（见 §11 落地状态）。

---

## 1. 许可前提

NightLift 仓库为 MIT，接入第三方代码前必须核对仓库根 LICENSE：

| 许可 | 能否拷代码 | 结论 |
| --- | --- | --- |
| MIT / BSD-3 / Apache-2.0 | 可，需保留版权与许可声明 | 优先 |
| LGPL | 动态链接可用，静态链接需开放对应模块 | 谨慎 |
| GPL / AGPL / 商用专有 | **不可拷入 MIT 仓库**，只能读思路重写 | 仅算法参考 |

---

## 2. 开源库盘点

### 2.1 通用 GPU 滤镜框架（只取设计，不引依赖）

| 项目 | 语言 / 平台 | 许可 | 对 NightLift 的借鉴度 |
| --- | --- | --- | --- |
| [GPUImage3](https://github.com/BradLarson/GPUImage3) | Swift / Metal | BSD-3-Clause | 中：滤镜组织方式可对照；NightLift 已有 CI 链，不整包替换 |
| [MetalPetal](https://github.com/MetalPetal/MetalPetal) | ObjC+Swift / Metal | MIT（Examples 目录另有许可） | 高：Vibrance「保肤色提饱和」语义、Color Matrix/LUT 参数口径可对照 |
| [Harbeth](https://github.com/yangKJ/Harbeth) | Swift / Metal | MIT | 中：滤镜目录分类与 LUT 接线可参考 |
| [BBMetalImage](https://github.com/Silence-GitHub/BBMetalImage) | Swift / Metal | MIT | 低-中：近 4 年无提交，仅作 Lookup 实现阅读材料 |

### 2.2 人像美颜专项

| 项目 | 语言 / 平台 | 许可 | 借鉴度 |
| --- | --- | --- | --- |
| [GPUPixel](https://github.com/pixpark/gpupixel) | C++11 / OpenGL ES | Apache-2.0（接入前复核仓库 LICENSE） | 中：美颜参数拆分与效果分级可参考；**栈是 OpenGL ES，不可移植**，算法重写 |
| ~~BeautifyFaceDemo~~ | ObjC / GPUImage（OpenGL） | MIT | **v2 剔除**：依赖已废弃的 GPUImage OpenGL 栈，对 CI/Metal 无参考价值，仅参数思路可读 |

### 2.3 风景增强 / 去雾

| 项目 | 语言 / 平台 | 许可 | 借鉴度 |
| --- | --- | --- | --- |
| [Luminance HDR](https://luminancehdr.com/) | C++/Qt | GPL | **只读思路**；色调映射算子见 HDR 文档 §4.1 |
| [amef_dehazing](https://github.com/agaldran/amef_dehazing) | Python | 待核 | 低-中：去雾思路；移动端需重写单帧简化版 |
| OpenCV | C++/多平台 | Apache-2.0 | 仅算法参考，不为滤镜引入 OpenCV 体积 |

### 2.4 选型结论

- **优先 CoreImage 原生**：饱和、曲线、高光阴影、暗角、LUT 都有现成滤镜。
- **框架只取设计不取依赖**：分类、链接、LUT 接线对照 MetalPetal / Harbeth。
- **磨皮自写 kernel**：GPUPixel 只提供效果分级思路。
- **GPL 项目（Luminance HDR）代码不入仓**。

---

## 3. CoreImage 原生能力清单

### 3.1 人像相关

| 滤镜 / API | 作用 | 备注 |
| --- | --- | --- |
| `CIVibrance` | 提饱和不过度拉扯肤色 | 已用（:125） |
| `CIDetector` / Vision `VNDetectFaceRectanglesRequest` | 人脸框，约束作用区域 | 项目已用 Vision（`Core/Processing/Face/FaceDetector.swift`），**优先复用** |
| `CIFaceBalance` | 脸色校正 | 入参与 iOS 27 可用性**待核**（§11） |
| `CIRedEyeCorrection` | 红眼 | V1 无前置闪光灯，不用 |

> CI **没有**内置磨皮、瘦脸、大眼、腮红、口红——必须自写 kernel。

### 3.2 风景 / 通用

| 滤镜 | 作用 |
| --- | --- |
| `CIToneCurve` / `CIColorCurves` | 影调曲线 / 逐通道曲线（已用前者） |
| `CIHighlightShadowAdjust` | 提阴影压高光（备选，非必需） |
| `CIColorControls` | 亮度 / 对比度 / 饱和（**注意：inputContrast 是绕 0.5 的非线性拉伸，不是线性增益**，见 §4.3） |
| `CISharpenLuminance` | 亮度轻锐化（已用） |
| `CIVignette` | 暗角 |
| `CIColorCube` / `CIColorCubeWithColorSpace` | 3D LUT |
| `CIColorCubesMixedWithMask` | 双 LUT 按掩码混合 |

### 3.3 域与颜色空间约定（v2 按实况修正）

| 阶段 | 域 | 允许的操作 |
| --- | --- | --- |
| clamp → applyEnhancement | **linear** | 白平衡增益、曝光增益、色调曲线 |
| gamma(1/2.2) 之后 | **gamma / 显示参考** | Vibrance、锐化、Clarity、磨皮、暗角、LUT |
| 最终 clamp 之后 | 8 位量化前 | 仅抖动 |

- 肤色 / 色相掩码在 **YCrCb 或 HSV** 下判定，算完回 RGB。
- 曲线类不要落在 8 位域；局部效果统一在 half-float 中间域完成。
- 3D LUT **必须在 sRGB gamma 域生成并在 gamma 之后应用**，或显式用 `CIColorCubeWithColorSpace` 指定工作域（v1 未指定导致域不一致）。

---

## 4. 人像滤镜

### 4.1 模块划分

| 层级 | 模块 | 依赖 | 落地方式 | 状态 |
| --- | --- | --- | --- | --- |
| L1 | 肤色掩码 | 统计 / 人脸框 | `CIColorKernel` | 已落地 |
| L1 | 磨皮（边缘保持） | 肤色掩码 | 高斯 base + 线性细节回贴 | 已落地 |
| L1 | 脸部提亮 | 肤色掩码 | 掩码内 `CIExposureAdjust` | 已落地 |
| L1 | 人像额外饱和 | 肤色掩码 | 掩码内 `CIVibrance` | 已落地 |
| L2 | 唇色 / 腮红 | landmarks | 远期 | 未做 |
| L3 | 瘦脸 / 大眼 | landmarks | 独立专项 | 未做 |

### 4.2 肤色掩码

**判据**（YCrCb 为主，HSV 兜底）：

- YCrCb（BT.601，**0–255 域常量，输入 0…1 需先 ×255**）：
  `Cb ∈ [77, 127]`，`Cr ∈ [133, 173]`，`Y ∈ [0.15, 0.90]`。
- HSV 兜底：色相落暖肤色带 `[5°, 50°]`、`S ∈ [0.10, 0.85]`、`V ∈ [0.15, 0.95]`。
- 后处理：掩码做 3×3 中值/形态学去噪 → 高斯羽化（羽化半径 ≈ 长边 0.002）→ **人脸框外清零**。
- 无框时（夜景侧脸 / 背身，这是**主路径不是边缘情况**）：只用肤色掩码，且把面积上限压到画面 35%，超出即整体降级为不开磨皮（防止暖木地板误杀）。

> v1 §4.6.1 参考代码有两处硬伤（`y` 遮蔽循环变量导致编译失败；Cb/Cr 域混算导致掩码恒为 0），v2 已给出修正版实现，见 §4.6.1。

### 4.3 磨皮（边缘保持 + 细节回贴）

1. `base = CIGaussianBlur(image, radius)`，`detail = image − base`；
2. 细节层按**线性系数**缩放：`detail' = detail × keepDetail`（`keepDetail ∈ [0.5, 0.9]`，默认 0.72）；
3. `result = base + detail'`；
4. 全程只作用于亮度，色度不动；掩码内生效，掩码外原图。

**关键约束**：

- 线性缩放只能用 `CIColorMatrix`（`rv/gv/bv = keepDetail`）或自写 kernel。**禁止用 `CIColorControls(inputContrast:)`**——它是绕 0.5 中灰的非线性拉伸，detail≈0 的区域会被拉到 0.5 灰，整图抬约 128 级灰雾（v1 §4.6.2 / §5.6.2 均踩此坑）。
- `detail` 是正负双极性信号，依赖 `CIContext` 的 `RGBAh` 中间域。**任何中途 clamp 都会丢掉负半轴**，退化成"只加不减"、直方图整体右移。
- 所有模糊/相减滤镜必须 `clampedToExtent()` 后 `cropped(to: extent)`，否则 extent 无限扩张并产生四边环形伪影（伪影会被后续 clamp 保留进成片）。
- 强度按 `iso` 与 `effectiveFrameCount` 衰减（公式见 §6.1）。

### 4.4 美白与肤色校正

- 掩码内对亮度小幅上抬（默认 +0.10 EV），不越过高光肩部。
- 优先试 `CIFaceBalance`；不可用则用肤色专用 3×3 增益矩阵，增益复用现有白平衡收敛思路（§6.1 表）。
- 约束：美白不得把黑位抬成灰雾（不得触碰 `blackLiftLevels = 7` 规则）。

### 4.5 唇色 / 腮红（L2，远期）

依赖关键点；无 landmarks 前不做，以整体轻 Vibrance 替代。

### 4.6 参考代码（v2 修正版，可编译）

#### 4.6.1 YCrCb 肤色掩码（CPU 参考实现，真机走 `CIColorKernel`）

```swift
/// 输入 rgb 为 0...1 线性/RGB 值。返回 0...1 掩码（未羽化、未做形态学）。
func skinMaskYCrCb(_ rgb: [SIMD3<Float>], width: Int, height: Int) -> [Float] {
    var mask = [Float](repeating: 0, count: width * height)
    for row in 0..<height {
        for col in 0..<width {
            let c = rgb[row * width + col]
            // 输入 0...1 → 0...255 域，与下方常量同域（v1 在此域上算错，掩码恒为 0）
            let r = c.x * 255, g = c.y * 255, b = c.z * 255
            let luma = 0.299 * r + 0.587 * g + 0.114 * b      // 0...255
            let cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
            let cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
            let inCb = (77...127).contains(cb)
            let inCr = (133...173).contains(cr)
            let reasonableY = luma > 0.15 * 255 && luma < 0.90 * 255
            mask[row * width + col] = (inCb && inCr && reasonableY) ? 1 : 0
        }
    }
    return mask   // 后续：3×3 形态学去噪 → 高斯羽化 → 人脸框外清零
}
```

#### 4.6.2 磨皮分层（线性缩放正确写法）

```swift
/// base/detail 分解后按线性系数回贴细节（v1 用 inputContrast 是错的）。
func smoothSkin(base: CIImage, detail: CIImage, keepDetail: Double) -> CIImage {
    let k = CGFloat(keepDetail)
    let scaledDetail = detail.applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
        "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
    ])
    return scaledDetail.applyingFilter("CIAdditionCompositing", parameters: [
        "inputBackgroundImage": base
    ])
}
```

`base` 的生产实现见 `Render/Filtering/PortraitFilterStage.swift`：`CIGaussianBlur(radius).clampedToExtent().cropped(to:)`，`detail = image − base`；CI 默认 `RGBAh` 中间域保留负值。

---

## 5. 风景滤镜

### 5.1 模块划分

| 模块 | 作用 | 落地方式 | 优先级 | 状态 |
| --- | --- | --- | --- | --- |
| Clarity 通透 | 中间调局部对比 | 双半径 USM（大半径 + 现有小半径锐化） | P0 | 已落地 |
| 色相分离提饱和 | 只给蓝天 / 绿植加饱和 | 色相掩码 `CIColorKernel` + 掩码混合 | P0 | 已落地 |
| 暗角 | 压四角聚焦主体 | `CIVignette` | P1 | 已落地 |
| LUT 预设 | 一键风格 | `CIColorCube` 64³ | P1 | 框架未接（§5.7） |
| 去雾 | 提升远景通透 | DCP 简化 / HSV 约束均衡 | P2 | 未做，夜景默认关闭 |

### 5.2 Clarity（双半径 USM）

- `base = CIGaussianBlur(image, radiusRatio × 长边)`，`detailMid = image − base`，按幅度加回。
- 只作用亮度；暗部与高光两端衰减，避免把雾霭和噪点一起拉大。
- 与现有 `CISharpenLuminance`（半径 1.1 px）互补：Clarity 管中低频厚度，锐化管高频。
- 强度随 `iso`、有效帧数下调（§6.1）。

### 5.3 蓝天 / 绿植色相分离

不做全局 +S（夜景霓虹会串色，TR-3.5.26 已禁用）。改为**色相掩码内单独提饱和**：

- 蓝色带中心 220°、半宽 25°；绿色带中心 120°、半宽 40°；边缘各留 15° 羽化。
- 掩码内叠加 Vibrance，掩码外原图。
- 深蓝天空与暗绿亮度低，提饱和前确认未踩黑位地板（7 级）。

### 5.4 去雾（P2）

- 暗通道先验简化版或 HSV 约束直方图均衡（Galdran 思路）。
- **夜景风险**：夜间远景本身低信噪比，去雾会同步放大彩噪与暗部断层。默认 `dehazeAmount = 0`，仅白天场景（`meanLuma ≥ 0.35` 且 `iso ≤ 400`）允许启用。

### 5.5 暗角

`CIVignette(intensity, radius)`：风景轻微（0.35 / 1.6，相对短边），人像可略强。位置在最终 clamp 之前、锐化之后。

### 5.6 参考代码（v2 修正版）

#### 5.6.1 色相分离提饱和（掩码混合骨架）

```swift
/// 在指定色相区间内提高饱和，其余像素保持不变。
/// hue 单位为度 [0, 360)。v1 此处只留注释，v2 给出可落地骨架。
func hueGuidedSaturation(_ image: CIImage,
                         bands: [(center: Float, halfWidth: Float, feather: Float)],
                         amount: Double) -> CIImage {
    let extent = image.extent
    // 1. CIColorKernel 产出 0...1 掩码（按色相距离羽化，见 HueMaskKernel）
    let mask = HueMaskKernel.apply(to: image, bands: bands)
    // 2. 提饱和层
    let boosted = image.applyingFilter("CIVibrance", parameters: ["inputAmount": amount])
    // 3. 掩码线性混合：result = image + (boosted − image) × mask
    let diff = boosted.applyingFilter("CISubtractBlendMode", parameters: [
        "inputBackgroundImage": image
    ])
    let weighted = diff.applyingFilter("CIMultiplyCompositing", parameters: [
        "inputBackgroundImage": mask
    ])
    return weighted
        .applyingFilter("CIAdditionCompositing", parameters: ["inputBackgroundImage": image])
        .cropped(to: extent)
}
```

#### 5.6.2 双半径 Clarity（修正版）

```swift
func clarity(image: CIImage, radius: Double, amount: Double) -> CIImage {
    let extent = image.extent
    // 必须 clampedToExtent + cropped，否则 extent 扩张且四边出现环形伪影
    let base = image
        .clampedToExtent()
        .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius])
        .cropped(to: extent)
    let mid = image.applyingFilter("CISubtractBlendMode", parameters: [
        "inputBackgroundImage": base
    ])
    // 线性增益用 CIColorMatrix，不用 inputContrast
    let k = CGFloat(amount)
    let boosted = mid.applyingFilter("CIColorMatrix", parameters: [
        "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
        "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
    ])
    return boosted
        .applyingFilter("CIAdditionCompositing", parameters: ["inputBackgroundImage": image])
        .cropped(to: extent)
}
```

#### 5.6.3 3D LUT 接入（域必须显式声明）

```swift
/// dimension 常用 64；cubeData = dimension³ × 4 × 4 字节 float32 premultiplied RGBA，
/// 顺序 列=R、行=G、平面=B。4 MB/表。
/// LUT 必须按 sRGB gamma 域生成，并在 CIGammaAdjust 之后应用；
/// 若表是 linear 域，改用 CIColorCubeWithColorSpace 并显式传工作域。
func applyLUT(image: CIImage, cubeData: Data, dimension: Int) -> CIImage {
    let filter = CIFilter.colorCube()
    filter.inputImage = image
    filter.cubeDimension = Float(dimension)
    filter.cubeData = cubeData
    filter.extrapolate = true
    return filter.outputImage?.cropped(to: image.extent) ?? image
}
```

- LUT 素材版权：不得打包商业预设 cube；自研或使用明确可商用授权。

---

## 6. 与 NightLift 链路的对接设计

### 6.1 数据结构（v2 全部按实际类型修正）

`EnhancementRequest` 与 `EnhancementPlan` **同文件**（`Core/Processing/Enhancement/EnhancementService.swift`），无独立文件。

| 能力 | 归属类型 | 说明 |
| --- | --- | --- |
| meanLuma / highlightRatio / userEV / iso / effectiveFrameCount / meanColor / forcedPreset | **`EnhancementRequest`** | 场景统计与用户意图（v1 误挂到 Plan 上） |
| preset / curve / exposureGain / noiseReductionStrength / effectiveGainEV / whiteBalanceGains / vibrance / sharpenAmount / sharpenRadius / recipe | **`EnhancementPlan`** | 已解析出的渲染参数 |

滤镜侧新增类型放在 `Core/Processing/Filtering/`，采用**正交标志**而非 `sceneKind` 三选一枚举：

```swift
public enum FilterKind: String, CaseIterable, Sendable, Codable {
    case auto, neutral, portrait, landscape
}

public struct SceneSignals: Sendable, Equatable {
    public let meanLuma: Double
    public let highlightRatio: Double
    public let meanColor: SIMD3<Double>
    public let faceCount: Int
    public let skinCoverage: Double        // 0...1，64 px 采样图上统计
}

public struct SceneFlags: Sendable, Equatable {
    public let isPortrait: Bool            // faceCount > 0 || skinCoverage ≥ 0.03
    public let prefersLandscapeStyle: Bool // !isPortrait && meanLuma ≥ 0.35
    public let skinCoverageReliable: Bool   // 占比未超上限，肤色统计才可信
}

public struct PortraitRecipe: Sendable, Equatable {
    public let skinMaskEnabled: Bool
    public let smoothingKeepDetail: Double   // 0.5...0.9
    public let smoothingRadiusRatio: Double  // 相对长边
    public let faceLiftEV: Double
    public let vibranceBoost: Double
}

public struct LandscapeRecipe: Sendable, Equatable {
    public let clarityAmount: Double
    public let clarityRadiusRatio: Double
    public let hueSaturationAmount: Double
    public let hueBands: [HueBand]          // 蓝天 / 绿植色相带
    public let vignetteIntensity: Double
    public let vignetteRadius: Double
    public let dehazeAmount: Double
}

public struct FilterStrengthProfile: Sendable, Equatable {
    public let portraitScale: Double
    public let landscapeScale: Double
    public let dehazeScale: Double
}
```

**为什么不用 `sceneKind: .night | .portrait | .landscape`**（v1 §6.1）：NightLift 的成片几乎全是夜景，夜间人像同时满足 night + portrait，三选一必然让夜间人像落到 `.night` 而丢掉磨皮。故改为「人像标志 × 风景偏好」两个正交布尔，允许「夜景 + 人像 + 轻风景风格」叠加。

### 6.2 参数默认值表（v2 新增，全部可在 `AppConfiguration.Filter` 调整）

| 参数 | 默认 | 区间 | 依据 |
| --- | --- | --- | --- |
| `defaultSelection` | `.auto` | — | 默认自动分流 |
| `skinMaskCoverageCeiling` | 0.35 | 0.2–0.5 | 无框时肤色占比上限，超出视为背景误判 → 关闭磨皮 |
| `skinMaskFeatherRatio` | 0.0020 | 0.001–0.004 | 掩码羽化半径 = 比例 × 长边 |
| `portraitSmoothingKeepDetail` | 0.72 | 0.5–0.9 | 高频回贴比例，避免塑料感 |
| `portraitSmoothingRadiusRatio` | 0.0045 | 0.003–0.008 | base 层高斯半径（4032 → ≈18 px） |
| `portraitFaceLiftEV` | 0.10 | 0.05–0.25 | 掩码内提亮，不越肩部 |
| `portraitVibranceBoost` | 0.12 | 0.05–0.25 | 人像额外饱和 |
| `landscapeClarityAmount` | 0.22 | 0.10–0.40 | 中低频厚度 |
| `landscapeClarityRadiusRatio` | 0.0120 | 0.008–0.020 | 4032 → ≈48 px |
| `landscapeHueSaturationAmount` | 0.28 | 0.10–0.50 | 蓝/绿掩码内 |
| `landscapeVignetteIntensity` | 0.35 | 0.0–0.8 | 相对短边 |
| `landscapeVignetteRadius` | 1.6 | 1.0–3.0 | — |
| `landscapeDehazeAmount` | 0.0 | 0.0–0.5 | 夜景默认关闭 |
| `portraitISOFullEffect` | 800 | 400–1600 | 该 ISO 以下满强度 |
| `portraitISOZeroEffect` | 3200 | 1600–6400 | 该 ISO 以上衰减到下限 |
| `portraitFrameCountFullEffect` | 8 | 4–16 | 有效帧数达此值满强度 |
| `portraitScaleFloor` | 0.30 | 0.2–0.5 | 衰减下限，不完全关闭 |
| `landscapeScaleFloor` | 0.40 | 0.3–0.6 | — |
| `Face.detectionTimeBudgetSeconds` | 0.15 | — | 复用现有 `AppConfiguration.Face`，非 Filter 段参数 |

### 6.3 衰减公式（v2 新增，v1 只说"按 iso 衰减"无形式）

```
isoDecay    = clamp((portraitISOZeroEffect − iso) / (portraitISOZeroEffect − portraitISOFullEffect), 0, 1)
frameDecay  = clamp(effectiveFrameCount / portraitFrameCountFullEffect, portraitScaleFloor, 1)
portraitScale  = clamp(isoDecay × frameDecay, portraitScaleFloor, 1)
landscapeScale = clamp(landscapeScaleFloor + (1 − landscapeScaleFloor) × isoDecay, landscapeScaleFloor, 1)
dehazeScale    = (iso ≤ 400 && meanLuma ≥ 0.35) ? 1 : 0
```

### 6.4 链上插入点（按 §0.1 实况）

```
clamp(0…1) → 白平衡/曝光/曲线 → gamma(1/2.2)
                                  ├ 人像阶段：掩码磨皮 → 掩码提亮 → 掩码饱和   ← PortraitRecipe × portraitScale
                                  ├ 风景阶段：Clarity → 蓝绿分离饱和            ← LandscapeRecipe × landscapeScale
                                  ↓
                              Vibrance → Sharpen → Vignette
                                  ↓
                              clamp(7 … 244) → OrderedDither → RGBA8 → JPEG
```

- **人像与风景不再互斥**：允许"夜景人像 + 轻风景风格"叠加（正交标志的直接收益）。
- 暗角在锐化后、最终 clamp 前，不越过 clamp（否则抖动被白白削平）。
- 所有局部效果在**量化前**完成；掩码 kernel 输出走 CI 中间域（`RGBAh`）。

### 6.5 预览与成片分离

预览用低强度廉价 kernel（关闭磨皮与 Clarity，仅保留掩码饱和）；成片用完整强度。V1 只接成片链路，预览迭代放二期。

### 6.6 接口改动清单

| 文件 | 改动 |
| --- | --- |
| `Core/Processing/Filtering/*` | 新增 `FilterKind` / `SceneSignals` / `SceneFlags` / `PortraitRecipe` / `LandscapeRecipe` / `FilterStrengthProfile` / `SceneClassifier` / `FilterPlan` |
| `Core/Processing/FrameColorStatistics.swift` | 新增 `skinCoverage(of:)`，在现有 64 px 采样图上统计 |
| `Core/Configuration/AppConfiguration.swift` | 新增 `Filter` 段（§6.2 全部参数） |
| `Render/Filtering/*` | 新增 `FilterStage`（总调度）/ `FilterMath`（混合助手）/ `SkinMaskKernel` / `HueMaskKernel` / `PortraitFilterStage` / `LandscapeFilterStage` |
| `Render/Output/OutputService.swift` | `makeCGImage` / `encodeJPEG` 增加 `filter:` 参数；在 gamma 后插入滤镜阶段、锐化后插入暗角 |
| `App/Capture/CapturePipeline.swift` | 构造 `FilterPlan`（人脸 + 肤色统计 → `SceneClassifier`），透传给 `encodeJPEG` |
| `App/UI/CameraViewModel.swift` / `SettingsView.swift` | 新增滤镜选项与持久化 |
| `App Include/Resources/zh-Hans.lproj/Localizable.strings` | 新增文案键 |

---

## 7. 落地优先级

| 优先级 | 条目 | 状态 |
| --- | --- | --- |
| P0 | 场景正交判定 + 强度衰减 | 已落地 |
| P0 | Clarity 双半径；蓝/绿分离饱和 | 已落地 |
| P0 | 人像肤色掩码 + 磨皮 + 提亮 + 额外饱和 | 已落地 |
| P1 | 暗角 | 已落地 |
| P1 | `CIFaceBalance` 可用性验证 | 未做（§11） |
| P1 | LUT 框架与自研样表 | 未接（域问题已在 §3.3 定死） |
| P2 | 去雾简化版 | 未做，默认关闭 |
| P3 | 唇色/腮红；瘦脸/大眼；天空分割 | 独立专项 |

---

## 8. 性能与内存预算（v2 新增）

| 阶段 | 分辨率 4032×3024 目标耗时 | 内存增量上限 |
| --- | --- | --- |
| 肤色掩码 kernel（含羽化） | ≤ 45 ms | ≤ 60 MB |
| 磨皮（base 高斯 + 相减 + 回贴） | ≤ 120 ms | ≤ 180 MB |
| Clarity（大半径高斯 + 相减 + 回贴） | ≤ 130 ms | ≤ 180 MB |
| 蓝/绿分离饱和 | ≤ 40 ms | ≤ 60 MB |
| 暗角 | ≤ 20 ms | ≤ 30 MB |
| 滤镜阶段合计 | **≤ 350 ms** | 峰值计入现有 450 MB / 24MP 预算内 |

超预算处理：关闭磨皮（保留掩码提亮与饱和）→ 关闭 Clarity → 整段跳过（等价 `neutral`）。

---

## 9. 验收判据（v2 新增，v1 全篇无量化指标）

### 9.1 最小验证集

| # | 样张 | 验证目标 | 定量判据 |
| --- | --- | --- | --- |
| S1 | 夜景正面人像 | 主路径：磨皮 + 提亮 | 脸部掩码 IoU ≥ 0.80；磨皮后暗部 3×3 std 变化 ≤ 15%；眉眼梯度保留率 ≥ 90% |
| S2 | 暗光侧脸（无 detector 框） | 纯肤色掩码降级路径 | 误磨面积占非皮肤 ≤ 5%；皮肤区覆盖率 ≥ 0.60 |
| S3 | 暖木色背景无人物 | 误杀测试 | 全图掩码激活率 ≤ 1% |
| S4 | 白天蓝天绿植风景 | 色相分离提饱和 | 蓝天 / 绿植饱和度增量 ≥ 8%；非目标色相饱和度漂移 ≤ 3% |
| S5 | 霓虹街景（红/紫光源） | 串色测试 | 霓虹区色相偏移 ≤ 2°；饱和度增量 ≤ 5% |

每类 ≥ 3 张，取中位数；统计口径与 `scripts/three-way-stats.py` 一致。

### 9.2 与既有基线的联动（v1 完全遗漏）

滤镜会改变局部梯度与直方图分布，**A1–A8 基线在滤镜落地后全部失效，必须重跑**：

- 磨皮会压低暗部平滑区（Y∈[8,60]、3×3 std<2）的 std 并扩大其面积 → 直接扭曲暗部统计口径；
- Clarity 与分离饱和改变梯度分布 → 影响 >250 级占比与串色判定；
- 抖动 A8 达标线 93.9%（硬失败 <80%）需在滤镜开启/关闭两种配置下分别复测，**不得沿用单配置结论**。

---

## 10. 风险与约束

1. **肤色误杀**：暖木色、棕色织物、鼠标垫易落入肤色区间；掩码必须收窄 + 人脸框约束 + 羽化 + 面积上限（§6.2 `skinMaskCoverageCeiling`）。
2. **夜景放大噪点**：去雾、Clarity、磨皮在高 ISO / 低帧数下都会放大彩噪或糊块；强度按 §6.3 衰减。
3. **塑料感**：必须回贴毛孔级高频，`keepDetail ≥ 0.5`；宁可弱不可过。
4. **banding 回潮**：滤镜不要在 8 位量化后叠曲线/提对比；量化抖动按 HDR 调研方案兜底。
5. **性能**：逐像素掩码/滤波走 kernel；CPU 逐像素只用于原型与单测。
6. **`workingFormat` 隐式依赖**：磨皮负值 detail 依赖 `CIContext` 默认 `RGBAh`。**若后续为性能把 `workingFormat` 改成 `RGBA8`，磨皮会静默失效**——改动前须回归 S1/S2，或在构造时显式固定 `workingFormat`。
7. **许可合规**：GPL 代码不入仓；GPUPixel 接入前复核 LICENSE；LUT 素材需可商用。
8. **依赖体积**：不为滤镜引入 OpenCV 或重型框架。

---

## 11. 待核对事项

- [ ] GPUPixel 仓库根 LICENSE 实际条目。
- [ ] Harbeth / BBMetalImage 维护活跃度与 iOS 27 / Metal 版本适配。
- [ ] `CIFaceBalance` 在 iOS 27 的可用性、必填参数与输出域。
- [ ] `CIColorCube` 的 `colorSpace` 与 LUT 生成域一致性（§5.6.3 已定口径，待样表验证）。
- [ ] 真机混合光下 YCrCb 肤色区间收敛（需采集人像正反样本标定）。
- [ ] `CIContext.workingFormat` 是否显式固定（见 §10.6）。
- [ ] 滤镜开启后 A1–A8 基线的重跑结论（§9.2）。
- [ ] 滤镜阶段合计耗时是否满足 §8 的 ≤350 ms（真机）。

---

## 12. v1 → v2 修订清单

| # | v1 问题 | v2 处理 |
| --- | --- | --- |
| 1 | §4.6.1 `let y` 遮蔽循环变量 `y`，`Float * Int` 编译失败 | 改 `row/col + luma`，已给可编译版本 |
| 2 | §4.6.1 Cb/Cr 0–255 常量与 0…1 输入混算，掩码恒 0 | 输入先 ×255，同域比较 |
| 3 | §4.6.2 `inputContrast` 当线性系数，抬 128 级灰雾 | 改 `CIColorMatrix` 线性缩放 |
| 4 | §5.6.2 同上 + `CIGaussianBlur` / 相减未裁剪 extent | 改 `clampedToExtent().cropped(to:)` + `CIColorMatrix` |
| 5 | §0.1 链路图漏首层 clamp 与 `OrderedDither`，gamma 位置画错 | 按 `OutputService.swift` 行号重画 |
| 6 | §3.3 称 Vibrance 在 gamma 前 | 按实况改为 gamma 后（§0.1、§3.3） |
| 7 | §6.1 把 meanLuma/highlightRatio/meanColor 挂在 `EnhancementPlan` 上 | 归回 `EnhancementRequest`，并给出实际接口改动清单 |
| 8 | `sceneKind` 三选一枚举导致夜间人像丢磨皮 | 改正交标志 `isPortrait` × `prefersLandscapeStyle` |
| 9 | 全篇无参数默认值、无衰减公式 | §6.2 参数表 + §6.3 公式 |
| 10 | 全篇无量化判据 | §9 判据表 + 最小验证集 S1–S5 |
| 11 | 无性能/内存预算 | §8 |
| 12 | 未提 `workingFormat` 隐式依赖 | §10.6 + §11 |
| 13 | `BeautifyFaceDemo` 无实用价值仍列主表 | §2.2 剔除并说明 |

---

## 13. 参考链接

- GPUImage3 — https://github.com/BradLarson/GPUImage3
- MetalPetal — https://github.com/MetalPetal/MetalPetal
- Harbeth — https://github.com/yangKJ/Harbeth
- BBMetalImage — https://github.com/Silence-GitHub/BBMetalImage
- GPUPixel — https://github.com/pixpark/gpupixel
- Luminance HDR — https://luminancehdr.com/
- AMEF 去雾 — https://github.com/agaldran/amef_dehazing
- Apple Core Image Filter Reference — https://developer.apple.com/library/archive/documentation/GraphicsImaging/Reference/CoreImageFilterReference/
- 导向滤波：He et al., *Guided Image Filtering* — https://arxiv.org/abs/1011.1749
- 双边滤波：Tomasi & Manduchi (1998)
