import CoreVideo
import Foundation

/// 一帧采集结果。
///
/// 字段口径见 PRD TR-3.2.12：上层只消费 `Frame` 与 `FrameSource`，不感知采集通道
/// （纯视频 / 混合 / photo 串行）差异，见 TR-3.2.15。
///
/// 像素格式由 `Capture` 包按采集通道决定；`pixelBuffer` 的生命周期由帧源负责，
/// 消费端处理完成后不持有缓冲（TR-3.2.2 同步回收）。
public struct Frame: @unchecked Sendable {
    /// 采集缓冲。由帧源保证在本次交付期间有效。
    public let pixelBuffer: CVPixelBuffer
    /// 采集时间戳（秒，基于采集会话时钟）。
    public let timestamp: Double
    /// 该帧实际快门时长（秒）。
    public let exposureDuration: Double
    /// 该帧实际 ISO。
    public let iso: Float
    /// 会话内帧序号，从 0 开始。
    public let sequenceIndex: Int

    public init(
        pixelBuffer: CVPixelBuffer,
        timestamp: Double,
        exposureDuration: Double,
        iso: Float,
        sequenceIndex: Int
    ) {
        self.pixelBuffer = pixelBuffer
        self.timestamp = timestamp
        self.exposureDuration = exposureDuration
        self.iso = iso
        self.sequenceIndex = sequenceIndex
    }
}

/// 帧源抽象（PRD TR-3.2.12，v1.4 新增）。
///
/// - 背压：`frames` 使用 `.bufferingNewest(1)` 策略，缓存 1 帧吸收处理抖动，消费端仍忙时
///   新帧不进入流，由实现计入 `skipped`，不无限缓存、不阻塞采集回调（TR-3.2.13）。
/// - 取消：上层取消时必须调用 `stop()`；`stop()` 返回后不得再产出新帧（TR-3.2.14）。
/// - 流结束是终态，重新采集必须创建新实例或由 `start()` 生成新流。
///
/// D-1 结论只影响具体实现，不改变本协议与 `Frame` 字段（TR-3.2.15）。
public protocol FrameSource: AnyObject, Sendable {
    var frames: AsyncStream<Frame> { get }
    /// 采集统计（合并 / 拒绝 / 跳过），供拍摄结束汇总（TR-3.8.6）。
    var stats: FrameStreamStats { get }
    func start() async throws
    func stop() async
}
