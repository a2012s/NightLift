import AVFoundation
import Core
import CoreVideo
import Foundation

/// 摄像头物理位置。前置与后置能力缓存必须分离（TR-3.2.6a）。
public enum CameraPosition: String, Sendable, CaseIterable {
    case front
    case back
    case unspecified

    init(_ position: AVCaptureDevice.Position) {
        switch position {
        case .front: self = .front
        case .back: self = .back
        default: self = .unspecified
        }
    }

    /// 诊断日志中的可读名称。
    public var localizedLabel: String {
        switch self {
        case .front: return "前置"
        case .back: return "后置"
        case .unspecified: return "未知位置"
        }
    }
}

/// 镜头种类。仅用于日志与 UI 展示，不参与任何参数计算（TR-3.2.7）。
///
/// 前置不做超广角识别分支（TR-3.2.6a）；2× 是 1× 的数字裁切，不产生新设备。
public enum LensKind: String, Sendable, CaseIterable {
    case front
    case ultraWide
    case wide
    case telephoto
    case other

    public var localizedLabel: String {
        switch self {
        case .front: return "前置"
        case .ultraWide: return "后置超广角"
        case .wide: return "后置主摄"
        case .telephoto: return "后置长焦"
        case .other: return "后置其他"
        }
    }
}

/// 像素尺寸（宽 × 高），用于最大输出尺寸与档位可用性判断。
public struct PixelDimensions: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var area: Int { width * height }

    public var megapixels: Double { Double(area) / 1_000_000 }

    public var descriptionText: String { "\(width)×\(height)" }
}

/// 从 `AVCaptureDevice.activeFormat` 探测出的完整能力（TR-3.2.6）。
///
/// 所有数值均来自运行时探测，禁止硬编码机型参数（TR-3.2.7）。
/// 前置与后置按 `uniqueID` 分别缓存，互不沿用（TR-3.2.6a）。
public struct DeviceFormatCapabilities: Equatable, Sendable {
    /// 设备唯一标识，仅作为缓存键，不写入日志（TR-3.8.4）。
    public let uniqueID: String
    /// 系统提供的设备名称，用于诊断摘要。
    public let localizedName: String
    public let position: CameraPosition
    public let lensKind: LensKind

    /// 最长曝光时长（秒）。
    public let maxExposureDuration: Double
    /// 最短曝光时长（秒）。
    public let minExposureDuration: Double
    /// ISO 下限。
    public let minISO: Double
    /// ISO 上限。
    public let maxISO: Double
    /// 最大帧率（fps）。
    public let maxFrameRate: Double
    /// 最短帧间隔（秒），由最大帧率推导：1 / maxFrameRate。
    public let minFrameInterval: Double
    /// `supportedMaxPhotoDimensions` 中面积最大者；老格式可能为空。
    public let maxPhotoDimensions: PixelDimensions?
    /// 视频通道的 format 尺寸，用于 D-1 的 12MP 视频能力判断。
    public let videoDimensions: PixelDimensions
    /// 水平视场角（度）。
    public let horizontalFieldOfView: Double
    /// 光圈值（f 数）。
    public let aperture: Double
    /// 由水平视场角换算的 35mm 等效焦距（mm），供 3/f 快门上限使用。
    public let equivalentFocalLength: Double

    public init(
        uniqueID: String,
        localizedName: String,
        position: CameraPosition,
        lensKind: LensKind,
        maxExposureDuration: Double,
        minExposureDuration: Double,
        minISO: Double,
        maxISO: Double,
        maxFrameRate: Double,
        minFrameInterval: Double,
        maxPhotoDimensions: PixelDimensions?,
        videoDimensions: PixelDimensions,
        horizontalFieldOfView: Double,
        aperture: Double,
        equivalentFocalLength: Double
    ) {
        self.uniqueID = uniqueID
        self.localizedName = localizedName
        self.position = position
        self.lensKind = lensKind
        self.maxExposureDuration = maxExposureDuration
        self.minExposureDuration = minExposureDuration
        self.minISO = minISO
        self.maxISO = maxISO
        self.maxFrameRate = maxFrameRate
        self.minFrameInterval = minFrameInterval
        self.maxPhotoDimensions = maxPhotoDimensions
        self.videoDimensions = videoDimensions
        self.horizontalFieldOfView = horizontalFieldOfView
        self.aperture = aperture
        self.equivalentFocalLength = equivalentFocalLength
    }

    /// 转成 Core 的拍摄计划器输入（3.3.2 只依赖这六项）。
    public var formatCapabilities: FormatCapabilities {
        FormatCapabilities(
            minExposureDuration: minExposureDuration,
            maxExposureDuration: maxExposureDuration,
            minISO: minISO,
            maxISO: maxISO,
            minFrameInterval: minFrameInterval,
            equivalentFocalLength: equivalentFocalLength
        )
    }

