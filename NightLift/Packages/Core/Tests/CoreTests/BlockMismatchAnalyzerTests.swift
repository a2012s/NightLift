import CoreVideo
import XCTest
@testable import Core

final class BlockMismatchAnalyzerTests: XCTestCase {

    func testIdenticalFramesHaveFullWeight() throws {
        let frame = try makeFrame { _, _ in 40 }
        let grid = try BlockMismatchAnalyzer().weights(
            reference: frame,
            current: frame,
            iso: 800
        )
        XCTAssertEqual(grid.width, 2)
        XCTAssertEqual(grid.height, 2)
        XCTAssertTrue(grid.weights.allSatisfy { abs($0 - 1) < 1e-6 })
    }

    func testMovingBlockIsSuppressed() throws {
        let reference = try makeFrame { _, _ in 0 }
        let current = try makeFrame { x, y in
            (x < 64 && y < 64) ? 255 : 0
        }

        let grid = try BlockMismatchAnalyzer().weights(
            reference: reference,
            current: current,
            iso: 800
        )

        XCTAssertEqual(grid.width, 2)
        XCTAssertEqual(grid.height, 2)
        XCTAssertEqual(grid.weights[0], 0, accuracy: 1e-6)
        XCTAssertEqual(grid.weights[1], 1, accuracy: 1e-6)
        XCTAssertEqual(grid.weights[2], 1, accuracy: 1e-6)
        XCTAssertEqual(grid.weights[3], 1, accuracy: 1e-6)
    }

    private func makeFrame(_ value: (Int, Int) -> UInt8) throws -> CVPixelBuffer {
        let size = 128
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            size,
            size,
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
        for y in 0..<size {
            for x in 0..<size {
                let offset = y * bytesPerRow + x * 4
                let sample = value(x, y)
                bytes[offset] = sample
                bytes[offset + 1] = sample
                bytes[offset + 2] = sample
                bytes[offset + 3] = 255
            }
        }
        return pixelBuffer
    }
}
