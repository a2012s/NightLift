import CoreVideo
import XCTest
@testable import Core

final class ToneStatisticsTests: XCTestCase {

    // MARK: - 亮度归一化（P0-1）

    func testGainLiftsDarkAndPullsDownBright() {
        let target = AppConfiguration.Enhancement.lumaTargetMedian
        let dark = LumaNormalizer.gain(median: target / 2)
        let bright = LumaNormalizer.gain(median: target * 2)

        XCTAssertGreaterThan(dark, 1)
        XCTAssertLessThan(bright, 1)
        // 未封顶时两者应按 EV 对称。
        XCTAssertEqual(dark * bright, 1, accuracy: 1e-9)
    }

    func testGainIsCappedByMaxEV() {
        let target = AppConfiguration.Enhancement.lumaTargetMedian
        let maxEV = AppConfiguration.Enhancement.lumaNormalizationMaxEV
        let cappedUp = LumaNormalizer.gain(median: target * 0.01)
        let cappedDown = LumaNormalizer.gain(median: target * 100)

        XCTAssertEqual(cappedUp, pow(2.0, maxEV), accuracy: 1e-9)
        XCTAssertEqual(cappedDown, pow(2.0, -maxEV), accuracy: 1e-9)
    }

    func testGainIsOneAtTargetAndBelowFloor() {
        let target = AppConfiguration.Enhancement.lumaTargetMedian
        XCTAssertEqual(LumaNormalizer.gain(median: target), 1, accuracy: 1e-9)
        // 近乎全黑：放弃归一化，不放大噪点。
        XCTAssertEqual(LumaNormalizer.gain(median: 0), 1, accuracy: 1e-9)
        XCTAssertEqual(LumaNormalizer.gain(median: 1e-6), 1, accuracy: 1e-9)
    }

    // MARK: - 黑电平锚定（P0-2）

    func testBlackAnchorIsConservativeAndCapped() {
        let ratio = AppConfiguration.Enhancement.lumaBlackAnchorRatio
        let cap = AppConfiguration.Enhancement.lumaBlackAnchorMax

        let mild = ToneStatistics(blackLevel: 0.01, medianLuma: 0.2, whiteLevel: 0.9)
        XCTAssertEqual(LumaNormalizer.blackAnchor(mild), 0.01 * ratio, accuracy: 1e-9)

        // 灰雾很重（p2 高达 0.3）也不能锚到上限之上。
        let fogged = ToneStatistics(blackLevel: 0.3, medianLuma: 0.5, whiteLevel: 0.95)
        XCTAssertEqual(LumaNormalizer.blackAnchor(fogged), cap, accuracy: 1e-9)

        XCTAssertEqual(LumaNormalizer.blackAnchor(.empty), 0, accuracy: 1e-9)
    }

    func testAnchoredLumaKeepsDarkRampAndWhite() {
        let plan = EnhancementService().makePlan(EnhancementRequest(
            meanLuma: 0.3,
            highlightRatio: 0,
            userEV: 0,
            iso: 1600,
            effectiveFrameCount: 4,
            toneStatistics: ToneStatistics(blackLevel: 0.05, medianLuma: 0.15, whiteLevel: 0.9)
        ))
        let anchor = plan.blackLevel
        XCTAssertGreaterThan(anchor, 0)
        // 锚点以下不是压成 0，而是压到斜坡上（P0-2：防暗部平台化）。
        XCTAssertGreaterThan(plan.blackAnchorRamp, 0)
        XCTAssertLessThan(plan.blackAnchorRamp, 0.25)

        // 纯黑仍是纯黑，锚点处与斜坡相接（两段连续），白点仍是白点。
        XCTAssertEqual(plan.anchoredLuma(0), 0, accuracy: 1e-9)
        XCTAssertEqual(plan.anchoredLuma(anchor), plan.blackAnchorRamp, accuracy: 1e-9)
        XCTAssertEqual(plan.anchoredLuma(1), 1, accuracy: 1e-5)
        // 锚点以下的暗部仍留有级差：p2 不会和纯黑同值。
        XCTAssertGreaterThan(plan.anchoredLuma(anchor * 0.5), 0)
        XCTAssertLessThan(plan.anchoredLuma(anchor * 0.5), plan.blackAnchorRamp)
        // 单调不减。
        var previous = plan.anchoredLuma(0)
        for step in 0...100 {
            let value = plan.anchoredLuma(Double(step) / 100)
            XCTAssertGreaterThanOrEqual(value, previous - 1e-9)
            previous = value
        }
    }

