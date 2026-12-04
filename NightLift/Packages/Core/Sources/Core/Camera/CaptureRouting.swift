import Foundation

/// 采集通道路由（TR-3.2.1 / D-1）。
public enum CaptureChannel: String, Sendable, Equatable {
    /// 视频流逐帧采集，12MP 首选。
    case video
    /// photo output 串行采集，24MP 必须。
    case photo
    /// 单帧直出；48MP 专用，D-4 未决，V1 不启用。
    case photoSingle
}

/// 档位解析结果（FR-2.3.3）。
public struct TierResolution: Sendable, Equatable {
    /// 最终生效档位。
    public let tier: AppConfiguration.ResolutionTier
    /// 是否因当前镜头 format 不支持而发生回退。
    public let didFallback: Bool

    public init(tier: AppConfiguration.ResolutionTier, didFallback: Bool) {
        self.tier = tier
        self.didFallback = didFallback
    }
}

/// 分辨率档位策略。
public enum ResolutionTierPolicy {

    /// V1 可展示、可选择的档位。24MP / 48MP 均不开放（24MP 像素与内存压力过大，
    /// 48MP 依赖 D-4 决策）；枚举 case 保留给底层 format 选择与降级链使用。
    public static let selectableTiers: [AppConfiguration.ResolutionTier] = [
        .twelveMP
    ]

    /// 从 format 支持列表里过滤出 V1 可选档位。
    public static func selectable(
        from supported: [AppConfiguration.ResolutionTier]
    ) -> [AppConfiguration.ResolutionTier] {
        selectableTiers.filter { supported.contains($0) }
    }

    /// 按 FR-2.3.3 解析请求档位：可用则保持，否则回退到像素数最接近的可用档位。
    public static func resolve(
        requested: AppConfiguration.ResolutionTier,
        available: [AppConfiguration.ResolutionTier]
    ) -> TierResolution? {
        let candidates = selectable(from: available)
        guard !candidates.isEmpty else { return nil }
        if candidates.contains(requested) {
            return TierResolution(tier: requested, didFallback: false)
        }

        let requestedMP = requested.megapixels
        let nearest = candidates.min { lhs, rhs in
            abs(lhs.megapixels - requestedMP) < abs(rhs.megapixels - requestedMP)
        }
        guard let nearest else { return nil }
        return TierResolution(tier: nearest, didFallback: true)
    }
}

/// 档位 → 采集通道（TR-3.2.1）。
public enum CaptureChannelRouter {

    /// - Parameter videoSupportsTier: 当前 format 的视频通道是否能承载该档位像素量。
    public static func channel(
        for tier: AppConfiguration.ResolutionTier,
        videoSupportsTier: Bool
    ) -> CaptureChannel {
        switch tier {
        case .twelveMP:
            // D-1 默认选项 A；视频能力不足时退回 photo（选项 C 的保守实现）。
            return videoSupportsTier ? .video : .photo
        case .twentyFourMP:
            return .photo
        case .fortyEightMP:
            // D-4 未决，调用方不得在 V1 走到这里。
            return .photoSingle
        }
    }
}
