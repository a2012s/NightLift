import XCTest
@testable import Core

final class OutputMetadataTests: XCTestCase {

    private var fixedDate: Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 3
        components.hour = 19
        components.minute = 5
        components.second = 7
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar.date(from: components)!
    }

    func testFilenameFormat() {
        let name = OutputFilenameBuilder.make(
            capturedAt: fixedDate,
            timeZone: TimeZone(identifier: "Asia/Shanghai")!
        )
        XCTAssertEqual(name, "20261203_190507_NightLift.jpg")
    }

    func testSameSecondSequenceSuffix() {
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        XCTAssertEqual(
            OutputFilenameBuilder.make(capturedAt: fixedDate, timeZone: timeZone, sequence: 2),
            "20261203_190507_2_NightLift.jpg"
        )
        XCTAssertEqual(
            OutputFilenameBuilder.make(capturedAt: fixedDate, timeZone: timeZone, sequence: 3),
            "20261203_190507_3_NightLift.jpg"
        )
    }

    func testEffectiveExposureUsesSynthesizedFrames() {
        let metadata = PhotoMetadata(
            capturedAt: fixedDate,
            deviceMake: "Apple",
            deviceModel: "iPhone",
            orientation: 6,
            pixelWidth: 4032,
            pixelHeight: 3024,
            synthesizedFrameCount: 6,
            plannedFrameCount: 8,
            frameDuration: 0.25,
            iso: 800,
            gainEV: 0.8,
            lensIdentifier: "wide",
            appVersion: "1.0.0"
        )
        XCTAssertEqual(metadata.effectiveExposureSeconds, 1.5, accuracy: 1e-9)
    }
}
