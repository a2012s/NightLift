import Core
import PhotosUI
import Render
import SwiftUI

/// 给已有照片加滤镜：选图 → 选风格 → 另存（FR 扩展入口）。
///
/// UI 参照成熟照片 App 的滤镜页骨架（本地参考图 20261204 两版界面）：
/// - 顶栏：左侧返回、居中标题、右侧「保存」主按钮；
/// - 画面：黑底满屏预览，右上角小圆钮换照片，按住画面看原图；
/// - 底部：分类 Tab（人像 / 风景，选中为金色下划线）→ 横向滤镜卡（圆角方图 +
///   名称，选中金色描边）→ 细线强度滑杆（无刻度、无数值，只给一个白色圆点）。
///
/// 刻意与参考图不同的两点：
/// - 不做 VIP 角标：本 App 没有付费体系，画一个点不了的锁只是骗点击；
/// - 底部面板跟随 App 的暗色主题，而不是参考图的白色浮层——深色页面里突然
///   出现白面板会刺眼，且与拍摄页风格断裂。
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
        ZStack {
            Text(L10n.text("filter.editor.title"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color("WarmWhite").opacity(0.92))

            HStack {
                circleButton(
                    systemName: "chevron.left",
                    label: L10n.text("filter.editor.cancel")
                ) {
                    dismiss()
                }

                Spacer()

                saveButton
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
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
                        .tint(Color("Midnight"))
                        .frame(width: 68, height: 34)
                        .background(Capsule().fill(Color("WarmGold")))
                } else {
                    Text(L10n.text("filter.editor.save"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(
                            viewModel.canSave
                                ? Color("Midnight")
                                : Color("WarmWhite").opacity(0.4)
                        )
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .background(
                            Capsule().fill(
                                viewModel.canSave
                                    ? Color("WarmGold")
                                    : Color.white.opacity(0.12)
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
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color("WarmWhite"))
                .frame(width: 34, height: 34)
                .background(
                    Circle().fill(Color.white.opacity(contrast == .increased ? 0.3 : 0.12))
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
            } else {
                ProgressView().tint(Color("WarmGold"))
            }

            // 换照片：对应参考图右上角的圆形快捷入口。
            if viewModel.phase == .ready {
                VStack {
                    HStack {
                        Spacer()
                        circleButton(
                            systemName: "photo.on.rectangle",
                            label: L10n.text("filter.editor.reselect")
                        ) {
                            pickerItem = nil
                            isPickerPresented = true
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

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

    // MARK: - 底部面板

    private var bottomPanel: some View {
        VStack(spacing: 10) {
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
                                Capsule().fill(Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            categoryBar

            filterStrip

            if viewModel.phase == .ready, !viewModel.isOriginalSelection {
                intensitySlider
                    .padding(.horizontal, 20)
                    .padding(.top, 2)
            }

            Text(L10n.text("filter.editor.note"))
                .font(.caption2)
                .foregroundStyle(Color("WarmWhite").opacity(0.55))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .padding(.top, 10)
        .padding(.bottom, 16)
        .background(
            Color("Midnight")
                .opacity(contrast == .increased ? 1 : 0.96)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    /// 分类 Tab：选中为文字高亮 + 金色下划线（对齐参考图底部的分类条）。
    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(PhotoFilterCatalog.categories, id: \.self) { category in
                    let isSelected = category == viewModel.category
                    Button {
                        viewModel.selectCategory(category)
                    } label: {
                        VStack(spacing: 5) {
                            Text(viewModel.categoryName(category))
                                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(
                                    isSelected
                                        ? Color("WarmGold")
                                        : Color("WarmWhite").opacity(0.7)
                                )

                            Capsule()
                                .fill(isSelected ? Color("WarmGold") : Color.clear)
                                .frame(width: 16, height: 2.5)
                        }
                        .frame(height: 30, alignment: .bottom)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
    }

    /// 滤镜卡：圆角方图 + 名称，选中金色描边（对齐参考图中间的滤镜条）。
    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(viewModel.presets) { preset in
                    Button {
                        viewModel.select(preset)
                    } label: {
                        filterChip(preset)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(viewModel.displayName(for: preset))
                    .accessibilityAddTraits(
                        preset.id == viewModel.selectionID ? .isSelected : []
                    )
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
    }

    private func filterChip(_ preset: FilterPreset) -> some View {
        let isSelected = preset.id == viewModel.selectionID

        return VStack(spacing: 6) {
            Group {
                if let thumb = viewModel.thumbnail(for: preset) {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.08)
                }
            }
            .frame(width: 62, height: 62)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(
                        isSelected ? Color("WarmGold") : Color.white.opacity(0.12),
                        lineWidth: isSelected ? 2 : 1
                    )
            )

            Text(viewModel.displayName(for: preset))
                .font(.caption2)
                .lineLimit(1)
                .foregroundStyle(
                    isSelected
                        ? Color("WarmGold")
                        : Color("WarmWhite").opacity(0.8)
                )
        }
        .frame(width: 70)
    }

    /// 细线强度滑杆：无刻度、无数值，只留白色圆点（对齐参考图滑杆）。
    private var intensitySlider: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let knob: CGFloat = 12
            let travel = max(width - knob, 1)
            let progress = CGFloat(min(max(viewModel.intensity, 0.2), 1))
            let knobX = travel * progress

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: 3)

                Capsule()
                    .fill(Color("WarmGold"))
                    .frame(width: max(knobX, 1), height: 3)

                Circle()
                    .fill(Color("WarmWhite"))
                    .frame(width: knob, height: knob)
                    .offset(x: knobX)
            }
            .frame(height: knob, alignment: .leading)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let ratio = (value.location.x - knob / 2) / travel
                        viewModel.intensity = Double(min(max(ratio, 0.2), 1))
                    }
            )
        }
        .frame(height: 26)
        .animation(.easeOut(duration: 0.12), value: viewModel.intensity)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("filter.editor.intensity"))
        .accessibilityValue(intensityText)
        .accessibilityAdjustableAction { direction in
            let step = 0.1
            switch direction {
            case .increment:
                viewModel.intensity = min(1, viewModel.intensity + step)
            case .decrement:
                viewModel.intensity = max(0.2, viewModel.intensity - step)
            @unknown default:
                break
            }
        }
    }

    private var intensityText: String {
        "\(Int((viewModel.intensity * 100).rounded()))%"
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
            .padding(.bottom, 200)
            Spacer()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
