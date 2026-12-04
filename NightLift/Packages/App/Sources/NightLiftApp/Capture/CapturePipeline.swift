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
    /// 滤镜取向（TR-3.5.29）：auto 走场景分流，neutral 等价关闭。
    let filterSelection: FilterKind
    /// 热状态 / 低电量下的帧数缩放（4.7 / 5.2.4）。
    let frameCapScale: Double
    /// 热治理：严重过热时关闭降噪，省掉一层处理负载。
    let disableNoiseReduction: Bool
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
    /// 实测 phys_footprint 峰值与是否越线（P1-3）。
    let memoryPeakBytes: Int64
    let memoryBudgetExceeded: Bool
    /// 处理阶段是否超时（超时仍尽量出片，P1-1）。
    let timedOut: Bool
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
        let mode = Self.resolvedCompositionMode(for: request.tier)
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
        let plan = Self.scaledPlan(basePlan, scale: request.frameCapScale)

        // 2.5.2：推导 0 帧时直接中止，提示「未能获取有效画面」。
        guard plan.frameCount > 0 else {
            throw NightError.insufficientFrames(accepted: 0, planned: 0)
        }

        // 3. 帧源（TR-3.2.1 / D-1）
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

        // P1-3：在关键节点采样 phys_footprint，记录真实峰值。
        var memorySampler = CaptureMemorySampler(tier: workingTier)

        // 4. 采集 + 流式合成：边收边处理，只常驻参考帧与当前帧（P0-1）。
        try await source.start()
        memorySampler.sample("captureStart")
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

        // 取消/抛错时也必须释放帧源，避免 videoOutput delegate 与采集缓冲泄漏。
        var didStopSource = false
        defer {
            timeoutTask.cancel()
            if !didStopSource {
                Task { await source.stop() }
            }
        }

        let compositionOptions = CompositionOptions(
            // 累加器统一用 rgba16Float：rgba8Unorm 在线性暗光域把显示域 ≤0.10 的暗部
            // rgb 量化到 <0.5/255 而归零（权重 A 通道仍存得住），归一化后成片压成纯黑——
            // 阶段帧实测 p50=0、近黑 59%。12MP float16 累加器约 98MB，预算 300MB 内可承受。
            precision: .float16,
            weightScale: mode == .standard ? 1 : 1 / Float(max(1, plan.frameCount))
        )

        var iterator = source.frames.makeAsyncIterator()
        var reference: CVPixelBuffer?
        var referenceMean = SIMD3<Double>.zero
        var sharpnessGate = SharpnessGate()
        var activeSession: CompositionSession?
        var faceBoxes: [CGRect] = []
        var validFrameCount = 0
        var nonReferenceIndex = 0
        var processingDropped = 0
        var pipelineRejections: [FrameRejectionReason: Int] = [:]
        var prepareSeconds: Double = 0
        var convertSeconds: Double = 0
        var analyzeSeconds: Double = 0
        var mergeSeconds: Double = 0
        var alignSeconds: Double = 0
        var lastFrameAt: Date?
        var mergeLoopStart: Date?
        var timedOut = false

        /// P1-1：超时不再直接进错误态；记录标志，已有有效帧时降级出片。
        /// GPU `waitUntilCompleted` / 编码是同步阻塞，无法抢占，只能事后判定。
        func updateTimeoutFlag() {
            guard let lastFrameAt else { return }
            let elapsed = Date().timeIntervalSince(lastFrameAt)
            guard elapsed > processingStartLimit else { return }
            if !timedOut {
                timedOut = true
                Logger.shared.warning(
                    "处理超时：\(Int((elapsed * 1000).rounded()))ms / "
                        + "\(Int((processingStartLimit * 1000).rounded()))ms，"
                        + "已合成 \(validFrameCount) 帧，尝试降级出片",
                    category: "capture"
                )
            }
        }

        while let frame = await iterator.next() {
            // P2-3：处理循环支持取消，取消后不产出中间结果。
            try Task.checkCancellation()
            lastFrameAt = Date()

            if reference == nil {
                let convertStart = Date()
                let rawReference = try pixelBufferConverter.bgra(from: frame.pixelBuffer)
                let buffer = try resizedIfNeeded(rawReference, to: workingTier)
                reference = buffer
                convertSeconds += Date().timeIntervalSince(convertStart)

                let analyzeStart = Date()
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
                analyzeSeconds += Date().timeIntervalSince(analyzeStart)

                let prepareStart = Date()
                activeSession = try compositionService.beginComposition(
                    reference: buffer,
                    options: compositionOptions
                )
                prepareSeconds = Date().timeIntervalSince(prepareStart)
                mergeLoopStart = Date()
                memorySampler.sample("referenceReady")
                onProgress(CapturePipelineProgress(
                    elapsedSeconds: Date().timeIntervalSince(captureStart),
                    plannedSeconds: plan.duration,
                    mergedFrames: validFrameCount,
                    plannedFrames: plan.frameCount
                ))
                continue
            }

            guard let reference else { continue }

            let convertStart = Date()
            let converted = try pixelBufferConverter.bgra(from: frame.pixelBuffer)
            let buffer = try resizedIfNeeded(converted, to: workingTier)
            convertSeconds += Date().timeIntervalSince(convertStart)

            let preAlignAnalyzeStart = Date()
            let sharpness = SharpnessMetric.laplacianVariance(pixelBuffer: buffer) ?? 0
            guard sharpnessGate.evaluate(sharpness: sharpness) else {
                analyzeSeconds += Date().timeIntervalSince(preAlignAnalyzeStart)
                pipelineRejections[.sharpness, default: 0] += 1
                processingDropped += 1
                continue
            }
            analyzeSeconds += Date().timeIntervalSince(preAlignAnalyzeStart)

            let alignment: AlignmentResult
            let alignStart = Date()
            do {
                alignment = try alignmentService.align(
                    reference: reference,
                    floating: buffer
                )
            } catch {
                alignSeconds += Date().timeIntervalSince(alignStart)
                pipelineRejections[.alignment, default: 0] += 1
                processingDropped += 1
                continue
            }
            alignSeconds += Date().timeIntervalSince(alignStart)

            let postAlignAnalyzeStart = Date()
            let mean = FrameColorStatistics.meanColor(of: buffer)
            let gains = exposureNormalizer.gains(
                referenceMean: referenceMean,
                frameMean: mean
            )

            guard let mismatch = try? mismatchAnalyzer.weights(
                reference: reference,
                current: buffer,
                iso: Double(frame.iso)
            ) else {
                analyzeSeconds += Date().timeIntervalSince(postAlignAnalyzeStart)
                pipelineRejections[.mismatch, default: 0] += 1
                processingDropped += 1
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

            // 逐块权重全零时该帧对结果无贡献，按失配拒帧记账。
            if weights.allSatisfy({ $0 <= 0 }) {
                analyzeSeconds += Date().timeIntervalSince(postAlignAnalyzeStart)
                pipelineRejections[.zeroWeight, default: 0] += 1
                processingDropped += 1
                continue
            }
            analyzeSeconds += Date().timeIntervalSince(postAlignAnalyzeStart)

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
            // 热路径上每帧查 task_vm_info 开销可观，降频到每 4 帧采样。
            if validFrameCount % 4 == 0 {
                memorySampler.sample("frame")
            }

            updateTimeoutFlag()
            if timedOut {
                break
            }
            onProgress(CapturePipelineProgress(
                elapsedSeconds: Date().timeIntervalSince(captureStart),
                plannedSeconds: plan.duration,
                mergedFrames: validFrameCount,
                plannedFrames: plan.frameCount
            ))
        }

        didStopSource = true
        await source.stop()
        timeoutTask.cancel()
        try Task.checkCancellation()

        Self.logProcessingDrops(
            dropped: processingDropped,
            rejections: pipelineRejections,
            valid: validFrameCount,
            planned: plan.frameCount
        )

        let mergeLoopSeconds = mergeLoopStart.map { Date().timeIntervalSince($0) } ?? 0
        let stats = source.stats

        guard let reference, let session = activeSession else {
            throw NightError.insufficientFrames(accepted: 0, planned: plan.frameCount)
        }
        guard validFrameCount > 0 else {
            throw NightError.insufficientFrames(accepted: 0, planned: plan.frameCount)
        }

        onProcessing()

        // 诊断：参考帧（采集原始 BGRA，显示域），用于和合成结果对照是否在合成步去色。
        StageDumper.dump(buffer: reference, name: "00_reference", context: outputService.sharedContext)

        let finishStart = Date()
        let composited = try session.finish()
        StageDumper.dump(buffer: composited, name: "00a_composited", context: outputService.sharedContext, isLinear: true)
        let finishSeconds = Date().timeIntervalSince(finishStart)
        memorySampler.sample("compositionFinished")
        mergeSeconds = max(
            0,
            mergeLoopSeconds - alignSeconds - convertSeconds - analyzeSeconds
        ) + finishSeconds
        let mergeSecondsExcludingAlign = mergeSeconds
        updateTimeoutFlag()

        let enhanceStart = Date()
        // 5.1 轻量降噪：强度随 ISO 与有效帧数变化（TR-3.5.18 / TR-3.5.19）
        // 热治理：严重过热时关闭降噪，省掉一层处理负载。
        let noiseStrength = request.disableNoiseReduction
            ? 0
            : NoiseStrengthCalculator.strength(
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
        StageDumper.dump(buffer: reduced, name: "00b_reduced", context: outputService.sharedContext, isLinear: true)
        updateTimeoutFlag()

        // 5. 增强参数（3.5.5）
        let luma = FrameColorStatistics.lumaStats(of: reference)
        let meanColor = FrameColorStatistics.meanColor(of: reduced)
        // 暗光整改 P0-1/P0-2：合成帧的线性域分位统计。均值/高光比来自参考帧（显示域），
        // 只够决定预设；「这张照片黑到哪儿、中调到哪儿」必须看合成后的线性帧，
        // 否则 1 s / 2 s / 3 s 的差异会被当成亮度增益一路带进出片。
        let toneStatistics = FrameColorStatistics.toneStatistics(of: reduced)
        let enhancement = enhancementService.makePlan(EnhancementRequest(
            meanLuma: luma.meanLuma,
            highlightRatio: luma.highlightRatio,
            userEV: request.userEV,
            iso: plan.iso,
            effectiveFrameCount: validFrameCount,
            meanColor: meanColor,
            forcedPreset: request.forcedTonePreset,
            toneStatistics: toneStatistics
        ))

        // TR-3.5.29 ~ TR-3.5.32：场景分流 + 强度衰减，产出滤镜方案。
        // 输入全部来自已经算过的量：lumaStats 复用、meanColor 复用、faceBoxes 复用，
        // 只有肤色占比是新增的一次 64 px 采样渲染（约 1 ms 量级）。
        let sceneSignals = SceneSignals(
            meanLuma: luma.meanLuma,
            highlightRatio: luma.highlightRatio,
            meanColor: meanColor,
            faceCount: faceBoxes.count,
            skinCoverage: FrameColorStatistics.skinCoverage(of: reference)
        )
        let filter = FilterPlanBuilder.make(
            kind: request.filterSelection,
            signals: sceneSignals,
            iso: plan.iso,
            effectiveFrameCount: validFrameCount
        )

        // 诊断：把本次场景信号 / 滤镜方案 / 增强参数落盘，对照中间帧判断去色从哪一步开始。
        StageDumper.dumpInfo([
            "selection": request.filterSelection.rawValue,
            "iso": plan.iso,
            "plannedFrames": plan.frameCount,
            "validFrames": validFrameCount,
            "channel": channel.rawValue,
            "mode": mode.rawValue,
            "noiseStrength": noiseStrength,
            // 帧去向拆解：source* 是视频/照片源在采集回调层的接纳（曝光容差/元数据/捕获错误），
            // pipeline 是进入处理循环后被锐度/配准/失配/零权重拒掉的帧，skipped 是背压丢弃。
            // 三者相加才能解释 plannedFrames → validFrames 少掉的帧落在哪道闸。
            "frames": [
                "sourceMerged": stats.merged,
                "sourceRejected": stats.rejected,
                "sourceSkipped": stats.skipped,
                "sourceRejections": Dictionary(uniqueKeysWithValues: stats.rejectionReasons.map { ($0.key.rawValue, $0.value) }),
                "processingDropped": processingDropped,
                "pipelineRejections": Dictionary(uniqueKeysWithValues: pipelineRejections.map { ($0.key.rawValue, $0.value) })
            ],
            "signals": [
                "meanLuma": sceneSignals.meanLuma,
                "highlightRatio": sceneSignals.highlightRatio,
                "faceCount": sceneSignals.faceCount,
                "skinCoverage": sceneSignals.skinCoverage,
                "meanColor": [sceneSignals.meanColor.x, sceneSignals.meanColor.y, sceneSignals.meanColor.z]
            ],
            "filter": [
                "kind": filter.kind.rawValue,
                "isPortrait": filter.flags.isPortrait,
                "prefersLandscapeStyle": filter.flags.prefersLandscapeStyle,
                "skinCoverageReliable": filter.flags.skinCoverageReliable,
                "needsPortraitStage": filter.needsPortraitStage,
                "needsLandscapeStage": filter.needsLandscapeStage,
                "portrait": [
                    "skinMaskEnabled": filter.portrait.skinMaskEnabled,
                    "faceLiftEV": filter.portrait.faceLiftEV,
                    "vibranceBoost": filter.portrait.vibranceBoost,
                    "smoothingRadiusRatio": filter.portrait.smoothingRadiusRatio,
                    "isIdentity": filter.portrait.isIdentity
                ],
                "landscape": [
                    "clarityAmount": filter.landscape.clarityAmount,
                    "hueSaturationAmount": filter.landscape.hueSaturationAmount,
                    "vignetteIntensity": filter.landscape.vignetteIntensity,
                    "isIdentity": filter.landscape.isIdentity
                ]
            ],
            "enhancement": [
                "preset": enhancement.preset.rawValue,
                "exposureGain": enhancement.exposureGain,
                "effectiveGainEV": enhancement.effectiveGainEV,
                "vibrance": enhancement.vibrance,
                "sharpenAmount": enhancement.sharpenAmount,
                "noiseReductionStrength": enhancement.noiseReductionStrength,
                "wbGains": [enhancement.whiteBalanceGains.x, enhancement.whiteBalanceGains.y, enhancement.whiteBalanceGains.z]
            ]
        ])

        let enhanceSeconds = Date().timeIntervalSince(enhanceStart)
        memorySampler.sample("enhanced")

        // 6. 12MP 回退时上采样到目标档位，再输出（TR-4.5.2 第 2 步）。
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
        updateTimeoutFlag()

        // 7. 输出（3.6）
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
            enhancement: enhancement,
            filter: filter,
            orientation: Self.faceOrientation(
                lens: sessionManager.currentLens,
                exifOrientation: request.exifOrientation
            )
        )
        let encodeSeconds = Date().timeIntervalSince(encodeStart)
        memorySampler.sample("encoded")
        updateTimeoutFlag()

        let stageMilliseconds = Self.stageMilliseconds(
            prepare: prepareSeconds,
            convert: convertSeconds,
            analyze: analyzeSeconds,
            align: alignSeconds,
            merge: mergeSecondsExcludingAlign,
            enhance: enhanceSeconds,
            encode: encodeSeconds
        )
        let degradation = Self.qualityDegradation(
            validFrameCount: validFrameCount,
            timedOut: timedOut,
            mode: mode
        )

        let rejectionReasons = Self.mergedRejections(
            stats: stats.rejectionReasons,
            pipeline: pipelineRejections
        )
        return Self.makeOutcome(
            photo: photo,
            validFrameCount: validFrameCount,
            plan: plan,
            enhancement: enhancement,
            degradation: degradation,
            stats: stats,
            rejectionReasons: rejectionReasons,
            channel: channel,
            mode: mode,
            stageMilliseconds: stageMilliseconds,
            processingDropped: processingDropped,
            memorySampler: memorySampler,
            timedOut: timedOut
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

private extension CapturePipeline {
    static func scaledPlan(_ basePlan: ExposurePlan, scale: Double) -> ExposurePlan {
        // P2-2：缩放系数先钳制，且结果不得超过原计划帧数。
        let clamped = scale.isFinite ? min(max(scale, 0), 1) : 1
        let scaledCount = Int((Double(basePlan.frameCount) * clamped).rounded())
        // TR-3.3.9 / PRD 817：不足 3 帧不强行凑帧，交给 2.5.2 兜底。
        let frameCount = max(0, min(basePlan.frameCount, scaledCount))
        return ExposurePlan(
            duration: basePlan.duration,
            frameDuration: basePlan.frameDuration,
            iso: basePlan.iso,
            frameCount: frameCount,
            targetOffsetEV: basePlan.targetOffsetEV,
            targetExposure: basePlan.targetExposure
        )
    }

    static func makeOutcome(
        photo: OutputPhoto,
        validFrameCount: Int,
        plan: ExposurePlan,
        enhancement: EnhancementPlan,
        degradation: QualityDegradation?,
        stats: FrameStreamStats,
        rejectionReasons: [String: Int],
        channel: CaptureChannel,
        mode: CompositionMode,
        stageMilliseconds: [String: Int],
        processingDropped: Int,
        memorySampler: CaptureMemorySampler,
        timedOut: Bool
    ) -> CaptureOutcome {
        let rejectionSummary = rejectionReasons
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ",")
        Logger.shared.info(
            "拍摄完成：合成 \(validFrameCount)/\(plan.frameCount) 帧，"
                + "merged=\(stats.merged) rejected=\(stats.rejected) skipped=\(stats.skipped)，"
                + "拒绝原因[\(rejectionSummary)]，处理丢弃=\(processingDropped)，通道=\(channel.rawValue)，"
                + "预设=\(enhancement.preset.rawValue)，内存模式=\(mode.rawValue)，"
                + "内存峰值=\(memorySampler.peakBytes / 1_048_576)MB/"
                + "\(memorySampler.budgetBytes / 1_048_576)MB，超时=\(timedOut)",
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
                skipped: stats.skipped,
                rejectionReasons: rejectionReasons
            ),
            channel: channel.rawValue,
            compositionMode: mode.rawValue,
            stageMilliseconds: stageMilliseconds,
            processingDropped: processingDropped,
            memoryPeakBytes: memorySampler.peakBytes,
            memoryBudgetExceeded: memorySampler.exceeded,
            timedOut: timedOut
        )
    }

    static func stageMilliseconds(
        prepare: Double,
        convert: Double,
        analyze: Double,
        align: Double,
        merge: Double,
        enhance: Double,
        encode: Double
    ) -> [String: Int] {
        func milliseconds(_ seconds: Double) -> Int {
            Int((seconds * 1000).rounded())
        }
        return [
            PerformanceStage.prepare.rawValue: milliseconds(prepare),
            PerformanceStage.convert.rawValue: milliseconds(convert),
            PerformanceStage.analyze.rawValue: milliseconds(analyze),
            PerformanceStage.align.rawValue: milliseconds(align),
            PerformanceStage.merge.rawValue: milliseconds(merge),
            PerformanceStage.enhance.rawValue: milliseconds(enhance),
            PerformanceStage.encode.rawValue: milliseconds(encode)
        ]
    }

    /// 2.5.2：1–2 帧优先提示环境过暗；≥3 帧时超时降级出片。
    static func qualityDegradation(
        validFrameCount: Int,
        timedOut: Bool,
        mode: CompositionMode
    ) -> QualityDegradation? {
        if validFrameCount < AppConfiguration.Diagnostics.fallbackFrameThreshold {
            return .insufficientFrames
        }
        if timedOut {
            return .processingTimeout
        }
        return MemoryDegradationPolicy.qualityDegradation(for: mode)
    }

    /// 上次实测越线提示优先于可用内存估算。
    static func resolvedCompositionMode(
        for tier: AppConfiguration.ResolutionTier
    ) -> CompositionMode {
        if let hint = ProcessMemory.consumeDegradationHint() {
            Logger.shared.warning(
                "上次拍摄实测内存越线，本次直接使用 \(hint.rawValue)",
                category: "capture"
            )
            return hint
        }
        return MemoryDegradationPolicy.mode(
            tier: tier,
            availableBytes: ProcessMemory.availableBytes()
        )
    }

    /// 逐帧丢弃不落盘，结束时汇总一条，避免日志 IO 成为常态热源。
    static func logProcessingDrops(
        dropped: Int,
        rejections: [FrameRejectionReason: Int],
        valid: Int,
        planned: Int
    ) {
        guard dropped > 0 else { return }
        let summary = rejections
            .sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue)=\($0.value)" }
            .joined(separator: ",")
        Logger.shared.warning(
            "处理阶段丢弃 \(dropped) 帧，原因[\(summary)]，最终有效 \(valid)/\(planned)",
            category: "capture"
        )
    }

    static func mergedRejections(
        stats: [FrameRejectionReason: Int],
        pipeline: [FrameRejectionReason: Int]
    ) -> [String: Int] {
        var merged = stats
        for (reason, count) in pipeline {
            merged[reason, default: 0] += count
        }
        return merged.reduce(into: [String: Int]()) { result, item in
            result[item.key.rawValue] = item.value
        }
    }
}

/// 在合成关键节点采样 phys_footprint（P1-3）。
private struct CaptureMemorySampler {
    let tier: AppConfiguration.ResolutionTier
    let budgetBytes: Int64
    private(set) var peakBytes: Int64 = 0
    private(set) var exceeded = false

    init(tier: AppConfiguration.ResolutionTier) {
        self.tier = tier
        budgetBytes = Int64(
            AppConfiguration.Memory.peakBudgetMegabytes(for: tier)
        ) * 1024 * 1024
    }

    mutating func sample(_ node: String) {
        let footprint = ProcessMemory.physFootprintBytes()
        guard footprint > 0 else { return }
        peakBytes = max(peakBytes, footprint)
        guard footprint > budgetBytes, !exceeded else { return }
        exceeded = true
        ProcessMemory.recordExcess(for: tier)
        Logger.shared.warning(
            "phys_footprint 超预算（\(node)）："
                + "\(footprint / 1_048_576)MB / \(budgetBytes / 1_048_576)MB，"
                + "已标记下一次拍摄降级",
            category: "capture"
        )
    }
}
