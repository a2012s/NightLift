import Core
import SwiftUI

/// 手动拍摄时长选择器（FR-2.2.6 / TR-3.3.9，D-5 选项 A）。
struct DurationPickerSheet: View {
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss

    private let quickValues: [Double] = [0.5, 1, 2, 3, 6, 10, 30]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(
                        L10n.text("duration.autoToggle"),
                        isOn: Binding(
                            get: { !viewModel.isManualDurationEnabled },
                            set: { isAuto in
                                viewModel.isManualDurationEnabled = !isAuto
                            }
                        )
                    )
                    .tint(Color("WarmGold"))
                }

                Section {
                    HStack {
                        Text(L10n.text("duration.section.manual"))
                        Spacer()
                        Text(L10n.format("duration.manualValue", viewModel.manualDuration))
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Slider(
                        value: Binding(
                            get: { viewModel.manualDuration },
                            set: { value in
                                viewModel.manualDuration = value
                                viewModel.isManualDurationEnabled = true
                            }
                        ),
                        in: AppConfiguration.Exposure.manualDurationClampSeconds,
                        step: AppConfiguration.Exposure.manualDurationStepSeconds
                    )
                    .tint(Color("WarmGold"))
                    .disabled(!viewModel.isManualDurationEnabled)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickValues, id: \.self) { value in
                                Button(String(format: "%.1f", value)) {
                                    viewModel.manualDuration = value
                                    viewModel.isManualDurationEnabled = true
                                }
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 12)
                                .frame(minHeight: 32)
                                .background(
                                    Capsule().fill(
                                        viewModel.isManualDurationEnabled
                                            && abs(viewModel.manualDuration - value) < 0.01
                                            ? Color("WarmGold")
                                            : Color.secondary.opacity(0.15)
                                    )
                                )
                                .foregroundStyle(
                                    viewModel.isManualDurationEnabled
                                        && abs(viewModel.manualDuration - value) < 0.01
                                        ? Color("Midnight")
                                        : Color.primary
                                )
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .disabled(!viewModel.isManualDurationEnabled)
                } header: {
                    Text(L10n.text("duration.section.manual"))
                } footer: {
                    Text(L10n.text("duration.footer"))
                }
            }
            .navigationTitle(L10n.text("duration.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("settings.done")) {
                        dismiss()
                    }
                    .tint(Color("WarmGold"))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .tint(Color("WarmGold"))
    }
}
