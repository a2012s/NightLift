import Core
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 已有照片的滤镜处理：解码 → 场景统计 → 出方案 → 预览 / 缩略图 → 另存 JPEG。
///
/// 与拍摄链路共用同一套配方与渲染顺序（见 `OutputService.makeFilteredCGImage`），
/// 差别只在输入域与元数据来源：拍摄是线性光 + 本次采集元数据，
/// 这里是显示域照片 + 原图 EXIF。
///
/// 交互策略参照成熟滤镜产品的做法：
/// - 预览与缩略图在长边 `previewLongEdge` 的缩图上做，够看且跟手；
/// - 保存时才用全分辨率重跑同一条链路，预览与成片不会因为尺寸不同而跑偏
///   （所有半径都是相对长边的比例，配方与分辨率无关）。
public final class PhotoFilterService: @unchecked Sendable {

    /// 预览 / 统计用长边。1800 在 3x 屏上按屏宽显示已无可见损失。
    public static let previewLongEdge: CGFloat = 1800
    /// 滤镜条缩略图长边。
    public static let thumbnailLongEdge: CGFloat = 220
    /// 场景统计与检测用的采样长边，与拍摄链路的人脸检测量级一致。
    private static let sampleLongEdge: CGFloat = 640

    /// 一张已解码、方向已摆正的照片。
    public struct Source: @unchecked Sendable {
        /// 全分辨率图（保存用）。
        let displayImage: CIImage
        /// 缩小版（预览、缩略图、统计用）。
        let previewImage: CIImage
        /// 原图属性（EXIF / TIFF / GPS），保存时透传。
        let properties: [CFString: Any]?
        /// 摆正后的像素尺寸。
        public let pixelSize: CGSize

        public var longEdge: CGFloat { max(pixelSize.width, pixelSize.height) }
    }

    private let outputService: OutputService
    private let context: CIContext
    private let faceDetector: FaceDetector

    public init(outputService: OutputService = OutputService()) {
        self.outputService = outputService
        self.context = outputService.sharedContext
        self.faceDetector = FaceDetector(context: outputService.sharedContext)
    }

    // MARK: - 解码

