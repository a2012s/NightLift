import CoreVideo
import Foundation

/// 降噪协议（TR-3.5.18）。
///
/// 轻量滤镜只是基线；替换为双边滤波或块匹配实现时，上层无需改动。
public protocol NoiseReducer: Sendable {
    func reduce(
        pixelBuffer: CVPixelBuffer,
        iso: Double,
        effectiveFrameCount: Int
    ) throws -> CVPixelBuffer
}

/// 降噪强度计算（TR-3.5.18 / TR-3.5.19）。
public enum NoiseStrengthCalculator {

    /// 强度 = ISO 归一化基线 × 有效帧数补偿倍数。
    public static func strength(iso: Double, effectiveFrameCount: Int) -> Double {
        let floor = AppConfiguration.Enhancement.noiseISOFloor
        let ceiling = AppConfiguration.Enhancement.noiseISOCeiling
        guard ceiling > floor else { return 0 }

        let normalized = min(max((iso - floor) / (ceiling - floor), 0), 1)
        let base = normalized * AppConfiguration.Enhancement.noiseMaxStrength
        return base * AppConfiguration.Composition.denoiseStrengthMultiplier(
            effectiveFrameCount: effectiveFrameCount
        )
    }
}
