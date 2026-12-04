import Core
import CoreImage
import Foundation

/// 色相带掩码（TR-3.5.31）。
///
/// 只给指定色相（蓝天 / 绿植）提饱和，避免全局 +S 把夜景霓虹一起拉串。
/// 权重 = 色相带权重 × 饱和度权重：灰 / 近灰像素（低饱和）不参与，
/// 否则墙面、路面会被误判成低饱和的天空蓝。
public enum HueMaskKernel {

    private static let source = """
    kernel vec4 nightliftHueMask(__sample s,
                                 float c0, float w0, float f0,
                                 float c1, float w1, float f1,
                                 float minSat,
                                 float featherSat) {
        float r = s.r;
        float g = s.g;
        float b = s.b;

        float maxc = max(max(r, g), b);
        float minc = min(min(r, g), b);
        float d = maxc - minc;

        float h = 0.0;
        if (d > 0.001) {
            if (maxc == r) {
                h = (g - b) / d;
            } else if (maxc == g) {
                h = (b - r) / d + 2.0;
            } else {
                h = (r - g) / d + 4.0;
            }
            h = h * 60.0;
            if (h < 0.0) {
                h = h + 360.0;
            }
        }

        float sat = 0.0;
        if (maxc > 0.001) {
            sat = d / maxc;
        }
        float fs = max(featherSat, 0.001);
        float satWeight = clamp((sat - minSat) / fs, 0.0, 1.0);

        float dist0 = abs(h - c0);
        if (dist0 > 180.0) {
            dist0 = 360.0 - dist0;
        }
        float inner0 = w0;
        float outer0 = w0 + f0;
        float weight0 = 0.0;
        if (dist0 <= inner0) {
            weight0 = 1.0;
        } else if (dist0 < outer0) {
            weight0 = (outer0 - dist0) / max(outer0 - inner0, 0.001);
        }

        float dist1 = abs(h - c1);
        if (dist1 > 180.0) {
            dist1 = 360.0 - dist1;
        }
        float inner1 = w1;
        float outer1 = w1 + f1;
        float weight1 = 0.0;
        if (dist1 <= inner1) {
            weight1 = 1.0;
        } else if (dist1 < outer1) {
            weight1 = (outer1 - dist1) / max(outer1 - inner1, 0.001);
        }

        float mask = max(weight0, weight1) * satWeight;
        return vec4(mask, mask, mask, 1.0);
    }
    """

    private static let kernel: CIColorKernel? = CIColorKernel(source: source)

    public static var isAvailable: Bool { kernel != nil }

    /// 最小饱和度：低于该值的像素不参与色相增强。
    public static let minimumSaturation: Double = 0.12
    /// 饱和度上升沿宽度。
    public static let saturationFeather: Double = 0.18

    /// 生成色相带掩码；kernel 不可用或没有有效色相带时返回 nil。
    public static func mask(for image: CIImage, bands: [HueBand]) -> CIImage? {
        guard let kernel, !bands.isEmpty else { return nil }
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let first = bands[0]
        let second = bands.count > 1 ? bands[1] : bands[0]

        return kernel.apply(
            extent: extent,
            roiCallback: { _, rect in rect },
            arguments: [
                image,
                NSNumber(value: first.centerDegrees),
                NSNumber(value: first.halfWidthDegrees),
                NSNumber(value: first.featherDegrees),
                NSNumber(value: second.centerDegrees),
                NSNumber(value: second.halfWidthDegrees),
                NSNumber(value: second.featherDegrees),
                NSNumber(value: minimumSaturation),
                NSNumber(value: saturationFeather)
            ]
        )
    }
}
