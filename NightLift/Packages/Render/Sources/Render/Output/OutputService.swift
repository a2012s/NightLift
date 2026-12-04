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
        } else {
            // 工作/输出色彩空间置空：链路中间态是无 ICC 标注的 64RGBAHalf 线性缓冲，
            // 默认色彩管理会把它当 sRGB 解释并在 render 回 half 时做一次域转换，
            // 非线性压暗中暗部（探针实测直通渲染就被压到 0.15~0.70）。
            // 最终出图在 createCGImage 处显式指定 sRGB，色域转换只发生在那一步。
            let options: [CIContextOption: Any] = [
                .workingColorSpace: NSNull(),
                .outputColorSpace: NSNull()
            ]
            if let device = MTLCreateSystemDefaultDevice() {
                self.context = CIContext(mtlDevice: device, options: options)
            } else {
                self.context = CIContext(options: options)
            }
        }
    }

    /// 仅渲染预览，不编码。
    ///
    /// - Parameter orientation: 采集缓冲相对正向的 EXIF 方向；渲染末尾会烘焙旋转到 `.up`，
    ///   预览 `UIImage` 与落盘像素均为正向，不再依赖读取方解释 EXIF 标记。
    public func makeImage(
        from pixelBuffer: CVPixelBuffer,
        metadata: PhotoMetadata,
        enhancement: EnhancementPlan? = nil,
        filter: FilterPlan? = nil,
        orientation: CGImagePropertyOrientation = .up
    ) throws -> UIImage {
        let cgImage = try makeCGImage(
            from: pixelBuffer,
            enhancement: enhancement,
            filter: filter,
            orientation: orientation
        )
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    /// 渲染 + JPEG 编码 + 元数据写入。
    public func encodeJPEG(
        from pixelBuffer: CVPixelBuffer,
        metadata: PhotoMetadata,
        enhancement: EnhancementPlan? = nil,
        filter: FilterPlan? = nil,
        orientation: CGImagePropertyOrientation = .up,
        sequence: Int = 1
    ) throws -> OutputPhoto {
        let cgImage = try makeCGImage(
            from: pixelBuffer,
            enhancement: enhancement,
            filter: filter,
            orientation: orientation
        )

        // 像素已烘焙旋转到正向：落盘方向固定 1，宽高取旋转后的实际 extent。
        let encodedMetadata = PhotoMetadata(
            capturedAt: metadata.capturedAt,
            timeZone: metadata.timeZone,
            deviceMake: metadata.deviceMake,
            deviceModel: metadata.deviceModel,
            orientation: 1,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            synthesizedFrameCount: metadata.synthesizedFrameCount,
            plannedFrameCount: metadata.plannedFrameCount,
            frameDuration: metadata.frameDuration,
            iso: metadata.iso,
            gainEV: metadata.gainEV,
            lensIdentifier: metadata.lensIdentifier,
            appVersion: metadata.appVersion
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

        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: AppConfiguration.Output.jpegQuality,
            kCGImagePropertyExifDictionary: metadataBuilder.exifProperties(for: encodedMetadata),
            kCGImagePropertyTIFFDictionary: metadataBuilder.tiffProperties(for: encodedMetadata)
        ]
        let xmp = try metadataBuilder.xmpMetadata(for: encodedMetadata)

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
        enhancement: EnhancementPlan?,
        filter: FilterPlan?,
        orientation: CGImagePropertyOrientation
    ) throws -> CGImage {
        try renderChain(
            CIImage(cvPixelBuffer: pixelBuffer),
            enhancement: enhancement,
            filter: filter,
            inputIsLinear: true,
            orientation: orientation
        )
    }

    /// 给**已有照片**上滤镜，供「导入照片加滤镜」使用。
    ///
    /// 渲染顺序与拍摄链路完全一致（滤镜 → Vibrance → 锐化 → 暗角 → 钳制 → 抖动 → 量化），
    /// 只有两处按输入域分开处理：
    /// - 跳过 `CIGammaAdjust`：照片本身已是显示域，再压一次 gamma 整张会发灰；
    /// - 最终钳制取满量程 [0,1]：曲线黑位地板是给线性合成输出留的，抬起来会把原图的黑压成灰。
    public func makeFilteredCGImage(from image: CIImage, filter: FilterPlan?) throws -> CGImage {
        try renderChain(image, enhancement: nil, filter: filter, inputIsLinear: false)
    }

    private func renderChain(
        _ input: CIImage,
        enhancement: EnhancementPlan?,
        filter: FilterPlan?,
        inputIsLinear: Bool,
        orientation: CGImagePropertyOrientation = .up
    ) throws -> CGImage {
        let extent = input.extent
        guard !extent.isEmpty, extent.isInfinite == false else {
            throw NightError.renderFailed(reason: "emptyExtent")
        }

        // 合成输出为线性光；已有照片已是显示域，只做范围钳制，不做 gamma。
        var image = input.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])

        // TR-3.5.20：曝光调整 → 色调曲线（阴影/高光/肩部已含在曲线内）。
        let plan = enhancement
        if let plan {
            image = applyEnhancement(plan, to: image)
        }

        let gamma: CIImage
        if inputIsLinear {
            gamma = image.applyingFilter("CIGammaAdjust", parameters: [
                "inputPower": 1.0 / 2.2
            ])
        } else {
            gamma = image
        }
        StageDumper.dump(gamma, name: "01_gamma", context: context)

        // TR-3.5.29 ~ TR-3.5.31：人像磨皮 / 风景通透与色相分离饱和。
        // 位置是硬约束——在 gamma 之后（滤波在视觉域做，半径才有意义），
        // 在抖动之前（抖动一旦被后续滤波平滑，就等于白抖）。
        // 这里**不能**插入任何 clamp：磨皮 detail 是双极性信号，负半轴必须活到合成完。
        let filtered = FilterStage.apply(to: gamma, plan: filter)
        StageDumper.dump(filtered, name: "02_filtered", context: context)

        // TR-3.5.26：限幅饱和度。全局 +S 会把夜景霓虹炸成串色，改用轻饱和度——
        // 未饱和区域提彩度、已接近限幅的区域基本不动，通道溢出由白点钳制兜住。
        let saturated = filtered.applyingFilter("CIVibrance", parameters: [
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

        // TR-3.5.29：暗角。必须落在锐化之后、最终钳制之前——暗角本身就是一次
        // 空间衰减，提前做会被锐化重新放大边缘。
        let vignetted = FilterStage.applyVignette(to: sharpened, plan: filter)

        // TR-3.5.24 / TR-3.5.25：出 8 位前的最终钳制。锐化的过冲由这一层收回。
        // 拍摄链路：上限取曲线白点减去编码余量，下限取黑位地板；余量吸收 YCbCr 转换
        // 与 4:2:0 子采样的 ±3 级过冲，否则 250 级的成片解码后会漂到 253。
        // 已有照片：取满量程——原图既有黑位与高光不该被曲线预算改造。
        let ceiling: Double
        let blackFloor: Double
        if inputIsLinear {
            let recipe = plan?.recipe ?? StyleRecipe.standard
            // 暗光场景余量降到 2.5 级：灯芯与反光被 6 级余量压到 244 以下就是一片死白，
            // 剩下的过冲交给下面的 soft knee 平滑收口。
            let headroom = plan?.isDarkScene == true
                ? AppConfiguration.Enhancement.outputEncodingHeadroomLevelsDark
                : AppConfiguration.Enhancement.outputEncodingHeadroomLevels
            ceiling = (recipe.highlightCeilingLevel - headroom) / 255.0
            blackFloor = recipe.blackLiftLevels / 255.0
        } else {
            ceiling = 1.0
            blackFloor = 0.0
        }
        // 暗光走 soft knee（连续肩部），常规场景维持硬钳——常规场景的高光不集中，
        // 硬钳的副作用远小于暗部，没必要改掉已经验证过的路径。
        let clamped: CIImage
        if inputIsLinear, plan?.isDarkScene == true,
           let smooth = softKnee(vignetted, floor: blackFloor, ceiling: ceiling) {
            clamped = smooth
        } else {
            clamped = vignetted.applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(
                    x: blackFloor, y: blackFloor, z: blackFloor, w: 0
                ),
                "inputMaxComponents": CIVector(x: ceiling, y: ceiling, z: ceiling, w: 1)
            ])
        }
        StageDumper.dump(clamped, name: "03_clamped", context: context)

        // 有序抖动必须在上面这层钳制之后、量化之前：钳制会把任何越界偏移直接削平，
        // 先抖后钳等于白抖。这里只按坐标加 ±半个 8 位步长，不分配全尺寸缓冲。
        let dithered = OrderedDither.apply(to: clamped)
        StageDumper.dump(dithered, name: "04_final", context: context)

        // 烘焙旋转：放在所有空间处理（对齐/磨皮/暗角/锐化）之后、量化编码之前。
        // 旋转后像素即为正向 `.up`，预览与落盘都不再依赖读取方解释 EXIF 标记；
        // 旋转只改朝向，不重算亮度/色彩。已有照片链路（inputIsLinear=false）传入 `.up`。
        let baked: CIImage
        if orientation == .up {
            baked = dithered
        } else {
            baked = dithered.oriented(forExifOrientation: Int32(orientation.rawValue))
        }
        let bakedExtent = baked.extent

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgImage = context.createCGImage(
                  baked,
                  from: bakedExtent,
                  format: .RGBA8,
                  colorSpace: colorSpace
              ) else {
            throw NightError.renderFailed(
                reason: "cgImageCreation extent=\(Int(bakedExtent.width))x\(Int(bakedExtent.height))"
            )
        }
        return cgImage
    }

    /// 黑电平锚定：把 `[anchor, 1]` 拉伸回 `[ramp, 1]`，锚点以下压到斜坡而不是压成 0。
    ///
    /// 为什么不用 `CIColorControls inputBrightness`：那是加性平移，会把白点一起顶到
    /// 超出 1 的位置再靠钳制削平，高光层次直接丢；仿射缩放保住白点。
    /// 为什么必须有这一步：夜景合成帧的 p2 分位常在 0.07~0.25（灰雾），曲线的首锚点
    /// 如果压在 0 上，抬黑位动作抬的全是雾，成片就是「亮而不黑」的死灰。
    ///
    /// 暗光整改 P0-2 二次调参：只用仿射会把 anchor 以下整段压到 0，曲线黑位地板再把
    /// 0 统一抬到 7 级——实测成片 p2 = p10 = 7.0、跨度 0，暗部平台化。改成两段：
    /// anchor 以下按 `ramp / anchor` 压到 `[0, ramp]`（保留 8 级斜坡），anchor 以上
    /// 按 `(1 - ramp) / (1 - anchor)` 拉到白点，两段在 anchor 处连续、白点仍是 1。
    private static let anchorKernel = CIColorKernel(source: """
    kernel vec4 nlAnchorBlack(__sample s, float anchor, float ramp) {
        vec3 x = max(s.rgb, vec3(0.0));
        float belowScale = ramp / max(anchor, 0.000001);
        float aboveScale = (1.0 - ramp) / max(1.0 - anchor, 0.000001);
        vec3 below = x * vec3(belowScale);
        vec3 above = vec3(ramp) + (x - vec3(anchor)) * vec3(aboveScale);
        vec3 y = mix(below, above, step(vec3(anchor), x));
        return vec4(max(y, vec3(0.0)), 1.0);
    }
    """)

    private func anchorBlackLevel(of image: CIImage, plan: EnhancementPlan) -> CIImage {
        let anchor = min(max(plan.blackLevel, 0), 0.9)
        guard anchor > 0 else { return image }
        let ramp = min(max(plan.blackAnchorRamp, 0), 0.5)

        if let kernel = Self.anchorKernel,
           let anchored = kernel.apply(
               extent: image.extent,
               roiCallback: { _, rect in rect },
               arguments: [image, anchor, ramp]
           ) {
            return anchored
        }

        // kernel 不可用：退回旧的单段仿射（有平台化倾向，但不阻塞出片）。
        let span = 1 - anchor
        let bias = -anchor / span
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: span, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: span, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: span, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ])
    }

    /// 暗光输出 ceiling 的 soft knee：`knee` 以上按指数曲线压向 `ceiling`，不再硬撞。
    ///
    /// 硬钳为什么不行：暗光片子的高光集中在灯芯与反光，实测 21.4% 像素被钳在 244，
    /// 一块块的死白比轻微过曝更难看。指数肩部在 `knee` 处连续且斜率为 1（不会出现
    /// 一道亮边），越靠近 ceiling 压缩越强，永远不越过 ceiling。
    private static let softKneeKernel = CIColorKernel(source: """
    kernel vec4 nlSoftKnee(__sample s, float floorValue, float knee, float ceiling) {
        vec3 x = clamp(s.rgb, vec3(floorValue), vec3(ceiling));
        vec3 over = max(x - vec3(knee), vec3(0.0));
        float span = max(ceiling - knee, 0.0001);
        vec3 shaped = vec3(knee) + vec3(span) * (1.0 - exp(-over / span));
        vec3 y = mix(x, shaped, step(vec3(knee), x));
        return vec4(clamp(y, vec3(floorValue), vec3(ceiling)), 1.0);
    }
    """)

    private func softKnee(
        _ image: CIImage,
        floor blackFloor: Double,
        ceiling: Double
    ) -> CIImage? {
        let kneeLevels = AppConfiguration.Enhancement.outputSoftKneeLevels / 255.0
        let knee = max(ceiling - kneeLevels, blackFloor)
        guard let kernel = Self.softKneeKernel else { return nil }
        return kernel.apply(
            extent: image.extent,
            roiCallback: { _, rect in rect },
            arguments: [image, blackFloor, knee, ceiling]
        )
    }

    private func applyEnhancement(_ plan: EnhancementPlan, to image: CIImage) -> CIImage {
        // 暗光整改 P0-2：黑电平锚定。合成帧 p2 分位抬着的灰雾在这一步被挖掉，
        // 黑点落到 0，后面曲线的首锚点才真正压在黑位上（否则抬黑位抬的是雾）。
        // 线性光域做仿射（缩放 span + 负偏置），不走 CIExposureAdjust 的乘性增益。
        let anchored = anchorBlackLevel(of: image, plan: plan)

        // TR-3.5.27：保守白平衡。增益来自场景平均色，只吃掉部分偏色，
        // 路灯的暖光、天空的冷调都保留下来，而不是还原成灰白。
        let balanced = anchored.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: plan.whiteBalanceGains.x, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: plan.whiteBalanceGains.y, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: plan.whiteBalanceGains.z, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ])

        // 暗光整改 P0-1：这里同时叠上合成后亮度归一化增益。用户 EV 与场景补曝是
        // 「想让这张照片多亮」，归一化增益是「把 1 s / 2 s / 3 s 拉回同一基准」，
        // 两者都是 EV，合在一起下一次曝光调整完成，避免二次提亮把噪点翻倍。
        let exposed = balanced.applyingFilter("CIExposureAdjust", parameters: [
            "inputEV": log2(plan.exposureGain * plan.lumaNormalizationGain)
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