    /// 该 format 可用到的分辨率档位（按最大输出尺寸面积判断）。
    ///
    /// 仅做能力判断，最终档位仍由 FR-2.3.3 的回退逻辑决定。
    public var supportedResolutionTiers: [AppConfiguration.ResolutionTier] {
        guard let maxPhotoDimensions else { return [] }
        return AppConfiguration.ResolutionTier.allCases.filter { tier in
            let size = tier.pixelSize
            return maxPhotoDimensions.area >= size.width * size.height
        }
    }

    /// 视频通道能否承载该档位像素量（D-1）。
    public func supportsVideoCapture(for tier: AppConfiguration.ResolutionTier) -> Bool {
        guard maxFrameRate > 0 else { return false }
        let size = tier.pixelSize
        return videoDimensions.area >= size.width * size.height
    }

    /// 该档位在当前 format 下的采集通道（TR-3.2.1）。
    public func captureChannel(
        for tier: AppConfiguration.ResolutionTier
    ) -> CaptureChannel {
        CaptureChannelRouter.channel(
            for: tier,
            videoSupportsTier: supportsVideoCapture(for: tier)
        )
    }

    /// 能力摘要（TR-3.2.8），单行，供控制台与诊断日志首行使用。
    public var summary: String {
        let exposure = "曝光 \(Self.formatSeconds(minExposureDuration))–\(Self.formatSeconds(maxExposureDuration)) s"
        let iso = "ISO \(Self.formatNumber(minISO, digits: 0))–\(Self.formatNumber(maxISO, digits: 0))"
        let output: String
        if let maxPhotoDimensions {
            output = "最大 \(Self.formatNumber(maxPhotoDimensions.megapixels, digits: 1)) MP（\(maxPhotoDimensions.descriptionText)）"
        } else {
            output = "最大输出尺寸未知"
        }
        let frame = "最短帧间隔 \(Self.formatNumber(minFrameInterval, digits: 4)) s，最大帧率 \(Self.formatNumber(maxFrameRate, digits: 1)) fps，视频 \(videoDimensions.descriptionText)"
        let fov = "水平视场角 \(Self.formatNumber(horizontalFieldOfView, digits: 1))°，光圈 f/\(Self.formatNumber(aperture, digits: 2))"
        let focal = equivalentFocalLength > 0
            ? "，等效焦距 \(Self.formatNumber(equivalentFocalLength, digits: 1)) mm"
            : ""
        return "设备 \(localizedName)，\(lensKind.localizedLabel) format：\(exposure)，\(iso)，\(output)，\(frame)，\(fov)\(focal)"
    }

    /// 35mm 等效焦距换算（水平画幅宽 36 mm）：f = 18 / tan(hfov / 2)。
    ///
    /// 视场角非法时返回 0，由计划器按快门绝对上限处理。
    public static func equivalentFocalLength(horizontalFOVDegrees: Double) -> Double {
        guard horizontalFOVDegrees > 0, horizontalFOVDegrees < 180 else { return 0 }
        let halfAngle = horizontalFOVDegrees * .pi / 360
        return 18.0 / tan(halfAngle)
    }

    private static func formatSeconds(_ seconds: Double) -> String {
        if seconds >= 0.01 {
            return formatNumber(seconds, digits: 3)
        }
        return formatNumber(seconds, digits: 6)
    }

    private static func formatNumber(_ value: Double, digits: Int) -> String {
        var text = String(format: "%.\(digits)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") {
                text.removeLast()
            }
            if text.hasSuffix(".") {
                text.removeLast()
            }
        }
        return text
    }
}

/// 设备能力探测与缓存（Step 2 / TR-3.2.6）。
///
/// - 每次镜头切换、中断恢复后都应调用 `refresh(for:)` 重新探测（TR-3.2.11）。
/// - 缓存键为设备 `uniqueID`，天然隔离前后置与不同物理镜头，禁止跨设备复用
///   ISO / 曝光 / 尺寸参数（TR-3.2.6a）。
/// - 摘要变化时通过 `Logger` 输出一行能力日志（TR-3.2.8）。
public final class DeviceCapability: @unchecked Sendable {

    private let lock = NSLock()
    private var cache: [String: DeviceFormatCapabilities] = [:]

    public init() {}

    /// 探测并缓存当前 `activeFormat` 能力，返回最新结果。
    ///
    /// 若该设备能力相比缓存发生变化（例如中断后 format 被系统切换），
    /// 会输出新的能力摘要。
    @discardableResult
    public func refresh(for device: AVCaptureDevice) -> DeviceFormatCapabilities {
        let capabilities = Self.probe(device)

        lock.lock()
        let previous = cache[capabilities.uniqueID]
        cache[capabilities.uniqueID] = capabilities
        lock.unlock()

        if previous != capabilities {
            Logger.shared.info(capabilities.summary, category: "capture.capability")
        }
        return capabilities
    }

    /// 读取已缓存的能力；未探测过时返回 nil。
    public func cached(for device: AVCaptureDevice) -> DeviceFormatCapabilities? {
        cached(uniqueID: device.uniqueID)
    }

    public func cached(uniqueID: String) -> DeviceFormatCapabilities? {
        lock.lock()
        defer { lock.unlock() }
        return cache[uniqueID]
    }

