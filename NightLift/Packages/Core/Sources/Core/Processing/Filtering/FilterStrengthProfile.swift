import Foundation

/// 滤镜强度衰减（TR-3.5.32）。
///
/// 高 ISO / 少帧时磨皮会把彩噪糊成色块、Clarity 会把噪点当厚度放大，
/// 因此强度必须随信噪比单调下降，并保留一个下限（不完全关闭，避免同一场景
/// 相邻两帧在「有磨皮 / 无磨皮」之间跳变）。
public struct FilterStrengthProfile: Sendable, Equatable {
    public let portraitScale: Double
    public let landscapeScale: Double
    public let dehazeScale: Double

    public init(portraitScale: Double, landscapeScale: Double, dehazeScale: Double) {
        self.portraitScale = portraitScale
        self.landscapeScale = landscapeScale
        self.dehazeScale = dehazeScale
    }

    public static let full = FilterStrengthProfile(
        portraitScale: 1,
        landscapeScale: 1,
        dehazeScale: 1
    )

    /// 按 ISO 与有效帧数解析强度。
    public static func resolve(
        iso: Double,
        effectiveFrameCount: Int,
        meanLuma: Double = 1
    ) -> FilterStrengthProfile {
        let config = AppConfiguration.Filter.self

        let full = config.portraitISOFullEffect
        let zero = config.portraitISOZeroEffect
        let span = max(zero - full, 1)
        let isoDecay = min(max((zero - iso) / span, 0), 1)

        let frames = Double(max(effectiveFrameCount, 0))
        let frameDecay = min(max(frames / config.portraitFrameCountFullEffect, 0), 1)

        let portraitFloor = config.portraitScaleFloor
        let portraitScale = min(max(isoDecay * frameDecay, portraitFloor), 1)

        let landscapeFloor = config.landscapeScaleFloor
        let landscapeScale = min(max(landscapeFloor + (1 - landscapeFloor) * isoDecay, landscapeFloor), 1)

        // 去雾只在白天低 ISO 场景允许：夜景远景本身低信噪比，去雾会同步放大彩噪。
        let dehazeEnabled = iso <= config.dehazeMaxISO
            && meanLuma >= AppConfiguration.Enhancement.meanLumaThreshold
        let dehazeScale = dehazeEnabled ? 1.0 : 0.0

        return FilterStrengthProfile(
            portraitScale: portraitScale,
            landscapeScale: landscapeScale,
            dehazeScale: dehazeScale
        )
    }
}
