import Core
import Foundation
import ImageIO

/// EXIF / TIFF / XMP 元数据构造（TR-3.6.4 ~ TR-3.6.4a）。
///
/// 标准标签只承载其原本语义（时间、方向、像素、每帧快门、ISO），
/// 合成帧数、提亮增益等自定义项写入 XMP 私有命名空间。
public struct MetadataBuilder {

    static let xmpNamespace = "http://ns.nightlift.app/meta/1.0/"
    static let xmpPrefix = "nl"

    public init() {}

    public func exifProperties(for metadata: PhotoMetadata) -> [String: Any] {
        [
            kCGImagePropertyExifDateTimeOriginal as String: Self.exifDate(metadata),
            kCGImagePropertyExifDateTimeDigitized as String: Self.exifDate(metadata),
            kCGImagePropertyExifOffsetTimeOriginal as String: Self.timezoneOffset(metadata),
            kCGImagePropertyExifPixelXDimension as String: metadata.pixelWidth,
            kCGImagePropertyExifPixelYDimension as String: metadata.pixelHeight,
            kCGImagePropertyExifExposureTime as String: metadata.frameDuration,
            kCGImagePropertyExifISOSpeedRatings as String: [Int(metadata.iso.rounded())],
            kCGImagePropertyExifLensModel as String: metadata.lensIdentifier
        ]
    }

    public func tiffProperties(for metadata: PhotoMetadata) -> [String: Any] {
        [
            kCGImagePropertyTIFFMake as String: metadata.deviceMake,
            kCGImagePropertyTIFFModel as String: metadata.deviceModel,
            kCGImagePropertyTIFFOrientation as String: metadata.orientation,
            kCGImagePropertyTIFFDateTime as String: Self.exifDate(metadata)
        ]
    }

    public func xmpMetadata(for metadata: PhotoMetadata) throws -> CGImageMetadata {
        let xmp = CGImageMetadataCreateMutable()
        guard CGImageMetadataRegisterNamespaceForPrefix(
            xmp,
            Self.xmpNamespace as CFString,
            Self.xmpPrefix as CFString,
            nil
        ) else {
            throw NightError.encodingFailed(reason: "xmpNamespace")
        }

        addString("frameCount", String(metadata.synthesizedFrameCount), to: xmp)
        addString("plannedFrameCount", String(metadata.plannedFrameCount), to: xmp)
        addString(
            "effectiveExposureSeconds",
            String(format: "%.3f", metadata.effectiveExposureSeconds),
            to: xmp
        )
        addString("frameDurationSeconds", String(format: "%.4f", metadata.frameDuration), to: xmp)
        addString("iso", String(format: "%.0f", metadata.iso), to: xmp)
        addString("lens", metadata.lensIdentifier, to: xmp)
        addString("pixelWidth", String(metadata.pixelWidth), to: xmp)
        addString("pixelHeight", String(metadata.pixelHeight), to: xmp)
        addString("gainEV", String(format: "%+.2f", metadata.gainEV), to: xmp)
        addString("appVersion", metadata.appVersion, to: xmp)
        addString("captureTimeZone", Self.timezoneOffset(metadata), to: xmp)

        return xmp
    }

    private func addString(
        _ name: String,
        _ value: String,
        to metadata: CGMutableImageMetadata
    ) {
        guard let tag = CGImageMetadataTagCreate(
            Self.xmpNamespace as CFString,
            Self.xmpPrefix as CFString,
            name as CFString,
            .string,
            value as CFString
        ) else {
            return
        }
        CGImageMetadataSetTagWithPath(
            metadata,
            nil,
            "\(Self.xmpPrefix):\(name)" as CFString,
            tag
        )
    }

    private static func exifDate(_ metadata: PhotoMetadata) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = metadata.timeZone
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.string(from: metadata.capturedAt)
    }

    private static func timezoneOffset(_ metadata: PhotoMetadata) -> String {
        let seconds = metadata.timeZone.secondsFromGMT(for: metadata.capturedAt)
        let sign = seconds < 0 ? "-" : "+"
        let absolute = abs(seconds)
        let hours = absolute / 3600
        let minutes = (absolute % 3600) / 60
        return String(format: "%@%02d:%02d", sign, hours, minutes)
    }
}
