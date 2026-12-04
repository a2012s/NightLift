import Core
import CoreImage
import Foundation

/// 人像滤镜阶段（TR-3.5.29 / TR-3.5.30）。
///
/// 顺序：掩码磨皮 → 掩码提亮 → 掩码饱和。三步共用同一张羽化掩码，
/// 全部只作用在亮度/局部对比上，不动色度（避免肤色被拉偏）。
///
/// 门槛：`CIContext` 必须跑默认的 `RGBAh` 中间域——磨皮依赖「detail 负半轴」，
/// 一旦 workingFormat 改成 8 位，磨皮会静默退化为「只加不减」。改动前请看
/// `OutputService` 的 context 构造与本文档 §10.6。
public enum PortraitFilterStage {

    /// 应用人像阶段。kernel 不可用时返回原图（等价 neutral）。
    public static func apply(to image: CIImage, recipe: PortraitRecipe) -> CIImage {
        guard recipe.skinMaskEnabled else { return image }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }
        guard let mask = SkinMaskKernel.featheredMask(for: image) else { return image }

        var output = image

        if recipe.smoothingRadiusRatio > 0, recipe.smoothingKeepDetail < 0.999 {
            output = smoothed(image: output, mask: mask, recipe: recipe, extent: extent)
        }
        if recipe.faceLiftEV > 0.001 {
            output = lifted(image: output, mask: mask, ev: recipe.faceLiftEV, extent: extent)
        }
        if recipe.vibranceBoost > 0.001 {
            output = boostedSaturation(
                image: output,
                mask: mask,
                amount: recipe.vibranceBoost,
                extent: extent
            )
        }

        return output.cropped(to: extent)
    }

    // MARK: - 磨皮

    /// 高频保留 + 低频平滑。
    ///
    /// `base` 是大半径高斯；`detail = image − base` 是双极性信号，按 `keepDetail`
    /// **线性**缩放后加回。`keepDetail = 1` 时与原图等价。
    private static func smoothed(
        image: CIImage,
        mask: CIImage,
        recipe: PortraitRecipe,
        extent: CGRect
    ) -> CIImage {
        let radius = max(
            recipe.smoothingRadiusRatio * FilterMath.longEdge(of: extent),
            AppConfiguration.Filter.maskMinimumRadiusPixels
        )

        let base = image
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": CGFloat(radius)])
            .cropped(to: extent)

        let keep = CGFloat(min(max(recipe.smoothingKeepDetail, 0), 1))
        // `base + keep × (image − base)`，等价于 `image + (keep − 1) × (image − base)`：
        // detail 双极性，`keep = 1` 时逐像素还原原图，`keep = 0` 时退化为纯 `base`。
        let smoothed = FilterMath.amplifyDetail(local: image, base: base, gain: keep - 1)

        return FilterMath.blend(
            original: image,
            target: smoothed,
            mask: mask,
            extent: extent
        )
    }

    // MARK: - 提亮

    private static func lifted(
        image: CIImage,
        mask: CIImage,
        ev: Double,
        extent: CGRect
    ) -> CIImage {
        let gain = CGFloat(pow(2.0, min(max(ev, 0), 1)))
        let lifted = FilterMath.linearGain(image, gain: gain).cropped(to: extent)
        return FilterMath.blend(original: image, target: lifted, mask: mask, extent: extent)
    }

    // MARK: - 饱和

    private static func boostedSaturation(
        image: CIImage,
        mask: CIImage,
        amount: Double,
        extent: CGRect
    ) -> CIImage {
        let boosted = image
            .applyingFilter("CIVibrance", parameters: [
                "inputAmount": CGFloat(min(max(amount, 0), 1))
            ])
            .cropped(to: extent)
        return FilterMath.blend(original: image, target: boosted, mask: mask, extent: extent)
    }
}
