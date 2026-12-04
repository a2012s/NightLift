import Core
import CoreImage
import Foundation

/// 肤色掩码（TR-3.5.29）。
///
/// 输出单通道灰度掩码：1 = 肤色，0 = 非肤色，边界按 `skinMaskSoftEdge` 线性过渡。
/// 判据在 YCrCb **0…255 域**上做——CI kernel 的 `__sample` 是 0…1，必须先 ×255
/// 才能和 BT.601 常量比较（这是最容易写错的一处）。
///
/// 走 `CIColorKernel` 运行时编译，与 `OrderedDither` 相同的理由：本机无 Metal
/// Toolchain，无法离线编译 metallib；执行后端仍然是 Metal。
public enum SkinMaskKernel {

    private static let source = """
    kernel vec4 nightliftSkinMask(__sample s,
                                  float cbLow, float cbHigh,
                                  float crLow, float crHigh,
                                  float lumaLow, float lumaHigh,
                                  float soft) {
        float r = s.r * 255.0;
        float g = s.g * 255.0;
        float b = s.b * 255.0;

        float luma = 0.299 * r + 0.587 * g + 0.114 * b;
        float cb = 128.0 - 0.168736 * r - 0.331264 * g + 0.5 * b;
        float cr = 128.0 + 0.5 * r - 0.418688 * g - 0.081312 * b;

        float width = max(soft, 0.001);

        float cbA = clamp((cb - (cbLow - width)) / (2.0 * width), 0.0, 1.0);
        float cbB = clamp(((cbHigh + width) - cb) / (2.0 * width), 0.0, 1.0);
        float mCb = min(cbA, cbB);

        float crA = clamp((cr - (crLow - width)) / (2.0 * width), 0.0, 1.0);
        float crB = clamp(((crHigh + width) - cr) / (2.0 * width), 0.0, 1.0);
        float mCr = min(crA, crB);

        float lumaA = clamp((luma - (lumaLow - width)) / (2.0 * width), 0.0, 1.0);
        float lumaB = clamp(((lumaHigh + width) - luma) / (2.0 * width), 0.0, 1.0);
        float mLuma = min(lumaA, lumaB);

        float mask = mCb * mCr * mLuma;
        return vec4(mask, mask, mask, 1.0);
    }
    """

    private static let kernel: CIColorKernel? = CIColorKernel(source: source)

    /// 当前环境是否能编译该 kernel（编译失败时上层整体降级）。
    public static var isAvailable: Bool { kernel != nil }

    /// 生成肤色掩码；kernel 不可用或输入非法时返回 nil。
    public static func mask(for image: CIImage) -> CIImage? {
        guard let kernel else { return nil }
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let cb = AppConfiguration.Filter.skinCbRange
        let cr = AppConfiguration.Filter.skinCrRange
        let lumaLow = AppConfiguration.Filter.skinLumaMin * 255
        let lumaHigh = AppConfiguration.Filter.skinLumaMax * 255
        let soft = AppConfiguration.Filter.skinMaskSoftEdge

        return kernel.apply(
            extent: extent,
            roiCallback: { _, rect in rect },
            arguments: [
                image,
                NSNumber(value: cb.lowerBound),
                NSNumber(value: cb.upperBound),
                NSNumber(value: cr.lowerBound),
                NSNumber(value: cr.upperBound),
                NSNumber(value: lumaLow),
                NSNumber(value: lumaHigh),
                NSNumber(value: soft)
            ]
        )
    }

    /// 生成羽化后的掩码。羽化半径按长边比例换算，且有像素下限。
    public static func featheredMask(for image: CIImage) -> CIImage? {
        guard let raw = mask(for: image) else { return nil }
        let extent = image.extent
        let longEdge = Double(max(extent.width, extent.height))
        let radius = max(
            AppConfiguration.Filter.skinMaskFeatherRatio * longEdge,
            AppConfiguration.Filter.maskMinimumRadiusPixels
        )
        return raw
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [
                "inputRadius": CGFloat(radius)
            ])
            .cropped(to: extent)
    }
}
