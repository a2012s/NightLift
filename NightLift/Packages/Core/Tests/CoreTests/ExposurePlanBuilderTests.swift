import XCTest
@testable import Core

final class ExposurePlanBuilderTests: XCTestCase {

    private func makeFormat(
        minExposure: Double = 1.0 / 8000.0,
        maxExposure: Double = 1.0,
        minISO: Double = 50,
        maxISO: Double = 12800,
        minFrameInterval: Double = 1.0 / 30.0,
        focalLength: Double = 24
    ) -> FormatCapabilities {
        FormatCapabilities(
            minExposureDuration: minExposure,
            maxExposureDuration: maxExposure,
            minISO: minISO,
            maxISO: maxISO,
            minFrameInterval: minFrameInterval,
            equivalentFocalLength: focalLength
        )
    }

    // MARK: - TR-3.3.3 目标偏移自检用例

    func testTargetOffsetSelfCheckTable() throws {
        let expectations: [(autoOffset: Double, userEV: Double, expectedOffset: Double)] = [
            (-2.0, 0.8, -2.8),
            (-2.0, 0.0, -2.0),
            (0.0, 2.0, -2.0),
            (0.0, -1.0, 1.0),
            (0.0, -3.0, 2.0)
        ]
        for item in expectations {
            let input = ExposurePlanInput(
                autoExposureDuration: 1.0 / 60.0,
                autoISO: 100,
                exposureTargetOffset: item.autoOffset,
                userEVCompensation: item.userEV,
                isStable: false,
                tier: .twelveMP,
                format: makeFormat()
            )
            let plan = try ExposurePlanBuilder.makePlan(input)
            XCTAssertEqual(plan.targetOffsetEV, item.expectedOffset, accuracy: 1e-9, "case \(item)")

            let baseExposure = (1.0 / 60.0) * 100
            let expectedMultiplier = pow(2.0, -item.expectedOffset)
            XCTAssertEqual(
                plan.targetExposure / baseExposure,
                expectedMultiplier,
                accuracy: 1e-6,
                "case \(item)"
            )
        }
    }

    // MARK: - TR-3.3.5 快门上限

    func testHandheldShutterCeiling() throws {
        let cases: [(focalLength: Double, expected: Double)] = [
            (24, 1.0 / 8.0),
            (48, 3.0 / 48.0),
            (13, 1.0 / 8.0)
        ]
        for item in cases {
            let input = ExposurePlanInput(
                autoExposureDuration: 1.0 / 60.0,
                autoISO: 200,
                exposureTargetOffset: 0,
                userEVCompensation: 0,
                isStable: false,
                tier: .twelveMP,
                format: makeFormat(focalLength: item.focalLength)
            )
            let plan = try ExposurePlanBuilder.makePlan(input)
            XCTAssertEqual(plan.frameDuration, item.expected, accuracy: 1e-9, "f=\(item.focalLength)")
        }
    }

    func testStableShutterCeiling() throws {
        let input = ExposurePlanInput(
            autoExposureDuration: 1.0 / 60.0,
            autoISO: 200,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: true,
            tier: .twelveMP,
            format: makeFormat()
        )
        let plan = try ExposurePlanBuilder.makePlan(input)
        XCTAssertEqual(plan.frameDuration, 0.5, accuracy: 1e-9)
    }

    func testShutterCeilingClampedByFormatMaxExposure() throws {
        let input = ExposurePlanInput(
            autoExposureDuration: 1.0 / 60.0,
            autoISO: 200,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: true,
            tier: .twelveMP,
            format: makeFormat(maxExposure: 0.1)
        )
        let plan = try ExposurePlanBuilder.makePlan(input)
        XCTAssertEqual(plan.frameDuration, 0.1, accuracy: 1e-9)
    }

    // MARK: - TR-3.3.7 明亮场景

