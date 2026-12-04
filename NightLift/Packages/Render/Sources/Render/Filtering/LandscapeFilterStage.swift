import Core
import CoreImage
import Foundation

/// 风景滤镜阶段（TR-3.5.30 / TR-3.5.31）。
///
/// 顺序：Clarity（双半径 USM）→ 蓝/绿分离饱和；暗角由 `applyVignette` 单独提供，
/// 因为它必须落在**锐化之后、最终 clamp 之前**，不能和上面两步挤在一起。
///
/// 去雾（P2）未实现：`dehazeAmount` 默认 0，且 Builder 只在白天低 ISO 放行；
/// 真正接入时按文档 §5.4 处理，不要直接套用夜景链路。
public enum LandscapeFilterStage {

    /// 通透 + 色相分离饱和（不含暗角）。
    public static func apply(to image: CIImage, recipe: LandscapeRecipe) -> CIImage {
        var output = image
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }

        if recipe.clarityAmount > 0.001, recipe.clarityRadiusRatio > 0 {
            output = clarity(image: output, recipe: recipe, extent: extent)
        }
        if recipe.hueSaturationAmount > 0.001, !recipe.hueBands.isEmpty {
            output = hueSelectiveSaturation(image: output, recipe: recipe, extent: extent)
        }

        return output.cropped(to: extent)
    }

    /// 暗角：必须在锐化之后、最终 `CIColorClamp` 之前。
    public static func applyVignette(to image: CIImage, recipe: LandscapeRecipe) -> CIImage {
        guard recipe.vignetteIntensity > 0.001 else { return image }
        return vignette(image: image, recipe: recipe, extent: image.extent)
    }

    // MARK: - Clarity

    /// 中低频局部对比：大半径 USM。
    ///
    /// 与 `CISharpenLuminance`（半径 1.1 px）互补：这里管「厚度」，锐化管「边缘」。
    private static func clarity(
        image: CIImage,
        recipe: LandscapeRecipe,
        extent: CGRect
    ) -> CIImage {
        let radius = max(
            recipe.clarityRadiusRatio * FilterMath.longEdge(of: extent),
            AppConfiguration.Filter.maskMinimumRadiusPixels
        )

        let base = image
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": CGFloat(radius)])
            .cropped(to: extent)

        let mid = FilterMath.restoreAlpha(
            image.applyingFilter("CISubtractBlendMode", parameters: [
                "inputBackgroundImage": base
            ])
        )
        let boosted = FilterMath.linearGain(mid, gain: CGFloat(recipe.clarityAmount))

        return boosted
            .applyingFilter("CIAdditionCompositing", parameters: [
                "inputBackgroundImage": image
            ])
            .cropped(to: extent)
    }

    // MARK: - 色相分离饱和

    private static func hueSelectiveSaturation(
        image: CIImage,
        recipe: LandscapeRecipe,
        extent: CGRect
    ) -> CIImage {
        guard let mask = HueMaskKernel.mask(for: image, bands: recipe.hueBands) else {
            return image
        }
        let boosted = image
            .applyingFilter("CIVibrance", parameters: [
                "inputAmount": CGFloat(min(max(recipe.hueSaturationAmount, 0), 1))
            ])
            .cropped(to: extent)
        return FilterMath.blend(
            original: image,
            target: boosted,
            mask: mask,
            extent: extent
        )
    }

    // MARK: - 暗角

    private static func vignette(
        image: CIImage,
        recipe: LandscapeRecipe,
        extent: CGRect
    ) -> CIImage {
        image
            .applyingFilter("CIVignette", parameters: [
                "inputIntensity": CGFloat(min(max(recipe.vignetteIntensity, 0), 1)),
                "inputRadius": CGFloat(min(max(recipe.vignetteRadius, 0), 2))
            ])
            .cropped(to: extent)
    }
}
