import Foundation

/// 用户可选的滤镜取向（TR-3.5.29）。
///
/// 与 `TonePreset` 的区别：`TonePreset` 决定曲线形状（影调），`FilterKind` 决定
/// 局部美化是否启用（人像磨皮 / 风景通透）。两者正交，可同时指定。
public enum FilterKind: String, Sendable, CaseIterable, Identifiable, Codable {
    /// 按场景统计自动分流：有人脸或肤色占比足够 → 人像；否则中高亮度场景 → 风景。
    case auto
    /// 全部关闭，只走原有影调链路。
    case neutral
    /// 强制人像路径（无脸时退化为纯肤色掩码路径）。
    case portrait
    /// 强制风景路径。
    case landscape

    public var id: String { rawValue }

    /// 本地化键，由 UI 层解析。
    public var localizedNameKey: String { "filter.\(rawValue)" }

    /// 该取向是否允许人像阶段生效。
    public var allowsPortrait: Bool {
        switch self {
        case .auto, .portrait:
            return true
        case .neutral, .landscape:
            return false
        }
    }

    /// 该取向是否允许风景阶段生效。
    public var allowsLandscape: Bool {
        switch self {
        case .auto, .landscape:
            return true
        case .neutral, .portrait:
            return false
        }
    }
}
