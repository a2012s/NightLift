import Core
import CoreImage
import XCTest

@testable import Render

/// 双极性 detail 的自检。
///
/// 背景：`CISubtractBlendMode` 实测语义是 `background − source`（与注释假设相反），
/// 且结果被钳到 [0, 1]，三处 `image − base` 的 detail 全被削成只剩正半轴。
/// 换用 `CIAdditionCompositing` 拼负数会踩另一个坑：alpha 被加成 2，
/// 后续任何 `CIColorMatrix`（unpremultiplied 空间）都会把 RGB 除以累积 alpha，
/// 整张按比例变暗。因此 detail 统一走 `CIColorKernel`，这组测试锁死：
/// 1. 求差方向是 `local − base`，负半轴必须保留；
/// 2. `gain = 0`（clarity 关、磨皮 `keepDetail = 1`）逐像素还原原图；
/// 3. `clarity` 只提升局部反差、不整体抬亮；
/// 4. 掩码混合在 `mask = 0 / 1` 两端分别等于 `original` / `target`。
final class FilterMathTests: XCTestCase {

    /// workingColorSpace 置空，避免色彩管理把断言值搬走（与探针同一套设置）。
    private let context = CIContext(options: [.workingColorSpace: NSNull()])

    private let side: CGFloat = 64

    // MARK: - detail 符号

    func testAmplifyDetailKeepsNegativeBranch() throws {
        // 正向：0.5 + (0.5 − 0.4) × 1 = 0.6 → 153
        let positive = try firstChannel(FilterMath.amplifyDetail(local: gray(0.5), base: gray(0.4), gain: 1))
        XCTAssertEqual(positive, 153, accuracy: 2, "求差方向必须是 local − base")

        // 负向：0.4 + (0.4 − 0.5) × 1 = 0.3 → 77；若负半轴被钳成 0 则得 102（= 0.4）
        let negative = try firstChannel(FilterMath.amplifyDetail(local: gray(0.4), base: gray(0.5), gain: 1))
        XCTAssertEqual(negative, 77, accuracy: 2, "负半轴被钳掉时 detail 只剩正半轴")
    }

    func testAmplifyDetailZeroGainIsIdentity() throws {
        let image = try checkerboard(cell: 4, dark: 0.2, light: 0.8)
        let base = blurred(image, radius: 6)

        let output = FilterMath.amplifyDetail(local: image, base: base, gain: 0)
        XCTAssertLessThanOrEqual(try maxAbsDiff(image, output), 1, "gain = 0 必须等价原图")
    }

    func testSmoothingEndsAreIdentityAndBase() throws {
        let image = try checkerboard(cell: 4, dark: 0.2, light: 0.8)
        let base = blurred(image, radius: 6)

        // keepDetail = 1 → gain = 0，磨皮恒等路径必须逐像素还原原图。
        let kept = FilterMath.amplifyDetail(local: image, base: base, gain: 1 - 1)
        XCTAssertLessThanOrEqual(try maxAbsDiff(image, kept), 1, "keepDetail = 1 必须等价原图")

        // keepDetail = 0 → gain = −1，退化为纯 base（真·完全平滑，而不是抬亮）。
        let fully = FilterMath.amplifyDetail(local: image, base: base, gain: 0 - 1)
        XCTAssertLessThanOrEqual(try maxAbsDiff(base, fully), 1, "keepDetail = 0 应退化为 base")
    }

    // MARK: - 掩码混合

    func testBlendHonoursMaskEnds() throws {
        let original = try checkerboard(cell: 8, dark: 0.2, light: 0.8)
        let target = gray(0.6, extent: original.extent)
        let white = gray(1, extent: original.extent)
        let black = gray(0, extent: original.extent)

        let onTarget = FilterMath.blend(original: original, target: target, mask: white, extent: original.extent)
        XCTAssertLessThanOrEqual(try maxAbsDiff(onTarget, target), 2, "mask = 1 时结果应等于 target")

        let onOriginal = FilterMath.blend(original: original, target: target, mask: black, extent: original.extent)
        XCTAssertLessThanOrEqual(try maxAbsDiff(onOriginal, original), 2, "mask = 0 时结果应等于 original")
    }

    // MARK: - clarity 端到端

