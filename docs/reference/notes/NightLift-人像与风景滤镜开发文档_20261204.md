# NightLift 人像 / 风景滤镜开源调研与开发文档（2026-12-04）

> 范围：为 NightLift（iOS 夜景提亮相机，**MIT License**）增补人像美颜与风景增强两类滤镜做技术选型与落地设计。本文检索可对照的开源库、梳理 CoreImage 原生能力、给出可落地算法、参考代码与接入点。
>
> 约定：标「已内置」的是 Apple CoreImage 现成滤镜；标「参考」的代码片段为依据公开算法自行编写，接入前需真机自测。许可为 GPL/AGPL 的项目**禁止拷贝代码**，只能读思路后重写；Apache-2.0 / MIT / BSD 可在遵守署名与条款前提下借鉴。
>
> 关联文档：`NightLift-HDR开源库与算法调研_20261204.md`（色调映射 / 抖动 / 量化 / 多帧融合）。本文只覆盖**色彩风格与局部美化**，不重复 HDR 链路结论。

---

## 0. 背景与边界

### 0.1 NightLift 现状增强链（按代码实况）

```
采集帧
  → MetalCompositionService 多帧合成（standard float16 / reduced uint8）
  → EnhancementService：依据 EnhancementPlan 选 TonePreset / StyleRecipe，
      曲线 → 保守白平衡 → Vibrance → 轻锐化
  → OutputService.makeCGImage：gamma(1/2.2) → CIVibrance → CISharpenLuminance
      → 黑位/高光钳制 → RGBA8 → JPEG(0.9)
```

关键现有结构（`Packages/Core/Sources/Core/Processing/Enhancement/`）：

- `StyleRecipe`：曲线锚点、`blackLiftLevels`、`highlightCeilingLevel`、`highlightClippedBudget`、`vibrance`、`whiteBalanceRetention`、`sharpenAmount/Radius`、`highFrequencySuppression`。
- `EnhancementPlan`：`meanLuma`、`highlightRatio`、`userEV`、`iso`、`effectiveFrameCount`、`meanColor`、`forcedPreset`。
- `AppConfiguration.Enhancement`：全局默认参数（vibrance 0.18、锐化 0.35/1.1 等）。

### 0.2 本文要回答的问题

1. 人像（磨皮 / 肤色 / 提亮 / 唇色腮红）与风景（通透 / 去雾 / 蓝天绿植 / 暗角 / LUT）分别有哪些可借鉴的开源实现？
2. 哪些能用 CoreImage 原生滤镜直接拼，哪些必须自写 Metal/CPU kernel？
3. 滤镜参数挂到现有 `StyleRecipe` / `EnhancementPlan` 的哪个位置，场景如何分流？

### 0.3 边界（本轮不做）

- 人脸关键点驱动的瘦脸 / 大眼 / 五官变形：依赖 landmarks，属独立专项，本文仅列远期方向。
- AI 分割（人像抠图、天空替换）：需模型与权重，不在纯滤镜方案内。
- 不改动当前任何 App 代码；本文为设计与调研文档。

---

## 1. 许可前提（先于一切选型）

NightLift 仓库为 MIT。接入或移植任何第三方代码前必须核对其 LICENSE：

| 许可 | 能否拷代码 | 结论 |
| --- | --- | --- |
| MIT / BSD-3 / Apache-2.0 | 可，需保留版权与许可声明 | 优先选型 |
| LGPL | 动态链接可用，静态链接需开放对应模块 | 谨慎 |
| GPL / AGPL / 商用专有 | **不可拷入 MIT 仓库**，只能读思路重写 | 仅作算法参考 |

> 待核对：部分第三方仓库的 LICENSE 在不同镜像/转载中被误标，下表「许可」一列以仓库根目录 LICENSE 文件为准，标注「待核」的条目接入前必须打开仓库复核。

---

## 2. 开源库盘点

### 2.1 通用 GPU 滤镜框架（可作为滤镜链底座参考）

