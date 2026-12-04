import Core
import CoreImage
import CoreVideo
import Foundation

/// 轻量降噪实现（TR-3.5.18）。
///
/// 使用 `CINoiseReduction` 作为基线；强度由 `NoiseStrengthCalculator`
/// 按 ISO 与有效帧数计算。输入为合成后的线性光半精度缓冲，
/// 输出保持 `rgba16Float` 线性域，交由输出层统一做 gamma 与编码。
public final class LightweightNoiseReducer: NoiseReducer, @unchecked Sendable {

    private let context: CIContext

    /// - Parameter context: 复用 OutputService 的单一 CIContext（TR-3.6.1）。
    public init(context: CIContext? = nil) {
        self.context = context ?? CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull()
        ])
    }

    public func reduce(
        pixelBuffer: CVPixelBuffer,
        iso: Double,
        effectiveFrameCount: Int
    ) throws -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else {
            throw NightError.renderFailed(reason: "noiseReducerEmptyInput")
        }

        let strength = NoiseStrengthCalculator.strength(
            iso: iso,
            effectiveFrameCount: effectiveFrameCount
        )

        // TR-3.5.28：细节平衡「中低频厚、最高频收」。
        // 中低频厚度由色调曲线中段斜率承担，这里只负责把最高频收紧——
        // 降噪滤镜的 sharpness 保留值下调到 0.28，不让它在颗粒上留边，
        // 真正的轻锐化留到输出层用短半径 `CISharpenLuminance` 做。
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let lumaDenoised = input.applyingFilter("CINoiseReduction", parameters: [
            "inputNoiseLevel": strength,
            "inputSharpness": AppConfiguration.Enhancement.noiseHighFrequencySuppression
        ])

        // 暗光整改 P1-5：通道分离降噪。`CINoiseReduction` 只吃亮度噪声，
        // 暗部彩噪（实测本机 2 s 彩噪 6.96、3 s 4.23）它一点不动，放大后是一片红绿斑。
        // 这里把画面拆成「亮度 + 色度残差」，亮度保留降噪后的锐度，
        // 色度按 ISO 做强模糊后加回：色度的人眼分辨率天生低，模糊不掉细节。
        let output = chromaDenoised(lumaDenoised, iso: iso)

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var outputBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_64RGBAHalf,
            attributes as CFDictionary,
            &outputBuffer
        )
        guard status == kCVReturnSuccess, let outputBuffer else {
            throw NightError.outOfMemory(stage: "noiseReducerOutput")
        }

        context.render(
            output,
            to: outputBuffer,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            colorSpace: nil
        )
        return outputBuffer
    }

    // MARK: - 通道分离降噪（P1-5）

    /// 色度残差拆分：`rgb - luma + 0.5`。
    ///
    /// 抬到 0.5 是为了让残差全落在正半轴——后面要拿它去过高斯模糊，
    /// 负值在两个 kernel 之间的中间态里不好保号（且违背「双极性求差走 CIColorKernel、
    /// 不用 CISubtractBlendMode」这条铁律的正向用法）。
    private static let chromaSplitKernel = CIColorKernel(source: """
    kernel vec4 nlSplitChroma(__sample s) {
        float luma = dot(s.rgb, vec3(0.2126, 0.7152, 0.0722));
        return vec4(s.rgb - vec3(luma) + vec3(0.5), 1.0);
    }
    """)

    /// 色度合并：在「原始色度」与「邻域平均色度」之间按强度收敛，再加回亮度。
    ///
    /// `strength` 是「向邻域平均收敛的比例」：0 表示原样保留本帧色度，1 表示整块
    /// 换成模糊色度（噪声全清、色彩完全来自邻域）。这里**不把色度残差整体乘系数压向
    /// 中性灰**——旧实现 `residual = (blurred-0.5)*(1-strength)` 在降噪同时把彩色
    /// 一路推向灰，阶段帧实测降噪步 sat 0.386→0.138；改为 `mix(raw, blurred, strength)`
    /// 后，strength 只控制去局部彩抖，原始彩色在低强度下几乎原样保留。
    ///
    /// 暗部按基础图亮度算平滑权重，把 strength 提到 `darkStrength`，过渡带内插，
    /// 避免出现一圈「降噪边界」。
    private static let chromaMergeKernel = CIColorKernel(source: """
    kernel vec4 nlMergeChroma(__sample base, __sample blurred, float strength, float darkStrength, float darkLuma) {
        float luma = dot(base.rgb, vec3(0.2126, 0.7152, 0.0722));
        float lo = darkLuma * 0.55;
        float hi = darkLuma * 1.45;
        float t = clamp((luma - lo) / max(hi - lo, 0.000001), 0.0, 1.0);
        float dark = 1.0 - t * t * (3.0 - 2.0 * t);
        float mixStrength = mix(strength, darkStrength, dark);
        vec3 raw = base.rgb - vec3(luma) + vec3(0.5);
        vec3 chroma = mix(raw, blurred.rgb, mixStrength);
        vec3 residual = chroma - vec3(0.5);
        return vec4(vec3(luma) + residual, 1.0);
    }
    """)

    /// 色度降噪强度：ISO 越高、帧数越少，色度模糊半径与混合强度越大。
    ///
    /// `darkStrength` 是暗部专用强度：在 `amount` 之上叠加 `chromaDenoiseDarkAmountBoost`，
    /// 上限单独走 `chromaDenoiseDarkMaxAmount`（`chromaDenoiseMaxAmount` 在高 ISO 时已被
    /// `amount` 顶满，拿它当上限会让暗部加强失效）。
    static func chromaDenoiseParameters(
        iso: Double
    ) -> (radius: Double, amount: Double, darkAmount: Double) {
        let floor = AppConfiguration.Enhancement.noiseISOFloor
        let ceiling = AppConfiguration.Enhancement.noiseISOCeiling
        let factor = min(max((iso - floor) / max(ceiling - floor, 1), 0), 1)
        let radius = AppConfiguration.Enhancement.chromaDenoiseRadius
            + (AppConfiguration.Enhancement.chromaDenoiseMaxRadius
                - AppConfiguration.Enhancement.chromaDenoiseRadius) * factor
        let amount = AppConfiguration.Enhancement.chromaDenoiseAmount
            + (AppConfiguration.Enhancement.chromaDenoiseMaxAmount
                - AppConfiguration.Enhancement.chromaDenoiseAmount) * factor
        let darkAmount = min(
            amount + AppConfiguration.Enhancement.chromaDenoiseDarkAmountBoost,
            max(AppConfiguration.Enhancement.chromaDenoiseDarkMaxAmount, amount)
        )
        return (radius, amount, darkAmount)
    }

    /// 暗部门槛的线性光等效值（`chromaDenoiseDarkLumaLevels` 级 → 线性光）。
    ///
    /// 这一层还在线性域、且早于曝光与归一化，所以拿「显示域 40 级」反算线性值只取量级：
    /// 抬亮 1.4 倍后实际对应约 47 级，落在暗部过渡带里，不影响判定方向。
    static var darkChromaThreshold: Double {
        pow(
            AppConfiguration.Enhancement.chromaDenoiseDarkLumaLevels / 255,
            AppConfiguration.Enhancement.outputGammaExponent
        )
    }

    private func chromaDenoised(_ image: CIImage, iso: Double) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0,
              let split = Self.chromaSplitKernel,
              let merge = Self.chromaMergeKernel,
              let chroma = split.apply(
                  extent: extent,
                  roiCallback: { _, rect in rect },
                  arguments: [image]
              ) else {
            // kernel 不可用：退回纯亮度降噪，不阻塞出片。
            return image
        }

        let parameters = Self.chromaDenoiseParameters(iso: iso)
        // 铁律①：模糊前必须 clampedToExtent 再 cropped，否则边缘会被透明像素拉黑。
        let blurred = chroma
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": parameters.radius])
            .cropped(to: extent)

        return merge.apply(
            extent: extent,
            roiCallback: { _, rect in rect },
            arguments: [
                image,
                blurred,
                parameters.amount,
                parameters.darkAmount,
                Self.darkChromaThreshold
            ]
        ) ?? image
    }
}
