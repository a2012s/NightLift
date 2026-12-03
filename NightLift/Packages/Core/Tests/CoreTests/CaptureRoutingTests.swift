import XCTest
@testable import Core

final class CaptureRoutingTests: XCTestCase {

    // MARK: - 档位回退（FR-2.3.3）

    func testSupportedTierIsKept() {
        let resolution = ResolutionTierPolicy.resolve(
            requested: .twentyFourMP,
            available: [.twelveMP, .twentyFourMP]
        )
        XCTAssertEqual(resolution, TierResolution(tier: .twentyFourMP, didFallback: false))
    }

    func testFallbackToNearestAvailableTier() {
        XCTAssertEqual(
            ResolutionTierPolicy.resolve(requested: .twentyFourMP, available: [.twelveMP]),
            TierResolution(tier: .twelveMP, didFallback: true)
        )
        XCTAssertEqual(
            ResolutionTierPolicy.resolve(requested: .twelveMP, available: [.twentyFourMP]),
            TierResolution(tier: .twentyFourMP, didFallback: true)
        )
    }

    func testEmptyAvailableReturnsNil() {
        XCTAssertNil(ResolutionTierPolicy.resolve(requested: .twelveMP, available: []))
    }

    func testFortyEightMPIsNotSelectable() {
        XCTAssertFalse(ResolutionTierPolicy.selectableTiers.contains(.fortyEightMP))
        XCTAssertEqual(
            ResolutionTierPolicy.selectable(from: [.twelveMP, .twentyFourMP, .fortyEightMP]),
            [.twelveMP, .twentyFourMP]
        )
        XCTAssertEqual(
            ResolutionTierPolicy.resolve(requested: .fortyEightMP, available: [.twelveMP, .twentyFourMP]),
            TierResolution(tier: .twentyFourMP, didFallback: true)
        )
    }

    // MARK: - 采集通道路由（TR-3.2.1 / D-1）

    func testTwelveMPPrefersVideoChannel() {
        XCTAssertEqual(
            CaptureChannelRouter.channel(for: .twelveMP, videoSupportsTier: true),
            .video
        )
        XCTAssertEqual(
            CaptureChannelRouter.channel(for: .twelveMP, videoSupportsTier: false),
            .photo
        )
    }

    func testTwentyFourMPAlwaysUsesPhotoChannel() {
        XCTAssertEqual(
            CaptureChannelRouter.channel(for: .twentyFourMP, videoSupportsTier: true),
            .photo
        )
        XCTAssertEqual(
            CaptureChannelRouter.channel(for: .twentyFourMP, videoSupportsTier: false),
            .photo
        )
    }

    // MARK: - 内存降级链（4.5.2）

    func testWithinBudgetReturnsNoStep() {
        let budget = AppConfiguration.Memory.peakBudgetMegabytes(for: .twentyFourMP)
        XCTAssertNil(
            MemoryBudgetPolicy.nextStep(
                tier: .twentyFourMP,
                measuredPeakMegabytes: budget
            )
        )
    }

    func testDegradationFollowsFixedOrder() {
        let overBudget = AppConfiguration.Memory.peakBudgetMegabytes(for: .twentyFourMP) + 1
        XCTAssertEqual(
            MemoryBudgetPolicy.nextStep(tier: .twentyFourMP, measuredPeakMegabytes: overBudget),
            .reduceIntermediatePrecision
        )
        XCTAssertEqual(
            MemoryBudgetPolicy.nextStep(
                tier: .twentyFourMP,
                measuredPeakMegabytes: overBudget,
                completedSteps: [.reduceIntermediatePrecision]
            ),
            .segmentedComposition
        )
        XCTAssertEqual(
            MemoryBudgetPolicy.nextStep(
                tier: .twentyFourMP,
                measuredPeakMegabytes: overBudget,
                completedSteps: [.reduceIntermediatePrecision, .segmentedComposition]
            ),
            .fallbackToTwelveMPUpscale
        )
        XCTAssertNil(
            MemoryBudgetPolicy.nextStep(
                tier: .twentyFourMP,
                measuredPeakMegabytes: overBudget,
                completedSteps: MemoryDegradationStep.allCases
            )
        )
    }
}
