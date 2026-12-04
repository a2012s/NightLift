import Core
import CoreImage
import XCTest

@testable import Render

/// 具名风格滤镜（`StyleFilterStage`）的端到端自检。
///
/// 这组测试锁的是「风格朝向」而不是精确像素：参数将来会调，但
/// 「富士蓝要冷、桂花香要暖、清透浅灰要降饱和」这些方向不能反。
/// 反向就是滤镜做废了——用户点「富士蓝」看到的是暖调，比没效果更糟。
final class StyleFilterStageTests: XCTestCase {

    /// workingColorSpace 置空，避免色彩管理把断言值搬走（与 FilterMathTests 同一套设置）。
    private let context = CIContext(options: [.workingColorSpace: NSNull()])

    private let side = 64

    /// 六段竖条：天蓝 / 绿植 / 肤色 / 暖黄 / 品红 / 红，覆盖风景与人像配方
    /// 会动到的全部色相带（含「鲜花增色」要动的花色调）。
    private let patches: [(name: String, rgb: (Double, Double, Double))] = [
        ("sky", (0.30, 0.55, 0.92)),
        ("foliage", (0.25, 0.60, 0.25)),
        ("skin", (0.90, 0.72, 0.62)),
        ("gold", (0.85, 0.68, 0.20)),
        ("magenta", (0.85, 0.30, 0.70)),
        ("red", (0.90, 0.25, 0.30))
    ]
    private let skyBand = 0, foliageBand = 1, skinBand = 2, goldBand = 3
    private let magentaBand = 4, redBand = 5

    // MARK: - 恒等与可见性

    func testOffStyleIsIdentity() throws {
        let image = try patchImage()
        let output = StyleFilterStage.apply(to: image, style: .off)
        XCTAssertLessThanOrEqual(try maxAbsDiff(image, output), 1, "style = .off 必须逐像素等价原图")
    }

    func testEveryPresetChangesImage() throws {
        let image = try patchImage()
        for preset in FilterPresetCatalog.allPresets where !preset.isOriginal {
            let output = StyleFilterStage.apply(to: image, style: preset.style)
            XCTAssertGreaterThan(
                try maxAbsDiff(image, output),
                6,
                "滤镜「\(preset.id)」满强度必须看得出变化，否则等于没接上"
            )
        }
    }

    func testZeroIntensityReturnsOriginal() throws {
        let image = try patchImage()
        let preset = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.fuji-blue"))
        let output = StyleFilterStage.apply(to: image, style: preset.style.scaled(by: 0))
        XCTAssertLessThanOrEqual(try maxAbsDiff(image, output), 1, "强度 0 必须回到原图")
    }

    // MARK: - 风格朝向

    func testFujiBlueGoesCool() throws {
        let image = try patchImage()
        let preset = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.fuji-blue"))

        let before = try meanRGB(image)
        let after = try meanRGB(StyleFilterStage.apply(to: image, style: preset.style))

        // 绝对值不可比：影调曲线会把整张抬亮，红通道绝对值也可能升高。
        // 冷暖看的是蓝红比值——比的是「蓝相对红更强了没有」。
        XCTAssertGreaterThan(
            after.blue / after.red,
            before.blue / before.red * 1.02,
            "富士蓝必须整体偏冷（蓝红比上升）"
        )
    }

    func testOsmanthusGoesWarm() throws {
        let image = try patchImage()
        let preset = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.osmanthus"))

        let before = try meanRGB(image)
        let after = try meanRGB(StyleFilterStage.apply(to: image, style: preset.style))

        XCTAssertGreaterThan(after.red - after.blue, before.red - before.blue, "桂花香必须整体偏暖")
        XCTAssertGreaterThan(after.green, before.green, "暖金秋应抬起黄绿")
    }

    func testGrayClearDesaturates() throws {
        let image = try patchImage()
        let preset = try XCTUnwrap(FilterPresetCatalog.preset(id: "portrait.gray-clear"))

        let before = try meanChroma(image)
        let after = try meanChroma(StyleFilterStage.apply(to: image, style: preset.style))

        XCTAssertLessThan(after, before, "清透浅灰必须降饱和")
    }

    func testBloomKeepsGreensNeutralAndBoostsWarmHues() throws {
        let image = try patchImage()
        let preset = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.bloom"))
        let output = StyleFilterStage.apply(to: image, style: preset.style)

        let foliageGain = try chroma(in: output, band: foliageBand) - (try chroma(in: image, band: foliageBand))
        let magentaGain = try chroma(in: output, band: magentaBand) - (try chroma(in: image, band: magentaBand))
        let redGain = try chroma(in: output, band: redBand) - (try chroma(in: image, band: redBand))

        XCTAssertGreaterThan(magentaGain, 0.10, "鲜花增色必须把品红花色推艳")
        XCTAssertGreaterThan(redGain, 0.08, "鲜花增色必须把红花色推艳")
        XCTAssertLessThan(foliageGain, 0.10, "绿叶不应跟着一起加饱和，否则整张发脏")
        XCTAssertGreaterThan(magentaGain - foliageGain, 0.08, "花色与绿叶的增益必须拉开差距")
    }

