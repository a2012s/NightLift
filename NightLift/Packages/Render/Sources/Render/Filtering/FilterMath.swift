import CoreImage
import Foundation

/// 滤镜阶段的公共合成助手。
///
/// 三条铁律（任何新增 stage 都必须遵守）：
/// 1. 相减/模糊一律 `clampedToExtent()` + `cropped(to:)`，否则 extent 无限扩张
///    并在四边留下环形伪影；
/// 2. 线性缩放一律 `CIColorMatrix`，**不要**用 `CIColorControls(inputContrast:)`
///    ——后者是绕 0.5 中灰的非线性拉伸，会把 detail≈0 的区域拉成 0.5 灰；
/// 3. CI 的 subtract 会连 alpha 一起减（1−1=0），相减结果必须先恢复 alpha=1
///    再参与后续 compositing，否则加权混合会整体变暗。
enum FilterMath {

    /// 把 alpha 强制置 1（RGB 不动）。
    static func restoreAlpha(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])
    }

    /// 按 RGB 线性缩放（等价于逐通道乘法，不动 alpha）。
    static func linearGain(_ image: CIImage, gain: CGFloat) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ])
    }

    /// 掩码加权混合：`result = original + (target − original) × mask`。
    static func blend(
        original: CIImage,
        target: CIImage,
        mask: CIImage,
        extent: CGRect
    ) -> CIImage {
        let diff = restoreAlpha(
            target.applyingFilter("CISubtractBlendMode", parameters: [
                "inputBackgroundImage": original
            ])
        )
        let weighted = diff.applyingFilter("CIMultiplyCompositing", parameters: [
            "inputBackgroundImage": mask
        ])
        return weighted
            .applyingFilter("CIAdditionCompositing", parameters: [
                "inputBackgroundImage": original
            ])
            .cropped(to: extent)
    }

    /// 长边像素长度。
    static func longEdge(of extent: CGRect) -> Double {
        Double(max(extent.width, extent.height))
    }
}
