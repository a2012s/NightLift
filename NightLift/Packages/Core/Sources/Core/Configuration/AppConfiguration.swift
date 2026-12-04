import Foundation

/// 全局参数中心。
///
/// 纪律：所有可调数值集中在此，禁止散落到各 Service。数值来源为 PRD v1.4，
/// 注释中的 `TR-` / `FR-` 编号指向需求条目，`附录 A` 指向《关键参数速查表》。
/// 修改参数必须同步改 PRD，并在此标注对应条目。
public enum AppConfiguration {

    // MARK: - 分辨率档位（1.4 / 2.3.1）

    /// 分辨率档位。像素尺寸为该档位原生输出尺寸。
    public enum ResolutionTier: String, CaseIterable, Identifiable, Sendable {
        case twelveMP = "12MP"
        case twentyFourMP = "24MP"
        case fortyEightMP = "48MP"

        public var id: String { rawValue }

        /// 原生像素尺寸（宽 × 高）。
        public var pixelSize: (width: Int, height: Int) {
            switch self {
            case .twelveMP: return (4032, 3024)
            case .twentyFourMP: return (5712, 4284)
            case .fortyEightMP: return (8064, 6048)
            }
        }

        public var megapixels: Double {
            let size = pixelSize
            return Double(size.width * size.height) / 1_000_000
        }
    }

    /// 默认输出档位（FR-1.4.1：V1 默认 12MP；24MP 不再向用户开放）。
    public static let defaultResolutionTier: ResolutionTier = .twelveMP

    /// 默认输出编码（1.4：JPEG 质量 0.9）。见 Output.jpegQuality。
    public static let defaultOutputIsJPEG = true

    // MARK: - 曝光（2.2.3 / 3.3.2）

    public enum Exposure {
        /// 曝光补偿范围（2.2.3）。
        public static let evRange: ClosedRange<Double> = -1.0...2.0
        /// 曝光补偿默认值（2.2.3）。
        ///
        /// 0.8 是面向极暗夜景的固定正偏置；在室内 / 有屏幕光源的场景，它会和自动补曝、
        /// 逆光曲线叠成约 +0.8 EV 的固定提亮（实测 1s 室内成片中位冲到显示域 0.68）。
        /// 收到 0.35 保留轻夜景倾向，真正的暗光补偿交给自动补曝与用户 EV，避免亮场景泛白。
        public static let evDefault: Double = 0.35
        /// 曝光补偿步进（2.2.3）。
        public static let evStep: Double = 0.1
        /// 目标偏移钳制区间（3.3.2）。
        public static let targetOffsetClampEV: ClosedRange<Double> = -4.0...2.0
        /// 每帧欠曝余量（3.3.2）。
        public static let perFrameUnderexposureMarginEV: Double = 0.3
        /// 手持快门上限系数：t ≤ 3 / 等效焦距（3.3.2）。
        public static let handheldShutterSafetyFactor: Double = 3.0
        /// 手持快门绝对上限（3.3.2：min(1/8 s, 3/f)）。
        public static let handheldShutterCeilingSeconds: Double = 1.0 / 8.0
        /// 稳定（三脚架/放置）快门上限（3.3.2）。
        public static let stableShutterCeilingSeconds: Double = 0.5
        /// 自动时长档位：手持（3.3.2）。
        public static let handheldDurationPresetsSeconds: [Double] = [3.0, 2.0, 1.0]
        /// 自动时长档位：稳定（3.3.2）。
        public static let stableDurationPresetsSeconds: [Double] = [10.0, 6.0, 3.0]
        /// 帧间曝光容差：快门相对偏差（3.3.3）。
        ///
        /// 暗光高 ISO（实测 7392）设备实际快门/ISO 漂移大，旧 15% 把正常帧当容差外拒掉；
        /// 多帧合成有逐通道归一化增益兜底，帧间小幅曝光差可被拉齐，容差放宽到 25%。
        public static let frameShutterTolerance: Double = 0.25
        /// 帧间曝光容差：ISO 相对偏差（3.3.3）。
        public static let frameISOTolerance: Double = 0.30
        /// 曝光稳定截止时间：会话开始后 1.5 s（3.3.3）。
        public static let exposureSettleDeadlineSeconds: Double = 1.5
        /// 手动时长钳制区间（TR-3.3.9）。D-5 已定稿选项 A：V1 保留手动时长入口。
        public static let manualDurationClampSeconds: ClosedRange<Double> = 0.5...30.0
        /// 手动时长步进（TR-3.3.9）。
        public static let manualDurationStepSeconds: Double = 0.5
    }

