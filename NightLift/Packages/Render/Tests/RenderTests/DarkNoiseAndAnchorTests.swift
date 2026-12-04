import Core
import CoreImage
import CoreVideo
import UIKit
import XCTest
@testable import Render

/// 暗光整改验收：通道分离降噪（P1-5）与黑电平锚定（P0-2）的渲染层行为。
final class DarkNoiseAndAnchorTests: XCTestCase {

    // MARK: - 通道分离降噪

    func testChromaDenoiseSuppressesColorNoiseAndKeepsLuma() throws {
        // 亮度恒定的平场 + R/B 交错的彩噪（模拟暗部放大后的红绿斑）。
        let width = 64
        let height = 64
        let level = 0.2
        let noise = 0.06
        let pixelBuffer = try makeLinearBuffer(width: width, height: height) { x, y in
            let phase = (x + y) % 2 == 0 ? 1.0 : -1.0
            return (
                r: level + noise * phase,
                g: level,
                b: level - noise * phase
            )
        }

        let inputChroma = try meanChromaSpread(of: pixelBuffer)
        let inputLuma = try meanLuma(of: pixelBuffer)

        let reducer = LightweightNoiseReducer()
        let reduced = try reducer.reduce(pixelBuffer: pixelBuffer, iso: 1600, effectiveFrameCount: 2)

        let outputChroma = try meanChromaSpread(of: reduced)
        let outputLuma = try meanLuma(of: reduced)

        // 彩噪必须明显下降，而不是原样穿过。
        XCTAssertLessThan(outputChroma, inputChroma * 0.6)
        // 亮度不能被一起抹平：通道分离的意义就在这里。
        XCTAssertEqual(outputLuma, inputLuma, accuracy: 0.01)
    }

