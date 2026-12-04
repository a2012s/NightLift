import CoreImage
import CoreVideo
import Foundation

/// 合成帧影调统计（线性光域）。
///
/// 与 `FrameColorStatistics.lumaStats` 的区别是口径：`lumaStats` 在显示域统计，
/// 服务预设选择与自动补曝；本类型统计合成后**线性光**缓冲，服务「合成后亮度归一化」
/// 与「黑电平锚定」——这两件事必须作用在线性域，否则分位点与曲线的输入域对不上。
public struct ToneStatistics: Sendable, Equatable {

    /// 暗部锚点：线性光 p2 分位。
    public let blackLevel: Double
    /// 极暗部：线性光 p1 分位。
    ///
    /// 锚点只用 p2 会被灰雾带偏（雾底抬升时 p2 一路走高，暗部细节反而更少），
    /// p1 是更靠里的保守参照，锚点取两者较小的一侧。
    public let deepLevel: Double
    /// 中位数线性亮度。
    public let medianLuma: Double
    /// 高光主体：线性光 p95 分位。抬亮度前用它预测撞顶率。
    public let highlightLevel: Double
    /// 高光锚点：线性光 p99.5 分位。
    public let whiteLevel: Double

    public init(
        blackLevel: Double,
        medianLuma: Double,
        whiteLevel: Double,
        deepLevel: Double? = nil,
        highlightLevel: Double? = nil
    ) {
        self.blackLevel = blackLevel
        self.deepLevel = deepLevel ?? blackLevel
        self.medianLuma = medianLuma
        // 未统计 p95 时退化成 p99.5，预测仍可用但更保守（更早判定为撞顶）。
        self.highlightLevel = highlightLevel ?? max(whiteLevel, medianLuma)
        self.whiteLevel = whiteLevel
    }

    /// 未统计时的占位值：归一化退化到增益 1、黑电平锚点退化到 0。
    public static let empty = ToneStatistics(blackLevel: 0, medianLuma: 0, whiteLevel: 0)

    /// 统计是否可用（中位数为正才允许推导增益）。
    public var isUsable: Bool {
        medianLuma.isFinite && medianLuma > 0
    }
}

/// 合成后亮度归一化与黑电平锚点的纯函数部分。
///
/// 存在的理由：曝光时长被当成亮度增益用（时长越长合成越亮），三档时长出来的
/// 成片均值相差 20%+；同时暗部起点被原始黑电平撑着，曲线抬黑位后整张发灰。
/// 归一化负责把跨档差异收敛，黑电平锚定负责把灰雾吃掉，二者都是线性域操作。
public enum LumaNormalizer {

    /// 由合成帧中位数推导归一化增益（线性光）。
    ///
    /// - 中位数高（长时长/亮场景）：增益 < 1，压回目标；
    /// - 中位数低（短时长/暗场景）：增益 > 1，提回目标；
    /// - 双向都封顶 `lumaNormalizationMaxEV`，只收敛跨档差异，不改整体曝光基调。
    public static func gain(
        median: Double,
        target: Double = AppConfiguration.Enhancement.lumaTargetMedian,
        maxEV: Double = AppConfiguration.Enhancement.lumaNormalizationMaxEV
    ) -> Double {
        guard median.isFinite,
              median > AppConfiguration.Enhancement.lumaNormalizationMedianFloor,
              target > 0 else {
            // 近乎全黑：缩放只会把噪点一起放大。
            return 1
        }
        let ev = log2(target / median)
        return pow(2.0, min(max(ev, -maxEV), maxEV))
    }

    /// 带高光约束的归一化增益（暗光整改 P0-1 二次调参）。
    ///
    /// 只按中位数抬亮度是不看天花板的：实测 2 s 片子被抬完有 21.4% 像素顶在 ceiling 上
    /// （`highlightClippedBudget` 只给了 0.3%）。这里在抬之前先用统计分位预测一次撞顶率，
    /// 超预算就把增益往回收，收到预算内为止——宁愿暗部少抬一点，也不要一片死白。
    ///
    /// - 只约束「抬亮」方向：压暗（gain ≤ 1）不会制造撞顶，保持原样。
    /// - 二分找「预算内最大增益」，单调性由 `predictedClippedRatio` 保证。
    public static func guardedGain(
        statistics: ToneStatistics,
        target: Double = AppConfiguration.Enhancement.lumaTargetMedian,
        maxEV: Double = AppConfiguration.Enhancement.lumaNormalizationMaxEV,
        clippedBudget: Double = AppConfiguration.Enhancement.highlightClippedBudget,
        anchor: Double = 0,
        ramp: Double = 0
    ) -> Double {
        let raw = gain(median: statistics.medianLuma, target: target, maxEV: maxEV)
        guard raw > 1 else { return raw }

        // 锚点把 `[anchor, 1]` 拉回 `[ramp, 1]`，中调以上还额外被放大 (1-ramp)/(1-anchor)。
        // 预测撞顶必须把这一层一起算进去，否则预算守不住。
        let anchorScale = (1 - min(max(ramp, 0), 0.5)) / max(1 - min(max(anchor, 0), 0.9), 1e-6)

        func predicted(_ value: Double) -> Double {
            predictedClippedRatio(statistics: statistics, scale: value * anchorScale)
        }
        guard predicted(raw) > clippedBudget else { return raw }

        var low = 1.0
        var high = raw
        for _ in 0..<20 {
            let mid = (low + high) / 2
            if predicted(mid) <= clippedBudget {
                low = mid
            } else {
                high = mid
            }
        }
        return low
    }

