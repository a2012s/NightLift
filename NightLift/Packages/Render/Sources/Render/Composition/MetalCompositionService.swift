import Core
import CoreVideo
import Foundation
import Metal
import simd

/// 合成累加器精度（TR-4.5.2 第 1 步）。
public enum AccumulatorPrecision: Sendable, Equatable {
    case float16
    case uint8

    var pixelFormat: MTLPixelFormat {
        switch self {
        case .float16: return .rgba16Float
        case .uint8: return .rgba8Unorm
        }
    }
}

/// 归一化输出格式；分段合成的检查点用 BGRA 降低临时内存。
public enum CompositionOutputFormat: Sendable, Equatable {
    case halfFloat
    case bgra8

    var pixelFormat: MTLPixelFormat {
        switch self {
        case .halfFloat: return .rgba16Float
        case .bgra8: return .bgra8Unorm
        }
    }
}

/// 8 位累加器的块权重定点化（0…255）。
///
/// `rgba8Unorm` 的 A 通道只有 8 位，直接按 1/N 缩放后 0.1/0.3/0.5
/// 会落到很粗的码值。先把权重量化到 0…255 再按 1/N 缩放，可保证
/// 常用档位映射到互不相同的码值；残余量化误差 ≤ 0.5/255/帧。
enum WeightFixedPoint {
    static let steps: Float = 255

    static func code(for weight: Float) -> Int {
        let clamped = min(max(weight, 0), 1)
        return Int((clamped * steps).rounded())
    }

    static func quantize(_ weights: [Float]) -> [Float] {
        weights.map { Float(code(for: $0)) / steps }
    }
}

/// 单次合成选项。
public struct CompositionOptions: Sendable, Equatable {
    public let precision: AccumulatorPrecision
    /// 权重整体缩放，8 位累加器按帧数缩放以避免 0…1 溢出。
    public let weightScale: Float

    public init(precision: AccumulatorPrecision = .float16, weightScale: Float = 1) {
        self.precision = precision
        self.weightScale = weightScale
    }

    public static let standard = CompositionOptions()
}

/// Metal 合成服务（TR-3.5.1 ~ TR-3.5.5）。
///
/// - 单张累加器：RGB 存加权颜色和，A 存权重和；
/// - 逐帧以加法混合累加，合成期间不做归一化；
/// - 结束时按像素执行 `RGB / max(A, ε)`，权重不足处回退参考帧；
/// - 每次合入后同步等待 GPU 完成，保证采集缓冲可回收（TR-3.5.4）。
public final class MetalCompositionService: CompositionServicing, @unchecked Sendable {

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let accumulatePipeline16: MTLRenderPipelineState
    private let accumulatePipeline8: MTLRenderPipelineState
    private let normalizePipeline16: MTLRenderPipelineState
    private let normalizePipeline8: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    /// 复用同尺寸权重纹理，避免每帧新建 MTLTexture（热路径对象分配）。
    private let weightTextureLock = NSLock()
    private var cachedWeightTexture: MTLTexture?

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device else {
            throw NightError.gpuPipelineCreationFailed(reason: "noMetalDevice")
        }
        self.device = device

