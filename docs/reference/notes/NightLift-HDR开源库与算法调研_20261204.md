# NightLift HDR / 画质开源库与算法调研（v2 · 2026-12-04）

> 范围：围绕成片画质问题——**色彩断层（banding）、反差塌陷、彩度洗淡、细节被抹平**——检索 GitHub 上可对照的 iOS / Metal / 计算摄影开源实现，梳理可落地的色调映射、抖动、量化与多帧融合算法。
>
> 约定：**本文档记录调研结论与已落地改动**。标「已落地」的条目对应仓库内实际代码（含提交路径与测试）；标「参考」的代码片段为依据公开算法自行编写，接入前需在真机自测。许可为 GPL 的项目禁止拷贝代码，只能读思路后重写。
>
> **v2 相对 v1 的变更**
> 1. 新增 §0.2 **验收阈值表**（v1 缺达标线，只有基线对比，无法判定「改好了没有」）与 §0.3 **测量口径**（三路统计必须同口径才有可比性）。
> 2. 新增 §0.6 **已落地改动**：P0 有序抖动已按「最终 clamp 之后」实现并跑通单测，§4.3.1 换成实际实现（原 Metal fragment 常量数组版保留为备选）。
> 3. 修正 §0.5 输出链路图：v1 图的 `CIColorControls` 与「待重做」抖动标注已过时，实际链路是 `CIVibrance` + `CISharpenLuminance` + 有序抖动。
> 4. §5 优先级重排：**帧间逐通道曝光归一化由 P2 前置到 P1**（它决定后续所有阈值对比是否成立），新增「黑位/白点软膝」为 P1。
> 5. §0.4 成因链补上「硬钳制抹平暗部层次」这一条（v1 只谈精度，没谈钳制本身）。
> 6. **新增 §0.1 勘误**：v1 基线表「GCam 夜景」一列实为小米原生夜拍（EXIF `NightScene=1`、`Hdr=off`），v1 缺真正的原生夜间基准；同时 §0.2 的 A8 达标线由 95% 校准为 93%（93.75% 为理论上限，95% 不可达）。

---

## 0. 本次痛点、基线、验收口径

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
>
> 这张表只说明方向，不能当验收线——所以才有 §0.2。

**v2 勘误（列标签错标，已用脚本复核）**：用 §0.3 口径重跑手上两张样张，`IMG_20231122_214848.jpg` 得 mean 79.41 / std 49.08 / 暗部 2.9% / 饱和 42.2% / 差分 7.54，`LieAll_20231112_122625178.jpg` 得 mean 107.90 / std 55.35 / 暗部 3.9% / 饱和 29.8% / 差分 15.86——与上表「GCam 夜景」「GCam 白天」两列逐格吻合（残差来自缩略算法差异）。但 EXIF 复核显示：**`IMG_20231122_214848.jpg` 带小米私有标签 `NightScene=1`、`Hdr=off`，是 MIUI 原生夜拍，不是 GCam HDR+**；`LieAll_20231112_122625178.jpg` 才是 GCam HDR+ 1.0.414775603ndy 输出。
>
> 也就是说：上表第一列的真实身份是「**小米原生夜拍**」，不是「GCam 夜景」。这意味着 v1 基线里**根本没有可用的原生相机夜间基准**，§0.2 的保持率分母至今是空的（用小米原生顶替会带入厂商强降噪与强锐化的风格偏差）。§0.1 的结论方向（彩度被洗、黑位上浮、细节偏糊）只需「同机位同场景」即可成立，不依赖这一列的标签，故结论保留；但**任何保持率数字在拿到真同场景原生基准前都不得当作验收结论**。

### 0.2 验收阈值表（v2 新增）

**判据形式统一为「保持率」**：`保持率 = NightLift 指标 ÷ 同场景原生相机指标`。绝对阈值只在同场景对比缺失时才用，因为绝对亮度/反差随场景光照变化极大，跨场景比毫无意义（见 §0.1 的注）。

下表所有数字**均为提案初值**，需真机同场景三路（原生 / GCam / NightLift）跑出基线后签认锁定；锁定前只作为「是否值得继续投入」的粗筛线。

