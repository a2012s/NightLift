import Foundation

/// 增强请求。场景统计与拍摄参数来自合成阶段。
public struct EnhancementRequest: Sendable, Equatable {
    public let meanLuma: Double
    public let highlightRatio: Double
    public let userEV: Double
    public let iso: Double
    public let effectiveFrameCount: Int
    /// 设置页强制指定时非 nil（TR-3.5.22）。
    public let forcedPreset: TonePreset?

    public init(
        meanLuma: Double,
        highlightRatio: Double,
        userEV: Double,
        iso: Double,
        effectiveFrameCount: Int,
        forcedPreset: TonePreset? = nil
    ) {
        self.meanLuma = meanLuma
        self.highlightRatio = highlightRatio
        self.userEV = userEV
        self.iso = iso
        self.effectiveFrameCount = effectiveFrameCount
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

    /// 管线顺序：曝光调整 → 阴影/高光（曲线内含）→ 色调曲线。
    public func mappedLuma(fromLinear luma: Double) -> Double {
        let exposed = min(max(luma * exposureGain, 0), 1)
        return curve.value(at: exposed)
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
        let curve = preset.curve
        let exposureGain = pow(2.0, request.userEV)

        let midGray = AppConfiguration.Enhancement.referenceMidGray
        let mappedMid = curve.value(at: min(max(midGray, 0), 1))
        let effectiveGainEV = request.userEV + log2(max(mappedMid, 1e-4) / midGray)

        return EnhancementPlan(
            preset: preset,
            curve: curve,
            exposureGain: exposureGain,
            noiseReductionStrength: NoiseStrengthCalculator.strength(
                iso: request.iso,
                effectiveFrameCount: request.effectiveFrameCount
            ),
            effectiveGainEV: effectiveGainEV
        )
    }
}
