import CoreImage
import CoreVideo
import Foundation

/// 帧级统计（TR-3.5.14 / TR-3.5.22）。
public enum FrameColorStatistics {

    private static let context = CIContext(options: [
        .workingColorSpace: NSNull(),
        .outputColorSpace: NSNull(),
        .cacheIntermediates: false
    ])

    /// 整帧平均色（线性光域近似），用于帧间曝光归一化。
    public static func meanColor(of pixelBuffer: CVPixelBuffer) -> SIMD3<Double> {
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        guard let filter = CIFilter(
            name: "CIAreaAverage",
            parameters: [kCIInputImageKey: input, "inputExtent": CIVector(cgRect: input.extent)]
        ), let output = filter.outputImage else {
            return .zero
        }

        var bitmap = [Float](repeating: 0, count: 4)
        bitmap.withUnsafeMutableBytes { bytes in
            context.render(
                output,
                toBitmap: bytes.baseAddress!,
                rowBytes: 4 * MemoryLayout<Float>.size,
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                format: .RGBAf,
                colorSpace: nil
            )
        }

        return SIMD3(
            pow(Double(max(bitmap[0], 0)), 2.2),
            pow(Double(max(bitmap[1], 0)), 2.2),
            pow(Double(max(bitmap[2], 0)), 2.2)
        )
    }

    /// 场景平均亮度与高光占比，用于色调预设自动选择（TR-3.5.22）。
    public static func lumaStats(
        of pixelBuffer: CVPixelBuffer
    ) -> (meanLuma: Double, highlightRatio: Double) {
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = input.extent
        guard extent.width > 0, extent.height > 0 else {
            return (0, 0)
        }

        let targetWidth = 64
        let scale = Double(targetWidth) / Double(extent.width)
        let width = targetWidth
        let height = max(1, Int((Double(extent.height) * scale).rounded()))

        let small = input.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale)
        )

        var bitmap = [UInt8](repeating: 0, count: width * height * 4)
        bitmap.withUnsafeMutableBytes { bytes in
            context.render(
                small,
                toBitmap: bytes.baseAddress!,
                rowBytes: width * 4,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
            )
        }

        var sum = 0.0
        var highlights = 0
        let count = width * height
        for index in 0..<count {
            let offset = index * 4
            let r = Double(bitmap[offset])
            let g = Double(bitmap[offset + 1])
            let b = Double(bitmap[offset + 2])
            let luma = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
            sum += luma
            if luma >= 0.9 {
                highlights += 1
            }
        }

        guard count > 0 else { return (0, 0) }
        return (sum / Double(count), Double(highlights) / Double(count))
    }

    /// 肤色占比（TR-3.5.29）。
    ///
    /// 在 64 px 采样图上按 YCrCb 判据统计肤色像素比例，用于场景分流与
    /// 「暖色背景误杀」保护。判据与 `SkinMaskKernel` 同源（0…255 域常量），
    /// 这里只求比例，不做羽化与形态学。
    public static func skinCoverage(of pixelBuffer: CVPixelBuffer) -> Double {
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = input.extent
        guard extent.width > 0, extent.height > 0 else { return 0 }

        let targetWidth = 64
        let scale = Double(targetWidth) / Double(extent.width)
        let width = targetWidth
        let height = max(1, Int((Double(extent.height) * scale).rounded()))
        let small = input.transformed(
            by: CGAffineTransform(scaleX: scale, y: scale)
        )

        var bitmap = [UInt8](repeating: 0, count: width * height * 4)
        bitmap.withUnsafeMutableBytes { bytes in
            context.render(
                small,
                toBitmap: bytes.baseAddress!,
                rowBytes: width * 4,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
            )
        }

        let cb = AppConfiguration.Filter.skinCbRange
        let cr = AppConfiguration.Filter.skinCrRange
        let lumaFloor = AppConfiguration.Filter.skinLumaMin * 255
        let lumaCeiling = AppConfiguration.Filter.skinLumaMax * 255

        var skin = 0
        let count = width * height
        for index in 0..<count {
            let offset = index * 4
            let r = Double(bitmap[offset])
            let g = Double(bitmap[offset + 1])
            let b = Double(bitmap[offset + 2])
            let luma = 0.299 * r + 0.587 * g + 0.114 * b
            let cbValue = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
            let crValue = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
            if cb.contains(cbValue), cr.contains(crValue),
               luma > lumaFloor, luma < lumaCeiling {
                skin += 1
            }
        }

        guard count > 0 else { return 0 }
        return Double(skin) / Double(count)
    }
}
