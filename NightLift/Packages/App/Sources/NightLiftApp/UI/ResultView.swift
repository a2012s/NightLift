import Core
import SwiftUI
import UIKit

/// 结果页（FR-2.4.4 / FR-2.4.5）。
struct ResultView: View {
    @ObservedObject var viewModel: CameraViewModel
    let onOpenSettings: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var showDiscardConfirm = false
    @State private var backgroundedAt: Date?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let image = viewModel.resultImage {
                zoomableImage(image)
            }

            VStack(spacing: 0) {
                topBar
                Spacer()
                if let note = viewModel.resultQualityNote {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Color("WarmGold"))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                        .padding(.horizontal, 24)
                        .padding(.bottom, 8)
                }
                if let error = viewModel.resultError {
                    errorPanel(error)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                }
                bottomBar
            }

            if viewModel.resultSaveState == .saved {
                savedToast
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        // TR-3.2.10：result 期间进入后台保留 10 分钟，超时丢弃未保存成片。
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                if viewModel.resultSaveState != .saved {
                    backgroundedAt = Date()
                }
            case .active:
                if let start = backgroundedAt,
                   Date().timeIntervalSince(start)
                    > AppConfiguration.Result.unsavedBackgroundRetentionSeconds {
                    viewModel.discardResult()
                }
                backgroundedAt = nil
            default:
                break
            }
        }
        .confirmationDialog(
            L10n.text("result.discard.title"),
            isPresented: $showDiscardConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.text("result.discard.confirm"), role: .destructive) {
                viewModel.discardResult()
            }
            Button(L10n.text("result.discard.cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("result.discard.message"))
        }
        // 全屏下滑返回：仅在未放大时触发，与二次确认保持一致。
        .simultaneousGesture(
            DragGesture(minimumDistance: 30)
                .onEnded { value in
                    guard scale <= 1.01 else { return }
                    guard value.translation.height > 100,
                          abs(value.translation.width) < 120 else { return }
                    showDiscardConfirm = true
                }
        )
    }

    // MARK: - 图像

    private func zoomableImage(_ image: UIImage) -> some View {
        GeometryReader { proxy in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(max(lastScale * value, 1), 4)
                        }
                        .onEnded { _ in
                            lastScale = scale
                            if scale <= 1 {
                                resetTransform()
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { value in
                            guard scale > 1 else { return }
                            let limitX = (proxy.size.width * (scale - 1)) / 2
                            let limitY = (proxy.size.height * (scale - 1)) / 2
                            offset = CGSize(
                                width: min(max(lastOffset.width + value.translation.width, -limitX), limitX),
                                height: min(max(lastOffset.height + value.translation.height, -limitY), limitY)
                            )
                        }
                        .onEnded { _ in
                            lastOffset = offset
                        }
                )
                .onTapGesture(count: 2) {
                    if reduceMotion {
                        if scale > 1 {
                            resetTransform()
                        } else {
                            scale = 2
                            lastScale = 2
                        }
                    } else {
                        withAnimation(.easeOut(duration: 0.2)) {
                            if scale > 1 {
                                resetTransform()
                            } else {
                                scale = 2
                                lastScale = 2
                            }
                        }
                    }
                }
        }
        .ignoresSafeArea()
        .accessibilityLabel(L10n.text("result.title"))
        .accessibilityValue(L10n.text("result.zoom.hint"))
    }

    private func resetTransform() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }

    // MARK: - 控件

    private var topBar: some View {
        HStack {
            Button {
                showDiscardConfirm = true
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color("WarmWhite"))
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("result.back"))
            .accessibilityHint(L10n.text("result.back.hint"))

            Spacer()

            Text(L10n.text("result.title"))
                .font(.headline)
                .foregroundStyle(Color("WarmWhite"))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.black.opacity(0.35)))

            Spacer()

            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            Button {
                viewModel.retake()
            } label: {
                Text(L10n.text("result.retake"))
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color("WarmWhite"))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Capsule().fill(Color("Midnight").opacity(0.85)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("result.retake"))
            .accessibilityHint(L10n.text("result.retake.hint"))
            .accessibilityValue(L10n.text("result.retake.keepsSettings"))

            Button {
                Task { await viewModel.saveResult() }
            } label: {
                Group {
                    if viewModel.resultSaveState == .saving {
                        ProgressView()
                            .tint(Color("Midnight"))
                    } else {
                        Text(L10n.text("result.save"))
                            .font(.body.weight(.semibold))
                    }
                }
                .foregroundStyle(Color("Midnight"))
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Capsule().fill(Color("WarmGold")))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.resultSaveState == .saving || viewModel.resultSaveState == .saved)
            .accessibilityLabel(
                viewModel.resultSaveState == .saving
                    ? L10n.text("result.saving")
                    : L10n.text("result.save")
            )
            .accessibilityHint(L10n.text("result.save.hint"))
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .padding(.top, 12)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0), Color("Midnight").opacity(0.8)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var savedToast: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color("WarmGold"))
            Text(L10n.text("permission.photo.saved"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color("WarmWhite"))
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color("Midnight").opacity(0.9))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("permission.photo.saved"))
        .transition(.opacity)
    }

    private func errorPanel(_ error: NightError) -> some View {
        VStack(spacing: 10) {
            Text(L10n.text(error.userMessageKey))
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color("Midnight"))
                .multilineTextAlignment(.center)

            HStack(spacing: 12) {
                if error == .photoLibraryPermissionDenied {
                    Button(L10n.text("permission.openSettings")) {
                        onOpenSettings()
                    }
                    Button(L10n.text("permission.photo.copy")) {
                        viewModel.copyResultToClipboard()
                    }
                } else {
                    Button(L10n.text("result.retry")) {
                        Task { await viewModel.saveResult() }
                    }
                }
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.borderless)

            if viewModel.isResultCopied {
                Text(L10n.text("permission.photo.copied"))
                    .font(.caption2)
                    .foregroundStyle(Color("Midnight").opacity(0.8))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color("WarmGold"))
        )
    }
}
