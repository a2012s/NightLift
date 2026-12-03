import Foundation

/// 外部供电（充电）与电池电量的跨层只读快照。
///
/// 由 App 层在主线程监听 `UIDevice` 后写入，Capture 层只读。
/// 边充电边跑 24MP 连拍是整机升温最快的组合（充电本身即发热源，叠加 ISP 满载），
/// 因此 Capture 层需要在不依赖 `thermalState` 滞后的情况下提前降载。
public final class ExternalPowerState: @unchecked Sendable {
    public static let shared = ExternalPowerState()

    private let lock = NSLock()
    private var connected = false
    private var level: Float = -1

    private init() {}

    /// 是否正在外部供电（充电中或已充满）。
    public var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connected
    }

    /// 电量比例 0…1；未知时为 -1。
    public var batteryLevel: Float {
        lock.lock()
        defer { lock.unlock() }
        return level
    }

    /// 是否应视为「高发热组合」：正在充电且电量已偏高（此时充电功率大、温度高）。
    public var isHighThermalLoadCondition: Bool {
        lock.lock()
        defer { lock.unlock() }
        return connected && level >= 0.8
    }

    /// App 层更新快照。
    public func update(connected: Bool, level: Float) {
        lock.lock()
        defer { lock.unlock() }
        self.connected = connected
        self.level = level
    }
}