    func testHDClearRaisesLocalContrastWithoutShiftingMean() throws {
        let stripes = try stripeImage(period: 16, dark: 0.22, light: 0.78)
        let preset = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.hd-clear"))

        let before = try lumaStats(stripes)
        let after = try lumaStats(StyleFilterStage.apply(to: stripes, style: preset.style))

        XCTAssertGreaterThan(after.range, before.range + 0.02, "高清透必须提升局部反差")
        XCTAssertEqual(after.mean, before.mean, accuracy: 0.03, "clarity 不应整体抬亮/压暗")
    }

    func testWarmPresetDoesNotClipGoldBand() throws {
        let image = try patchImage()
        let preset = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.osmanthus"))
        let output = StyleFilterStage.apply(to: image, style: preset.style)

        XCTAssertLessThan(
            try chroma(in: output, band: goldBand),
            0.99,
            "桂花香不能把暖金色块推到剪贴（剪贴后阶调全丢）"
        )
        let before = try meanRGB(image)
        let after = try meanRGB(output)
        XCTAssertGreaterThan(after.red - after.blue, before.red - before.blue, "桂花香整体应更暖")
    }

    func testPresetsAreVisuallyDistinct() throws {
        let image = try patchImage()
        let nature = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.nature"))
        let sunny = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.sunny"))

        let a = StyleFilterStage.apply(to: image, style: nature.style)
        let b = StyleFilterStage.apply(to: image, style: sunny.style)

        XCTAssertGreaterThan(try maxAbsDiff(a, b), 3, "同分类下不同滤镜必须能看出来不一样")
    }

    // MARK: - 构图

    private var extent: CGRect { CGRect(x: 0, y: 0, width: side, height: side) }

    private func patchImage() throws -> CIImage {
        try bitmap { x, _ in
            let index = min(x / (side / self.patches.count), self.patches.count - 1)
            let rgb = self.patches[index].rgb
            return (rgb.0, rgb.1, rgb.2)
        }
    }

    private func stripeImage(period: Int, dark: Double, light: Double) throws -> CIImage {
        try bitmap { x, _ in
            let level = (x / (period / 2)).isMultiple(of: 2) ? light : dark
            return (level, level, level)
        }
    }

    private func bitmap(_ value: (Int, Int) -> (Double, Double, Double)) throws -> CIImage {
        let width = side, height = side
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let rgb = value(x, y)
                let index = (y * width + x) * 4
                bytes[index] = UInt8((min(max(rgb.0, 0), 1) * 255).rounded())
                bytes[index + 1] = UInt8((min(max(rgb.1, 0), 1) * 255).rounded())
                bytes[index + 2] = UInt8((min(max(rgb.2, 0), 1) * 255).rounded())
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

    private func maxAbsDiff(_ lhs: CIImage, _ rhs: CIImage) throws -> Int {
        let a = try pixels(lhs), b = try pixels(rhs)
        guard a.count == b.count else { return 255 }
        var peak = 0
        for index in stride(from: 0, to: a.count, by: 4) {
            for channel in 0..<3 {
                peak = max(peak, abs(Int(a[index + channel]) - Int(b[index + channel])))
            }
        }
        return peak
    }

    private func meanRGB(_ image: CIImage) throws -> (red: Double, green: Double, blue: Double) {
        let buffer = try pixels(image)
        var r = 0.0, g = 0.0, b = 0.0
        var count = 0
        for index in stride(from: 0, to: buffer.count, by: 4) {
            r += Double(buffer[index]) / 255
            g += Double(buffer[index + 1]) / 255
            b += Double(buffer[index + 2]) / 255
            count += 1
        }
        return (r / Double(count), g / Double(count), b / Double(count))
    }

    /// 平均彩度（max − min 通道）。
    private func meanChroma(_ image: CIImage) throws -> Double {
        let buffer = try pixels(image)
        var sum = 0.0
        var count = 0
        for index in stride(from: 0, to: buffer.count, by: 4) {
            let values = (0..<3).map { Double(buffer[index + $0]) / 255 }
            sum += (values.max() ?? 0) - (values.min() ?? 0)
            count += 1
        }
        return sum / Double(count)
    }

    /// 指定竖条带的平均彩度。
    private func chroma(in image: CIImage, band: Int) throws -> Double {
        let buffer = try pixels(image)
        let bandWidth = side / patches.count
        let width = side
        let start = band * bandWidth
        let end = start + bandWidth
        var sum = 0.0
        var count = 0
        for y in 0..<side {
            for x in start..<end {
                let index = (y * width + x) * 4
                let values = (0..<3).map { Double(buffer[index + $0]) / 255 }
                sum += (values.max() ?? 0) - (values.min() ?? 0)
                count += 1
            }
        }
        return sum / Double(count)
    }

    private func lumaStats(_ image: CIImage) throws -> (mean: Double, range: Double) {
        let buffer = try pixels(image)
        var sum = 0.0, low = 1.0, high = 0.0
        var count = 0
        for index in stride(from: 0, to: buffer.count, by: 4) {
            let level = Double(buffer[index]) / 255
            sum += level
            low = min(low, level)
            high = max(high, level)
            count += 1
        }
        return (sum / Double(count), high - low)
    }
}
