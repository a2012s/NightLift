import XCTest
@testable import Core

/// 滤镜规划层（TR-3.5.29 ~ TR-3.5.32）的行为门禁。
///
/// 这一层是纯函数，渲染层只读结果，所以场景分流与强度衰减的正确性必须在这里锁死：
/// - 夜间人像不能因为「夜景」丢掉磨皮（这是正交标志而非三选一枚举的原因）
/// - 暖木色背景不能被当成皮肤
/// - 肤色占比过高（误判）时只能信人脸框
/// - 高 ISO / 少帧必须衰减强度并保留下限
final class FilterPlannerTests: XCTestCase {

    private func signals(
        meanLuma: Double = 0.5,
        highlightRatio: Double = 0.02,
        faceCount: Int = 0,
        skinCoverage: Double = 0
    ) -> SceneSignals {
        SceneSignals(
            meanLuma: meanLuma,
            highlightRatio: highlightRatio,
            meanColor: SIMD3(0.5, 0.5, 0.5),
            faceCount: faceCount,
            skinCoverage: skinCoverage
        )
    }

    // MARK: - 场景分流

    func testNeutralDisablesEveryStage() {
        let plan = FilterPlanBuilder.make(
            kind: .neutral,
            signals: signals(faceCount: 1),
            iso: 100,
            effectiveFrameCount: 16
        )
        XCTAssertFalse(plan.needsPortraitStage)
        XCTAssertFalse(plan.needsLandscapeStage)
        XCTAssertTrue(plan.flags == .none)
    }

    func testNightPortraitKeepsSkinSmoothingAndDropsLandscape() {
        let plan = FilterPlanBuilder.make(
            kind: .auto,
            signals: signals(meanLuma: 0.12, faceCount: 1, skinCoverage: 0.05),
            iso: 400,
            effectiveFrameCount: 12
        )
        XCTAssertTrue(plan.flags.isPortrait)
        XCTAssertFalse(plan.flags.prefersLandscapeStyle)
        // 夜景 + 人像：磨皮必须生效，风景增益必须让位。
        XCTAssertTrue(plan.needsPortraitStage)
        XCTAssertFalse(plan.needsLandscapeStage)
    }

    func testWarmBackgroundWithoutFaceIsNotPortrait() {
        let plan = FilterPlanBuilder.make(
            kind: .auto,
            signals: signals(meanLuma: 0.55, faceCount: 0, skinCoverage: 0.01),
            iso: 100,
            effectiveFrameCount: 16
        )
        XCTAssertFalse(plan.flags.isPortrait)
        XCTAssertTrue(plan.flags.prefersLandscapeStyle)
        XCTAssertTrue(plan.needsLandscapeStage)
    }

    func testOversizedSkinCoverageIsTreatedAsUnreliable() {
        let plan = FilterPlanBuilder.make(
            kind: .auto,
            signals: signals(meanLuma: 0.5, faceCount: 0, skinCoverage: 0.6),
            iso: 100,
            effectiveFrameCount: 16
        )
        XCTAssertFalse(plan.flags.skinCoverageReliable)
        XCTAssertFalse(plan.flags.isPortrait)
    }

    func testForcedPortraitWorksWithoutFace() {
        let plan = FilterPlanBuilder.make(
            kind: .portrait,
            signals: signals(meanLuma: 0.5, faceCount: 0, skinCoverage: 0.2),
            iso: 200,
            effectiveFrameCount: 16
        )
        XCTAssertTrue(plan.flags.isPortrait)
        XCTAssertTrue(plan.needsPortraitStage)
        XCTAssertFalse(plan.needsLandscapeStage)
    }

    // MARK: - 夜景街景的降级口径

