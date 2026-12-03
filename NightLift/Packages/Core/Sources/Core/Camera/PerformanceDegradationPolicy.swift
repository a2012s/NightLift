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
    /// 是否强制按 12MP 档位采集（热治理：严重过热时降低传感器输出负荷）。
    public let forcesTwelveMP: Bool
    /// 是否关闭后期降噪（热治理：严重过热时省掉一层 GPU/CPU 处理）。
    public let disablesNoiseReduction: Bool
    /// 需要明示的降级原因，nil 表示正常。
    public let reason: DegradationReason?

    public static let normal = CaptureLoadPolicy(
        previewFPS: nil,
        frameCapScale: 1.0,
        allowsNewCapture: true,
        disablesHighResolutionTier: false,
        forcesTwelveMP: false,
        disablesNoiseReduction: false,
        reason: nil
    )

    public init(
        previewFPS: Double?,
        frameCapScale: Double,
        allowsNewCapture: Bool,
        disablesHighResolutionTier: Bool,
        forcesTwelveMP: Bool = false,
        disablesNoiseReduction: Bool = false,
        reason: DegradationReason?
    ) {
        self.previewFPS = previewFPS
        self.frameCapScale = frameCapScale
        self.allowsNewCapture = allowsNewCapture
        self.disablesHighResolutionTier = disablesHighResolutionTier
        self.forcesTwelveMP = forcesTwelveMP
        self.disablesNoiseReduction = disablesNoiseReduction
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
        var forcesTwelveMP = false
        var disablesNoiseReduction = false
        var reason: DegradationReason?

        switch thermal {
        case .nominal:
            break
        case .fair:
            // 温和降载：整机已开始偏热就先削掉一点取景帧率与帧数预算。
            // 旧行为在 fair 档只有提示、零动作，等于把降载全推迟到 serious。
            fps = 24
            scale = 0.85
            reason = .thermalFair
        case .serious:
            fps = 15
            scale = 0.5
            disablesHighRes = true
            forcesTwelveMP = true
            disablesNoiseReduction = true
            reason = .thermalSerious
        case .critical:
            fps = 15
            scale = 0.5
            allowsCapture = false
            disablesHighRes = true
            forcesTwelveMP = true
            disablesNoiseReduction = true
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
            forcesTwelveMP: forcesTwelveMP,
            disablesNoiseReduction: disablesNoiseReduction,
            reason: reason
        )
    }
}

/// 连续拍摄冷却跟踪（热治理）。
///
/// 连续完成 `threshold` 次拍摄后进入 `cooldownSeconds` 冷却期，期间应禁用快门，
/// 避免连续满载采集持续加热导致系统相机被停用。时间参数显式传入，便于测试。
public struct CaptureCooldownTracker: Sendable, Equatable {

    public let threshold: Int
    public let cooldownSeconds: Double

    private var consecutiveCount = 0
    private var cooldownStart: Date?

    public init(
        threshold: Int = AppConfiguration.Thermal.consecutiveCaptureThreshold,
        cooldownSeconds: Double = AppConfiguration.Thermal.cooldownSeconds
    ) {
        self.threshold = max(1, threshold)
        self.cooldownSeconds = max(0, cooldownSeconds)
    }

    /// 当前连续完成的拍摄次数。
    public var completedCaptures: Int { consecutiveCount }

    /// 是否处于冷却期。
    public func isCoolingDown(at date: Date = Date()) -> Bool {
        guard let cooldownStart else { return false }
        return date.timeIntervalSince(cooldownStart) < cooldownSeconds
    }

    /// 冷却剩余秒数；不在冷却期时为 0。
    public func remainingCooldownSeconds(at date: Date = Date()) -> Double {
        guard let cooldownStart else { return 0 }
        return max(0, cooldownSeconds - date.timeIntervalSince(cooldownStart))
    }

    /// 记录一次完成的拍摄；达到阈值时进入冷却并清零计数。返回是否触发冷却。
    @discardableResult
    public mutating func recordCompletedCapture(at date: Date = Date()) -> Bool {
        consecutiveCount += 1
        guard consecutiveCount >= threshold else { return false }
        consecutiveCount = 0
        cooldownStart = date
        return true
    }

    /// 冷启动或用户主动重置时清空状态。
    public mutating func reset() {
        consecutiveCount = 0
        cooldownStart = nil
    }
}