    // MARK: - 稳定性判定（3.3.4）

    public enum Stability {
        /// 角速度阈值（rad/s）。
        public static let angularVelocityThreshold: Double = 0.02
        /// 持续判定时长（s）。
        public static let holdDurationSeconds: Double = 1.0
    }

    // MARK: - 帧数与采集（3.3.2 / 2.5.3）

    public enum FramePlan {
        /// 各档帧数区间（3.3.2）。
        public static func frameCountRange(for tier: ResolutionTier) -> ClosedRange<Int> {
            switch tier {
            // PRD 817：推导 <3 帧不强行凑帧，保留 1–2 帧走 2.5.2 兜底。
            case .twelveMP: return 1...32
            case .twentyFourMP: return 1...16
            case .fortyEightMP: return 1...1
            }
        }

        /// 采集超时 = 计划时长 + 2.0 s（2.5.3）。
        public static let captureTimeoutPaddingSeconds: Double = 2.0

        /// 24MP 走 photo output（TR-3.2.1），帧间隔目标上限（P0-02 / D-3）。
        public static let twentyFourMPMaxFrameIntervalSeconds: Double = 0.7
    }

    // MARK: - 配准与锐度（3.4）

    public enum Alignment {
        /// 配准降采样比：1/2 线性尺寸（3.4.2）。
        ///
        /// 暗光整改 P1：原值 1/4（长边 4032 → 1008）在夜景上特征点太少，单应性要么拟合
        /// 出错误变换、要么直接失败退单位矩阵，等于没配准，叠加后暗部糊成一片。
        /// 1/2 图（2016 宽）把可用特征点提高到 4 倍；代价是 Vision 输入面积 ×4。
        public static let downsampleScale: Double = 0.5
        /// 配准合理性阈值：画幅长边 12%（3.4.4）。
        public static let plausibilityThresholdRatio: Double = 0.12
        /// 锐度拒绝阈值系数：已见帧中位数 × 0.5（3.4.5）。
        public static let sharpnessRejectFactor: Double = 0.5
    }

    // MARK: - 合成与归一化（3.5）

    public enum Composition {
        /// 失配度块尺寸：1/4 图上 16×16（3.5.2）。
        public static let mismatchBlockSizeQuarterRes = 16

        /// 鬼影阈值下限：clamp(0.10 + 0.03 × 档数, 0.10, 0.30)（3.5.2）。
        public static func ghostingLowerBound(isoStops: Double) -> Double {
            min(max(0.10 + 0.03 * isoStops, 0.10), 0.30)
        }

        /// 鬼影阈值上限 = 下限 + 0.35（3.5.2）。
        public static let ghostingUpperBoundOffset: Double = 0.35

        /// 归一化增益钳制区间（3.5.3）。
        public static let normalizationGainClamp: ClosedRange<Double> = 0.5...2.0
        /// 归一化均值下限，低于此值放弃归一化（3.5.3）。
        ///
        /// 暗光整改 P1：原值 0.004 在夜景上会把「整帧确实很暗」误判成无效帧而放弃归一化，
        /// 三档时长就再也拉不齐；线性光域 1e-3 已接近 8 位量化噪声的等效亮度，
        /// 再低才是真的没有信息。同时帧均值改用裁尾稳健统计（`robustMeanColor`），
        /// 避免路灯/招牌把整帧均值顶高。
        public static let normalizationMeanFloor: Double = 1e-3