| 项目 | 语言 / 平台 | 许可 | 能力 | 对 NightLift 的借鉴度 |
| --- | --- | --- | --- | --- |
| [GPUImage3](https://github.com/BradLarson/GPUImage3) | Swift / Metal，iOS·macOS | BSD-3-Clause | 实时视频/图像滤镜族，自定义 vertex/fragment，API 沿用 GPUImage2 | 高：滤镜组织方式、链接设计可对照；NightLift 现有 CI 链不必整包替换 |
| [MetalPetal](https://github.com/MetalPetal/MetalPetal) | ObjC + Swift / Metal | MIT（`MetalPetalExamples` 目录单独许可，文档 CC-BY-4.0） | Color Matrix、Color Lookup(LUT)、Exposure、Saturation、Contrast、Vibrance、RGB Tone Curve；并发与内存优化 | 高：内置 Vibrance「保肤色提饱和」与 NightLift 诉求一致，可对照其参数语义 |
| [Harbeth](https://github.com/yangKJ/Harbeth) | Swift / Metal，iOS·macOS·tvOS·watchOS | MIT | 200+ 内置滤镜，LUT 支持，输入兼容 UIImage/CIImage/MTLTexture/CVPixelBuffer/CMSampleBuffer，含相机帧接线 Demo | 中高：滤镜目录分类与 LUT 接入可参考；注意维护活跃度需复核 |
| [BBMetalImage](https://github.com/Silence-GitHub/BBMetalImage) | Swift / Metal，iOS | MIT | 80+ 滤镜、滤镜链、自定义滤镜、相机采集、Lookup 滤镜 | 中：Lookup 表滤镜与链接实现可参考；最近提交较早（约 4 年），接入前评估 |

### 2.2 人像美颜专项

| 项目 | 语言 / 平台 | 许可 | 能力 | 借鉴度 |
| --- | --- | --- | --- | --- |
| [GPUPixel](https://github.com/pixpark/gpupixel) | C++11 / OpenGL ES，iOS·Android·macOS·Win·Linux | **Apache-2.0（待核：部分旧资料记为 MIT，以仓库 LICENSE 为准）** | 磨皮、美白、瘦脸、大眼、腮红、口红；RGBA/YUV420P 输入输出，单帧 <10ms | 中：美颜参数拆分与效果分级可参考；但其栈是 OpenGL ES，NightLift 为 CI/Metal，**不建议整包移植**，算法重写成本需单列评估 |
| [BeautifyFaceDemo](https://github.com/Guikunzhi/BeautifyFaceDemo) | ObjC / GPUImage | MIT | 基于 GPUImage 的实时美颜 demo（磨皮 + 美白思路） | 低-中：教学性质，滤镜参数思路可读；UI/代码不直接复用 |

### 2.3 风景增强 / HDR / 去雾

| 项目 | 语言 / 平台 | 许可 | 能力 | 借鉴度 |
| --- | --- | --- | --- | --- |
| [Luminance HDR](https://luminancehdr.com/) | C++ / Qt，Win·macOS·Linux | GPL | 包围曝光合成 32-bit HDR，9+ 色调映射算子（Fattal / Drago / Reinhard 等）、去鬼影、局部对比 | **只读思路**：GPL 禁拷代码；色调映射算子已在 HDR 调研文档 §4.1 给出自写骨架 |
| [amef_dehazing](https://github.com/agaldran/amef_dehazing) | Python / 科研 | **许可待核** | 人工多曝光融合去雾（拉普拉斯金字塔多尺度融合），不估计深度 | 低-中：去雾思路参考；移动端落地需重写为单帧简化版 |
| OpenCV（4.x） | C++ / Python / 多平台 | Apache-2.0 | 人脸检测、肤色/滤波、双边滤波、导向滤波、CLAHE | 算法参考；不建议为滤镜整包引入移动端 OpenCV 体积 |

### 2.4 选型结论

- **优先 CoreImage 原生**：人像肤色、饱和、曲线、高光阴影、暗角、LUT 都有现成滤镜，免引第三方依赖。
- **框架只取设计不取依赖**：滤镜分类、链接、LUT 接线对照 MetalPetal / Harbeth / BBMetalImage 即可。
- **美颜 kernel 自写**：GPUPixel 效果分级作参考，磨皮/美白在 NightLift 的 Metal/CI 栈内重写。
- **GPL 项目（Luminance HDR）只看算子思路**，代码不进仓库。

---

## 3. CoreImage 原生能力清单（免接入，优先用）

### 3.1 人像相关

| 滤镜 / API | 作用 | 备注 |
| --- | --- | --- |
| `CIFaceBalance` | 调整脸部肤色到悦目色调 | 需人脸区域/脸部统计；iOS 可用性与入参版本**待核** |
| `CIVibrance` | 提升饱和但不过度拉扯肤色 | NightLift 已在用（`OutputService`）；人像场景可单独提高额度 |
| `CIRedEyeCorrection` | 修复闪光灯红眼 | 依赖人脸红眼区域信息，夜景前置闪光灯场景才需要 |
| `CIDetector`（人脸） | 检测人脸框，约束磨皮/肤色作用区域 | 无关键点，只给框；足够做「框内磨皮」 |

> CI **没有**内置磨皮、瘦脸、大眼、腮红、口红——这些必须自写 kernel 或引第三方。

### 3.2 风景 / 通用相关

| 滤镜 | 作用 |
| --- | --- |
| `CIToneCurve` | 对比度 / 影调曲线（NightLift 已用） |
| `CIHighlightShadowAdjust` | 提亮阴影、压回高光细节 |
| `CIColorControls` | 亮度 / 对比度 / 饱和度 基础调节 |
| `CISharpenLuminance` | 仅亮度通道轻锐化（NightLift 已用） |
| `CINoiseReduction` | 降噪（NightLift 已用） |
| `CIVignette` | 暗角 |
| `CIColorCurves` | 逐通道曲线 |
| `CIColorCube` / `CIColorCubeWithColorSpace` | 3D LUT 颜色映射 |
| `CIColorCubesMixedWithMask` | 双 LUT 按掩码混合（人像区一套、背景一套） |
| `CIPhotoEffect` 系列 | chrome / fade / instant / mono / noir / process / tonal / transfer 胶片风格 |

### 3.3 颜色空间约定

- 曲线 / 白平衡 / Vibrance 工作在 **linear 或 CI 内部域**，最后在 `makeCGImage` 前做 gamma；滤镜不要在已量化的 8 位域上叠曲线，否则再次放大 banding（衔接 HDR 调研 §4.4）。
- 肤色 / 色相掩码在 **YCrCb 或 HSV** 下判定，算完再回 RGB。

---

## 4. 人像滤镜算法拆解

### 4.1 模块划分（由易到难）

| 层级 | 模块 | 依赖 | 落地方式 |
| --- | --- | --- | --- |
| L1 基础 | 肤色保护提饱和、脸部提亮 | 人脸框（CIDetector）或肤色掩码 | CI 滤镜 + 掩码 |
| L1 基础 | 磨皮（边缘保持平滑） | 肤色掩码 | 自写双边/导向滤波 kernel |
| L2 精细 | 唇色、腮红、局部红润 | 人脸关键点 | 远期，需 landmarks |
| L2 精细 | 美白偏色校正 | 肤色统计 | `CIFaceBalance` 或增益矩阵 |
| L3 变形 | 瘦脸 / 大眼 | 人脸关键点 | 独立专项，本文不展开 |

### 4.2 肤色检测与掩码（所有人像效果的前置）

**目的**：只对皮肤区域生效，避免把暖色木桌、棕色鼠标垫、衣物肤色误磨。

**双通道判据（YCrCb 为主，HSV 兜底）**：

- YCrCb 常用经验区间（需按真机肤色收敛，**不可直接当硬阈值**）：
  `Cb ∈ [77, 127]`，`Cr ∈ [133, 173]`（BT.601，8 位域）。
- HSV 兜底：色相落在暖肤色带、饱和度不过低、亮度不过暗。
- 后处理：掩码做形态学开闭运算去噪点，边缘高斯羽化，避免磨皮边界硬切。
- 若有人脸框，**框外掩码直接清零**，把误杀范围压到最小。

> 注意：夜间混合光下肤色区间会漂移，掩码阈值应结合 `meanColor` 与白平衡增益自适应；宁可掩码偏小，也不要大面积误磨背景。

### 4.3 磨皮：边缘保持滤波 + 细节回贴

**核心思路**（双边滤波 / 导向滤波分层，参考 EPFL 与 Guided Filter 思路，自写实现）：

1. 分解为 base 层（低频大色块）+ detail 层（高频毛孔、雀斑、皱纹、边缘）。
2. 磨皮只压 detail 层中「皮肤瑕疵」对应的高频，**保留**眉眼、唇线、轮廓边缘。
3. 回贴一部分毛孔级高频，避免塑料感（`detail = detail * keep`，`keep ∈ [0.5, 0.9]`）。
4. 色度通道基本不动，只在亮度 Y 上平滑，防止肤色糊成一片。

**候选滤波**：

| 滤波 | 特点 | 适用 |
| --- | --- | --- |
| 双边滤波 Bilateral | 空域 + 值域双权重，保边平滑；实现简单但 O(r²) 较重 | 成片离线处理可接受 |
| 导向滤波 Guided Filter (He et al.) | 用引导图算局部线性系数，速度快、无梯度反转 | 实时预览更合适 |
| FGS / muGIF / ADF | 动态权重，毛发/边缘保留更好 | 效果优先，复杂度高，二期再评估 |

**强度建议**：夜景先降噪再磨皮；磨皮强度随 ISO / 有效帧数衰减——高噪帧上强行磨皮会把噪点糊成块。

### 4.4 美白与肤色校正

- 提亮：掩码内对 Y 做小幅上抬（不超过高光肩部），同时抑制偏红偏黄的增益，避免泛白过曝。
- 校正：优先尝试 `CIFaceBalance`；不可用则用 3×3 通道增益矩阵（增益区间可复用现有白平衡 `0.88–1.12` 的收敛思路，单独一套肤色增益）。
- 约束：美白不得把黑位抬成灰雾（衔接现有 `blackLiftLevels` 规则）。

### 4.5 唇色 / 腮红（L2，远期）

- 依赖关键点定位嘴唇 / 颧骨区域，在局部掩码内做色相/饱和度微调。
- 无 landmarks 前不做；可先以「整体轻 Vibrance」替代，不引入局部染色。

### 4.6 参考代码

#### 4.6.1 YCrCb 肤色掩码（CPU 逐像素参考实现；真机应改 Metal kernel）

```swift
/// 8 位 BT.601 YCrCb 肤色经验区间。阈值为起点，需按真机肤色样本收敛。
/// - Returns: 与输入同尺寸的 0...1 羽化掩码
func skinMaskYCrCb(_ rgb: [SIMD3<Float>], width: Int, height: Int) -> [Float] {
    var mask = [Float](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width {
            let c = rgb[y * width + x]
            let r = c.x, g = c.y, b = c.z
            // BT.601 近似
            let y  =  0.299 * r + 0.587 * g + 0.114 * b
            let cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
            let cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
            let inCb = (77...127).contains(cb * 255)
            let inCr = (133...173).contains(cr * 255)
            let reasonableY = y > 0.15 && y < 0.9
            mask[y * width + x] = (inCb && inCr && reasonableY) ? 1 : 0
        }
    }
    // TODO: 形态学去噪 + 边缘羽化（高斯模糊掩码），人脸框外清零
    return mask
}
```

#### 4.6.2 边缘保持磨皮分层（导向/双边通用骨架）

```swift
/// base/detail 分解后压细节层并回贴部分高频。
/// - Parameters:
///   - keepDetail: 保留的高频比例，0 全磨皮，1 不磨皮（建议 0.6–0.9）
func smoothSkin(base: CIImage, detail: CIImage, keepDetail: Float) -> CIImage {
    let softenedDetail = detail.applyingFilter("CIColorControls", parameters: [
        "inputSaturation": 0,            // 高频只取亮度结构
        "inputContrast": NSNumber(value: Double(keepDetail))
    ])
    return base.applyingFilter("CIAdditionCompositing", parameters: [
        "inputBackgroundImage": softenedDetail
    ])
}
```

> 上面的「分解」一步需要双边/导向滤波 kernel 产出 base；CI 没有现成导向滤波，base 可先用大半径 `CIGaussianBlur` 近似（效果次之，原型期可用），细节层 = 原图 − base。

---

## 5. 风景滤镜算法拆解

### 5.1 模块划分

| 模块 | 作用 | 落地方式 | 优先级 |
| --- | --- | --- | --- |
| Clarity 通透 | 中间调局部对比，让景物「立体」 | 双半径 USM（大半径 + 现有小半径锐化） | P0 |
| 色相分离提饱和 | 只给蓝天、绿植加饱和，其他色不动 | 色相掩码 + Vibrance/饱和 | P0 |
| LUT 预设 | 人像 / 风景 / 胶片风格一键套用 | `CIColorCube` 64³ 表 | P0 |
| 暗角 | 压四角聚焦主体 | `CIVignette` | P1 |
| 去雾 | 提升远景通透度 | DCP 简化 / HSV 约束均衡 | P2（夜景慎用） |
| 天光 / 天空分割 | 天空渐变、单独调色 | 天空掩码 + 渐变 | P3（需分割） |

### 5.2 Clarity（中间调对比，双半径 USM）

现有 `CISharpenLuminance` 是**小半径**高频锐化。Clarity 是另一回事：**大半径、低幅度**地提中间调对比，增强厚重感但不放大边缘白边。

- 大半径（数十像素）模糊得 base，`detailMid = image − base`，按幅度加回。
- 只作用亮度通道；暗部和高光两端衰减，避免把雾霭和噪点一起拉大。
- 强度随 `iso`、有效帧数下调：夜景高噪时 Clarity 收窄。

### 5.3 蓝天 / 绿植色相分离

不做全局 +S（夜景霓虹会串色，现有规则已禁用全局饱和），改为**色相掩码内单独提饱和**：

- 蓝色色相带、绿色色相带分别建掩码，边缘按色相距离羽化。
- 掩码内叠加 Vibrance / 饱和，掩码外保持原样。
- 深蓝天空与暗部绿植亮度低，提饱和前先确认未踩黑位地板。

### 5.4 去雾（远景通透，P2）

- **暗通道先验（DCP）简化版**：估计暗通道 → 大气光 → 透射率 → 反演清晰图。完整 DCP 需引导滤波细化透射率，移动端可做单帧简化。
- **HSV 约束直方图均衡**（Galdran 思路）：在 V 通道做受限直方图展平，S 通道随 V 联动，控制颜色伪影。
- **夜景风险**：夜间远景本就是低信噪比，去雾会同步放大彩噪与暗部断层；去雾强度在夜景配方里应压到很低或关闭。

### 5.5 暗角与天光

- 暗角：`CIVignette`，半径与强度按画幅；人像可略强，风景轻微。
- 天光：需天空掩码（亮度上半区 + 蓝色相），在掩码内做亮度/色温渐变；无分割模型前不做精确天空替换。

### 5.6 参考代码

#### 5.6.1 色相分离提饱和（蓝 / 绿掩码思路）

```swift
/// 在指定色相区间内提高饱和，其余像素保持不变。
/// hue 单位：弧度 [0, 2π)；blue/green 区间按真机样本微调。
func hueGuidedSaturation(_ image: CIImage,
                         hueRanges: [ClosedRange<Float>],
                         amount: Float) -> CIImage {
    // 1. 用 CI 转 HSV 或自写 kernel 取每个像素色相 h
    // 2. 落在任一区间 → mask=1，否则 0，边缘羽化
    // 3. 提饱和层 = image.applyingFilter("CIColorControls", saturation: amount)
    // 4. 结果 = mask ? 提饱和层 : 原图（可用 CIColorCubesMixedWithMask 思路的掩码混合）
    image // 占位：接入时替换为上述四步
}
```

#### 5.6.2 双半径 Clarity 骨架

```swift
func clarity(image: CIImage, radius: Float, amount: Float) -> CIImage {
    let base = image.applyingFilter("CIGaussianBlur", parameters: [
        "inputRadius": NSNumber(value: Double(radius))
    ])
    let mid = image.applyingFilter("CISubtractBlendMode", parameters: [
        "inputBackgroundImage": base
    ])
    let boosted = mid.applyingFilter("CIColorControls", parameters: [
        "inputContrast": NSNumber(value: Double(amount))
    ])
    return image.applyingFilter("CIAdditionCompositing", parameters: [
        "inputBackgroundImage": boosted
    ])
}
```

#### 5.6.3 3D LUT 接入（`CIColorCube`）

```swift
/// dimension: 常用 64；cubeData 为 dimension³ × 4 的浮点 premultiplied RGBA，
/// 顺序：列=R、行=G、平面=B。
func applyLUT(image: CIImage, cubeData: Data, dimension: Int) -> CIImage {
    let filter = CIFilter.colorCube()
    filter.inputImage = image
    filter.cubeDimension = Float(dimension)
    filter.cubeData = cubeData
    filter.extrapolate = true
    return filter.outputImage ?? image
}
```

- LUT 素材版权：**不得直接打包商业预设 cube**；自研或使用明确可商用的 LUT。
- 双区域混合：人像区 LUT + 背景 LUT 用 `CIColorCubesMixedWithMask`，掩码坐标系需在真机核对。

---

## 6. 与 NightLift 链路的对接设计

### 6.1 数据结构扩展建议（不改动现有字段，只追加）

在 `Core/Processing/Enhancement/` 下按现有 `StyleRecipe` 模式追加：

```swift
/// 人像配方（L1：磨皮/提亮/肤色；L2 字段留空待 landmarks）
public struct PortraitRecipe: Sendable, Equatable {
    public let skinMaskEnabled: Bool
    public let smoothingKeepDetail: Double   // 高频保留比例
    public let faceLift: Double            // 脸部提亮幅度
    public let vibranceBoost: Double        // 人像额外饱和额度
    // 远期：lipTint, blush, landmarkBased 变形参数
}

/// 风景配方（通透/分离饱和/暗角/去雾）
public struct LandscapeRecipe: Sendable, Equatable {
    public let clarityAmount: Double
    public let clarityRadius: Double
    public let skyGreenSaturation: Double
    public let vignette: Double
    public let dehazeAmount: Double         // 夜景趋近 0
}
```

`EnhancementPlan` 增加场景粗判结果（如 `sceneKind: .night | .portrait | .landscape`），由 `meanLuma / highlightRatio / meanColor` 与可选人脸框决定；`forcedPreset` 机制已有人工强制入口，可复用。

### 6.2 链上插入点

```
合成 → 场景识别（人脸框 + 统计量）
     → 基础曲线/白平衡（现有）
     → 人像阶段（掩码内磨皮/提亮/肤色）   ← PortraitRecipe
     → 风景阶段（Clarity/分离饱和/暗角） ← LandscapeRecipe
     → Vibrance / 锐化（现有）
     → LUT 预设（可选，全局或双区域）
     → gamma → 钳制 → 量化抖动 → 编码
```

- 人像与风景阶段互斥为主，允许少量叠加（如人像也可加轻暗角）。
- 所有局部效果在**量化前**完成；掩码 kernel 输出与主链同精度（float16）。

### 6.3 预览与成片分离

- 预览用低强度、廉价 kernel；成片用完整强度。
- 美颜/分割类 kernel 先在成片链路落地，预览迭代放二期，避免拖慢取景帧率。

---

## 7. 落地优先级

| 优先级 | 条目 | 依据 |
| --- | --- | --- |
| P0 | Clarity 双半径骨架；蓝/绿分离饱和；LUT 框架与自研样表 | 全部可用 CI + 自写轻 kernel，不依赖人脸库 |
| P0 | 场景粗判（统计量分流人像/风景/夜景） | 复用现有 `EnhancementPlan` 统计字段 |
| P1 | 肤色掩码（YCrCb + 人脸框约束 + 羽化）；边缘保持磨皮 Metal kernel | 人像核心，需真机肤色样本收敛阈值 |
| P1 | 暗角；`CIFaceBalance` 可用性验证 | CI 现成 |
| P2 | 去雾简化版；唇色/腮红局部染色 | 风险高，夜景需衰减；依赖 landmarks |
| P3 | 瘦脸/大眼等关键点变形；天空分割替换 | 独立专项 |

## 8. 风险与约束

1. **肤色误杀**：暖木色、棕色织物、鼠标垫等易落入肤色区间；掩码必须收窄并用人脸框约束，边缘羽化。
2. **夜景放大噪点**：去雾、Clarity、磨皮在高 ISO / 低帧数下都会放大彩噪或糊块；强度按 `iso`、`effectiveFrameCount` 衰减。
3. **塑料感**：磨皮必须回贴毛孔级高频；宁可弱不可过。
4. **banding 回潮**：任何滤镜不要在 8 位量化后叠曲线/提对比；局部效果在 float16 域完成，量化抖动仍按 HDR 调研方案兜底。
5. **性能**：逐像素掩码/滤波走 Metal；CPU 逐像素只用于原型与单测，不上真机成片。
6. **许可合规**：GPL 项目代码不入仓；GPUPixel / amef_dehazing 接入前先核对 LICENSE；LUT 素材需可商用授权。
7. **依赖体积**：不为滤镜整包引入 OpenCV 或重型框架，优先 CI/Metal 自写。

## 8.1 具名滤镜定档与实测（2026-12-04 收尾）

参考界面两张（1000029104 / 1000029105）给出的具名清单，逐条落成 6+6 款配方，
名称落在 `filter.preset.<id>`，风格差异由 `StyleFilterStage` 的
「曝光 → 白平衡 → 影调曲线 → 饱和 → vibrance → clarity → 色相带 → 暗角」链实现。

调参过程中被测试挡下来的两处真问题：

| 问题 | 现象 | 修法 |
| --- | --- | --- |
| 富士蓝「不够冷」 | 实测红通道绝对值上升（0.576→0.589），断言失败 | 判据本身错：影调曲线会把整张抬亮，冷不能看绝对值，改看蓝红比值（0.864→0.910）。配方不动 |
| 鲜花增色「把叶子也加了饱和」 | 绿叶彩度 +0.17，画面发脏 | 全局 saturation 0.14→0.03、vibrance 0.30→0.06，花色调全部交给 330°/0°/285° 三条色相带。改后品红 +0.225、红 +0.177、绿叶仅 +0.076 |
| 桂花香「金色削顶」 | 暖金色块彩度打满 1.000，阶调丢失 | 色温 0.30→0.22、金色带 0.22→0.12、金色亮度 0.04→0.02，改后 0.941 |

真实照片验收（`IMG_20231122_214848.jpg`，4624×3472，夜景，走完整
`PhotoFilterService.encodeJPEG` 链路，非仅滤镜阶段）统计：

| 成片 | 平均亮度 | p1 / p50 / p99 | 高光削顶 | 平均彩度 |
| --- | --- | --- | --- | --- |
| 原图 | 79.4 | 10.3 / 63.3 / 218.0 | 0.03% | 53.6 |
| 富士蓝 | 87.3 | 12.3 / 72.0 / 222.7 | 0.03% | 51.6 |
| 鲜花增色 | 82.8 | 9.3 / 67.0 / 224.3 | 0.10% | 67.5 |
| 桂花香 | 90.1 | 11.7 / 74.7 / 228.7 | 0.14% | 67.6 |
| 粉奶油 | 96.1 | 21.0 / 81.3 / 222.7 | 0.01% | 62.4 |
| 清透浅灰 | 94.4 | 19.3 / 79.3 / 227.7 | 0.10% | 40.7 |
| 超清自然感 | 82.4 | 4.3 / 65.3 / 231.3 | 0.19% | 60.2 |

结论：全部配方高光削顶 ≤0.2%、无整幅发白，方向与名字一致（富士蓝更冷、清透浅灰降饱和
−13、粉奶油抬黑位 p1 10→21、超清自然感拉两端）。测试门禁 136（Core）+ 36（Render）全绿。

## 9. 待核对事项

- [ ] GPUPixel 仓库根 LICENSE 实际条目（Apache-2.0 与旧资料 MIT 说法不一致）。
- [ ] Harbeth / BBMetalImage 最新提交时间与维护活跃度，是否适配当前 iOS/Metal 版本。
- [ ] `CIFaceBalance` 在 iOS 27 的可用性、必填参数与输出域。
- [ ] `CIColorCubesMixedWithMask` 掩码坐标系与 alpha 语义。
- [ ] 肤色 YCrCb 区间在 NightLift 真机混合光下的收敛样本（需采集人像正反样本标定）。
- [ ] 自研 64³ LUT 样表的观感校准，避免与现有 Vibrance/曲线叠加过饱和。

## 10. 参考链接

- GPUImage3 — https://github.com/BradLarson/GPUImage3
- MetalPetal — https://github.com/MetalPetal/MetalPetal
- Harbeth — https://github.com/yangKJ/Harbeth
- BBMetalImage — https://github.com/Silence-GitHub/BBMetalImage
- GPUPixel — https://github.com/pixpark/gpupixel
- BeautifyFaceDemo — https://github.com/Guikunzhi/BeautifyFaceDemo
- Luminance HDR — https://luminancehdr.com/
- AMEF 去雾代码 — https://github.com/agaldran/amef_dehazing
- Apple Core Image Color Effect Filters — https://developer.apple.com/documentation/coreimage/color-effect-filters
- Apple Core Image Filter Reference（CIColorCube 等）— https://developer.apple.com/library/archive/documentation/GraphicsImaging/Reference/CoreImageFilterReference/
- Apple Auto Enhancing Images（CIFaceBalance / CIVibrance / CIRedEyeCorrection）— https://developer.apple.com/library/archive/documentation/GraphicsImaging/Conceptual/CoreImaging/ci_autoadjustment/ci_autoadjustmentSAVE.html
- 导向滤波：He et al., *Guided Image Filtering* — https://arxiv.org/abs/1011.1749
- 双边滤波：Tomasi & Manduchi, *Bilateral Filtering for Gray and Color Images* (1998)
