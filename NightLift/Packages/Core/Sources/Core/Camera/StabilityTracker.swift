import Foundation

/// 陀螺仪角速度（rad/s）。
public struct AngularVelocity: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    public var magnitude: Double {
        (x * x + y * y + z * z).squareRoot()
    }
}

/// 稳定性判定（PRD TR-3.3.14）：角速度模长连续 1.0 秒低于阈值即判定稳定。
///
/// 本类型只做判定逻辑，不直接依赖 `CMMotionManager`；传感器采样由调用方接入，
/// 便于单元测试。
public struct StabilityTracker: Sendable {
    private let threshold: Double
    private let holdDuration: Double
    private var stableSince: Double?

    public private(set) var isStable = false

    public init(
        threshold: Double = AppConfiguration.Stability.angularVelocityThreshold,
        holdDuration: Double = AppConfiguration.Stability.holdDurationSeconds
    ) {
        self.threshold = threshold
        self.holdDuration = holdDuration
    }

    /// 输入一次采样，返回当前是否稳定。
    @discardableResult
    public mutating func update(angularVelocity: AngularVelocity, at timestamp: Double) -> Bool {
        if angularVelocity.magnitude < threshold {
            if let stableSince {
                if timestamp - stableSince >= holdDuration {
                    isStable = true
                }
            } else {
                stableSince = timestamp
            }
        } else {
            stableSince = nil
            isStable = false
        }
        return isStable
    }

    public mutating func reset() {
        stableSince = nil
        isStable = false
    }
}
