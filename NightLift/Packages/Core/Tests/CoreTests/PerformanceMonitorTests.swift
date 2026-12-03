import XCTest
@testable import Core

final class PerformanceMonitorTests: XCTestCase {

    func testStageSummaryIsAveragedPerFrame() {
        let monitor = PerformanceMonitor()
        for _ in 0..<2 {
            monitor.record(stage: .prepare, seconds: 0.010)
            monitor.record(stage: .align, seconds: 0.060)
            monitor.record(stage: .merge, seconds: 0.030)
            monitor.recordProcessedFrame()
        }

        let summary = monitor.makeSummary()
        XCTAssertEqual(summary.formattedStageDurations, "100ms/帧：准备 10、对齐 60、合并 30")
        XCTAssertEqual(summary.averageSeconds(for: .align), 0.060, accuracy: 1e-12)
    }

    func testMemoryPeakKeepsMaximum() {
        let monitor = PerformanceMonitor()
        monitor.recordMemoryPeak(bytes: 50 * 1024 * 1024)
        monitor.recordMemoryPeak(bytes: 120 * 1024 * 1024)
        monitor.recordMemoryPeak(bytes: 80 * 1024 * 1024)

        XCTAssertEqual(monitor.makeSummary().memoryPeakBytes, 120 * 1024 * 1024)
    }

    func testSummaryIncludesFrameStatisticsAndTiming() {
        let monitor = PerformanceMonitor()
        monitor.recordWarmup(seconds: 0.9)
        monitor.recordPlannedCapture(seconds: 2.0)
        monitor.recordActualCapture(seconds: 2.1)
        monitor.recordFrameStatistics(FrameStatistics(merged: 8, rejected: 2, skipped: 1))
        monitor.record(stage: .encode, seconds: 0.2)
        monitor.recordProcessedFrame()

        let summary = monitor.makeSummary()
        XCTAssertEqual(summary.frameStatistics.totalSeen, 11)
        XCTAssertTrue(summary.formattedSummary.contains("帧 合并 8 / 拒绝 2 / 跳过 1"))
        XCTAssertTrue(summary.formattedSummary.contains("预热 900ms"))
        XCTAssertTrue(summary.formattedSummary.contains("编码 200"))
    }

    func testResetClearsState() {
        let monitor = PerformanceMonitor()
        monitor.record(stage: .prepare, seconds: 0.1)
        monitor.recordProcessedFrame()
        monitor.reset()

        let summary = monitor.makeSummary()
        XCTAssertEqual(summary.frameCount, 0)
        XCTAssertTrue(summary.stageTotals.isEmpty)
        XCTAssertEqual(summary.formattedStageDurations, "0ms/帧")
    }

    func testFrameStatisticsCarriesRejectionReasons() {
        let stats = FrameStatistics(
            merged: 5,
            rejected: 3,
            skipped: 1,
            rejectionReasons: ["sharpness": 2, "exposure": 1]
        )
        XCTAssertEqual(stats.totalSeen, 9)
        XCTAssertEqual(stats.rejectionReasons["sharpness"], 2)
        XCTAssertEqual(stats.rejectionReasons["exposure"], 1)
    }

    func testColdStartAndShutterBudgetChecks() {
        let monitor = PerformanceMonitor()
        monitor.recordColdStart(seconds: 1.9)
        monitor.recordShutterResponse(seconds: 0.18)
        var summary = monitor.makeSummary()
        XCTAssertEqual(summary.isColdStartWithinBudget, true)
        XCTAssertEqual(summary.isShutterResponseWithinBudget, true)
        XCTAssertTrue(summary.formattedSummary.contains("达标"))

        monitor.recordColdStart(seconds: 2.4)
        monitor.recordShutterResponse(seconds: 0.35)
        summary = monitor.makeSummary()
        XCTAssertEqual(summary.isColdStartWithinBudget, false)
        XCTAssertEqual(summary.isShutterResponseWithinBudget, false)
        XCTAssertTrue(summary.formattedSummary.contains("超预算"))
    }
}
