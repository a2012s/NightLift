import Foundation

/// 增强请求。场景统计与拍摄参数来自合成阶段。
public struct EnhancementRequest: Sendable, Equatable {
    public let meanLuma: Double
    public let highlightRatio: Double
    public let userEV: Double
    public let iso: Double
    public let effectiveFrameCount: Int
    /// 场景平均色（线性光），供保守白平衡使用（TR-3.5.27）；全 0 表示未统计。
    public let meanColor: SIMD3<Double>
    /// 设置页强制指定时非 nil（TR-3.5.22）。
    public let forcedPreset: TonePreset?

    public init(
        meanLuma: Double,
        highlightRatio: Double,
        userEV: Double,
        iso: Double,
        effectiveFrameCount: Int,
        meanColor: SIMD3<Double> = .zero,
        forcedPreset: TonePreset? = nil
    ) {
        self.meanLuma = meanLuma
        self.highlightRatio = highlightRatio
        self.userEV = userEV
        self.iso = iso
        self.effectiveFrameCount = effectiveFrameCount
        self.meanColor = meanColor
        self.forcedPreset = forcedPreset
    }
}

/// 增强参数（TR-3.5.20 / TR-3.5.23）。
public struct EnhancementPlan: Sendable, Equatable {
    public let preset: TonePreset
    public let curve: ToneCurve
    /// 用户 EV 对应的线性光增益。
    public let exposureGain: Double
    public let noiseReductionStrength: Double
    /// 写入 EXIF 的等效提亮增益（EV）。
    public let effectiveGainEV: Double
    /// 保守白平衡逐通道增益（TR-3.5.27）。
    public let whiteBalanceGains: SIMD3<Double>
    /// 轻饱和度强度（TR-3.5.26）。
    public let vibrance: Double
    /// 输出轻锐化强度与半径（TR-3.5.28）。
    public let sharpenAmount: Double
    public let sharpenRadius: Double
    /// 配方本体，供诊断与验收核对。
    public let recipe: StyleRecipe

    /// 管线顺序：白平衡 → 曝光调整 → 钳制到 [0,1] → 色调曲线（含肩部滚降）。
    public func mappedLuma(fromLinear luma: Double) -> Double {
        let exposed = min(max(luma * exposureGain, 0), 1)
        return curve.value(at: exposed)
    }

    /// 曲线白点对应的 8 位级数（TR-3.5.24 验收口径）。
    public var highlightCeilingLevel: Double {
        recipe.publishedLevel(curveOutput: curve.value(at: 1))
    }

    /// 曲线黑点对应的 8 位级数（TR-3.5.25 验收口径）。
    public var blackFloorLevel: Double {
        recipe.publishedLevel(curveOutput: curve.value(at: 0))
    }
}

/// 增强服务入口（3.5.5）。
public struct EnhancementService: Sendable {

    public init() {}

    public func makePlan(_ request: EnhancementRequest) -> EnhancementPlan {
        let preset = request.forcedPreset
            ?? TonePresetSelector.select(
                meanLuma: request.meanLuma,
                highlightRatio: request.highlightRatio
            )
        let recipe = StyleRecipe.standard
        let curve = preset.curve

        // 基准自动补曝：平均亮度低于目标中灰时按差距回调一档，高光占比高则打折。
        // 用户 EV 在这个基准之上叠加微调；亮场景 sceneEV 为 0，增益仍只由 userEV 决定。
        let sceneEV = Self.automaticExposureEV(
            meanLuma: request.meanLuma,
            highlightRatio: request.highlightRatio
        )
        let totalEV = request.userEV + sceneEV
        let exposureGain = pow(2.0, totalEV)

        let midGray = AppConfiguration.Enhancement.referenceMidGray
        let mappedMid = curve.value(at: min(max(midGray, 0), 1))
        let effectiveGainEV = totalEV + log2(max(mappedMid, 1e-4) / midGray)

        return EnhancementPlan(
            preset: preset,
            curve: curve,
            exposureGain: exposureGain,
            noiseReductionStrength: NoiseStrengthCalculator.strength(
                iso: request.iso,
                effectiveFrameCount: request.effectiveFrameCount
            ),
            effectiveGainEV: effectiveGainEV,
            whiteBalanceGains: WhiteBalanceRetention.conservative
                .gains(forMeanColor: request.meanColor),
            vibrance: recipe.vibrance,
            sharpenAmount: recipe.sharpenAmount,
            sharpenRadius: recipe.sharpenRadius,
            recipe: recipe
        )
    }

    /// 暗光自动补曝 EV（TR-3.5.20 补）。
    ///
    /// - 平均亮度达到目标中灰：返回 0，不额外提亮。
    /// - 越暗补得越多，但封顶 `autoExposureMaxEV`，避免暗噪被一同抬高。
    /// - 高光占比超阈值（逆光/高亮）：补曝按 `autoExposureHighlightScale` 打折，交给肩部滚降。
    static func automaticExposureEV(meanLuma: Double, highlightRatio: Double) -> Double {
        let target = AppConfiguration.Enhancement.autoExposureTargetLuma
        guard meanLuma < target else { return 0 }
        let luma = max(meanLuma, 1e-4)
        let deficit = log2(target / luma)
        var ev = min(max(deficit, 0), AppConfiguration.Enhancement.autoExposureMaxEV)
        if highlightRatio >= AppConfiguration.Enhancement.autoExposureHighlightThreshold {
            ev *= AppConfiguration.Enhancement.autoExposureHighlightScale
        }
        return ev
    }
}
