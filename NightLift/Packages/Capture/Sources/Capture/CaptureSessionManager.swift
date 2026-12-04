import AVFoundation
import Core
import CoreMedia
import Foundation

/// 采集会话状态。仅描述会话自身，不代表拍摄页状态机（FR-2.4.1）。
public enum CaptureSessionState: Sendable, Equatable {
    case idle
    /// 正在创建会话、配置输入输出并 startRunning（TR-3.2.4）。
    case warming
    case running
    /// 被来电 / 其他应用抢占等系统中断（TR-3.2.9）。
    case interrupted
    /// 应用进入后台后主动释放会话以省电（TR-3.2.10）。
    case suspended
    case stopped
    /// 降载可恢复态：会话处于压力静默期，等待冷却后由上层/用户重试恢复。
    ///
    /// 与 `failed` 的区别：`failed` 是需要用户处理后重新进入的终态，
    /// `degraded` 只是暂时静默，UI 必须给出重试入口，禁止静默黑屏。
    case degraded(String)
    case failed(NightError)
}

extension CaptureSessionState {
    /// 降级原因：相机系统压力达到 shutdown，被系统强制停用硬件。
    public static let degradedReasonPressureShutdown = "systemPressureShutdown"
}

/// 会话层向上层投递的事件。UI 与状态机在 App 层消费。
public enum CaptureSessionEvent: Sendable {
    case interrupted(reason: String)
    case interruptionEnded
    case runtimeError(description: String)
    case enteredBackground
    case enteredForeground
    /// 热状态变化，具体降级策略见 4.7。
    case thermalStateChanged
    /// 低电量模式切换，策略见 5.2.4。
    case lowPowerModeChanged(isEnabled: Bool)
}

/// 当前自动曝光读数（拍摄计划输入，TR-3.3.3）。
public struct LiveExposureState: Sendable, Equatable {
    public let duration: Double
    public let iso: Double
    public let targetOffset: Double

    public init(duration: Double, iso: Double, targetOffset: Double) {
        self.duration = duration
        self.iso = iso
        self.targetOffset = targetOffset
    }
}

/// 采集会话管理（Step 3 / TR-3.2.3 ~ TR-3.2.11）。
///
/// - 所有 `AVCaptureSession` 配置与启停都在私有串行队列执行；
/// - 预热在后台队列完成，不阻塞主线程（TR-3.2.3 / TR-3.2.5）；
/// - 状态回调统一回到主线程，供 UI 使用；
/// - 会话中断、恢复、运行时错误、前后台、热状态与低电量均在此接入，
///   上层只消费 `onStateChange` / `onEvent`。
public final class CaptureSessionManager: @unchecked Sendable {

    // MARK: - 对外对象

    public let session = AVCaptureSession()
    public let videoOutput = AVCaptureVideoDataOutput()
    public let photoOutput = AVCapturePhotoOutput()
    public let deviceCapabilities = DeviceCapability()

    /// 会话状态变化回调（主线程）。
    public var onStateChange: (@Sendable (CaptureSessionState) -> Void)?
    /// 会话事件回调（主线程）。
    public var onEvent: (@Sendable (CaptureSessionEvent) -> Void)?

    // MARK: - 内部状态

    let sessionQueue = DispatchQueue(label: "com.nightlift.capture.session")
    let stateLock = NSLock()
    private var _state: CaptureSessionState = .idle
    var _currentCapabilities: DeviceFormatCapabilities?
    private var _currentLens: CameraLens = .wide
    var _previewFrameRateLimit: Double?

