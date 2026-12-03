import XCTest
@testable import Core

final class EnhancementTests: XCTestCase {

    // MARK: - 曲线（TR-3.5.21）

    func testPresetCurvesAreMonotonicAndBounded() {
        for preset in TonePreset.allCases {
            let curve = preset.curve
            var previous = curve.value(at: 0)
            for step in 0...100 {
                let value = curve.value(at: Double(step) / 100)
                XCTAssertGreaterThanOrEqual(value, previous - 1e-9, "\(preset) 曲线非单调")
                XCTAssertGreaterThanOrEqual(value, 0, "\(preset) 曲线越界")
                XCTAssertLessThanOrEqual(value, 1, "\(preset) 曲线越界")
                previous = value
            }
        }
    }

    func testCurveClampsOutsideRange() {
        let curve = TonePreset.streetNight.curve
        XCTAssertEqual(curve.value(at: -0.5), curve.value(at: 0), accuracy: 1e-9)
        XCTAssertEqual(curve.value(at: 1.5), curve.value(at: 1), accuracy: 1e-9)
    }

    func testAllThreePresetsExist() {
        XCTAssertEqual(TonePreset.allCases.count, 3)
    }

    // MARK: - 自动选择（TR-3.5.22）

    func testPresetSelection() {
        XCTAssertEqual(
            TonePresetSelector.select(meanLuma: 0.2, highlightRatio: 0.05),
            .streetNight
        )
        XCTAssertEqual(
            TonePresetSelector.select(meanLuma: 0.6, highlightRatio: 0.05),
            .indoorPortrait
        )
        XCTAssertEqual(
            TonePresetSelector.select(meanLuma: 0.6, highlightRatio: 0.2),
            .backlitSilhouette
        )
        // 边界：高光占比达到阈值即逆光；平均亮度等于阈值不算暗。
        XCTAssertEqual(
            TonePresetSelector.select(meanLuma: 0.6, highlightRatio: 0.15),
            .backlitSilhouette
        )
        XCTAssertEqual(
            TonePresetSelector.select(meanLuma: 0.35, highlightRatio: 0),
            .indoorPortrait
        )
    }

    // MARK: - 降噪强度（TR-3.5.18 / TR-3.5.19）

    func testNoiseStrengthScalesWithISOAndFrameCount() {
        let maxStrength = AppConfiguration.Enhancement.noiseMaxStrength

        XCTAssertEqual(NoiseStrengthCalculator.strength(iso: 100, effectiveFrameCount: 8), 0, accuracy: 1e-9)
        XCTAssertEqual(
            NoiseStrengthCalculator.strength(iso: 3200, effectiveFrameCount: 8),
            maxStrength,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            NoiseStrengthCalculator.strength(iso: 3200, effectiveFrameCount: 4),
            maxStrength * 1.3,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            NoiseStrengthCalculator.strength(iso: 3200, effectiveFrameCount: 1),
            maxStrength * 2.5,
            accuracy: 1e-9
        )
        // ISO 超出上限时强度封顶。
        XCTAssertEqual(
            NoiseStrengthCalculator.strength(iso: 12_800, effectiveFrameCount: 8),
            maxStrength,
            accuracy: 1e-9
        )
    }

    // MARK: - 增强计划（TR-3.5.20 / TR-3.5.23）

    func testEnhancementPlanUsesForcedPreset() {
        let service = EnhancementService()
        let request = EnhancementRequest(
            meanLuma: 0.6,
            highlightRatio: 0.02,
            userEV: 0.8,
            iso: 800,
            effectiveFrameCount: 8,
            forcedPreset: .backlitSilhouette
        )
        let plan = service.makePlan(request)
        XCTAssertEqual(plan.preset, .backlitSilhouette)
        XCTAssertEqual(plan.exposureGain, pow(2.0, 0.8), accuracy: 1e-9)
        XCTAssertTrue(plan.effectiveGainEV.isFinite)
        XCTAssertGreaterThan(plan.effectiveGainEV, 0.8)
    }

    func testMappedLumaAppliesExposureThenCurve() {
        let service = EnhancementService()
        let plan = service.makePlan(EnhancementRequest(
            meanLuma: 0.6,
            highlightRatio: 0,
            userEV: 1.0,
            iso: 400,
            effectiveFrameCount: 8,
            forcedPreset: .indoorPortrait
        ))
        let mapped = plan.mappedLuma(fromLinear: 0.1)
        let expected = plan.curve.value(at: 0.2)
        XCTAssertEqual(mapped, expected, accuracy: 1e-9)
    }
}
