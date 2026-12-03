import Core
import CoreVideo
import Metal
import XCTest
@testable import Render

final class CompositionServiceTests: XCTestCase {

    func testMetalCompositionNormalizesWeightedAverage() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("当前环境无 Metal 设备")
        }

        let reference = try makeGrayBuffer(value: 64)
        let second = try makeGrayBuffer(value: 128)
        let service = try MetalCompositionService()

        let output = try service.compose(CompositionInput(
            reference: reference,
            frames: [
                CompositionFrame(
                    pixelBuffer: second,
                    transform: .identity,
                    gains: SIMD3<Float>(1, 1, 1),
                    blockWeights: nil,
                    blockGridWidth: 1,
                    blockGridHeight: 1
                )
            ]
        ))

        XCTAssertEqual(CVPixelBufferGetWidth(output), 16)
        XCTAssertEqual(CVPixelBufferGetHeight(output), 16)
        XCTAssertEqual(
            CVPixelBufferGetPixelFormatType(output),
            kCVPixelFormatType_64RGBAHalf
        )

        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(output) else {
            return XCTFail("无输出基地址")
        }
        let values = base.assumingMemoryBound(to: Float16.self)

        let expected = (pow(64.0 / 255.0, 2.2) + pow(128.0 / 255.0, 2.2)) / 2
        XCTAssertEqual(Double(values[0]), expected, accuracy: 0.02)
        XCTAssertEqual(Double(values[1]), expected, accuracy: 0.02)
        XCTAssertEqual(Double(values[2]), expected, accuracy: 0.02)
        XCTAssertEqual(Double(values[3]), 1.0, accuracy: 0.01)
    }

    func testReducedPrecisionAccumulatorStillNormalizes() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("当前环境无 Metal 设备")
        }

        let reference = try makeGrayBuffer(value: 64)
        let second = try makeGrayBuffer(value: 128)
        let service = try MetalCompositionService()

        let output = try service.compose(
            CompositionInput(
                reference: reference,
                frames: [
                    CompositionFrame(
                        pixelBuffer: second,
                        transform: .identity,
                        gains: SIMD3<Float>(1, 1, 1),
                        blockWeights: nil,
                        blockGridWidth: 1,
                        blockGridHeight: 1
                    )
                ]
            ),
            options: CompositionOptions(precision: .uint8, weightScale: 0.5)
        )

        CVPixelBufferLockBaseAddress(output, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(output) else {
            return XCTFail("无输出基地址")
        }
        let values = base.assumingMemoryBound(to: Float16.self)
        let expected = (pow(64.0 / 255.0, 2.2) + pow(128.0 / 255.0, 2.2)) / 2
        XCTAssertEqual(Double(values[0]), expected, accuracy: 0.04)
        XCTAssertEqual(Double(values[3]), 1.0, accuracy: 0.02)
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
