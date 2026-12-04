import Core
import SwiftUI

/// 顶部控件：设置入口、网格开关、前后置切换（TR-3.7.3）。
struct CameraTopBar: View {
    @ObservedObject var viewModel: CameraViewModel

    var body: some View {
        HStack(spacing: 12) {
            CircleIconButton(
                systemName: "gearshape.fill",
                accessibilityLabel: L10n.text("camera.settings")
            ) {
                viewModel.settingsTapped()
            }

            Spacer()

            CircleIconButton(
                systemName: "photo.badge.plus",
                accessibilityLabel: L10n.text("camera.filterExisting")
            ) {
                viewModel.photoFilterTapped()
            }

            CircleIconButton(
                systemName: "arrow.triangle.2.circlepath.camera",
                accessibilityLabel: L10n.text("camera.flip"),
                accessibilityValue: viewModel.lens.isFront
                    ? L10n.text("camera.position.front")
                    : L10n.text("camera.position.back")
            ) {
                viewModel.toggleCameraPosition()
            }
            .disabled(!viewModel.isControlsEnabled)
            .opacity(viewModel.isControlsEnabled ? 1 : 0.45)

            CircleIconButton(
                systemName: "square.grid.3x3.fill",
                accessibilityLabel: L10n.text("camera.grid"),
                accessibilityValue: viewModel.isGridVisible
                    ? L10n.text("accessibility.on")
                    : L10n.text("accessibility.off"),
                isHighlighted: viewModel.isGridVisible
            ) {
                viewModel.toggleGrid()
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }
}

/// 底部控件：镜头切换组 → 快门 → 曝光补偿滑块（TR-3.7.3）。
struct CameraBottomBar: View {
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // NFR-5.2.5：AX 字号下改为纵向排布，快门尺寸不变。
                VStack(spacing: 10) {
                    shutterColumn
                    LensPicker(viewModel: viewModel)
                    ExposureControl(viewModel: viewModel)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    LensPicker(viewModel: viewModel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    shutterColumn
                    ExposureControl(viewModel: viewModel)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .background(
            LinearGradient(
                colors: [
                    Color.black.opacity(0.0),
                    Color("Midnight").opacity(contrast == .increased ? 0.95 : 0.75)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var shutterColumn: some View {
        VStack(spacing: 4) {
            Text(viewModel.durationDisplayText)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color("WarmWhite").opacity(0.85))
                .lineLimit(2)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                // 常驻时长入口：点击打开拍摄时长面板；手动模式下高亮。
                CircleIconButton(
                    systemName: "timer",
                    accessibilityLabel: L10n.text("duration.title"),
                    accessibilityValue: viewModel.durationDisplayText,
                    isHighlighted: viewModel.isManualDurationEnabled
                ) {
                    viewModel.isDurationPickerPresented = true
                }
                .disabled(!viewModel.isControlsEnabled)
                .opacity(viewModel.isControlsEnabled ? 1 : 0.45)

                ShutterButton(
                    action: { viewModel.shutterTapped() },
                    onLongPress: { viewModel.isDurationPickerPresented = true }
                )
                .disabled(!viewModel.isControlsEnabled)
                .opacity(viewModel.isControlsEnabled ? 1 : 0.45)
                .accessibilityLabel(L10n.text("camera.shutter"))
                .accessibilityValue(
                    viewModel.isControlsEnabled
                        ? L10n.text("camera.shutter.ready")
                        : L10n.text("camera.shutter.unavailable")
                )
                .accessibilityHint(L10n.text("camera.shutter.hint"))
            }
        }
    }
}

/// 镜头档位切换组；前置时仅保留 1×（FR-2.1.3）。
struct LensPicker: View {
    @ObservedObject var viewModel: CameraViewModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(viewModel.displayedLenses) { lens in
                Button {
                    viewModel.selectLens(lens)
                } label: {
                    Text(lens.displayLabel)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(
                            lens == viewModel.lens
                                ? Color("Midnight")
                                : Color("WarmWhite")
                        )
                        .frame(width: 38, height: 44)
                        .background(
                            Capsule().fill(
                                lens == viewModel.lens
                                    ? Color("WarmGold")
                                    : Color.black.opacity(0.35)
                            )
                        )
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.isControlsEnabled)
                .opacity(viewModel.isControlsEnabled ? 1 : 0.45)
                .accessibilityLabel("\(L10n.text("camera.lens")) \(lens.displayLabel)")
                .accessibilityValue(
                    lens == viewModel.lens
                        ? L10n.text("accessibility.selected")
                        : ""
                )
                .accessibilityAddTraits(lens == viewModel.lens ? .isSelected : [])
            }
        }
    }
}

/// 快门按钮（最小点击区 44 pt，TR-3.7.7）。长按唤出时长选择器（TR-3.3.9）。
struct ShutterButton: View {
    let action: () -> Void
    var onLongPress: (() -> Void)?

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color("WarmWhite"), lineWidth: 3)
                .frame(width: 72, height: 72)
            Circle()
                .fill(Color("WarmWhite"))
                .frame(width: 58, height: 58)
        }
        .frame(width: 76, height: 76)
        .contentShape(Circle())
        .onTapGesture(perform: action)
        .onLongPressGesture(minimumDuration: 0.45) {
            onLongPress?()
        }
    }
}

/// 曝光补偿滑块（2.2.3），实时作用于取景预览亮度（TR-3.7.5）。
struct ExposureControl: View {
    @ObservedObject var viewModel: CameraViewModel

    var body: some View {
        VStack(spacing: 4) {
            Text(evText)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color("WarmWhite"))
                .lineLimit(2)
                .multilineTextAlignment(.center)

            Slider(
                value: $viewModel.evCompensation,
                in: AppConfiguration.Exposure.evRange,
                step: AppConfiguration.Exposure.evStep
            )
            .tint(Color("WarmGold"))
            .frame(width: 84)
            .disabled(!viewModel.isControlsEnabled)
            .opacity(viewModel.isControlsEnabled ? 1 : 0.45)
            .accessibilityLabel(L10n.text("camera.ev"))
            .accessibilityValue(evText)
            .accessibilityHint(L10n.text("camera.ev.hint"))
        }
    }

    private var evText: String {
        String(format: "%+.1f EV", viewModel.evCompensation)
    }
}

/// 半透明深底圆形图标按钮（NFR-5.2.9）。
private struct CircleIconButton: View {
    let systemName: String
    let accessibilityLabel: String
    var accessibilityValue: String?
    var isHighlighted = false
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(
                    isHighlighted ? Color("WarmGold") : Color("WarmWhite")
                )
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.black.opacity(contrast == .increased ? 0.8 : 0.35)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue ?? "")
    }
}