        /// 降噪强度倍数，按有效帧数（3.5.19）。
        public static func denoiseStrengthMultiplier(effectiveFrameCount: Int) -> Double {
            switch effectiveFrameCount {
            case 8...: return 1.0
            case 4...7: return 1.3
            case 2...3: return 1.8
            default: return 2.5
            }
        }
    }

    // MARK: - 人脸（4.2）

    public enum Face {
        /// 人脸检测耗时预算（s），超时即跳过人脸分支（4.2.4）。
        public static let detectionTimeBudgetSeconds: Double = 0.150
        /// 人脸框外扩比例（4.2.5）。
        public static let boxExpansionRatio: Double = 0.10
        /// 人脸 mask 羽化半径区间（px）（4.2.2）。
        public static let maskFeatherRadiusPixels: ClosedRange<Double> = 8...16
    }

    // MARK: - 内存（4.5.1）

    public enum Memory {
        /// 峰值内存预算（MB），按档位（4.5.1）。
        public static func peakBudgetMegabytes(for tier: ResolutionTier) -> Int {
            switch tier {
            case .twelveMP: return 300
            case .twentyFourMP: return 450
            case .fortyEightMP: return 400
            }
        }

        /// 累加器字节数（TR-4.5.1，用于预检）。
        ///
        /// 累加器为 rgba16Float：RGB 存加权颜色和、A 存权重和（TR-3.5.1），
        /// 即 4 通道 × 2 字节；24MP 约 196 MB，与 4.5.1 分档表一致。
        public static func accumulatorBytes(for tier: ResolutionTier) -> Int {
            let size = tier.pixelSize
            return size.width * size.height * 4 * MemoryLayout<UInt16>.size
        }
    }

    // MARK: - 超时（2.5.3）

    public enum Timeout {
        /// 处理超时上限（s），按档位与帧数（2.5.3）。
        public static func processingTimeoutSeconds(for tier: ResolutionTier, frameCount: Int) -> Double {
            switch tier {
            case .twelveMP:
                return min(4.0 + 0.30 * Double(frameCount), 20.0)
            case .twentyFourMP:
                return min(6.0 + 0.60 * Double(frameCount), 25.0)
            case .fortyEightMP:
                return 6.0
            }
        }
    }

    // MARK: - 存储预检（2.5.5）

    public enum Storage {
        /// 拍摄前剩余空间检查系数：该档位单张预估体积 × 3（2.5.5）。
        public static let precheckVolumeFactor: Double = 3.0
        /// 各档单张预估体积（MB），预检基准（FR-2.5.4），M6 以实测值校准。
        public static func estimatedSingleShotMegabytes(for tier: ResolutionTier) -> Double {
            switch tier {
            case .twelveMP: return 4
            case .twentyFourMP: return 9
            case .fortyEightMP: return 18
            }
        }
    }

    // MARK: - 后期增强（3.5.5）

