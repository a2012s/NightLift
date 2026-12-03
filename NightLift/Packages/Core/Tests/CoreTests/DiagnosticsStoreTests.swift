import XCTest
@testable import Core

final class DiagnosticsStoreTests: XCTestCase {

    func testAggregatesFallbackTimeoutAndRates() {
        let store = DiagnosticsStore()
        store.record(CaptureSessionDiagnostics(tier: "12MP", mergedFrames: 2, plannedFrames: 8))
        store.record(CaptureSessionDiagnostics(tier: "12MP", mergedFrames: 8, plannedFrames: 8))
        store.recordTimeout()

        let snapshot = store.snapshot()
        XCTAssertEqual(snapshot.captureAttempts, 3)
        XCTAssertEqual(snapshot.fallbackSessions, 1)
        XCTAssertEqual(snapshot.timeoutSessions, 1)
        XCTAssertEqual(snapshot.fallbackRate, 1.0 / 3.0, accuracy: 1e-12)
        XCTAssertEqual(snapshot.timeoutRate, 1.0 / 3.0, accuracy: 1e-12)
    }

    func testTimedOutSessionCountsOnce() {
        let store = DiagnosticsStore()
        store.record(
            CaptureSessionDiagnostics(tier: "12MP", mergedFrames: 6, plannedFrames: 8),
            timedOut: true
        )

        let snapshot = store.snapshot()
        XCTAssertEqual(snapshot.captureAttempts, 1)
        XCTAssertEqual(snapshot.timeoutSessions, 1)
        XCTAssertEqual(snapshot.timeoutRate, 1.0, accuracy: 1e-12)
    }

    func testEmptyStoreHasZeroRates() {
        let snapshot = DiagnosticsStore().snapshot()
        XCTAssertEqual(snapshot.fallbackRate, 0)
        XCTAssertEqual(snapshot.timeoutRate, 0)
    }

    func testPermissionAndThermalDistribution() {
        let store = DiagnosticsStore()
        store.recordPermissionDenied(kind: "camera")
        store.recordPermissionDenied(kind: "camera")
        store.recordPermissionDenied(kind: "photoAdd")
        store.recordThermal("nominal")
        store.recordThermal("fair")
        store.recordThermal("nominal")

        let snapshot = store.snapshot()
        XCTAssertEqual(snapshot.permissionDenials["camera"], 2)
        XCTAssertEqual(snapshot.permissionDenials["photoAdd"], 1)
        XCTAssertEqual(snapshot.thermalDistribution["nominal"], 2)
        XCTAssertEqual(snapshot.thermalDistribution["fair"], 1)
    }

    func testSessionHistoryIsLimited() {
        let store = DiagnosticsStore()
        for index in 0..<25 {
            store.record(CaptureSessionDiagnostics(
                capturedAt: Date(timeIntervalSince1970: Double(index)),
                tier: "12MP",
                mergedFrames: 4,
                plannedFrames: 8
            ))
        }

        let sessions = store.snapshot().recentSessions
        XCTAssertEqual(sessions.count, AppConfiguration.Diagnostics.recentSessionLimit)
        XCTAssertEqual(sessions.first?.capturedAt, Date(timeIntervalSince1970: 5))
        XCTAssertEqual(sessions.last?.capturedAt, Date(timeIntervalSince1970: 24))
    }

    func testPersistenceRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("json")
        defer { try? FileManager.default.removeItem(at: url) }

        let store = DiagnosticsStore(persistenceURL: url)
        store.record(CaptureSessionDiagnostics(
            tier: "24MP",
            mergedFrames: 6,
            plannedFrames: 8,
            processingDropped: 2,
            rejectionReasons: ["sharpness": 1, "alignment": 1]
        ))
        store.recordTimeout()
        store.recordPermissionDenied(kind: "camera")
        store.recordThermal("serious")

        let reloaded = DiagnosticsStore(persistenceURL: url).snapshot()
        XCTAssertEqual(reloaded.captureAttempts, 2)
        XCTAssertEqual(reloaded.timeoutSessions, 1)
        XCTAssertEqual(reloaded.permissionDenials["camera"], 1)
        XCTAssertEqual(reloaded.thermalDistribution["serious"], 1)
        XCTAssertEqual(reloaded.recentSessions.count, 1)
        XCTAssertEqual(reloaded.recentSessions.first?.processingDropped, 2)
        XCTAssertEqual(reloaded.recentSessions.first?.rejectionReasons?["sharpness"], 1)
        XCTAssertEqual(reloaded.recentSessions.first?.rejectionReasons?["alignment"], 1)
    }

    func testResetClearsAggregates() {
        let store = DiagnosticsStore()
        store.record(CaptureSessionDiagnostics(tier: "12MP", mergedFrames: 1, plannedFrames: 8))
        store.recordTimeout()
        store.recordPermissionDenied(kind: "camera")
        store.recordThermal("fair")
        store.reset()

        let snapshot = store.snapshot()
        XCTAssertEqual(snapshot.captureAttempts, 0)
        XCTAssertEqual(snapshot.fallbackSessions, 0)
        XCTAssertEqual(snapshot.timeoutSessions, 0)
        XCTAssertTrue(snapshot.permissionDenials.isEmpty)
        XCTAssertTrue(snapshot.thermalDistribution.isEmpty)
        XCTAssertTrue(snapshot.recentSessions.isEmpty)
    }
}
