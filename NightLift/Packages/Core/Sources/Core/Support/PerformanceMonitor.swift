import Foundation

/// 处理阶段（TR-3.8.5；v1.4 拆出转换与分析，保证阶段耗时闭合）。
public enum PerformanceStage: String, CaseIterable, Sendable {
    case prepare
    case convert
    case analyze
    case align
    case merge
    case enhance
    case encode

    public var displayName: String {
        switch self {
        case .prepare: return "准备"
        case .convert: return "转换"
        case .analyze: return "分析"
        case .align: return "对齐"
        case .merge: return "合并"
        case .enhance: return "增强"
        case .encode: return "编码"
        }
    }
}

/// 阶段退出原因（TR-3.8.5）。
public enum StageExit: String, Sendable, Equatable {
    case completed
    case timedOut
    case failed
}

/// 帧统计：已合并 / 已拒绝 / 已跳过（TR-3.8.5）。
/// 帧拒绝原因（NFR-5.3.2 / TR-3.8.6）。
public enum FrameRejectionReason: String, CaseIterable, Sendable, Equatable {
    /// 锐度低于已见帧中位数 50%（TR-3.5.5）。
    case sharpness
    /// 单应/平移配准失败（TR-3.5.8）。
    case alignment
    /// 逐块失配权重全为零，该帧无有效贡献。
    case zeroWeight
    /// 失配权重计算抛错。
    case mismatch
    /// 快门或 ISO 超出计划容差（TR-3.3.12 / TR-3.3.13）。
    case exposure
    /// 缺少曝光元数据且早于稳定截止。
    case metadata
    /// 采集回调错误或未拿到像素缓冲。
    case captureError
    /// 处理阶段超时，整次拍摄中止。
    case timeout
    /// 其他未分类失败。
    case other
}

public struct FrameStatistics: Equatable, Sendable {
    public var merged: Int
    public var rejected: Int
    public var skipped: Int
    /// 按原因拆分的拒绝计数（rawValue → 次数）。
    public var rejectionReasons: [String: Int]

    public init(
        merged: Int = 0,
        rejected: Int = 0,
        skipped: Int = 0,
        rejectionReasons: [String: Int] = [:]
    ) {
        self.merged = merged
        self.rejected = rejected
        self.skipped = skipped
        self.rejectionReasons = rejectionReasons
    }

    public var totalSeen: Int { merged + rejected + skipped }
}

/// 一次拍摄结束后的汇总（TR-3.8.5 / TR-3.8.6）。
public struct PerformanceSummary: Equatable, Sendable {
    public let stageTotals: [PerformanceStage: Double]
    public let stageExits: [PerformanceStage: StageExit]
    public let frameStatistics: FrameStatistics
    public let frameCount: Int
    public let memoryPeakBytes: Int?
    public let warmupSeconds: Double?
    public let coldStartSeconds: Double?
    public let shutterResponseSeconds: Double?
    public let plannedCaptureSeconds: Double?
    public let actualCaptureSeconds: Double?

    /// NFR-5.1.1：冷启动到可拍 ≤2.0 s。
    public var isColdStartWithinBudget: Bool? {
        coldStartSeconds.map { $0 <= AppConfiguration.Camera.coldStartToReadyBudgetSeconds }
    }

    /// NFR-5.1.3：快门响应 ≤200 ms。
    public var isShutterResponseWithinBudget: Bool? {
        shutterResponseSeconds.map { $0 <= AppConfiguration.Camera.shutterResponseBudgetSeconds }
    }

    public func averageSeconds(for stage: PerformanceStage) -> Double {
        guard frameCount > 0 else { return 0 }
        return (stageTotals[stage] ?? 0) / Double(frameCount)
    }

    /// 按帧累计的分阶段耗时，如「95ms/帧：准备 9、对齐 58、合并 28」（TR-3.8.6）。
    public var formattedStageDurations: String {
        let measured = PerformanceStage.allCases.filter { stageTotals[$0] != nil }
        guard !measured.isEmpty, frameCount > 0 else {
            return "0ms/帧"
        }
        let totalAverageMilliseconds = measured.reduce(0.0) { partial, stage in
            partial + averageSeconds(for: stage) * 1000
        }
        let detail = measured.map { stage in
            "\(stage.displayName) \(Int((averageSeconds(for: stage) * 1000).rounded()))"
        }
        return "\(Int(totalAverageMilliseconds.rounded()))ms/帧：" + detail.joined(separator: "、")
    }

