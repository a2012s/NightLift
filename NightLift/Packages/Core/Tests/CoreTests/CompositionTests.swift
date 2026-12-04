import XCTest
@testable import Core

final class CompositionTests: XCTestCase {

    // MARK: - 帧间曝光归一化（TR-3.5.13）

    func testReferenceFrameGainIsOne() {
        let normalizer = ExposureNormalizer()
        let mean = SIMD3<Double>(0.2, 0.3, 0.4)
        let gains = normalizer.gains(referenceMean: mean, frameMean: mean)
        XCTAssertEqual(gains.x, 1, accuracy: 1e-6)
        XCTAssertEqual(gains.y, 1, accuracy: 1e-6)
        XCTAssertEqual(gains.z, 1, accuracy: 1e-6)
    }

    func testGainIsPerChannelRatio() {
        let normalizer = ExposureNormalizer()
        let gains = normalizer.gains(
            referenceMean: SIMD3(0.2, 0.3, 0.4),
            frameMean: SIMD3(0.1, 0.3, 0.2)
        )
        XCTAssertEqual(gains.x, 2, accuracy: 1e-6)
        XCTAssertEqual(gains.y, 1, accuracy: 1e-6)
        XCTAssertEqual(gains.z, 2, accuracy: 1e-6)
    }

    func testGainClampedToRange() {
        let normalizer = ExposureNormalizer()
        let gains = normalizer.gains(
            referenceMean: SIMD3(0.1, 0.5, 0.2),
            frameMean: SIMD3(0.5, 0.1, 0.2)
        )
        // 0.2 → 钳制到 0.5；5.0 → 钳制到 2.0。
        XCTAssertEqual(gains.x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(gains.y, 2.0, accuracy: 1e-6)
        XCTAssertEqual(gains.z, 1.0, accuracy: 1e-6)
    }

    func testMeanFloorKeepsGainOne() {
        let normalizer = ExposureNormalizer()
        // 均值下限已降到 1e-3（线性光），此处给远低于下限的值，仍须放弃归一化。
        let gains = normalizer.gains(
            referenceMean: SIMD3(0.2, 0.2, 0.2),
            frameMean: SIMD3(0.0002, 0.0003, 0.0004)
        )
        XCTAssertEqual(gains.x, 1, accuracy: 1e-6)
        XCTAssertEqual(gains.y, 1, accuracy: 1e-6)
        XCTAssertEqual(gains.z, 1, accuracy: 1e-6)
    }

    func testZeroReferenceMeanKeepsGainOne() {
        let normalizer = ExposureNormalizer()
        let gains = normalizer.gains(
            referenceMean: SIMD3(0, 0.2, 0.2),
            frameMean: SIMD3(0.2, 0.2, 0.2)
        )
        XCTAssertEqual(gains.x, 1, accuracy: 1e-6)
    }

    // MARK: - 失配度权重（TR-3.5.7 / TR-3.5.8）

    func testWeightRampsLinearlyBetweenThresholds() {
        let calculator = MismatchWeightCalculator(iso: 100)
        XCTAssertEqual(calculator.lowerBound, 0.10, accuracy: 1e-9)
        XCTAssertEqual(calculator.upperBound, 0.45, accuracy: 1e-9)

        XCTAssertEqual(calculator.weight(mismatch: 0.05), 1, accuracy: 1e-6)
        XCTAssertEqual(calculator.weight(mismatch: 0.275), 0.5, accuracy: 1e-6)
        XCTAssertEqual(calculator.weight(mismatch: 0.50), 0, accuracy: 1e-6)
    }

    func testThresholdsFollowISORule() {
        XCTAssertEqual(MismatchWeightCalculator(iso: 800).lowerBound, 0.19, accuracy: 1e-9)
        XCTAssertEqual(MismatchWeightCalculator(iso: 6400).lowerBound, 0.28, accuracy: 1e-9)
        // 上限钳制：ISO 极高时下限不超过 0.30。
        XCTAssertEqual(MismatchWeightCalculator(iso: 102_400).lowerBound, 0.30, accuracy: 1e-9)
    }

    func testWeightsUseNoiseNormalization() {
        let calculator = MismatchWeightCalculator(iso: 100)
        let weights = calculator.weights(
            reference: [0, 0, 0],
            current: [0, 0.05, 1],
            noiseRMS: [1, 1, 1]
        )
        XCTAssertEqual(weights[0], 1, accuracy: 1e-6)
        XCTAssertEqual(weights[1], 1, accuracy: 1e-6)
        XCTAssertEqual(weights[2], 0, accuracy: 1e-6)
    }

    func testZeroNoiseTreatsAnyDifferenceAsFullMismatch() {
        let calculator = MismatchWeightCalculator(iso: 100)
        let weights = calculator.weights(
            reference: [0, 0],
            current: [0, 0.01],
            noiseRMS: [0, 0]
        )
        XCTAssertEqual(weights[0], 1, accuracy: 1e-6)
        XCTAssertEqual(weights[1], 0, accuracy: 1e-6)
    }

    func testMismatchedInputSizesReturnEmpty() {
        let calculator = MismatchWeightCalculator(iso: 100)
        XCTAssertTrue(calculator.weights(reference: [0, 0], current: [0], noiseRMS: [1, 1]).isEmpty)
    }
}
