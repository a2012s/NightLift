import Foundation

/// 影调风格配方（PRD 3.5.5，TR-3.5.24 ~ TR-3.5.28）。
///
/// 五条配方在此集中定义，`TonePreset` 只提供各预设的中段锚点差异：
/// 1. 高光肩部滚降：曲线白点压到 250 级，>250 级像素占比预算 0.3%（TR-3.5.24）
/// 2. 黑位抬升：地板 7 级，落在 5–10 级区间，禁止纯黑裁切（TR-3.5.25）
/// 3. 限幅饱和度：轻饱和度替代全局 +S，白点钳制兜住通道溢出（TR-3.5.26）
/// 4. 保守 AWB：只校正部分偏色，保留环境色温（TR-3.5.27）
/// 5. 细节平衡：中低频厚、最高频收 + 轻锐化（TR-3.5.28）
public struct StyleRecipe: Sendable, Equatable {

    /// 曲线中段锚点，决定「中低频厚」的具体形状（取值在曲线作用域）。
    public struct Anchors: Sendable, Equatable {

        /// x = 0.25 处锚点：暗部到中低频的厚度。
        public let lowMid: Double
        /// x = 0.50 处锚点：中频厚度。
        public let mid: Double
        /// x = 0.75 处锚点：肩部起跳位置，越低滚降越早。
        public let highMid: Double

        public init(lowMid: Double, mid: Double, highMid: Double) {
            self.lowMid = lowMid
            self.mid = mid
            self.highMid = highMid
        }
    }

    /// 黑位地板（8 位级数，TR-3.5.25）。
    public let blackLiftLevels: Double
    /// 高光天花板（8 位级数，TR-3.5.24）。
    public let highlightCeilingLevel: Double
    /// 高光裁切预算：>250 级像素占比上限（TR-3.5.24）。
    public let highlightClippedBudget: Double
    /// 轻饱和度强度（TR-3.5.26）。
    public let vibrance: Double
    /// 保守白平衡保留强度（TR-3.5.27）。
    public let whiteBalanceRetention: Double
    /// 输出轻锐化强度与半径（TR-3.5.28）。
    public let sharpenAmount: Double
    public let sharpenRadius: Double
    /// 最高频收紧参数，交给降噪滤镜的 `inputSharpness`（TR-3.5.28）。
    public let highFrequencySuppression: Double

    public init(
        blackLiftLevels: Double,
        highlightCeilingLevel: Double,
        highlightClippedBudget: Double,
        vibrance: Double,
        whiteBalanceRetention: Double,
        sharpenAmount: Double,
        sharpenRadius: Double,
        highFrequencySuppression: Double
    ) {
        self.blackLiftLevels = blackLiftLevels
        self.highlightCeilingLevel = highlightCeilingLevel
        self.highlightClippedBudget = highlightClippedBudget
        self.vibrance = vibrance
        self.whiteBalanceRetention = whiteBalanceRetention
        self.sharpenAmount = sharpenAmount
        self.sharpenRadius = sharpenRadius
        self.highFrequencySuppression = highFrequencySuppression
    }

    /// 生产配方：全部参数来自 `AppConfiguration`（可调参起点）。
    public static let standard = StyleRecipe(
        blackLiftLevels: AppConfiguration.Enhancement.blackLiftLevels,
        highlightCeilingLevel: AppConfiguration.Enhancement.highlightCeilingLevel,
        highlightClippedBudget: AppConfiguration.Enhancement.highlightClippedBudget,
        vibrance: AppConfiguration.Enhancement.vibranceAmount,
        whiteBalanceRetention: AppConfiguration.Enhancement.whiteBalanceRetentionStrength,
        sharpenAmount: AppConfiguration.Enhancement.outputSharpenAmount,
        sharpenRadius: AppConfiguration.Enhancement.outputSharpenRadius,
        highFrequencySuppression: AppConfiguration.Enhancement.noiseHighFrequencySuppression
    )

    // MARK: - 曲线作用域换算

    /// 8 位级数 → 曲线作用域取值。
    ///
    /// 输出链路为 `level = 255 × pow(curveOutput, 1/γ)`（γ 即 `outputGammaExponent`），
    /// 因此曲线内的端点是「目标级数」的反推值，而不是级数本身。
    public func curveDomain(level: Double) -> Double {
        let normalized = min(max(level, 0), 255) / 255
        return pow(normalized, AppConfiguration.Enhancement.outputGammaExponent)
    }

    /// 曲线作用域取值 → 8 位级数。
    public func publishedLevel(curveOutput: Double) -> Double {
        let clamped = min(max(curveOutput, 0), 1)
        return 255 * pow(clamped, 1 / AppConfiguration.Enhancement.outputGammaExponent)
    }

    /// 曲线黑点（等价于 `curveDomain(level: blackLiftLevels)`）。
    public var blackPoint: Double { curveDomain(level: blackLiftLevels) }

    /// 曲线白点（等价于 `curveDomain(level: highlightCeilingLevel)`）。
    public var whitePoint: Double { curveDomain(level: highlightCeilingLevel) }

    // MARK: - 曲线构造（TR-3.5.24 / TR-3.5.25 / TR-3.5.28）

