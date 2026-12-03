import SwiftUI
import UIKit

/// 相机权限被拒 / 受限时的引导页（FR-2.6.2）。
///
/// 禁止在无权限状态下展示取景器；用户从系统设置返回后由
/// `scenePhase` 变化自动重新检查权限。
struct PermissionGuideView: View {
    let onOpenSettings: () -> Void
    let onBack: () -> Void

    var body: some View {
        ZStack {
            Color("Midnight").ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(Color("WarmGold"))

                Text(L10n.text("permission.camera.title"))
                    .font(.title3.bold())
                    .foregroundStyle(Color("WarmWhite"))

                Text(L10n.text("permission.camera.message"))
                    .font(.body)
                    .foregroundStyle(Color("MistGray"))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button(action: onOpenSettings) {
                    Text(L10n.text("permission.openSettings"))
                        .font(.headline)
                        .foregroundStyle(Color("Midnight"))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color("WarmGold"))
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, 8)

                Button(action: onBack) {
                    Text(L10n.text("permission.back"))
                        .font(.subheadline)
                        .foregroundStyle(Color("MistGray"))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
            }
            .padding(32)
        }
        .preferredColorScheme(.dark)
    }
}

/// 首次请求相机权限期间的占位背景（FR-2.6.2：不启动采集会话）。
struct PermissionRequestView: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 12) {
                ProgressView()
                    .tint(Color("WarmGold"))
                Text(L10n.text("permission.requesting"))
                    .font(.footnote)
                    .foregroundStyle(Color("MistGray"))
            }
        }
        .preferredColorScheme(.dark)
    }
}

enum SystemSettings {
    @MainActor
    static func open() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