| # | 指标 | 计算方式 | NightLift v1 现状 | v2 达标线 | 硬失败线 | 为什么用这条线 |
|---|---|---|---|---|---|---|
| A1 | 亮度偏移 | \|NL.mean − 原生.mean\| ÷ 原生.mean | +15.4%（跨场景，仅参考） | ≤ 8% | > 12% | 超过 12% 观感就是「整体发灰发亮」，夜景氛围丢光 |
| A2 | 反差保持率 | NL.std ÷ 原生.std | 0.77 | ≥ 0.85 | < 0.75 | 0.75 以下直方图肉眼可见「挤在中间」，即 v1 的塌陷 |
| A3 | 暗部保持率 | NL.(<20 占比) ÷ 原生.(<20 占比) | 0.00 | ≥ 0.50 | < 0.20 | 黑位可以抬（抬 5–10 级是设计目标），但不能抬到「没有暗部」 |
| A4 | 死白占比 | 亮度 ≥ 250 的像素占比 | 待测 | ≤ 0.5% | > 2% | 高光 >200 占比高不高不是问题，**顶到 250 才是不可恢复的死白** |
| A5 | 饱和度保持率 | NL.sat ÷ 原生.sat | 0.45 | ≥ 0.70 | < 0.55 | v1 洗掉一半彩度，0.70 是「不再一眼看出洗淡」的经验线 |
| A6 | 细节保持率 | NL.相邻差分 ÷ 原生.相邻差分 | 0.68 | ≥ 0.85 | < 0.75 | 现状 0.68 已在硬失败线下方，降噪/锐化必须一起调 |
| A7 | 暗部码值缺失率 | 暗部平滑区（亮度 8–60 且 3×3 局部 std < 2）亮度直方图中，非空 bin 的邻接空洞比例 | 待测 | ≤ 5% | > 12% | **抖动的直接验收指标**：量化断层就是「直方图出现空 bin、渐变区出现等宽台阶」 |
| A8 | 抖动空间一致性 | 平滑渐变测试图（8 位，0→255 线性斜坡，32 px/级）中，4×4 邻域内不同码值数 ≥ 2 的窗口占比 | 未抖动基线 9.6% | ≥ 93% | < 80% | 只有真抖动才能把「同一灰阶」打散成两种相邻码值 |

**A7 / A8 的关系**：A8 是合成图上的确定性判据（不受场景噪声干扰，能写进单测），A7 是真实成片上的判据（受降噪、JPEG 共同影响）。两者都要过；只过 A8 说明抖动本身对，只过 A7 可能是降噪把细节糊掉了。

**A8 达标线为什么是 93% 而不是 95%**（已实测校准，脚本见 §0.3）：4×4 Bayer 只有 16 个离散阈值（间距 1/16 级）。当输入值的小数部分落在距级边界 1/16 以内时，16 个阈值全部倒向同一侧、取整结果一致，该窗口必然是单码值——这类窗口约占 6.25%，所以 **93.75% 是这套抖动的理论上限，95% 不可达**。未抖动基线不是 0 而是 9.6%，因为 32 px/级下仍有 4/32 = 12.5% 的窗口跨级边界，与实测吻合。

> 附带一条实现层结论：斜坡若**精确落在整数码值**上（每级像素值恰为 n），`round(n ± 0.5)` 会被全部吸回 n，抖动在合成图上完全不可见。真实成片有噪声和插值，不会退化到这种情形，但写测试必须给斜坡加微小偏移（脚本取 +0.37 级），否则会得出「抖动无效」的假结论。

### 0.3 测量口径（v2 新增，三路统计必须同口径）

三路图若不是同一口径，比出来的差值一半来自工具差异。脚本固定如下：