    public enum Enhancement {
        /// 高光占比自动切换预设的阈值（TR-3.5.22，M3 调参起点）。
        ///
        /// 0.15 偏低：画面一侧的屏幕 / 局部亮块占到 18% 就被误判成逆光剪影，启用三档里
        /// 抬暗部、厚中调最狠的曲线，导致整片泛白。提到 0.22，只有显著亮背景才走逆光档。
        public static let highlightRatioThreshold: Double = 0.22
        /// 场景平均亮度低于该值时判为街景夜景（TR-3.5.22，M3 调参起点）。
        public static let meanLumaThreshold: Double = 0.35
        /// 降噪强度 ISO 归一化下限。
        public static let noiseISOFloor: Double = 100
        /// 降噪强度 ISO 归一化上限。
        public static let noiseISOCeiling: Double = 3200
        /// 高 ISO 下的降噪强度基线（CINoiseReduction inputNoiseLevel，M3 调参起点）。
        public static let noiseMaxStrength: Double = 0.04
        /// 轻量降噪的锐度保留参数（TR-3.5.28：最高频收紧，保留值从 0.4 下调到 0.28，
        /// 更高频的噪声/伪细节交给多帧平均与轻锐化，而不是降噪滤镜自己留边）。
        public static let noiseHighFrequencySuppression: Double = 0.28
        /// 等效增益追溯使用的中灰参考值（TR-3.5.23）。
        public static let referenceMidGray: Double = 0.18
        /// 暗光自动补曝的目标显示域亮度（0..1，TR-3.5.20 补）。
        /// 平均亮度低于该值时，按差距向中灰回调一档基准增益；用户 EV 仍在此之上叠加微调。
        /// 夜景 key 不宜抬到日间中灰（0.40 偏亮，成片易过曝），收到 0.32 保留夜景观感。
        public static let autoExposureTargetLuma: Double = 0.32
        /// 自动补曝 EV 上限：避免把暗部噪声一起抬爆（与手持快门/ISO 上限共同托底）。
        public static let autoExposureMaxEV: Double = 0.5
        /// 高光占比达到该阈值时，自动补曝按逆光保护打折，防止亮部炸白。
        public static let autoExposureHighlightThreshold: Double = 0.08
        /// 逆光/高亮场景下自动补曝的保留比例（其余让给肩部滚降）。
        public static let autoExposureHighlightScale: Double = 0.3

        // MARK: 影调风格配方（TR-3.5.24 ~ TR-3.5.28）

        /// 输出链路 gamma 指数，等于 `CIGammaAdjust inputPower = 1/2.2` 的倒数。
        /// 用于把「目标 8 位级数」反推到色调曲线的作用域取值。
        public static let outputGammaExponent: Double = 2.2
        /// 黑位地板（8 位级数，TR-3.5.25：5–10 级，禁止纯黑裁切）。
        public static let blackLiftLevels: Double = 7
        /// 黑位抬升允许区间（8 位级数，TR-3.5.25）。
        public static let blackLiftLevelsRange: ClosedRange<Double> = 5...10
        /// 高光天花板（8 位级数，TR-3.5.24：曲线白点压到该级数，肩部在下方完成滚降）。
        public static let highlightCeilingLevel: Double = 250
        /// 高光裁切预算：>250 级像素占比上限（TR-3.5.24，0.3%）。
        public static let highlightClippedBudget: Double = 0.003
        /// 8 位 JPEG 编码余量（级）。
        ///
        /// YCbCr 转换 + 4:2:0 色度子采样 + 质量 0.9 的 8×8 DCT 量化会在高对比边缘产生
        /// 向上振铃：实测白点 250 级出片解码后峰值 253、>250 级占比 2.9%。留 6 级余量
        /// （曲线白点仍是 250）后实测峰值 ≤250、超预算像素归零。这是编码器特性，
        /// 与曲线形状无关；改动 JPEG 质量或色度采样方式时须重新标定。
        public static let outputEncodingHeadroomLevels: Double = 6
        /// 轻饱和度（`CIVibrance inputAmount`，TR-3.5.26）。
        ///
        /// 夜景满屏霓虹/路灯，全局 +S 必然串色，故改为低饱和提升、已饱和区域少动。
        /// 三轮真机复验（招财猫/折叠椅场景）：降噪松绑后成片 sat 仍只有原生 34%~42%，
        /// 中低饱和彩色被抹到近灰，0.30 的 Vibrance 补不回；提到 0.36 再补一档中低饱和，
        /// 已接近限幅的区域仍由 Vibrance 自行少动，串色风险由白点钳制兜住。
        public static let vibranceAmount: Double = 0.36
        /// 保守白平衡保留强度（TR-3.5.27）：只校正该比例的偏色，其余保留环境色温。
        public static let whiteBalanceRetentionStrength: Double = 0.25
        /// 白平衡增益上下限（TR-3.5.27），避免把夜景强行拉成中性灰。
        public static let whiteBalanceGainRange: ClosedRange<Double> = 0.88...1.12
        /// 输出轻锐化强度（`CISharpenLuminance inputSharpness`，TR-3.5.28）。
        public static let outputSharpenAmount: Double = 0.35
        /// 输出轻锐化半径（像素，TR-3.5.28：短半径，避免宽白边）。
        public static let outputSharpenRadius: Double = 1.1