        guard let commandQueue = device.makeCommandQueue() else {
            throw NightError.gpuPipelineCreationFailed(reason: "noCommandQueue")
        }
        self.commandQueue = commandQueue

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        } catch {
            throw NightError.gpuPipelineCreationFailed(reason: "shader=\(error.localizedDescription)")
        }

        guard let vertexFunction = library.makeFunction(name: "fullscreenVertex"),
              let accumulateFunction = library.makeFunction(name: "accumulateFragment"),
              let normalizeFunction = library.makeFunction(name: "normalizeFragment") else {
            throw NightError.gpuPipelineCreationFailed(reason: "missingFunction")
        }

        do {
            accumulatePipeline16 = try Self.makeAccumulatePipeline(
                device: device,
                vertexFunction: vertexFunction,
                fragmentFunction: accumulateFunction,
                pixelFormat: .rgba16Float
            )
            accumulatePipeline8 = try Self.makeAccumulatePipeline(
                device: device,
                vertexFunction: vertexFunction,
                fragmentFunction: accumulateFunction,
                pixelFormat: .rgba8Unorm
            )
        } catch {
            throw NightError.gpuPipelineCreationFailed(reason: "accumulatePipeline")
        }

        do {
            normalizePipeline16 = try Self.makeNormalizePipeline(
                device: device,
                vertexFunction: vertexFunction,
                fragmentFunction: normalizeFunction,
                pixelFormat: .rgba16Float
            )
            normalizePipeline8 = try Self.makeNormalizePipeline(
                device: device,
                vertexFunction: vertexFunction,
                fragmentFunction: normalizeFunction,
                pixelFormat: .bgra8Unorm
            )
        } catch {
            throw NightError.gpuPipelineCreationFailed(reason: "normalizePipeline")
        }

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else {
            throw NightError.gpuPipelineCreationFailed(reason: "textureCache")
        }
        textureCache = cache
    }

    public func compose(_ input: CompositionInput) throws -> CVPixelBuffer {
        try compose(input, options: .standard)
    }

    /// 按指定精度合成；8 位累加器用于低内存降级（TR-4.5.2）。
    public func compose(
        _ input: CompositionInput,
        options: CompositionOptions
    ) throws -> CVPixelBuffer {
        let session = try beginComposition(reference: input.reference, options: options)
        for frame in input.frames {
            try session.append(frame)
        }
        return try session.finish()
    }

    /// 开始流式合成：逐帧追加，帧缓冲在 `append` 返回后即可释放（TR-4.5.2 第一道防线）。
    public func beginComposition(
        reference: CVPixelBuffer,
        options: CompositionOptions = .standard
    ) throws -> CompositionSession {
        try CompositionSession(service: self, reference: reference, options: options)
    }

    // MARK: - 流式会话内部接口

    fileprivate func makeAccumulatorTexture(
        width: Int,
        height: Int,
        precision: AccumulatorPrecision
    ) throws -> MTLTexture {
        try makeAccumulator(
            width: width,
            height: height,
            pixelFormat: precision.pixelFormat
        )
    }

    fileprivate func wrapTexture(
        _ pixelBuffer: CVPixelBuffer
    ) throws -> (cvTexture: CVMetalTexture, texture: MTLTexture) {
        try wrap(pixelBuffer)
    }

    fileprivate func appendFrame(
        _ frame: CompositionFrame,
        accumulator: MTLTexture,
        options: CompositionOptions,
        clear: Bool
    ) throws {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw NightError.renderFailed(reason: "noCommandBuffer")
        }
        let pipeline = options.precision == .uint8
            ? accumulatePipeline8
            : accumulatePipeline16
        let frameCV = try wrap(frame.pixelBuffer)
        // 8 位累加器先把块权重定点到 0…255，避免 0.1/0.3/0.5 在 A 通道糊成同档。
        let quantizedWeights = options.precision == .uint8
            ? frame.blockWeights.map(WeightFixedPoint.quantize)
            : frame.blockWeights
        let weights = try makeWeightTexture(
            weights: quantizedWeights,
            width: frame.blockGridWidth,
            height: frame.blockGridHeight
        )
        let width = accumulator.width
        let height = accumulator.height
        try encodeFrame(
            frameTexture: frameCV.texture,
            weights: weights,
            transform: frame.transform,
            gains: frame.gains,
            outputWidth: width,
            outputHeight: height,
            accumulator: accumulator,
            pipeline: pipeline,
            weightScale: options.weightScale,
            commandBuffer: commandBuffer,
            clear: clear
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error {
            throw NightError.renderFailed(reason: error.localizedDescription)
        }
        withExtendedLifetime(frameCV.cvTexture) {}
    }

    fileprivate func normalize(
        accumulator: MTLTexture,
        reference: MTLTexture,
        outputFormat: CompositionOutputFormat = .halfFloat
    ) throws -> CVPixelBuffer {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw NightError.renderFailed(reason: "noCommandBuffer")
        }
        let outputBuffer = try makeOutputBuffer(
            width: accumulator.width,
            height: accumulator.height,
            format: outputFormat
        )
        let outputCV = try wrap(outputBuffer)
        try encodeNormalize(
            accumulator: accumulator,
            reference: reference,
            output: outputCV.texture,
            pipeline: outputFormat == .bgra8
                ? normalizePipeline8
                : normalizePipeline16,
            commandBuffer: commandBuffer
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error {
            throw NightError.renderFailed(reason: error.localizedDescription)
        }
        withExtendedLifetime(outputCV.cvTexture) {}
        return outputBuffer
    }

    private static func makeNormalizePipeline(
        device: MTLDevice,
        vertexFunction: MTLFunction,
        fragmentFunction: MTLFunction,
        pixelFormat: MTLPixelFormat
    ) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func makeAccumulatePipeline(
        device: MTLDevice,
        vertexFunction: MTLFunction,
        fragmentFunction: MTLFunction,
        pixelFormat: MTLPixelFormat
    ) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        if let attachment = descriptor.colorAttachments[0] {
            attachment.pixelFormat = pixelFormat
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .one
        }
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    // MARK: - 渲染编码

    private func encodeFrame(
        frameTexture: MTLTexture,
        weights: MTLTexture,
        transform: Matrix3x3,
        gains: SIMD3<Float>,
        outputWidth: Int,
        outputHeight: Int,
        accumulator: MTLTexture,
        pipeline: MTLRenderPipelineState,
        weightScale: Float,
        commandBuffer: MTLCommandBuffer,
        clear: Bool
    ) throws {
        let descriptor = MTLRenderPassDescriptor()
        guard let attachment = descriptor.colorAttachments[0] else {
            throw NightError.renderFailed(reason: "noColorAttachment")
        }
        attachment.texture = accumulator
        attachment.loadAction = clear ? .clear : .load
        attachment.storeAction = .store
        attachment.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw NightError.renderFailed(reason: "noRenderEncoder")
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(frameTexture, index: 0)
        encoder.setFragmentTexture(weights, index: 1)

        var matrix = simd_float3x3(
            SIMD3<Float>(Float(transform.m11), Float(transform.m21), Float(transform.m31)),
            SIMD3<Float>(Float(transform.m12), Float(transform.m22), Float(transform.m32)),
            SIMD3<Float>(Float(transform.m13), Float(transform.m23), Float(transform.m33))
        )
        var gains = gains
        var size = SIMD2<Float>(Float(outputWidth), Float(outputHeight))
        var scale = weightScale
        encoder.setFragmentBytes(&matrix, length: MemoryLayout<simd_float3x3>.stride, index: 0)
        encoder.setFragmentBytes(&gains, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setFragmentBytes(&size, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        encoder.setFragmentBytes(&scale, length: MemoryLayout<Float>.stride, index: 3)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    private func encodeNormalize(
        accumulator: MTLTexture,
        reference: MTLTexture,
        output: MTLTexture,
        pipeline: MTLRenderPipelineState,
        commandBuffer: MTLCommandBuffer
    ) throws {
        let descriptor = MTLRenderPassDescriptor()
        guard let attachment = descriptor.colorAttachments[0] else {
            throw NightError.renderFailed(reason: "noColorAttachment")
        }
        attachment.texture = output
        attachment.loadAction = .dontCare
        attachment.storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw NightError.renderFailed(reason: "noRenderEncoder")
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(accumulator, index: 0)
        encoder.setFragmentTexture(reference, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    // MARK: - 纹理

    private func makeAccumulator(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw NightError.outOfMemory(stage: "accumulator")
        }
        return texture
    }

    private func makeWeightTexture(weights: [Float]?, width: Int, height: Int) throws -> MTLTexture {
        let gridWidth = max(width, 1)
        let gridHeight = max(height, 1)
        let values: [Float]
        if let weights, weights.count >= gridWidth * gridHeight {
            values = weights
        } else {
            values = [Float](repeating: 1, count: gridWidth * gridHeight)
        }

        weightTextureLock.lock()
        defer { weightTextureLock.unlock() }

        let texture: MTLTexture
        if let cached = cachedWeightTexture,
           cached.width == gridWidth,
           cached.height == gridHeight {
            texture = cached
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Float,
                width: gridWidth,
                height: gridHeight,
                mipmapped: false
            )
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let created = device.makeTexture(descriptor: descriptor) else {
                throw NightError.outOfMemory(stage: "weightTexture")
            }
            cachedWeightTexture = created
            texture = created
        }

        values.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, gridWidth, gridHeight),
                mipmapLevel: 0,
                withBytes: bytes.baseAddress!,
                bytesPerRow: gridWidth * MemoryLayout<Float>.size
            )
        }
        return texture
    }

    private func makeOutputBuffer(
        width: Int,
        height: Int,
        format: CompositionOutputFormat
    ) throws -> CVPixelBuffer {
        let pixelFormat = format == .bgra8
            ? kCVPixelFormatType_32BGRA
            : kCVPixelFormatType_64RGBAHalf
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            pixelFormat,
            attributes as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else {
            throw NightError.outOfMemory(stage: "compositionOutput")
        }
        return pixelBuffer
    }

    private func wrap(
        _ pixelBuffer: CVPixelBuffer
    ) throws -> (cvTexture: CVMetalTexture, texture: MTLTexture) {
        guard let textureCache else {
            throw NightError.gpuPipelineCreationFailed(reason: "textureCache")
        }
        let pixelFormat: MTLPixelFormat
        switch CVPixelBufferGetPixelFormatType(pixelBuffer) {
        case kCVPixelFormatType_32BGRA:
            pixelFormat = .bgra8Unorm
        case kCVPixelFormatType_64RGBAHalf:
            pixelFormat = .rgba16Float
        default:
            throw NightError.frameFormatUnconvertible
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil,
            textureCache,
            pixelBuffer,
            nil,
            pixelFormat,
            width,
            height,
            0,
            &cvTexture
        )
        guard status == kCVReturnSuccess,
              let cvTexture,
              let texture = CVMetalTextureGetTexture(cvTexture) else {
            throw NightError.renderFailed(reason: "textureWrap=\(status)")
        }
        return (cvTexture, texture)
    }
}