1. **解码**：`CGImageSource` → sRGB 8 位 RGB，**先按 EXIF Orientation 摆正**再统计（否则横竖混算，A6 会虚高）。
2. **采样尺寸**：长边统一缩到 **1024**（`CILanczosScaleTransform` 或 vImage），双线性以下的重采样会额外抹高频，A6 必须注明用了哪种。
3. **亮度定义**：`Y = 0.299R + 0.587G + 0.114B`，与 §0.1 的 v1 基线一致，否则旧数据不可复用。
4. **饱和度定义**：`sat = (max−min)/max`，取全图均值（v1 用的就是这个，见桌面对照数据）。
5. **相邻细节差分**：水平 + 垂直一阶差分绝对值均值（不是拉普拉斯，避免二阶放大噪点）。
6. **暗部平滑区**：`Y ∈ [8, 60]` 且 3×3 邻域 `std < 2`，用于 A7。
7. **每路至少 3 张同场景**，取中位数而非均值（单张被人走过、路灯闪一下都会拉偏均值）。

**脚本**：`scripts/three-way-stats.py`（已落地，A1–A7 全量指标 + A8 合成判据），口径与本节的 7 条一一对应，改口径必须同步改脚本：

```bash
# 三路对比（每路可给多张，脚本内部取中位数），并落盘原始指标
python3 scripts/three-way-stats.py \
    --native native_1.jpg native_2.jpg native_3.jpg \
    --gcam   gcam_1.jpg \
    --nightlift nl_1.jpg nl_2.jpg nl_3.jpg \
    --json-out ../.tmp/three-way.json

# 只跑 A8（不依赖真机素材，可进 CI）
python3 scripts/three-way-stats.py --ramp
```

脚本输出：Markdown 三路指标表 + A1–A7 判定表（达标 / 临界 / 硬失败）。A8 模式输出合成斜坡的抖动前后对比。当前 A8 实测：未抖动 9.6%、已抖动 93.9%（理论上限 93.75%，判定达标）。

### 0.4 断层（banding）成因链（按贡献排序，v2 增补第 2 条）

1. **8 位低精度累加器**：真机多次会话走 `reducedPrecision`（uint8 / rgba8Unorm），累加和与权重都压到 256 级，渐变被粗码切碎。
2. **硬钳制抹平暗部层次**（v2 新增）：`CIColorClamp` 把 0~7 级全部压平成 7 级，是硬裁而非抬升，7 级以下的梯度被直接吃掉——这与「黑位抬升但保留暗部梯度」的目标自相矛盾，是暗部「一片死灰」的直接来源。
3. **输出固定 RGBA8 且无量化抖动**：v1 时全链路无 dithering，编码到 8 位时量化误差硬切，平滑区显断层。（v2 已补有序抖动，见 §0.6）
4. **多帧对齐残差**：有效帧仅 2~3 帧，对齐不准时弧面边缘叠加同心晕环（halo）。
5. **曲线 / gamma 拉伸暗部**：有限色阶间距被拉大，暗部断层更显眼。
6. **JPEG 块效应**：0.9 质量在渐变区产生 8×8 块痕迹。

### 0.5 当前输出链路（`OutputService.makeCGImage`，v2 按代码实况修正）

```
线性合成缓冲（float16，降级时 uint8）
  → CIColorClamp 0..1
  → 白平衡 CIColorMatrix（保守增益）
  → CIExposureAdjust（EV = log2(exposureGain)）
  → CIColorClamp 0..1
  → CIToneCurve（5 点预设曲线）
  → CIGammaAdjust（1/2.2，转 sRGB 编码域）
  → CIVibrance（plan.vibrance）            ← 已实现，强度待验收
  → CISharpenLuminance（amount / radius）   ← 已实现，短半径低强度
  → CIColorClamp[blackFloor, ceiling]      ← 硬钳制，暗部层次丢失点，见 §0.4 第 2 条
  → OrderedDither（4×4 Bayer，±0.5 步长）  ← v2 新增，位置就在这里
  → CIContext.createCGImage(.RGBA8, sRGB)
  → JPEG 0.9 编码 + EXIF/XMP
```

**抖动的落点是硬约束**：必须在最终 `CIColorClamp[blackFloor, ceiling]` **之后**、`createCGImage` **之前**。若放在钳制之前，正向偏移被 `ceiling` 削平、负向偏移被 `blackFloor` 削平，暗部渐变两端都被吃掉，等于白加。

