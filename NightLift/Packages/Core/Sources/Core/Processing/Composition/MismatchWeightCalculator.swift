import Foundation

/// 逐块失配度权重（TR-3.5.6 ~ TR-3.5.9）。
///
/// 输入为 1/4 降采样图上的块级灰度值与块噪声均方根，输出软过渡权重。
public struct MismatchWeightCalculator: Sendable {

    /// 权重为 1 的下限阈值。
    public let lowerBound: Double
    /// 权重为 0 的上限阈值。
    public let upperBound: Double

    public init(iso: Double) {
        let stops = log2(max(iso, 100) / 100)
        let lower = AppConfiguration.Composition.ghostingLowerBound(isoStops: stops)
        lowerBound = lower
        upperBound = lower + AppConfiguration.Composition.ghostingUpperBoundOffset
    }

    /// 失配度 → 权重（1.0 → 线性降至 0）。
    public func weight(mismatch: Double) -> Float {
        guard mismatch.isFinite else { return 0 }
        if mismatch <= lowerBound { return 1 }
        if mismatch >= upperBound { return 0 }
        return Float((upperBound - mismatch) / (upperBound - lowerBound))
    }

    /// 逐块计算权重。`noiseRMS` 与块数量一致，用于把绝对差归一化为失配度。
    public func weights(
        reference: [Float],
        current: [Float],
        noiseRMS: [Float]
    ) -> [Float] {
        guard reference.count == current.count,
              reference.count == noiseRMS.count else {
            return []
        }

        var result = [Float](repeating: 0, count: reference.count)
        for index in reference.indices {
            let difference = abs(Double(current[index]) - Double(reference[index]))
            let noise = Double(noiseRMS[index])
            let mismatch: Double
            if noise > 0 {
                mismatch = difference / noise
            } else {
                mismatch = difference > 0 ? .infinity : 0
            }
            result[index] = weight(mismatch: mismatch)
        }
        return result
    }
}
