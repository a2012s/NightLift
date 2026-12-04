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
    /// 合成帧线性光影调统计；`nil` 表示未统计（此时不做归一化与黑电平锚定）。
    public let toneStatistics: ToneStatistics?

    public init(
        meanLuma: Double,
        highlightRatio: Double,
        userEV: Double,
        iso: Double,
        effectiveFrameCount: Int,
        meanColor: SIMD3<Double> = .zero,
        forcedPreset: TonePreset? = nil,
        toneStatistics: ToneStatistics? = nil
    ) {
        self.meanLuma = meanLuma
        self.highlightRatio = highlightRatio
        self.userEV = userEV
        self.iso = iso
        self.effectiveFrameCount = effectiveFrameCount
        self.meanColor = meanColor
        self.forcedPreset = forcedPreset
        self.toneStatistics = toneStatistics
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
    /// 曲线输入前的黑电平锚点（线性光）。把合成帧的真实黑位抬到的位置挖掉，消灰雾。
    public let blackLevel: Double
    /// 锚点以下斜坡的顶点（曲线输入域，线性光）。
    ///
    /// 锚点不是把下方压成 0，而是压到 `[0, blackAnchorRamp]` 这条斜坡上：
    /// 黑位地板仍由曲线给，但暗部保留级差，避免 p2 = p10 的平台化。
    public let blackAnchorRamp: Double
    /// 合成后亮度归一化增益（线性光）。收敛 1 s / 2 s / 3 s 的跨档亮度差异。
    public let lumaNormalizationGain: Double

    /// 是否暗光场景（输出 ceiling 走低余量 + soft knee 分支）。
    public var isDarkScene: Bool { preset == .streetNight }

    /// 管线顺序：黑电平锚定 → 白平衡 → 曝光调整（含归一化）→ 钳制到 [0,1] → 色调曲线。
    public func mappedLuma(fromLinear luma: Double) -> Double {
        let exposed = min(max(anchoredLuma(luma) * exposureGain, 0), 1)
        return curve.value(at: exposed)
    }

    /// 黑电平锚定后的线性亮度（锚点以下保留斜坡，白点保持 1）。
    ///
    /// 分段：锚点以下按 `ramp / anchor` 压到斜坡（不压成 0），锚点以上按
    /// `(1 - ramp) / (1 - anchor)` 拉到白点；两段在 anchor 处连续，白点仍是 1。
    public func anchoredLuma(_ luma: Double) -> Double {
        let anchor = min(max(blackLevel, 0), 0.9)
        let ramp = min(max(blackAnchorRamp, 0), 0.5)
        let value = max(luma, 0)
        guard anchor > 0 else { return min(value, 1) }
        if value < anchor {
            return value * (ramp / anchor)
        }
        let above = (1 - ramp) / max(1 - anchor, 1e-6)
        return min(ramp + (value - anchor) * above, 1)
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
        // 合成后亮度归一化 + 黑电平锚定（暗光整改 P0）：时长被当亮度增益用的根源在这里。
        // 统计来自合成后的线性帧，因此得到的是「这张片子实际的中位亮度」，
        // 而不是首帧的显示域均值——短时长首帧偏暗，用首帧统计只会越补越偏。
        let stats = request.toneStatistics
        let blackLevel = stats.map(LumaNormalizer.blackAnchor) ?? 0
        // 锚点以下保留斜坡：先反解曲线，得到「黑位地板 + lumaBlackRampLevels 级」的输入位置。
        let blackAnchorRamp = blackLevel > 0
            ? LumaNormalizer.blackRampTop(curve: curve, recipe: recipe)
            : 0
        // 归一化增益必须带高光约束（P0-1 二次调参）：先预测 p95 撞顶率，超预算就压 gain。
        let normalizationGain = stats.map {
            LumaNormalizer.guardedGain(
                statistics: $0,
                anchor: blackLevel,
                ramp: blackAnchorRamp
            )
        } ?? 1

        let anchor = min(max(blackLevel, 0), 0.9)
        let ramp = min(max(blackAnchorRamp, 0), 0.5)
        let anchoredMid: Double
        if anchor > 0 {
            anchoredMid = midGray < anchor
                ? midGray * (ramp / anchor)
                : ramp + (midGray - anchor) * (1 - ramp) / max(1 - anchor, 1e-6)
        } else {
            anchoredMid = midGray
        }
        let mappedMid = curve.value(at: min(max(anchoredMid, 0), 1))
        let effectiveGainEV = totalEV + log2(normalizationGain)
            + log2(max(mappedMid, 1e-4) / midGray)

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
            recipe: recipe,
            blackLevel: blackLevel,
            blackAnchorRamp: blackAnchorRamp,
            lumaNormalizationGain: normalizationGain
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
