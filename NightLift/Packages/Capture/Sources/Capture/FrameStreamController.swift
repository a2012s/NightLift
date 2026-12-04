import AVFoundation
import Core
import Foundation
import ImageIO

/// 帧接纳统计（Step 7）：成功交付 / 曝光拒绝 / 消费端忙跳过。
public struct FrameStreamStats: Sendable, Equatable {
    /// 成功交付给消费端的帧数。
    public var merged: Int = 0
    /// 曝光校验未通过或缺少必要数据的帧数（TR-3.3.12 / TR-3.3.13）。
    public var rejected: Int = 0
    /// 消费端仍在处理上一帧时被丢弃的帧数（TR-3.2.13）。
    public var skipped: Int = 0
    /// 拒绝原因分布（NFR-5.3.2）。
    public var rejectionReasons: [FrameRejectionReason: Int] = [:]

    public init() {}

    public mutating func recordRejection(_ reason: FrameRejectionReason) {
        rejected += 1
        rejectionReasons[reason, default: 0] += 1
    }
}

/// 帧接纳策略（TR-3.3.12 / TR-3.3.13）。
public struct FrameAcceptancePolicy: Sendable, Equatable {

    public enum Decision: Sendable, Equatable {
        case accept
        /// 无曝光元数据且早于稳定截止时间。
        case rejectMissingMetadata
        /// 快门或 ISO 超出容差。
        case rejectExposure
    }

    public let plannedExposureDuration: Double
    public let plannedISO: Double
    public let shutterTolerance: Double
    public let isoTolerance: Double
    /// 稳定截止时间（秒，相对采集开始）。
    public let settleDeadline: Double

    public init(
        plan: ExposurePlan,
        settleDeadline: Double = AppConfiguration.Exposure.exposureSettleDeadlineSeconds
    ) {
        plannedExposureDuration = plan.frameDuration
        plannedISO = plan.iso
        shutterTolerance = AppConfiguration.Exposure.frameShutterTolerance
        isoTolerance = AppConfiguration.Exposure.frameISOTolerance
        self.settleDeadline = settleDeadline
    }

    public func evaluate(
        exposureDuration: Double?,
        iso: Double?,
        elapsedSinceStart: Double
    ) -> Decision {
        guard let exposureDuration,
              let iso,
              plannedExposureDuration > 0,
              plannedISO > 0 else {
            return elapsedSinceStart >= settleDeadline ? .accept : .rejectMissingMetadata
        }

        let shutterOK = abs(exposureDuration - plannedExposureDuration)
            <= plannedExposureDuration * shutterTolerance
        let isoOK = abs(iso - plannedISO) <= plannedISO * isoTolerance
        return shutterOK && isoOK ? .accept : .rejectExposure
    }
}

/// 视频流帧源（TR-3.2.12 / TR-3.2.13）。
///
/// 使用 `.bufferingNewest(1)` 背压：缓存 1 帧吸收单帧处理抖动，消费端仍忙时
/// 新帧 `yield` 返回 `.dropped` 并计入 `skipped`，不阻塞采集回调。
/// 回调内只做元数据读取与投递，不做任何图像处理。
public final class FrameStreamController: NSObject, FrameSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {

    private let output: AVCaptureVideoDataOutput
    private let device: AVCaptureDevice
    private let policy: FrameAcceptancePolicy
    private let maxFrames: Int
    private let plannedDuration: Double
    private let captureQueue = DispatchQueue(label: "com.nightlift.capture.frames")
    private let lock = NSLock()

    private let stream: AsyncStream<Frame>
    private var continuation: AsyncStream<Frame>.Continuation?

    private var running = false
    private var firstTimestamp: Double?
    private var acceptedCount = 0
    private var sequenceIndex = 0
    private var _stats = FrameStreamStats()

    public var frames: AsyncStream<Frame> { stream }

    public var stats: FrameStreamStats {
        lock.lock()
        defer { lock.unlock() }
        return _stats
    }

