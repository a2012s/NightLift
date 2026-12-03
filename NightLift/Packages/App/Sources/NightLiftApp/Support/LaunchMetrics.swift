import Foundation

/// 进程启动时间基准（NFR-5.1.1 冷启动到可拍）。
///
/// 在 `NightLiftApp.init` 尽早登记，供 ViewModel 计算首帧可拍耗时。
enum LaunchMetrics {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var startUptime: TimeInterval?

    static func markProcessStart() {
        lock.lock()
        if startUptime == nil {
            startUptime = ProcessInfo.processInfo.systemUptime
        }
        lock.unlock()
    }

    /// 距进程启动的秒数；未登记时返回 nil。
    static var secondsSinceProcessStart: TimeInterval? {
        lock.lock()
        let start = startUptime
        lock.unlock()
        guard let start else { return nil }
        return ProcessInfo.processInfo.systemUptime - start
    }
}
