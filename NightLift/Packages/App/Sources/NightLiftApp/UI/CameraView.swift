import Core
import SwiftUI

/// 拍摄页入口：权限门禁 + 拍摄界面（Step 4 / Step 5）。
struct CameraView: View {
    @StateObject private var permissions = PermissionGate()
    @Environment(\.scenePhase) private var scenePhase
    @State private var didRecordCameraDenial = false

    var body: some View {
        Group {
            switch permissions.cameraPermission {
            case .authorized:
                CameraScreen(permissionGate: permissions)
            case .denied, .restricted:
                PermissionGuideView(
                    onOpenSettings: { SystemSettings.open() },
                    onBack: { permissions.refresh() }
                )
            case .notDetermined:
                PermissionRequestView()
                    .task {
                        await permissions.requestCameraAccessIfNeeded()
                    }
            }
        }
        // FR-2.6.2：每次回到前台重新检查权限，从系统设置返回即可恢复。
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                permissions.refresh()
            }
        }
        .onAppear {
            recordCameraDenialIfNeeded(permissions.cameraPermission)
        }
        .onChange(of: permissions.cameraPermission) { _, permission in
            recordCameraDenialIfNeeded(permission)
        }
    }

    /// 记录一次相机权限拒绝（NFR-5.3.2），同一次启动只记一次。
    private func recordCameraDenialIfNeeded(_ permission: PermissionGate.CameraPermission) {
        guard !didRecordCameraDenial,
              permission == .denied || permission == .restricted else { return }
        didRecordCameraDenial = true
        DiagnosticsStore.shared.recordPermissionDenied(kind: "camera")
    }
}

/// 有相机权限后的拍摄界面。
private struct CameraScreen: View {
    @StateObject private var viewModel: CameraViewModel
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase

    /// 保留给滤镜编辑页：复用同一套相册权限门禁。
    private let permissionGate: PermissionGate

    init(permissionGate: PermissionGate) {
        self.permissionGate = permissionGate
        _viewModel = StateObject(
            wrappedValue: CameraViewModel(permissionGate: permissionGate)
        )
    }

    var body: some View {
        ZStack {
            // NFR-5.2.7：取景器区域始终为纯黑底。
            Color.black.ignoresSafeArea()

            CameraPreviewView(
                session: viewModel.session,
                isMirrored: viewModel.lens.isFront,
                store: viewModel.previewStore
            )
            .ignoresSafeArea()
            .accessibilityHidden(true)

            if viewModel.isGridVisible {
                GridOverlayView()
                    .ignoresSafeArea()
            }

            // 镜头切换过渡快照（FR-2.2.1 / TR-4.8.2）。
            if let snapshot = viewModel.transitionSnapshot {
                Image(uiImage: snapshot)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }

            VStack(spacing: 0) {
                CameraTopBar(viewModel: viewModel)
                Spacer()
                if viewModel.phase == .capturing, viewModel.isStable {
                    Text(L10n.text("capture.stable"))
                        .font(.caption)
                        .foregroundStyle(Color("WarmGold"))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(contrast == .increased ? 0.8 : 0.45)))
                        .padding(.bottom, 8)
                }
                if let message = viewModel.errorMessage {
                    errorBanner(message)
                        .padding(.bottom, 12)
                }
                if let note = viewModel.cooldownNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Color("WarmGold"))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(contrast == .increased ? 0.8 : 0.45)))
                        .padding(.bottom, 8)
                }
                if let note = viewModel.degradationNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Color("WarmGold"))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(contrast == .increased ? 0.8 : 0.45)))
                        .padding(.bottom, 8)
                }
                if viewModel.phase == .capturing || viewModel.phase == .processing {
                    captureProgressPanel
                        .padding(.bottom, 10)
                }
                CameraBottomBar(viewModel: viewModel)
            }

            if !viewModel.isCameraReady,
               viewModel.errorMessage == nil,
               viewModel.phase != .error {
                preparingOverlay
            }

            if viewModel.phase == .result {
                ResultView(viewModel: viewModel) {
                    SystemSettings.open()
                }
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $viewModel.isSettingsPresented) {
            SettingsView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.isDurationPickerPresented) {
            DurationPickerSheet(viewModel: viewModel)
        }
        // 已有照片滤镜编辑页：全屏覆盖，避免与相机预览的底部手势互相干扰。
        .fullScreenCover(isPresented: $viewModel.isPhotoFilterPresented) {
            PhotoFilterView(permissionGate: permissionGate)
        }
        .onChange(of: viewModel.isPhotoFilterPresented) { _, presented in
            viewModel.handlePhotoFilterPresentation(presented)
        }
        // P2-8：App 生命周期事件由 App 层转交，Capture 包不依赖 UIKit。
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                viewModel.handleAppBackground()
            case .active:
                viewModel.handleAppForeground()
            default:
                break
            }
        }
        // 致命故障模态告警：弹出前会话已全停并释放硬件，确认后退出 App。
        .alert(item: $viewModel.fatalAlert) { alert in
            Alert(
                title: Text(L10n.text("camera.fatal.title")),
                message: Text(alert.message),
                dismissButton: .destructive(Text(L10n.text("camera.fatal.exit"))) {
                    viewModel.dismissFatalAlertAndExit()
                }
            )
        }
    }

    private var preparingOverlay: some View {
        VStack(spacing: 12) {
            if viewModel.canRetrySession {
                // 降载/失败态：不能只转圈，否则用户看到的就是「永远在准备」的黑屏。
                Text(viewModel.cameraStatusText ?? L10n.text("camera.degraded"))
                    .font(.footnote)
                    .foregroundStyle(Color("MistGray"))
                    .multilineTextAlignment(.center)
                Button {
                    viewModel.retrySession()
                } label: {
                    Text(L10n.text("camera.retry"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color("Midnight"))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color("WarmGold")))
                }
                .buttonStyle(.plain)
            } else {
                ProgressView()
                    .tint(Color("WarmGold"))
                Text(viewModel.cameraStatusText ?? L10n.text("camera.preparing"))
                    .font(.footnote)
                    .foregroundStyle(Color("MistGray"))
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color("Midnight").opacity(0.85))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("camera.preparing"))
    }

    private var captureProgressPanel: some View {
        VStack(spacing: 6) {
            if viewModel.phase == .processing {
                Text(L10n.text("capture.processing"))
            } else {
                Text(L10n.format(
                    "capture.progress.frames",
                    viewModel.progress.mergedFrameCount,
                    viewModel.progress.plannedFrameCount
                ))
                if viewModel.progress.plannedSeconds > 0 {
                    ProgressView(
                        value: min(viewModel.progress.elapsedSeconds, viewModel.progress.plannedSeconds),
                        total: viewModel.progress.plannedSeconds
                    )
                    .tint(Color("WarmGold"))
                    .frame(width: 180)
                }
                Text(L10n.format(
                    "capture.progress.seconds",
                    viewModel.progress.elapsedSeconds,
                    viewModel.progress.plannedSeconds
                ))
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(Color("WarmWhite"))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.black.opacity(0.5))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("capture.progress.title"))
        .accessibilityValue(
            viewModel.phase == .processing
                ? L10n.text("capture.processing")
                : L10n.format(
                    "capture.progress.frames",
                    viewModel.progress.mergedFrameCount,
                    viewModel.progress.plannedFrameCount
                )
        )
    }

    private func errorBanner(_ message: String) -> some View {
        Button {
            viewModel.dismissError()
        } label: {
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color("Midnight"))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    Capsule().fill(Color("WarmGold"))
                )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .accessibilityHint(L10n.text("accessibility.dismissHint"))
    }
}
