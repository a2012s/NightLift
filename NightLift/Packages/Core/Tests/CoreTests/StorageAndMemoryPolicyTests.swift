import XCTest
@testable import Core

final class StorageAndMemoryPolicyTests: XCTestCase {

    func testStorageRequirementUsesTripleEstimate() {
        XCTAssertEqual(
            StoragePreflight.requiredBytes(for: .twelveMP),
            Int64(12 * 1024 * 1024)
        )
        XCTAssertEqual(
            StoragePreflight.requiredBytes(for: .twentyFourMP),
            Int64(27 * 1024 * 1024)
        )
        XCTAssertTrue(
            StoragePreflight.hasSufficientSpace(
                for: .twentyFourMP,
                availableBytes: Int64(27 * 1024 * 1024)
            )
        )
        XCTAssertFalse(
            StoragePreflight.hasSufficientSpace(
                for: .twentyFourMP,
                availableBytes: Int64(26 * 1024 * 1024)
            )
        )
    }

    func testMemoryModeFollowsDegradationOrder() {
        let tier = AppConfiguration.ResolutionTier.twentyFourMP
        let standard = MemoryDegradationPolicy.estimatedPeakBytes(mode: .standard, tier: tier)
        let reduced = MemoryDegradationPolicy.estimatedPeakBytes(mode: .reducedPrecision, tier: tier)
        let segmented = MemoryDegradationPolicy.estimatedPeakBytes(mode: .segmented, tier: tier)
        let fallback = MemoryDegradationPolicy.estimatedPeakBytes(mode: .fallback12MP, tier: tier)

        XCTAssertGreaterThan(standard, reduced)
        XCTAssertGreaterThan(reduced, segmented)
        XCTAssertGreaterThan(segmented, fallback)

        XCTAssertEqual(MemoryDegradationPolicy.mode(tier: tier, availableBytes: standard), .standard)
        XCTAssertEqual(MemoryDegradationPolicy.mode(tier: tier, availableBytes: reduced), .reducedPrecision)
        XCTAssertEqual(MemoryDegradationPolicy.mode(tier: tier, availableBytes: segmented), .segmented)
        XCTAssertEqual(MemoryDegradationPolicy.mode(tier: tier, availableBytes: fallback), .fallback12MP)
    }

    func testQualityDegradationNotesOnlyForVisibleSteps() {
        XCTAssertNil(MemoryDegradationPolicy.qualityDegradation(for: .standard))
        XCTAssertNil(MemoryDegradationPolicy.qualityDegradation(for: .reducedPrecision))
        XCTAssertEqual(MemoryDegradationPolicy.qualityDegradation(for: .segmented), .segmented)
        XCTAssertEqual(MemoryDegradationPolicy.qualityDegradation(for: .fallback12MP), .twelveMP)
    }

    /// 2.5.2：有效帧 1–2 时必须向用户明示环境过暗。
    func testInsufficientFramesHasVisibleNote() {
        XCTAssertEqual(
            QualityDegradation.insufficientFrames.noteKey,
            "quality.insufficientFrames"
        )
    }
}
