import Core
import SwiftUI

/// 设置页（FR-2.3.3 / TR-3.5.22）。
///
/// V1 仅开放 12MP / 24MP；48MP 依赖 D-4 决策，不展示（FR-2.3.2）。
struct SettingsView: View {
    @ObservedObject var viewModel: CameraViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var diagnosticsURL: URL?

    var body: some View {
        NavigationStack {
            Form {
                resolutionSection
                compositionSection
                toneSection
                filterSection
                diagnosticsSection
                aboutSection
                if let note = viewModel.degradationNote {
                    Section(L10n.text("settings.section.status")) {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(Color("WarmGold"))
                    }
                }
            }
            .navigationTitle(L10n.text("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("settings.done")) {
                        dismiss()
                    }
                    .tint(Color("WarmGold"))
                    .accessibilityHint(L10n.text("settings.done.hint"))
                }
            }
        }
        .tint(Color("WarmGold"))
        .onAppear {
            if diagnosticsURL == nil {
                diagnosticsURL = DiagnosticsExporter.makeExportFile(
                    performanceSummary: viewModel.performanceSummary
                )
            }
        }
    }

    private var diagnosticsSection: some View {
        Section {
            if let url = diagnosticsURL {
                ShareLink(item: url) {
                    Label(
                        L10n.text("settings.diagnostics.export"),
                        systemImage: "square.and.arrow.up"
                    )
                }
                .accessibilityHint(L10n.text("settings.diagnostics.export.hint"))
            } else {
                Text(L10n.text("settings.diagnostics.export.failed"))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L10n.text("settings.section.diagnostics"))
        } footer: {
            Text(L10n.text("settings.diagnostics.footer"))
        }
    }

    private var resolutionSection: some View {
        Section {
            if viewModel.availableTiers.isEmpty {
                Text(L10n.text("settings.tier.unavailable"))
                    .foregroundStyle(.secondary)
            } else {
                Picker(
                    L10n.text("settings.tier.label"),
                    selection: Binding(
                        get: { viewModel.resolutionTier },
                        set: { viewModel.selectResolutionTier($0) }
                    )
                ) {
                    ForEach(viewModel.availableTiers) { tier in
                        Text(tier.rawValue).tag(tier)
                    }
                }
                .pickerStyle(.segmented)
            }
        } header: {
            Text(L10n.text("settings.section.resolution"))
        } footer: {
            if let note = viewModel.tierFallbackNote {
                Text(note)
                    .foregroundStyle(Color("WarmGold"))
            } else {
                Text(L10n.text("settings.tier.footer"))
            }
        }
    }

    private var compositionSection: some View {
        Section(L10n.text("settings.section.composition")) {
            Toggle(L10n.text("settings.grid.toggle"), isOn: $viewModel.isGridVisible)
        }
    }

    private var toneSection: some View {
        Section {
            Picker(
                L10n.text("settings.tone.label"),
                selection: Binding(
                    get: { viewModel.forcedTonePreset },
                    set: { viewModel.forcedTonePreset = $0 }
                )
            ) {
                Text(L10n.text("settings.tone.auto")).tag(TonePreset?.none)
                ForEach(TonePreset.allCases) { preset in
                    Text(L10n.text(preset.localizedNameKey)).tag(Optional(preset))
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text(L10n.text("settings.section.tone"))
        } footer: {
            Text(L10n.text("settings.tone.footer"))
        }
    }

    private var filterSection: some View {
        Section {
            Picker(
                L10n.text("settings.filter.label"),
                selection: Binding(
                    get: { viewModel.filterSelection },
                    set: { viewModel.filterSelection = $0 }
                )
            ) {
                ForEach(FilterKind.allCases) { kind in
                    Text(L10n.text(kind.localizedNameKey)).tag(kind)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text(L10n.text("settings.section.filter"))
        } footer: {
            Text(L10n.text("settings.filter.footer"))
        }
    }

    private var aboutSection: some View {
        Section {
            VStack(spacing: 10) {
                Image("BrandLogo")
                    .resizable()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                Text("NightLift")
                    .font(.headline)
                    .foregroundStyle(Color("WarmWhite"))
                Text(L10n.format("settings.about.version", Self.appVersion))
                    .font(.caption)
                    .foregroundStyle(Color("MistGray"))
                Text(L10n.format("settings.about.buildDate", Self.buildDate))
                    .font(.caption2)
                    .foregroundStyle(Color("MistGray").opacity(0.8))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    /// 打包时间近似值：取主可执行文件的修改时间（链接/产物生成时刻）。
    private static var buildDate: String {
        guard let executableURL = Bundle.main.executableURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: executableURL.path),
              let date = attributes[.modificationDate] as? Date else {
            return "-"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.locale = Locale(identifier: "zh-Hans")
        return formatter.string(from: date)
    }
}
