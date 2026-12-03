import Foundation

/// 单次拍摄诊断记录（NFR-5.3.2）。
///
/// 只保存聚合数值，不含图像、相册路径、地理位置或设备唯一标识（NFR-5.4.3）。
public struct CaptureSessionDiagnostics: Codable, Equatable, Sendable {
    public var capturedAt: Date
    public var tier: String
    public var channel: String
    public var mergedFrames: Int
    public var plannedFrames: Int
    public var rejectedFrames: Int
    public var skippedFrames: Int
    public var memoryMode: String
    public var stageMilliseconds: [String: Int]
    /// 处理阶段丢弃的帧数（P1-5）。
    public var processingDropped: Int
    /// 拒绝原因分布（NFR-5.3.2）；旧版持久化数据可能缺省。
    public var rejectionReasons: [String: Int]?
    /// 实测 phys_footprint 峰值（P1-3）；旧数据可能缺省。
    public var memoryPeakBytes: Int64?
    public var memoryBudgetExceeded: Bool?

    public init(
        capturedAt: Date = Date(),
        tier: String,
        channel: String = "unknown",
        mergedFrames: Int,
        plannedFrames: Int,
        rejectedFrames: Int = 0,
        skippedFrames: Int = 0,
        memoryMode: String = CompositionMode.standard.rawValue,
        stageMilliseconds: [String: Int] = [:],
        processingDropped: Int = 0,
        rejectionReasons: [String: Int] = [:],
        memoryPeakBytes: Int64? = nil,
        memoryBudgetExceeded: Bool? = nil
    ) {
        self.capturedAt = capturedAt
        self.tier = tier
        self.channel = channel
        self.mergedFrames = mergedFrames
        self.plannedFrames = plannedFrames
        self.rejectedFrames = rejectedFrames
        self.skippedFrames = skippedFrames
        self.memoryMode = memoryMode
        self.stageMilliseconds = stageMilliseconds
        self.processingDropped = processingDropped
        self.rejectionReasons = rejectionReasons
        self.memoryPeakBytes = memoryPeakBytes
        self.memoryBudgetExceeded = memoryBudgetExceeded
    }

    /// 有效帧不足 3 视为兜底触发（NFR-5.3.2）。
    public var didFallback: Bool {
        mergedFrames < AppConfiguration.Diagnostics.fallbackFrameThreshold
    }
}

/// 脱敏诊断快照，供设置页导出（NFR-5.3.2 / NFR-5.3.3）。
public struct DiagnosticsSnapshot: Codable, Equatable, Sendable {
    public var generatedAt: Date
    public var captureAttempts: Int
    public var fallbackSessions: Int
    public var timeoutSessions: Int
    public var permissionDenials: [String: Int]
    public var thermalDistribution: [String: Int]
    public var recentSessions: [CaptureSessionDiagnostics]

    public init(
        generatedAt: Date = Date(),
        captureAttempts: Int = 0,
        fallbackSessions: Int = 0,
        timeoutSessions: Int = 0,
        permissionDenials: [String: Int] = [:],
        thermalDistribution: [String: Int] = [:],
        recentSessions: [CaptureSessionDiagnostics] = []
    ) {
        self.generatedAt = generatedAt
        self.captureAttempts = captureAttempts
        self.fallbackSessions = fallbackSessions
        self.timeoutSessions = timeoutSessions
        self.permissionDenials = permissionDenials
        self.thermalDistribution = thermalDistribution
        self.recentSessions = recentSessions
    }

    /// 兜底率：有效帧 <3 的拍摄占比（NFR-5.3.2）。
    public var fallbackRate: Double {
        captureAttempts > 0 ? Double(fallbackSessions) / Double(captureAttempts) : 0
    }

    /// 超时率：处理阶段超时占比（NFR-5.3.2）。
    public var timeoutRate: Double {
        captureAttempts > 0 ? Double(timeoutSessions) / Double(captureAttempts) : 0
    }
}

/// 本机诊断聚合存储（NFR-5.3.2 / NFR-5.3.3）。
///
/// - 只落本机，不对外传输；
/// - 线程安全；
/// - 提供可选持久化 URL，重启后继续累计。
public final class DiagnosticsStore: @unchecked Sendable {

    public static let shared = DiagnosticsStore(persistenceURL: defaultPersistenceURL())

    private let lock = NSLock()
    private let persistenceURL: URL?
    private var captureAttempts = 0
    private var fallbackSessions = 0
    private var timeoutSessions = 0
    private var permissionDenials: [String: Int] = [:]
    private var thermalDistribution: [String: Int] = [:]
    private var recentSessions: [CaptureSessionDiagnostics] = []

    public init(persistenceURL: URL? = nil) {
        self.persistenceURL = persistenceURL
        guard let persistenceURL,
              let data = try? Data(contentsOf: persistenceURL),
              let snapshot = try? JSONDecoder().decode(DiagnosticsSnapshot.self, from: data) else {
            return
        }
        captureAttempts = snapshot.captureAttempts
        fallbackSessions = snapshot.fallbackSessions
        timeoutSessions = snapshot.timeoutSessions
        permissionDenials = snapshot.permissionDenials
        thermalDistribution = snapshot.thermalDistribution
        recentSessions = snapshot.recentSessions
    }

    /// 记录一次成功出片的拍摄。
    public func record(_ session: CaptureSessionDiagnostics, timedOut: Bool = false) {
        lock.lock()
        captureAttempts += 1
        if session.didFallback {
            fallbackSessions += 1
        }
        if timedOut {
            timeoutSessions += 1
        }
        recentSessions.append(session)
        let overflow = recentSessions.count - AppConfiguration.Diagnostics.recentSessionLimit
        if overflow > 0 {
            recentSessions.removeFirst(overflow)
        }
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        persist(snapshot)
    }

    /// 记录一次处理超时（2.5.3）。
    public func recordTimeout() {
        lock.lock()
        captureAttempts += 1
        timeoutSessions += 1
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        persist(snapshot)
    }

    /// 记录一次权限拒绝（相机 / 相册写入）。
    public func recordPermissionDenied(kind: String) {
        lock.lock()
        permissionDenials[kind, default: 0] += 1
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        persist(snapshot)
    }

    /// 记录热状态分布（NFR-5.3.2）。
    public func recordThermal(_ level: String) {
        lock.lock()
        thermalDistribution[level, default: 0] += 1
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        persist(snapshot)
    }

    public func snapshot() -> DiagnosticsSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return makeSnapshotLocked()
    }

    public func reset() {
        lock.lock()
        captureAttempts = 0
        fallbackSessions = 0
        timeoutSessions = 0
        permissionDenials.removeAll()
        thermalDistribution.removeAll()
        recentSessions.removeAll()
        let snapshot = makeSnapshotLocked()
        lock.unlock()
        persist(snapshot)
    }

    // MARK: - 内部

    private func makeSnapshotLocked() -> DiagnosticsSnapshot {
        DiagnosticsSnapshot(
            captureAttempts: captureAttempts,
            fallbackSessions: fallbackSessions,
            timeoutSessions: timeoutSessions,
            permissionDenials: permissionDenials,
            thermalDistribution: thermalDistribution,
            recentSessions: recentSessions
        )
    }

    private func persist(_ snapshot: DiagnosticsSnapshot) {
        guard let persistenceURL else { return }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: persistenceURL, options: .atomic)
    }

    private static func defaultPersistenceURL() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = caches.appendingPathComponent("NightLift", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("diagnostics.json")
    }
}