    func testBrightSceneUsesMinExposureAndMinISO() throws {
        let input = ExposurePlanInput(
            autoExposureDuration: 1.0 / 8000.0,
            autoISO: 50,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: false,
            tier: .twelveMP,
            format: makeFormat()
        )
        let plan = try ExposurePlanBuilder.makePlan(input)
        XCTAssertEqual(plan.frameDuration, 1.0 / 8000.0, accuracy: 1e-12)
        XCTAssertEqual(plan.iso, 50, accuracy: 1e-9)
    }

    // MARK: - TR-3.3.8 自动时长档位

    func testAutomaticDurationHandheldBuckets() throws {
        let cases: [(shutter: Double, iso: Double, expected: Double)] = [
            (1.0 / 10.0, 5000, 3.0),
            (1.0 / 25.0, 5000, 2.0),
            (1.0 / 100.0, 100, 1.0)
        ]
        for item in cases {
            let input = ExposurePlanInput(
                autoExposureDuration: item.shutter,
                autoISO: item.iso,
                exposureTargetOffset: 0,
                userEVCompensation: 0,
                isStable: false,
                tier: .twelveMP,
                format: makeFormat()
            )
            let plan = try ExposurePlanBuilder.makePlan(input)
            XCTAssertEqual(plan.duration, item.expected, accuracy: 1e-9, "case \(item)")
        }
    }

    func testAutomaticDurationStableBuckets() throws {
        let cases: [(shutter: Double, iso: Double, expected: Double)] = [
            (1.0 / 10.0, 5000, 10.0),
            (1.0 / 25.0, 5000, 6.0),
            (1.0 / 100.0, 100, 3.0)
        ]
        for item in cases {
            let input = ExposurePlanInput(
                autoExposureDuration: item.shutter,
                autoISO: item.iso,
                exposureTargetOffset: 0,
                userEVCompensation: 0,
                isStable: true,
                tier: .twelveMP,
                format: makeFormat()
            )
            let plan = try ExposurePlanBuilder.makePlan(input)
            XCTAssertEqual(plan.duration, item.expected, accuracy: 1e-9, "case \(item)")
        }
    }

    // MARK: - TR-3.3.9 手动时长

    func testManualDurationOverridesAndClamps() throws {
        let cases: [(manual: Double, expected: Double)] = [
            (3.0, 3.0),
            (7.5, 7.5),
            (0.1, 0.5),
            (60, 30)
        ]
        for item in cases {
            let input = ExposurePlanInput(
                autoExposureDuration: 1.0 / 25.0,
                autoISO: 5000,
                exposureTargetOffset: 0,
                userEVCompensation: 0,
                isStable: false,
                tier: .twelveMP,
                format: makeFormat(),
                manualDuration: item.manual
            )
            let plan = try ExposurePlanBuilder.makePlan(input)
            XCTAssertEqual(plan.duration, item.expected, accuracy: 1e-9, "manual \(item.manual)")
        }
    }

    // MARK: - TR-3.3.10 / TR-3.3.11 帧数

    func testFrameCountRespectsTierCap() throws {
        // 12MP：30s / 0.5s = 60 → 上限 32
        let twelve = ExposurePlanInput(
            autoExposureDuration: 1.0 / 25.0,
            autoISO: 5000,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: true,
            tier: .twelveMP,
            format: makeFormat(),
            manualDuration: 30
        )
        XCTAssertEqual(try ExposurePlanBuilder.makePlan(twelve).frameCount, 32)

        // 24MP：上限 16
        let twentyFour = ExposurePlanInput(
            autoExposureDuration: 1.0 / 25.0,
            autoISO: 5000,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: true,
            tier: .twentyFourMP,
            format: makeFormat(),
            manualDuration: 30
        )
        XCTAssertEqual(try ExposurePlanBuilder.makePlan(twentyFour).frameCount, 16)

        // 48MP：单帧路径
        let fortyEight = ExposurePlanInput(
            autoExposureDuration: 1.0 / 25.0,
            autoISO: 5000,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: true,
            tier: .fortyEightMP,
            format: makeFormat(),
            manualDuration: 30
        )
        XCTAssertEqual(try ExposurePlanBuilder.makePlan(fortyEight).frameCount, 1)
    }

