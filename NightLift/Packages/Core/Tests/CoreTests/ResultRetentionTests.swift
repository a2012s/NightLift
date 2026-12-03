import XCTest
@testable import Core

final class ResultRetentionTests: XCTestCase {

    /// TR-3.2.10：result 期间进入后台保留未保存成片 10 分钟。
    func testUnsavedResultBackgroundRetentionIsTenMinutes() {
        XCTAssertEqual(
            AppConfiguration.Result.unsavedBackgroundRetentionSeconds,
            600,
            accuracy: 0
        )
    }
}