    /// 预测「乘以 `scale` 之后落在 1 以上的像素占比」。
    ///
    /// 用分位点还原 CDF 的尾部：p50 / p95 / p99.5 三点分段对数插值，
    /// 超过 p99.5 之后按前两段拟合出的幂律外推（尾部没有统计支撑，只能靠形状假设，
    /// 因此配额外留了 soft knee 兜底）。阈值越过 p50 时给 0.5 的上限，纯属防除零。
    public static func predictedClippedRatio(statistics: ToneStatistics, scale: Double) -> Double {
        guard scale > 1, statistics.isUsable else { return 0 }
        let threshold = 1 / scale

        let p50 = max(statistics.medianLuma, 1e-9)
        let p95 = max(statistics.highlightLevel, p50 * (1 + 1e-6))
        let p995 = max(statistics.whiteLevel, p95 * (1 + 1e-6))

        if threshold <= p50 { return 0.5 }
        if threshold < p95 { return interpolate(threshold, p50, 0.5, p95, 0.05) }
        if threshold < p995 { return interpolate(threshold, p95, 0.05, p995, 0.005) }

        let slope = (log(0.005) - log(0.05)) / max(log(p995) - log(p95), 1e-9)
        let tail = exp(log(0.005) + slope * (log(threshold) - log(p995)))
        return min(0.5, tail)
    }

    /// 对数亮度 / 对数比例的分段线性插值。
    private static func interpolate(
        _ x: Double,
        _ x0: Double,
        _ y0: Double,
        _ x1: Double,
        _ y1: Double
    ) -> Double {
        let span = max(log(x1) - log(x0), 1e-9)
        let ratio = min(max((log(x) - log(x0)) / span, 0), 1)
        return y0 + (y1 - y0) * ratio
    }

    /// 黑电平锚点（线性光）：取 p2 / p1 分位的保守侧并封顶。
    ///
    /// 上限从 0.05 收到 0.02（暗光整改 P0-2 二次调参）：0.05 会把 p2 与 p10 压成同一级，
    /// 暗部直接平台化。同时引入 p1——灰雾重时 p2 会一起抬起来，p1 才是「真正的黑」。
    public static func blackAnchor(_ statistics: ToneStatistics) -> Double {
        guard statistics.isUsable else { return 0 }
        let ratio = AppConfiguration.Enhancement.lumaBlackAnchorRatio
        let deepRatio = AppConfiguration.Enhancement.lumaBlackAnchorDeepRatio
        let fromMedian = max(statistics.blackLevel, 0) * ratio
        let fromDeep = max(statistics.deepLevel, 0) * deepRatio
        let raw = min(fromMedian, fromDeep)
        return min(raw, AppConfiguration.Enhancement.lumaBlackAnchorMax)
    }

    /// 锚点以下斜坡的顶点（曲线输入域，线性光）。
    ///
    /// 平台化的另一半原因在锚定本身：`[anchor, 1] → [0, 1]` 把 anchor 以下全压到 0，
    /// 曲线黑位地板再把 0 统一抬到 7 级，整片暗部只剩一个数。这里反解曲线——
    /// 找出「经过曲线后正好是黑位地板 + `rampLevels` 级」的输入值，锚点以下就压缩到
    /// `[0, 该值]`：暗部仍是一条有级差的斜坡，而不是一块死板。
    public static func blackRampTop(
        curve: ToneCurve,
        recipe: StyleRecipe,
        rampLevels: Double = AppConfiguration.Enhancement.lumaBlackRampLevels
    ) -> Double {
        let target = recipe.blackLiftLevels + max(rampLevels, 1)
        var low = 0.0
        var high = 0.25
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if recipe.publishedLevel(curveOutput: curve.value(at: mid)) < target {
                low = mid
            } else {
                high = mid
            }
        }
        // 至少留一个可分辨的正值：全 0 会退回旧的平台化行为。
        return max(min(high, 0.25), 1e-6)
    }
}

extension FrameColorStatistics {

