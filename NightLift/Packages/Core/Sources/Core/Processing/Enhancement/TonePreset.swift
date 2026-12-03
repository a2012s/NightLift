import Foundation

/// 预设色调曲线（TR-3.5.21）。
public enum TonePreset: String, Sendable, CaseIterable, Identifiable {
    case indoorPortrait
    case streetNight
    case backlitSilhouette

    public var id: String { rawValue }

    /// 本地化键，由 UI 层解析。
    public var localizedNameKey: String { "preset.\(rawValue)" }

    public var curve: ToneCurve {
        switch self {
        case .indoorPortrait:
            // 色温偏暖、肤色优先、高光柔和。
            return ToneCurve(points: [
                .init(x: 0.00, y: 0.015),
                .init(x: 0.25, y: 0.285),
                .init(x: 0.50, y: 0.560),
                .init(x: 0.75, y: 0.815),
                .init(x: 1.00, y: 0.975)
            ])
        case .streetNight:
            // 保留灯光饱和、压制点光源、暗部适度提升。
            return ToneCurve(points: [
                .init(x: 0.00, y: 0.025),
                .init(x: 0.20, y: 0.235),
                .init(x: 0.50, y: 0.560),
                .init(x: 0.80, y: 0.900),
                .init(x: 1.00, y: 0.985)
            ])
        case .backlitSilhouette:
            // 强高光压制、暗部大幅提升。
            return ToneCurve(points: [
                .init(x: 0.00, y: 0.035),
                .init(x: 0.20, y: 0.315),
                .init(x: 0.50, y: 0.650),
                .init(x: 0.80, y: 0.900),
                .init(x: 1.00, y: 0.955)
            ])
        }
    }
}

/// 预设自动选择（TR-3.5.22）。
public enum TonePresetSelector {

    public static func select(meanLuma: Double, highlightRatio: Double) -> TonePreset {
        if highlightRatio >= AppConfiguration.Enhancement.highlightRatioThreshold {
            return .backlitSilhouette
        }
        if meanLuma < AppConfiguration.Enhancement.meanLumaThreshold {
            return .streetNight
        }
        return .indoorPortrait
    }
}
