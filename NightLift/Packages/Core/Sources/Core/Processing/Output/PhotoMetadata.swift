import Foundation

/// 成片元数据（TR-3.6.4 / TR-3.6.4a）。
///
/// 自定义语义字段（帧数、提亮增益等）不得占用标准 EXIF 标签，
/// 由 Render 层写入 XMP 扩展命名空间。
public struct PhotoMetadata: Sendable, Equatable {
    /// 拍摄时间。
    public let capturedAt: Date
    /// 拍摄地时区，用于 EXIF 偏移与文件命名。
    public let timeZone: TimeZone
    /// 设备厂商标识。
    public let deviceMake: String
    /// 设备型号。
    public let deviceModel: String
    /// EXIF 方向（1~8）。
    public let orientation: Int
    /// 输出像素宽。
    public let pixelWidth: Int
    /// 输出像素高。
    public let pixelHeight: Int
    /// 实际参与合成的帧数。
    public let synthesizedFrameCount: Int
    /// 计划帧数。
    public let plannedFrameCount: Int
    /// 每帧快门（秒）。
    public let frameDuration: Double
    /// 计划 ISO。
    public let iso: Double
    /// 合成后施加的提亮增益（EV）。
    public let gainEV: Double
    /// 镜头标识：wide / ultraWide / telephoto2x / front。
    public let lensIdentifier: String
    /// 应用版本号。
    public let appVersion: String

    /// 等效总曝光时长 = 帧数 × 每帧快门。
    public var effectiveExposureSeconds: Double {
        frameDuration * Double(synthesizedFrameCount)
    }

    public init(
        capturedAt: Date,
        timeZone: TimeZone = .current,
        deviceMake: String,
        deviceModel: String,
        orientation: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        synthesizedFrameCount: Int,
        plannedFrameCount: Int,
        frameDuration: Double,
        iso: Double,
        gainEV: Double,
        lensIdentifier: String,
        appVersion: String
    ) {
        self.capturedAt = capturedAt
        self.timeZone = timeZone
        self.deviceMake = deviceMake
        self.deviceModel = deviceModel
        self.orientation = orientation
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.synthesizedFrameCount = synthesizedFrameCount
        self.plannedFrameCount = plannedFrameCount
        self.frameDuration = frameDuration
        self.iso = iso
        self.gainEV = gainEV
        self.lensIdentifier = lensIdentifier
        self.appVersion = appVersion
    }
}

/// 成片文件命名（TR-3.6.7 ~ TR-3.6.9）。
public enum OutputFilenameBuilder {

    /// - Parameter sequence: 同一秒内的第几张，从 1 开始；>1 时追加 `_2`、`_3`。
    public static func make(
        capturedAt: Date,
        timeZone: TimeZone = .current,
        sequence: Int = 1
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd_HHmmss"

        let base = formatter.string(from: capturedAt)
        if sequence <= 1 {
            return "\(base)_NightLift.jpg"
        }
        return "\(base)_\(sequence)_NightLift.jpg"
    }
}