        // MARK: 合成后亮度归一化与黑电平锚定（TR-3.5.20 补，暗光整改 P0）

        /// 合成后中位数亮度的归一化目标（线性光）。
        ///
        /// 1 s / 2 s / 3 s 三档实测成片均值相差 20%+：时长被当成亮度增益用了。
        /// 合成完成后按本值把中位数拉回同一基准，档位差异收敛而整体曝光基调不变。
        /// 对齐中灰参考 0.18，不再把夜景中位抬到 0.25 的偏亮区间（Night Sight/Prism
        /// 夜景 key 约 0.12，此处取折中，避免与自动补曝叠加后整体过曝）。
        public static let lumaTargetMedian: Double = 0.18
        /// 归一化 EV 上限（±）。只收敛跨档差异，不做场景重曝光。
        public static let lumaNormalizationMaxEV: Double = 0.5
        /// 中位数低于该值时放弃归一化：近乎全黑时缩放只会把噪点一起放大。
        public static let lumaNormalizationMedianFloor: Double = 1e-3
        /// 黑电平锚点的保守取用比例：只吃掉 p2 分位的一部分，暗部层次留给曲线。
        public static let lumaBlackAnchorRatio: Double = 0.8
        /// 黑电平锚点上限（线性光）。0.05 ≈ 显示域 43 级（0.02 时）。
        ///
        /// 暗光整改 P0-2 二次调参：0.05 实测把 p2 与 p10 压成同一级（成片 p2 = p10 = 7.0、
        /// 跨度 0），暗部平台化。上限收到 0.02（≈5/255 的线性段），配合下方
        /// `lumaBlackRampLevels` 的斜坡，锚点只负责吃掉真灰雾，不再整段抹平。
        public static let lumaBlackAnchorMax: Double = 0.02
        /// 锚点以下保留的线性斜坡级数（8 位级数，相对黑位地板）。
        ///
        /// 平地化根因：`[anchor, 1] → [0, 1]` 的仿射把 anchor 以下的像素全部压到 0，
        /// 曲线黑位地板再把 0 抬到 7 级，整片暗部就只剩一个值。锚点以下改为压缩到
        /// 「黑位地板 + 本值」这条斜坡上，暗部纹理与噪声仍有级差，不再是一块死板。
        public static let lumaBlackRampLevels: Double = 8
        /// 暗部（p1）相对 p2 的保守取用比例：锚点取 `min(p2, p1)` 侧，防止 p2 分位被灰雾拉高。
        public static let lumaBlackAnchorDeepRatio: Double = 0.8

        // MARK: 通道分离降噪（暗光整改 P1-5）