    func testClarityKeepsMeanAndRaisesContrast() throws {
        // 竖条纹理，条宽远小于 blur 半径，保证 blur ≈ 局部均值、detail 双极性对称。
        let image = try stripes(period: 16, dark: 0.20, light: 0.80)
        let recipe = LandscapeRecipe(
            clarityAmount: 0.22,
            clarityRadiusRatio: 0.09,
            hueSaturationAmount: 0,
            hueBands: [],
            vignetteIntensity: 0,
            vignetteRadius: 1,
            dehazeAmount: 0
        )

        let before = try grayStats(image)
        let after = try grayStats(LandscapeFilterStage.apply(to: image, recipe: recipe))

        XCTAssertEqual(after.mean, before.mean, accuracy: 0.01, "USM 不得整体抬亮/压暗（正半轴钳制会抬灰）")
        XCTAssertGreaterThan(after.range, before.range, "clarity 应提升局部反差")
    }

    func testClarityZeroIsIdentity() throws {
        let image = try checkerboard(cell: 4, dark: 0.2, light: 0.8)
        let recipe = LandscapeRecipe(
            clarityAmount: 0,
            clarityRadiusRatio: 0.09,
            hueSaturationAmount: 0,
            hueBands: [],
            vignetteIntensity: 0,
            vignetteRadius: 1,
            dehazeAmount: 0
        )

        let output = LandscapeFilterStage.apply(to: image, recipe: recipe)
        XCTAssertLessThanOrEqual(try maxAbsDiff(image, output), 1, "clarityAmount = 0 应保持原图")
    }

    // MARK: - 构图

    private var extent: CGRect { CGRect(x: 0, y: 0, width: side, height: side) }

    private func gray(_ value: Double, extent: CGRect? = nil) -> CIImage {
        CIImage(color: CIColor(red: CGFloat(value), green: CGFloat(value), blue: CGFloat(value), alpha: 1))
            .cropped(to: extent ?? self.extent)
    }

    private func blurred(_ image: CIImage, radius: Double) -> CIImage {
        image
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": CGFloat(radius)])
            .cropped(to: image.extent)
    }

    private func checkerboard(cell: Int, dark: Double, light: Double) throws -> CIImage {
        try bitmap { x, y in
            ((x / cell) + (y / cell)).isMultiple(of: 2) ? light : dark
        }
    }

    private func stripes(period: Int, dark: Double, light: Double) throws -> CIImage {
        try bitmap { x, _ in (x / (period / 2)).isMultiple(of: 2) ? light : dark }
    }

    private func bitmap(_ value: (Int, Int) -> Double) throws -> CIImage {
        let width = Int(side), height = Int(side)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let level = UInt8((min(max(value(x, y), 0), 1) * 255).rounded())
                let index = (y * width + x) * 4
                bytes[index] = level
                bytes[index + 1] = level
                bytes[index + 2] = level
                bytes[index + 3] = 255
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        return CIImage(cgImage: cgImage)
    }

    // MARK: - 采样

    private func pixels(_ image: CIImage) throws -> [UInt8] {
        let bounds = image.extent.integral
        let width = Int(bounds.width), height = Int(bounds.height)
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        context.render(
            image,
            toBitmap: &buffer,
            rowBytes: width * 4,
            bounds: bounds,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return buffer
    }

    private func firstChannel(_ image: CIImage) throws -> Double {
        Double(try pixels(image)[0])
    }

    private func maxAbsDiff(_ lhs: CIImage, _ rhs: CIImage) throws -> Int {
        let a = try pixels(lhs), b = try pixels(rhs)
        guard a.count == b.count else { return 255 }
        var peak = 0
        for index in stride(from: 0, to: a.count, by: 4) {
            peak = max(peak, abs(Int(a[index]) - Int(b[index])))
        }
        return peak
    }

    private func grayStats(_ image: CIImage) throws -> (mean: Double, range: Double) {
        let buffer = try pixels(image)
        var sum = 0.0, low = 255, high = 0
        var count = 0
        for index in stride(from: 0, to: buffer.count, by: 4) {
            let value = Int(buffer[index])
            sum += Double(value)
            low = min(low, value)
            high = max(high, value)
            count += 1
        }
        guard count > 0 else { return (0, 0) }
        return (sum / Double(count) / 255, Double(high - low) / 255)
    }
}
