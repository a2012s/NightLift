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

    /// 落盘一张 CIImage（阶段名建议带序号前缀，便于按序查看）。
    public static func dump(_ image: CIImage, name: String, context: CIContext) {
        queue.async {
            guard let dir = directory() else { return }
            let extent = image.extent
            guard !extent.isEmpty, !extent.isInfinite else { return }
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let cgImage = context.createCGImage(
                      image,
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

    /// 落盘一个 CVPixelBuffer（合成 / 降噪等缓冲阶段）。
    public static func dump(buffer: CVPixelBuffer, name: String, context: CIContext) {
        let image = CIImage(cvPixelBuffer: buffer)
        dump(image, name: name, context: context)
    }

    #else

    public static var isEnabled: Bool { false }

    public static func dump(_ image: CIImage, name: String, context: CIContext) {}

    public static func dump(buffer: CVPixelBuffer, name: String, context: CIContext) {}

    #endif
}
