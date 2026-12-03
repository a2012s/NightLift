import XCTest
@testable import Core

final class NightErrorTests: XCTestCase {

    private var allErrors: [NightError] {
        [
            .sessionStartFailed(reason: "timeout"),
            .sessionInterrupted,
            .sessionRuntimeError(description: "code -1"),
            .deviceUnavailable,
            .planParameterOutOfRange(detail: "iso=0"),
            .unsupportedResolution(requested: .twentyFourMP, fallback: .twelveMP),
            .frameFormatUnconvertible,
            .insufficientFrames(accepted: 2, planned: 8),
            .alignmentFailed(validFrameCount: 0),
            .insufficientValidFrames(valid: 1, required: 3),
            .gpuPipelineCreationFailed(reason: "shader"),
            .outOfMemory(stage: "composition"),
            .compositionTimeout(elapsedSeconds: 5.2, limitSeconds: 5.0),
            .renderFailed(reason: "context"),
            .encodingFailed(reason: "jpeg"),
            .photoLibraryPermissionDenied,
            .photoLibraryWriteFailed(reason: "disk full")
        ]
    }

    func testEveryErrorHasUserMessageKeyAndDomain() {
        for error in allErrors {
            XCTAssertFalse(error.userMessageKey.isEmpty, "\(error)")
            XCTAssertTrue(error.userMessageKey.hasPrefix("error."), "\(error)")
            XCTAssertFalse(error.contextDescription.isEmpty, "\(error)")
        }
    }

    func testAllDomainsCovered() {
        let domains = Set(allErrors.map(\.domain))
        XCTAssertEqual(domains, Set(NightError.Domain.allCases))
    }

    func testRepresentativeMappings() {
        XCTAssertEqual(NightError.sessionStartFailed(reason: "").failureState, .error)
        XCTAssertEqual(NightError.sessionStartFailed(reason: "").recovery, .retry)

        XCTAssertEqual(NightError.sessionInterrupted.failureState, .idle)
        XCTAssertEqual(NightError.sessionInterrupted.recovery, .waitForRecovery)
        XCTAssertEqual(NightError.sessionInterrupted.userMessageKey, "error.session.interrupted")

        XCTAssertEqual(NightError.deviceUnavailable.recovery, .none)

        XCTAssertEqual(
            NightError.unsupportedResolution(requested: .fortyEightMP, fallback: nil).recovery,
            .automaticFallback
        )
        XCTAssertEqual(NightError.unsupportedResolution(requested: .fortyEightMP, fallback: nil).failureState, .idle)

        XCTAssertEqual(NightError.gpuPipelineCreationFailed(reason: "").recovery, .restartApp)
        XCTAssertEqual(NightError.photoLibraryPermissionDenied.recovery, .openSettings)
        XCTAssertEqual(NightError.photoLibraryPermissionDenied.failureState, .result)
        XCTAssertEqual(NightError.photoLibraryWriteFailed(reason: "").failureState, .result)
        XCTAssertEqual(NightError.compositionTimeout(elapsedSeconds: 1, limitSeconds: 2).recovery, .retry)
    }

    func testContextCarriesDiagnosticValues() {
        XCTAssertEqual(
            NightError.insufficientFrames(accepted: 2, planned: 8).contextDescription,
            "accepted=2,planned=8"
        )
        XCTAssertEqual(
            NightError.unsupportedResolution(requested: .twentyFourMP, fallback: .twelveMP).contextDescription,
            "requested=24MP,fallback=12MP"
        )
    }
}
