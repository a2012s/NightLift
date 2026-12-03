import AVFoundation
import Core
import Foundation

/// 相机子系统压力治理：`AVCaptureDevice.systemPressureState` 与后台深度释放。
///
/// 与主类分文件存放，避免 `CaptureSessionManager.swift` 触发文件体量门禁；
/// 方法仍只在 `sessionQueue` 上访问会话与设备。
extension CaptureSessionManager {

    /// 监听相机模块自身的系统压力状态。
    ///
    /// `thermalState` 反映整机温度，滞后且与相机是否被限流不同步；真正让系统相机
    /// 一起黑屏的是相机子系统进入 pressure critical/shutdown。这里直接跟随该信号降载。
    func observeSystemPressure(of device: AVCaptureDevice) {
        systemPressureObservation = device.observe(
            \.systemPressureState,
            options: [.new]
        ) { [weak self] _, change in
            guard let state = change.newValue else { return }
            self?.handleSystemPressureChange(state)
        }
    }

    /// 相机系统压力变化：critical 立即停采，shutdown 彻底释放硬件。
    func handleSystemPressureChange(_ state: AVCaptureDevice.SystemPressureState) {
        let level = state.level
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let quietUntil = CFAbsoluteTimeGetCurrent()
                + AppConfiguration.Thermal.pressureCooldownSeconds
            switch level {
            case .shutdown:
                Logger.shared.error(
                    "相机系统压力 shutdown，立即释放采集会话",
                    category: "capture.session"
                )
                self.pressureQuietUntil = quietUntil
                self.releaseOnQueue()
                self.setState(.degraded(CaptureSessionState.degradedReasonPressureShutdown))
            case .critical:
                Logger.shared.warning(
                    "相机系统压力 critical，暂停采集并静默 \(Int(AppConfiguration.Thermal.pressureCooldownSeconds)) s",
                    category: "capture.session"
                )
                self.pressureQuietUntil = quietUntil
                self.cancelPendingRestart()
                if self.session.isRunning {
                    self.session.stopRunning()
                }
                self.setState(.degraded("systemPressureCritical"))
            default:
                break
            }
        }
    }

    func previewFrameRateLimitValue() -> Double? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _previewFrameRateLimit
    }

    func applyFrameRateLimit(to device: AVCaptureDevice, fps: Double?) {
        guard let duration = frameDuration(for: device, fps: fps) else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            relaxFrameRateCeiling(for: device)
            device.activeVideoMinFrameDuration = duration
        } catch {
            Logger.shared.warning(
                "应用预览帧率失败：\(error.localizedDescription)",
                category: "capture.session"
            )
        }
    }

    /// 放宽最慢帧时长（`activeVideoMaxFrameDuration`），把「高温自行降帧」的能力还给系统。
    ///
    /// 旧实现把 min/max 同时锁成同一帧率，等于禁止硬件降帧自保：温度越高越降不下来，
    /// 是「越治越热」的直接原因。这里只限制最快帧率（上限），不设下限。
    /// 必须在 `lockForConfiguration()` 内调用。
    func relaxFrameRateCeiling(for device: AVCaptureDevice) {
        guard let range = device.activeFormat.videoSupportedFrameRateRanges.first else { return }
        let slowest = range.maxFrameDuration
        guard slowest.isValid, slowest.seconds > 0 else { return }
        // 先放宽上限再收紧下限，避免出现 min > max 的非法中间态。
        if device.activeVideoMaxFrameDuration != slowest {
            device.activeVideoMaxFrameDuration = slowest
        }
    }

    func frameDuration(for device: AVCaptureDevice, fps: Double?) -> CMTime? {
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard let range = ranges.first else { return nil }
        guard let fps, fps > 0 else {
            return range.minFrameDuration
        }
        let requested = CMTime(
            value: 1,
            timescale: CMTimeScale(max(1, fps.rounded()))
        )
        return CMTimeMaximum(range.minFrameDuration, CMTimeMinimum(requested, range.maxFrameDuration))
    }

    /// 创建视频流帧源（12MP 首选通道，TR-3.2.1）。
}
