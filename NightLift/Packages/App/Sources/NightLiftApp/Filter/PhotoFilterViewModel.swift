import Core
import Foundation
import PhotosUI
import Render
import SwiftUI
import UIKit

/// 「给已有照片加滤镜」编辑页状态（导入 → 预览 → 另存）。
///
/// 产品逻辑对齐成熟滤镜产品：进页面先选图 → 四个风格缩略图并排可对比 →
/// 点选即预览（不复用拍摄结果，直接从原图重算）→ 强度可调 → 保存另存为新照片。
///
/// 线程约定：渲染与编码都在后台执行（`PhotoFilterService` 是 `@unchecked Sendable`），
/// 主线程只负责状态切换，避免拖动强度时卡住手感。

/// 滤镜条顺序：原图 → 自动 → 人像 → 风景。
///
/// 「原图」用 `.neutral` 表示——它的方案就是 `FilterPlan.none`，渲染上是恒等，
/// 不必为「无滤镜」再造一个枚举分支。
///
/// 放在全局作用域而不是 `@MainActor` 的 ViewModel 里：后台渲染线程要读它。
enum PhotoFilterCatalog {
    static let stripKinds: [FilterKind] = [.neutral, .auto, .portrait, .landscape]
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
    @Published private(set) var thumbnails: [FilterKind: UIImage] = [:]
    @Published private(set) var saveState: SaveState = .idle

    @Published var selection: FilterKind {
        didSet {
            guard selection != oldValue else { return }
            renderPreview(debounced: false)
        }
    }

    @Published var intensity: Double = 1 {
        didSet {
            guard abs(intensity - oldValue) > 0.0001 else { return }
            renderPreview(debounced: true)
        }
    }

    private let photoLibrarySaver: PhotoLibrarySaver
    private let service = PhotoFilterService()
    private var source: PhotoFilterService.Source?
    /// 满强度方案，按风格缓存；强度滑杆只缩放它，不重算场景。
    private var basePlans: [FilterKind: FilterPlan] = [:]
    private var previewTask: Task<Void, Never>?

    init(permissionGate: PermissionGate) {
        self.photoLibrarySaver = PhotoLibrarySaver(permissionGate: permissionGate)
        self.selection = AppConfiguration.Filter.defaultSelection
    }

    // MARK: - 派生状态

    var isNeutralSelection: Bool { selection == .neutral }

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

    func displayName(for kind: FilterKind) -> String {
        kind == .neutral ? L10n.text("filter.original") : L10n.text(kind.localizedNameKey)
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

        var plans: [FilterKind: FilterPlan] = [:]
        for kind in PhotoFilterCatalog.stripKinds {
            plans[kind] = service.makePlan(kind: kind, signals: signals)
        }
        basePlans = plans

        // 缩略图与原图预览一次算完，之后切风格只重渲主预览。
        let assets = await Task.detached(priority: .userInitiated) {
            () -> (thumbs: [FilterKind: UIImage], original: UIImage?) in
            var thumbs: [FilterKind: UIImage] = [:]
            for kind in PhotoFilterCatalog.stripKinds {
                guard let plan = plans[kind] else { continue }
                thumbs[kind] = try? service.thumbnail(source: source, plan: plan)
            }
            return (thumbs, try? service.originalImage(source: source))
        }.value

        thumbnails = assets.thumbs
        originalImage = assets.original
        phase = .ready
        renderPreview(debounced: false)
    }

    /// 载入失败后由页面回报（选图成功但取不到数据）。
    func reportLoadFailure() {
        phase = .failed(L10n.text("filter.editor.loadFailed"))
    }

    // MARK: - 预览

    func select(_ kind: FilterKind) {
        selection = kind
    }

    /// 当前风格 + 当前强度的最终方案。
    func resolvedPlan(for kind: FilterKind) -> FilterPlan {
        let base = basePlans[kind] ?? FilterPlan.none
        return service.plan(base, intensity: intensity)
    }

    private func renderPreview(debounced: Bool) {
        previewTask?.cancel()
        guard let source else { return }

        let service = self.service
        let plan = resolvedPlan(for: selection)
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
        let plan = resolvedPlan(for: selection)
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