    /// 仅在 `sessionQueue` 上访问。
    var currentDevice: AVCaptureDevice?
    var currentInput: AVCaptureDeviceInput?
    var isConfigured = false
    var isSuspended = false
    /// 热状态 critical 时暂停会话，恢复后按重启冷却重新 startRunning。
    var isThermalSuspended = false
    /// 上次 startRunning 时刻（CFAbsoluteTime），用于重启限频。
    var lastStartAt: CFAbsoluteTime = 0
    /// 延迟重启任务，避免中断/失效后立即反复启动继续加热。
    var pendingRestart: DispatchWorkItem?
    /// 后台深度释放任务：后台停留过久时摘掉 input/output，把设备交还系统。
    var backgroundReleaseWorkItem: DispatchWorkItem?
    /// 相机系统压力 KVO 观察者，随会话释放一起失效。
    var systemPressureObservation: NSKeyValueObservation?
    /// 运行时错误自愈时间戳，窗口内次数用尽后进入 degraded 可恢复态。
    var runtimeErrorTimestamps: [CFAbsoluteTime] = []
    /// 连续启动失败次数，用于指数退避；启动成功后归零。
    var restartBackoffAttempts = 0
    /// 上次切换 activeFormat 的时刻，用于限制重配置频率（CFAbsoluteTime）。
    var lastFormatSwitchAt: CFAbsoluteTime = 0
    /// 系统压力静默截止时刻；早于该时刻不允许启动会话（CFAbsoluteTime）。
    var pressureQuietUntil: CFAbsoluteTime = 0

    private var observers: [NSObjectProtocol] = []

    public init() {
        observeNotifications()
    }

    deinit {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        // 兜底释放：失效压力观察、摘除输入输出、解锁设备，避免句柄残留。
        systemPressureObservation = nil
        if session.isRunning {
            session.stopRunning()
        }
        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        for output in session.outputs {
            session.removeOutput(output)
        }
        session.commitConfiguration()
        if let device = currentDevice {
            device.unlockForConfiguration()
        }
    }

    // MARK: - 只读状态

