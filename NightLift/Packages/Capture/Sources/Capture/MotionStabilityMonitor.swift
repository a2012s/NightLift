import Core
import CoreMotion
import Foundation

/// 陀螺仪稳定性监测（TR-3.3.14）。
///
/// 以 20 Hz 采样角速度，交给 Core 的 `StabilityTracker` 判定：
/// 模长连续 1.0 s 低于 0.02 rad/s 视为稳定。判定发生在取景阶段（TR-3.3.15）。
public final class MotionStabilityMonitor: @unchecked Sendable {

    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.nightlift.capture.motion"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private let lock = NSLock()

    private var tracker = StabilityTracker()
    private var _isStable = false
    private var callback: (@Sendable (Bool) -> Void)?

    public init() {}

    /// 稳定性变化回调（主线程）。
    public var onStabilityChange: (@Sendable (Bool) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return callback
        }
        set {
            lock.lock()
            callback = newValue
            lock.unlock()
        }
    }

    public var isStable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isStable
    }

    /// 开始陀螺仪采样。无陀螺仪的设备直接跳过。
    public func start() {
        guard motionManager.isGyroAvailable else {
            Logger.shared.warning("设备无陀螺仪，跳过稳定性判定", category: "capture.motion")
            return
        }
        guard !motionManager.isGyroActive else { return }

        lock.lock()
        tracker.reset()
        _isStable = false
        lock.unlock()

        motionManager.gyroUpdateInterval = 0.05
        motionManager.startGyroUpdates(to: motionQueue) { [weak self] data, _ in
            guard let self, let data else { return }
            self.handle(
                AngularVelocity(
                    x: data.rotationRate.x,
                    y: data.rotationRate.y,
                    z: data.rotationRate.z
                ),
                at: data.timestamp
            )
        }
    }

    /// 停止采样并复位判定结果。
    public func stop() {
        if motionManager.isGyroActive {
            motionManager.stopGyroUpdates()
        }

        lock.lock()
        tracker.reset()
        let wasStable = _isStable
        _isStable = false
        let callback = callback
        lock.unlock()

        if wasStable, let callback {
            DispatchQueue.main.async {
                callback(false)
            }
        }
    }

    private func handle(_ velocity: AngularVelocity, at timestamp: Double) {
        lock.lock()
        let previous = _isStable
        let stable = tracker.update(angularVelocity: velocity, at: timestamp)
        _isStable = stable
        let callback = callback
        lock.unlock()

        guard stable != previous, let callback else { return }
        DispatchQueue.main.async {
            callback(stable)
        }
    }
}
