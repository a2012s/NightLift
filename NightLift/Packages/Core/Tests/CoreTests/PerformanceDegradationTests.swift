import XCTest
@testable import Core

final class PerformanceDegradationTests: XCTestCase {

    func testNominalKeepsNormalPolicy() {
        XCTAssertEqual(
            PerformanceDegradationPolicy.policy(thermal: .nominal, lowPower: false),
            .normal
        )
    }

    func testFairAppliesMildReduction() {
        // 热治理修正：fair 不再是「只提示、零动作」，而是先温和削掉取景帧率与帧数预算，
        // 避免降载全部堆到 serious（那时相机往往已接近被系统限流）。
        let policy = PerformanceDegradationPolicy.policy(thermal: .fair, lowPower: false)
        XCTAssertEqual(policy.previewFPS, 24)
        XCTAssertEqual(policy.frameCapScale, 0.85, accuracy: 0.0001)
        XCTAssertTrue(policy.allowsNewCapture)
        XCTAssertFalse(policy.forcesTwelveMP)
        XCTAssertFalse(policy.disablesNoiseReduction)
        XCTAssertEqual(policy.reason, .thermalFair)
    }

    func testSeriousReducesFPSAndFrameCap() {
        let policy = PerformanceDegradationPolicy.policy(thermal: .serious, lowPower: false)
        XCTAssertEqual(policy.previewFPS, 15)
        XCTAssertEqual(policy.frameCapScale, 0.5)
        XCTAssertTrue(policy.allowsNewCapture)
        XCTAssertTrue(policy.disablesHighResolutionTier)
        XCTAssertTrue(policy.forcesTwelveMP)
        XCTAssertTrue(policy.disablesNoiseReduction)
        XCTAssertEqual(policy.reason, .thermalSerious)
    }

    func testCriticalBlocksNewCapture() {
        let policy = PerformanceDegradationPolicy.policy(thermal: .critical, lowPower: false)
        XCTAssertFalse(policy.allowsNewCapture)
        XCTAssertTrue(policy.forcesTwelveMP)
        XCTAssertTrue(policy.disablesNoiseReduction)
        XCTAssertEqual(policy.reason, .thermalCritical)
        // 已开始的拍摄允许完成，因此帧数约束仍有效。
        XCTAssertEqual(policy.frameCapScale, 0.5)
    }

    func testNominalDoesNotForceTwelveMPOrDisableNoiseReduction() {
        let policy = PerformanceDegradationPolicy.policy(thermal: .nominal, lowPower: false)
        XCTAssertFalse(policy.forcesTwelveMP)
        XCTAssertFalse(policy.disablesNoiseReduction)
    }

    // MARK: - 连续拍摄冷却

    func testCooldownTriggersAtThreshold() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracker = CaptureCooldownTracker(threshold: 3, cooldownSeconds: 8)
        XCTAssertFalse(tracker.recordCompletedCapture(at: start))
        XCTAssertFalse(tracker.recordCompletedCapture(at: start))
        XCTAssertTrue(tracker.recordCompletedCapture(at: start))
        XCTAssertTrue(tracker.isCoolingDown(at: start.addingTimeInterval(1)))
        XCTAssertEqual(tracker.completedCaptures, 0)
    }

    func testCooldownExpiresAfterDuration() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracker = CaptureCooldownTracker(threshold: 1, cooldownSeconds: 8)
        XCTAssertTrue(tracker.recordCompletedCapture(at: start))
        XCTAssertTrue(tracker.isCoolingDown(at: start.addingTimeInterval(7.9)))
        XCTAssertFalse(tracker.isCoolingDown(at: start.addingTimeInterval(8)))
        XCTAssertEqual(tracker.remainingCooldownSeconds(at: start.addingTimeInterval(3)), 5, accuracy: 1e-9)
    }

    func testCooldownCountsTransitionsNotCooldownState() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracker = CaptureCooldownTracker(threshold: 2, cooldownSeconds: 5)
        XCTAssertFalse(tracker.recordCompletedCapture(at: start))
        XCTAssertTrue(tracker.recordCompletedCapture(at: start))
        // 冷却期内再次记录（不应发生，但需保持计数正确重置）。
        XCTAssertFalse(tracker.recordCompletedCapture(at: start.addingTimeInterval(1)))
    }

    func testLowPowerModeDegradesIndependently() {
        let policy = PerformanceDegradationPolicy.policy(thermal: .nominal, lowPower: true)
        XCTAssertEqual(policy.previewFPS, 20)
        XCTAssertEqual(policy.frameCapScale, 0.5)
        XCTAssertTrue(policy.disablesHighResolutionTier)
        XCTAssertEqual(policy.reason, .lowPowerMode)
    }

    func testLowPowerPlusSeriousUsesStricterValues() {
        let policy = PerformanceDegradationPolicy.policy(thermal: .serious, lowPower: true)
        XCTAssertEqual(policy.previewFPS, 15)
        XCTAssertEqual(policy.frameCapScale, 0.5)
        XCTAssertEqual(policy.reason, .thermalSerious)
    }

    func testConsecutiveShotReducesFrameCap() {
        let policy = PerformanceDegradationPolicy.policy(
            thermal: .nominal,
            lowPower: false,
            secondsSinceLastCapture: 1.0
        )
        XCTAssertEqual(policy.frameCapScale, 0.75, accuracy: 1e-9)
        XCTAssertEqual(policy.reason, .consecutiveShot)
    }

    func testConsecutiveShotIgnoredWhenCaptureBlocked() {
        let policy = PerformanceDegradationPolicy.policy(
            thermal: .critical,
            lowPower: false,
            secondsSinceLastCapture: 1.0
        )
        XCTAssertEqual(policy.frameCapScale, 0.5)
    }
}
