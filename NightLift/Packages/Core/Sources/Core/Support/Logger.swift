import Foundation

/// 日志级别（PRD TR-3.8.3）。
public enum LogLevel: Int, Comparable, Sendable, CaseIterable {
    case debug = 0
    case info = 1
    case warning = 2
    case error = 3

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .warning: return "WARN"
        case .error: return "ERROR"
        }
    }
}

/// 一条日志。不包含图像、相册路径或地理位置（TR-3.8.4）。
public struct LogEntry: Sendable, Equatable {
    public let timestamp: Date
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(timestamp: Date = Date(), level: LogLevel, category: String, message: String) {
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }
}

/// 日志输出端。warning / error 除环形缓冲外还需落盘（TR-3.8.3）。
public protocol LogSink: Sendable {
    func write(_ entry: LogEntry)
}

/// 控制台输出端，仅用于开发期。
public struct ConsoleLogSink: LogSink {
    public init() {}

    public func write(_ entry: LogEntry) {
        print("[\(entry.level.label)][\(entry.category)] \(entry.message)")
    }
}

/// 文件输出端：仅接收 warning / error，追加写入指定文件。
public final class FileLogSink: LogSink, @unchecked Sendable {
    private let url: URL
    private let queue = DispatchQueue(label: "com.nightlift.logger.file")

    public init(url: URL) {
        self.url = url
    }

    /// 默认写入 Caches/NightLift/NightLift.log。
    public convenience init?(fileName: String = "NightLift.log") {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = caches.appendingPathComponent("NightLift", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.init(url: directory.appendingPathComponent(fileName))
    }

    public func write(_ entry: LogEntry) {
        queue.async { [url] in
            let timestamp = ISO8601DateFormatter().string(from: entry.timestamp)
            let line = "\(timestamp) [\(entry.level.label)][\(entry.category)] \(entry.message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if FileManager.default.fileExists(atPath: url.path) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                }
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}

/// 分级日志（PRD TR-3.8.3）。
///
/// 行为：
/// - debug：仅 Debug 构建输出，Release 完全关闭；
/// - info：写入本地环形缓冲（最近 200 条）；
/// - warning / error：写入环形缓冲并投递到 sink（文件 / 上报）。
///
/// 线程安全：内部用 `NSLock` 保护缓冲与 sink 列表。
public final class Logger: @unchecked Sendable {

    public static let shared = Logger()

    public let ringBufferCapacity: Int
    private let lock = NSLock()
    private var buffer: [LogEntry] = []
    private var sinks: [any LogSink] = []
    private var _minimumLevel: LogLevel

    public init(
        minimumLevel: LogLevel = DebugFlags.isDebugBuild ? .debug : .info,
        ringBufferCapacity: Int = 200
    ) {
        self._minimumLevel = minimumLevel
        self.ringBufferCapacity = ringBufferCapacity
        if DebugFlags.isDebugBuild {
            sinks.append(ConsoleLogSink())
        }
    }

    public var minimumLevel: LogLevel {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _minimumLevel
        }
        set {
            lock.lock()
            _minimumLevel = newValue
            lock.unlock()
        }
    }

    public func addSink(_ sink: any LogSink) {
        lock.lock()
        sinks.append(sink)
        lock.unlock()
    }

    public func debug(_ message: @autoclosure () -> String, category: String = "default") {
        log(.debug, message(), category: category)
    }

    public func info(_ message: @autoclosure () -> String, category: String = "default") {
        log(.info, message(), category: category)
    }

    public func warning(_ message: @autoclosure () -> String, category: String = "default") {
        log(.warning, message(), category: category)
    }

    public func error(_ message: @autoclosure () -> String, category: String = "default") {
        log(.error, message(), category: category)
    }

    public func log(_ level: LogLevel, _ message: String, category: String = "default") {
        lock.lock()
        guard level >= _minimumLevel else {
            lock.unlock()
            return
        }
        let entry = LogEntry(level: level, category: category, message: message)
        buffer.append(entry)
        if buffer.count > ringBufferCapacity {
            buffer.removeFirst(buffer.count - ringBufferCapacity)
        }
        // info 及以上投递到文件 sink，便于真机复盘会话状态机轨迹；
        // Console 仅在 Debug 构建注册。
        let recipients = level >= .info ? sinks : []
        lock.unlock()

        for sink in recipients {
            sink.write(entry)
        }
    }

    /// 最近日志快照，供设置页导出诊断信息使用（NFR-5.3.3）。
    public func snapshot() -> [LogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}