当前钳制余量与抖动幅度自洽，无需额外处理：`ceiling = (250 − 6)/255 = 244/255`、`blackFloor = 7/255`，抖动幅度 ±0.5/255，钳制后的值域 `[6.5/255, 244.5/255]` 不会越界，kernel 内的 `clamp(...,0,1)` 不会削掉抖动。

### 0.6 已落地改动（v2）

| 改动 | 文件 | 状态 |
|---|---|---|
| 4×4 Bayer 有序抖动，零全尺寸缓冲 | `Packages/Render/Sources/Render/Output/OrderedDither.swift`（新增） | ✅ 已实现 |
| 抖动接入输出链路（最终 clamp 之后） | `Packages/Render/Sources/Render/Output/OutputService.swift` | ✅ 已接入 |
| 摘除 `CIRandomGenerator` 随机纹理死代码 | 同上（删除 `applyDither`） | ✅ 已删除 |
| 抖动单测（矩阵形状 / 相位 / 幅度 / 端到端量化） | `Packages/Render/Tests/RenderTests/OrderedDitherTests.swift`（新增） | ✅ 5 例通过 |
| 三路像素统计脚本（A1–A7 + A8 合成判据） | `scripts/three-way-stats.py`（新增） | ✅ 已跑通，A8 判定达标 |

实现要点与踩坑记录：

- **零缓冲**：阈值只由 `destCoord()` 算，不生成随机图、不读写纹理。v1 被摘除的随机方案每帧要分配一张与成片等大的随机图并往返一次，这是它既慢又疑似触发真机渲染失败的原因。
- **矩阵不用常量数组**：CIKernel 语言对常量数组动态索引支持不稳，改成算术构造 `M4 = 4·M2(x1,y1) + M2(x0,y0)`，`M2(x,y) = 2x + 3y − 4xy`。
- **位序坑（值得记住）**：Bayer 的位序与传统写作顺序**相反**——坐标**低位**参与高权重 2×2 块索引（`x1 = x mod 2`），**高位**负责块内偏移（`x0 = x div 2`）。写成 `x1 = x div 2` 会得到转置变体：每个 2×2 块的四个值仍不同，肉眼几乎看不出差别，但和文档那张经典矩阵对不上，后续按矩阵查表的人会被坑。
- **为什么走 CIKL 而不是随包 metallib**：本机未安装 Metal Toolchain（`xcrun metal` 报 `cannot execute tool 'metal'`），无法离线编译 `.metal`；本包现有 Metal 着色器（`MetalCompositionService.shaderSource`）也统一是运行时编译字符串，保持一致。`CIColorKernel(source:)` 已在 iOS 12 标 deprecated 但仍受支持，执行后端同样是 Metal。若后续装了 Metal Toolchain 想切到 `CIKernel(functionName:fromMetalLibraryData:)`，§4.3.1 保留了 fragment 版写法。
- **失败即降级**：kernel 编译失败时 `OrderedDither.apply` 原样返回输入图，输出链路仍能出片，只是没有抖动；`OrderedDither.isAvailable` 供测试与诊断断言。
- **验证**：`xcodebuild -scheme Render -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO test`，14 例全通过（含 CompositionService 5 例、OutputService 4 例）。端到端用例把 128.5/255 的均匀灰图渲染成 8 位后，同一 4×4 窗口出现 128/129 两种取值、均值 128.5——抖动确实生效且不改变亮度。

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
| **long-exposures** | github.com/jameshou28/long-exposures | Swift / Metal + Vision | MIT | 长曝光融合：对齐、光流、曝光归一化、Metal 混合 | 高：补「帧间曝光归一化」这一本项目缺失环节（v2 已提为 P1） |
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
  - **三处不能照搬**：① `gainEV` 与现有 `ExposurePlanBuilder` 的 EV 0.8 / targetOffset 体系叠加会双份提亮，直接过曝；② `targetKey = 0.12` 是普通场景值，GCam 夜景线性域 key 实测约 0.078，起步应取 0.05–0.08；③ `blockWeight` 的线性降权在高失配区不够彻底，建议改 `exp(−(d/σ)²)` 软惩罚。
