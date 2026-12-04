import Core
import Foundation
import PhotosUI
import Render
import SwiftUI
import UIKit

/// 「给已有照片加滤镜」编辑页状态（导入 → 预览 → 另存）。
///
/// 产品逻辑对齐成熟滤镜产品：进页面先选图 → 按「人像 / 风景」分类排一组
/// **具名滤镜** → 点选即预览（不复用拍摄结果，直接从原图重算）→ 强度可调 →
/// 保存另存为新照片。
///
/// 具名滤镜与拍摄链路的 `.auto/.portrait/.landscape` 是两条并行的入口：
/// 前者是用户明确选定的成品风格（`FilterPreset`），后者是自动分流（`FilterKind`）。
/// 这里只用前者，避免「我选了粉奶油，它却按人脸检测给我改了样子」。
///
/// 线程约定：渲染与编码都在后台执行（`PhotoFilterService` 是 `@unchecked Sendable`），
/// 主线程只负责状态切换，避免拖动强度时卡住手感。

/// 分类顺序：人像 → 风景（与参考界面一致，人像在前）。
enum PhotoFilterCatalog {
    static let categories: [FilterPreset.Category] = [.portrait, .landscape]
}

@MainActor
final class PhotoFilterViewModel: ObservableObject {

    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    enum SaveState: Equatable {
        case idle
        case saving
        case saved
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var previewImage: UIImage?
    @Published private(set) var originalImage: UIImage?
    /// 缩略图按滤镜 ID 缓存；只渲当前分类那一页（见 `renderThumbnails(for:)`）。
    @Published private(set) var thumbnails: [String: UIImage] = [:]
    @Published private(set) var saveState: SaveState = .idle

    /// 当前分类。切分类时恢复该分类上次选中的滤镜（`lastSelectionByCategory`）。
    @Published private(set) var category: FilterPreset.Category = .portrait
    @Published private(set) var selectionID: String = FilterPresetCatalog.defaultSelection.id

    @Published var intensity: Double = 1 {
        didSet {
            guard abs(intensity - oldValue) > 0.0001 else { return }
            renderPreview(debounced: true)
        }
    }

    private let photoLibrarySaver: PhotoLibrarySaver
    private let service = PhotoFilterService()
    private var source: PhotoFilterService.Source?
    /// 满强度方案，按滤镜 ID 缓存；强度滑杆只缩放它，不重算场景。
    private var basePlans: [String: FilterPlan] = [:]
    /// 每个分类上次选中的滤镜，切回分类时还原。
    private var lastSelectionByCategory: [FilterPreset.Category: String] = [:]
    private var previewTask: Task<Void, Never>?
    /// 正在跑的那一批缩略图渲染，用于避免同一分类被重复派发。
    private var thumbnailTask: Task<Void, Never>?
    /// 已派发但还没回来的缩略图 ID，防止快速来回切分类时重复渲染同一张。
    private var inFlightThumbnailIDs: Set<String> = []

    init(permissionGate: PermissionGate) {
        self.photoLibrarySaver = PhotoLibrarySaver(permissionGate: permissionGate)
    }

    // MARK: - 派生状态

    var presets: [FilterPreset] { FilterPresetCatalog.presets(in: category) }

    var selection: FilterPreset {
        FilterPresetCatalog.preset(id: selectionID) ?? FilterPresetCatalog.defaultSelection
    }

    /// 选中「原图」时不显示强度滑杆——滑它没有任何视觉变化。
    var isOriginalSelection: Bool { selection.isOriginal }

    var canSave: Bool {
        guard phase == .ready else { return false }
        switch saveState {
        case .saving, .saved:
            return false
        case .idle, .failed:
            return true
        }
    }

    var saveErrorMessage: String? {
        if case .failed(let message) = saveState { return message }
        return nil
    }

    func displayName(for preset: FilterPreset) -> String {
        L10n.text(preset.nameKey)
    }

    func categoryName(_ category: FilterPreset.Category) -> String {
        L10n.text(category.displayNameKey)
    }

    func thumbnail(for preset: FilterPreset) -> UIImage? {
        thumbnails[preset.id]
    }

    // MARK: - 载入

    /// 从相册选择器拿到的条目载入。
    func load(item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                phase = .failed(L10n.text("filter.editor.loadFailed"))
                return
            }
            await load(data: data)
        } catch {
            phase = .failed(L10n.text("filter.editor.loadFailed"))
        }
    }

    func load(data: Data) async {
        phase = .loading
        saveState = .idle
        previewTask?.cancel()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        inFlightThumbnailIDs.removeAll()
        thumbnails = [:]
        basePlans = [:]
        lastSelectionByCategory = [:]

        let service = self.service
        let decoded = await Task.detached(priority: .userInitiated) {
            () -> Result<(PhotoFilterService.Source, SceneSignals), Error> in
            Result {
                let source = try service.makeSource(from: data)
                let signals = try service.signals(for: source)
                return (source, signals)
            }
        }.value

        guard case .success(let payload) = decoded else {
            phase = .failed(L10n.text("filter.editor.renderFailed"))
            return
        }

        let (source, signals) = payload
        self.source = source

        // 方案全量构建：`FilterPlan` 是纯值，构建开销可以忽略；
        // 真正贵的是缩略图渲染（人像滤镜还要跑人脸检测），那部分按分类懒做。
        let presets = FilterPresetCatalog.allPresets
        var plans: [String: FilterPlan] = [:]
        for preset in presets {
            plans[preset.id] = service.makePlan(preset: preset)
        }
        basePlans = plans

        // 原图预览与分类无关，先单独拿一张。
        let original = await Task.detached(priority: .userInitiated) {
            try? service.originalImage(source: source)
        }.value
        originalImage = original

        // 初始分类跟随照片内容：有脸/肤色占比够走人像，否则走风景。
        // 只影响「打开时人在哪一页」，之后完全听用户的。
        let detected: FilterPreset.Category =
            SceneClassifier.flags(for: signals, selection: .auto).isPortrait
            ? .portrait
            : .landscape
        category = detected
        selectionID = FilterPresetCatalog.presets(in: detected).first?.id
            ?? FilterPresetCatalog.defaultSelection.id

        phase = .ready
        renderPreview(debounced: false)
        renderThumbnails(for: detected)
    }

    /// 只渲「当前分类」的缩略图。
    ///
    /// 目录扩到 18 条后，一次全量预渲染要连跑 18 张（人像那 7 张还各带一次人脸检测），
    /// 进页面会明显干等；而用户同一时刻只看得到一个分类。所以改成按页懒渲，
    /// 已渲过的留在 `thumbnails` 里当缓存，切回来时直接命中。
    private func renderThumbnails(for category: FilterPreset.Category) {
        guard let source else { return }
        let missing = FilterPresetCatalog.presets(in: category)
            .filter { thumbnails[$0.id] == nil && !inFlightThumbnailIDs.contains($0.id) }
        guard !missing.isEmpty else { return }
        inFlightThumbnailIDs.formUnion(missing.map(\.id))

        let service = self.service
        let plans = basePlans
        thumbnailTask = Task { [weak self] in
            let rendered = await Task.detached(priority: .userInitiated) {
                () -> [String: UIImage] in
                var result: [String: UIImage] = [:]
                for preset in missing {
                    guard let plan = plans[preset.id] else { continue }
                    result[preset.id] = try? service.thumbnail(source: source, plan: plan)
                }
                return result
            }.value

            guard !Task.isCancelled, let self else { return }
            self.inFlightThumbnailIDs.subtract(missing.map(\.id))
            self.thumbnails.merge(rendered) { _, new in new }
            self.thumbnailTask = nil
            // 渲染期间用户可能已经翻到另一页，补渲当前那一页。
            if self.category != category {
                self.renderThumbnails(for: self.category)
            }
        }
    }

    /// 载入失败后由页面回报（选图成功但取不到数据）。
    func reportLoadFailure() {
        phase = .failed(L10n.text("filter.editor.loadFailed"))
    }

    // MARK: - 选择

    func selectCategory(_ category: FilterPreset.Category) {
        guard category != self.category else { return }
        lastSelectionByCategory[self.category] = selectionID
        self.category = category
        let restored = lastSelectionByCategory[category]
        selectionID = restored ?? FilterPresetCatalog.presets(in: category).first?.id
            ?? FilterPresetCatalog.defaultSelection.id
        renderPreview(debounced: false)
        // 切到哪个分类就渲哪一页，没渲过的缩略图先显示占位块。
        renderThumbnails(for: category)
    }

    func select(_ preset: FilterPreset) {
        guard preset.id != selectionID else { return }
        selectionID = preset.id
        renderPreview(debounced: false)
    }

    /// 当前滤镜 + 当前强度的最终方案。
    func resolvedPlan(for id: String) -> FilterPlan {
        let base = basePlans[id] ?? FilterPlan.none
        return service.plan(base, intensity: intensity)
    }

    private func renderPreview(debounced: Bool) {
        previewTask?.cancel()
        guard let source else { return }

        let service = self.service
        let plan = resolvedPlan(for: selectionID)
        previewTask = Task { [weak self] in
            if debounced {
                // 拖滑杆时合并渲染，松手后立刻出图。
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
            }
            let image = await Task.detached(priority: .userInitiated) {
                try? service.previewImage(source: source, plan: plan)
            }.value
            guard !Task.isCancelled, let self, let image else { return }
            self.previewImage = image
        }
    }

    // MARK: - 保存

    /// 全分辨率重跑同一条链路后写入相册（新增一张，不覆盖原图）。
    func save() async {
        guard canSave, let source else { return }
        saveState = .saving

        let service = self.service
        let plan = resolvedPlan(for: selectionID)
        let encoded = await Task.detached(priority: .userInitiated) {
            Result { try service.encodeJPEG(source: source, plan: plan) }
        }.value

        guard case .success(let photo) = encoded else {
            saveState = .failed(L10n.text("filter.editor.saveFailed"))
            return
        }

        do {
            try await photoLibrarySaver.save(
                jpegData: photo.jpegData,
                filename: photo.filename,
                sessionID: UUID()
            )
            saveState = .saved
        } catch let error as NightError {
            saveState = .failed(L10n.text(error.userMessageKey))
        } catch {
            saveState = .failed(L10n.text("filter.editor.saveFailed"))
        }
    }
}
