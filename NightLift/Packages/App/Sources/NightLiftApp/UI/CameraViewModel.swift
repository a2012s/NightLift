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

    @Published private(set) var phase: CapturePhase = .idle
    @Published private(set) var lens: CameraLens = .wide
    @Published private(set) var resolutionTier: AppConfiguration.ResolutionTier
    @Published private(set) var availableTiers: [AppConfiguration.ResolutionTier] =
        ResolutionTierPolicy.selectableTiers
    /// FR-2.3.3：档位回退时在设置项下方展示的一行说明。
    @Published private(set) var tierFallbackNote: String?
    @Published var isSettingsPresented = false
    @Published var isDurationPickerPresented = false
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
    @Published var isGridVisible = true
    @Published private(set) var progress = CaptureProgress()
    @Published private(set) var isStable = false
    @Published private(set) var resultImage: UIImage?
    @Published private(set) var resultSaveState: ResultSaveState = .idle
    @Published private(set) var resultError: NightError?
    @Published private(set) var isResultCopied = false
    @Published private(set) var errorMessage: String?

    private var outputPhoto: OutputPhoto?
    private var resultSessionID = UUID()

    // MARK: - 相机就绪与镜头切换

    @Published private(set) var isCameraReady = false
    @Published private(set) var cameraStatusText: String?
    @Published private(set) var isSwitchingCamera = false
    @Published private(set) var transitionSnapshot: UIImage?
    /// 热状态 / 低电量降级约束（4.7 / 5.2.4）。
    @Published private(set) var loadPolicy: CaptureLoadPolicy = .normal
    /// 降级明示文案（NFR-5.2.11）。
    @Published private(set) var degradationNote: String?
    @Published private(set) var resultQualityNote: String?

    private var currentThermal: ThermalLevel = .nominal

    /// 当前进行中的采集任务，供过热/退出时主动取消。
    private var captureTask: Task<Void, Never>?
    /// 进程终止通知观察者。
    private var terminateObserver: AnyObject?

    private static let evCompensationKey = "nightlift.evCompensation"
    private static let resolutionTierKey = "nightlift.resolutionTier"
    private static let tonePresetKey = "nightlift.forcedTonePreset"
    private static let thermalFairHintKey = "nightlift.thermalFairHintShown"
    private static let manualDurationEnabledKey = "nightlift.manualDurationEnabled"
    private static let manualDurationKey = "nightlift.manualDuration"

    /// 运行时权限被撤销等异常时通知上层重新检查权限（FR-2.6.2）。
    private let onPermissionInvalidated: @MainActor () -> Void

    // MARK: - 生命周期

    init(
        permissionGate: PermissionGate,
        onPermissionInvalidated: @escaping @MainActor () -> Void = {}
    ) {
        self.onPermissionInvalidated = onPermissionInvalidated
        self.resolutionTier = Self.storedResolutionTier()
        self.forcedTonePreset = Self.storedTonePreset()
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
    }

    // MARK: - 控件可用性（TR-3.7.6）

    var isControlsEnabled: Bool {
        phase == .idle
            && isCameraReady
            && !isSwitchingCamera
            && loadPolicy.allowsNewCapture
            && capturePipeline.isReady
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
        let availableBytes = StoragePreflight.availableBytes()
        guard StoragePreflight.hasSufficientSpace(
            for: resolutionTier,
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
            tier: resolutionTier,
            userEV: evCompensation,
            isStable: isStable,
            lensIdentifier: lens.metadataIdentifier,
            forcedTonePreset: forcedTonePreset,
            frameCapScale: loadPolicy.frameCapScale,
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
                presentResult(
                    outcome.photo,
                    qualityNote: outcome.qualityDegradation.map { L10n.text($0.noteKey) }
                )
            } catch let error as NightError {
                if case .compositionTimeout = error {
                    diagnostics.recordTimeout()
                }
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

    /// 档位切换（FR-2.3.3）。仅接受当前镜头可用的 12MP / 24MP。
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
        sessionManager.releaseSession()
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
        case .suspended, .stopped:
            isCameraReady = false
            cameraStatusText = nil
            motionMonitor.stop()
        case .failed(let error):
            isCameraReady = false
            cameraStatusText = nil
            errorMessage = L10n.text(error.userMessageKey)
            motionMonitor.stop()
            if error.failureState == .error {
                phase = .error
            }
        }
    }

    private func handleSessionEvent(_ event: CaptureSessionEvent) {
        switch event {
        case .interrupted(let reason):
            cameraStatusText = reason
        case .runtimeError(let description):
            Logger.shared.error("会话运行时错误：\(description)", category: "ui")
            errorMessage = L10n.text("error.session.interrupted")
            // 运行中权限被撤销时，交由上层重新校验并切换到引导页（FR-2.6.2）。
            onPermissionInvalidated()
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

    private func updateLoadPolicy(thermal: ThermalLevel, lowPower: Bool) {
        let previous = currentThermal
        currentThermal = thermal
        diagnostics.recordThermal(thermal.rawValue)
        let policy = PerformanceDegradationPolicy.policy(
            thermal: thermal,
            lowPower: lowPower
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

        // 真正写回设备预览帧率，而不只是展示提示（TR-4.7.1）。
        sessionManager.applyPreviewFrameRateLimit(policy.previewFPS)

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

    private static func currentThermalLevel() -> ThermalLevel {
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
