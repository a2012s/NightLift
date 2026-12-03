import Core
import Foundation
import MetricKit

/// 崩溃与卡死诊断收集（NFR-5.3.1 / NFR-5.4.4）。
///
/// 只使用系统 MetricKit：不需要账号或密钥，数据仅落本机，
/// 由设置页「导出诊断信息」交给用户（NFR-5.3.3）。
/// 模拟器不会投递 payload，真机才会产生崩溃 / 卡死诊断。
final class MetricKitReporter: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {

    static let shared = MetricKitReporter()

    private let lock = NSLock()
    private var isStarted = false

    private override init() {
        super.init()
    }

    /// 在 App 启动时调用一次。
    func start() {
        lock.lock()
        guard !isStarted else {
            lock.unlock()
            return
        }
        isStarted = true
        lock.unlock()

        try? FileManager.default.createDirectory(
            at: Self.directoryURL,
            withIntermediateDirectories: true
        )
        MXMetricManager.shared.add(self)
        Logger.shared.info("MetricKit 订阅已启用（诊断仅保存在本机）", category: "diagnostics")
    }

    // MARK: - MXMetricManagerSubscriber

    func didReceive(_ payloads: [MXMetricPayload]) {
        persist(payloads.map { $0.jsonRepresentation() }, kind: "metric")
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let crashes = payloads.reduce(0) { $0 + ($1.crashDiagnostics?.count ?? 0) }
        let hangs = payloads.reduce(0) { $0 + ($1.hangDiagnostics?.count ?? 0) }
        Logger.shared.warning(
            "MetricKit 诊断：崩溃 \(crashes) 次，卡死 \(hangs) 次",
            category: "diagnostics"
        )
        persist(payloads.map { $0.jsonRepresentation() }, kind: "diagnostic")
    }

    /// 已落盘的 payload 文件，供诊断导出列示。
    static func payloadFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )) ?? []
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - 落盘

    private func persist(_ payloads: [Data], kind: String) {
        guard !payloads.isEmpty else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())

        for (index, data) in payloads.enumerated() {
            let url = Self.directoryURL
                .appendingPathComponent("\(kind)-\(stamp)-\(index).json")
            do {
                try data.write(to: url, options: .atomic)
                Logger.shared.info(
                    "MetricKit \(kind) payload 已写入本机（\(data.count) 字节）",
                    category: "diagnostics"
                )
            } catch {
                Logger.shared.warning(
                    "MetricKit \(kind) payload 写入失败：\(error.localizedDescription)",
                    category: "diagnostics"
                )
            }
        }
    }

    private static var directoryURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("NightLift/metrics", isDirectory: true)
    }
}
