import AVFoundation
import Capture
import Core
import Foundation
import Render
import SwiftUI
import UIKit

/// 本地化取值统一走主 bundle（NFR-5.2.18），供包内 UI 复用。
enum L10n {
    static func text(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), arguments: arguments)
    }
}

/// 拍摄页相位（FR-2.4.1）。
enum CapturePhase: String, Sendable, Equatable {
    case idle
    case capturing
    case processing
    case result
    case error
}

/// 结果保存状态（FR-2.4.1 T-09 ~ T-11）。
enum ResultSaveState: String, Sendable, Equatable {
    case idle
    case saving
    case saved
    case failed
}

/// 拍摄进度（TR-3.7.2）。
struct CaptureProgress: Sendable, Equatable {
    var elapsedSeconds: Double = 0
    var plannedSeconds: Double = 0
    var remainingSeconds: Double = 0
    var mergedFrameCount: Int = 0
    var plannedFrameCount: Int = 0
}

/// 致命相机故障的模态告警（Identifiable 供 `.alert(item:)` 使用）。
struct FatalCameraAlert: Identifiable, Sendable {
    let id = UUID()
    let message: String
}

/// 拍摄页 ViewModel（TR-3.7.1 ~ TR-3.7.3）。
///
/// 持有采集会话与镜头切换逻辑；异步操作统一使用 Swift Concurrency。
@MainActor
final class CameraViewModel: ObservableObject {

    // MARK: - 会话

    let sessionManager = CaptureSessionManager()
    let previewStore = PreviewLayerStore()
    private let motionMonitor = MotionStabilityMonitor()
    private let photoLibrarySaver: PhotoLibrarySaver
    private lazy var capturePipeline = CapturePipeline(sessionManager: sessionManager)
    /// 性能埋点（NFR-5.1.1 / NFR-5.1.3）。
    private let performanceMonitor = PerformanceMonitor()
    private var hasRecordedColdStart = false
    private var shutterTapUptime: TimeInterval?
    /// 本机诊断聚合（NFR-5.3.2）。
    private let diagnostics = DiagnosticsStore.shared

    var session: AVCaptureSession { sessionManager.session }

    // MARK: - 状态（TR-3.7.2）

    @Published var phase: CapturePhase = .idle
    @Published private(set) var lens: CameraLens = .wide
    @Published private(set) var resolutionTier: AppConfiguration.ResolutionTier
    @Published private(set) var availableTiers: [AppConfiguration.ResolutionTier] =
        ResolutionTierPolicy.selectableTiers
    /// FR-2.3.3：档位回退时在设置项下方展示的一行说明。
    @Published private(set) var tierFallbackNote: String?
    @Published var isSettingsPresented = false
    @Published var isDurationPickerPresented = false
    /// 已有照片滤镜编辑页（导入 → 预览 → 另存）。
    @Published var isPhotoFilterPresented = false
    /// D-5 / TR-3.3.9：手动时长模式与取值跨启动保留。
    @Published var isManualDurationEnabled: Bool = CameraViewModel.storedManualDurationEnabled() {
        didSet {
            UserDefaults.standard.set(
                isManualDurationEnabled,
                forKey: Self.manualDurationEnabledKey
            )
        }
    }
    @Published var manualDuration: Double = CameraViewModel.storedManualDuration() {
        didSet {
            let clamped = min(
                max(manualDuration, AppConfiguration.Exposure.manualDurationClampSeconds.lowerBound),
                AppConfiguration.Exposure.manualDurationClampSeconds.upperBound
            )
            if clamped != manualDuration {
                manualDuration = clamped
                return
            }
            UserDefaults.standard.set(manualDuration, forKey: Self.manualDurationKey)
        }
    }
    @Published var evCompensation: Double = CameraViewModel.storedEVCompensation() {
        didSet {
            guard evCompensation != oldValue else { return }
            UserDefaults.standard.set(evCompensation, forKey: Self.evCompensationKey)
            applyPreviewExposureBias()
        }
    }
    /// 设置页强制指定的色调预设；nil 为自动（TR-3.5.22）。
    @Published var forcedTonePreset: TonePreset? {
        didSet {
            let value = forcedTonePreset?.rawValue ?? ""
            UserDefaults.standard.set(value, forKey: Self.tonePresetKey)
        }
    }
    /// 设置页选择的人像 / 风景滤镜（TR-3.5.29）；`.auto` 走场景分流。
    @Published var filterSelection: FilterKind {
        didSet {
            UserDefaults.standard.set(
                filterSelection.rawValue,
                forKey: Self.filterSelectionKey
            )
        }
    }
    @Published var isGridVisible = true
    @Published private(set) var progress = CaptureProgress()
    @Published private(set) var isStable = false
    @Published private(set) var resultImage: UIImage?
    @Published private(set) var resultSaveState: ResultSaveState = .idle
    @Published private(set) var resultError: NightError?
    @Published private(set) var isResultCopied = false
    @Published var errorMessage: String?
    /// 致命故障模态告警；非 nil 时弹出，确认后退出 App。
    @Published var fatalAlert: FatalCameraAlert?
    /// 保底流程幂等标记：致命故障只进入一次，避免重复释放/弹框。
    private var hasEnteredFatalFailure = false