        /// 色度降噪模糊半径下限（像素）。ISO 低时接近纯亮度降噪。
        public static let chromaDenoiseRadius: Double = 1.6
        /// 色度降噪模糊半径上限（像素）。色度人眼分辨率低，模糊 3px 不掉细节却能把彩噪抹平。
        public static let chromaDenoiseMaxRadius: Double = 3.2
        /// 色度降噪混合强度下限（0…1）。
        ///
        /// 三轮阶段帧（ISO 7392）：降噪步把 sat 0.308→0.121、暖调 R-B 0.025→0.001，
        /// 中低饱和彩色被抹成中性灰，后续 vibrance/白平衡补不回已归零的色度。基线收到 0.32，
        /// 低中 ISO 保留更多原始彩色，彩噪主要交给半径模糊而非整段替换色度。
        public static let chromaDenoiseAmount: Double = 0.32
        /// 色度降噪混合强度上限（0…1）。
        /// 收到 0.55：高 ISO 中调保留约 45% 原始色度，不再被整片抹平；暗部由 darkMax 单独托底。
        public static let chromaDenoiseMaxAmount: Double = 0.55
        /// 暗部色度加强的亮度门槛（8 位级数，显示域）。
        ///
        /// 实测暗区彩噪仍比中间调高 2.5 倍：同一份 `amount` 对 Y≥40 的区域刚好够用，
        /// 对更暗的区域则是「看得见的红绿斑」。低于本门槛（含插值过渡带）的像素
        /// 单独按 `chromaDenoiseDarkAmountBoost` 加码。
        public static let chromaDenoiseDarkLumaLevels: Double = 40
        /// 暗部色度加强量（叠加在 ISO 插值出的 `amount` 之上）。
        /// 提到 0.16：暗部彩噪仍比中调多压一档，但保留比不再压到只剩 12%。
        public static let chromaDenoiseDarkAmountBoost: Double = 0.16
        /// 暗部色度混合比上限（0…1）。
        ///
        /// 不能沿用 `chromaDenoiseMaxAmount`：高 ISO 时 `amount` 本身就顶在上限，
        /// 再叠加加强量会被同一个上限吃掉，暗部加强等于没做。留 0.60，暗部仍保留约 40%
        /// 原始色度，避免暗部仅存的色彩信息被抹成中性灰。
        public static let chromaDenoiseDarkMaxAmount: Double = 0.60

        // MARK: 暗光输出 ceiling（暗光整改 P0-3 补）

        /// 暗光场景的输出编码余量（级）。
        ///
        /// 常规场景留 6 级吸收 YCbCr + 4:2:0 的向上振铃；暗光成片里高光只有灯芯与反光，
        /// 留 6 级等于把 21.4% 的像素硬钳在 244 以下（实测撞顶率 21.4%）。
        /// 暗光降到 2.5 级，剩下的过冲交给 soft knee 平滑收口，不再硬撞天花板。
        public static let outputEncodingHeadroomLevelsDark: Double = 2.5
        /// soft knee 的起压宽度（级）：从 `ceiling - 本值` 开始按指数曲线压向 ceiling。
        public static let outputSoftKneeLevels: Double = 10
    }

    // MARK: - 滤镜（TR-3.5.29 ~ TR-3.5.32）

    /// 人像 / 风景滤镜参数。所有「比例」类字段都相对长边或短边归一化，
    /// 与分辨率档位无关；强度衰减公式见 `FilterStrengthProfile.resolve`。
    public enum Filter {
        /// 默认滤镜取向。
        public static let defaultSelection: FilterKind = .auto

        // MARK: 场景分流

        /// 肤色占比上限：超过即视为背景误判（暖木地板 / 棕色织物），只信人脸框。
        public static let skinMaskCoverageCeiling: Double = 0.35
        /// 无脸时判定为人像所需的最小肤色占比。
        ///
        /// 0.03 过低：暖木地板、棕色织物、粉袋等暖调杂物易越过 3% 被误判成人像，
        /// 在无人脸框时叠加磨皮/提亮/饱和增益。提到 0.18：真实人像脸+脖颈占比通常
        /// 高于该值，暖调背景杂物多在 0.03…0.17，不再误判。
        public static let skinCoveragePortraitThreshold: Double = 0.18

        // MARK: 肤色掩码

        /// 肤色 Cb 区间（0…255 域，BT.601）。
        public static let skinCbRange: ClosedRange<Double> = 77...127
        /// 肤色 Cr 区间（0…255 域，BT.601）。
        public static let skinCrRange: ClosedRange<Double> = 133...173
        /// 肤色亮度下限（0…1）。
        public static let skinLumaMin: Double = 0.15
        /// 肤色亮度上限（0…1）。
        public static let skinLumaMax: Double = 0.90
        /// 掩码羽化半径（相对长边）。
        public static let skinMaskFeatherRatio: Double = 0.0020
        /// 掩码判定过渡带宽度（Cb/Cr 边缘软化的归一化宽度）。
        public static let skinMaskSoftEdge: Double = 8
        /// kernel 半径下限（像素），避免低档位分辨率下羽化半径不足 1 px。
        public static let maskMinimumRadiusPixels: Double = 1.5

