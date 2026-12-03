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
}

/// 端到端采集编排：计划 → 帧源 → 配准 → 合成 → 增强 → 输出。
///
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

    init(sessionManager: CaptureSessionManager) {
        self.sessionManager = sessionManager
        let output = OutputService()
        self.outputService = output
        self.noiseReducer = LightweightNoiseReducer(context: output.sharedContext)
        self.faceDetector = FaceDetector(context: output.sharedContext)
        self.compositionService = try? MetalCompositionService()
    }

    func capture(
        request: CaptureRequest,
        onProgress: @escaping @Sendable (CapturePipelineProgress) -> Void,
        onProcessing: @escaping @Sendable () -> Void,
        onCaptureStarted: @escaping @Sendable () -> Void
    ) async throws -> CaptureOutcome {
        guard let capabilities = sessionManager.currentCapabilities else {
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
            tier: request.tier,
            format: capabilities.formatCapabilities,
            manualDuration: request.manualDuration
        ))
        let frameCount = max(
            3,
            Int((Double(basePlan.frameCount) * request.frameCapScale).rounded())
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
        let channel = capabilities.captureChannel(for: request.tier)
        let source: FrameSource
        switch channel {
        case .video:
            source = try await sessionManager.makeVideoFrameSource(plan: plan)
        case .photo:
            source = try await sessionManager.makePhotoFrameSource(
                plan: plan,
                tier: request.tier
            )
        case .photoSingle:
            // D-4 未决，V1 不进入 48MP 单帧路径。
            throw NightError.unsupportedResolution(requested: request.tier, fallback: nil)
        }

        defer { sessionManager.resumeAutoExposure() }

        // 3. 采集（忙则跳过、曝光校验由帧源内部完成）
        try await source.start()
        onCaptureStarted()
        var frames = await collectFrames(
            from: source,
            plan: plan,
            onProgress: onProgress
        )
        await source.stop()
        let stats = source.stats
        let totalFrameCount = frames.count

        guard totalFrameCount > 0 else {
            throw NightError.insufficientFrames(accepted: 0, planned: plan.frameCount)
        }

        onProcessing()

        // 处理阶段超时（2.5.3）：从最后一帧采集完成开始计时。
        let processingStart = Date()
        let timeoutLimit = AppConfiguration.Timeout.processingTimeoutSeconds(
            for: request.tier,
            frameCount: totalFrameCount
        )
        func checkProcessingTimeout() throws {
            let elapsed = Date().timeIntervalSince(processingStart)
            if elapsed > timeoutLimit {
                throw NightError.compositionTimeout(
                    elapsedSeconds: elapsed,
                    limitSeconds: timeoutLimit
                )
            }
        }

        // 内存降级模式（TR-4.5.2）：标准 → 降精度 → 分段 → 12MP 回退。
        let mode = MemoryDegradationPolicy.mode(
            tier: request.tier,
            availableBytes: ProcessMemory.availableBytes()
        )
        let workingTier: AppConfiguration.ResolutionTier =
            mode == .fallback12MP ? .twelveMP : request.tier

        guard let compositionService else {
            throw NightError.gpuPipelineCreationFailed(reason: "compositionInit")
        }

        // 4. 配准 + 帧间归一化 + 流式合成（3.4 / 3.5）
        let prepareStart = Date()
        let firstFrame = frames.removeFirst()
        let rawReference = try pixelBufferConverter.bgra(from: firstFrame.pixelBuffer)
        let reference = try resizedIfNeeded(rawReference, to: workingTier)
        let referenceMean = FrameColorStatistics.meanColor(of: reference)
        var sharpnessGate = SharpnessGate()
        var validFrameCount = 1
        var nonReferenceIndex = 0

        let faceOrientation: CGImagePropertyOrientation =
            sessionManager.currentLens == .front ? .leftMirrored : .right
        let faceBoxes = faceDetector.detect(
            in: reference,
            orientation: faceOrientation
        ).map(\.boundingBox)

        // 权重按总帧数缩放，保证 8 位累加器不溢出。
        let compositionOptions = CompositionOptions(
            precision: mode == .standard ? .float16 : .uint8,
            weightScale: mode == .standard ? 1 : 1 / Float(max(1, totalFrameCount))
        )
        let segmentedSplit = max(1, (totalFrameCount - 1) / 2)
        var activeSession = try compositionService.beginComposition(
            reference: reference,
            options: compositionOptions
        )
        let prepareSeconds = Date().timeIntervalSince(prepareStart)

        // 逐帧取出并处理，帧缓冲在 append 后立即释放。
        var alignSeconds: Double = 0
        let mergeStart = Date()
        while !frames.isEmpty {
            let frame = frames.removeFirst()
            try checkProcessingTimeout()
            let converted = try pixelBufferConverter.bgra(from: frame.pixelBuffer)
            let buffer = try resizedIfNeeded(converted, to: workingTier)
            let sharpness = SharpnessMetric.laplacianVariance(pixelBuffer: buffer) ?? 0
            guard sharpnessGate.evaluate(sharpness: sharpness) else { continue }

            let alignment: AlignmentResult
            let alignStart = Date()
            do {
                alignment = try alignmentService.align(
                    reference: reference,
                    floating: buffer
                )
            } catch {
                alignSeconds += Date().timeIntervalSince(alignStart)
                continue
            }
            alignSeconds += Date().timeIntervalSince(alignStart)

            let mean = FrameColorStatistics.meanColor(of: buffer)
            let gains = exposureNormalizer.gains(
                referenceMean: referenceMean,
                frameMean: mean
            )

            // 逐块失配度权重：运动块降权，权重和为零处由合成回退参考帧。
            guard let mismatch = try? mismatchAnalyzer.weights(
                reference: reference,
                current: buffer,
                iso: plan.iso
            ) else {
                continue
            }

            // 人脸区额外降权（TR-3.5.10）：第一帧满权，其后 0.5。
            var weights = mismatch.weights
            if !faceBoxes.isEmpty {
                FaceRegionWeighting.apply(
                    faceBoxes: faceBoxes,
                    orientation: faceOrientation,
                    expansionRatio: AppConfiguration.Face.boxExpansionRatio,
                    factor: nonReferenceIndex == 0 ? 1 : 0.5,
                    weights: &weights,
                    gridWidth: mismatch.width,
                    gridHeight: mismatch.height
                )
            }

            // 追加后立即释放该帧缓冲，不再保留全部有效帧。
            try activeSession.append(CompositionFrame(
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
               nonReferenceIndex < totalFrameCount - 1 {
                let checkpoint = try activeSession.finish(output: .bgra8)
                activeSession = try compositionService.beginComposition(
                    reference: checkpoint,
                    options: compositionOptions
                )
            }
        }
        let mergeSeconds = Date().timeIntervalSince(mergeStart)
        let mergeSecondsExcludingAlign = max(0, mergeSeconds - alignSeconds)

        let composited = try activeSession.finish()
        try checkProcessingTimeout()

        let enhanceStart = Date()
        // 5.1 轻量降噪：强度随 ISO 与有效帧数变化（TR-3.5.18）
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
        let luma = FrameColorStatistics.lumaStats(of: reference)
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

        Logger.shared.info(
            "拍摄完成：合成 \(validFrameCount)/\(plan.frameCount) 帧，"
                + "merged=\(stats.merged) rejected=\(stats.rejected) skipped=\(stats.skipped)，"
                + "通道=\(channel.rawValue)，预设=\(enhancement.preset.rawValue)，"
                + "内存模式=\(mode.rawValue)",
            category: "capture"
        )

        return CaptureOutcome(
            photo: photo,
            mergedFrames: validFrameCount,
            plannedFrames: plan.frameCount,
            preset: enhancement.preset,
            effectiveGainEV: enhancement.effectiveGainEV,
            qualityDegradation: MemoryDegradationPolicy.qualityDegradation(for: mode),
            frameStatistics: FrameStatistics(
                merged: stats.merged,
                rejected: stats.rejected,
                skipped: stats.skipped
            ),
            channel: channel.rawValue,
            compositionMode: mode.rawValue,
            stageMilliseconds: stageMilliseconds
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

    // MARK: - 采集循环

    private func collectFrames(
        from source: FrameSource,
        plan: ExposurePlan,
        onProgress: @escaping @Sendable (CapturePipelineProgress) -> Void
    ) async -> [Frame] {
        let start = Date()
        let timeout = plan.duration + AppConfiguration.FramePlan.captureTimeoutPaddingSeconds
        var collected: [Frame] = []

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(timeout))
            await source.stop()
        }

        for await frame in source.frames {
            if Task.isCancelled { break }
            collected.append(frame)
            let elapsed = Date().timeIntervalSince(start)
            onProgress(CapturePipelineProgress(
                elapsedSeconds: elapsed,
                plannedSeconds: plan.duration,
                mergedFrames: collected.count,
                plannedFrames: plan.frameCount
            ))
        }

        timeoutTask.cancel()
        await source.stop()
        return collected
    }
}
