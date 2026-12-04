import Core
import CoreImage
import CoreVideo
import Foundation

/// 轻量降噪实现（TR-3.5.18）。
///
/// 使用 `CINoiseReduction` 作为基线；强度由 `NoiseStrengthCalculator`
/// 按 ISO 与有效帧数计算。输入为合成后的线性光半精度缓冲，
/// 输出保持 `rgba16Float` 线性域，交由输出层统一做 gamma 与编码。
public final class LightweightNoiseReducer: NoiseReducer, @unchecked Sendable {

    private let context: CIContext

    /// - Parameter context: 复用 OutputService 的单一 CIContext（TR-3.6.1）。
    public init(context: CIContext? = nil) {
        self.context = context ?? CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull()
        ])
    }

    public func reduce(
        pixelBuffer: CVPixelBuffer,
        iso: Double,
        effectiveFrameCount: Int
    ) throws -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else {
            throw NightError.renderFailed(reason: "noiseReducerEmptyInput")
        }

        let strength = NoiseStrengthCalculator.strength(
            iso: iso,
            effectiveFrameCount: effectiveFrameCount
        )

        // TR-3.5.28：细节平衡「中低频厚、最高频收」。
        // 中低频厚度由色调曲线中段斜率承担，这里只负责把最高频收紧——
        // 降噪滤镜的 sharpness 保留值下调到 0.28，不让它在颗粒上留边，
        // 真正的轻锐化留到输出层用短半径 `CISharpenLuminance` 做。
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let output = input.applyingFilter("CINoiseReduction", parameters: [
            "inputNoiseLevel": strength,
            "inputSharpness": AppConfiguration.Enhancement.noiseHighFrequencySuppression
        ])

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var outputBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_64RGBAHalf,
            attributes as CFDictionary,
            &outputBuffer
        )
        guard status == kCVReturnSuccess, let outputBuffer else {
            throw NightError.outOfMemory(stage: "noiseReducerOutput")
        }

        context.render(
            output,
            to: outputBuffer,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            colorSpace: nil
        )
        return outputBuffer
    }
}
