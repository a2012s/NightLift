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

    func testFixedPointWeightsKeepCommonStepsDistinct() {
        let codes = [1.0, 0.5, 0.3, 0.1].map(WeightFixedPoint.code(for:))
        XCTAssertEqual(codes, [255, 128, 77, 26])
        XCTAssertEqual(Set(codes).count, codes.count)

        let quantized = WeightFixedPoint.quantize([1.0, 0.5, 0.3, 0.1])
        XCTAssertEqual(quantized[1], 128.0 / 255.0, accuracy: 1e-6)
        XCTAssertEqual(quantized[2], 77.0 / 255.0, accuracy: 1e-6)
        XCTAssertEqual(quantized[3], 26.0 / 255.0, accuracy: 1e-6)
    }

    func testUint8AccumulatorCodesStayDistinctPerFrameCount() {
        // A 通道码值 = round(quantizedWeight × 255 / N)，N 取 8/16/32。
        for frameCount in [8, 16, 32] {
            let codes = [1.0, 0.5, 0.3, 0.1].map { weight -> Int in
                let quantized = WeightFixedPoint.quantize([Float(weight)])[0]
                return Int((quantized * 255 / Float(frameCount)).rounded())
            }
            XCTAssertEqual(Set(codes).count, codes.count, "N=\(frameCount) 时码值应互不相同：\(codes)")
            XCTAssertTrue(codes.allSatisfy { $0 > 0 }, "N=\(frameCount) 时最弱权重不应归零：\(codes)")
        }
    }

    func testFixedPointNormalizationErrorStaysBounded() {
        let ideal: [Float] = [1.0, 0.5, 0.3, 0.1, 1.0, 0.5, 0.3, 0.1]
        let quantized = WeightFixedPoint.quantize(ideal)
        let idealSum = ideal.reduce(0, +)
        let quantizedSum = quantized.reduce(0, +)
        let error = abs(idealSum - quantizedSum)

        // 每帧最多 0.5/255 的量化误差，8 帧合计不超过 8 × 0.5/255。
        XCTAssertLessThanOrEqual(error, Float(ideal.count) * 0.5 / 255 + 1e-6)
        // 归一化后的相对误差应低于 0.5%。
        XCTAssertLessThan(error / idealSum, 0.005)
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