    func testShortManualPlanKeepsOneOrTwoFramesForFallback() throws {
        // 稳定 + 0.5s/1.0s 手动时长：0.5s 快门对应 1/2 帧，不再抬到 3 帧。
        let oneFrame = ExposurePlanInput(
            autoExposureDuration: 1.0 / 25.0,
            autoISO: 5000,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: true,
            tier: .twelveMP,
            format: makeFormat(),
            manualDuration: 0.5
        )
        XCTAssertEqual(try ExposurePlanBuilder.makePlan(oneFrame).frameCount, 1)

        let twoFrames = ExposurePlanInput(
            autoExposureDuration: 1.0 / 25.0,
            autoISO: 5000,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: true,
            tier: .twelveMP,
            format: makeFormat(),
            manualDuration: 1.0
        )
        XCTAssertEqual(try ExposurePlanBuilder.makePlan(twoFrames).frameCount, 2)
    }

    func testFrameCountUsesLargerOfFrameDurationAndMinInterval() throws {
        let input = ExposurePlanInput(
            autoExposureDuration: 1.0 / 100.0,
            autoISO: 100,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: false,
            tier: .twelveMP,
            format: makeFormat(maxExposure: 1.0 / 120.0, minFrameInterval: 1.0 / 60.0),
            manualDuration: 1.0
        )
        // 快门被 format 上限压到 1/120，短于 1/60 的最短帧间隔：
        // 1.0 / (1/60) = 60 → 受 12MP 上限 32 约束
        let plan = try ExposurePlanBuilder.makePlan(input)
        XCTAssertEqual(plan.frameCount, 32)
    }

    // MARK: - 边界与校验

    func testOutputStaysWithinFormatBoundsForMatrix() throws {
        let focalLengths: [Double] = [13, 24, 48]
        let offsets: [Double] = [-2.0, 0, 1.5]
        for focal in focalLengths {
            for offset in offsets {
                for stable in [true, false] {
                    let format = makeFormat(maxISO: 6400, focalLength: focal)
                    let input = ExposurePlanInput(
                        autoExposureDuration: 1.0 / 30.0,
                        autoISO: 800,
                        exposureTargetOffset: offset,
                        userEVCompensation: 0.8,
                        isStable: stable,
                        tier: .twelveMP,
                        format: format
                    )
                    let plan = try ExposurePlanBuilder.makePlan(input)
                    XCTAssertTrue((format.minExposureDuration...format.maxExposureDuration).contains(plan.frameDuration))
                    XCTAssertTrue((format.minISO...format.maxISO).contains(plan.iso))
                    let range = AppConfiguration.FramePlan.frameCountRange(for: .twelveMP)
                    XCTAssertTrue(range.contains(plan.frameCount))
                    XCTAssertTrue((0.5...30.0).contains(plan.duration))
                }
            }
        }
    }

    func testInvalidFormatThrowsPlanError() {
        let invalid = FormatCapabilities(
            minExposureDuration: 0,
            maxExposureDuration: 1,
            minISO: 50,
            maxISO: 6400,
            minFrameInterval: 1.0 / 30.0,
            equivalentFocalLength: 24
        )
        let input = ExposurePlanInput(
            autoExposureDuration: 1.0 / 60.0,
            autoISO: 100,
            exposureTargetOffset: 0,
            userEVCompensation: 0,
            isStable: false,
            tier: .twelveMP,
            format: invalid
        )
        XCTAssertThrowsError(try ExposurePlanBuilder.makePlan(input)) { error in
            guard case NightError.planParameterOutOfRange = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }
}
