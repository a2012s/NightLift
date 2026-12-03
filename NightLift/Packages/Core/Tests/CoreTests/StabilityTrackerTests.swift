import XCTest
@testable import Core

final class StabilityTrackerTests: XCTestCase {

    private let still = AngularVelocity(x: 0.005, y: 0.005, z: 0.005)
    private let moving = AngularVelocity(x: 0.05, y: 0.05, z: 0.05)

    func testBecomesStableOnlyAfterHoldDuration() {
        var tracker = StabilityTracker(threshold: 0.02, holdDuration: 1.0)

        XCTAssertFalse(tracker.update(angularVelocity: still, at: 0.0))
        XCTAssertFalse(tracker.update(angularVelocity: still, at: 0.5))
        XCTAssertFalse(tracker.update(angularVelocity: still, at: 0.99))
        XCTAssertTrue(tracker.update(angularVelocity: still, at: 1.0))
    }

    func testMovementResetsHeldDuration() {
        var tracker = StabilityTracker(threshold: 0.02, holdDuration: 1.0)

        XCTAssertFalse(tracker.update(angularVelocity: still, at: 0.0))
        XCTAssertFalse(tracker.update(angularVelocity: still, at: 0.8))
        XCTAssertFalse(tracker.update(angularVelocity: moving, at: 0.9))
        XCTAssertFalse(tracker.update(angularVelocity: still, at: 1.0))
        XCTAssertTrue(tracker.update(angularVelocity: still, at: 2.0))
    }

    func testResetClearsStability() {
        var tracker = StabilityTracker(threshold: 0.02, holdDuration: 1.0)
        _ = tracker.update(angularVelocity: still, at: 0.0)
        _ = tracker.update(angularVelocity: still, at: 1.0)
        XCTAssertTrue(tracker.isStable)

        tracker.reset()
        XCTAssertFalse(tracker.isStable)
    }
}