    private var outputPhoto: OutputPhoto?
    private var resultSessionID = UUID()

    // MARK: - 相机就绪与镜头切换

    @Published private(set) var isCameraReady = false
    @Published var cameraStatusText: String?
    /// 会话处于降载/失败态时提供重试入口，禁止只能靠杀进程恢复。
    @Published var canRetrySession = false
    @Published private(set) var isSwitchingCamera = false
    @Published private(set) var transitionSnapshot: UIImage?
    /// 热状态 / 低电量降级约束（4.7 / 5.2.4）。
    @Published private(set) var loadPolicy: CaptureLoadPolicy = .normal
    /// 降级明示文案（NFR-5.2.11）。
    @Published private(set) var degradationNote: String?
    @Published private(set) var resultQualityNote: String?
    /// 连续拍摄冷却状态（热治理）：冷却期内禁用快门并提示。
    @Published private(set) var isCoolingDown = false
    @Published private(set) var cooldownRemainingSeconds = 0

    var currentThermal: ThermalLevel = .nominal
    /// 最近一次出片完成时刻，用于「距上次拍摄间隔」节流判定。
    var lastCaptureCompletedAt: Date?
    private var cooldownTracker = CaptureCooldownTracker()
    private var cooldownTask: Task<Void, Never>?
    /// 是否已因 critical 暂停会话，避免重复下发暂停/恢复。
    var isThermalSessionSuspended = false
    /// 热暂停/恢复的滞回计时任务（持续 critical 才停，回落后稳定才恢复）。
    var thermalSuspendTask: Task<Void, Never>?

    /// 当前进行中的采集任务，供过热/退出时主动取消。
    private var captureTask: Task<Void, Never>?
    /// 进程终止通知观察者。
    private var terminateObserver: AnyObject?
    /// 充电/电量通知观察者（写在 ExternalPowerState，供 Capture 层降载）。
    var powerObservers: [AnyObject] = []

    private static let evCompensationKey = "nightlift.evCompensation"
    private static let resolutionTierKey = "nightlift.resolutionTier"
    private static let tonePresetKey = "nightlift.forcedTonePreset"
    private static let filterSelectionKey = "nightlift.filterSelection"
    private static let thermalFairHintKey = "nightlift.thermalFairHintShown"
    private static let manualDurationEnabledKey = "nightlift.manualDurationEnabled"
    private static let manualDurationKey = "nightlift.manualDuration"

    // MARK: - 生命周期

