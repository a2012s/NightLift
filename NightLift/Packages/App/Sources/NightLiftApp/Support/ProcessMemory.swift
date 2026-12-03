import Core
import Darwin
import Foundation

/// 进程内存（用于 4.5.2 降级决策与 P1-3 实测峰值）。
enum ProcessMemory {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pendingDegradation: CompositionMode?

    static func availableBytes() -> Int64 {
        Int64(os_proc_available_memory())
    }

    /// 实测越线时记录降级提示；下一次拍摄优先采用更低档模式。
    /// 当前拍摄的累加器格式无法中途替换，因此只能对下一次生效。
    static func recordExcess(for tier: AppConfiguration.ResolutionTier) {
        lock.lock()
        pendingDegradation = tier == .twelveMP ? .reducedPrecision : .fallback12MP
        lock.unlock()
    }

    static func consumeDegradationHint() -> CompositionMode? {
        lock.lock()
        defer { lock.unlock() }
        let hint = pendingDegradation
        pendingDegradation = nil
        return hint
    }

    /// 当前 `phys_footprint`（task_vm_info，与 Instruments 口径一致）。
    static func physFootprintBytes() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int64(info.phys_footprint)
    }
}
