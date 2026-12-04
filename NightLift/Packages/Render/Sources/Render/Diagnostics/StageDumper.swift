import CoreImage
import CoreVideo
import CoreGraphics
import ImageIO
import Foundation

/// 诊断用：把渲染链各阶段的中间结果落盘成 PNG，供定位「灰度 / 二值」回归从哪一步开始。
///
/// - 仅 Debug 构建默认启用；Release 下所有方法为空操作，不产生磁盘 IO。
/// - 一次拍摄共用一个 `runID` 目录：`Caches/NightLift/stages/<runID>/<阶段名>.png`。
/// - 写盘放到私有队列，不阻塞快门路径；渲染仍走 OutputService 的单一 CIContext。
public enum StageDumper {

    #if DEBUG
    private static let defaultsKey = "nightlift.stageDump"
    private static let queue = DispatchQueue(label: "nightlift.stage-dump")

    /// 是否落盘；可用 UserDefaults 关闭（`false` 即回到普通行为）。
    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    private static let runID: String = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }()

    private static func directory() -> URL? {
        guard isEnabled else { return nil }
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = caches.appendingPathComponent("NightLift/stages/\(runID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 落盘一张 CIImage。
    /// - Parameter isLinear: 输入是否为线性光；为真时先做 linear→sRGB 的 gamma 反变换，
    ///   否则半精度线性帧直接量化到 8 位会被压暗、偏灰，无法和显示域帧对比。
    public static func dump(
        _ image: CIImage,
        name: String,
        context: CIContext,
        isLinear: Bool = false
    ) {
        queue.async {
            guard let dir = directory() else { return }
            let extent = image.extent
            guard !extent.isEmpty, !extent.isInfinite else { return }
            let renderImage: CIImage
            if isLinear {
                renderImage = image.applyingFilter("CIGammaAdjust", parameters: [
                    "inputPower": 1.0 / 2.2
                ])
            } else {
                renderImage = image
            }
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let cgImage = context.createCGImage(
                      renderImage,
                      from: extent,
                      format: .RGBA8,
                      colorSpace: colorSpace
                  ) else { return }
            let url = dir.appendingPathComponent("\(name).png")
            guard let destination = CGImageDestinationCreateWithURL(
                url as CFURL, "public.png" as CFString, 1, nil
            ) else { return }
            CGImageDestinationAddImage(destination, cgImage, nil)
            CGImageDestinationFinalize(destination)
        }
    }

    /// 落盘一个 CVPixelBuffer（合成 / 降噪 / 参考帧等缓冲阶段）。
    public static func dump(
        buffer: CVPixelBuffer,
        name: String,
        context: CIContext,
        isLinear: Bool = false
    ) {
        let image = CIImage(cvPixelBuffer: buffer)
        dump(image, name: name, context: context, isLinear: isLinear)
    }

    /// 把本次拍摄的决策标量（场景信号 / 滤镜方案 / 增强参数 / 帧数）写成 JSON。
    /// `payload` 只含 plist 可序列化类型（String / Number / Bool / 字典 / 数组）。
    public static func dumpInfo(_ payload: [String: Any], name: String = "plan") {
        queue.async {
            guard let dir = directory() else { return }
            let url = dir.appendingPathComponent("\(name).json")
            do {
                let data = try JSONSerialization.data(
                    withJSONObject: payload,
                    options: [.prettyPrinted, .sortedKeys]
                )
                try data.write(to: url, options: .atomic)
            } catch {
                // 诊断落盘失败不影响拍摄链路。
            }
        }
    }

    #else

    public static var isEnabled: Bool { false }

    public static func dump(
        _ image: CIImage,
        name: String,
        context: CIContext,
        isLinear: Bool = false
    ) {}

    public static func dump(
        buffer: CVPixelBuffer,
        name: String,
        context: CIContext,
        isLinear: Bool = false
    ) {}

    public static func dumpInfo(_ payload: [String: Any], name: String = "plan") {}

    #endif
}
