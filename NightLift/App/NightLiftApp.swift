import SwiftUI

@main
struct NightLiftApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// 根视图：M1 阶段仅承载拍摄页占位；后续在此挂载全局环境对象（会话、权限、日志）。
struct RootView: View {
    var body: some View {
        CameraView()
    }
}
