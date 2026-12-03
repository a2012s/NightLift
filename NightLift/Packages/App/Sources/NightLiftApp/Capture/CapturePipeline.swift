import Capture
import Core
import CoreVideo
import Foundation
import ImageIO
import Render

/// 单次拍摄请求。
struct CaptureRequest: Sendable {
    let tier: AppConfiguration.ResolutionTier
    let userEV: Double
    let isStable: Bool
    let lensIdentifier: String
    let forcedTonePreset: TonePreset?
    /// 热状态 / 低电量下的帧数缩放（4.7 / 5.2.4）。
    let frameCapScale: Double
    /// 手动时长（秒）；nil 表示自动时长（TR-3.3.9）。
    let manualDuration: Double?
    let capturedAt: Date
    let deviceModel: String
    let appVersion: String
    let exifOrientation: Int
}

/// 采集进度。
struct CapturePipelineProgress: Sendable {
    let elapsedSeconds: Double
    let plannedSeconds: Double
    let mergedFrames: Int
    let plannedFrames: Int
}

/// 单次拍摄结果。
struct CaptureOutcome: @unchecked Sendable {
    let photo: OutputPhoto
    let mergedFrames: Int
    let plannedFrames: Int
    let preset: TonePreset
    let effectiveGainEV: Double
    let qualityDegradation: QualityDegradation?
    /// 诊断用：帧统计、通道与分阶段耗时（NFR-5.3.2）。
    let frameStatistics: FrameStatistics
    let channel: String
    let compositionMode: String
    let stageMilliseconds: [String: Int]
    /// 处理阶段丢弃的帧数（P1-5）。
    let processingDropped: Int
}

/// 端到端采集编排：计划 → 帧源 → 配准 → 合成 → 增强 → 输出。
///
/// 采集与合成在同一循环内完成：只常驻参考帧与当前帧，不再缓存全部帧（P0-1）。
/// 不依赖 UI；CPU/GPU 工作在任何调用线程执行，ViewModel 负责进度回调切主线程。
final class CapturePipeline: @unchecked Sendable {

    private let sessionManager: CaptureSessionManager
    private let alignmentService = AlignmentService()
    private let exposureNormalizer = ExposureNormalizer()
    private let enhancementService = EnhancementService()
    private let outputService: OutputService
    private let noiseReducer: LightweightNoiseReducer
    private let mismatchAnalyzer = BlockMismatchAnalyzer()
    private let faceDetector: FaceDetector
    private let pixelBufferConverter = PixelBufferConverter()
    private let compositionService: MetalCompositionService?

    /// GPU 合成管线是否可用；不可用时快门应保持禁用（P2-5）。
    var isReady: Bool { compositionService != nil }

    init(sessionManager: CaptureSessionManager) {
        self.sessionManager = sessionManager
        let output = OutputService()
        self.outputService = output
        self.noiseReducer = LightweightNoiseReducer(context: output.sharedContext)
        self.faceDetector = FaceDetector(context: output.sharedContext)
        do {
            self.compositionService = try MetalCompositionService()
        } catch {
            // P2-5：初始化即暴露 GPU 管线失败，避免等到按下快门才报错。
            Logger.shared.error(
                "Metal 合成管线初始化失败：\(error.localizedDescription)",
                category: "capture"
            )
            self.compositionService = nil
        }
    }