    /// 生成五点色调曲线：黑位地板 → 中低频厚 → 肩部滚降 → 白点限幅。
    ///
    /// 端点固定为配方端点，中段锚点按单调性逐级钳制，保证曲线严格单调且不越界。
    public func curve(anchors: Anchors) -> ToneCurve {
        let floor = blackPoint
        let ceiling = whitePoint
        let step = 0.005

        let lowMid = min(max(anchors.lowMid, floor + step), ceiling - 3 * step)
        let mid = min(max(anchors.mid, lowMid + step), ceiling - 2 * step)
        let highMid = min(max(anchors.highMid, mid + step), ceiling - step)

        return ToneCurve(points: [
            .init(x: 0.00, y: floor),
            .init(x: 0.25, y: lowMid),
            .init(x: 0.50, y: mid),
            .init(x: 0.75, y: highMid),
            .init(x: 1.00, y: ceiling)
        ])
    }

    // MARK: - 高光 / 黑位指标自检（TR-3.5.24 / TR-3.5.25）

    /// 扫描曲线统计 > 阈值的像素占比。
    ///
    /// 入参为均匀分布的场景输入，用于验证「曲线本身不可能越过白点」——
    /// 端点被压到 250 级后该占比恒为 0，天然落在 0.3% 预算内。
    public func clippedRatio(
        of curve: ToneCurve,
        thresholdLevel: Double = AppConfiguration.Enhancement.highlightCeilingLevel,
        samples: Int = 4096
    ) -> Double {
        guard samples > 0 else { return 0 }
        var clipped = 0
        for index in 0...samples {
            let x = Double(index) / Double(samples)
            if publishedLevel(curveOutput: curve.value(at: x)) > thresholdLevel {
                clipped += 1
            }
        }
        return Double(clipped) / Double(samples + 1)
    }

    /// 判定曲线是否满足高光预算与黑位区间。
    public func satisfiesStyleSpec(_ curve: ToneCurve) -> Bool {
        let blackLevel = publishedLevel(curveOutput: curve.value(at: 0))
        let inBlackRange = AppConfiguration.Enhancement.blackLiftLevelsRange
            .contains(blackLevel)
        return inBlackRange && clippedRatio(of: curve) <= highlightClippedBudget
    }
}

/// 保守白平衡（TR-3.5.27）。
///
/// 夜景的正确做法不是把路灯的暖光还原成灰白，而是只校正部分偏色：
/// 增益按 `strength` 次幂向 1 收敛（强度 0.25 即只吃掉 1/4 的偏色），
/// 且对整体偏暖的场景额外守住「红通道增益不低于蓝通道」，避免暖光被压成中性。
public struct WhiteBalanceRetention: Sendable, Equatable {

    /// 校正强度（0 = 完全保留环境色温，1 = 完全中性化）。
    public let strength: Double
    /// 逐通道增益上下限。
    public let gainRange: ClosedRange<Double>

    public init(strength: Double, gainRange: ClosedRange<Double>) {
        self.strength = strength
        self.gainRange = gainRange
    }

    /// 生产参数。
    public static let conservative = WhiteBalanceRetention(
        strength: AppConfiguration.Enhancement.whiteBalanceRetentionStrength,
        gainRange: AppConfiguration.Enhancement.whiteBalanceGainRange
    )

    /// 由场景平均色（线性光）计算逐通道增益；平均色无效时返回单位增益。
    public func gains(forMeanColor mean: SIMD3<Double>) -> SIMD3<Double> {
        let luma = Self.luma(of: mean)
        guard luma > 1e-6 else { return SIMD3(repeating: 1) }

        let raw = SIMD3(
            luma / max(mean.x, 1e-6),
            luma / max(mean.y, 1e-6),
            luma / max(mean.z, 1e-6)
        )

        // 向 1 收敛：strength 越小，保留的环境色温越多。
        var gains = SIMD3(
            pow(raw.x, strength),
            pow(raw.y, strength),
            pow(raw.z, strength)
        )

        // 暖光守恒：环境整体偏暖时不得把红通道压到比蓝通道更低。
        let isWarmScene = mean.x > mean.y * 1.02 && mean.x > mean.z * 1.02
        if isWarmScene {
            gains.x = max(gains.x, gains.z)
        }

        // 等亮度归一化：白平衡只该改色偏，不该悄悄改曝光。
        // 上一步的红通道抬升会把整体增益推高（暖光场景约 +10%），
        // 不归一化就等于额外提亮，高光更容易冲顶、黑位抬升也被放大。
        let gainLuma = Self.luma(of: gains)
        if gainLuma > 1e-6 {
            gains /= gainLuma
        }

        let range = gainRange
        return SIMD3(
            min(max(gains.x, range.lowerBound), range.upperBound),
            min(max(gains.y, range.lowerBound), range.upperBound),
            min(max(gains.z, range.lowerBound), range.upperBound)
        )
    }

    /// 亮度权重（与 `FrameColorStatistics` 的 0.299 / 0.587 / 0.114 一致）。
    public static func luma(of color: SIMD3<Double>) -> Double {
        0.299 * color.x + 0.587 * color.y + 0.114 * color.z
    }
}