    public init(output: AVCaptureVideoDataOutput, device: AVCaptureDevice, plan: ExposurePlan) {
        self.output = output
        self.device = device
        self.policy = FrameAcceptancePolicy(plan: plan)
        self.maxFrames = plan.frameCount
        self.plannedDuration = plan.duration

        let pair = AsyncStream<Frame>.makeStream(
            of: Frame.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        self.stream = pair.stream
        self.continuation = pair.continuation
        super.init()
    }

    public func start() async throws {
        try configureDevice()

        guard beginRunningIfNeeded() else { return }
        output.setSampleBufferDelegate(self, queue: captureQueue)
    }

    private func beginRunningIfNeeded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return false }
        running = true
        firstTimestamp = nil
        acceptedCount = 0
        sequenceIndex = 0
        _stats = FrameStreamStats()
        return true
    }

    public func stop() async {
        stopInternal()
    }

    // MARK: - 采集回调

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let timestamp = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        let metadata = Self.exposureMetadata(from: sampleBuffer)
        // 视频流通常不携带曝光附件；回退到设备当前锁定值，避免被误判为缺元数据。
        let deviceDuration = CMTimeGetSeconds(device.exposureDuration)
        deliver(
            pixelBuffer: CMSampleBufferGetImageBuffer(sampleBuffer),
            timestamp: timestamp,
            exposureDuration: metadata.exposureDuration
                ?? (deviceDuration.isFinite && deviceDuration > 0 ? deviceDuration : nil),
            iso: metadata.iso ?? (device.iso > 0 ? Double(device.iso) : nil)
        )
    }

    // MARK: - 内部

    private func configureDevice() throws {
        do {
            try device.lockForConfiguration()
        } catch {
            throw NightError.sessionStartFailed(reason: "frameDeviceLock")
        }
        defer { device.unlockForConfiguration() }

        let format = device.activeFormat
        let ranges = format.videoSupportedFrameRateRanges
        let minFrameDuration = ranges.map(\.minFrameDuration).min()
            ?? CMTime(value: 1, timescale: 30)
        let maxFrameDuration = ranges.map(\.maxFrameDuration).max()
            ?? CMTime(value: 1, timescale: 30)

        // TR-3.2.1a：帧间隔与快门绑定。
        let desired = CMTime(
            seconds: policy.plannedExposureDuration,
            preferredTimescale: 1_000_000
        )
        let frameDuration = CMTimeMaximum(CMTimeMinimum(desired, maxFrameDuration), minFrameDuration)
        device.activeVideoMinFrameDuration = frameDuration
        device.activeVideoMaxFrameDuration = frameDuration

        guard device.isExposureModeSupported(.custom) else {
            throw NightError.planParameterOutOfRange(detail: "customExposureUnsupported")
        }

        let exposure = CMTimeMaximum(
            CMTimeMinimum(
                CMTime(seconds: policy.plannedExposureDuration, preferredTimescale: 1_000_000),
                format.maxExposureDuration
            ),
            format.minExposureDuration
        )
        let iso = Float(min(max(policy.plannedISO, Double(format.minISO)), Double(format.maxISO)))
        device.setExposureModeCustom(duration: exposure, iso: iso, completionHandler: { _ in })
        lockWhiteBalance(of: device)
    }

    /// 暗光整改 P0-3：AWB 必须跟着 AE 一起锁。
    ///
    /// 夜景多帧合成期间每帧都让白平衡重新收敛一次，等于给同一场景喂进不同色温的帧：
    /// 合成后暗部会泛红绿斑，且 Render 层只有 `whiteBalanceRetentionStrength=0.25`
    /// 的保守白平衡，救不回来。这里冻结当前增益（`.locked`）而不是自己算 `.custom`，
    /// 因为首帧前拿不到可靠的灰世界统计，乱算反而整幅偏色。
    private func lockWhiteBalance(of device: AVCaptureDevice) {
        guard device.isWhiteBalanceModeSupported(.locked) else { return }
        device.whiteBalanceMode = .locked
    }

    private func deliver(
        pixelBuffer: CVPixelBuffer?,
        timestamp: Double,
        exposureDuration: Double?,
        iso: Double?
    ) {
        lock.lock()
        guard running, let continuation else {
            lock.unlock()
            return
        }
        if firstTimestamp == nil {
            firstTimestamp = timestamp
        }
        let elapsed = timestamp - (firstTimestamp ?? timestamp)
        // 时间截止：到计划时长即停止，不再等待凑满帧数（否则曝光拒帧多时
        // 采集会被拖到超时兜底，实际时长超出用户设定）。
        let timedOut = elapsed >= plannedDuration
        lock.unlock()
        if timedOut {
            stopInternal()
            return
        }
        lock.lock()
        let decision = policy.evaluate(
            exposureDuration: exposureDuration,
            iso: iso,
            elapsedSinceStart: elapsed
        )

        switch decision {
        case .rejectMissingMetadata:
            _stats.recordRejection(.metadata)
            lock.unlock()
            logAcceptance("rejected", decision: "\(decision)")
            return
        case .rejectExposure:
            _stats.recordRejection(.exposure)
            lock.unlock()
            logAcceptance("rejected", decision: "\(decision)")
            return
        case .accept:
            guard let pixelBuffer else {
                _stats.recordRejection(.captureError)
                lock.unlock()
                return
            }
            let frame = Frame(
                pixelBuffer: pixelBuffer,
                timestamp: timestamp,
                exposureDuration: exposureDuration ?? policy.plannedExposureDuration,
                iso: Float(iso ?? policy.plannedISO),
                sequenceIndex: sequenceIndex
            )
            sequenceIndex += 1
            let result = continuation.yield(frame)
            switch result {
            case .enqueued:
                _stats.merged += 1
                acceptedCount += 1
            case .dropped:
                _stats.skipped += 1
            case .terminated:
                break
            @unknown default:
                break
            }
            let reachedLimit = acceptedCount >= maxFrames
            lock.unlock()

            logAcceptance("accepted", decision: "\(result)")
            if reachedLimit {
                stopInternal()
            }
        }
    }

    private func stopInternal() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        running = false
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()

        output.setSampleBufferDelegate(nil, queue: nil)
        continuation?.finish()
    }

    private func logAcceptance(_ outcome: String, decision: String) {
        guard DebugFlags.logFrameAcceptance else { return }
        Logger.shared.debug("视频帧 \(outcome)（\(decision)）", category: "capture.frames")
    }

    private static func exposureMetadata(
        from sampleBuffer: CMSampleBuffer
    ) -> (exposureDuration: Double?, iso: Double?) {
        guard let attachments = CMCopyDictionaryOfAttachments(
            allocator: nil,
            target: sampleBuffer,
            attachmentMode: kCMAttachmentMode_ShouldPropagate
        ) as? [String: Any],
        let exif = attachments[kCGImagePropertyExifDictionary as String] as? [String: Any] else {
            return (nil, nil)
        }

        let duration = exif[kCGImagePropertyExifExposureTime as String] as? Double
        let isoValues = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int]
        return (duration, isoValues?.first.map(Double.init))
    }
}