    /// 当前全部缓存快照（前后置、各物理镜头各自一条）。
    public var allCached: [DeviceFormatCapabilities] {
        lock.lock()
        defer { lock.unlock() }
        return Array(cache.values)
    }

    public func invalidate(uniqueID: String) {
        lock.lock()
        cache.removeValue(forKey: uniqueID)
        lock.unlock()
    }

    /// 会话重建或相机权限被撤销时清空全部缓存。
    public func invalidateAll() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }

    // MARK: - Format 选择

    /// 设备默认 format：优先 24MP，其次 12MP。
    static func preferredFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        selectFormat(from: device.formats, for: .twentyFourMP)
            ?? selectFormat(from: device.formats, for: .twelveMP)
    }

    /// 按目标档位从 `device.formats` 中选择 format（P0-2 / TR-3.2.1）。
    ///
    /// - 24MP / 48MP：要求 `supportedMaxPhotoDimensions` 含目标精确尺寸；
    /// - 12MP：优先选择视频尺寸可承载 4032×3024 的 format，使 D-1 的视频通道
    ///   有机会成立；其次退回仅满足 photo 尺寸的 format；
    /// - 同档多个候选时优先视频面积，其次最高帧率，兼顾预览质量。
    static func selectFormat(
        from formats: [AVCaptureDevice.Format],
        for tier: AppConfiguration.ResolutionTier
    ) -> AVCaptureDevice.Format? {
        let target = tier.pixelSize
        let targetArea = target.width * target.height

        func supportsPhoto(_ format: AVCaptureDevice.Format) -> Bool {
            format.supportedMaxPhotoDimensions.contains {
                Int($0.width) == target.width && Int($0.height) == target.height
            }
        }
        func videoArea(_ format: AVCaptureDevice.Format) -> Int {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return Int(size.width) * Int(size.height)
        }
        func maxFrameRate(_ format: AVCaptureDevice.Format) -> Double {
            format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        }
        func best(_ candidates: [AVCaptureDevice.Format]) -> AVCaptureDevice.Format? {
            candidates.max { lhs, rhs in
                let lhsScore = (videoArea(lhs), maxFrameRate(lhs))
                let rhsScore = (videoArea(rhs), maxFrameRate(rhs))
                return lhsScore < rhsScore
            }
        }

        let photoCandidates = formats.filter(supportsPhoto)
        guard !photoCandidates.isEmpty else { return nil }

        if tier == .twelveMP {
            let videoCandidates = photoCandidates.filter { videoArea($0) >= targetArea }
            if let format = best(videoCandidates) {
                return format
            }
        }
        return best(photoCandidates)
    }

    // MARK: - 探测

    /// 纯读取：不修改设备配置，不触发任何锁定。
    static func probe(_ device: AVCaptureDevice) -> DeviceFormatCapabilities {
        let format = device.activeFormat

        let maxFrameRate = format.videoSupportedFrameRateRanges
            .map(\.maxFrameRate)
            .max() ?? 0
        let minFrameInterval = maxFrameRate > 0 ? 1.0 / maxFrameRate : 0

        let maxPhotoDimensions = format.supportedMaxPhotoDimensions
            .max { lhs, rhs in
                Int(lhs.width) * Int(lhs.height) < Int(rhs.width) * Int(rhs.height)
            }
            .map { PixelDimensions(width: Int($0.width), height: Int($0.height)) }

        let horizontalFOV = Double(format.videoFieldOfView)
        let videoSize = CMVideoFormatDescriptionGetDimensions(format.formatDescription)

        return DeviceFormatCapabilities(
            uniqueID: device.uniqueID,
            localizedName: device.localizedName,
            position: CameraPosition(device.position),
            lensKind: lensKind(of: device),
            maxExposureDuration: CMTimeGetSeconds(format.maxExposureDuration),
            minExposureDuration: CMTimeGetSeconds(format.minExposureDuration),
            minISO: Double(format.minISO),
            maxISO: Double(format.maxISO),
            maxFrameRate: Double(maxFrameRate),
            minFrameInterval: minFrameInterval,
            maxPhotoDimensions: maxPhotoDimensions,
            videoDimensions: PixelDimensions(
                width: Int(videoSize.width),
                height: Int(videoSize.height)
            ),
            horizontalFieldOfView: horizontalFOV,
            aperture: Double(device.lensAperture),
            equivalentFocalLength: DeviceFormatCapabilities.equivalentFocalLength(
                horizontalFOVDegrees: horizontalFOV
            )
        )
    }

    /// 镜头种类仅由设备类型判定，前置不做超广角识别（TR-3.2.6a）。
    private static func lensKind(of device: AVCaptureDevice) -> LensKind {
        switch device.position {
        case .front:
            return .front
        case .back:
            switch device.deviceType {
            case .builtInUltraWideCamera: return .ultraWide
            case .builtInWideAngleCamera: return .wide
            case .builtInTelephotoCamera: return .telephoto
            default: return .other
            }
        default:
            return .other
        }
    }
}
