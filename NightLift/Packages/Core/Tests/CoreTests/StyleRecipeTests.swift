import XCTest
@testable import Core

/// 影调风格配方验收（TR-3.5.24 ~ TR-3.5.28）。
///
/// 五条配方各对应一组断言，任何一条被改坏都会在这里失败。
final class StyleRecipeTests: XCTestCase {

    private let recipe = StyleRecipe.standard

    // MARK: - 高光肩部滚降（TR-3.5.24）

    func testHighlightCeilingStopsAt250() {
        for preset in TonePreset.allCases {
            let curve = preset.curve
            let whiteLevel = recipe.publishedLevel(curveOutput: curve.value(at: 1))
            XCTAssertEqual(
                whiteLevel,
                AppConfiguration.Enhancement.highlightCeilingLevel,
                accuracy: 0.5,
                "\(preset) 白点未压到 250 级"
            )
        }
    }

    func testClippedRatioWithinBudget() {
        let budget = recipe.highlightClippedBudget
        XCTAssertEqual(budget, 0.003, accuracy: 1e-9)
        for preset in TonePreset.allCases {
            let ratio = recipe.clippedRatio(of: preset.curve)
            XCTAssertEqual(
                ratio,
                0,
                accuracy: 1e-9,
                "\(preset) 出现 >250 级的裁切像素，占比 \(ratio)"
            )
            XCTAssertTrue(recipe.satisfiesStyleSpec(preset.curve), "\(preset) 未通过风格验收")
        }
    }

    func testShoulderIsSofterThanMidtone() {
        // 肩部（0.75→1.00）斜率必须明显小于中频段，才叫「滚降」而不是硬截。
        for preset in TonePreset.allCases {
            let curve = preset.curve
            let shoulderSlope = (curve.value(at: 1.0) - curve.value(at: 0.75)) / 0.25
            let midSlope = (curve.value(at: 0.5) - curve.value(at: 0.25)) / 0.25
            XCTAssertGreaterThan(midSlope, 1.0, "\(preset) 中频段不厚")
            XCTAssertLessThan(shoulderSlope, 0.8, "\(preset) 肩部滚降不足")
            XCTAssertLessThan(shoulderSlope, midSlope, "\(preset) 肩部未比中段更软")
        }
    }

    // MARK: - 黑位抬升（TR-3.5.25）

    func testBlackFloorLiftedIntoRange() {
        let range = AppConfiguration.Enhancement.blackLiftLevelsRange
        XCTAssertEqual(range.lowerBound, 5)
        XCTAssertEqual(range.upperBound, 10)

        for preset in TonePreset.allCases {
            let curve = preset.curve
            let floorLevel = recipe.publishedLevel(curveOutput: curve.value(at: 0))
            XCTAssertGreaterThan(floorLevel, 0, "\(preset) 仍为纯黑，暗部会被压死成黑洞")
            XCTAssertTrue(range.contains(floorLevel), "\(preset) 黑位 \(floorLevel) 级越界")
        }
    }

    func testDarkInputNeverMapsToZero() {
        // 曲线在极暗输入处也不得回落到 0 级，禁止纯黑裁切。
        for preset in TonePreset.allCases {
            let curve = preset.curve
            for step in 0...20 {
                let level = recipe.publishedLevel(curveOutput: curve.value(at: Double(step) / 1000))
                XCTAssertGreaterThan(level, 0, "\(preset) 暗部出现纯黑裁切")
            }
        }
    }

    // MARK: - 限幅饱和度（TR-3.5.26）

    func testSaturationIsLimitedNotBoosted() {
        // 全局 +S 的 1.2 已被移除，改为低强度轻饱和度。
        XCTAssertGreaterThan(recipe.vibrance, 0)
        XCTAssertLessThanOrEqual(recipe.vibrance, 0.36, "轻饱和度强度过高，霓虹会串色")

        let plan = EnhancementService().makePlan(EnhancementRequest(
            meanLuma: 0.2,
            highlightRatio: 0.02,
            userEV: 1.0,
            iso: 800,
            effectiveFrameCount: 6
        ))
        XCTAssertEqual(plan.vibrance, recipe.vibrance, accuracy: 1e-9)
    }

    // MARK: - 保守 AWB（TR-3.5.27）

