import CoreImage
import CoreVideo
import Foundation

/// 1/4 降采样图上的逐块权重网格。
public struct BlockMismatchGrid: Sendable, Equatable {
    public let weights: [Float]
    public let width: Int
    public let height: Int

    public init(weights: [Float], width: Int, height: Int) {
        self.weights = weights
        self.width = width
        self.height = height
    }
}

/// 逐块失配度加权（TR-3.5.6 ~ TR-3.5.9）。
///
/// 在 1/4 降采样灰度图上按 16×16 块计算：
/// `失配度 = 平均绝对差 / 块噪声均方根`，再按 ISO 阈值软映射为权重。
/// 块噪声使用参考帧块内 3×3 高通残差的均方根近似。
public final class BlockMismatchAnalyzer: @unchecked Sendable {

    private struct LumaPlane {
        let values: [Float]
        let width: Int
        let height: Int
    }

    private let context: CIContext
    private let blockSize: Int

    public init(
        context: CIContext? = nil,
        blockSize: Int = AppConfiguration.Composition.mismatchBlockSizeQuarterRes
    ) {
        self.context = context ?? CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false
        ])
        self.blockSize = max(blockSize, 1)
    }

    public func weights(
        reference: CVPixelBuffer,
        current: CVPixelBuffer,
        iso: Double
    ) throws -> BlockMismatchGrid {
        let referencePlane = try quarterLuma(of: reference)
        let currentPlane = try quarterLuma(of: current)
        guard referencePlane.width == currentPlane.width,
              referencePlane.height == currentPlane.height else {
            throw NightError.renderFailed(reason: "mismatchSizeMismatch")
        }

        let gridWidth = max(1, (referencePlane.width + blockSize - 1) / blockSize)
        let gridHeight = max(1, (referencePlane.height + blockSize - 1) / blockSize)
        let calculator = MismatchWeightCalculator(iso: iso)
        var weights = [Float](repeating: 1, count: gridWidth * gridHeight)

        for blockY in 0..<gridHeight {
            for blockX in 0..<gridWidth {
                let originX = blockX * blockSize
                let originY = blockY * blockSize
                let endX = min(originX + blockSize, referencePlane.width)
                let endY = min(originY + blockSize, referencePlane.height)

                var differenceSum = 0.0
                var residualSquares = 0.0
                var samples = 0

                for y in originY..<endY {
                    for x in originX..<endX {
                        let index = y * referencePlane.width + x
                        let referenceValue = Double(referencePlane.values[index])
                        let currentValue = Double(currentPlane.values[index])

                        differenceSum += abs(currentValue - referenceValue)

                        let residual = referenceValue - boxMean(
                            referencePlane,
                            x: x,
                            y: y
                        )
                        residualSquares += residual * residual
                        samples += 1
                    }
                }

                guard samples > 0 else {
                    weights[blockY * gridWidth + blockX] = 1
                    continue
                }

                let meanDifference = differenceSum / Double(samples)
                // 噪声下限避免平坦块除零导致任何微小差异都被判为运动。
                let noiseRMS = max(
                    (residualSquares / Double(samples)).squareRoot(),
                    1.0 / 255.0
                )
                // 纯噪声差异应落在下限阈值附近而非被判为运动：
                // 以 ISO 下限阈值校准噪声归一化，运动幅度越大权重越低。
                let mismatch = (meanDifference / noiseRMS) * calculator.lowerBound
                weights[blockY * gridWidth + blockX] = calculator.weight(mismatch: mismatch)
            }
        }

        return BlockMismatchGrid(weights: weights, width: gridWidth, height: gridHeight)
    }

    // MARK: - 降采样

    private func quarterLuma(of pixelBuffer: CVPixelBuffer) throws -> LumaPlane {
        let fullWidth = CVPixelBufferGetWidth(pixelBuffer)
        let fullHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard fullWidth >= 4, fullHeight >= 4 else {
            throw NightError.renderFailed(reason: "frameTooSmall")
        }

        let width = max(1, fullWidth / 4)
        let height = max(1, fullHeight / 4)
        let image = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: CGAffineTransform(
                scaleX: CGFloat(width) / CGFloat(fullWidth),
                y: CGFloat(height) / CGFloat(fullHeight)
            ))

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes { bytes in
            context.render(
                image,
                toBitmap: bytes.baseAddress!,
                rowBytes: width * 4,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
            )
        }

        var values = [Float](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            let offset = index * 4
            let r = Double(rgba[offset])
            let g = Double(rgba[offset + 1])
            let b = Double(rgba[offset + 2])
            values[index] = Float((0.299 * r + 0.587 * g + 0.114 * b) / 255.0)
        }
        return LumaPlane(values: values, width: width, height: height)
    }

    private func boxMean(_ plane: LumaPlane, x: Int, y: Int) -> Double {
        var sum = 0.0
        var count = 0
        for dy in -1...1 {
            for dx in -1...1 {
                let sampleX = x + dx
                let sampleY = y + dy
                guard sampleX >= 0, sampleX < plane.width,
                      sampleY >= 0, sampleY < plane.height else {
                    continue
                }
                sum += Double(plane.values[sampleY * plane.width + sampleX])
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }
}
