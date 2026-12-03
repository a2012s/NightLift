import Core
import Foundation
import SwiftUI
import UIKit

/// 供电感知与热暂停治理。
///
/// 与主类分文件存放，避免 `CameraViewModel.swift` 触发文件/类型体量门禁；
/// 仍仅在主线程访问 `@Published` 状态。
extension CameraViewModel {

    /// 监听充电/电量，回写 `ExternalPowerState` 供 Capture 层降载。
    ///
    /// 充电与连拍叠加是整机与相机子系统升温最快的组合；`thermalState` 滞后，
    /// 等它报警时往往已进入被系统限流的区间，所以这里提前感知供电状态。
    func startPowerMonitoring() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshExternalPowerState()
        powerObservers = [
            NotificationCenter.default.addObserver(
                forName: UIDevice.batteryStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshExternalPowerState()
                    guard let self else { return }
                    self.updateLoadPolicy(
                        thermal: self.currentThermal,
                        lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled
                    )
                }
            },
            NotificationCenter.default.addObserver(
                forName: UIDevice.batteryLevelDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshExternalPowerState()
                }
            }
        ]
    }

    func refreshExternalPowerState() {
        let state = UIDevice.current.batteryState
        let connected = state == .charging || state == .full
        ExternalPowerState.shared.update(
            connected: connected,
            level: UIDevice.current.batteryLevel
        )
    }

    /// 热暂停/恢复的滞回控制。
    ///
    /// 旧实现在 `critical` 当帧就 `stopRunning`，热状态一回落 `serious` 又立刻重启。
    /// 系统热状态在会话停掉后会迅速回落，于是形成「停 2 s → 启 → 再 critical」的
    /// 高频启停回路，这是相机硬件被反复申请/释放、最终连系统相机都黑屏的主因。
    /// 这里两端都加迟滞：停要持续够久，恢复也要稳定够久。
    func updateThermalSuspension(shouldSuspend: Bool) {
        thermalSuspendTask?.cancel()
        thermalSuspendTask = nil

        if shouldSuspend {
            guard !isThermalSessionSuspended else { return }
            let delay = AppConfiguration.Thermal.criticalSuspendDelaySeconds
            thermalSuspendTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                // 计时期间已回落则不释放硬件，避免无谓的 stop/start。
                guard Self.currentThermalLevel() == .critical else { return }
                self.isThermalSessionSuspended = true
                self.sessionManager.setThermalSuspended(true)
            }
            return
        }

        guard isThermalSessionSuspended else { return }
        let delay = AppConfiguration.Thermal.thermalRecoveryStableSeconds
        thermalSuspendTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            guard Self.currentThermalLevel() != .critical else { return }
            self.isThermalSessionSuspended = false
            self.sessionManager.setThermalSuspended(false)
        }
    }

    /// 用户在降载/失败态点击「重试」时调用（不允许静默黑屏无出口）。
    func retrySession() {
        thermalSuspendTask?.cancel()
        thermalSuspendTask = nil
        isThermalSessionSuspended = false
        canRetrySession = false
        errorMessage = nil
        cameraStatusText = L10n.text("camera.preparing")
        if phase == .error {
            phase = .idle
        }
        sessionManager.retryAfterDegradation()
    }
}