    func testNeutralSceneKeepsUnitGains() {
        let gains = WhiteBalanceRetention.conservative.gains(
            forMeanColor: SIMD3(0.4, 0.4, 0.4)
        )
        XCTAssertEqual(gains.x, 1, accuracy: 1e-9)
        XCTAssertEqual(gains.y, 1, accuracy: 1e-9)
        XCTAssertEqual(gains.z, 1, accuracy: 1e-9)
    }

    func testMissingStatisticsFallBackToUnitGains() {
        let gains = WhiteBalanceRetention.conservative.gains(forMeanColor: .zero)
        XCTAssertEqual(gains, SIMD3(repeating: 1))
    }

    func testRetentionOnlyAppliesFractionOfCorrection() {
        let retention = WhiteBalanceRetention.conservative
        // 取非暖光场景，隔离暖光守恒那一步，只验证「部分校正 + 等亮度归一化」。
        let mean = SIMD3(0.32, 0.40, 0.28)
        let luma = WhiteBalanceRetention.luma(of: mean)
        let fullGainB = luma / mean.z

        let gains = retention.gains(forMeanColor: mean)
        XCTAssertLessThan(gains.z, fullGainB, "未保留环境色温，被完全中性化")
        XCTAssertGreaterThan(gains.z, 1.0)

        // 强度 0.25 → 校正量为全量增益的 1/4 次幂；归一化后再按增益亮度折算回预期值。
        let naive = SIMD3(
            pow(luma / mean.x, retention.strength),
            pow(luma / mean.y, retention.strength),
            pow(fullGainB, retention.strength)
        )
        let expected = naive / WhiteBalanceRetention.luma(of: naive)
        XCTAssertEqual(gains.z, expected.z, accuracy: 1e-6)
    }

    func testGainsAreLumaNeutral() {
        // 白平衡不得兼做曝光补偿：增益的亮度权重必须归一。
        for mean in [SIMD3(0.50, 0.40, 0.28), SIMD3(0.20, 0.28, 0.52), SIMD3(0.35, 0.35, 0.30)] {
            let gains = WhiteBalanceRetention.conservative.gains(forMeanColor: mean)
            XCTAssertEqual(
                WhiteBalanceRetention.luma(of: gains),
                1.0,
                accuracy: 0.06,
                "增益整体偏离等亮度，等于额外改变曝光"
            )
        }
    }

    func testWarmSceneKeepsRedChannel() {
        // 路灯暖光场景：红通道增益不得被压到低于蓝通道，否则暖光变灰白。
        let gains = WhiteBalanceRetention.conservative.gains(
            forMeanColor: SIMD3(0.50, 0.40, 0.28)
        )
        XCTAssertGreaterThanOrEqual(gains.x, gains.z)

        // 并且必须整体保留暖调（红蓝比不因白平衡而降低）。
        XCTAssertGreaterThan(
            gains.x * 0.50,
            gains.z * 0.28,
            "保守白平衡把暖光抹平了"
        )
    }

    func testGainsStayBounded() {
        let range = AppConfiguration.Enhancement.whiteBalanceGainRange
        let extreme = [
            SIMD3(0.9, 0.05, 0.02),
            SIMD3(0.02, 0.05, 0.9),
            SIMD3(0.001, 0.4, 0.4)
        ]
        for mean in extreme {
            let gains = WhiteBalanceRetention.conservative.gains(forMeanColor: mean)
            for value in [gains.x, gains.y, gains.z] {
                XCTAssertTrue(range.contains(value), "白平衡增益 \(value) 越界")
            }
        }
    }

    // MARK: - 细节平衡（TR-3.5.28）

    func testDetailBalanceIsGentle() {
        XCTAssertLessThanOrEqual(recipe.sharpenAmount, 0.5, "锐化过强会出宽白边")
        XCTAssertLessThanOrEqual(recipe.sharpenRadius, 1.5, "锐化半径应短")
        XCTAssertGreaterThan(recipe.sharpenAmount, 0)

        // 最高频收紧：降噪滤镜保留值必须低于早期基线的 0.4。
        XCTAssertLessThan(recipe.highFrequencySuppression, 0.4)
        XCTAssertEqual(
            recipe.highFrequencySuppression,
            AppConfiguration.Enhancement.noiseHighFrequencySuppression,
            accuracy: 1e-9
        )
    }

    func testPresetsStillDistinct() {
        let curves = TonePreset.allCases.map { $0.curve.value(at: 0.5) }
        XCTAssertEqual(Set(curves.map { ($0 * 1000).rounded() }).count, 3, "预设失去区分度")
    }
}
