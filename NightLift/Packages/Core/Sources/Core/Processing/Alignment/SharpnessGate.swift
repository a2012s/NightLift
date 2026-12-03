import CoreVideo
import Foundation

/// 锐度度量与筛选门（TR-3.4.11 ~ TR-3.4.13）。
public enum SharpnessMetric {

    /// 拉普拉斯算子的方差（隔行隔列采样）。
    public static func laplacianVariance(luma: [Float], width: Int, height: Int) -> Double {
        guard width > 2, height > 2, luma.count >= width * height else { return 0 }

        var sum = 0.0
        var sumSquares = 0.0
        var count = 0

        var y = 1
        while y < height - 1 {
            var x = 1
            while x < width - 1 {
                let center = Double(luma[y * width + x])
                let up = Double(luma[(y - 1) * width + x])
                let down = Double(luma[(y + 1) * width + x])
                let left = Double(luma[y * width + x - 1])
                let right = Double(luma[y * width + x + 1])

                let laplacian = 4 * center - up - down - left - right
                sum += laplacian
                sumSquares += laplacian * laplacian
                count += 1

                x += 2
            }
            y += 2
        }

        guard count > 0 else { return 0 }
        let mean = sum / Double(count)
        return max(sumSquares / Double(count) - mean * mean, 0)
    }

    /// 在 1/4 降采样 BGRA 图上计算拉普拉斯方差（TR-3.4.11）。
    public static func laplacianVariance(pixelBuffer: CVPixelBuffer) -> Double? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return nil
        }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)

        func luma(_ x: Int, _ y: Int) -> Double {
            let offset = y * bytesPerRow + x * 4
            let b = Double(bytes[offset])
            let g = Double(bytes[offset + 1])
            let r = Double(bytes[offset + 2])
            return 0.114 * b + 0.587 * g + 0.299 * r
        }

        var sum = 0.0
        var sumSquares = 0.0
        var count = 0

        var y = 1
        while y < height - 1 {
            var x = 1
            while x < width - 1 {
                let laplacian = 4 * luma(x, y)
                    - luma(x, y - 1)
                    - luma(x, y + 1)
                    - luma(x - 1, y)
                    - luma(x + 1, y)
                sum += laplacian
                sumSquares += laplacian * laplacian
                count += 1
                x += 2
            }
            y += 2
        }

        guard count > 0 else { return 0 }
        let mean = sum / Double(count)
        return max(sumSquares / Double(count) - mean * mean, 0)
    }
}

/// 中位数基准锐度门（TR-3.4.12）。
///
/// 基准是「已见帧（含被拒帧）」锐度的中位数，而非参考帧锐度，
/// 避免平坦场景下偶发高值导致后续全部误拒。
public struct SharpnessGate: Sendable {
    private var samples: [Double] = []
    private let rejectFactor: Double
    private let maxSamples: Int

    public init(
        rejectFactor: Double = AppConfiguration.Alignment.sharpnessRejectFactor,
        maxSamples: Int = 32
    ) {
        self.rejectFactor = rejectFactor
        self.maxSamples = maxSamples
    }

    /// 首帧无条件接纳；中位数不可用时接纳；低于中位数 × 0.5 拒绝。
    @discardableResult
    public mutating func evaluate(sharpness: Double) -> Bool {
        let isFirst = samples.isEmpty
        samples.append(sharpness)
        if samples.count > maxSamples {
            samples.removeFirst(samples.count - maxSamples)
        }

        if isFirst { return true }

        let median = Self.median(samples)
        guard median > 0 else { return true }
        return sharpness >= median * rejectFactor
    }

    public mutating func reset() {
        samples.removeAll()
    }

    public var seenCount: Int { samples.count }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }
}
