import Foundation

/// 统一错误体系（PRD TR-3.8.1 ~ TR-3.8.2a）。
///
/// - 每个 case 至少携带一项可定位上下文，禁止无信息抛出（TR-3.8.2）。
/// - 用户可见文案不在代码内硬编码，只暴露 `userMessageKey`，由 App 层从
///   `Localizable.strings` 解析（NFR-5.2.18）。
/// - `failureState` / `recovery` 对应 FR-2.4.1 状态机与 3.8.1a 对照表，
///   供状态机决定失败后停留在哪个状态、是否允许重试。
public enum NightError: Error, Equatable, Sendable {

    // MARK: 会话（3.8.1）

    case sessionStartFailed(reason: String)
    case sessionInterrupted
    case sessionRuntimeError(description: String)
    case deviceUnavailable

    // MARK: 计划（3.8.1）

    case planParameterOutOfRange(detail: String)
    case unsupportedResolution(
        requested: AppConfiguration.ResolutionTier,
        fallback: AppConfiguration.ResolutionTier?
    )

    // MARK: 采集（3.8.1）

    case frameFormatUnconvertible
    case insufficientFrames(accepted: Int, planned: Int)
    case insufficientStorage(requiredBytes: Int64, availableBytes: Int64)

    // MARK: 对齐（3.8.1）

    case alignmentFailed(validFrameCount: Int)
    case insufficientValidFrames(valid: Int, required: Int)

    // MARK: 合成（3.8.1）

    case gpuPipelineCreationFailed(reason: String)
    case outOfMemory(stage: String)
    case compositionTimeout(elapsedSeconds: Double, limitSeconds: Double)

    // MARK: 输出（3.8.1）

    case renderFailed(reason: String)
    case encodingFailed(reason: String)
    case photoLibraryPermissionDenied
    case photoLibraryWriteFailed(reason: String)
}

extension NightError {

    /// 错误域，对应 3.8.1 的分组。
    public enum Domain: String, Sendable, CaseIterable {
        case session
        case plan
        case capture
        case alignment
        case composition
        case output
    }

    /// 失败后应停留的状态（3.8.1a「所处状态」列）。
    public enum FailureState: String, Sendable, CaseIterable {
        case idle
        case error
        case result
    }

    /// 恢复动作（3.8.1a「可重试」列）。
    public enum RecoveryAction: String, Sendable, CaseIterable {
        /// 用户可立即重试。
        case retry
        /// 自动回退到可用档位，不打断拍摄。
        case automaticFallback
        /// 引导用户前往系统设置。
        case openSettings
        /// 需要重启 App。
        case restartApp
        /// 等待系统恢复（如相机被其他应用占用）。
        case waitForRecovery
        /// 无法恢复。
        case none
    }

    public var domain: Domain {
        switch self {
        case .sessionStartFailed, .sessionInterrupted, .sessionRuntimeError, .deviceUnavailable:
            return .session
        case .planParameterOutOfRange, .unsupportedResolution:
            return .plan
        case .frameFormatUnconvertible, .insufficientFrames, .insufficientStorage:
            return .capture
        case .alignmentFailed, .insufficientValidFrames:
            return .alignment
        case .gpuPipelineCreationFailed, .outOfMemory, .compositionTimeout:
            return .composition
        case .renderFailed, .encodingFailed, .photoLibraryPermissionDenied, .photoLibraryWriteFailed:
            return .output
        }
    }

    /// 用户可见文案的本地化 key（对应 3.8.1a 对照表）。
    public var userMessageKey: String {
        switch self {
        case .sessionStartFailed:
            return "error.session.startFailed"
        case .sessionInterrupted, .sessionRuntimeError:
            return "error.session.interrupted"
        case .deviceUnavailable:
            return "error.session.deviceUnavailable"
        case .planParameterOutOfRange, .unsupportedResolution:
            return "error.plan.unsupportedResolution"
        case .frameFormatUnconvertible:
            return "error.capture.format"
        case .insufficientFrames:
            // 2.5.2：有效帧 = 0 时中止并提示「未能获取有效画面」；
            // 1–2 帧走结果级兜底提示，不经过该错误。
            return "error.capture.noValidFrames"
        case .insufficientStorage:
            return "error.storage.insufficient"
        case .alignmentFailed, .insufficientValidFrames:
            return "error.alignment.failed"
        case .gpuPipelineCreationFailed:
            return "error.composition.gpu"
        case .outOfMemory:
            return "error.composition.memory"
        case .compositionTimeout:
            return "error.composition.timeout"
        case .renderFailed, .encodingFailed:
            return "error.output.render"
        case .photoLibraryPermissionDenied:
            return "error.output.photoPermission"
        case .photoLibraryWriteFailed:
            return "error.output.write"
        }
    }

    /// 失败后停留的状态（3.8.1a）。
    public var failureState: FailureState {
        switch self {
        case .sessionInterrupted, .planParameterOutOfRange, .unsupportedResolution, .insufficientFrames,
             .insufficientStorage:
            return .idle
        case .photoLibraryPermissionDenied, .photoLibraryWriteFailed:
            return .result
        default:
            return .error
        }
    }

    /// 恢复动作（3.8.1a）。
    public var recovery: RecoveryAction {
        switch self {
        case .sessionInterrupted:
            return .waitForRecovery
        case .deviceUnavailable:
            return .none
        case .planParameterOutOfRange, .unsupportedResolution:
            return .automaticFallback
        case .gpuPipelineCreationFailed:
            return .restartApp
        case .photoLibraryPermissionDenied:
            return .openSettings
        default:
            return .retry
        }
    }

    /// 供日志使用的上下文摘要；不得包含图像、路径、位置或设备标识（TR-3.8.2a / TR-3.8.4）。
    public var contextDescription: String {
        switch self {
        case .sessionStartFailed(let reason):
            return "reason=\(reason)"
        case .sessionInterrupted:
            return "interrupted"
        case .sessionRuntimeError(let description):
            return "description=\(description)"
        case .deviceUnavailable:
            return "noCameraDevice"
        case .planParameterOutOfRange(let detail):
            return "detail=\(detail)"
        case .unsupportedResolution(let requested, let fallback):
            return "requested=\(requested.rawValue),fallback=\(fallback?.rawValue ?? "none")"
        case .frameFormatUnconvertible:
            return "pixelFormatUnsupported"
        case .insufficientFrames(let accepted, let planned):
            return "accepted=\(accepted),planned=\(planned)"
        case .insufficientStorage(let required, let available):
            return "required=\(required),available=\(available)"
        case .alignmentFailed(let validFrameCount):
            return "validFrames=\(validFrameCount)"
        case .insufficientValidFrames(let valid, let required):
            return "valid=\(valid),required=\(required)"
        case .gpuPipelineCreationFailed(let reason):
            return "reason=\(reason)"
        case .outOfMemory(let stage):
            return "stage=\(stage)"
        case .compositionTimeout(let elapsed, let limit):
            return "elapsed=\(elapsed),limit=\(limit)"
        case .renderFailed(let reason):
            return "reason=\(reason)"
        case .encodingFailed(let reason):
            return "reason=\(reason)"
        case .photoLibraryPermissionDenied:
            return "permissionDenied"
        case .photoLibraryWriteFailed(let reason):
            return "reason=\(reason)"
        }
    }
}