    init(permissionGate: PermissionGate) {
        self.resolutionTier = Self.storedResolutionTier()
        self.forcedTonePreset = Self.storedTonePreset()
        self.filterSelection = Self.storedFilterSelection()
        self.photoLibrarySaver = PhotoLibrarySaver(permissionGate: permissionGate)
        sessionManager.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                self?.handleSessionState(state)
            }
        }
        sessionManager.onEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleSessionEvent(event)
            }
        }
        motionMonitor.onStabilityChange = { [weak self] stable in
            Task { @MainActor [weak self] in
                self?.isStable = stable
            }
        }
        sessionManager.warmUp()

        terminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.teardown()
            }
        }
        startPowerMonitoring()
    }

    // MARK: - 控件可用性（TR-3.7.6）

    var isControlsEnabled: Bool {
        phase == .idle
            && isCameraReady
            && !isSwitchingCamera
            && !isCoolingDown
            && loadPolicy.allowsNewCapture
            && capturePipeline.isReady
    }

    /// 实际出片档位：严重过热时强制 12MP，但不改写用户保存的档位选择。
    var effectiveTier: AppConfiguration.ResolutionTier {
        loadPolicy.forcesTwelveMP ? .twelveMP : resolutionTier
    }

    /// 连续拍摄冷却提示文案；不在冷却期时为 nil。
    var cooldownNote: String? {
        guard isCoolingDown else { return nil }
        return L10n.format("capture.cooldown", cooldownRemainingSeconds)
    }

    /// 供设置页诊断导出使用的本次运行性能摘要。
    var performanceSummary: PerformanceSummary {
        performanceMonitor.makeSummary()
    }

    var displayedLenses: [CameraLens] {
        lens.isFront ? [.front] : CameraLens.rearLenses
    }

    // MARK: - 交互

    func toggleGrid() {
        isGridVisible.toggle()
    }

    func toggleCameraPosition() {
        switchCamera(to: lens.isFront ? .wide : .front)
    }

    func selectLens(_ target: CameraLens) {
        guard target != lens else { return }
        switchCamera(to: target)
    }

    /// 快门：启动端到端采集编排（2.4.1）。
    func shutterTapped() {
        guard isControlsEnabled, phase == .idle else { return }

        // FR-2.5.3：快门按下前完成存储预检，不通过则停留在 idle。
        let tier = effectiveTier
        let availableBytes = StoragePreflight.availableBytes()
        guard StoragePreflight.hasSufficientSpace(
            for: tier,
            availableBytes: availableBytes
        ) else {
            errorMessage = L10n.text("error.storage.insufficient")
            return
        }

        errorMessage = nil
        phase = .capturing
        progress = CaptureProgress()
        shutterTapUptime = ProcessInfo.processInfo.systemUptime

        let request = CaptureRequest(
            tier: tier,
            userEV: evCompensation,
            isStable: isStable,
            lensIdentifier: lens.metadataIdentifier,
            forcedTonePreset: forcedTonePreset,
            filterSelection: filterSelection,
            frameCapScale: loadPolicy.frameCapScale,
            disableNoiseReduction: loadPolicy.disablesNoiseReduction,
            manualDuration: isManualDurationEnabled ? manualDuration : nil,
            capturedAt: Date(),
            deviceModel: UIDevice.current.model,
            appVersion: Self.appVersion,
            exifOrientation: Self.exifOrientation()
        )
        let pipeline = capturePipeline

        captureTask = Task {
            defer { self.captureTask = nil }
            do {
                let outcome = try await pipeline.capture(request: request) { update in
                    Task { @MainActor [self] in
                        self.progress = CaptureProgress(
                            elapsedSeconds: update.elapsedSeconds,
                            plannedSeconds: update.plannedSeconds,
                            remainingSeconds: max(0, update.plannedSeconds - update.elapsedSeconds),
                            mergedFrameCount: update.mergedFrames,
                            plannedFrameCount: update.plannedFrames
                        )
                    }
                } onProcessing: {
                    Task { @MainActor [self] in
                        self.phase = .processing
                    }
                } onCaptureStarted: { [self] in
                    Task { @MainActor in
                        self.recordShutterResponse()
                    }
                }
                performanceMonitor.recordMemoryPeak(bytes: Int(outcome.memoryPeakBytes))
                recordDiagnostics(for: request, outcome: outcome)
                recordCompletedCaptureForCooldown()
                presentResult(
                    outcome.photo,
                    qualityNote: outcome.qualityDegradation.map { L10n.text($0.noteKey) }
                )
            } catch let error as NightError {
                if case .compositionTimeout = error {
                    diagnostics.recordTimeout()
                }
                Logger.shared.error("成片失败：\(error.domain.rawValue) \(error.contextDescription)", category: "output")
                errorMessage = L10n.text(error.userMessageKey)
                phase = error.failureState == .error ? .error : .idle
            } catch is CancellationError {
                errorMessage = nil
                phase = .idle
            } catch {
                errorMessage = L10n.text("error.session.startFailed")
                phase = .idle
            }
        }
    }

    /// 设置入口。
    func settingsTapped() {
        isSettingsPresented = true
    }

    /// 已有照片滤镜入口。
    func photoFilterTapped() {
        isPhotoFilterPresented = true
    }

    /// 滤镜编辑页开合时暂停 / 恢复取景。
    ///
    /// 与结果页同理（TR-4.7.5）：用户在图库里调滤镜时不需要相机继续常驻加热。
    func handlePhotoFilterPresentation(_ presented: Bool) {
        if presented {
            sessionManager.pausePreview()
        } else {
            sessionManager.resumePreview()
        }
    }

    /// 档位切换（FR-2.3.3）。仅接受白名单内当前镜头可用的档位（V1 仅 12MP）。
    func selectResolutionTier(_ tier: AppConfiguration.ResolutionTier) {
        guard ResolutionTierPolicy.selectableTiers.contains(tier) else { return }
        guard availableTiers.contains(tier) else {
            if let maxTier = availableTiers.max(by: { $0.megapixels < $1.megapixels }) {
                tierFallbackNote = L10n.format("settings.tier.fallback", maxTier.rawValue)
            }
            return
        }
        resolutionTier = tier
        UserDefaults.standard.set(tier.rawValue, forKey: Self.resolutionTierKey)
        tierFallbackNote = nil
    }

    func dismissError() {
        errorMessage = nil
        if phase == .error {
            phase = .idle
        }
    }

    // MARK: - 结果页（FR-2.4.4）

    /// 采集与合成完成后进入结果页。
    func presentResult(_ photo: OutputPhoto, qualityNote: String? = nil) {
        outputPhoto = photo
        resultImage = photo.image
        resultSaveState = .idle
        resultError = nil
        isResultCopied = false
        resultQualityNote = qualityNote
        resultSessionID = UUID()
        phase = .result
        // TR-4.7.5：结果页停留期间不继续取景，否则用户看图时相机仍在常驻加热。
        sessionManager.pausePreview()
    }

    /// 保存成片。成功后停留 1.5 s 自动返回拍摄页；失败留在结果页可重试。
    func saveResult() async {
        guard phase == .result,
              let photo = outputPhoto,
              resultSaveState != .saving else {
            return
        }

        resultSaveState = .saving
        resultError = nil
        let sessionID = resultSessionID

        do {
            try await photoLibrarySaver.save(
                jpegData: photo.jpegData,
                filename: photo.filename,
                sessionID: sessionID
            )
            resultSaveState = .saved
            try? await Task.sleep(for: .seconds(1.5))
            if phase == .result, resultSessionID == sessionID {
                retake()
            }
        } catch let error as NightError {
            resultSaveState = .failed
            resultError = error
        } catch {
            resultSaveState = .failed
            resultError = .photoLibraryWriteFailed(reason: error.localizedDescription)
        }
    }

    func copyResultToClipboard() {
        guard let image = resultImage else { return }
        isResultCopied = photoLibrarySaver.copyToClipboard(image)
    }

    /// 重拍：保留镜头、档位与曝光补偿，重置进度与结果。
    func retake() {
        outputPhoto = nil
        resultImage = nil
        resultSaveState = .idle
        resultError = nil
        resultQualityNote = nil
        isResultCopied = false
        progress = CaptureProgress()
        phase = .idle
        // 返回拍摄页：恢复取景（内部带冷却与压力静默判定）。
        sessionManager.resumePreview()
    }

    /// 放弃未保存成片（手势返回 / 后台超时）。
    func discardResult() {
        retake()
    }

    // MARK: - 镜头切换（4.8）

    private func switchCamera(to target: CameraLens) {
        guard phase == .idle, !isSwitchingCamera, isCameraReady else { return }

        isSwitchingCamera = true
        errorMessage = nil

        // TR-4.8.1 第 1 步：抓取当前预览快照，切换期间覆盖在预览层之上。
        transitionSnapshot = previewStore.snapshot()

        Task {
            do {
                let capabilities = try await sessionManager.switchLens(to: target)
                lens = target
                applyCapabilities(capabilities)
                applyPreviewExposureBias()

                // TR-4.8.2：等待新镜头首帧到达后淡出快照，超时直接结束过渡。
                let received = await sessionManager.waitForFirstPreviewFrame()
                if !received {
                    Logger.shared.warning(
                        "镜头切换等待首帧超时：\(target.rawValue)",
                        category: "capture.session"
                    )
                }
                fadeTransitionSnapshot()
            } catch let error as NightError {
                handleSwitchFailure(error, target: target)
            } catch {
                errorMessage = L10n.text("error.session.startFailed")
                fadeTransitionSnapshot()
            }
            isSwitchingCamera = false
        }
    }

    private func handleSwitchFailure(_ error: NightError, target: CameraLens) {
        if target == .front {
            // FR-2.1.3：前置不可用时回退主摄并提示。
            errorMessage = L10n.text("camera.front.unavailable")
        } else {
            errorMessage = L10n.text(error.userMessageKey)
        }
        fadeTransitionSnapshot()
    }

    /// 减少动态效果时直接移除快照，不做淡出。
    private func fadeTransitionSnapshot() {
        if UIAccessibility.isReduceMotionEnabled {
            transitionSnapshot = nil
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                transitionSnapshot = nil
            }
        }
    }

    private func recordShutterResponse() {
        guard let tapUptime = shutterTapUptime else { return }
        shutterTapUptime = nil
        let seconds = ProcessInfo.processInfo.systemUptime - tapUptime
        performanceMonitor.recordShutterResponse(seconds: seconds)
        let summary = performanceMonitor.makeSummary()
        Logger.shared.info(
            "NFR-5.1.3 快门响应 \(Int((seconds * 1000).rounded()))ms "
                + (summary.isShutterResponseWithinBudget == true ? "达标" : "超预算"),
            category: "performance"
        )
    }

    private func recordColdStartIfNeeded() {
        guard !hasRecordedColdStart,
              let seconds = LaunchMetrics.secondsSinceProcessStart else { return }
        hasRecordedColdStart = true
        performanceMonitor.recordColdStart(seconds: seconds)
        let summary = performanceMonitor.makeSummary()
        Logger.shared.info(
            "NFR-5.1.1 冷启动到可拍 \(Int((seconds * 1000).rounded()))ms "
                + (summary.isColdStartWithinBudget == true ? "达标" : "超预算"),
            category: "performance"
        )
    }

    /// 记录单次拍摄的脱敏诊断（NFR-5.3.2）。
    private func recordDiagnostics(for request: CaptureRequest, outcome: CaptureOutcome) {
        diagnostics.record(CaptureSessionDiagnostics(
            capturedAt: request.capturedAt,
            tier: request.tier.rawValue,
            channel: outcome.channel,
            mergedFrames: outcome.mergedFrames,
            plannedFrames: outcome.plannedFrames,
            rejectedFrames: outcome.frameStatistics.rejected,
            skippedFrames: outcome.frameStatistics.skipped,
            memoryMode: outcome.compositionMode,
            stageMilliseconds: outcome.stageMilliseconds,
            processingDropped: outcome.processingDropped,
            rejectionReasons: outcome.frameStatistics.rejectionReasons,
            memoryPeakBytes: outcome.memoryPeakBytes,
            memoryBudgetExceeded: outcome.memoryBudgetExceeded
        ), timedOut: outcome.timedOut)
    }

    // MARK: - 生命周期（P2-8：App 层转交，Capture 不依赖 UIKit）

    func handleAppBackground() {
        // 后台立即中止进行中的采集，避免相机与 GPU 在后台继续工作发热。
        if phase == .capturing || phase == .processing {
            abortActiveCapture()
        }
        sessionManager.handleEnterBackground()
    }

    func handleAppForeground() {
        sessionManager.handleEnterForeground()
    }

    /// 过热/退出时主动中止进行中的采集，不产出中间结果。
    private func abortActiveCapture() {
        captureTask?.cancel()
        captureTask = nil
        progress = CaptureProgress()
        outputPhoto = nil
        resultImage = nil
        resultSaveState = .idle
        resultError = nil
        isResultCopied = false
        phase = .idle
        errorMessage = nil
    }

    /// 进程终止前强制中止采集并释放相机硬件句柄。
    func teardown() {
        abortActiveCapture()
        cooldownTask?.cancel()
        cooldownTask = nil
        thermalSuspendTask?.cancel()
        thermalSuspendTask = nil
        powerObservers.forEach { NotificationCenter.default.removeObserver($0) }
        powerObservers.removeAll()
        sessionManager.releaseSession()
    }

    // MARK: - 致命故障保底

    /// 会话进入不可自愈终态时调用：先停止相机一切后台活动并交还硬件，
    /// 再弹出模态提示。顺序不可颠倒——必须先释放、再弹框，避免故障态下
    /// 残留句柄或反复重试把系统相机一起拖垮。
    private func enterFatalCameraFailure(message: String) {
        guard !hasEnteredFatalFailure else { return }
        hasEnteredFatalFailure = true

        // 1. 中止进行中的采集，清掉中间结果。
        abortActiveCapture()

        // 2. 取消所有 App 层定时/滞回任务，杜绝后台再次触发启停。
        cooldownTask?.cancel()
        cooldownTask = nil
        thermalSuspendTask?.cancel()
        thermalSuspendTask = nil

        // 移除供电/电量观察者，杜绝保底后回调重新调度热暂停/降帧任务。
        powerObservers.forEach { NotificationCenter.default.removeObserver($0) }
        powerObservers.removeAll()

        // 3. 停止稳定性监控（不再回调、不再占用传感器）。
        motionMonitor.stop()

        // 4. 彻底释放会话：stopRunning、摘除输入输出、解锁设备、清帧源引用。
        sessionManager.releaseSession()

        // 5. 置错误态并弹出模态告警；弹框期间会话已在释放，不再有相机活动。
        isCameraReady = false
        cameraStatusText = nil
        canRetrySession = false
        errorMessage = message
        phase = .error
        fatalAlert = FatalCameraAlert(message: message)
    }

    /// 用户在致命告警上确认后退出 App。
    ///
    /// 再次确保硬件已释放。iOS 不允许应用主动终止自身进程；上架版本应改为
    /// 提示用户手动上滑关闭，此处 `exit(0)` 仅用于自用/调试的保底退出。
    func dismissFatalAlertAndExit() {
        sessionManager.releaseSession()
        fatalAlert = nil
        exit(0)
    }

    // MARK: - 连续拍摄冷却（热治理）

    /// 每次成功出片后计数，达到阈值强制冷却，避免连续满载采集持续加热。
    private func recordCompletedCaptureForCooldown() {
        lastCaptureCompletedAt = Date()
        guard cooldownTracker.recordCompletedCapture() else { return }
        beginCooldown()
    }

    private func beginCooldown() {
        let seconds = max(1, Int(cooldownTracker.cooldownSeconds.rounded()))
        isCoolingDown = true
        cooldownRemainingSeconds = seconds
        cooldownTask?.cancel()
        cooldownTask = Task { [weak self] in
            for remaining in stride(from: seconds - 1, through: 0, by: -1) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.cooldownRemainingSeconds = remaining
            }
            self?.isCoolingDown = false
            self?.cooldownRemainingSeconds = 0
        }
        Logger.shared.warning(
            "连续拍摄达到 \(cooldownTracker.threshold) 次，进入 \(seconds)s 冷却",
            category: "ui"
        )
    }

    // MARK: - 会话回调

    private func handleSessionState(_ state: CaptureSessionState) {
        switch state {
        case .idle:
            isCameraReady = false
            cameraStatusText = nil
            motionMonitor.stop()
        case .warming:
            isCameraReady = false
            cameraStatusText = L10n.text("camera.preparing")
            motionMonitor.stop()
        case .running:
            isCameraReady = true
            cameraStatusText = nil
            if !capturePipeline.isReady {
                errorMessage = L10n.text("error.composition.gpu")
            }
            recordColdStartIfNeeded()
            lens = sessionManager.currentLens
            if let capabilities = sessionManager.currentCapabilities {
                applyCapabilities(capabilities)
            }
            applyPreviewExposureBias()
            updateLoadPolicy(
                thermal: Self.currentThermalLevel(),
                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
            motionMonitor.start()
        case .interrupted:
            isCameraReady = false
            cameraStatusText = L10n.text("error.session.interrupted")
            motionMonitor.stop()
        case .suspended:
            isCameraReady = false
            // 文案不能留空：停会话时预览就是纯黑，没有文案用户只会看到「黑屏」。
            cameraStatusText = L10n.text(
                isThermalSessionSuspended ? "camera.thermal.suspended" : "camera.preparing"
            )
            motionMonitor.stop()
        case .stopped:
            isCameraReady = false
            cameraStatusText = nil
            motionMonitor.stop()
        case .degraded(let reason):
            // shutdown 档位硬件已被系统强制停用：再重试会反复申请已停用的相机、
            // 加重相机服务负担。走致命保底——先全停释放，再弹框提示关闭/降温后重开。
            if reason == CaptureSessionState.degradedReasonPressureShutdown {
                enterFatalCameraFailure(message: L10n.text("camera.fatal.shutdown"))
            } else {
                isCameraReady = false
                // 可恢复降载：不跳错误页，保留页面并给出重试入口，避免用户只能杀进程。
                cameraStatusText = L10n.text("camera.degraded")
                canRetrySession = true
                motionMonitor.stop()
            }
        case .failed(let error):
            let message = L10n.text(error.userMessageKey)
            // 不可自愈（设备不可用 / GPU 管线无法创建）走致命保底：先全停释放再弹框退出；
            // 其余可重试/等待恢复的错误保留现有重试入口。
            if error.recovery == .none || error.recovery == .restartApp {
                enterFatalCameraFailure(message: message)
            } else {
                isCameraReady = false
                cameraStatusText = nil
                errorMessage = message
                canRetrySession = true
                motionMonitor.stop()
                if error.failureState == .error {
                    phase = .error
                }
            }
        }
    }

    private func handleSessionEvent(_ event: CaptureSessionEvent) {
        switch event {
        case .interrupted(let reason):
            cameraStatusText = reason
        case .runtimeError(let description):
            // 采集层会限频自愈；这里不再误判为权限问题，只提示恢复中。
            Logger.shared.error("会话运行时错误：\(description)", category: "ui")
            cameraStatusText = L10n.text("camera.preparing")
        case .interruptionEnded:
            cameraStatusText = nil
        case .enteredBackground, .enteredForeground:
            break
        case .thermalStateChanged, .lowPowerModeChanged:
            updateLoadPolicy(
                thermal: Self.currentThermalLevel(),
                lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled
            )
        }
    }

    // MARK: - 能力与预览

    func updateLoadPolicy(thermal: ThermalLevel, lowPower: Bool) {
        let previous = currentThermal
        currentThermal = thermal
        diagnostics.recordThermal(thermal.rawValue)
        let policy = PerformanceDegradationPolicy.policy(
            thermal: thermal,
            lowPower: lowPower,
            // 接上「距上次拍摄间隔」：2 s 内再次触发则再削 25% 帧数预算。
            // 该入参此前从未被传值，等于连拍节流一直是死配置。
            secondsSinceLastCapture: lastCaptureCompletedAt.map {
                Date().timeIntervalSince($0)
            }
        )
        loadPolicy = policy

        // 过热到禁止新拍摄档位时，主动中止进行中的采集，避免继续满载发热。
        if !policy.allowsNewCapture,
           phase == .capturing || phase == .processing {
            Logger.shared.warning(
                "热状态达到 \(thermal.rawValue)，中止当前采集",
                category: "ui"
            )
            abortActiveCapture()
        }

        // critical 不立即停会话：临界抖动时「一停就重启」会形成自激振荡，
        // 既降不了温又会把相机子系统拖进异常态。改为持续 critical 达阈值才释放硬件。
        updateThermalSuspension(shouldSuspend: !policy.allowsNewCapture)

        // 真正写回设备预览帧率（TR-4.7.1）；非拍摄状态也限制在 30 fps。
        // 充电且电量偏高时再降一档：边充边取景是升温最快的组合，等 thermalState 报警已偏晚。
        let baseFPS = policy.previewFPS ?? AppConfiguration.Thermal.idlePreviewFPS
        let chargingPenalty = ExternalPowerState.shared.isHighThermalLoadCondition
        sessionManager.applyPreviewFrameRateLimit(chargingPenalty ? min(baseFPS, 20) : baseFPS)

        switch policy.reason {
        case .thermalFair:
            // TR-4.7.1：仅 nominal→fair 时一次性提示。
            let alreadyShown = UserDefaults.standard.bool(forKey: Self.thermalFairHintKey)
            if previous == .nominal, !alreadyShown {
                degradationNote = L10n.text("capture.thermal.fair")
                UserDefaults.standard.set(true, forKey: Self.thermalFairHintKey)
            } else {
                degradationNote = nil
            }
        case .thermalSerious:
            degradationNote = L10n.text("capture.thermal.serious")
        case .thermalCritical:
            degradationNote = L10n.text("capture.thermal.critical")
        case .lowPowerMode:
            degradationNote = L10n.text("capture.lowPower")
        default:
            degradationNote = nil
        }
    }

    static func currentThermalLevel() -> ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }

    private func applyCapabilities(_ capabilities: DeviceFormatCapabilities) {
        let supported = ResolutionTierPolicy.selectable(
            from: capabilities.supportedResolutionTiers
        )
        guard !supported.isEmpty else {
            availableTiers = []
            tierFallbackNote = L10n.text("settings.tier.unavailable")
            return
        }

        availableTiers = supported
        guard let resolution = ResolutionTierPolicy.resolve(
            requested: resolutionTier,
            available: supported
        ) else {
            return
        }

        if resolution.didFallback {
            resolutionTier = resolution.tier
            let maxTier = supported.max { $0.megapixels < $1.megapixels } ?? resolution.tier
            tierFallbackNote = L10n.format("settings.tier.fallback", maxTier.rawValue)
            Logger.shared.info(
                "档位回退至 \(resolution.tier.rawValue)（当前镜头最高 \(maxTier.rawValue)）",
                category: "ui"
            )
        } else {
            resolutionTier = resolution.tier
            tierFallbackNote = nil
        }
    }

    private func applyPreviewExposureBias() {
        guard isCameraReady else { return }
        sessionManager.setPreviewExposureBias(evCompensation)
    }

    private static func storedEVCompensation() -> Double {
        let stored = UserDefaults.standard.object(forKey: evCompensationKey) as? Double
            ?? AppConfiguration.Exposure.evDefault
        return min(
            max(stored, AppConfiguration.Exposure.evRange.lowerBound),
            AppConfiguration.Exposure.evRange.upperBound
        )
    }

    private static func storedResolutionTier() -> AppConfiguration.ResolutionTier {
        guard let raw = UserDefaults.standard.string(forKey: resolutionTierKey),
              let tier = AppConfiguration.ResolutionTier(rawValue: raw),
              ResolutionTierPolicy.selectableTiers.contains(tier) else {
            return AppConfiguration.defaultResolutionTier
        }
        return tier
    }

    private static func storedTonePreset() -> TonePreset? {
        guard let raw = UserDefaults.standard.string(forKey: tonePresetKey), !raw.isEmpty else {
            return nil
        }
        return TonePreset(rawValue: raw)
    }

    /// 滤镜取向持久化读取；缺失或非法值回落到配置默认值。
    private static func storedFilterSelection() -> FilterKind {
        guard let raw = UserDefaults.standard.string(forKey: filterSelectionKey),
              let kind = FilterKind(rawValue: raw) else {
            return AppConfiguration.Filter.defaultSelection
        }
        return kind
    }

    /// 拍摄页时长显示（TR-3.3.9）。
    var durationDisplayText: String {
        isManualDurationEnabled
            ? L10n.format("duration.manualValue", manualDuration)
            : L10n.text("duration.auto")
    }

    private static func storedManualDurationEnabled() -> Bool {
        UserDefaults.standard.bool(forKey: manualDurationEnabledKey)
    }

    private static func storedManualDuration() -> Double {
        let stored = UserDefaults.standard.object(forKey: manualDurationKey) as? Double
            ?? 3.0
        return min(
            max(stored, AppConfiguration.Exposure.manualDurationClampSeconds.lowerBound),
            AppConfiguration.Exposure.manualDurationClampSeconds.upperBound
        )
    }

    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    /// NFR-5.2.16：按拍摄瞬间实际姿态写入方向；V1 仅竖屏。
    private static func exifOrientation() -> Int {
        switch UIDevice.current.orientation {
        case .portraitUpsideDown:
            return 8
        case .landscapeLeft:
            return 1
        case .landscapeRight:
            return 3
        default:
            return 6
        }
    }
}

extension CameraLens {
    /// 镜头按钮展示文案（数值符号，无需本地化）。
    var displayLabel: String {
        switch self {
        case .ultraWide: return "0.5×"
        case .wide: return "1×"
        case .telephoto: return "2×"
        case .front: return "1×"
        }
    }

    /// 写入 XMP 的镜头标识（TR-3.6.4）。
    var metadataIdentifier: String {
        switch self {
        case .ultraWide: return "ultraWide"
        case .wide: return "wide"
        case .telephoto: return "telephoto2x"
        case .front: return "front"
        }
    }
}
