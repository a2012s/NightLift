import Foundation

/// 低内存时的合成模式（TR-4.5.2）。
public enum CompositionMode: String, Sendable, Equatable {
    /// rgba16Float 单累加器，全帧一次合成。
    case standard
    /// 累加器降为 rgba8Unorm，权重按帧数缩放避免溢出。
    case reducedPrecision
    /// 分两批合成，第一批归一化后作为第二批的参考。
    case segmented
    /// 回退 12MP 多帧合成，再上采样到目标档位。
    case fallback12MP
}

/// 需要向用户明示的画质降级（TR-4.5.2 第 2、3 步 / 2.5.2 结果级兜底）。
public enum QualityDegradation: String, Sendable, Equatable {
    case segmented
    case twelveMP
    /// 有效帧 1–2，环境过暗（2.5.2）。
    case insufficientFrames

    public var noteKey: String {
        switch self {
        case .segmented: return "quality.segmented"
        case .twelveMP: return "quality.twelveMP"
        case .insufficientFrames: return "quality.insufficientFrames"
        }
    }
}

/// 内存降级链决策（TR-4.5.2 / 4.5.1）。
public enum MemoryDegradationPolicy {

    /// 单帧 BGRA 字节数。
    public static func frameBytes(for tier: AppConfiguration.ResolutionTier) -> Int64 {
        let size = tier.pixelSize
        return Int64(size.width) * Int64(size.height) * 4
    }

    /// 工作区按预算扣掉累加器与单帧缓冲后的余量估算。
    private static func workspaceBytes(for tier: AppConfiguration.ResolutionTier) -> Int64 {
        let budget = Int64(AppConfiguration.Memory.peakBudgetMegabytes(for: tier)) * 1024 * 1024
        let reserved = Int64(AppConfiguration.Memory.accumulatorBytes(for: tier))
            + frameBytes(for: tier)
        return max(budget - reserved, 0)
    }

    /// 指定模式的估计峰值。
    public static func estimatedPeakBytes(
        mode: CompositionMode,
        tier: AppConfiguration.ResolutionTier
    ) -> Int64 {
        let accumulator = Int64(AppConfiguration.Memory.accumulatorBytes(for: tier))
        let frame = frameBytes(for: tier)
        let workspace = workspaceBytes(for: tier)

        switch mode {
        case .standard:
            return accumulator + frame + workspace
        case .reducedPrecision:
            return accumulator / 2 + frame + workspace
        case .segmented:
            // 8 位累加器 + 当前帧 + 第一批归一化检查点（BGRA，约为半精度一半）。
            return accumulator / 2 + frame + accumulator / 4 + workspace / 2
        case .fallback12MP:
            let fallbackTier = AppConfiguration.ResolutionTier.twelveMP
            return Int64(AppConfiguration.Memory.accumulatorBytes(for: fallbackTier))
                + frameBytes(for: fallbackTier)
                + workspaceBytes(for: fallbackTier)
        }
    }

    /// 按可用内存选择最先满足的降级档位。
    public static func mode(
        tier: AppConfiguration.ResolutionTier,
        availableBytes: Int64
    ) -> CompositionMode {
        let candidates: [CompositionMode] = [
            .standard,
            .reducedPrecision,
            .segmented,
            .fallback12MP
        ]
        for candidate in candidates {
            if availableBytes >= estimatedPeakBytes(mode: candidate, tier: tier) {
                return candidate
            }
        }
        // 可用内存低于全部估计值时仍以 12MP 回退，尽量完成拍摄。
        return .fallback12MP
    }

    public static func qualityDegradation(for mode: CompositionMode) -> QualityDegradation? {
        switch mode {
        case .segmented: return .segmented
        case .fallback12MP: return .twelveMP
        case .standard, .reducedPrecision: return nil
        }
    }
}
