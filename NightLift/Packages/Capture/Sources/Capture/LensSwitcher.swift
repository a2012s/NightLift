import Foundation

/// 镜头档位（FR-2.1.x）。
///
/// - `.ultraWide` 对应物理超广角设备；
/// - `.wide` 为主摄；
/// - `.telephoto` 是主摄 2× 数字裁切，不切换物理镜头（FR-2.1.2）；
/// - `.front` 仅 1×，不提供 0.5× / 2×（FR-2.1.3）。
public enum CameraLens: String, Sendable, CaseIterable, Identifiable {
    case ultraWide
    case wide
    case telephoto
    case front

    public var id: String { rawValue }

    /// 数字变焦倍数；长焦档为主摄 2× 裁切。
    public var zoomFactor: Float? {
        switch self {
        case .telephoto: return 2.0
        case .ultraWide, .wide, .front: return nil
        }
    }

    public var isFront: Bool { self == .front }

    /// 后置可用的镜头档位，前置时隐藏（FR-2.1.3）。
    public static let rearLenses: [CameraLens] = [.ultraWide, .wide, .telephoto]
}
