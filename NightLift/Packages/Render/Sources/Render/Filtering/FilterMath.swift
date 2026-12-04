import CoreImage
import Foundation

/// 滤镜阶段的公共合成助手。
///
/// 四条铁律（任何新增 stage 都必须遵守）：
/// 1. 模糊/相减一律 `clampedToExtent()` + `cropped(to:)`，否则 extent 无限扩张
///    并在四边留下环形伪影；
/// 2. 线性缩放一律 `CIColorMatrix`，**不要**用 `CIColorControls(inputContrast:)`
///    ——后者是绕 0.5 中灰的非线性拉伸，会把 detail≈0 的区域拉成 0.5 灰；
/// 3. **双极性求差（`image − base`）一律走 `CIColorKernel`**，既不要用
///    `CISubtractBlendMode`，也不要用 `CIAdditionCompositing` 拼 `a + b×(−1)`：
///    - `CISubtractBlendMode` 实测语义是 `background − source`（与直觉相反），
///      且结果被钳到 [0, 1]，负半轴直接丢；
///    - `CIAdditionCompositing` 会把两路 alpha 相加（1+1=2），而 `CIColorMatrix`
///      在 unpremultiplied 空间工作，之后任何一次矩阵运算都会把 RGB 除以累积
///      alpha——实测 0.6 掉成 0.3，整张按比例变暗；
///    - kernel 的输入输出都是 unpremultiplied、alpha 显式写 1，两类坑一起消失；
/// 4. detail 只剩正半轴时，USM 会退化成单向抬亮（整张发灰蒙层），
///    磨皮会越磨越亮并出光晕，掩码加权混合会从「加」变成「减」。
enum FilterMath {

    // MARK: - 双极性 detail

    /// `local + (local − base) × gain`
    private static let amplifySource = """
    kernel vec4 nightliftDetailAmplify(__sample local, __sample base, float gain) {
        vec3 detail = local.rgb - base.rgb;
        return vec4(local.rgb + detail * gain, 1.0);
    }
    """

    /// `original + (target − original) × mask`
    private static let blendSource = """
    kernel vec4 nightliftMaskBlend(__sample original, __sample target, __sample mask) {
        vec3 delta = target.rgb - original.rgb;
        float weight = clamp(mask.r, 0.0, 1.0);
        return vec4(original.rgb + delta * weight, 1.0);
    }
    """

    /// 运行时编译（本机无 Metal Toolchain，无法离线编译 metallib），执行后端仍是 Metal。
    private static let amplifyKernel = CIColorKernel(source: amplifySource)
    private static let blendKernel = CIColorKernel(source: blendSource)

    /// 双极性 detail 缩放：`local + (local − base) × gain`。
    ///
    /// - `gain > 0`：放大局部反差（clarity）；
    /// - `gain = 0`：逐像素等于 `local`（恒等路径）；
    /// - `gain < 0`：抑制高频（磨皮用 `gain = keepDetail − 1`，`keepDetail = 0` 时退化为 `base`）。
    ///
    /// kernel 不可用时返回 `local`（等价 neutral，不做事也不出错）。
    static func amplifyDetail(local: CIImage, base: CIImage, gain: CGFloat) -> CIImage {
        guard let amplifyKernel else { return local }
        return amplifyKernel.apply(extent: local.extent, arguments: [local, base, gain]) ?? local
    }

    /// 掩码加权混合：`original + (target − original) × mask`。
    static func blend(
        original: CIImage,
        target: CIImage,
        mask: CIImage,
        extent: CGRect
    ) -> CIImage {
        guard let blendKernel else { return original }
        let output = blendKernel.apply(extent: extent, arguments: [original, target, mask])
        return (output ?? original).cropped(to: extent)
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

    /// 长边像素长度。
    static func longEdge(of extent: CGRect) -> Double {
        Double(max(extent.width, extent.height))
    }
}
