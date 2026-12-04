import Core
import Foundation
import Photos
import UIKit

/// 相册保存与剪贴板兜底（2.6.3 / NFR-5.2.12 / NFR-5.2.13）。
///
/// - 仅在保存动作时请求 addOnly 权限，不影响成片查看（FR-2.6.3）；
/// - 同一结果页会话内同一张照片只写入一次（NFR-5.2.13）；
/// - 权限被拒时由结果页展示「前往设置」与「复制到剪贴板」备用方案。
///
/// 隔离说明：状态保留在 MainActor；`PHPhotoLibrary.performChanges` 的改动
/// 闭包由 Photos 提交到后台事务队列执行，因此写入动作抽到 `nonisolated`
/// 静态函数中构造，避免闭包携带 MainActor 隔离上下文——否则后台线程执行
/// 时会触发 Swift actor 隔离断言（EXC_BREAKPOINT / SIGTRAP）直接闪退。
@MainActor
final class PhotoLibrarySaver {

    private let permissionGate: PermissionGate
    private var savedSessionIDs: Set<UUID> = []
    private var didRecordPermissionDenial = false

    init(permissionGate: PermissionGate) {
        self.permissionGate = permissionGate
    }

    /// 保存到相册。重复保存同一会话直接返回。
    ///
    /// 传入 JPEG 数据而非 `UIImage`，以保留 EXIF/XMP 元数据（TR-3.6.4）。
    func save(jpegData: Data, filename: String, sessionID: UUID) async throws {
        guard !savedSessionIDs.contains(sessionID) else { return }

        let permission = await permissionGate.requestPhotoAddAccessIfNeeded()
        guard permission == .authorized else {
            // 记录一次相册写入权限拒绝（NFR-5.3.2），不重复计数。
            if !didRecordPermissionDenial {
                didRecordPermissionDenial = true
                DiagnosticsStore.shared.recordPermissionDenied(kind: "photoAdd")
            }
            throw NightError.photoLibraryPermissionDenied
        }

        // nonisolated 上下文：改动闭包只捕获局部 Sendable 值，不引用 self。
        try await Self.performPhotoWrite(jpegData: jpegData, filename: filename)

        savedSessionIDs.insert(sessionID)
    }

    /// 复制到系统剪贴板，作为相册权限被拒时的备用方案。
    @discardableResult
    func copyToClipboard(_ image: UIImage) -> Bool {
        UIPasteboard.general.image = image
        return UIPasteboard.general.image != nil
    }

    /// 结果页会话结束后调用，允许后续会话重新保存。
    func resetSession(_ sessionID: UUID) {
        savedSessionIDs.remove(sessionID)
    }

    private nonisolated static func performPhotoWrite(jpegData: Data, filename: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = filename
            request.addResource(with: .photo, data: jpegData, options: options)
        }
    }
}
