import Foundation

/// 低内存时的合成模式（TR-4.5.2）。
public enum CompositionMode: String, Sendable, Equatable {
    /// rgba16Float 单累加器，全帧一次合成。
    case standard
    /// 累加器降为 rgba8Unorm，权重按帧数缩放避免溢出。
    case reducedPrecision
    /// 回退 12MP 多帧合成，再上采样到目标档位。
    ///
    /// 注：TR-4.5.2 原有的「分段合成」已移除。分段检查点必须用
    /// rgba16Float（24MP 约 196MB / 12MP 约 98MB），重算后 24MP 峰值
    /// 约 610MB、12MP 约 345MB，均超过分档预算；若未来重启该路径，
    /// 必须同时降 12MP 并重新校准预算，不得使用 8 位检查点。
    case fallback12MP
}

/// 需要向用户明示的画质降级（TR-4.5.2 / 2.5.2 结果级兜底）。
public enum QualityDegradation: String, Sendable, Equatable {
    case twelveMP
    /// 有效帧 1–2，环境过暗（2.5.2）。
    case insufficientFrames
    /// 处理超时，但已用有效帧降级出片（P1-1）。
    case processingTimeout

    public var noteKey: String {
        switch self {
        case .twelveMP: return "quality.twelveMP"
        case .insufficientFrames: return "quality.insufficientFrames"
        case .processingTimeout: return "quality.processingTimeout"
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

    /// 工作区口径按 PRD 4.5.1 固定值，不再用预算余额反推。
    private static func workspaceBytes(for tier: AppConfiguration.ResolutionTier) -> Int64 {
        let megabytes: Int
        switch tier {
        case .twelveMP: megabytes = 100
        case .twentyFourMP, .fortyEightMP: megabytes = 120
        }
        return Int64(megabytes) * 1024 * 1024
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
        // 分段合成已从降级链移除：rgba16Float 检查点下 24MP 约 610MB、
        // 12MP 约 345MB，均超分档预算，因此只保留降精度与 12MP 回退。
        var candidates: [CompositionMode] = [.standard, .reducedPrecision]
        if tier != .twelveMP {
            candidates.append(.fallback12MP)
        }
        for candidate in candidates {
            if availableBytes >= estimatedPeakBytes(mode: candidate, tier: tier) {
                return candidate
            }
        }
        // 12MP 已无更低分辨率可退，仍以低精度尽力完成；其他档位退 12MP。
        return tier == .twelveMP ? .reducedPrecision : .fallback12MP
    }

    public static func qualityDegradation(for mode: CompositionMode) -> QualityDegradation? {
        switch mode {
        case .fallback12MP: return .twelveMP
        case .standard, .reducedPrecision: return nil
        }
    }
}
