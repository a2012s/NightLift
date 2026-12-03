import AVFoundation
import Core
import Foundation

/// 采集会话生命周期与热治理：重启限频、中断/后台恢复、运行时错误自愈。
///
/// 与主类分文件存放，避免 `CaptureSessionManager.swift` 触发文件/类型体量门禁；
/// 方法仍只在 `sessionQueue` 上访问会话与设备。
extension CaptureSessionManager {

    /// 按重启冷却恢复会话（中断结束、回前台、热状态恢复、压力静默结束共用）。
    func startIfNeeded() {
        guard isConfigured, !isSuspended, !isThermalSuspended else { return }
        if session.isRunning {
            setState(.running)
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        // 压力静默期内绝不启动：高温高压下反复 startRunning 会连续申请硬件失败，
        // 最终把相机子系统一起拖到不可用（表现为系统相机也黑屏、只能重启设备）。
        if now < pressureQuietUntil {
            scheduleRestart(after: pressureQuietUntil - now)
            return
        }
        // 当前热状态仍是 critical 时不恢复，避免「刚停就重启」的自激振荡。
        if Self.currentThermalLevel() == .critical {
            // 保持可见的暂停态，由热监控在降温后驱动恢复；不允许静默黑屏。
            if !session.isRunning {
                setState(.suspended)
            }
            return
        }

        let elapsed = now - lastStartAt
        let interval = AppConfiguration.Thermal.sessionRestartCooldownSeconds
        guard elapsed >= interval else {
            scheduleRestart(after: interval - elapsed)
            return
        }
        performStartOnQueue()
    }

    /// 直接启动（预热路径使用）。启动失败不抛错，统一转成退避重试与可恢复降载态。
    func startNowOnQueue() {
        guard isConfigured, !isSuspended, !isThermalSuspended else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now >= pressureQuietUntil else {
            scheduleRestart(after: pressureQuietUntil - now)
            return
        }
        performStartOnQueue()
    }

    private func performStartOnQueue() {
        guard isConfigured, !isSuspended, !isThermalSuspended else { return }
        cancelPendingRestart()
        if !session.isRunning {
            session.startRunning()
            lastStartAt = CFAbsoluteTimeGetCurrent()
        }
        if session.isRunning {
            restartBackoffAttempts = 0
            setState(.running)
        } else {
            registerStartFailure(reason: "startRunning 未能进入运行状态")
        }
    }

    /// 启动失败：指数退避后再试；连续失败到上限后转入 degraded 可恢复态，不再无脑重启。
    private func registerStartFailure(reason: String) {
        restartBackoffAttempts += 1
        let maxAttempts = AppConfiguration.Thermal.runtimeErrorRecoveryLimit + 1
        let backoff = min(
            AppConfiguration.Thermal.sessionRestartBackoffBaseSeconds
                * pow(2, Double(restartBackoffAttempts - 1)),
            AppConfiguration.Thermal.sessionRestartBackoffMaxSeconds
        )
        Logger.shared.error(
            "采集会话启动失败（第 \(restartBackoffAttempts) 次）：\(reason)，\(Int(backoff)) s 后重试",
            category: "capture.session"
        )
        if restartBackoffAttempts >= maxAttempts {
            // 关键：不进入 failed 终态。failed 会让预览层永久黑屏且无恢复入口，
            // 用户只能反复杀进程重开，反而把相机硬件拖得更惨。
            setState(.degraded(reason))
            return
        }
        scheduleRestart(after: backoff)
    }

    /// 当前系统热状态（Core 侧不依赖 UIKit，直接用 ProcessInfo 映射）。
    static func currentThermalLevel() -> ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:
            return .nominal
        case .fair:
            return .fair
        case .serious:
            return .serious
        case .critical:
            return .critical
        @unknown default:
            return .nominal
        }
    }

    /// 用户点击「重试」时调用：清空退避计数与压力静默期后重新启动。
    public func retryAfterDegradation() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.restartBackoffAttempts = 0
            self.pressureQuietUntil = 0
            self.runtimeErrorTimestamps.removeAll()
            if self.isConfigured {
                self.startIfNeeded()
            } else {
                self.warmUpOnQueue()
            }
        }
    }

    /// 延迟重启，避免中断/失效后立即反复 startRunning 持续加热。
    private func scheduleRestart(after delay: TimeInterval) {
        guard pendingRestart == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRestart = nil
            self.startIfNeeded()
        }
        pendingRestart = item
        sessionQueue.asyncAfter(deadline: .now() + max(0, delay), execute: item)
    }

    func cancelPendingRestart() {
        pendingRestart?.cancel()
        pendingRestart = nil
    }

    /// 热状态 critical 时暂停会话，critical 解除后按重启冷却恢复（热治理）。
    public func setThermalSuspended(_ suspended: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.isThermalSuspended != suspended else { return }
            self.isThermalSuspended = suspended
            if suspended {
                self.cancelPendingRestart()
                if self.session.isRunning {
                    self.session.stopRunning()
                }
                self.setState(.suspended)
                Logger.shared.warning(
                    "热状态 critical，暂停采集会话",
                    category: "capture.session"
                )
            } else {
                Logger.shared.info(
                    "热状态缓解，按恢复冷却重新启动采集会话",
                    category: "capture.session"
                )
                // 恢复冷却：硬件停过之后再申请会加剧压力，这里把等待拉长到
                // criticalRecoveryCooldownSeconds，而不是中断恢复用的短冷却。
                let now = CFAbsoluteTimeGetCurrent()
                self.lastStartAt = now
                    - AppConfiguration.Thermal.sessionRestartCooldownSeconds
                    + AppConfiguration.Thermal.criticalRecoveryCooldownSeconds
                self.startIfNeeded()
            }
        }
    }

    func handleRuntimeError(_ description: String) {
        Logger.shared.error("采集会话运行时错误：\(description)", category: "capture.session")
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.cancelPendingRestart()
            if self.session.isRunning {
                self.session.stopRunning()
            }
            guard self.isConfigured else {
                self.setState(.degraded(description))
                return
            }
            // 后台/过热暂停期间不做自愈，等恢复流程统一重启。
            guard !self.isSuspended, !self.isThermalSuspended else {
                self.setState(.suspended)
                return
            }

            // 系统压力型错误（videoDeviceNotAvailableDueToSystemPressure 等）：
            // 相机模块正被系统限流，此时拆输入输出重建等于又一次重负载硬件申请，
            // 越修越坏。正确做法是静默一段时间，等压力过去再启动。
            if Self.isSystemPressureError(description) {
                self.pressureQuietUntil = CFAbsoluteTimeGetCurrent()
                    + AppConfiguration.Thermal.pressureCooldownSeconds
                self.restartBackoffAttempts = 0
                Logger.shared.warning(
                    "相机处于系统压力限流，静默 \(Int(AppConfiguration.Thermal.pressureCooldownSeconds)) s 后恢复",
                    category: "capture.session"
                )
                self.setState(.degraded(description))
                self.scheduleRestart(after: AppConfiguration.Thermal.pressureCooldownSeconds)
                return
            }

            guard self.canRecoverRuntimeError() else {
                Logger.shared.error(
                    "运行时错误自愈次数已用尽，转入可恢复降载态",
                    category: "capture.session"
                )
                // 不再进入 failed 终态：failed 没有恢复入口，只会把用户逼去反复杀进程。
                self.setState(.degraded(description))
                self.scheduleRestart(after: AppConfiguration.Thermal.sessionRestartBackoffMaxSeconds)
                return
            }
            self.runtimeErrorTimestamps.append(CFAbsoluteTimeGetCurrent())
            self.rebuildOnQueue()
        }
        emit(.runtimeError(description: description))
    }

    /// 是否为系统压力/过载类运行时错误（相机被系统限流，需静默而非重建）。
    private static func isSystemPressureError(_ description: String) -> Bool {
        let lowered = description.lowercased()
        return lowered.contains("systempressure")
            || lowered.contains("notavailable")
            || lowered.contains("pressure")
            || lowered.contains("overheat")
    }

    /// 60 s 内最多自愈 2 次，超出后进入 failed 终态，避免无限重启加热。
    private func canRecoverRuntimeError() -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        let window = AppConfiguration.Thermal.runtimeErrorWindowSeconds
        runtimeErrorTimestamps.removeAll { now - $0 > window }
        return runtimeErrorTimestamps.count < AppConfiguration.Thermal.runtimeErrorRecoveryLimit
    }

    /// 运行时错误自愈：拆除并重建输入输出后按冷却重启。
    private func rebuildOnQueue() {
        Logger.shared.warning("采集会话自愈：重建输入输出", category: "capture.session")
        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        for output in session.outputs {
            session.removeOutput(output)
        }
        session.commitConfiguration()
        currentDevice = nil
        currentInput = nil
        isConfigured = false
        stateLock.lock()
        _currentCapabilities = nil
        stateLock.unlock()

        do {
            let device = try configureSession()
            cacheCapabilities(for: device)
            // 重建后不立即 startRunning：刚失败过的硬件必须留出恢复间隔，
            // 否则会形成「失败 → 重建 → 立刻再失败」的高频循环。
            let backoff = min(
                AppConfiguration.Thermal.sessionRestartBackoffBaseSeconds
                    * pow(2, Double(max(0, restartBackoffAttempts))),
                AppConfiguration.Thermal.sessionRestartBackoffMaxSeconds
            )
            lastStartAt = CFAbsoluteTimeGetCurrent()
                - AppConfiguration.Thermal.sessionRestartCooldownSeconds
                + backoff
            scheduleRestart(after: backoff)
        } catch {
            // 重建失败不再是终态：转入可恢复降载态，UI 提示并提供重试入口。
            let reason = (error as? NightError)?.contextDescription ?? "\(error)"
            setState(.degraded(reason))
        }
    }

    /// 应用进入后台时由 App 层调用（TR-3.2.9）。
    public func handleEnterBackground() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isSuspended = true
            self.cancelPendingRestart()
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.setState(.suspended)
            Logger.shared.info("应用进入后台，释放采集会话", category: "capture.session")
        }
        scheduleDeepRelease(
            after: AppConfiguration.Thermal.backgroundReleaseDelaySeconds,
            preserveSuspended: true
        )
        emit(.enteredBackground)
    }

    /// 应用回到前台时由 App 层调用（TR-3.2.9 / TR-3.2.11）。
    public func handleEnterForeground() {
        cancelDeepRelease()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.isSuspended = false
            if self.isConfigured {
                if let device = self.currentDevice {
                    // 回到前台后重新探测（TR-3.2.9 / TR-3.2.11）。
                    self.cacheCapabilities(for: device)
                }
                self.startIfNeeded()
            } else {
                // 后台期间已彻底释放（或被系统回收），走完整预热重建。
                self.warmUpOnQueue()
            }
        }
        emit(.enteredForeground)
    }

    /// 非取景态停留过久时彻底摘除 input/output，把相机硬件交还系统。
    ///
    /// 只 `stopRunning` 仍保留会话对设备的所有权；若 App 被系统长时间挂起，
    /// 残留的占用会让**系统相机**也拿不到设备（黑屏、无法拍摄，只有重启能恢复）。
    /// 后台与暂停预览两条路径共用该延迟释放，回前台/返回拍摄页前取消即可。
    private func scheduleDeepRelease(after delay: TimeInterval, preserveSuspended: Bool) {
        backgroundReleaseWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Logger.shared.info(
                "非取景态停留超过 \(Int(delay)) s，彻底释放相机硬件",
                category: "capture.session"
            )
            self.releaseOnQueue()
            // releaseOnQueue 会清掉挂起标记；后台场景保持「后台」语义，回前台走重建。
            if preserveSuspended {
                self.isSuspended = true
            }
        }
        backgroundReleaseWorkItem = item
        sessionQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// 取消待执行的延迟深度释放。
    private func cancelDeepRelease() {
        backgroundReleaseWorkItem?.cancel()
        backgroundReleaseWorkItem = nil
    }

    /// 进入结果页/设置页等非取景界面时暂停取景，避免后台位置继续常驻取景发热（TR-4.7.5）。
    public func pausePreview() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.cancelPendingRestart()
            guard !self.isSuspended, !self.isThermalSuspended else { return }
            guard self.session.isRunning else { return }
            self.session.stopRunning()
            self.setState(.stopped)
            Logger.shared.info("非取景界面，暂停预览取景", category: "capture.session")
            // 停留过久仍未返回时，摘除输入输出交还硬件，避免会话长期占用设备。
            self.scheduleDeepRelease(
                after: AppConfiguration.Thermal.backgroundReleaseDelaySeconds,
                preserveSuspended: false
            )
        }
    }

    /// 从非取景界面返回拍摄页时恢复取景（走冷却/压力静默判定）。
    public func resumePreview() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.cancelDeepRelease()
            guard !self.isSuspended, !self.isThermalSuspended else { return }
            if self.isConfigured {
                self.startIfNeeded()
            } else {
                self.warmUpOnQueue()
            }
        }
    }
}
