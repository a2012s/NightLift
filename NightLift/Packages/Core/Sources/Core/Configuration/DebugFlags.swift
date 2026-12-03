import Foundation

/// 调试开关。仅影响开发期行为，Release 构建下全部为 false。
///
/// 纪律：任何调试能力不得改变成片算法结果，只能旁路或附加观测。
public enum DebugFlags {

    /// 统一日志开关。
    public static let verboseLogging = isDebugBuild

    /// 采集层打印逐帧接纳/丢弃原因。
    public static let logFrameAcceptance = isDebugBuild

    /// 记录分阶段耗时（准备/对齐/合并/增强/输出），用于 M0 基线采集。
    public static let enableStageTiming = isDebugBuild

    /// 记录内存快照（每阶段结束时）。
    public static let enableMemorySnapshot = isDebugBuild

    /// 强制指定采集通道，用于验证 D-1（12MP 能否走纯视频通道）。
    /// nil 表示按 TR-3.2.1 的档位分派逻辑自动选择。
    public static let forcedCaptureChannel: CaptureChannelOverride? = nil

    /// 跳过权限流程直接进拍摄页，仅在模拟器布局调试时开启。
    public static let bypassPermissionGate = false

    public static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}

/// 采集通道强制覆盖项（对应 D-1 的选项验证）。
public enum CaptureChannelOverride: String, Sendable {
    /// 纯视频流通道（AVCaptureVideoDataOutput）。
    case videoData
    /// photo output 连拍通道。
    case photoOutput
}
