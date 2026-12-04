import Core
import CoreVideo
import ImageIO
import XCTest
@testable import Render

final class OutputServiceTests: XCTestCase {

    func testEncodeJPEGWritesStandardAndXMPMetadata() throws {
        let pixelBuffer = try makePixelBuffer(width: 32, height: 24)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let date = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 3, hour: 19, minute: 5, second: 7
        ))!

        let metadata = PhotoMetadata(
            capturedAt: date,
            timeZone: TimeZone(identifier: "Asia/Shanghai")!,
            deviceMake: "Apple",
            deviceModel: "iPhone 18 Pro",
            orientation: 1,
            pixelWidth: 32,
            pixelHeight: 24,
            synthesizedFrameCount: 6,
            plannedFrameCount: 8,
            frameDuration: 0.25,
            iso: 800,
            gainEV: 0.8,
            lensIdentifier: "wide",
            appVersion: "1.0.0"
        )

        let output = try OutputService().encodeJPEG(from: pixelBuffer, metadata: metadata)

        XCTAssertEqual(output.filename, "20261203_190507_NightLift.jpg")
        XCTAssertGreaterThan(output.jpegData.count, 100)

        guard let source = CGImageSourceCreateWithData(output.jpegData as CFData, nil) else {
            return XCTFail("JPEG 无法解析")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertEqual(exif?[kCGImagePropertyExifPixelXDimension] as? Int, 32)
        XCTAssertEqual(exif?[kCGImagePropertyExifPixelYDimension] as? Int, 24)
        XCTAssertEqual(exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int], [800])

        guard let xmp = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else {
            return XCTFail("缺少 XMP 元数据")
        }
        XCTAssertNotNil(
            CGImageMetadataCopyTagWithPath(xmp, nil, "nl:frameCount" as CFString)
        )
        XCTAssertNotNil(
            CGImageMetadataCopyTagWithPath(xmp, nil, "nl:gainEV" as CFString)
        )
    }

    func testEncodeJPEGAppliesEnhancementPlan() throws {
        let pixelBuffer = try makePixelBuffer(width: 16, height: 16)
        let plan = EnhancementService().makePlan(EnhancementRequest(
            meanLuma: 0.2,
            highlightRatio: 0.02,
            userEV: 1.0,
            iso: 800,
            effectiveFrameCount: 6
        ))

        let output = try OutputService().encodeJPEG(
            from: pixelBuffer,
            metadata: makeMetadata(),
            enhancement: plan
        )
        XCTAssertGreaterThan(output.jpegData.count, 100)
    }

    /// 端到端验收：解码成片后直接统计像素级指标（TR-3.5.24 / TR-3.5.25）。
    func testEncodedJPEGMeetsToneSpec() throws {
        // 一层从近黑到白的灰阶 + 一块刻意过曝的区域，覆盖端点与肩部。
        let pixelBuffer = try makeGradientPixelBuffer(width: 64, height: 64)
        let plan = EnhancementService().makePlan(EnhancementRequest(
            meanLuma: 0.2,
            highlightRatio: 0.05,
            userEV: 1.0,
            iso: 800,
            effectiveFrameCount: 6,
            meanColor: SIMD3(0.32, 0.28, 0.20),
            forcedPreset: .streetNight
        ))

        let output = try OutputService().encodeJPEG(
            from: pixelBuffer,
            metadata: makeMetadata(),
            enhancement: plan
        )

        let levels = try decodeLevels(from: output.jpegData)
        let total = Double(levels.count)
        let clipped = Double(levels.filter { $0 > 250 }.count) / total
        let black = Double(levels.filter { $0 == 0 }.count) / total
        let minimum = levels.min() ?? 0
        let maximum = levels.max() ?? 0

        XCTAssertLessThanOrEqual(clipped, AppConfiguration.Enhancement.highlightClippedBudget)
        XCTAssertEqual(black, 0, "出现纯黑裁切，占比 \(black)")
        XCTAssertGreaterThanOrEqual(Double(minimum), 1, "最暗像素被压成 0 级")
        XCTAssertLessThanOrEqual(maximum, 250, "最亮像素超过 250 级")
    }

    func testNoiseReducerPreservesHalfFloatDomain() throws {
        let pixelBuffer = try makePixelBuffer(width: 16, height: 16)
        let output = try LightweightNoiseReducer().reduce(
            pixelBuffer: pixelBuffer,
            iso: 3200,
            effectiveFrameCount: 8
        )
        XCTAssertEqual(CVPixelBufferGetWidth(output), 16)
        XCTAssertEqual(CVPixelBufferGetHeight(output), 16)
        XCTAssertEqual(
            CVPixelBufferGetPixelFormatType(output),
            kCVPixelFormatType_64RGBAHalf
        )
    }

    private func makeMetadata() -> PhotoMetadata {
        PhotoMetadata(
            capturedAt: Date(timeIntervalSince1970: 1_800_000_000),
            deviceMake: "Apple",
            deviceModel: "iPhone",
            orientation: 6,
            pixelWidth: 16,
            pixelHeight: 16,
            synthesizedFrameCount: 6,
            plannedFrameCount: 8,
            frameDuration: 0.25,
            iso: 800,
            gainEV: 0.8,
            lensIdentifier: "wide",
            appVersion: "1.0.0"
        )
    }

    /// 横向灰阶 + 顶部 1/8 过曝白区，用来同时压测端点与肩部。
    private func makeGradientPixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        let pixelBuffer = try makePixelBuffer(width: width, height: height)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw NSError(domain: "test", code: 3)
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let overexposedRows = max(height / 8, 1)
        for y in 0..<height {
            for x in 0..<width {
                let value: UInt8
                if y < overexposedRows {
                    value = 255
                } else {
                    value = UInt8(min(255, x * 255 / max(width - 1, 1)))
                }
                let offset = y * bytesPerRow + x * 4
                bytes[offset] = value      // B
                bytes[offset + 1] = value  // G
                bytes[offset + 2] = value  // R
                bytes[offset + 3] = 255    // A
            }
        }
        return pixelBuffer
    }

    /// 解码 JPEG 并按亮度权重还原 0–255 级数。
    private func decodeLevels(from data: Data) throws -> [Int] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(domain: "test", code: 4)
        }
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw NSError(domain: "test", code: 5)
        }
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            throw NSError(domain: "test", code: 6)
        }

        var levels: [Int] = []
        levels.reserveCapacity(width * height)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let luma = 0.299 * Double(pixels[index])
                + 0.587 * Double(pixels[index + 1])
                + 0.114 * Double(pixels[index + 2])
            levels.append(Int(luma.rounded()))
        }
        return levels
    }

    private func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else {
            throw NSError(domain: "test", code: 1)
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw NSError(domain: "test", code: 2)
        }
        memset(base, 128, CVPixelBufferGetBytesPerRow(pixelBuffer) * height)
        return pixelBuffer
    }
}
