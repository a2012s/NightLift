import XCTest
@testable import Core

final class CaptureRoutingTests: XCTestCase {

    // MARK: - 档位回退（FR-2.3.3）

    func testSupportedTierIsKept() {
        let resolution = ResolutionTierPolicy.resolve(
            requested: .twelveMP,
            available: [.twelveMP, .twentyFourMP]
        )
        XCTAssertEqual(resolution, TierResolution(tier: .twelveMP, didFallback: false))
    }

    func testFallbackToNearestAvailableTier() {
        XCTAssertEqual(
            ResolutionTierPolicy.resolve(requested: .twentyFourMP, available: [.twelveMP]),
            TierResolution(tier: .twelveMP, didFallback: true)
        )
        // 设备只提供非可选档位时，白名单内无候选，返回 nil。
        XCTAssertNil(
            ResolutionTierPolicy.resolve(requested: .twelveMP, available: [.twentyFourMP])
        )
    }

    func testEmptyAvailableReturnsNil() {
        XCTAssertNil(ResolutionTierPolicy.resolve(requested: .twelveMP, available: []))
    }

    func testHighResTiersAreNotSelectable() {
        XCTAssertFalse(ResolutionTierPolicy.selectableTiers.contains(.twentyFourMP))
        XCTAssertFalse(ResolutionTierPolicy.selectableTiers.contains(.fortyEightMP))
        XCTAssertEqual(
            ResolutionTierPolicy.selectable(from: [.twelveMP, .twentyFourMP, .fortyEightMP]),
            [.twelveMP]
        )
        XCTAssertEqual(
            ResolutionTierPolicy.resolve(requested: .fortyEightMP, available: [.twelveMP, .twentyFourMP]),
            TierResolution(tier: .twelveMP, didFallback: true)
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
