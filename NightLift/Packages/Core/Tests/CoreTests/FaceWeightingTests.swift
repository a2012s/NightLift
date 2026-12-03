import CoreGraphics
import CoreVideo
import ImageIO
import XCTest
@testable import Core

final class FaceWeightingTests: XCTestCase {

    func testFactorsKeepTopFrameAndHalveOthers() {
        XCTAssertEqual(
            FaceFrameSelector.factors(sharpness: [5, 1, 3], totalFrameCount: 4),
            [1, 0.5, 0.5]
        )
        XCTAssertEqual(
            FaceFrameSelector.factors(sharpness: [5, 1], totalFrameCount: 3),
            [1, 0.5]
        )
        XCTAssertEqual(
            FaceFrameSelector.factors(sharpness: [5], totalFrameCount: 2),
            [1]
        )
    }

    func testRightOrientationMapsVisionBoxBackToRawFrame() {
        let visionBox = CGRect(x: 0.7, y: 0.6, width: 0.2, height: 0.2)
        let raw = FaceRegionWeighting.rawRect(
            forVisionBox: visionBox,
            orientation: .right
        )
        XCTAssertEqual(raw.minX, 0.2, accuracy: 1e-6)
        XCTAssertEqual(raw.minY, 0.1, accuracy: 1e-6)
        XCTAssertEqual(raw.width, 0.2, accuracy: 1e-6)
        XCTAssertEqual(raw.height, 0.2, accuracy: 1e-6)
    }

    func testApplyMultipliesOnlyBlocksInsideFace() {
        var weights = [Float](repeating: 1, count: 16)
        let box = CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.3)

        FaceRegionWeighting.apply(
            faceBoxes: [box],
            orientation: .up,
            expansionRatio: 0,
            factor: 0.5,
            weights: &weights,
            gridWidth: 4,
            gridHeight: 4
        )

        XCTAssertEqual(weights[0], 0.5)
        XCTAssertEqual(weights[1], 0.5)
        XCTAssertEqual(weights[4], 0.5)
        XCTAssertEqual(weights[5], 0.5)
        XCTAssertEqual(weights[2], 1)
        XCTAssertEqual(weights[10], 1)
    }

    func testDetectorReturnsNoFacesForBlankFrameWithinBudget() throws {
        let pixelBuffer = try makeBlankFrame(size: 256)
        let start = Date()
        let faces = FaceDetector().detect(in: pixelBuffer)
        XCTAssertTrue(faces.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }

    private func makeBlankFrame(size: Int) throws -> CVPixelBuffer {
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
        return pixelBuffer
    }
}