    /// 一行可读汇总，供诊断日志输出。
    public var formattedSummary: String {
        var parts: [String] = []
        if let coldStartSeconds {
            parts.append(String(
                format: "冷启动 %.0fms %@",
                coldStartSeconds * 1000,
                isColdStartWithinBudget == true ? "达标" : "超预算"
            ))
        }
        if let shutterResponseSeconds {
            parts.append(String(
                format: "快门响应 %.0fms %@",
                shutterResponseSeconds * 1000,
                isShutterResponseWithinBudget == true ? "达标" : "超预算"
            ))
        }
        if let warmupSeconds {
            parts.append(String(format: "预热 %.0fms", warmupSeconds * 1000))
        }
        if let plannedCaptureSeconds, let actualCaptureSeconds {
            parts.append(String(format: "采集 计划 %.2fs / 实际 %.2fs", plannedCaptureSeconds, actualCaptureSeconds))
        }
        parts.append("帧 合并 \(frameStatistics.merged) / 拒绝 \(frameStatistics.rejected) / 跳过 \(frameStatistics.skipped)")
        parts.append(formattedStageDurations)
        if let memoryPeakBytes {
            parts.append("内存峰值 \(memoryPeakBytes / (1024 * 1024))MB")
        }
        return parts.joined(separator: "；")
    }
}

/// 拍摄性能埋点采集器（TR-3.8.5 / TR-3.8.6）。
///
/// 只做本地诊断，不上报；线程安全。
public final class PerformanceMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var stageTotals: [PerformanceStage: Double] = [:]
    private var stageExits: [PerformanceStage: StageExit] = [:]
    private var frameStatistics = FrameStatistics()
    private var frameCount = 0
    private var memoryPeakBytes: Int?
    private var warmupSeconds: Double?
    private var coldStartSeconds: Double?
    private var shutterResponseSeconds: Double?
    private var plannedCaptureSeconds: Double?
    private var actualCaptureSeconds: Double?

    public init() {}

    public func recordWarmup(seconds: Double) {
        lock.lock()
        warmupSeconds = seconds
        lock.unlock()
    }

    /// NFR-5.1.1：记录从进程启动到可拍的耗时。
    public func recordColdStart(seconds: Double) {
        lock.lock()
        coldStartSeconds = seconds
        lock.unlock()
    }

    /// NFR-5.1.3：记录触摸结束到开始采集的耗时。
    public func recordShutterResponse(seconds: Double) {
        lock.lock()
        shutterResponseSeconds = seconds
        lock.unlock()
    }

    public func recordPlannedCapture(seconds: Double) {
        lock.lock()
        plannedCaptureSeconds = seconds
        lock.unlock()
    }

    public func recordActualCapture(seconds: Double) {
        lock.lock()
        actualCaptureSeconds = seconds
        lock.unlock()
    }

    public func recordFrameStatistics(_ statistics: FrameStatistics) {
        lock.lock()
        frameStatistics = statistics
        lock.unlock()
    }

    /// 记录一帧在某个阶段的耗时（秒）。
    public func record(stage: PerformanceStage, seconds: Double) {
        lock.lock()
        stageTotals[stage, default: 0] += seconds
        lock.unlock()
    }

    /// 登记一帧已完成全部阶段。
    public func recordProcessedFrame() {
        lock.lock()
        frameCount += 1
        lock.unlock()
    }

    public func recordMemoryPeak(bytes: Int) {
        lock.lock()
        memoryPeakBytes = max(memoryPeakBytes ?? 0, bytes)
        lock.unlock()
    }

    public func recordExit(_ exit: StageExit, for stage: PerformanceStage) {
        lock.lock()
        stageExits[stage] = exit
        lock.unlock()
    }

    public func makeSummary() -> PerformanceSummary {
        lock.lock()
        defer { lock.unlock() }
        return PerformanceSummary(
            stageTotals: stageTotals,
            stageExits: stageExits,
            frameStatistics: frameStatistics,
            frameCount: frameCount,
            memoryPeakBytes: memoryPeakBytes,
            warmupSeconds: warmupSeconds,
            coldStartSeconds: coldStartSeconds,
            shutterResponseSeconds: shutterResponseSeconds,
            plannedCaptureSeconds: plannedCaptureSeconds,
            actualCaptureSeconds: actualCaptureSeconds
        )
    }

    public func reset() {
        lock.lock()
        stageTotals.removeAll()
        stageExits.removeAll()
        frameStatistics = FrameStatistics()
        frameCount = 0
        memoryPeakBytes = nil
        warmupSeconds = nil
        coldStartSeconds = nil
        shutterResponseSeconds = nil
        plannedCaptureSeconds = nil
        actualCaptureSeconds = nil
        lock.unlock()
    }
}