/// photo output 串行帧源（TR-3.2.1：24MP 档）。
///
/// 上一帧回调完成后才发起下一帧，禁止并发 `capturePhoto`。
/// 帧间隔按计划时长 / 帧数推导，实测目标 ≤700 ms/帧。
public final class PhotoFrameSource: NSObject, FrameSource, AVCapturePhotoCaptureDelegate, @unchecked Sendable {

    private let output: AVCapturePhotoOutput
    private let device: AVCaptureDevice
    private let policy: FrameAcceptancePolicy
    private let maxFrames: Int
    private let plannedDuration: Double
    private let dimensions: CMVideoDimensions?
    private let interval: Double
    private let captureQueue = DispatchQueue(label: "com.nightlift.capture.photo")
    private let lock = NSLock()

    private let stream: AsyncStream<Frame>
    private var continuation: AsyncStream<Frame>.Continuation?

    private var running = false
    private var firstTimestamp: Double?
    private var acceptedCount = 0
    private var sequenceIndex = 0
    private var _stats = FrameStreamStats()

    public var frames: AsyncStream<Frame> { stream }

    public var stats: FrameStreamStats {
        lock.lock()
        defer { lock.unlock() }
        return _stats
    }

    public init(
        output: AVCapturePhotoOutput,
        device: AVCaptureDevice,
        plan: ExposurePlan,
        dimensions: CMVideoDimensions?
    ) {
        self.output = output
        self.device = device
        self.policy = FrameAcceptancePolicy(plan: plan)
        self.maxFrames = plan.frameCount
        self.plannedDuration = plan.duration
        self.dimensions = dimensions
        self.interval = plan.duration / Double(max(plan.frameCount, 1))

        let pair = AsyncStream<Frame>.makeStream(
            of: Frame.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        self.stream = pair.stream
        self.continuation = pair.continuation
        super.init()
    }

    public func start() async throws {
        try configureDevice()

        guard beginRunningIfNeeded() else { return }

        captureQueue.async { [weak self] in
            self?.captureNextIfNeeded()
        }
    }

    private func beginRunningIfNeeded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return false }
        running = true
        firstTimestamp = nil
        acceptedCount = 0
        sequenceIndex = 0
        _stats = FrameStreamStats()
        return true
    }

    public func stop() async {
        stopInternal()
    }

    /// 连拍单帧质量档：多帧合成靠叠加而非单帧取胜，`.quality` 会让每帧都走满
    /// ISP 降噪/锐化链路，是持续连拍的主要发热源；热压力下进一步降到 `.speed`。
    private static func qualityPrioritization() -> AVCapturePhotoOutput.QualityPrioritization {
        let info = ProcessInfo.processInfo
        switch info.thermalState {
        case .nominal:
            if info.isLowPowerModeEnabled { return .speed }
            // 边充边连拍：充电本身是热源，直接降到速度优先，避免把相机推入压力态。
            return ExternalPowerState.shared.isHighThermalLoadCondition ? .speed : .balanced
        default:
            return .speed
        }
    }

    /// 在活动格式支持的尺寸里挑一个不超过预算像素的最大值，避免设置非法尺寸。
    private func effectiveDimensions(_ requested: CMVideoDimensions) -> CMVideoDimensions {
        let info = ProcessInfo.processInfo
        let needsReduction = info.thermalState != .nominal
            || info.isLowPowerModeEnabled
            || ExternalPowerState.shared.isHighThermalLoadCondition
        let budget = needsReduction
            ? AppConfiguration.Thermal.reducedFramePixelBudget
            : Int(requested.width) * Int(requested.height)
        let supported = device.activeFormat.supportedMaxPhotoDimensions
        let best = supported
            .filter { Int($0.width) * Int($0.height) <= budget }
            .max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        return best ?? requested
    }

    // MARK: - 串行取帧

    private func captureNextIfNeeded() {
        lock.lock()
        guard running, acceptedCount < maxFrames else {
            lock.unlock()
            stopInternal()
            return
        }

        let settings = AVCapturePhotoSettings()
        settings.photoQualityPrioritization = Self.qualityPrioritization()
        if let dimensions {
            // 逐帧按温度收窄单帧尺寸：24MP 满质量连拍会让 ISP 与内存带宽持续满载，
            // 这是「持续取景 + 连拍 + 充电」叠加后把相机模块拖到不可用的直接推手。
            settings.maxPhotoDimensions = effectiveDimensions(dimensions)
        }
        lock.unlock()

        output.capturePhoto(with: settings, delegate: self)
    }

    public func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        lock.unlock()

        if let error {
            recordRejected(.captureError, reason: "error=\(error.localizedDescription)")
            scheduleNext()
            return
        }

        let timestamp = CMTimeGetSeconds(photo.timestamp)
        let metadata = Self.exposureMetadata(from: photo.metadata)
        let deviceDuration = CMTimeGetSeconds(device.exposureDuration)
        deliver(
            pixelBuffer: photo.pixelBuffer,
            timestamp: timestamp,
            exposureDuration: metadata.exposureDuration
                ?? (deviceDuration.isFinite && deviceDuration > 0 ? deviceDuration : nil),
            iso: metadata.iso ?? (device.iso > 0 ? Double(device.iso) : nil)
        )
        scheduleNext()
    }

    private func scheduleNext() {
        captureQueue.asyncAfter(deadline: .now() + interval) { [weak self] in
            self?.captureNextIfNeeded()
        }
    }

    private func deliver(
        pixelBuffer: CVPixelBuffer?,
        timestamp: Double,
        exposureDuration: Double?,
        iso: Double?
    ) {
        lock.lock()
        guard running, let continuation else {
            lock.unlock()
            return
        }
        if firstTimestamp == nil {
            firstTimestamp = timestamp
        }
        let elapsed = timestamp - (firstTimestamp ?? timestamp)
        // 时间截止：到计划时长即停止，不再等待凑满帧数。
        let timedOut = elapsed >= plannedDuration
        lock.unlock()
        if timedOut {
            stopInternal()
            return
        }
        lock.lock()

        guard let pixelBuffer else {
            _stats.recordRejection(.captureError)
            lock.unlock()
            logAcceptance("rejected", reason: "noPixelBuffer")
            return
        }

        switch policy.evaluate(
            exposureDuration: exposureDuration,
            iso: iso,
            elapsedSinceStart: elapsed
        ) {
        case .rejectMissingMetadata:
            _stats.recordRejection(.metadata)
            lock.unlock()
            logAcceptance("rejected", reason: "metadata")
        case .rejectExposure:
            _stats.recordRejection(.exposure)
            lock.unlock()
            logAcceptance("rejected", reason: "exposure")
        case .accept:
            let frame = Frame(
                pixelBuffer: pixelBuffer,
                timestamp: timestamp,
                exposureDuration: exposureDuration ?? policy.plannedExposureDuration,
                iso: Float(iso ?? policy.plannedISO),
                sequenceIndex: sequenceIndex
            )
            sequenceIndex += 1
            let result = continuation.yield(frame)
            switch result {
            case .enqueued:
                _stats.merged += 1
                acceptedCount += 1
            case .dropped:
                _stats.skipped += 1
            case .terminated:
                break
            @unknown default:
                break
            }
            let reachedLimit = acceptedCount >= maxFrames
            lock.unlock()

            logAcceptance("accepted", reason: "\(result)")
            if reachedLimit {
                stopInternal()
            }
        }
    }

    private func recordRejected(_ rejection: FrameRejectionReason, reason: String) {
        lock.lock()
        _stats.recordRejection(rejection)
        lock.unlock()
        logAcceptance("rejected", reason: reason)
    }

    private func stopInternal() {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        running = false
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.finish()
    }

    private func configureDevice() throws {
        do {
            try device.lockForConfiguration()
        } catch {
            throw NightError.sessionStartFailed(reason: "photoDeviceLock")
        }
        defer { device.unlockForConfiguration() }

        guard device.isExposureModeSupported(.custom) else {
            throw NightError.planParameterOutOfRange(detail: "customExposureUnsupported")
        }
        let format = device.activeFormat
        let exposure = CMTimeMaximum(
            CMTimeMinimum(
                CMTime(seconds: policy.plannedExposureDuration, preferredTimescale: 1_000_000),
                format.maxExposureDuration
            ),
            format.minExposureDuration
        )
        let iso = Float(min(max(policy.plannedISO, Double(format.minISO)), Double(format.maxISO)))
        device.setExposureModeCustom(duration: exposure, iso: iso, completionHandler: { _ in })
        lockWhiteBalance(of: device)
    }

    /// 暗光整改 P0-3：与 `FrameStreamController` 同一口径——照片连拍期间冻结 AWB，
    /// 否则每张照片各收敛一次白平衡，多帧合成后暗部泛红绿斑。
    private func lockWhiteBalance(of device: AVCaptureDevice) {
        guard device.isWhiteBalanceModeSupported(.locked) else { return }
        device.whiteBalanceMode = .locked
    }

    private func logAcceptance(_ outcome: String, reason: String) {
        guard DebugFlags.logFrameAcceptance else { return }
        Logger.shared.debug("photo 帧 \(outcome)（\(reason)）", category: "capture.frames")
    }

    private static func exposureMetadata(
        from metadata: [String: Any]
    ) -> (exposureDuration: Double?, iso: Double?) {
        guard let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] else {
            return (nil, nil)
        }
        let duration = exif[kCGImagePropertyExifExposureTime as String] as? Double
        let isoValues = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int]
        return (duration, isoValues?.first.map(Double.init))
    }
}