        // MARK: 人像

        /// 磨皮细节回贴比例（0.5…0.9，越大越保留毛孔）。
        public static let portraitSmoothingKeepDetail: Double = 0.72
        /// base 层高斯半径（相对长边）。
        public static let portraitSmoothingRadiusRatio: Double = 0.0045
        /// 掩码内提亮（EV，不越过高光肩部）。
        public static let portraitFaceLiftEV: Double = 0.10
        /// 掩码内额外饱和。
        public static let portraitVibranceBoost: Double = 0.12

        // MARK: 风景

        /// 双半径 USM 的中低频增益。
        public static let landscapeClarityAmount: Double = 0.22
        /// Clarity 大半径（相对长边）。
        public static let landscapeClarityRadiusRatio: Double = 0.0120
        /// 色相带内饱和增量。
        public static let landscapeHueSaturationAmount: Double = 0.28
        /// 蓝天色相中心（度）。
        public static let skyHueCenter: Double = 220
        /// 蓝天色相半宽（度）。
        public static let skyHueHalfWidth: Double = 25
        /// 绿植色相中心（度）。
        public static let foliageHueCenter: Double = 120
        /// 绿植色相半宽（度）。
        public static let foliageHueHalfWidth: Double = 40
        /// 色相带羽化宽度（度）。
        public static let hueFeather: Double = 15
        /// 暗角强度。
        public static let landscapeVignetteIntensity: Double = 0.35
        /// 暗角半径（相对短边）。
        public static let landscapeVignetteRadius: Double = 1.6
        /// 夜景街景下的暗角折减系数。
        public static let nightVignetteScale: Double = 0.6
        /// 去雾强度（默认 0，夜景不启用）。
        public static let landscapeDehazeAmount: Double = 0.0
        /// 允许去雾的 ISO 上限。
        public static let dehazeMaxISO: Double = 400

        // MARK: 强度衰减

        /// 磨皮满强度的 ISO 上限。
        public static let portraitISOFullEffect: Double = 800
        /// 磨皮衰减到下限的 ISO。
        public static let portraitISOZeroEffect: Double = 3200
        /// 磨皮满强度所需有效帧数。
        public static let portraitFrameCountFullEffect: Double = 8
        /// 人像强度下限（不完全关闭，避免相邻帧跳变）。
        public static let portraitScaleFloor: Double = 0.30
        /// 风景强度下限。
        public static let landscapeScaleFloor: Double = 0.40
    }

    // MARK: - 输出（3.6.1）

    public enum Output {
        /// JPEG 编码质量（3.6.1）。
        public static let jpegQuality: Double = 0.9
    }

    // MARK: - 结果页（TR-3.2.10）

    public enum Result {
        /// result 期间进入后台保留未保存成片的时长（TR-3.2.10：10 分钟）。
        public static let unsavedBackgroundRetentionSeconds: Double = 600
    }

    // MARK: - 发热（4.7.1）

