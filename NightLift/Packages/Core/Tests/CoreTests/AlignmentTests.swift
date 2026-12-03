import CoreGraphics
import XCTest
@testable import Core

final class AlignmentTests: XCTestCase {

    // MARK: - 坐标系转换（TR-3.4.7）

    func testVisionTranslationConvertsToShaderCoordinates() {
        // Vision：浮动帧 → 参考帧，归一化、原点左下。
        let vision = Matrix3x3(
            m11: 1, m12: 0, m13: 0.1,
            m21: 0, m22: 1, m23: 0.05,
            m31: 0, m32: 0, m33: 1
        )
        let width = 400
        let height = 300

        guard let shader = CoordinateConverter.shaderTransform(
            fromVision: vision,
            width: width,
            height: height
        ) else {
            return XCTFail("坐标转换失败")
        }

        // 参考帧 (100, 50) 左上像素：
        // ref_norm = (0.25, 1 − 50/300) → 浮动 norm = ref_norm − (0.1, 0.05)
        // → 浮动像素 = (0.15×400, (1 − 0.7833)×300) = (60, 65)
        let mapped = shader.applying(to: CGPoint(x: 100, y: 50))
        XCTAssertEqual(mapped?.x ?? .nan, 60, accuracy: 1e-6)
        XCTAssertEqual(mapped?.y ?? .nan, 65, accuracy: 1e-6)
    }

    func testVisionTranslationMapsTopLeftCorner() {
        let vision = Matrix3x3(
            m11: 1, m12: 0, m13: 0.1,
            m21: 0, m22: 1, m23: 0.05,
            m31: 0, m32: 0, m33: 1
        )
        guard let shader = CoordinateConverter.shaderTransform(
            fromVision: vision,
            width: 400,
            height: 300
        ) else {
            return XCTFail("坐标转换失败")
        }

        // 参考帧左上角 (0,0) → 浮动像素 (−40, 15)
        let mapped = shader.applying(to: .zero)
        XCTAssertEqual(mapped?.x ?? .nan, -40, accuracy: 1e-6)
        XCTAssertEqual(mapped?.y ?? .nan, 15, accuracy: 1e-6)
    }

    func testRoundTripShaderInverse() {
        let vision = Matrix3x3(
            m11: 0.98, m12: 0.02, m13: 0.03,
            m21: -0.02, m22: 0.97, m23: 0.01,
            m31: 0.0001, m32: 0.0002, m33: 1
        )
        guard let shader = CoordinateConverter.shaderTransform(
            fromVision: vision,
            width: 1024,
            height: 768
        ), let inverse = shader.inverse else {
            return XCTFail("坐标转换失败")
        }

        let point = CGPoint(x: 321, y: 654)
        guard let mapped = shader.applying(to: point),
              let back = inverse.applying(to: mapped) else {
            return XCTFail("变换不可逆")
        }
        XCTAssertEqual(back.x, point.x, accuracy: 1e-6)
        XCTAssertEqual(back.y, point.y, accuracy: 1e-6)
    }

    // MARK: - 合理性校验（TR-3.4.8）

    func testPlausibilityRejectsLargeTranslation() {
        // 画幅 400×300，长边 400，12% = 48 px。
        let acceptable = Matrix3x3(
            m11: 1, m12: 0, m13: 40,
            m21: 0, m22: 1, m23: 0,
            m31: 0, m32: 0, m33: 1
        )
        XCTAssertTrue(CoordinateConverter.isPlausible(acceptable, width: 400, height: 300))

        let tooLarge = Matrix3x3(
            m11: 1, m12: 0, m13: 80,
            m21: 0, m22: 1, m23: 0,
            m31: 0, m32: 0, m33: 1
        )
        XCTAssertFalse(CoordinateConverter.isPlausible(tooLarge, width: 400, height: 300))
    }

    func testPlausibilityRejectsFlip() {
        let flip = Matrix3x3(
            m11: -1, m12: 0, m13: 0,
            m21: 0, m22: 1, m23: 0,
            m31: 0, m32: 0, m33: 1
        )
        XCTAssertFalse(CoordinateConverter.isPlausible(flip, width: 400, height: 300))
    }

    func testPlausibilityRejectsNonFinite() {
        let nan = Matrix3x3(
            m11: .nan, m12: 0, m13: 0,
            m21: 0, m22: 1, m23: 0,
            m31: 0, m32: 0, m33: 1
        )
        XCTAssertFalse(CoordinateConverter.isPlausible(nan, width: 400, height: 300))
    }

    // MARK: - 锐度门（TR-3.4.12）

    func testSharpnessGateAcceptsFirstFrameUnconditionally() {
        var gate = SharpnessGate()
        XCTAssertTrue(gate.evaluate(sharpness: 0))
    }

    func testSharpnessGateUsesMedianOfSeenFrames() {
        var gate = SharpnessGate()
        XCTAssertTrue(gate.evaluate(sharpness: 100))
        XCTAssertTrue(gate.evaluate(sharpness: 100))
        // 中位数 100，阈值 50：40 被拒。
        XCTAssertFalse(gate.evaluate(sharpness: 40))
        // 已见帧含被拒帧：[100, 100, 40, 10] 中位数 70，阈值 35：10 仍拒。
        XCTAssertFalse(gate.evaluate(sharpness: 10))
    }

    func testSharpnessGateAcceptsWhenMedianIsZero() {
        var gate = SharpnessGate()
        XCTAssertTrue(gate.evaluate(sharpness: 0))
        XCTAssertTrue(gate.evaluate(sharpness: 0))
        XCTAssertTrue(gate.evaluate(sharpness: 0))
    }

    // MARK: - 拉普拉斯方差（TR-3.4.11）

    func testLaplacianVarianceOfFlatImageIsZero() {
        let luma = [Float](repeating: 0.5, count: 25)
        let variance = SharpnessMetric.laplacianVariance(luma: luma, width: 5, height: 5)
        XCTAssertEqual(variance, 0, accuracy: 1e-9)
    }

    func testLaplacianVarianceOfImpulse() {
        var luma = [Float](repeating: 0, count: 25)
        luma[3 * 5 + 3] = 1
        // 采样点 (1,1)(3,1)(1,3)(3,3)，仅 (3,3) 的拉普拉斯为 4。
        // mean = 1, E[x²] = 4 → variance = 3。
        let variance = SharpnessMetric.laplacianVariance(luma: luma, width: 5, height: 5)
        XCTAssertEqual(variance, 3, accuracy: 1e-6)
    }
}
