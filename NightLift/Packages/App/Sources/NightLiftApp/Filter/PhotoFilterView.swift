import Core
import PhotosUI
import Render
import SwiftUI

/// 给已有照片加滤镜：选图 → 预览 → 另存（FR 扩展入口）。
///
/// 交互对齐成熟滤镜产品的习惯：
/// - 进页面直接拉起系统相册选择器，选完即进编辑器；
/// - 底部滤镜条并排出缩略图，点选立刻换预览，不做二次确认；
/// - 按住画面看原图（松手回滤镜效果），这是对比的最短路径；
/// - 强度滑杆只调方案缩放，不重算场景；
/// - 「保存」另存为新照片，原图不动——覆盖原图属于不可逆操作，不做。
struct PhotoFilterView: View {
    @StateObject private var viewModel: PhotoFilterViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var pickerItem: PhotosPickerItem?
    @State private var isPickerPresented = false
    @State private var isComparing = false
    @State private var didAutoPresentPicker = false

    init(permissionGate: PermissionGate) {
        _viewModel = StateObject(
            wrappedValue: PhotoFilterViewModel(permissionGate: permissionGate)
        )
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                canvas
                bottomPanel
            }

            if viewModel.phase == .loading {
                loadingOverlay
            }

            if viewModel.saveState == .saved {
                savedToast
            }
        }
        .preferredColorScheme(.dark)
        .photosPicker(
            isPresented: $isPickerPresented,
            selection: $pickerItem,
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                await viewModel.load(item: item)
            }
        }
        .onChange(of: isPickerPresented) { _, presented in
            // 首次拉起后取消选图 = 放弃本次编辑，直接退出，不留空页面。
            if !presented, pickerItem == nil, didAutoPresentPicker {
                dismiss()
            }
        }
        .onChange(of: viewModel.saveState) { _, state in
            guard state == .saved else { return }
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                dismiss()
            }
        }
        .onAppear {
            guard !didAutoPresentPicker else { return }
            didAutoPresentPicker = true
            // 全屏覆盖的转场期间直接挂 sheet 会被系统吞掉，等一次动画周期再拉起。
            Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                isPickerPresented = true
            }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack {
            circleButton(
                systemName: "xmark",
                label: L10n.text("filter.editor.cancel")
            ) {
                dismiss()
            }

            Spacer()

            Text(L10n.text("filter.editor.title"))
                .font(.headline)
                .foregroundStyle(Color("WarmWhite"))

            Spacer()

            saveButton
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var saveButton: some View {
        Button {
            Task {
                await viewModel.save()
            }
        } label: {
            Group {
                if viewModel.saveState == .saving {
                    ProgressView()
                        .tint(Color("WarmGold"))
                        .frame(width: 44, height: 44)
                } else {
                    Text(L10n.text("filter.editor.save"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(
                            viewModel.canSave
                                ? Color("WarmGold")
                                : Color("WarmWhite").opacity(0.45)
                        )
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .background(
                            Capsule().fill(
                                Color.black.opacity(contrast == .increased ? 0.8 : 0.35)
                            )
                        )
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.canSave)
        .accessibilityLabel(L10n.text("filter.editor.save"))
        .accessibilityHint(L10n.text("filter.editor.note"))
    }

    private func circleButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color("WarmWhite"))
                .frame(width: 44, height: 44)
                .background(
                    Circle().fill(Color.black.opacity(contrast == .increased ? 0.8 : 0.35))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - 画面

    private var canvas: some View {
        ZStack {
            Color.black

            if case .failed(let message) = viewModel.phase {
                failureView(message)
            } else if let preview = viewModel.previewImage {
                Image(uiImage: isComparing ? (viewModel.originalImage ?? preview) : preview)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(L10n.text("filter.editor.preview.a11y"))
                    .accessibilityValue(viewModel.displayName(for: viewModel.selection))

                if isComparing {
                    Text(L10n.text("filter.editor.original"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color("WarmWhite"))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .padding(.top, 12)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        // 按住看原图：滤镜产品里最短的对比路径，比开关按钮省一次点击。
        .onLongPressGesture(minimumDuration: 0.12, pressing: { pressing in
            isComparing = pressing && viewModel.previewImage != nil
        }, perform: {})
    }

    private func failureView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color("WarmGold"))

            Text(message)
                .font(.subheadline)
                .foregroundStyle(Color("WarmWhite"))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button {
                pickerItem = nil
                isPickerPresented = true
            } label: {
                Text(L10n.text("filter.editor.reselect"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color("WarmGold"))
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .background(
                        Capsule().stroke(Color("WarmGold"), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 底部

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            if let message = viewModel.saveErrorMessage {
                VStack(spacing: 8) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(Color("WarmGold"))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)

                    Button {
                        SystemSettings.open()
                    } label: {
                        Text(L10n.text("filter.editor.openSettings"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color("WarmWhite"))
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(
                                Capsule().fill(
                                    Color.black.opacity(contrast == .increased ? 0.8 : 0.35)
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            if !viewModel.isNeutralSelection, viewModel.phase == .ready {
                intensityRow
            }

            filterStrip

            Text(L10n.text("filter.editor.note"))
                .font(.caption2)
                .foregroundStyle(Color("WarmWhite").opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(.bottom, 20)
        .padding(.top, 8)
    }

    private var intensityRow: some View {
        HStack(spacing: 10) {
            Text(L10n.text("filter.editor.intensity"))
                .font(.caption2)
                .foregroundStyle(Color("WarmWhite").opacity(0.8))

            Slider(value: $viewModel.intensity, in: 0.2...1)
                .tint(Color("WarmGold"))
                .accessibilityLabel(L10n.text("filter.editor.intensity"))
                .accessibilityValue(intensityText)

            Text(intensityText)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color("WarmWhite").opacity(0.8))
                .frame(width: 36, alignment: .trailing)
        }
        .padding(.horizontal, 24)
    }

    private var intensityText: String {
        "\(Int((viewModel.intensity * 100).rounded()))%"
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(PhotoFilterCatalog.stripKinds, id: \.self) { kind in
                    Button {
                        viewModel.select(kind)
                    } label: {
                        filterChip(kind)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(viewModel.displayName(for: kind))
                    .accessibilityAddTraits(kind == viewModel.selection ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func filterChip(_ kind: FilterKind) -> some View {
        let isSelected = kind == viewModel.selection

        return VStack(spacing: 6) {
            Group {
                if let thumb = viewModel.thumbnails[kind] {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.black.opacity(0.45)
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        isSelected ? Color("WarmGold") : Color.white.opacity(0.15),
                        lineWidth: isSelected ? 2 : 1
                    )
            )

            Text(viewModel.displayName(for: kind))
                .font(.caption2)
                .foregroundStyle(
                    isSelected ? Color("WarmGold") : Color("WarmWhite").opacity(0.85)
                )
        }
        .frame(width: 68)
    }

    // MARK: - 覆盖层

    private var loadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .tint(Color("WarmGold"))
                Text(L10n.text("filter.editor.loading"))
                    .font(.caption)
                    .foregroundStyle(Color("WarmWhite"))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var savedToast: some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color("WarmGold"))
                Text(L10n.text("filter.editor.saved"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color("WarmWhite"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(Color.black.opacity(0.7)))
            .padding(.bottom, 140)
            Spacer()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
