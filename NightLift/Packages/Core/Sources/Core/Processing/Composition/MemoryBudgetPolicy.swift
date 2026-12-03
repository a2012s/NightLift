import Foundation

/// 24MP 内存超预算时的降级链（TR-4.5.2）。
public enum MemoryDegradationStep: String, Sendable, CaseIterable {
    /// 第 1 步：降低合并中间表示精度。
    case reduceIntermediatePrecision
    /// 第 2 步：分段合成，画质略有下降。
    case segmentedComposition
    /// 第 3 步：回退 12MP 多帧合成 + 高质量上采样。
    case fallbackToTwelveMPUpscale
}

/// 分档内存预算与降级顺序（4.5.1 / 4.5.2）。
public enum MemoryBudgetPolicy {

    /// 实测峰值是否在档位预算内。
    public static func isWithinBudget(
        tier: AppConfiguration.ResolutionTier,
        measuredPeakMegabytes: Int
    ) -> Bool {
        measuredPeakMegabytes <= AppConfiguration.Memory.peakBudgetMegabytes(for: tier)
    }

    /// 给定已执行的降级步骤，返回下一步；预算内返回 nil。
    public static func nextStep(
        tier: AppConfiguration.ResolutionTier,
        measuredPeakMegabytes: Int,
        completedSteps: [MemoryDegradationStep] = []
    ) -> MemoryDegradationStep? {
        guard !isWithinBudget(tier: tier, measuredPeakMegabytes: measuredPeakMegabytes) else {
            return nil
        }
        guard tier == .twentyFourMP else { return nil }
        return MemoryDegradationStep.allCases.first { !completedSteps.contains($0) }
    }
}
