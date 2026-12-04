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

        // TR-3.5.20：曝光调整 → 色调曲线（阴影/高光/肩部已含在曲线内）。
        let plan = enhancement
        if let plan {
            image = applyEnhancement(plan, to: image)
        }

        let gamma = image.applyingFilter("CIGammaAdjust", parameters: [
            "inputPower": 1.0 / 2.2
        ])

        // TR-3.5.26：限幅饱和度。全局 +S 会把夜景霓虹炸成串色，改用轻饱和度——
        // 未饱和区域提彩度、已接近限幅的区域基本不动，通道溢出由白点钳制兜住。
        let saturated = gamma.applyingFilter("CIVibrance", parameters: [
            "inputAmount": plan?.vibrance ?? 0
        ])

        // TR-3.5.28：轻锐化。短半径、低强度、只作用亮度通道，避免放大彩噪与宽白边。
        let sharpened: CIImage
        if let plan, plan.sharpenAmount > 0 {
            sharpened = saturated.applyingFilter("CISharpenLuminance", parameters: [
                "inputSharpness": plan.sharpenAmount,
                "inputRadius": plan.sharpenRadius
            ])
        } else {
            sharpened = saturated
        }

        // 量化抖动暂时从输出链路摘除：随机纹理链在真机上疑似导致渲染失败。
        // banding 改善待后续以零全尺寸缓冲的有序抖动（ordered dither）重做。
        //
        // TR-3.5.24 / TR-3.5.25：出 8 位前的最终钳制——上限取曲线白点减去编码余量，
        // 下限取黑位地板。锐化的过冲被这一层收回；余量吸收 YCbCr 转换与 4:2:0
        // 子采样的 ±3 级过冲，否则 250 级的成片解码后会漂到 253。
        let recipe = plan?.recipe ?? StyleRecipe.standard
        let ceiling = (
            recipe.highlightCeilingLevel
                - AppConfiguration.Enhancement.outputEncodingHeadroomLevels
        ) / 255.0
        let blackFloor = recipe.blackLiftLevels / 255.0
        let dithered = sharpened.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(
                x: blackFloor, y: blackFloor, z: blackFloor, w: 0
            ),
            "inputMaxComponents": CIVector(x: ceiling, y: ceiling, z: ceiling, w: 1)
        ])

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgImage = context.createCGImage(
                  dithered,
                  from: extent,
                  format: .RGBA8,
                  colorSpace: colorSpace
              ) else {
            throw NightError.renderFailed(
                reason: "cgImageCreation extent=\(Int(extent.width))x\(Int(extent.height))"
            )
        }
        return cgImage
    }

    /// 在 sRGB 编码域、写入 8 位前叠加微量均匀噪声，抵消量化色阶断层。
    private static func applyDither(to image: CIImage, extent: CGRect) -> CIImage {
        guard let random = CIFilter(name: "CIRandomGenerator")?.outputImage?
            .cropped(to: extent) else {
            return image
        }

        // 8 位步长 1/255；抖动峰值取半个步长。随机值从 [0,1] 映射到 ±0.5 步长。
        let step = 1.0 / 255.0
        let half = 0.5 * step
        let noise = random.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: step, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: step, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: step, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: -half, y: -half, z: -half, w: 0)
        ])

        let added = image.applyingFilter("CIColorAdd", parameters: [
            "inputBackgroundImage": noise
        ])
        return added.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])
    }

    private func applyEnhancement(_ plan: EnhancementPlan, to image: CIImage) -> CIImage {
        // TR-3.5.27：保守白平衡。增益来自场景平均色，只吃掉部分偏色，
        // 路灯的暖光、天空的冷调都保留下来，而不是还原成灰白。
        let balanced = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: plan.whiteBalanceGains.x, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: plan.whiteBalanceGains.y, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: plan.whiteBalanceGains.z, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ])

        let exposed = balanced.applyingFilter("CIExposureAdjust", parameters: [
            "inputEV": log2(plan.exposureGain)
        ])

        // TR-3.5.24：曲线前先钳到 [0,1]，让肩部负责滚降而不是在端点被硬裁。
        // 传感器已饱和的像素必然落在白点上，这是物理上限，不是算法丢弃。
        let clamped = exposed.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])

        func point(_ x: Double) -> CIVector {
            CIVector(x: x, y: plan.curve.value(at: x))
        }
        return clamped.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": point(0),
            "inputPoint1": point(0.25),
            "inputPoint2": point(0.5),
            "inputPoint3": point(0.75),
            "inputPoint4": point(1)
        ])
    }
}