    func testPlanCarriesNormalizationGainAndEV() {
        let service = EnhancementService()
        let median = AppConfiguration.Enhancement.lumaTargetMedian / 2
        let statistics = ToneStatistics(
            blackLevel: 0.005,
            medianLuma: median,
            whiteLevel: 0.9
        )
        let plan = service.makePlan(EnhancementRequest(
            meanLuma: 0.6,
            highlightRatio: 0,
            userEV: 0,
            iso: 800,
            effectiveFrameCount: 8,
            toneStatistics: statistics
        ))

        XCTAssertGreaterThan(plan.lumaNormalizationGain, 1)
        XCTAssertEqual(plan.exposureGain, 1, accuracy: 1e-9)
        // 归一化增益要记进 EXIF 追溯口径。
        XCTAssertGreaterThan(plan.effectiveGainEV, 0)
        // 高光占比大时增益必须被撞顶预算压住，不能顶到 maxEV 的天花板。
        let cap = pow(2.0, AppConfiguration.Enhancement.lumaNormalizationMaxEV)
        XCTAssertLessThan(plan.lumaNormalizationGain, cap - 1e-9)
        XCTAssertGreaterThan(
            LumaNormalizer.predictedClippedRatio(statistics: statistics, scale: cap),
            AppConfiguration.Enhancement.highlightClippedBudget
        )
    }

    func testGuardedGainKeepsFullLiftWithoutHighlights() {
        // 片子里没有高光时，撞顶预测应该接近 0，增益不被无故压掉。
        let statistics = ToneStatistics(
            blackLevel: 0.005,
            medianLuma: AppConfiguration.Enhancement.lumaTargetMedian / 2,
            whiteLevel: 0.18,
            deepLevel: 0.003
        )
        let gain = LumaNormalizer.guardedGain(statistics: statistics)
        XCTAssertEqual(
            gain,
            pow(2.0, AppConfiguration.Enhancement.lumaNormalizationMaxEV),
            accuracy: 1e-6
        )
    }

    func testMissingStatisticsDegradesToNeutral() {
        let plan = EnhancementService().makePlan(EnhancementRequest(
            meanLuma: 0.6,
            highlightRatio: 0,
            userEV: 0,
            iso: 400,
            effectiveFrameCount: 8
        ))
        XCTAssertEqual(plan.lumaNormalizationGain, 1, accuracy: 1e-9)
        XCTAssertEqual(plan.blackLevel, 0, accuracy: 1e-9)
    }

    // MARK: - 合成帧统计口径

    func testToneStatisticsReadsLinearBuffer() throws {
        // 三段线性亮度：暗部 37.5%、中间调 43.75%、高光 18.75%，
        // 保证 p2 落暗段、p50 落中间调、p99.5 落高光段。
        let width = 16
        let height = 16
        let buffer = try makeLinearBuffer(width: width, height: height) { _, y in
            if y < 6 { return 0.02 }
            if y < 13 { return 0.2 }
            return 0.8
        }

        let stats = FrameColorStatistics.toneStatistics(of: buffer)
        // half（Float16）量化误差量级约 1e-3，断言按此容差匹配。
        XCTAssertEqual(stats.blackLevel, 0.02, accuracy: 1e-3)
        XCTAssertEqual(stats.medianLuma, 0.2, accuracy: 1e-3)
        XCTAssertEqual(stats.whiteLevel, 0.8, accuracy: 1e-3)
    }

    func testToneStatisticsSkipsNonCompositionBuffer() throws {
        // 非 rgba16Float 缓冲（如相机 420f 帧）不做统计，归一化退化到中性。
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            8,
            8,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let stats = FrameColorStatistics.toneStatistics(of: try XCTUnwrap(buffer))
        XCTAssertEqual(stats, .empty)
    }

    func testRobustMeanColorTrimsHighlights() throws {
        // 90% 暗背景 + 10% 极亮块：裁尾后均值应贴近暗背景而不是被亮块顶高。
        let width = 40
        let height = 40
        let buffer = try makeLinearBuffer(width: width, height: height) { x, _ in
            x < 36 ? 0.2 : 1.0
        }

        let robust = FrameColorStatistics.robustMeanColor(of: buffer)
        let plain = FrameColorStatistics.meanColor(of: buffer)

        let robustLuma = 0.2126 * robust.x + 0.7152 * robust.y + 0.0722 * robust.z
        let plainLuma = 0.2126 * plain.x + 0.7152 * plain.y + 0.0722 * plain.z

        XCTAssertLessThan(robustLuma, plainLuma)
        XCTAssertGreaterThan(robustLuma, 0)
    }

    // MARK: - Helper

    private func makeLinearBuffer(
        width: Int,
        height: Int,
        value: (Int, Int) -> Double
    ) throws -> CVPixelBuffer {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_64RGBAHalf,
            attributes as CFDictionary,
            &buffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(buffer)

        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixelBuffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixelBuffer))
        // 与生产读取口径一致：64RGBAHalf 每通道 2 字节，按 Float16 写入。
        let bytes = base.assumingMemoryBound(to: Float16.self)
        let rowElems = CVPixelBufferGetBytesPerRow(pixelBuffer) / MemoryLayout<Float16>.size

        for y in 0..<height {
            for x in 0..<width {
                let level = Float16(value(x, y))
                let offset = y * rowElems + x * 4
                bytes[offset] = level
                bytes[offset + 1] = level
                bytes[offset + 2] = level
                bytes[offset + 3] = 1
            }
        }
        return pixelBuffer
    }
}