    func testChromaDenoiseParamsScaleWithISO() {
        let low = LightweightNoiseReducer.chromaDenoiseParameters(iso: 100)
        let high = LightweightNoiseReducer.chromaDenoiseParameters(iso: 3200)
        let beyond = LightweightNoiseReducer.chromaDenoiseParameters(iso: 12800)

        XCTAssertLessThan(low.radius, high.radius)
        XCTAssertLessThan(low.amount, high.amount)
        // ISO 超出上限后钳制，不再继续加强。
        XCTAssertEqual(beyond.radius, high.radius, accuracy: 1e-9)
        XCTAssertEqual(beyond.amount, high.amount, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(high.amount, 1.0)
    }

    func testChromaDenoiseParamsBoostDarkAmount() {
        // 暗部混合比必须在 ISO 插值结果之上再加码，且高 ISO 时不被 maxAmount 吃掉。
        let mid = LightweightNoiseReducer.chromaDenoiseParameters(iso: 1283)
        XCTAssertGreaterThan(mid.darkAmount, mid.amount)
        XCTAssertLessThanOrEqual(mid.darkAmount, AppConfiguration.Enhancement.chromaDenoiseDarkMaxAmount)

        let high = LightweightNoiseReducer.chromaDenoiseParameters(iso: 3200)
        XCTAssertGreaterThan(high.darkAmount, high.amount)
        XCTAssertLessThanOrEqual(high.darkAmount, AppConfiguration.Enhancement.chromaDenoiseDarkMaxAmount)

        // 暗部门槛按 gamma 反算到线性域，量级应落在 0.01~0.03（显示域 40 级）。
        let threshold = LightweightNoiseReducer.darkChromaThreshold
        XCTAssertGreaterThan(threshold, 0.01)
        XCTAssertLessThan(threshold, 0.03)
    }

    func testChromaDenoiseSuppressesDarkColorNoiseMost() throws {
        // 左半极暗（线性 0.006，显示域约 23 级）、右半中间调（线性 0.15），彩噪幅度相同。
        // 暗部加强的验收口径：暗区彩噪的下降比例要明显大于中间调。
        let width = 64
        let height = 32
        let noise = 0.02
        let pixelBuffer = try makeLinearBuffer(width: width, height: height) { x, y in
            let base = x < width / 2 ? 0.006 : 0.15
            let phase = (x + y) % 2 == 0 ? 1.0 : -1.0
            return (r: base + noise * phase, g: base, b: base - noise * phase)
        }

        let reducer = LightweightNoiseReducer()
        let reduced = try reducer.reduce(pixelBuffer: pixelBuffer, iso: 1600, effectiveFrameCount: 2)

        let darkIn = try meanChromaSpread(of: pixelBuffer, leftHalf: true)
        let darkOut = try meanChromaSpread(of: reduced, leftHalf: true)
        let midIn = try meanChromaSpread(of: pixelBuffer, leftHalf: false)
        let midOut = try meanChromaSpread(of: reduced, leftHalf: false)

        XCTAssertGreaterThan(darkIn, midIn * 0.5)
        XCTAssertLessThan(darkOut / darkIn, midOut / midIn)
        XCTAssertLessThan(darkOut, darkIn * 0.4)
    }

    // MARK: - 黑电平锚定

    func testDarkSceneKeepsDarkRampAndHighlightGradation() throws {
        // 左半暗部渐变（线性 0.002 → 0.02）、右半高光渐变（线性 0.70 → 1.0），
        // 模拟夜景「暗部有纹理 + 灯芯连续过曝」的两段。
        let width = 64
        let height = 32
        let pixelBuffer = try makeLinearBuffer(width: width, height: height) { x, _ in
            let level: Double
            if x < width / 2 {
                level = 0.002 + 0.018 * Double(x) / Double(width / 2)
            } else {
                level = 0.35 + 0.65 * Double(x - width / 2) / Double(width / 2 - 1)
            }
            return (r: level, g: level, b: level)
        }

        let plan = EnhancementService().makePlan(EnhancementRequest(
            meanLuma: 0.12,
            highlightRatio: 0,
            userEV: 0,
            iso: 1283,
            effectiveFrameCount: 2,
            toneStatistics: ToneStatistics(
                blackLevel: 0.03,
                medianLuma: 0.04,
                whiteLevel: 0.9,
                deepLevel: 0.01,
                highlightLevel: 0.85
            )
        ))
        // 前提：这条链路确实走在暗光分支上（soft knee + 更小余量）。
        XCTAssertTrue(plan.isDarkScene)
        XCTAssertGreaterThan(plan.blackAnchorRamp, 0)

        let image = try OutputService().makeImage(
            from: pixelBuffer, metadata: makeMetadata(), enhancement: plan
        )
        let levels = try lumaLevels(of: image, width: width, height: height)

        let darkLevels = stride(from: 0, to: width / 2, by: 1).map { levels[$0] }
        let highlightLevels = stride(from: width / 2, to: width, by: 1).map { levels[$0] }

        // P0-2：暗部不能再是一块死板——p2 与 p10 之间必须有级差。
        XCTAssertGreaterThan(Set(darkLevels).count, 3)
        XCTAssertGreaterThan((darkLevels.max() ?? 0) - (darkLevels.min() ?? 0), 1)
        // 黑位地板仍在，暗部不会掉到 0。
        XCTAssertGreaterThanOrEqual(darkLevels.min() ?? 0, Int(plan.recipe.blackLiftLevels) - 1)

        // 输出 ceiling：暗光余量 2.5 级 → 247；soft knee 不允许越过。
        let ceiling = Int((plan.recipe.highlightCeilingLevel
            - AppConfiguration.Enhancement.outputEncodingHeadroomLevelsDark).rounded(.down))
        XCTAssertLessThanOrEqual(highlightLevels.max() ?? 0, ceiling)
        // 高光渐变仍保留层次，且撞顶像素占少数（硬钳会把整段拍平）。
        XCTAssertGreaterThanOrEqual(Set(highlightLevels).count, 4)
        let atCeiling = highlightLevels.filter { $0 >= ceiling - 1 }.count
        XCTAssertLessThan(atCeiling, highlightLevels.count / 2)
    }

    // MARK: - Helpers

    func testBlackAnchorKeepsDarkRegionDarker() throws {
        // 左半灰雾底（8 位 60 级）、右半亮面（8 位 200 级），模拟夜景的「雾底 + 灯下亮面」。
        // 验收看的是暗部相对亮面的分离度，而不是整幅平均亮度——归一化会把中调推回目标值，
        // 用整幅均值判断会把「暗部被压黑」和「中调被提亮」两件事混成一个数。
        let pixelBuffer = try makeTwoTonePixelBuffer(
            width: 64, height: 32, darkLevel: 60, lightLevel: 200
        )

        let service = EnhancementService()
        let planWithoutAnchor = service.makePlan(EnhancementRequest(
            meanLuma: 0.24,
            highlightRatio: 0,
            userEV: 0,
            iso: 1600,
            effectiveFrameCount: 8
        ))
        let planWithAnchor = service.makePlan(EnhancementRequest(
            meanLuma: 0.24,
            highlightRatio: 0,
            userEV: 0,
            iso: 1600,
            effectiveFrameCount: 8,
            toneStatistics: ToneStatistics(
                blackLevel: 0.048, medianLuma: 0.24, whiteLevel: 0.6
            )
        ))
        XCTAssertGreaterThan(planWithAnchor.blackLevel, 0)

        let outputService = OutputService()
        let flatImage = try outputService.makeImage(
            from: pixelBuffer, metadata: makeMetadata(), enhancement: planWithoutAnchor
        )
        let anchoredImage = try outputService.makeImage(
            from: pixelBuffer, metadata: makeMetadata(), enhancement: planWithAnchor
        )

        let flatDark = try meanLuma(of: flatImage, leftHalf: true)
        let flatLight = try meanLuma(of: flatImage, leftHalf: false)
        let anchoredDark = try meanLuma(of: anchoredImage, leftHalf: true)
        let anchoredLight = try meanLuma(of: anchoredImage, leftHalf: false)

        XCTAssertGreaterThan(flatLight, flatDark)
        XCTAssertGreaterThan(anchoredLight, anchoredDark)
        // 暗部相对亮面明显下压，灰雾被吃掉；同时中调仍在合理亮度，不是整体压暗。
        XCTAssertLessThan(anchoredDark / anchoredLight, flatDark / flatLight)
        XCTAssertGreaterThan(anchoredLight, 0.5)
    }

    // MARK: - Helpers

    private func makeLinearBuffer(
        width: Int,
        height: Int,
        value: (Int, Int) -> (r: Double, g: Double, b: Double)
    ) throws -> CVPixelBuffer {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_64RGBAHalf,
            attributes as CFDictionary,
            &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(buffer)

        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixelBuffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixelBuffer))
        let halves = base.assumingMemoryBound(to: Float16.self)
        let rowHalves = CVPixelBufferGetBytesPerRow(pixelBuffer) / MemoryLayout<Float16>.size

