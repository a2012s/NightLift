import XCTest
@testable import Core

final class PerformanceDegradationTests: XCTestCase {

    func testNominalKeepsNormalPolicy() {
        XCTAssertEqual(
            PerformanceDegradationPolicy.policy(thermal: .nominal, lowPower: false),
            .normal
        )
    }

    func testFairOnlyShowsHint() {
        let policy = PerformanceDegradationPolicy.policy(thermal: .fair, lowPower: false)
        XCTAssertNil(policy.previewFPS)
        XCTAssertEqual(policy.frameCapScale, 1.0)
        XCTAssertTrue(policy.allowsNewCapture)
        XCTAssertEqual(policy.reason, .thermalFair)
    }

    func testSeriousReducesFPSAndFrameCap() {
        let policy = PerformanceDegradationPolicy.policy(thermal: .serious, lowPower: false)
        XCTAssertEqual(policy.previewFPS, 15)
        XCTAssertEqual(policy.frameCapScale, 0.5)
        XCTAssertTrue(policy.allowsNewCapture)
        XCTAssertTrue(policy.disablesHighResolutionTier)
        XCTAssertEqual(policy.reason, .thermalSerious)
    }

    func testCriticalBlocksNewCapture() {
        let policy = PerformanceDegradationPolicy.policy(thermal: .critical, lowPower: false)
        XCTAssertFalse(policy.allowsNewCapture)
        XCTAssertEqual(policy.reason, .thermalCritical)
        // 已开始的拍摄允许完成，因此帧数约束仍有效。
        XCTAssertEqual(policy.frameCapScale, 0.5)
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
