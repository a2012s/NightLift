import AVFoundation
import Photos
import SwiftUI

/// 相机 / 相册权限状态封装（2.6.2 / 2.6.3 / TR-4.9.2）。
///
/// 所有相机与相册操作前必须经此校验；权限状态变化由调用方在
/// `scenePhase == .active` 时调用 `refresh()` 重新读取（FR-2.6.2）。
@MainActor
final class PermissionGate: ObservableObject {

    enum CameraPermission: String, Sendable, Equatable {
        case notDetermined
        case authorized
        case denied
        case restricted
    }

    enum PhotoAddPermission: String, Sendable, Equatable {
        case notDetermined
        case authorized
        case denied
        case restricted
    }

    @Published private(set) var cameraPermission: CameraPermission
    @Published private(set) var photoAddPermission: PhotoAddPermission

    init() {
        cameraPermission = Self.currentCameraPermission()
        photoAddPermission = Self.currentPhotoAddPermission()
    }

    /// 重新读取两项权限状态；从系统设置返回前台时调用。
    func refresh() {
        cameraPermission = Self.currentCameraPermission()
        photoAddPermission = Self.currentPhotoAddPermission()
    }

    /// 首次进入拍摄页时请求相机权限（FR-2.6.1：仅此一项）。
    @discardableResult
    func requestCameraAccessIfNeeded() async -> CameraPermission {
        guard cameraPermission == .notDetermined else { return cameraPermission }
        _ = await AVCaptureDevice.requestAccess(for: .video)
        cameraPermission = Self.currentCameraPermission()
        return cameraPermission
    }

    /// 首次点击保存时请求相册写入权限（addOnly，不申请读取）。
    @discardableResult
    func requestPhotoAddAccessIfNeeded() async -> PhotoAddPermission {
        guard photoAddPermission == .notDetermined else { return photoAddPermission }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        photoAddPermission = Self.mapPhotoAdd(status)
        return photoAddPermission
    }

    // MARK: - 状态映射

    private static func currentCameraPermission() -> CameraPermission {
        mapCamera(AVCaptureDevice.authorizationStatus(for: .video))
    }

    private static func currentPhotoAddPermission() -> PhotoAddPermission {
        mapPhotoAdd(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    private static func mapCamera(_ status: AVAuthorizationStatus) -> CameraPermission {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapPhotoAdd(_ status: PHAuthorizationStatus) -> PhotoAddPermission {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized, .limited: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }
}
