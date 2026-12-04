import XCTest
@testable import Core

private final class RecordingSink: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [LogEntry] = []

    func write(_ entry: LogEntry) {
        lock.lock()
        storage.append(entry)
        lock.unlock()
    }

    var entries: [LogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class LoggerTests: XCTestCase {

    func testRingBufferKeepsMostRecentEntries() {
        let logger = Logger(minimumLevel: .info, ringBufferCapacity: 3)
        logger.info("1")
        logger.info("2")
        logger.info("3")
        logger.info("4")

        XCTAssertEqual(logger.snapshot().map(\.message), ["2", "3", "4"])
    }

    func testDebugIsFilteredWhenMinimumLevelIsInfo() {
        let logger = Logger(minimumLevel: .info, ringBufferCapacity: 10)
        logger.debug("hidden")
        logger.info("visible")

        XCTAssertEqual(logger.snapshot().map(\.message), ["visible"])
    }

    func testInfoAndAboveReachSinks() {
        let logger = Logger(minimumLevel: .debug, ringBufferCapacity: 10)
        let sink = RecordingSink()
        logger.addSink(sink)

        logger.debug("d")
        logger.info("i")
        logger.warning("w")
        logger.error("e")

        XCTAssertEqual(sink.entries.map(\.level), [.info, .warning, .error])
        XCTAssertEqual(sink.entries.map(\.message), ["i", "w", "e"])
    }
}