    public enum Thermal {
        /// 降级阈值（4.7.1）：fair / serious / critical 分别对应降帧、降档、限流。
        public static let downgradeLevelsOrdered = ["fair", "serious", "critical"]
        /// 低电量模式下强制降级（5.2.4）。
        public static let forceDowngradeInLowPowerMode = true
        /// 取景空闲时的预览帧率上限（热治理）：预览常开不再跑满 format 最高帧率。
        public static let idlePreviewFPS: Double = 30
        /// 连续完成拍摄达到该次数后强制冷却（热治理）。
        public static let consecutiveCaptureThreshold: Int = 5
        /// 连续拍摄后的强制冷却时长（s），期间禁用快门并提示。
        public static let cooldownSeconds: Double = 8
        /// 会话中断/失效后的最小重启间隔（s），避免反复 startRunning 继续加热。
        public static let sessionRestartCooldownSeconds: Double = 4
        /// 启动失败后的指数退避基线（s）：4 → 8 → 16 → 30，逐次翻倍。
        public static let sessionRestartBackoffBaseSeconds: Double = 4
        /// 启动退避上限（s），避免无上限拉长等待。
        public static let sessionRestartBackoffMaxSeconds: Double = 30
        /// `critical` 持续该时长后才释放会话硬件（s）。
        ///
        /// 临界抖动时若一进入 critical 就 stopRunning，会话会在 critical ↔ serious
        /// 之间反复启停，既降不了温又会把相机子系统拖入异常态。
        public static let criticalSuspendDelaySeconds: Double = 20
        /// 热状态回落后需要稳定保持的时长（s），早于该时长不恢复会话（滞回）。
        public static let thermalRecoveryStableSeconds: Double = 10
        /// 释放会话硬件后的最小恢复间隔（s）。
        public static let criticalRecoveryCooldownSeconds: Double = 20
        /// 系统压力（videoDeviceNotAvailableDueToSystemPressure）后的静默期（s）。
        public static let pressureCooldownSeconds: Double = 30
        /// 两次 activeFormat 切换之间的最小间隔（s），防止过密重配置拖崩相机。
        public static let formatSwitchMinIntervalSeconds: Double = 1.5
        /// 热压力下单帧采集的像素预算（≈12MP），降低 ISP 与内存带宽负载。
        public static let reducedFramePixelBudget: Int = 12_000_000
        /// 后台停留超过该时长（s）后彻底摘除 input/output，把相机硬件交还系统。
        ///
        /// 只停 `startRunning` 仍保留会话所有权；App 被长时间挂起时残留占用会让
        /// 系统相机也拿不到设备，表现为黑屏且必须重启设备才能恢复。
        public static let backgroundReleaseDelaySeconds: Double = 20
        /// 60 s 内允许的运行时错误自愈次数，超过后进入 degraded 可恢复态。
        public static let runtimeErrorRecoveryLimit: Int = 2
        /// 运行时错误自愈的统计窗口（s）。
        public static let runtimeErrorWindowSeconds: Double = 60
    }

    // MARK: - 诊断（5.3）

    public enum Diagnostics {
        /// 有效帧低于该值视为兜底触发（NFR-5.3.2）。
        public static let fallbackFrameThreshold: Int = 3
        /// 最近拍摄诊断保留条数，避免无限增长。
        public static let recentSessionLimit: Int = 20
        /// 首次安装包体积预算（NFR-5.4.6，单位 MB）。
        public static let installSizeBudgetMegabytes: Int = 80
    }

    // MARK: - 交互（3.7.3）

    public enum Interaction {
        /// 快门最小点击区（pt）（3.7.3）。
        public static let shutterMinimumTapArea: Double = 44
    }

    // MARK: - 相机（3.2）

    public enum Camera {
        /// 镜头档位（FR-2.1.x）：1× 主摄、0.5× 超广角、2× 为 1× 数字裁切，不切物理镜头。
        public static let lensFactors: [Double] = [0.5, 1.0, 2.0]
        public static let defaultLensFactor: Double = 1.0
        /// 会话预热在后台队列执行，冷启动到可拍 ≤2 s（5.1.1）。
        public static let coldStartToReadyBudgetSeconds: Double = 2.0
        /// 快门响应预算（5.1.1）。
        public static let shutterResponseBudgetSeconds: Double = 0.2
        /// 镜头切换等待新镜头首帧的上限（TR-4.8.2）。
        public static let lensSwitchFirstFrameTimeoutSeconds: Double = 2.0
    }
}
