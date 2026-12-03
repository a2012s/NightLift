import AVFoundation
import SwiftUI
import UIKit

/// 持有当前预览层引用，供镜头切换时抓取过渡快照（TR-4.8.1 第 1 步）。
@MainActor
final class PreviewLayerStore {
    weak var previewLayer: AVCaptureVideoPreviewLayer?

    /// 尽力抓取当前预览画面。
    func snapshot() -> UIImage? {
        guard let layer = previewLayer,
              layer.bounds.width > 0,
              layer.bounds.height > 0 else {
            return nil
        }
        let renderer = UIGraphicsImageRenderer(bounds: layer.bounds)
        return renderer.image { context in
            layer.render(in: context.cgContext)
        }
    }
}

/// 取景器：包装 `AVCaptureVideoPreviewLayer`（TR-3.7.4）。
struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let isMirrored: Bool
    let store: PreviewLayerStore

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        applyMirroring(to: view.previewLayer)
        store.previewLayer = view.previewLayer
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.previewLayer.videoGravity = .resizeAspectFill
        applyMirroring(to: uiView.previewLayer)
        store.previewLayer = uiView.previewLayer
    }

    /// 前置预览水平镜像（FR-2.1.4）。
    private func applyMirroring(to layer: AVCaptureVideoPreviewLayer) {
        guard let connection = layer.connection,
              connection.isVideoMirroringSupported else {
            return
        }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = isMirrored
    }
}

/// 以 `AVCaptureVideoPreviewLayer` 作为自身 layer 的容器视图。
final class PreviewContainerView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        guard let layer = layer as? AVCaptureVideoPreviewLayer else {
            preconditionFailure("PreviewContainerView layer 类型错误")
        }
        return layer
    }
}
