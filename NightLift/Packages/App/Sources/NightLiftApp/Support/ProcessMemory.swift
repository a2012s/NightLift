import Darwin
import Foundation

/// 进程可用内存（用于 4.5.2 降级决策）。
enum ProcessMemory {
    static func availableBytes() -> Int64 {
        Int64(os_proc_available_memory())
    }
}