        for y in 0..<height {
            for x in 0..<width {
                let sample = value(x, y)
                let offset = y * rowHalves + x * 4
                halves[offset] = Float16(sample.r)
                halves[offset + 1] = Float16(sample.g)
                halves[offset + 2] = Float16(sample.b)
                halves[offset + 3] = 1
            }
        }
        return pixelBuffer
    }

    private func makeTwoTonePixelBuffer(
        width: Int, height: Int, darkLevel: UInt8, lightLevel: UInt8
    ) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            [
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ] as CFDictionary,
            &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(buffer)

        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixelBuffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixelBuffer))
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)

        for y in 0..<height {
            for x in 0..<width {
                let level = x < width / 2 ? darkLevel : lightLevel
                let offset = y * rowBytes + x * 4
                bytes[offset] = level
                bytes[offset + 1] = level
                bytes[offset + 2] = level
                bytes[offset + 3] = 255
            }
        }
        return pixelBuffer
    }

    private func meanChromaSpread(of pixelBuffer: CVPixelBuffer) throws -> Double {
        let samples = try linearSamples(of: pixelBuffer)
        let sum = samples.reduce(0.0) { $0 + abs($1.r - $1.b) }
        return sum / Double(samples.count)
    }

    /// 指定左/右半幅的彩噪幅度（|R - B| 均值）。
    private func meanChromaSpread(of pixelBuffer: CVPixelBuffer, leftHalf: Bool) throws -> Double {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let samples = try linearSamples(of: pixelBuffer)
        var sum = 0.0
        var count = 0
        for (index, sample) in samples.enumerated() {
            let isLeft = (index % width) < width / 2
            guard isLeft == leftHalf else { continue }
            sum += abs(sample.r - sample.b)
            count += 1
        }
        return sum / Double(max(count, 1))
    }

    /// 按列统计 8 位亮度级（每列取中间若干行均值后四舍五入）。
    private func lumaLevels(of image: UIImage, width: Int, height: Int) throws -> [Int] {
        let cgImage = try XCTUnwrap(image.cgImage)
        let bitmapWidth = cgImage.width
        let bitmapHeight = cgImage.height
        var pixels = [UInt8](repeating: 0, count: bitmapWidth * bitmapHeight * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: &pixels,
            width: bitmapWidth,
            height: bitmapHeight,
            bitsPerComponent: 8,
            bytesPerRow: bitmapWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: bitmapWidth, height: bitmapHeight))

        let midRow = bitmapHeight / 2
        let rowSpan = max(min(bitmapHeight / 4, 8), 1)
        var levels: [Int] = []
        levels.reserveCapacity(width)
        for column in 0..<width {
            let x = min(column, bitmapWidth - 1)
            var sum = 0.0
            var count = 0
            for y in (midRow - rowSpan / 2)..<(midRow - rowSpan / 2 + rowSpan) where y >= 0 && y < bitmapHeight {
                let index = (y * bitmapWidth + x) * 4
                let r = Double(pixels[index]) / 255
                let g = Double(pixels[index + 1]) / 255
                let b = Double(pixels[index + 2]) / 255
                sum += 0.299 * r + 0.587 * g + 0.114 * b
                count += 1
            }
            levels.append(Int((sum / Double(max(count, 1)) * 255).rounded()))
        }
        return levels
    }

    private func meanLuma(of pixelBuffer: CVPixelBuffer) throws -> Double {
        let samples = try linearSamples(of: pixelBuffer)
        let sum = samples.reduce(0.0) { $0 + 0.2126 * $1.r + 0.7152 * $1.g + 0.0722 * $1.b }
        return sum / Double(samples.count)
    }

    /// 解码 `UIImage` 后按 sRGB 值统计左半/右半平均亮度（0…1）。
    private func meanLuma(of image: UIImage, leftHalf: Bool) throws -> Double {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var sum = 0.0
        var count = 0
        let startX = leftHalf ? 0 : width / 2
        let endX = leftHalf ? width / 2 : width
        for y in 0..<height {
            for x in startX..<endX {
                let index = (y * width + x) * 4
                let r = Double(pixels[index]) / 255
                let g = Double(pixels[index + 1]) / 255
                let b = Double(pixels[index + 2]) / 255
                sum += 0.299 * r + 0.587 * g + 0.114 * b
                count += 1
            }
        }
        return sum / Double(max(count, 1))
    }

    private func linearSamples(
        of pixelBuffer: CVPixelBuffer
    ) throws -> [(r: Double, g: Double, b: Double)] {
        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixelBuffer))
        let halves = base.assumingMemoryBound(to: Float16.self)
        let rowHalves = CVPixelBufferGetBytesPerRow(pixelBuffer) / MemoryLayout<Float16>.size

        var samples: [(r: Double, g: Double, b: Double)] = []
        samples.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * rowHalves + x * 4
                samples.append((
                    Double(halves[offset]),
                    Double(halves[offset + 1]),
                    Double(halves[offset + 2])
                ))
            }
        }
        return samples
    }

    private func makeMetadata() -> PhotoMetadata {
        PhotoMetadata(
            capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
            timeZone: TimeZone(identifier: "Asia/Shanghai")!,
            deviceMake: "Apple",
            deviceModel: "iPhone 18 Pro",
            orientation: 1,
            pixelWidth: 32,
            pixelHeight: 32,
            synthesizedFrameCount: 8,
            plannedFrameCount: 8,
            frameDuration: 0.25,
            iso: 1600,
            gainEV: 0,
            lensIdentifier: "wide",
            appVersion: "1.0.0"
        )
    }
}
