import CoreVideo
import XCTest
@testable import Core

final class FrameColorStatisticsTests: XCTestCase {

    func testMeanColorLinearizesGray() throws {
        let buffer = try makeGrayBuffer(value: 128)
        let mean = FrameColorStatistics.meanColor(of: buffer)
        let expected = pow(128.0 / 255.0, 2.2)
        XCTAssertEqual(mean.x, expected, accuracy: 0.02)
        XCTAssertEqual(mean.y, expected, accuracy: 0.02)
        XCTAssertEqual(mean.z, expected, accuracy: 0.02)
    }

    func testLumaStatsDetectHighlights() throws {
        let gray = FrameColorStatistics.lumaStats(of: try makeGrayBuffer(value: 128))
        XCTAssertEqual(gray.meanLuma, 128.0 / 255.0, accuracy: 0.02)
        XCTAssertEqual(gray.highlightRatio, 0, accuracy: 0.001)

        let white = FrameColorStatistics.lumaStats(of: try makeGrayBuffer(value: 255))
        XCTAssertEqual(white.meanLuma, 1, accuracy: 0.02)
        XCTAssertEqual(white.highlightRatio, 1, accuracy: 0.001)
    }

    private func makeGrayBuffer(value: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            16,
            16,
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
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<16 {
            for x in 0..<16 {
                let offset = y * bytesPerRow + x * 4
                bytes[offset] = value
                bytes[offset + 1] = value
                bytes[offset + 2] = value
                bytes[offset + 3] = 255
            }
        }
        return pixelBuffer
    }
}
