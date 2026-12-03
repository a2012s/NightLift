import Core
import SwiftUI

/// 应用入口。
///
/// 启动时挂载日志文件层与 MetricKit 诊断（NFR-5.3.1 / NFR-5.3.3）。
@main
public struct NightLiftApp: App {
    public init() {
        LaunchMetrics.markProcessStart()
        // 环形缓冲之外的文件层：仅 warning / error 落盘。
        if let fileSink = FileLogSink() {
            Logger.shared.addSink(fileSink)
        }
        MetricKitReporter.shared.start()
    }

    public var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

struct RootView: View {
    var body: some View {
        CameraView()
    }
}
