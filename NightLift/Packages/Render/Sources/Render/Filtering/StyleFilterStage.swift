import Core
import CoreImage
import Foundation

/// 具名风格滤镜阶段（TR-3.5.33）。
///
/// 输入的 `input` 已是显示域（sRGB 编码值，`0…1`），所以这里所有算子都按
/// 「视觉域」理解：`0.5` 就是中灰，而不是线性 18%。
///
/// 阶段顺序（每一步都有理由，不要随意合并）：
/// 1. **曝光**：先定亮度锚点，后面的曲线才在稳定的中灰上工作；
/// 2. **白平衡**：逐通道增益，暖调抬红压蓝，且三通道均值归一到 1，
///    不额外改变整体亮度；
/// 3. **影调曲线**：`FilterStyle.toneMapped` 采样出的 5 点喂给 `CIToneCurve`，
///    对比度 / 暗部 / 高光 / 中调 / 黑位全部由核心配方决定，渲染层不自己算形状；
/// 4. **饱和度**：先全局（`CIColorControls`），再轻饱和（`CIVibrance`）；
/// 5. **clarity**：大半径双极性 USM，只放大中低频反差；
/// 6. **色相带**：每个带各生成一张掩码，只改带内的饱和 / 亮度 / 色相。
///
/// 暗角单独走 `applyVignette`，因为它必须落在锐化之后、最终钳制之前。
public enum StyleFilterStage {

    /// 白平衡 / 影调 / 色彩 / 质感 / 色相带（不含暗角）。
    public static func apply(to image: CIImage, style: FilterStyle) -> CIImage {
        guard !style.isIdentity else { return image }
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return image }

        var output = image

        // 1. 曝光
        if abs(style.exposureEV) > 0.001 {
            output = output.applyingFilter("CIExposureAdjust", parameters: [
                "inputEV": CGFloat(style.exposureEV)
            ])
            .cropped(to: extent)
        }

        // 2. 白平衡
        if abs(style.temperature) > 0.001 || abs(style.tint) > 0.001 {
            output = whiteBalance(output, style: style, extent: extent)
        }

        // 3. 影调曲线
        if hasToneChange(style) {
            output = toneCurve(output, style: style, extent: extent)
        }

        // 4. 饱和度
        if abs(style.saturation) > 0.001 {
            output = output.applyingFilter("CIColorControls", parameters: [
                "inputSaturation": CGFloat(min(max(1 + style.saturation, 0), 2))
            ])
            .cropped(to: extent)
        }
        if abs(style.vibrance) > 0.001 {
            output = output.applyingFilter("CIVibrance", parameters: [
                "inputAmount": CGFloat(min(max(style.vibrance, -1), 1))
            ])
            .cropped(to: extent)
        }

        // 5. Clarity
        if style.clarity > 0.001, style.clarityRadiusRatio > 0 {
            output = clarity(image: output, style: style, extent: extent)
        }

        // 6. 色相带
        if style.needsHueStage {
            output = applyHueAdjustments(image: output, style: style, extent: extent)
        }

        return output.cropped(to: extent)
    }

    /// 暗角：必须在锐化之后、最终 `CIColorClamp` 之前。
    public static func applyVignette(to image: CIImage, style: FilterStyle) -> CIImage {
        guard style.vignetteIntensity > 0.001 else { return image }
        return image
            .applyingFilter("CIVignette", parameters: [
                "inputIntensity": CGFloat(min(max(style.vignetteIntensity, 0), 1)),
                "inputRadius": CGFloat(min(max(style.vignetteRadius, 0), 2))
            ])
            .cropped(to: image.extent)
    }

    // MARK: - 白平衡

    private static func whiteBalance(
        _ image: CIImage,
        style: FilterStyle,
        extent: CGRect
    ) -> CIImage {
        let gains = style.whiteBalanceGains
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(gains.red), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: CGFloat(gains.green), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(gains.blue), w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ])
        .cropped(to: extent)
    }

    // MARK: - 影调曲线

    private static func hasToneChange(_ style: FilterStyle) -> Bool {
        abs(style.contrast) > 0.001
            || abs(style.brightness) > 0.001
            || style.shadowLift > 0.001
            || style.highlightRecovery > 0.001
            || style.fade > 0.001
    }

    /// 用 `FilterStyle` 的 5 个采样点构造 `CIToneCurve`。
    ///
    /// 为什么不用 `CIColorControls(inputContrast:)`：那是绕 0.5 的线性斜率，
    /// 端点会被推出 `[0,1]` 后裁掉（高光死白、阴影死黑），做不出「抬黑位的胶片感」；
    /// 曲线方案能同时表达拉对比、抬暗部、压高光、抬黑位四件事，且单调可验收。
    private static func toneCurve(
        _ image: CIImage,
        style: FilterStyle,
        extent: CGRect
    ) -> CIImage {
        let points = style.toneCurveControlPoints
        guard points.count == 5 else { return image }
        return image.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: CGFloat(points[0].x), y: CGFloat(points[0].y)),
            "inputPoint1": CIVector(x: CGFloat(points[1].x), y: CGFloat(points[1].y)),
            "inputPoint2": CIVector(x: CGFloat(points[2].x), y: CGFloat(points[2].y)),
            "inputPoint3": CIVector(x: CGFloat(points[3].x), y: CGFloat(points[3].y)),
            "inputPoint4": CIVector(x: CGFloat(points[4].x), y: CGFloat(points[4].y))
        ])
        .cropped(to: extent)
    }

    // MARK: - Clarity

    private static func clarity(
        image: CIImage,
        style: FilterStyle,
        extent: CGRect
    ) -> CIImage {
        let radius = max(
            style.clarityRadiusRatio * FilterMath.longEdge(of: extent),
            AppConfiguration.Filter.maskMinimumRadiusPixels
        )
        let base = image
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": CGFloat(radius)])
            .cropped(to: extent)

        // `detail = image − base` 必须双极性，否则 USM 退化成单向抬亮。
        return FilterMath.amplifyDetail(
            local: image,
            base: base,
            gain: CGFloat(style.clarity)
        )
        .cropped(to: extent)
    }

    // MARK: - 色相带

    private static func applyHueAdjustments(
        image: CIImage,
        style: FilterStyle,
        extent: CGRect
    ) -> CIImage {
        guard HueMaskKernel.isAvailable else { return image }
        var output = image

        for adjustment in style.hueAdjustments where !adjustment.isIdentity {
            // 单带掩码：色相权重 × 饱和度权重，灰/近灰像素不参与。
            guard let mask = HueMaskKernel.mask(for: output, bands: [adjustment.hueBand]) else {
                continue
            }

            var target = output
            if abs(adjustment.saturation) > 0.001 {
                target = target.applyingFilter("CIColorControls", parameters: [
                    "inputSaturation": CGFloat(min(max(1 + adjustment.saturation, 0), 2))
                ])
            }
            if abs(adjustment.brightness) > 0.001 {
                target = FilterMath.linearGain(
                    target,
                    gain: CGFloat(min(max(1 + adjustment.brightness, 0), 2))
                )
            }
            if abs(adjustment.hueShiftDegrees) > 0.001 {
                target = target.applyingFilter("CIHueAdjust", parameters: [
                    "inputAngle": CGFloat(adjustment.hueShiftDegrees * Double.pi / 180)
                ])
            }
            target = target.cropped(to: extent)

            output = FilterMath.blend(
                original: output,
                target: target,
                mask: mask,
                extent: extent
            )
        }
        return output.cropped(to: extent)
    }
}
