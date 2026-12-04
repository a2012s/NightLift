import CoreImage
import XCTest
@testable import Render

final class OrderedDitherTests: XCTestCase {

    /// 4×4 Bayer 矩阵必须铺满 16 个互不相同的电平。
    func testThresholdMatrixCoversSixteenDistinctLevels() {
        var seen = Set<Int>()
        for y in 0..<4 {
            for x in 0..<4 {
                let t = OrderedDither.threshold(x: x, y: y)
                XCTAssertGreaterThanOrEqual(t, 0)
                XCTAssertLessThan(t, 1)
                // (m + 0.5) / 16 的十六分之一格，量化成整数便于比对。
                seen.insert(Int((t * 16).rounded(.down)))
            }
        }
        XCTAssertEqual(seen.count, 16, "阈值矩阵存在重复电平：\(seen.sorted())")
    }

    /// 矩阵与文档给出的经典 4×4 Bayer 排布一致（左上、右上、左下、右下四角）。
    func testThresholdMatrixMatchesClassicBayerLayout() {
        let expected: [[Int]] = [
            [0, 8, 2, 10],
            [12, 4, 14, 6],
            [3, 11, 1, 9],
            [15, 7, 13, 5]
        ]
        for (y, row) in expected.enumerated() {
            for (x, value) in row.enumerated() {
                let t = OrderedDither.threshold(x: x, y: y)
                XCTAssertEqual(Int((t * 16).rounded(.down)), value, "矩阵 (\(x),\(y)) 不符")
            }
        }
    }

    /// 负坐标与跨 tile 坐标必须落回同一相位（kernel 内同样用取模处理）。
    func testThresholdRepeatsAcrossTilesAndNegativeCoordinates() {
        for y in -5...8 {
            for x in -5...8 {
                let wrapped = ((x % 4) + 4) % 4
                let wrappedY = ((y % 4) + 4) % 4
                XCTAssertEqual(
                    OrderedDither.threshold(x: x, y: y),
                    OrderedDither.threshold(x: wrapped, y: wrappedY),
                    "坐标 (\(x),\(y)) 相位错误"
                )
            }
        }
    }

    /// 偏移不得超过半个 8 位步长，且均值为 0（不改变整体亮度）。
    func testOffsetStaysWithinHalfStepAndAveragesToZero() {
        let halfStep = 0.5 / 255.0
        var sum = 0.0
        for y in 0..<4 {
            for x in 0..<4 {
                let offset = OrderedDither.offset(x: x, y: y)
                XCTAssertLessThanOrEqual(abs(offset), halfStep + 1e-9)
                sum += offset
            }
        }
        XCTAssertEqual(sum, 0, accuracy: 1e-9, "4×4 tile 内偏移之和应为 0")
    }

    /// 端到端：均匀中灰经抖动后，同一 4×4 tile 内应出现两种以上的 8 位取值。
    /// 设备上没有 Core Image 渲染能力（kernel 不可用）时跳过，不影响其余用例。
    func testApplyProducesDistinctQuantizedValuesOnFlatGray() throws {
        try XCTSkipUnless(OrderedDither.isAvailable, "CIColorKernel 编译失败，抖动已降级")

        let extent = CGRect(x: 0, y: 0, width: 8, height: 8)
        // 选一个刚好落在两个 8 位取值中间的值，量化方向完全由抖动决定。
        let midGray = CGFloat(128.5 / 255.0)
        let flat = CIImage(color: CIColor(red: midGray, green: midGray, blue: midGray))
            .cropped(to: extent)

        let dithered = OrderedDither.apply(to: flat)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = CIContext(options: [.workingColorSpace: colorSpace])

        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        context.render(
            dithered,
            toBitmap: &pixels,
            rowBytes: 8 * 4,
            bounds: extent,
            format: .RGBA8,
            colorSpace: colorSpace
        )

        let reds = stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
        XCTAssertGreaterThanOrEqual(
            Set(reds).count, 2,
            "抖动后仍只有单一取值 \(Set(reds).sorted())，抖动未生效"
        )
        // 均值必须贴着原值，抖动只打散量化方向、不改变亮度。
        let mean = Double(reds.reduce(0) { $0 + Int($1) }) / Double(reds.count)
        XCTAssertEqual(mean, 128.5, accuracy: 1.0, "抖动改变了整体亮度")
    }
}
