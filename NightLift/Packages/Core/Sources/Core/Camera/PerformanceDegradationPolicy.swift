import Foundation

/// 热状态（与 `ProcessInfo.ThermalState` 一一对应，避免 Core 依赖 UIKit）。
public enum ThermalLevel: String, Sendable, Equatable, CaseIterable {
    case nominal
    case fair
    case serious
    case critical
}

/// 降级原因，供 UI 选择文案。
public enum DegradationReason: String, Sendable, Equatable {
    case thermalFair
    case thermalSerious
    case thermalCritical
    case lowPowerMode
    case consecutiveShot
}

/// 采集负载约束（4.7 / 5.2.4）。
public struct CaptureLoadPolicy: Sendable, Equatable {
    /// 预览目标帧率；nil 表示不限制。
    public let previewFPS: Double?
    /// 帧数上限缩放（1.0 表示不降）。
    public let frameCapScale: Double
    /// 是否允许开始新拍摄。
    public let allowsNewCapture: Bool
    /// 是否禁用高像素档位（48MP）。
    public let disablesHighResolutionTier: Bool
    /// 需要明示的降级原因，nil 表示正常。
    public let reason: DegradationReason?

    public static let normal = CaptureLoadPolicy(
        previewFPS: nil,
        frameCapScale: 1.0,
        allowsNewCapture: true,
        disablesHighResolutionTier: false,
        reason: nil
    )

    public init(
        previewFPS: Double?,
        frameCapScale: Double,
        allowsNewCapture: Bool,
        disablesHighResolutionTier: Bool,
        reason: DegradationReason?
    ) {
        self.previewFPS = previewFPS
        self.frameCapScale = frameCapScale
        self.allowsNewCapture = allowsNewCapture
        self.disablesHighResolutionTier = disablesHighResolutionTier
        self.reason = reason
    }
}

/// 热状态与低电量降级策略（TR-4.7.1 ~ TR-4.7.6 / NFR-5.2.10）。
public enum PerformanceDegradationPolicy {

    /// - Parameters:
    ///   - thermal: 当前系统热状态。
    ///   - lowPower: 是否开启低电量模式。
    ///   - secondsSinceLastCapture: 距上次拍摄的秒数；<2 s 触发帧数再降 25%。
    public static func policy(
        thermal: ThermalLevel,
        lowPower: Bool,
        secondsSinceLastCapture: Double? = nil
    ) -> CaptureLoadPolicy {
        var fps: Double?
        var scale = 1.0
        var allowsCapture = true
        var disablesHighRes = false
        var reason: DegradationReason?

        switch thermal {
        case .nominal:
            break
        case .fair:
            reason = .thermalFair
        case .serious:
            fps = 15
            scale = 0.5
            disablesHighRes = true
            reason = .thermalSerious
        case .critical:
            fps = 15
            scale = 0.5
            allowsCapture = false
            disablesHighRes = true
            reason = .thermalCritical
        }

        if lowPower {
            // 与 serious 取更严格者。
            fps = min(fps ?? 20, 20)
            scale = min(scale, 0.5)
            disablesHighRes = true
            if reason != .thermalCritical, reason != .thermalSerious {
                reason = .lowPowerMode
            }
        }

        if allowsCapture,
           let interval = secondsSinceLastCapture,
           interval < 2.0 {
            scale *= 0.75
            if reason == nil {
                reason = .consecutiveShot
            }
        }

        return CaptureLoadPolicy(
            previewFPS: fps,
            frameCapScale: scale,
            allowsNewCapture: allowsCapture,
            disablesHighResolutionTier: disablesHighRes,
            reason: reason
        )
    }
}
