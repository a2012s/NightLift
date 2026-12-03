import Core
import Foundation
import UIKit

/// 生成不含图像数据的诊断文本文件（NFR-5.3.3）。
@MainActor
enum DiagnosticsExporter {

    static func makeExportFile(
        snapshot: DiagnosticsSnapshot = DiagnosticsStore.shared.snapshot(),
        performanceSummary: PerformanceSummary? = nil,
        logs: [LogEntry] = Logger.shared.snapshot()
    ) -> URL? {
        let lines = makeLines(
            snapshot: snapshot,
            performanceSummary: performanceSummary,
            logs: logs
        )
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "NightLift-diagnostics-\(formatter.string(from: Date())).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)

        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            Logger.shared.warning(
                "诊断导出失败：\(error.localizedDescription)",
                category: "diagnostics"
            )
            return nil
        }
    }

    // MARK: - 文本

    private static func makeLines(
        snapshot: DiagnosticsSnapshot,
        performanceSummary: PerformanceSummary?,
        logs: [LogEntry]
    ) -> [String] {
        let timestampFormatter = ISO8601DateFormatter()
        var lines: [String] = []

        lines.append(L10n.text("diagnostics.report.title"))
        lines.append(L10n.format(
            "diagnostics.report.generated",
            timestampFormatter.string(from: Date())
        ))
        lines.append(L10n.format(
            "diagnostics.report.app",
            appVersion,
            "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            UIDevice.current.model
        ))
        lines.append("")

        // 拍摄聚合（NFR-5.3.2）
        lines.append(L10n.format(
            "diagnostics.report.summary",
            snapshot.captureAttempts,
            snapshot.fallbackSessions,
            snapshot.fallbackRate * 100,
            snapshot.timeoutSessions,
            snapshot.timeoutRate * 100
        ))
        lines.append(L10n.format(
            "diagnostics.report.permissions",
            formattedCounts(snapshot.permissionDenials, label: localizedPermission)
        ))
        lines.append(L10n.format(
            "diagnostics.report.thermal",
            formattedCounts(snapshot.thermalDistribution, label: localizedThermal)
        ))
        lines.append("")

        // 最近拍摄
        lines.append(L10n.text("diagnostics.report.sessions"))
        if snapshot.recentSessions.isEmpty {
            lines.append(L10n.text("diagnostics.report.empty"))
        } else {
            for session in snapshot.recentSessions {
                lines.append(L10n.format(
                    "diagnostics.report.session.line",
                    timestampFormatter.string(from: session.capturedAt),
                    session.tier,
                    session.mergedFrames,
                    session.plannedFrames,
                    session.rejectedFrames,
                    session.skippedFrames,
                    session.processingDropped,
                    session.memoryMode
                ))
                if let peak = session.memoryPeakBytes, peak > 0 {
                    lines.append(L10n.format(
                        "diagnostics.report.session.memory",
                        peak / 1_048_576,
                        session.memoryBudgetExceeded == true
                            ? L10n.text("diagnostics.report.session.memoryExceeded")
                            : ""
                    ))
                }
                if let reasons = session.rejectionReasons, !reasons.isEmpty {
                    lines.append(L10n.format(
                        "diagnostics.report.rejections",
                        formattedCounts(reasons, label: localizedRejection)
                    ))
                }
                if !session.stageMilliseconds.isEmpty {
                    let stages = session.stageMilliseconds
                        .sorted { $0.key < $1.key }
                        .map { entry in
                            let name = PerformanceStage(rawValue: entry.key)?.displayName ?? entry.key
                            return "\(name) \(entry.value)"
                        }
                        .joined(separator: L10n.text("diagnostics.report.separator"))
                    lines.append(L10n.format("diagnostics.report.session.stages", stages))
                }
            }
        }
        lines.append("")

        // 本次运行性能
        if let performanceSummary {
            lines.append(L10n.format(
                "diagnostics.report.performance",
                performanceSummary.formattedSummary
            ))
            lines.append("")
        }

        // 环形缓冲日志（NFR-5.3.3）
        lines.append(L10n.text("diagnostics.report.logs"))
        if logs.isEmpty {
            lines.append(L10n.text("diagnostics.report.empty"))
        } else {
            for entry in logs {
                lines.append(
                    "\(timestampFormatter.string(from: entry.timestamp)) "
                        + "[\(entry.level.label)][\(entry.category)] \(entry.message)"
                )
            }
        }
        lines.append("")

        // MetricKit 本机文件
        let payloadFiles = MetricKitReporter.payloadFiles()
        lines.append(L10n.format("diagnostics.report.metrics", payloadFiles.count))
        for url in payloadFiles {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            lines.append("\(url.lastPathComponent) \(size) B")
        }
        lines.append("")
        lines.append(L10n.text("diagnostics.report.privacy"))

        return lines
    }

    private static func formattedCounts(
        _ counts: [String: Int],
        label: (String) -> String
    ) -> String {
        guard !counts.isEmpty else { return L10n.text("diagnostics.report.empty") }
        return counts
            .sorted { $0.key < $1.key }
            .map { "\(label($0.key)) \($0.value)" }
            .joined(separator: L10n.text("diagnostics.report.separator"))
    }

    private static func localizedPermission(_ kind: String) -> String {
        switch kind {
        case "camera": return L10n.text("diagnostics.permission.camera")
        case "photoAdd": return L10n.text("diagnostics.permission.photoAdd")
        default: return kind
        }
    }

    private static func localizedRejection(_ reason: String) -> String {
        switch reason {
        case FrameRejectionReason.sharpness.rawValue:
            return L10n.text("diagnostics.rejection.sharpness")
        case FrameRejectionReason.alignment.rawValue:
            return L10n.text("diagnostics.rejection.alignment")
        case FrameRejectionReason.zeroWeight.rawValue:
            return L10n.text("diagnostics.rejection.zeroWeight")
        case FrameRejectionReason.mismatch.rawValue:
            return L10n.text("diagnostics.rejection.mismatch")
        case FrameRejectionReason.exposure.rawValue:
            return L10n.text("diagnostics.rejection.exposure")
        case FrameRejectionReason.metadata.rawValue:
            return L10n.text("diagnostics.rejection.metadata")
        case FrameRejectionReason.captureError.rawValue:
            return L10n.text("diagnostics.rejection.captureError")
        case FrameRejectionReason.timeout.rawValue:
            return L10n.text("diagnostics.rejection.timeout")
        default:
            return L10n.text("diagnostics.rejection.other")
        }
    }

    private static func localizedThermal(_ level: String) -> String {
        switch level {
        case "nominal": return L10n.text("diagnostics.thermal.nominal")
        case "fair": return L10n.text("diagnostics.thermal.fair")
        case "serious": return L10n.text("diagnostics.thermal.serious")
        case "critical": return L10n.text("diagnostics.thermal.critical")
        default: return level
        }
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "-"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        return "\(version) (\(build))"
    }
}
