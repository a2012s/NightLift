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
