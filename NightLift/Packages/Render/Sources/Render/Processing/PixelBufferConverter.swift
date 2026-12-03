import Core
import CoreImage
import CoreVideo
import Foundation

/// 将任意采集像素格式统一转为 BGRA，供配准与合成使用。
///
/// photo output 可能给出 420f 等格式；Metal 合成只接受 32BGRA。
public final class PixelBufferConverter: @unchecked Sendable {

    private let context: CIContext

    public init(context: CIContext? = nil) {
        self.context = context ?? CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false
        ])
    }

    public func bgra(from pixelBuffer: CVPixelBuffer) throws -> CVPixelBuffer {
        if CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA {
            return pixelBuffer
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else {
            throw NightError.renderFailed(reason: "frameFormatUnconvertible")
        }

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var output: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &output
        )
        guard status == kCVReturnSuccess, let output else {
            throw NightError.outOfMemory(stage: "frameConversion")
        }

        context.render(
            CIImage(cvPixelBuffer: pixelBuffer),
            to: output,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return output
    }

    /// 缩放到指定像素尺寸（12MP 回退与上采样使用，TR-4.5.2 第 3 步）。
    public func resized(
        _ pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int
    ) throws -> CVPixelBuffer {
        let sourceWidth = CVPixelBufferGetWidth(pixelBuffer)
        let sourceHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard sourceWidth > 0, sourceHeight > 0, width > 0, height > 0 else {
            throw NightError.renderFailed(reason: "resizeInvalidDimensions")
        }
        if sourceWidth == width, sourceHeight == height,
           CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA {
            return pixelBuffer
        }

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var output: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &output
        )
        guard status == kCVReturnSuccess, let output else {
            throw NightError.outOfMemory(stage: "resize")
        }

        let source = CIImage(cvPixelBuffer: pixelBuffer)
        let scale = CGFloat(width) / CGFloat(sourceWidth)
        let aspect = CGFloat(height) / (CGFloat(sourceHeight) * scale)
        let filter = CIFilter(name: "CILanczosScaleTransform")
        filter?.setValue(source, forKey: kCIInputImageKey)
        filter?.setValue(scale, forKey: kCIInputScaleKey)
        filter?.setValue(aspect, forKey: kCIInputAspectRatioKey)
        guard let scaled = filter?.outputImage else {
            throw NightError.renderFailed(reason: "resizeFilter")
        }

        context.render(
            scaled,
            to: output,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return output
    }
}