    /// 合成帧线性光影调统计（p2 / p50 / p99.5）。
    ///
    /// 直接读 `rgba16Float` 位图取样，不经 `CIContext` 渲染：合成结果本就是线性光，
    /// 走 Core Image 会被按 sRGB 解释再编码，分位点会整体偏移（实测 0.45 读成 192.8/255），
    /// 归一化增益随之算错。位图直读没有色彩管理参与，域与曲线输入严格一致。
    public static func toneStatistics(of pixelBuffer: CVPixelBuffer) -> ToneStatistics {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_64RGBAHalf else {
            // 非合成缓冲（如相机 420f 帧）：不做统计，归一化退化到中性。
            return .empty
        }
        do {
            guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
                return .empty
            }
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            guard width > 0, height > 0,
                  let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
                return .empty
            }
            // 64RGBAHalf = rgba16Float，每通道 2 字节（Float16）。必须按 16 位绑定读取，
            // 若按 Float(4 字节) 强转，相邻两个 half 会被拼成一个错误的 32 位值，
            // 分位点整体失真，撞顶预测随之失效（该回压的高光没回压，成片过曝）。
            let rowElems = CVPixelBufferGetBytesPerRow(pixelBuffer) / MemoryLayout<Float16>.size
            let half = base.assumingMemoryBound(to: Float16.self)
            // 目标样本量约 2 万像素：分位点足够稳，成本与 24MP 全扫相比可忽略。
            let stride = max(1, Int((Double(width * height) / 20_000).squareRoot()))

            var lumas: [Double] = []
            lumas.reserveCapacity(20_000)
            var y = 0
            while y < height {
                var x = 0
                while x < width {
                    let offset = y * rowElems + x * 4
                    let r = Double(half[offset])
                    let g = Double(half[offset + 1])
                    let b = Double(half[offset + 2])
                    // 线性光域用 Rec.709 亮度权重（显示域的 601 权重不适用于此处）。
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    if luma.isFinite {
                        lumas.append(max(luma, 0))
                    }
                    x += stride
                }
                y += stride
            }
            guard !lumas.isEmpty else { return .empty }
            lumas.sort()

            return ToneStatistics(
                blackLevel: percentile(lumas, 0.02),
                medianLuma: percentile(lumas, 0.5),
                whiteLevel: percentile(lumas, 0.995),
                deepLevel: percentile(lumas, 0.01),
                highlightLevel: percentile(lumas, 0.95)
            )
        }
    }

    /// 稳健平均色（线性光），供帧间曝光归一化使用。
    ///
    /// 与 `meanColor` 同域同量纲，但先按亮度裁掉最暗/最亮各 10% 的像素：
    /// 夜景里的路灯、招牌、天空透光区会显著拉偏整帧均值，裁尾后代表的是
    /// 「场景主体」而不是「最亮的那片灯」——这是短时长被当亮度增益放大的直接诱因。
    public static func robustMeanColor(of pixelBuffer: CVPixelBuffer) -> SIMD3<Double> {
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = input.extent
        guard extent.width > 0, extent.height > 0 else { return .zero }

        let targetWidth = 64
        let scale = Double(targetWidth) / Double(extent.width)
        let width = targetWidth
        let height = max(1, Int((Double(extent.height) * scale).rounded()))
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        var bitmap = [UInt8](repeating: 0, count: width * height * 4)
        bitmap.withUnsafeMutableBytes { bytes in
            statisticsContext.render(
                small,
                toBitmap: bytes.baseAddress!,
                rowBytes: width * 4,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .RGBA8,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
            )
        }

        let count = width * height
        var ordered = [(luma: Double, index: Int)](repeating: (0, 0), count: count)
        for index in 0..<count {
            let offset = index * 4
            let r = Double(bitmap[offset])
            let g = Double(bitmap[offset + 1])
            let b = Double(bitmap[offset + 2])
            ordered[index] = ((0.299 * r + 0.587 * g + 0.114 * b) / 255.0, index)
        }
        ordered.sort { $0.luma < $1.luma }

        let trim = Int((Double(count) * 0.1).rounded(.down))
        let lower = min(trim, count - 1)
        let upper = max(count - trim, lower + 1)

        var sum = SIMD3<Double>.zero
        var used = 0
        for position in lower..<upper {
            let offset = ordered[position].index * 4
            sum.x += Double(bitmap[offset])
            sum.y += Double(bitmap[offset + 1])
            sum.z += Double(bitmap[offset + 2])
            used += 1
        }
        guard used > 0 else { return .zero }

        let mean = sum / Double(used)
        // 与 `meanColor` 一致：显示域均值转线性光。
        return SIMD3(
            pow(max(mean.x, 0) / 255.0, 2.2),
            pow(max(mean.y, 0) / 255.0, 2.2),
            pow(max(mean.z, 0) / 255.0, 2.2)
        )
    }

    private static func percentile(_ sorted: [Double], _ ratio: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let position = min(max(Int(Double(sorted.count - 1) * ratio), 0), sorted.count - 1)
        return sorted[position]
    }
}

/// 统计专用 CIContext：不做域转换、不缓存中间态。
///
/// 与 `FrameColorStatistics` 内的同名 context 语义一致，独立一份是为了让本文件的
/// 统计扩展不必依赖原文件的 private 成员，两个统计互不影响。
private let statisticsContext = CIContext(options: [
    .workingColorSpace: NSNull(),
    .outputColorSpace: NSNull(),
    .cacheIntermediates: false
])