    @concurrent
    func capture(
        request: CaptureRequest,
        onProgress: @escaping @Sendable (CapturePipelineProgress) -> Void,
        onProcessing: @escaping @Sendable () -> Void,
        onCaptureStarted: @escaping @Sendable () -> Void
    ) async throws -> CaptureOutcome {
        // 内存降级先于帧源创建（P1-3）：回退 12MP 时不再按原档位采集。
        let mode = MemoryDegradationPolicy.mode(
            tier: request.tier,
            availableBytes: ProcessMemory.availableBytes()
        )
        let workingTier: AppConfiguration.ResolutionTier =
            mode == .fallback12MP ? .twelveMP : request.tier

        // P0-2：按目标档位选择 format 后再读取能力与曝光。
        guard let capabilities = await sessionManager.prepareCapture(for: workingTier) else {
            throw NightError.deviceUnavailable
        }
        guard let exposure = await sessionManager.currentExposureState() else {
            throw NightError.sessionStartFailed(reason: "exposureUnavailable")
        }

        // 1. 拍摄计划（TR-3.3.1 ~ TR-3.3.3）
        let basePlan = try ExposurePlanBuilder.makePlan(ExposurePlanInput(
            autoExposureDuration: exposure.duration,
            autoISO: exposure.iso,
            exposureTargetOffset: exposure.targetOffset,
            userEVCompensation: request.userEV,
            isStable: request.isStable,
            tier: workingTier,
            format: capabilities.formatCapabilities,
            manualDuration: request.manualDuration
        ))
        // P2-2：缩放系数先钳制，且结果不得超过原计划帧数。
        let scale = request.frameCapScale.isFinite
            ? min(max(request.frameCapScale, 0), 1)
            : 1
        let scaledCount = Int((Double(basePlan.frameCount) * scale).rounded())
        let frameCount = max(
            AppConfiguration.Diagnostics.fallbackFrameThreshold,
            min(basePlan.frameCount, scaledCount)
        )
        let plan = ExposurePlan(
            duration: basePlan.duration,
            frameDuration: basePlan.frameDuration,
            iso: basePlan.iso,
            frameCount: frameCount,
            targetOffsetEV: basePlan.targetOffsetEV,
            targetExposure: basePlan.targetExposure
        )

        // 2. 帧源（TR-3.2.1 / D-1）
        let channel = capabilities.captureChannel(for: workingTier)
        let source: FrameSource
        switch channel {
        case .video:
            source = try await sessionManager.makeVideoFrameSource(plan: plan)
        case .photo:
            source = try await sessionManager.makePhotoFrameSource(
                plan: plan,
                tier: workingTier
            )
        case .photoSingle:
            // D-4 未决，V1 不进入 48MP 单帧路径。
            throw NightError.unsupportedResolution(requested: request.tier, fallback: nil)
        }

        defer { sessionManager.resumeAutoExposure() }

        guard let compositionService else {
            throw NightError.gpuPipelineCreationFailed(reason: "compositionInit")
        }

        // 3. 采集 + 流式合成：边收边处理，只常驻参考帧与当前帧（P0-1）。
        try await source.start()
        onCaptureStarted()

        let captureStart = Date()
        let processingStartLimit = AppConfiguration.Timeout.processingTimeoutSeconds(
            for: workingTier,
            frameCount: plan.frameCount
        )
        let timeoutTask = Task {
            do {
                try await Task.sleep(
                    for: .seconds(plan.duration + AppConfiguration.FramePlan.captureTimeoutPaddingSeconds)
                )
                await source.stop()
            } catch {
                // P1-4：取消后不得再执行 stop()。
                return
            }
        }

        let compositionOptions = CompositionOptions(
            precision: mode == .standard ? .float16 : .uint8,
            weightScale: mode == .standard ? 1 : 1 / Float(max(1, plan.frameCount))
        )
        let segmentedSplit = max(1, (plan.frameCount - 1) / 2)

        var iterator = source.frames.makeAsyncIterator()
        var reference: CVPixelBuffer?
        var referenceMean = SIMD3<Double>.zero
        var sharpnessGate = SharpnessGate()
        var activeSession: CompositionSession?
        var faceBoxes: [CGRect] = []
        var validFrameCount = 0
        var nonReferenceIndex = 0
        var processingDropped = 0
        var prepareSeconds: Double = 0
        var mergeSeconds: Double = 0
        var alignSeconds: Double = 0
        var lastFrameAt: Date?
        var mergeLoopStart: Date?

        func checkProcessingTimeout() throws {
            guard let lastFrameAt else { return }
            let elapsed = Date().timeIntervalSince(lastFrameAt)
            if elapsed > processingStartLimit {
                throw NightError.compositionTimeout(
                    elapsedSeconds: elapsed,
                    limitSeconds: processingStartLimit
                )
            }
        }

        while let frame = await iterator.next() {
            // P2-3：处理循环支持取消，取消后不产出中间结果。
            try Task.checkCancellation()
            lastFrameAt = Date()

            if reference == nil {
                let prepareStart = Date()
                let rawReference = try pixelBufferConverter.bgra(from: frame.pixelBuffer)
                let buffer = try resizedIfNeeded(rawReference, to: workingTier)
                reference = buffer
                referenceMean = FrameColorStatistics.meanColor(of: buffer)
                sharpnessGate = SharpnessGate()
                validFrameCount = 1
                let orientation = Self.faceOrientation(
                    lens: sessionManager.currentLens,
                    exifOrientation: request.exifOrientation
                )
                faceBoxes = faceDetector.detect(
                    in: buffer,
                    orientation: orientation
                ).map(\.boundingBox)
                activeSession = try compositionService.beginComposition(
                    reference: buffer,
                    options: compositionOptions
                )
                prepareSeconds = Date().timeIntervalSince(prepareStart)
                mergeLoopStart = Date()
                onProgress(CapturePipelineProgress(
                    elapsedSeconds: Date().timeIntervalSince(captureStart),
                    plannedSeconds: plan.duration,
                    mergedFrames: validFrameCount,
                    plannedFrames: plan.frameCount
                ))
                continue
            }

            let converted = try pixelBufferConverter.bgra(from: frame.pixelBuffer)
            let buffer = try resizedIfNeeded(converted, to: workingTier)
            let sharpness = SharpnessMetric.laplacianVariance(pixelBuffer: buffer) ?? 0
            guard sharpnessGate.evaluate(sharpness: sharpness) else {
                processingDropped += 1
                continue
            }

            let alignment: AlignmentResult
            let alignStart = Date()
            do {
                alignment = try alignmentService.align(
                    reference: reference!,
                    floating: buffer
                )
            } catch {
                alignSeconds += Date().timeIntervalSince(alignStart)
                processingDropped += 1
                Logger.shared.warning(
                    "配准失败，丢弃当前帧（\(processingDropped)）：\(error.localizedDescription)",
                    category: "capture"
                )
                continue
            }
            alignSeconds += Date().timeIntervalSince(alignStart)

            let mean = FrameColorStatistics.meanColor(of: buffer)
            let gains = exposureNormalizer.gains(
                referenceMean: referenceMean,
                frameMean: mean
            )

            guard let mismatch = try? mismatchAnalyzer.weights(
                reference: reference!,
                current: buffer,
                iso: Double(frame.iso)
            ) else {
                processingDropped += 1
                Logger.shared.warning(
                    "失配权重计算失败，丢弃当前帧（\(processingDropped)）",
                    category: "capture"
                )
                continue
            }

            var weights = mismatch.weights
            if !faceBoxes.isEmpty {
                let orientation = Self.faceOrientation(
                    lens: sessionManager.currentLens,
                    exifOrientation: request.exifOrientation
                )
                FaceRegionWeighting.apply(
                    faceBoxes: faceBoxes,
                    orientation: orientation,
                    expansionRatio: AppConfiguration.Face.boxExpansionRatio,
                    factor: nonReferenceIndex == 0 ? 1 : 0.5,
                    weights: &weights,
                    gridWidth: mismatch.width,
                    gridHeight: mismatch.height
                )
            }

            // 追加后立即释放该帧缓冲，不再保留全部有效帧。
            try activeSession?.append(CompositionFrame(
                pixelBuffer: buffer,
                transform: alignment.transform,
                gains: gains,
                blockWeights: weights,
                blockGridWidth: mismatch.width,
                blockGridHeight: mismatch.height
            ))
            nonReferenceIndex += 1
            validFrameCount += 1

            // 分段合成：第一批结束后归一化，作为第二批的参考。
            if mode == .segmented,
               nonReferenceIndex == segmentedSplit,
               nonReferenceIndex < plan.frameCount - 1,
               let checkpoint = try activeSession?.finish(output: .bgra8) {
                activeSession = try compositionService.beginComposition(
                    reference: checkpoint,
                    options: compositionOptions
                )
            }

            try checkProcessingTimeout()
            onProgress(CapturePipelineProgress(
                elapsedSeconds: Date().timeIntervalSince(captureStart),
                plannedSeconds: plan.duration,
                mergedFrames: validFrameCount,
                plannedFrames: plan.frameCount
            ))
        }

        await source.stop()
        timeoutTask.cancel()
        try Task.checkCancellation()
        let mergeLoopSeconds = mergeLoopStart.map { Date().timeIntervalSince($0) } ?? 0
        let stats = source.stats

        guard reference != nil, let session = activeSession else {
            throw NightError.insufficientFrames(accepted: 0, planned: plan.frameCount)
        }
        guard validFrameCount > 0 else {
            throw NightError.insufficientFrames(accepted: 0, planned: plan.frameCount)
        }

        onProcessing()

        let finishStart = Date()
        let composited = try session.finish()
        let finishSeconds = Date().timeIntervalSince(finishStart)
        mergeSeconds = max(0, mergeLoopSeconds - alignSeconds) + finishSeconds
        let mergeSecondsExcludingAlign = mergeSeconds
        try checkProcessingTimeout()

        let enhanceStart = Date()
        // 5.1 轻量降噪：强度随 ISO 与有效帧数变化（TR-3.5.18 / TR-3.5.19）
        let noiseStrength = NoiseStrengthCalculator.strength(
            iso: plan.iso,
            effectiveFrameCount: validFrameCount
        )
        let reduced: CVPixelBuffer
        if noiseStrength > 0 {
            reduced = try noiseReducer.reduce(
                pixelBuffer: composited,
                iso: plan.iso,
                effectiveFrameCount: validFrameCount
            )
        } else {
            reduced = composited
        }
        try checkProcessingTimeout()

        // 6. 增强参数（3.5.5）
        let luma = FrameColorStatistics.lumaStats(of: reference!)
        let enhancement = enhancementService.makePlan(EnhancementRequest(
            meanLuma: luma.meanLuma,
            highlightRatio: luma.highlightRatio,
            userEV: request.userEV,
            iso: plan.iso,
            effectiveFrameCount: validFrameCount,
            forcedPreset: request.forcedTonePreset
        ))
        let enhanceSeconds = Date().timeIntervalSince(enhanceStart)

        // 7. 12MP 回退时上采样到目标档位，再输出（TR-4.5.2 第 3 步）。
        let encodeStart = Date()
        let targetSize = request.tier.pixelSize
        let finalBuffer: CVPixelBuffer
        if mode == .fallback12MP {
            finalBuffer = try pixelBufferConverter.resized(
                reduced,
                width: targetSize.width,
                height: targetSize.height
            )
        } else {
            finalBuffer = reduced
        }
        try checkProcessingTimeout()

        // 8. 输出（3.6）
        let width = CVPixelBufferGetWidth(finalBuffer)
        let height = CVPixelBufferGetHeight(finalBuffer)
        let metadata = PhotoMetadata(
            capturedAt: request.capturedAt,
            timeZone: .current,
            deviceMake: "Apple",
            deviceModel: request.deviceModel,
            orientation: request.exifOrientation,
            pixelWidth: width,
            pixelHeight: height,
            synthesizedFrameCount: validFrameCount,
            plannedFrameCount: plan.frameCount,
            frameDuration: plan.frameDuration,
            iso: plan.iso,
            gainEV: enhancement.effectiveGainEV,
            lensIdentifier: request.lensIdentifier,
            appVersion: request.appVersion
        )
        let photo = try outputService.encodeJPEG(
            from: finalBuffer,
            metadata: metadata,
            enhancement: enhancement
        )
        let encodeSeconds = Date().timeIntervalSince(encodeStart)
        try checkProcessingTimeout()

        func milliseconds(_ seconds: Double) -> Int {
            Int((seconds * 1000).rounded())
        }
        let stageMilliseconds: [String: Int] = [
            PerformanceStage.prepare.rawValue: milliseconds(prepareSeconds),
            PerformanceStage.align.rawValue: milliseconds(alignSeconds),
            PerformanceStage.merge.rawValue: milliseconds(mergeSecondsExcludingAlign),
            PerformanceStage.enhance.rawValue: milliseconds(enhanceSeconds),
            PerformanceStage.encode.rawValue: milliseconds(encodeSeconds)
        ]

        // 2.5.2 结果级兜底：有效帧 1–2 时明示环境过暗。
        let degradation: QualityDegradation?
        if validFrameCount < AppConfiguration.Diagnostics.fallbackFrameThreshold {
            degradation = .insufficientFrames
        } else {
            degradation = MemoryDegradationPolicy.qualityDegradation(for: mode)
        }

        Logger.shared.info(
            "拍摄完成：合成 \(validFrameCount)/\(plan.frameCount) 帧，"
                + "merged=\(stats.merged) rejected=\(stats.rejected) skipped=\(stats.skipped)，"
                + "处理丢弃=\(processingDropped)，通道=\(channel.rawValue)，"
                + "预设=\(enhancement.preset.rawValue)，内存模式=\(mode.rawValue)",
            category: "capture"
        )

        return CaptureOutcome(
            photo: photo,
            mergedFrames: validFrameCount,
            plannedFrames: plan.frameCount,
            preset: enhancement.preset,
            effectiveGainEV: enhancement.effectiveGainEV,
            qualityDegradation: degradation,
            frameStatistics: FrameStatistics(
                merged: stats.merged,
                rejected: stats.rejected,
                skipped: stats.skipped
            ),
            channel: channel.rawValue,
            compositionMode: mode.rawValue,
            stageMilliseconds: stageMilliseconds,
            processingDropped: processingDropped
        )
    }

    // MARK: - 缩放

    private func resizedIfNeeded(
        _ buffer: CVPixelBuffer,
        to tier: AppConfiguration.ResolutionTier
    ) throws -> CVPixelBuffer {
        let size = tier.pixelSize
        if CVPixelBufferGetWidth(buffer) == size.width,
           CVPixelBufferGetHeight(buffer) == size.height {
            return buffer
        }
        return try pixelBufferConverter.resized(
            buffer,
            width: size.width,
            height: size.height
        )
    }

    // MARK: - 方向

    /// 人脸检测方向：后置直接使用 EXIF 方向，前置补镜像（P2-1）。
    static func faceOrientation(
        lens: CameraLens,
        exifOrientation: Int
    ) -> CGImagePropertyOrientation {
        guard let exif = CGImagePropertyOrientation(rawValue: UInt32(exifOrientation)) else {
            return lens.isFront ? .leftMirrored : .right
        }
        guard lens.isFront else { return exif }
        switch exif {
        case .up: return .upMirrored
        case .down: return .downMirrored
        case .left: return .leftMirrored
        case .right: return .rightMirrored
        default: return exif
        }
    }
}