/// 流式合成会话：持有单张累加器，逐帧追加后立即同步回收。
public final class CompositionSession: @unchecked Sendable {

    private let service: MetalCompositionService
    private let accumulator: MTLTexture
    private let referenceCV: CVMetalTexture
    private let referenceTexture: MTLTexture
    private let options: CompositionOptions
    private var isFinished = false

    fileprivate init(
        service: MetalCompositionService,
        reference: CVPixelBuffer,
        options: CompositionOptions
    ) throws {
        let width = CVPixelBufferGetWidth(reference)
        let height = CVPixelBufferGetHeight(reference)
        guard width > 0, height > 0 else {
            throw NightError.planParameterOutOfRange(detail: "emptyReference")
        }

        self.service = service
        self.options = options
        self.accumulator = try service.makeAccumulatorTexture(
            width: width,
            height: height,
            precision: options.precision
        )
        let wrappedReference = try service.wrapTexture(reference)
        self.referenceCV = wrappedReference.cvTexture
        self.referenceTexture = wrappedReference.texture

        // 参考帧以满权重写入累加器，清空旧内容。
        try service.appendFrame(
            CompositionFrame(
                pixelBuffer: reference,
                transform: .identity,
                gains: SIMD3<Float>(1, 1, 1),
                blockWeights: nil,
                blockGridWidth: 1,
                blockGridHeight: 1
            ),
            accumulator: accumulator,
            options: options,
            clear: true
        )
    }