    /// 从相册拿到的原始数据解码。方向在此烘焙进像素，后续链路不再关心 EXIF 方向。
    public func makeSource(from data: Data) throws -> Source {
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(imageSource) > 0 else {
            throw NightError.renderFailed(reason: "photoSourceUnreadable")
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil)
            as? [CFString: Any]
        let rawOrientation = (properties?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up

        guard let cgImage = CGImageSourceCreateImageAtIndex(
            imageSource,
            0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ) else {
            throw NightError.renderFailed(reason: "photoDecodeFailed")
        }

        let oriented = CIImage(cgImage: cgImage)
            .oriented(forExifOrientation: Int32(orientation.rawValue))
        let extent = oriented.extent
        guard !extent.isEmpty, extent.isInfinite == false else {
            throw NightError.renderFailed(reason: "photoEmptyExtent")
        }

        let scale = min(1, Self.previewLongEdge / max(extent.width, extent.height))
        let preview = scale < 0.999
            ? oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : oriented

        return Source(
            displayImage: oriented,
            previewImage: preview,
            properties: properties,
            pixelSize: extent.size
        )
    }

    // MARK: - 方案

    /// 场景统计。肤色占比与亮度在 640 px 采样图上算，人脸检测复用同一张。
    public func signals(for source: Source) throws -> SceneSignals {
        let sample = try makeSampleBuffer(from: source.previewImage)
        let luma = FrameColorStatistics.lumaStats(of: sample)
        let meanColor = FrameColorStatistics.meanColor(of: sample)
        let faces = faceDetector.detect(in: sample)

        return SceneSignals(
            meanLuma: luma.meanLuma,
            highlightRatio: luma.highlightRatio,
            meanColor: meanColor,
            faceCount: faces.count,
            skinCoverage: FrameColorStatistics.skinCoverage(of: sample)
        )
    }

    /// 出方案。
    ///
    /// 导入照片没有采集信息，按「低 ISO + 满帧」处理：既拿到满强度，
    /// 也放开去雾门限（`FilterStrengthProfile.resolve` 只看 ISO 与帧数）。
    public func makePlan(kind: FilterKind, signals: SceneSignals) -> FilterPlan {
        FilterPlanBuilder.make(
            kind: kind,
            signals: signals,
            iso: Self.importedPhotoISO,
            effectiveFrameCount: Int(AppConfiguration.Filter.portraitFrameCountFullEffect)
        )
    }

    /// 按用户拖动的强度缩放方案。配方本身已折算过，这里只线性缩放。
    public func plan(_ plan: FilterPlan, intensity: Double) -> FilterPlan {
        guard plan.kind != .neutral, intensity < 0.999 else {
            return intensity <= 0.001 ? FilterPlan.none : plan
        }
        return FilterPlan(
            kind: plan.kind,
            flags: plan.flags,
            strength: plan.strength,
            portrait: plan.portrait.scaled(by: intensity),
            landscape: plan.landscape.scaled(by: intensity),
            style: plan.style.scaled(by: intensity)
        )
    }

    // MARK: - 具名滤镜（TR-3.5.33）

    /// 具名滤镜的出方案入口。与 `makePlan(kind:signals:)` 的区别是**不看场景统计**：
    /// 具名滤镜是用户明确选定的成品风格，不该因为「检测到人脸」被自动改成别的样子。
    public func makePlan(preset: FilterPreset) -> FilterPlan {
        FilterPlanBuilder.make(preset: preset)
    }

    // MARK: - 渲染

    /// 编辑页主预览（长边 `previewLongEdge`）。
    public func previewImage(source: Source, plan: FilterPlan) throws -> UIImage {
        try makeImage(from: source.previewImage, plan: plan)
    }

    /// 滤镜条缩略图：统一按长边 `thumbnailLongEdge` 渲染，四张视觉可直接对比。
    public func thumbnail(source: Source, plan: FilterPlan) throws -> UIImage {
        let extent = source.previewImage.extent
        let scale = min(1, Self.thumbnailLongEdge / max(extent.width, extent.height))
        let scaled = scale < 0.999
            ? source.previewImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : source.previewImage
        return try makeImage(from: scaled, plan: plan)
    }

    /// 原图预览（未加滤镜），用于「按住对比」与「原图」缩略图。
    public func originalImage(source: Source) throws -> UIImage {
        try makeImage(from: source.previewImage, plan: nil)
    }

    /// 全分辨率渲染 + JPEG 编码。元数据沿用原图 EXIF/TIFF，只把方向改成 1。
    public func encodeJPEG(
        source: Source,
        plan: FilterPlan,
        capturedAt: Date = Date(),
        timeZone: TimeZone = .current,
        sequence: Int = 1
    ) throws -> OutputPhoto {
        let cgImage = try outputService.makeFilteredCGImage(
            from: source.displayImage,
            filter: plan
        )

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw NightError.encodingFailed(reason: "jpegDestination")
        }

        let properties = Self.mergedProperties(from: source.properties)
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw NightError.encodingFailed(reason: "jpegFinalize")
        }

        return OutputPhoto(
            jpegData: data as Data,
            image: UIImage(cgImage: cgImage, scale: 1, orientation: .up),
            filename: OutputFilenameBuilder.make(
                capturedAt: capturedAt,
                timeZone: timeZone,
                sequence: sequence
            )
        )
    }

    // MARK: - 内部

    /// 导入照片按低 ISO 处理，强度与去雾门限都不受采集噪声约束。
    private static let importedPhotoISO: Double = 100

    private func makeImage(from image: CIImage, plan: FilterPlan?) throws -> UIImage {
        let cgImage = try outputService.makeFilteredCGImage(from: image, filter: plan)
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    /// 渲染一张 32BGRA 采样图，喂给 `FrameColorStatistics` 与 `FaceDetector`
    /// ——两者都只接受 `CVPixelBuffer`，这里做一次桥接，避免为导入链路改 Core 签名。
    private func makeSampleBuffer(from image: CIImage) throws -> CVPixelBuffer {
        let extent = image.extent
        let scale = min(1, Self.sampleLongEdge / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw NightError.outOfMemory(stage: "photoFilterSample")
        }

        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        context.render(
            scaled,
            to: buffer,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return buffer
    }

    /// 原图属性合成本次输出的属性：方向已烘进像素，必须改成 1，
    /// 否则相册会按原方向再转一次；质量按 App 统一档位收口。
    private static func mergedProperties(from source: [CFString: Any]?) -> [CFString: Any] {
        var properties = source ?? [:]
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        properties[kCGImageDestinationLossyCompressionQuality] =
            AppConfiguration.Output.jpegQuality
        return properties
    }
}