    func testNightStreetKeepsOnlyWeakVignette() {
        let plan = FilterPlanBuilder.make(
            kind: .auto,
            signals: signals(meanLuma: 0.1, faceCount: 0, skinCoverage: 0),
            iso: 1600,
            effectiveFrameCount: 10
        )
        XCTAssertFalse(plan.flags.prefersLandscapeStyle)
        // 霓虹夜景：不通透、不提饱和，只留折减后的弱暗角。
        XCTAssertEqual(plan.landscape.clarityAmount, 0, accuracy: 1e-9)
        XCTAssertEqual(plan.landscape.hueSaturationAmount, 0, accuracy: 1e-9)
        XCTAssertEqual(plan.landscape.dehazeAmount, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(plan.landscape.vignetteIntensity, 0)
        XCTAssertLessThanOrEqual(
            plan.landscape.vignetteIntensity,
            AppConfiguration.Filter.landscapeVignetteIntensity
                * AppConfiguration.Filter.nightVignetteScale
        )
    }

    // MARK: - 强度衰减

    func testStrengthDecaysWithISOButKeepsFloor() {
        let low = FilterStrengthProfile.resolve(iso: 100, effectiveFrameCount: 16)
        XCTAssertEqual(low.portraitScale, 1, accuracy: 1e-9)

        let high = FilterStrengthProfile.resolve(iso: 3200, effectiveFrameCount: 16)
        XCTAssertEqual(
            high.portraitScale,
            AppConfiguration.Filter.portraitScaleFloor,
            accuracy: 1e-9
        )

        let beyond = FilterStrengthProfile.resolve(iso: 12800, effectiveFrameCount: 16)
        XCTAssertEqual(
            beyond.portraitScale,
            AppConfiguration.Filter.portraitScaleFloor,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            beyond.landscapeScale,
            AppConfiguration.Filter.landscapeScaleFloor,
            accuracy: 1e-9
        )
    }

    func testStrengthDecaysWithTooFewFrames() {
        let single = FilterStrengthProfile.resolve(iso: 100, effectiveFrameCount: 1)
        // 单帧时 1 × 1/8 = 0.125 低于下限，被 portraitScaleFloor 抬起，避免强度抖动跳变。
        XCTAssertEqual(
            single.portraitScale,
            AppConfiguration.Filter.portraitScaleFloor,
            accuracy: 1e-9
        )

        let many = FilterStrengthProfile.resolve(
            iso: 100,
            effectiveFrameCount: Int(AppConfiguration.Filter.portraitFrameCountFullEffect)
        )
        XCTAssertEqual(many.portraitScale, 1, accuracy: 1e-9)
    }

    func testDehazeOnlyInBrightLowISO() {
        XCTAssertEqual(
            FilterStrengthProfile.resolve(iso: 100, effectiveFrameCount: 16, meanLuma: 0.6).dehazeScale,
            1,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            FilterStrengthProfile.resolve(iso: 800, effectiveFrameCount: 16, meanLuma: 0.6).dehazeScale,
            0,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            FilterStrengthProfile.resolve(iso: 100, effectiveFrameCount: 16, meanLuma: 0.2).dehazeScale,
            0,
            accuracy: 1e-9
        )
    }

    func testScaledPortraitConvergesDetailTowardOne() {
        let full = PortraitRecipe.standard
        let weak = full.scaled(by: AppConfiguration.Filter.portraitScaleFloor)
        XCTAssertGreaterThan(weak.smoothingKeepDetail, full.smoothingKeepDetail)
        XCTAssertLessThan(weak.smoothingRadiusRatio, full.smoothingRadiusRatio)
        XCTAssertLessThan(weak.vibranceBoost, full.vibranceBoost)
        // 缩放后仍必须启用掩码，否则掩码分支整段被跳过。
        XCTAssertTrue(weak.skinMaskEnabled)
        XCTAssertFalse(weak.isIdentity)
    }

    // MARK: - 色相带

    func testHueBandWeightFallsOffOutsideFeather() {
        let sky = HueBand.sky
        XCTAssertEqual(sky.weight(forHueDegrees: sky.centerDegrees), 1, accuracy: 1e-9)
        XCTAssertEqual(sky.weight(forHueDegrees: sky.centerDegrees + 60), 0, accuracy: 1e-9)
        // 跨 0° 回绕：220° 与 10° 的短弧距离是 150°，早已出带。
        XCTAssertEqual(sky.weight(forHueDegrees: 10), 0, accuracy: 1e-9)
        let inner = sky.weight(forHueDegrees: sky.centerDegrees + sky.halfWidthDegrees)
        XCTAssertEqual(inner, 1, accuracy: 1e-9)
    }
}