    public var state: CaptureSessionState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _state
    }

    /// 当前会话的能力探测结果（TR-3.2.6）。
    public var currentCapabilities: DeviceFormatCapabilities? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _currentCapabilities
    }

    /// 当前镜头档位。
    public var currentLens: CameraLens {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _currentLens
    }

    // MARK: - 预热与启停

    /// 后台预热：创建会话、配置输入输出、startRunning（TR-3.2.4）。
    ///
    /// 应用启动时调用一次；进入拍摄页时若已预热完成可直接绑定预览层（TR-3.2.3）。
    public func warmUp() {
        sessionQueue.async { [weak self] in
            self?.warmUpOnQueue()
        }
    }

    /// 主动停止会话。
    public func stop() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.setState(.stopped)
            Logger.shared.info("采集会话已停止", category: "capture.session")
        }
    }

    /// 强制释放相机设备与会话：移除全部输入/输出、停止会话、清空设备引用。
    ///
    /// 用于 App 退出/进程终止前清理，避免相机硬件句柄残留被其它会话占用。
    public func releaseSession() {
        sessionQueue.async { [weak self] in
            self?.releaseOnQueue()
        }
    }

    func releaseOnQueue() {
        cancelPendingRestart()
        backgroundReleaseWorkItem?.cancel()
        backgroundReleaseWorkItem = nil
        systemPressureObservation = nil
        if session.isRunning {
            session.stopRunning()
        }

        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        for output in session.outputs {
            session.removeOutput(output)
        }
        session.commitConfiguration()

        if let device = currentDevice {
            device.unlockForConfiguration()
        }
        currentDevice = nil
        currentInput = nil
        isConfigured = false
        isSuspended = false
        isThermalSuspended = false
        lastStartAt = 0

        stateLock.lock()
        _currentCapabilities = nil
        _currentLens = .wide
        stateLock.unlock()

        deviceCapabilities.invalidateAll()
        setState(.stopped)
        Logger.shared.info("相机会话已强制释放", category: "capture.session")
    }

    func warmUpOnQueue() {
        guard !isConfigured else {
            startIfNeeded()
            return
        }

        setState(.warming)
        let begin = CFAbsoluteTimeGetCurrent()

        do {
            let device = try configureSession()
            startNowOnQueue()
            let elapsed = (CFAbsoluteTimeGetCurrent() - begin) * 1000

            // TR-3.2.5：预热预算 ≤1.2 s，冷启动到可拍 ≤2 s。
            if elapsed > 1200 {
                Logger.shared.warning(
                    "采集会话预热耗时 \(Self.formatMilliseconds(elapsed)) ms，超过 1200 ms 预算",
                    category: "capture.session"
                )
            } else {
                Logger.shared.info(
                    "采集会话预热完成，耗时 \(Self.formatMilliseconds(elapsed)) ms",
                    category: "capture.session"
                )
            }
            cacheCapabilities(for: device)
            // 暂停期间不做预热启动，避免把状态错误改成 running。
            if session.isRunning {
                setState(.running)
            }
        } catch {
            let nightError = (error as? NightError) ?? .sessionStartFailed(reason: "\(error)")
            Logger.shared.error(
                "采集会话预热失败：\(nightError.contextDescription)",
                category: "capture.session"
            )
            setState(.failed(nightError))
        }
    }

    /// 创建会话、配置输入输出。必须在 `sessionQueue` 上调用。
    func configureSession() throws -> AVCaptureDevice {
        guard let device = AVCaptureDevice.default(
            .builtInWideAngleCamera,
            for: .video,
            position: .back
        ) else {
            throw NightError.deviceUnavailable
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw NightError.sessionStartFailed(reason: "input=\(error.localizedDescription)")
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // 记录本轮已挂载的输入/输出；任一步失败时回滚，避免会话残留半成品。
        var addedInputs: [AVCaptureDeviceInput] = []
        var addedOutputs: [AVCaptureOutput] = []
        func rollback() {
            for output in addedOutputs { session.removeOutput(output) }
            for input in addedInputs { session.removeInput(input) }
        }

        // TR-3.2.1：按目标档位主动选择 format，而不是依赖 .high 的 1080p 默认。
        if session.canSetSessionPreset(.inputPriority) {
            session.sessionPreset = .inputPriority
        }
        if let preferred = DeviceCapability.preferredFormat(for: device) {
            do {
                try device.lockForConfiguration()
                device.activeFormat = preferred
                device.unlockForConfiguration()
            } catch {
                Logger.shared.warning(
                    "选择默认 format 失败：\(error.localizedDescription)",
                    category: "capture.session"
                )
            }
        } else if session.canSetSessionPreset(.high) {
            // 设备没有任何满足 24MP 的 format 时退回 .high，由档位回退逻辑接管。
            session.sessionPreset = .high
        }

        guard session.canAddInput(input) else {
            throw NightError.sessionStartFailed(reason: "cannotAddInput")
        }
        session.addInput(input)
        addedInputs.append(input)

        videoOutput.alwaysDiscardsLateVideoFrames = true
        let pixelFormat = Self.preferredPixelFormat(for: videoOutput)
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: pixelFormat)
        ]
        guard session.canAddOutput(videoOutput) else {
            rollback()
            throw NightError.sessionStartFailed(reason: "cannotAddVideoOutput")
        }
        session.addOutput(videoOutput)
        addedOutputs.append(videoOutput)

        guard session.canAddOutput(photoOutput) else {
            rollback()
            throw NightError.sessionStartFailed(reason: "cannotAddPhotoOutput")
        }
        session.addOutput(photoOutput)
        addedOutputs.append(photoOutput)

        currentDevice = device
        currentInput = input
        isConfigured = true
        stateLock.lock()
        _currentLens = .wide
        stateLock.unlock()
        observeSystemPressure(of: device)
        return device
    }

    /// 优先 BGRA；不可用时回退设备可用的 YUV，避免强加不支持的像素格式。
    private static func preferredPixelFormat(
        for output: AVCaptureVideoDataOutput
    ) -> OSType {
        let available = output.availableVideoPixelFormatTypes
        if available.contains(kCVPixelFormatType_32BGRA) {
            return kCVPixelFormatType_32BGRA
        }
        let yuv = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        if available.contains(yuv) {
            Logger.shared.warning("BGRA 不可用，回退 YUV420 输出", category: "capture.session")
            return yuv
        }
        if let fallback = available.first {
            Logger.shared.warning("使用设备首个可用像素格式", category: "capture.session")
            return fallback
        }
        return kCVPixelFormatType_32BGRA
    }

    /// 探测并缓存当前 format 能力；失败不影响会话运行（TR-3.2.6 / TR-3.2.8）。
    func cacheCapabilities(for device: AVCaptureDevice) {
        let capabilities = deviceCapabilities.refresh(for: device)
        stateLock.lock()
        _currentCapabilities = capabilities
        stateLock.unlock()

        // 保持当前降级策略，避免切换镜头后预览帧率被重置到最高。
        applyFrameRateLimit(to: device, fps: previewFrameRateLimitValue())
    }

    // MARK: - 帧源工厂（Step 7）

    /// 读取当前自动曝光读数，供 `ExposurePlanBuilder` 生成计划。
    public func currentExposureState() async -> LiveExposureState? {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let device = self?.currentDevice else {
                    continuation.resume(returning: nil)
                    return
                }
                let duration = CMTimeGetSeconds(device.exposureDuration)
                let iso = Double(device.iso)
                guard duration.isFinite, duration > 0, iso > 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: LiveExposureState(
                    duration: duration,
                    iso: iso,
                    targetOffset: Double(device.exposureTargetOffset)
                ))
            }
        }
    }

    /// 按目标档位准备 format 并刷新能力缓存（P0-2 / TR-3.2.1）。
    ///
    /// 12MP 优先切到可承载 4032×3024 视频的 format；24MP 要求
    /// `supportedMaxPhotoDimensions` 精确包含 5712×4284。切换失败时保留当前
    /// format，由上层按 FR-2.3.3 回退或报错。
    public func prepareCapture(
        for tier: AppConfiguration.ResolutionTier
    ) async -> DeviceFormatCapabilities? {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self, let device = self.currentDevice else {
                    continuation.resume(returning: nil)
                    return
                }
                self.applyFormatIfNeeded(for: tier, device: device)
                let capabilities = self.deviceCapabilities.refresh(for: device)
                self.stateLock.lock()
                self._currentCapabilities = capabilities
                self.stateLock.unlock()
                self.applyFrameRateLimit(to: device, fps: self.previewFrameRateLimitValue())
                continuation.resume(returning: capabilities)
            }
        }
    }

    private func applyFormatIfNeeded(
        for tier: AppConfiguration.ResolutionTier,
        device: AVCaptureDevice
    ) {
        guard let format = DeviceCapability.selectFormat(
            from: device.formats,
            for: tier
        ), device.activeFormat !== format else {
            return
        }

        // running 状态下每次 beginConfiguration + 改 activeFormat 都会重启数据流。
        // 热降载会在 12MP 与 24MP 之间反复切 tier，过密重配置是相机子系统进入
        // 异常态（黑屏、设备不可用）的强诱因，因此设最小间隔并跳过过密切换。
        let now = CFAbsoluteTimeGetCurrent()
        let minInterval = AppConfiguration.Thermal.formatSwitchMinIntervalSeconds
        if now - lastFormatSwitchAt < minInterval {
            Logger.shared.info(
                "跳过过密的 format 切换：距上次 \(Self.formatMilliseconds((now - lastFormatSwitchAt) * 1000)) ms",
                category: "capture.session"
            )
            return
        }
        lastFormatSwitchAt = now

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.inputPriority) {
            session.sessionPreset = .inputPriority
        }
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.unlockForConfiguration()
        } catch {
            Logger.shared.warning(
                "切换 \(tier.rawValue) format 失败：\(error.localizedDescription)",
                category: "capture.session"
            )
        }
    }

    /// 采集结束后恢复连续自动曝光与预览帧率，避免下一张沿用锁定参数。
    public func resumeAutoExposure() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            let fps = self.previewFrameRateLimitValue()
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                // 暗光整改 P0-3：采集结束后解冻白平衡，否则下一张照片会沿用
                // 上一场景冻结的增益，换场景直接偏色。
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                if let duration = self.frameDuration(for: device, fps: fps) {
                    self.relaxFrameRateCeiling(for: device)
                    device.activeVideoMinFrameDuration = duration
                }
            } catch {
                Logger.shared.warning(
                    "恢复自动曝光失败：\(error.localizedDescription)",
                    category: "capture.session"
                )
            }
        }
    }

    /// 应用热状态/低电量对应的预览帧率上限（TR-4.7.1 / NFR-5.2.10）。
    /// `nil` 表示恢复 format 支持的最高帧率。
    public func applyPreviewFrameRateLimit(_ fps: Double?) {
        stateLock.lock()
        _previewFrameRateLimit = fps
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            self.applyFrameRateLimit(to: device, fps: fps)
        }
    }

    public func makeVideoFrameSource(plan: ExposurePlan) async throws -> FrameStreamController {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self, let device = self.currentDevice else {
                    continuation.resume(throwing: NightError.sessionStartFailed(reason: "deviceUnavailable"))
                    return
                }
                let source = FrameStreamController(
                    output: self.videoOutput,
                    device: device,
                    plan: plan
                )
                continuation.resume(returning: source)
            }
        }
    }

    /// 创建 photo output 串行帧源（24MP 档，TR-3.2.1）。
    public func makePhotoFrameSource(
        plan: ExposurePlan,
        tier: AppConfiguration.ResolutionTier
    ) async throws -> PhotoFrameSource {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self, let device = self.currentDevice else {
                    continuation.resume(throwing: NightError.sessionStartFailed(reason: "deviceUnavailable"))
                    return
                }
                guard let dimensions = Self.photoDimensions(for: device.activeFormat, tier: tier) else {
                    // TR-3.2.1b：取不到匹配尺寸时由上层按 FR-2.3.3 回退档位。
                    continuation.resume(
                        throwing: NightError.unsupportedResolution(requested: tier, fallback: nil)
                    )
                    return
                }
                let source = PhotoFrameSource(
                    output: self.photoOutput,
                    device: device,
                    plan: plan,
                    dimensions: dimensions
                )
                continuation.resume(returning: source)
            }
        }
    }

    private static func photoDimensions(
        for format: AVCaptureDevice.Format,
        tier: AppConfiguration.ResolutionTier
    ) -> CMVideoDimensions? {
        let candidates = format.supportedMaxPhotoDimensions
        let size = tier.pixelSize
        // 只接受精确匹配，禁止取“最大尺寸”导致档位静默升级（TR-3.2.1b）。
        return candidates.first {
            Int($0.width) == size.width && Int($0.height) == size.height
        }
    }

    // MARK: - 镜头切换（4.8）

    /// 切换镜头档位（4.8）。
    ///
    /// 会话配置在 `sessionQueue` 内以单个 `beginConfiguration` / `commitConfiguration`
    /// 配置块完成（TR-4.8.1 / TR-4.8.1a / TR-4.8.4）；失败时回退到原输入（TR-4.8.5）。
    /// 返回新 format 的能力，调用方据此刷新可用分辨率档位（TR-4.8.3）。
    public func switchLens(to lens: CameraLens) async throws -> DeviceFormatCapabilities {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: NightError.sessionStartFailed(reason: "managerDeallocated"))
                    return
                }
                do {
                    let capabilities = try self.switchLensOnQueue(lens)
                    continuation.resume(returning: capabilities)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func switchLensOnQueue(_ lens: CameraLens) throws -> DeviceFormatCapabilities {
        guard isConfigured, let oldDevice = currentDevice, let oldInput = currentInput else {
            throw NightError.sessionStartFailed(reason: "sessionNotConfigured")
        }

        let newDevice = try Self.resolveDevice(for: lens)

        // 同一物理设备（主摄 ↔ 2× 裁切）只调整缩放，不重配输入。
        if newDevice.uniqueID == oldDevice.uniqueID {
            try applyZoom(for: lens, to: newDevice)
            let capabilities = deviceCapabilities.refresh(for: newDevice)
            updateLensState(lens, capabilities: capabilities)
            Logger.shared.info("镜头切换完成：\(lens.rawValue)", category: "capture.session")
            return capabilities
        }

        let newInput: AVCaptureDeviceInput
        do {
            newInput = try AVCaptureDeviceInput(device: newDevice)
        } catch {
            throw NightError.sessionStartFailed(reason: "lensInput=\(error.localizedDescription)")
        }

        session.beginConfiguration()
        session.removeInput(oldInput)

        guard session.canAddInput(newInput) else {
            // 回退原输入，保证不会停留在无输入状态（TR-4.8.5）。
            session.addInput(oldInput)
            session.commitConfiguration()
            throw NightError.sessionStartFailed(reason: "cannotAddInput")
        }
        session.addInput(newInput)

        // 新镜头也按目标档位选择 format，避免沿用 1080p 默认（P0-2）。
        if let preferred = DeviceCapability.preferredFormat(for: newDevice),
           newDevice.activeFormat !== preferred {
            do {
                try newDevice.lockForConfiguration()
                newDevice.activeFormat = preferred
                newDevice.unlockForConfiguration()
            } catch {
                Logger.shared.warning(
                    "新镜头 format 选择失败：\(error.localizedDescription)",
                    category: "capture.session"
                )
            }
        }

        do {
            try applyZoom(for: lens, to: newDevice)
        } catch {
            session.removeInput(newInput)
            session.addInput(oldInput)
            session.commitConfiguration()
            throw error
        }

        currentDevice = newDevice
        currentInput = newInput
        // 新设备重新挂载系统压力观察；旧 observer 随属性覆盖自动失效。
        observeSystemPressure(of: newDevice)
        // TR-4.8.1 第 5 步：配置块内重新探测新 format 能力。
        let capabilities = deviceCapabilities.refresh(for: newDevice)
        session.commitConfiguration()

        updateLensState(lens, capabilities: capabilities)
        Logger.shared.info("镜头切换完成：\(lens.rawValue)", category: "capture.session")
        return capabilities
    }

    /// 预览曝光偏置（TR-3.7.5），仅改变取景预览亮度，不进入拍摄计划参数。
    public func setPreviewExposureBias(_ bias: Double) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            let clamped = Float(min(
                max(bias, Double(device.minExposureTargetBias)),
                Double(device.maxExposureTargetBias)
            ))
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: { _ in })
                device.unlockForConfiguration()
            } catch {
                Logger.shared.warning(
                    "预览曝光偏置设置失败：\(error.localizedDescription)",
                    category: "capture.session"
                )
            }
        }
    }

    /// 等待新镜头首帧到达（TR-4.8.2）。
    ///
    /// 复用会话的 videoOutput 临时挂载探针 delegate；仅在空闲（未采集）时调用。
    /// 超时返回 false，调用方应直接结束过渡，避免卡住取景。
    public func waitForFirstPreviewFrame(
        timeout: TimeInterval = AppConfiguration.Camera.lensSwitchFirstFrameTimeoutSeconds
    ) async -> Bool {
        let probe = FirstFrameProbe()
        videoOutput.setSampleBufferDelegate(probe, queue: probe.queue)
        let received = await probe.wait(timeout: timeout)
        videoOutput.setSampleBufferDelegate(nil, queue: nil)
        return received
    }

    private func applyZoom(for lens: CameraLens, to device: AVCaptureDevice) throws {
        let target = CGFloat(lens.zoomFactor ?? 1.0)
        guard abs(device.videoZoomFactor - target) > 0.001 else { return }
        do {
            try device.lockForConfiguration()
        } catch {
            throw NightError.sessionStartFailed(reason: "zoomLock")
        }
        device.videoZoomFactor = min(
            max(target, device.minAvailableVideoZoomFactor),
            device.maxAvailableVideoZoomFactor
        )
        device.unlockForConfiguration()
    }

    private func updateLensState(_ lens: CameraLens, capabilities: DeviceFormatCapabilities) {
        stateLock.lock()
        _currentLens = lens
        _currentCapabilities = capabilities
        stateLock.unlock()
    }

    private static func resolveDevice(for lens: CameraLens) throws -> AVCaptureDevice {
        let device: AVCaptureDevice?
        switch lens {
        case .ultraWide:
            device = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .wide, .telephoto:
            device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .front:
            device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
        guard let device else {
            throw NightError.deviceUnavailable
        }
        return device
    }

    // MARK: - 通知

    private func observeNotifications() {
        let center = NotificationCenter.default

        observers.append(center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let description = (notification.userInfo?[AVCaptureSessionErrorKey] as? NSError)?
                .localizedDescription ?? "unknown"
            self?.handleRuntimeError(description)
        })

        observers.append(center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            self?.handleInterruption(rawReason: rawReason)
        })

        observers.append(center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            self?.handleInterruptionEnded()
        })

        observers.append(center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.emit(.thermalStateChanged)
        })

        observers.append(center.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.emit(.lowPowerModeChanged(isEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled))
        })
    }

    private func handleInterruption(rawReason: Int?) {
        let reason = Self.interruptionReasonText(rawReason: rawReason)
        Logger.shared.warning("采集会话被中断：\(reason)", category: "capture.session")
        sessionQueue.async { [weak self] in
            guard let self else { return }
            // 来电/锁屏/被抢占时立即停会话，避免相机继续占用与加热。
            self.cancelPendingRestart()
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.setState(.interrupted)
        }
        emit(.interrupted(reason: reason))
    }

    private func handleInterruptionEnded() {
        Logger.shared.info("采集会话中断结束，重新探测并恢复", category: "capture.session")
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            // TR-3.2.11：中断期间 format 可能已被系统切换，必须重新探测。
            self.cacheCapabilities(for: device)
            if !self.isSuspended {
                self.startIfNeeded()
            }
        }
        emit(.interruptionEnded)
    }

    // MARK: - 状态与事件分发

    func setState(_ newState: CaptureSessionState) {
        stateLock.lock()
        guard _state != newState else {
            stateLock.unlock()
            return
        }
        _state = newState
        let callback = onStateChange
        stateLock.unlock()

        Logger.shared.info(
            "会话状态 → \(Self.stateLabel(newState))（running=\(session.isRunning)）",
            category: "capture.session"
        )

        guard let callback else { return }
        DispatchQueue.main.async {
            callback(newState)
        }
    }

    /// 状态日志标签（关联值不写入细节，避免日志冗长）。
    private static func stateLabel(_ state: CaptureSessionState) -> String {
        switch state {
        case .idle: return "idle"
        case .warming: return "warming"
        case .running: return "running"
        case .interrupted: return "interrupted"
        case .suspended: return "suspended"
        case .stopped: return "stopped"
        case .degraded: return "degraded"
        case .failed: return "failed"
        }
    }

    func emit(_ event: CaptureSessionEvent) {
        guard let callback = onEvent else { return }
        DispatchQueue.main.async {
            callback(event)
        }
    }

    // MARK: - 工具

    private static func interruptionReasonText(rawReason: Int?) -> String {
        guard let rawReason, let reason = AVCaptureSession.InterruptionReason(rawValue: rawReason) else {
            return "未知原因"
        }
        switch reason {
        case .videoDeviceNotAvailableInBackground:
            return "应用在后台"
        case .audioDeviceInUseByAnotherClient:
            return "音频设备被其他应用占用"
        case .videoDeviceInUseByAnotherClient:
            return "相机被其他应用占用"
        case .videoDeviceNotAvailableWithMultipleForegroundApps:
            return "多窗口占用相机"
        case .videoDeviceNotAvailableDueToSystemPressure:
            return "系统资源压力"
        case .sensitiveContentMitigationActivated:
            return "敏感内容保护"
        @unknown default:
            return "未知原因"
        }
    }

    private static func formatMilliseconds(_ milliseconds: Double) -> String {
        String(format: "%.1f", milliseconds)
    }
}

/// 等待预览首帧的一次性探针（TR-4.8.2）。
private final class FirstFrameProbe: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.nightlift.capture.firstFrameProbe")

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var result: Bool?

    func wait(timeout: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
                return
            }
            self.continuation = continuation
            lock.unlock()
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(false)
            }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        finish(true)
    }

    private func finish(_ value: Bool) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = value
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
