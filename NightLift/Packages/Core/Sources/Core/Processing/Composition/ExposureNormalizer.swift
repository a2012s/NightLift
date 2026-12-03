import Foundation

/// 帧间曝光归一化（TR-3.5.12 ~ TR-3.5.16）。
///
/// 只负责由通道均值推导逐通道线性光增益；区域均值的 1×1 降采样
/// 由 Render 层执行（TR-3.5.14），本类型保持纯函数便于测试。
public struct ExposureNormalizer: Sendable {

    public init() {}

    /// - Parameters:
    ///   - referenceMean: 参考帧（首帧）逐通道均值。
    ///   - frameMean: 当前帧逐通道均值。
    /// - Returns: 逐通道增益，参考帧自身应传入相同均值，结果为 1。
    public func gains(
        referenceMean: SIMD3<Double>,
        frameMean: SIMD3<Double>
    ) -> SIMD3<Float> {
        let clamp = AppConfiguration.Composition.normalizationGainClamp
        return SIMD3(
            gain(reference: referenceMean.x, frame: frameMean.x, clamp: clamp),
            gain(reference: referenceMean.y, frame: frameMean.y, clamp: clamp),
            gain(reference: referenceMean.z, frame: frameMean.z, clamp: clamp)
        )
    }

    private func gain(reference: Double, frame: Double, clamp: ClosedRange<Double>) -> Float {
        guard frame >= AppConfiguration.Composition.normalizationMeanFloor,
              reference > 0 else {
            return 1
        }
        let raw = reference / frame
        return Float(min(max(raw, clamp.lowerBound), clamp.upperBound))
    }
}