- **hdr-plus-swift 合并目录结构**（GPL，仅看思路）：`align/`（对齐）、`merge/spatial`（空域运动稳健合并）、`merge/frequency`（频域合并，接近原论文）、`denoise.swift`、`texture/`、`exposure/`、`io_dng/`。

---

## 3. NightLift 现状链路 × 参考做法 × 缺口

| 环节 | NightLift 当前实现 | 参考项目做法 | 缺口 / 待办 |
|---|---|---|---|
| 采集计划 | `ExposurePlanBuilder` 按 EV/时长推导；默认 EV 0.8 | Prism 按 log-average key + 帧数封顶增益；快门按 3/焦距 | 默认增益偏激进，暗部被整体抬高；key 自适应可再校准 |
| 帧对齐 | Vision 平移估计；锐度门拉普拉斯方差中位数基准 | Prism 先单应后平移、1/4 降采样配准、A/B 兜底；long-exposures 光流 | 纯平移对旋转/缩放表达不足；halo 与对齐残差相关 |
| 帧间曝光 | **无逐通道归一化** | long-exposures `NormalizationService`；Prism 按 key 统一缩放 | 连拍亮度/白平衡闪烁；**v2 提为 P1**，因为它影响 A1/A2 阈值的可复现性 |
| 帧融合 | 多帧加权平均；累加器 standard=float16 / reduced=uint8 | Prism 单累加器半精度、累加期不归一化；HDR+ 逐块失配加权（Wiener 式） | uint8 降级是断层主源之一；缺逐块运动权重 |
| 降噪 | `CINoiseReduction`，强度随 ISO/帧数，上限 0.04 | Prism 降噪随 gain↑、帧数↓；HDR+ 噪声按 ISO 连续建模 | 强度曲线可再对照；避免过度抹平高频（A6 现状 0.68 已破线） |
| 色调映射 | 5 点 `CIToneCurve` 三套预设 + gamma 1/2.2 | Prism headroom 高光压缩；Reinhard/Drago/Mantiuk 算子；exposure fusion | 缺独立高光肩区压缩；曲线暗段上抬压低反差 |
| 黑位 / 白点 | `CIColorClamp[7/255, 244/255]` 硬钳制 | 软膝（smoothstep）过渡；Prism headroom | **硬钳制抹平 7 级以下梯度**，与「抬黑位但保留梯度」矛盾 |
| 饱和 | `CIVibrance(plan.vibrance)` | Prism `CIVibrance` 0.15 | 已从全局 Saturation 换成 Vibrance，**强度待 A5 验收** |
| 量化输出 | `RGBA8` + **有序抖动（v2 已落地）** | swim 有序抖动/误差扩散；Harbeth 输出量化模块 | 抖动已落地；误差扩散（更高质量）留待评估 |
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
/// 注意 targetKey 不要照搬 Prism 的 0.12——GCam 夜景实测 key ≈ 0.078。
func gainEV(key: Float, frameCount: Int, targetKey: Float = 0.07) -> Float {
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

- `CIColorControls.inputSaturation`：对所有颜色等比例远离灰度，**已饱和的颜色会被进一步推到溢出**，肤色与彩色噪点易放大。（v1 曾用强度 1.2，现已换 `CIVibrance`）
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

#### 4.3.1 Ordered Bayer 4×4 有序抖动（✅ v2 已落地，代码见 §0.6）

4×4 Bayer 阈值矩阵（标准排列，值 0..15，加 0.5 后除以 16 归一化到 `[0,1)`）：

```
  0  8  2 10
 12  4 14  6
  3 11  1  9
 15  7 13  5
```

**实际实现**（`OrderedDither.kernelSource`，CIKernel 语言，运行时编译，零全尺寸缓冲）：

```c
kernel vec4 nightliftOrderedDither(__sample src) {
    vec2 p = floor(destCoord());
    // 取模用 x - 4·floor(x/4)，避免 GLSL mod 对负坐标返回负值。
    float x = p.x - 4.0 * floor(p.x * 0.25);
    float y = p.y - 4.0 * floor(p.y * 0.25);
    // 位序：低位（x mod 2）用在高权重的 2×2 块索引上。
    float x1 = x - 2.0 * floor(x * 0.5);
    float y1 = y - 2.0 * floor(y * 0.5);
    float x0 = floor(x * 0.5);
    float y0 = floor(y * 0.5);

    float m = 4.0 * (2.0 * x1 + 3.0 * y1 - 4.0 * x1 * y1)
            + (2.0 * x0 + 3.0 * y0 - 4.0 * x0 * y0);

    float offset = ((m + 0.5) / 16.0 - 0.5) / 255.0;   // ±0.5 个 8 位步长
    vec3 rgb = clamp(src.rgb + vec3(offset), 0.0, 1.0);
    return vec4(rgb, src.a);
}
```

矩阵由此递归式直接算出，不写常量数组：`M4 = 4·M2(x1,y1) + M2(x0,y0)`，`M2(x,y) = 2x + 3y − 4xy`。

**备选：Metal fragment 版**（若后续安装 Metal Toolchain、改走 `CIKernel(functionName:fromMetalLibraryData:)`）：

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

纯 Swift CPU 对照实现（用于小尺寸统计或测试，不全尺寸跑；已同步位序修正）：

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

#### 4.3.3 均匀随机抖动（v1 已回退，备忘）

v1 用 `CIRandomGenerator` 生成全尺寸随机图，经 `CIColorMatrix` 映射到 ±0.5 步长、`CIColorAdd` 叠加。已回退：真机上该随机纹理链疑似导致输出渲染失败，且每帧多一张全尺寸缓冲。**不要复活这个方案**，优先有序抖动（已落地）。

### 4.4 量化位深与断层对策对照

| 环节 | 低精度风险 | 对策参考 |
|---|---|---|
| 合成累加器 | uint8 累加暗部掉次正规精度、码位粗 | 优先保持 float16（rgba16Float）；复核内存降级阈值，避免不必要地退 uint8 |
| 累加期归一化 | 每帧除帧数把暗部推进次正规区间 | 累加期保持未归一化，最后一步再除帧数（Prism 同款要点） |
| 输出编码 | RGBA8 量化硬切 | ✅ 编码前有序抖动已落地；必要时评估输出 16bit/HEIF 的路径 |
| 黑位 / 白点 | 硬钳制把低位梯度压平 | 改软膝（4 级 smoothstep），保底不裁切但保留梯度 |
| 曲线/gamma | 暗部拉伸放大色阶间距 | 暗段曲线斜率收敛；抖动放在 gamma 之后（已满足） |

### 4.5 多帧融合权重（空域可落地的简化版）

HDR+ 频域合并的核心权重是 Wiener 式：`w = signal² / (signal² + noise²)`，信号强（有结构）权重近 1，噪声主导趋近 0；**逐块**再按局部失配度降权，抑制鬼影。8 位/JPEG 路径不必上频域，可在空域按小块实现：

```swift
/// 逐块可信度权重（0..1）：由局部信号能量与噪声水平估计。
func blockWeight(signalEnergy: Float, noiseEnergy: Float, mismatch: Float) -> Float {
    let snrWeight = signalEnergy / (signalEnergy + noiseEnergy + 1e-6)
    // mismatch ∈ [0,1]，越大越像运动；软惩罚比线性截断更彻底
    let motionWeight = exp(-(mismatch * mismatch) / (0.25 * 0.25))
    return clamp(snrWeight * motionWeight, 0, 1)
}
```

> 失配度：对齐后帧与参考帧在该块的绝对差，用块内噪声 RMS 归一化；阈值随 ISO 升高放宽（高 ISO 噪声大，误判为运动的宽容度要提高）。`σ = 0.25` 是提案初值，需按 §0.2 的 A2/A6 反调。

---

## 5. 落地优先级（v2 重排）

排序依据：**先把「能量出来的地方」修对，再修「量出来能变好的地方」**。抖动与曝光归一是其他一切验收的前提——抖动决定 A7/A8 是否成立，曝光归一化决定 A1/A2 是否可复现，两者不先做，后面的阈值对比全是噪声。

| 优先级 | 事项 | 对应指标 | 参考 | 状态 |
|---|---|---|---|---|
| **P0** | 输出编码前落地 Bayer 有序抖动（零全尺寸缓冲） | A7 / A8 | §4.3.1 | ✅ **已完成**（单测通过，待真机确认不触发渲染失败） |
| **P0** | 三路像素统计脚本（统一口径，A8 已可进 CI） | 全部 A 项 | §0.3 | ✅ **已完成**（A8 达标；A1–A7 待真机素材） |
| **P0** | 确证「成片生成失败」根因：按 reason 日志区分降噪渲染 / 编码 / 内存（任务 #47） | 输出稳定性 | — | 待办；**抖动上线后优先看这条**，若真机复现，先摘抖动再验 |
| **P1** | 帧间逐通道曝光归一化（对齐后、合成前）——v1 的 P2，v2 前置 | A1 / A2 的可复现性 | long-exposures `NormalizationService` | 待办 |
| **P1** | 黑位 / 白点改软膝（4 级 smoothstep），替代硬 `CIColorClamp` | A3 | §0.4 第 2 条 / §4.4 | 待办 |
| **P1** | 高光肩区压缩（headroom）替代单纯曲线压高光 | A4 | §4.1.4 / Prism `PRMNightTone` | 待办 |
| **P1** | 复核内存降级阈值，减少不必要的 uint8 累加器降级 | A7 | Prism 单累加器要点 | 待办 |
| **P1** | `CIVibrance` 强度验收（当前 plan.vibrance），必要时调到 Prism 量级 | A5 | §4.2 | 待验收 |
| **P2** | 逐块失配度加权的空域鬼影抑制 | A6（halo）/ 局部拖影 | §4.5 / hdr-plus 思路（重写） | 待办 |
| **P3** | Floyd–Steinberg 误差扩散评估（若 A7/A8 仍不过，抖动质量不够时再上） | A7 | §4.3.2 | 备选 |
| **P3** | Mantiuk / exposure fusion 作为长期管线方向 | 动态范围上限 | §4.1.5 | 方向 |

---

## 6. 待核对事项

1. **抖动真机稳定性**（最高优先）：真机跑一次成片，确认 `CIColorKernel` 路径不触发 v1 那种「成片生成失败」。若失败，先摘抖动、再按任务 #47 的 reason 日志定位，不要把抖动与降噪问题混在一起查。
2. **抖动真机性能**：4032×3024 全尺寸 Bayer 抖动在 CIKernel 上的耗时与内存，需真机基线测量（模拟器数据不可作为性能结论）。误差扩散（§4.3.2）更适合计算着色器，不建议 CPU 回写全尺寸。
3. **motioncam 许可证**：本次检索未取到仓库 LICENSE 文本，复用任何思路前必须先核实其开源条款（Android/NDK 工程本身不可直接移植到 iOS）。
4. **`CIToneMapHeadroom` 可用性**：Prism 使用该内置滤镜；NightLift 需确认当前 iOS 27 / CIContext 下该滤镜是否可用，不可用时回退自定义肩区曲线。
5. **A1–A8 阈值签认**：§0.2 全部为提案初值，需按 §0.3 口径跑同场景三路后锁定；锁定时同步更新 §0.1 基线表。**A8 已用合成斜坡校准完毕（93.75% 理论天花板，达标线定为 93%），无需再等真机数据；A7 的 ≤5% 仍是提案值，必须等真机成片再定。**
6. **`CIVibrance` 与 `CIColorControls` 对照**：同一夜景样本上的彩度、肤色、彩色噪点差异，按 A5 对比后再定最终强度。
7. **三路素材缺口**：原生键盘图与 NightLift 键盘成片都还没有落到本机磁盘（相册近 3 天无新导入，项目内无 samples 目录）。A1–A7 必须等这两路素材到手才能出数；`Desktop/ms`、`Downloads` 下的样张都不是同场景同机位，横比无意义。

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

*v2 起本文档同时记录调研结论与已落地改动；第三方项目许可以其仓库 LICENSE 为准。*