    /// 追加一帧；返回后调用方即可释放该帧缓冲。
    public func append(_ frame: CompositionFrame) throws {
        guard !isFinished else {
            throw NightError.renderFailed(reason: "compositionSessionFinished")
        }
        try service.appendFrame(
            frame,
            accumulator: accumulator,
            options: options,
            clear: false
        )
    }

    /// 归一化并输出；调用后会话失效。分段检查点可选用 BGRA 降低临时内存。
    public func finish(output: CompositionOutputFormat = .halfFloat) throws -> CVPixelBuffer {
        guard !isFinished else {
            throw NightError.renderFailed(reason: "compositionSessionFinished")
        }
        isFinished = true
        return try service.normalize(
            accumulator: accumulator,
            reference: referenceTexture,
            outputFormat: output
        )
    }
}

// MARK: - 着色器

private extension MetalCompositionService {

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut fullscreenVertex(uint vertexID [[vertex_id]]) {
        float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        out.uv = uvs[vertexID];
        return out;
    }

    static inline float3 srgbToLinear(float3 color) {
        return pow(max(color, float3(0.0)), float3(2.2));
    }

    fragment half4 accumulateFragment(
        VertexOut in [[stage_in]],
        texture2d<float> frame [[texture(0)]],
        texture2d<float> weights [[texture(1)]],
        constant float3x3 &transform [[buffer(0)]],
        constant float3 &gains [[buffer(1)]],
        constant float2 &size [[buffer(2)]],
        constant float &accumulationScale [[buffer(3)]]
    ) {
        constexpr sampler textureSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        float2 referencePixel = in.uv * size;
        float3 floating = transform * float3(referencePixel, 1.0);
        float2 floatingPixel = floating.xy / floating.z;
        float2 floatingUV = floatingPixel / size;

        float weight = weights.sample(textureSampler, in.uv).r * accumulationScale;
        if (floatingUV.x < 0.0 || floatingUV.x > 1.0 || floatingUV.y < 0.0 || floatingUV.y > 1.0) {
            weight = 0.0;
        }
        if (weight <= 0.0) {
            return half4(0.0h);
        }

        float3 color = srgbToLinear(frame.sample(textureSampler, floatingUV).rgb) * gains;
        return half4(half3(color * weight), half(weight));
    }

    fragment half4 normalizeFragment(
        VertexOut in [[stage_in]],
        texture2d<float> accumulator [[texture(0)]],
        texture2d<float> reference [[texture(1)]]
    ) {
        constexpr sampler textureSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 accumulated = accumulator.sample(textureSampler, in.uv);
        float weight = accumulated.a;
        float3 rgb;
        if (weight < 1e-6) {
            rgb = srgbToLinear(reference.sample(textureSampler, in.uv).rgb);
        } else {
            rgb = accumulated.rgb / weight;
        }
        return half4(half3(rgb), 1.0h);
    }
    """
}
