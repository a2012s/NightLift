import Core
import CoreImage
import ImageIO
import Metal
import UIKit
import UniformTypeIdentifiers

/// 成片输出结果。
public struct OutputPhoto: @unchecked Sendable {
    /// JPEG 数据（质量 0.9）。
    public let jpegData: Data
    /// 已渲染的预览图，供结果页立即展示（TR-3.6.3）。
    public let image: UIImage
    /// 文件名 `yyyyMMdd_HHmmss_NightLift.jpg`。
    public let filename: String
}

/// 输出层（3.6）：线性合成结果 → sRGB 渲染 → JPEG 0.9 → EXIF/XMP。
///
/// 全程复用单一 `CIContext`（Metal 后端，TR-3.6.1）；编码可放到后台队列，
/// 调用方先拿 `image` 展示，再等待 `jpegData` 落盘。
public final class OutputService: @unchecked Sendable {

    private let context: CIContext
    private let metadataBuilder = MetadataBuilder()

    /// 供降噪等后续滤镜复用，避免重复创建上下文（TR-3.6.1）。
    public var sharedContext: CIContext { context }

    public init(context: CIContext? = nil) {
        if let context {
            self.context = context
        } else if let device = MTLCreateSystemDefaultDevice() {
            self.context = CIContext(mtlDevice: device)
        } else {
            self.context = CIContext()
        }
    }

    /// 仅渲染预览，不编码。
    public func makeImage(
        from pixelBuffer: CVPixelBuffer,
        metadata: PhotoMetadata,
        enhancement: EnhancementPlan? = nil
    ) throws -> UIImage {
        let cgImage = try makeCGImage(from: pixelBuffer, enhancement: enhancement)
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    /// 渲染 + JPEG 编码 + 元数据写入。
    public func encodeJPEG(
        from pixelBuffer: CVPixelBuffer,
        metadata: PhotoMetadata,
        enhancement: EnhancementPlan? = nil,
        sequence: Int = 1
    ) throws -> OutputPhoto {
        let cgImage = try makeCGImage(from: pixelBuffer, enhancement: enhancement)

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw NightError.encodingFailed(reason: "jpegDestination")
        }

        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: AppConfiguration.Output.jpegQuality,
            kCGImagePropertyExifDictionary: metadataBuilder.exifProperties(for: metadata),
            kCGImagePropertyTIFFDictionary: metadataBuilder.tiffProperties(for: metadata)
        ]
        let xmp = try metadataBuilder.xmpMetadata(for: metadata)

        CGImageDestinationAddImageAndMetadata(
            destination,
            cgImage,
            xmp,
            properties as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            throw NightError.encodingFailed(reason: "jpegFinalize")
        }

        return OutputPhoto(
            jpegData: data as Data,
            image: UIImage(cgImage: cgImage, scale: 1, orientation: .up),
            filename: OutputFilenameBuilder.make(
                capturedAt: metadata.capturedAt,
                timeZone: metadata.timeZone,
                sequence: sequence
            )
        )
    }

    private func makeCGImage(
        from pixelBuffer: CVPixelBuffer,
        enhancement: EnhancementPlan?
    ) throws -> CGImage {
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = input.extent
        guard !extent.isEmpty, extent.isInfinite == false else {
            throw NightError.renderFailed(reason: "emptyExtent")
        }

        // 合成输出为线性光；编码前做 gamma 与范围钳制。
        var image = input.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])

        // TR-3.5.20：曝光调整 → 色调曲线（阴影/高光已含在曲线内）。
        if let enhancement {
            image = applyEnhancement(enhancement, to: image)
        }

        let gamma = image.applyingFilter("CIGammaAdjust", parameters: [
            "inputPower": 1.0 / 2.2
        ])

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgImage = context.createCGImage(
                  gamma,
                  from: extent,
                  format: .RGBA8,
                  colorSpace: colorSpace
              ) else {
            throw NightError.renderFailed(reason: "cgImageCreation")
        }
        return cgImage
    }

    private func applyEnhancement(_ plan: EnhancementPlan, to image: CIImage) -> CIImage {
        let exposed = image.applyingFilter("CIExposureAdjust", parameters: [
            "inputEV": log2(plan.exposureGain)
        ])

        func point(_ x: Double) -> CIVector {
            CIVector(x: x, y: plan.curve.value(at: x))
        }
        return exposed.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": point(0),
            "inputPoint1": point(0.25),
            "inputPoint2": point(0.5),
            "inputPoint3": point(0.75),
            "inputPoint4": point(1)
        ])
    }
}
