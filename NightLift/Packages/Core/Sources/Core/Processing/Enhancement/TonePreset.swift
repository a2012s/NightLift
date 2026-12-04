import Foundation

/// 预设色调曲线（TR-3.5.21）。
public enum TonePreset: String, Sendable, CaseIterable, Identifiable {
    case indoorPortrait
    case streetNight
    case backlitSilhouette

    public var id: String { rawValue }

    /// 本地化键，由 UI 层解析。
    public var localizedNameKey: String { "preset.\(rawValue)" }

    /// 预设曲线的中段锚点；端点（黑位地板 / 高光白点）由 `StyleRecipe` 统一控制。
    public var anchors: StyleRecipe.Anchors {
        switch self {
        case .indoorPortrait:
            // 肤色优先、中段平顺、肩部起跳较早。
            return .init(lowMid: 0.255, mid: 0.520, highMid: 0.780)
        case .streetNight:
            // 夜景灯芯多：中频再厚一分，肩部略晚起跳但滚降更长。
            return .init(lowMid: 0.245, mid: 0.535, highMid: 0.805)
        case .backlitSilhouette:
            // 逆光：只让肩部更早滚降，暗部与中调不再厚抬——旧锚点 0.300/0.585/0.820 在
            // 局部亮背景误判逆光时会把整片抬成高调泛白。中调回到室内/夜景同量级，highMid 略低。
            return .init(lowMid: 0.265, mid: 0.530, highMid: 0.775)
        }
    }

    /// 预设曲线。
    ///
    /// 三套预设共享 `StyleRecipe.standard` 的五条配方（黑位抬升、高光肩部滚降、
    /// 白点限幅等），只在 `anchors` 上体现场景差异（TR-3.5.21 / TR-3.5.24 / TR-3.5.25）。
    public var curve: ToneCurve {
        StyleRecipe.standard.curve(anchors: anchors)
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
