import Foundation

/// 拍摄前存储预检（FR-2.5.3 / FR-2.5.4）。
public enum StoragePreflight {

    /// 预检要求：该档位单张预估体积 × 3（含中间缓冲与重试余量）。
    public static func requiredBytes(for tier: AppConfiguration.ResolutionTier) -> Int64 {
        let megabytes = AppConfiguration.Storage.estimatedSingleShotMegabytes(for: tier)
            * AppConfiguration.Storage.precheckVolumeFactor
        return Int64(megabytes * 1024 * 1024)
    }

    public static func hasSufficientSpace(
        for tier: AppConfiguration.ResolutionTier,
        availableBytes: Int64
    ) -> Bool {
        availableBytes >= requiredBytes(for: tier)
    }

    /// 设备可用的重要容量（系统可能回收的容量计入），取不到时返回 0。
    public static func availableBytes(
        at url: URL = URL(fileURLWithPath: NSHomeDirectory())
    ) -> Int64 {
        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage {
            return Int64(important)
        }
        if let capacity = values?.volumeAvailableCapacity {
            return Int64(capacity)
        }
        return 0
    }
}
