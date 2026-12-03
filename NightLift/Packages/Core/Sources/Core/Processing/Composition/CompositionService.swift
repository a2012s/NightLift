import CoreVideo
import Foundation

/// 参与合成的一帧。
public struct CompositionFrame {
    /// 已完成配准坐标系换算的帧缓冲（BGRA）。
    public let pixelBuffer: CVPixelBuffer
    /// 参考帧 → 本帧、全分辨率、原点左上的变换（TR-3.4.7）。
    public let transform: Matrix3x3
    /// 帧间曝光归一化增益（TR-3.5.13）。
    public let gains: SIMD3<Float>
    /// 1/4 降采样网格上的逐块权重；nil 表示全部 1.0。
    public let blockWeights: [Float]?
    /// 权重网格宽度。
    public let blockGridWidth: Int
    /// 权重网格高度。
    public let blockGridHeight: Int

    public init(
        pixelBuffer: CVPixelBuffer,
        transform: Matrix3x3,
        gains: SIMD3<Float>,
        blockWeights: [Float]?,
        blockGridWidth: Int,
        blockGridHeight: Int
    ) {
        self.pixelBuffer = pixelBuffer
        self.transform = transform
        self.gains = gains
        self.blockWeights = blockWeights
        self.blockGridWidth = blockGridWidth
        self.blockGridHeight = blockGridHeight
    }
}

/// 合成输入。`reference` 为首帧（权重恒为 1），`frames` 为其余有效帧。
public struct CompositionInput {
    public let reference: CVPixelBuffer
    public let frames: [CompositionFrame]

    public init(reference: CVPixelBuffer, frames: [CompositionFrame]) {
        self.reference = reference
        self.frames = frames
    }
}

/// 合成服务协议（TR-3.1.1）。实现位于 Render 包。
public protocol CompositionServicing {
    /// - Returns: 16 位半精度浮点缓冲，RGB 为加权归一化结果，A 置 1.0（TR-3.5.5）。
    func compose(_ input: CompositionInput) throws -> CVPixelBuffer
}
