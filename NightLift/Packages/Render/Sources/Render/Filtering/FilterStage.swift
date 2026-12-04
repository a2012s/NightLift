import Core
import CoreImage

/// 滤镜总调度（TR-3.5.32）。
///
/// 分工是硬约束，改链路前先看 `OutputService.makeCGImage`：
/// - `apply(to:plan:)`         → gamma 之后、Vibrance / Sharpen 之前
/// - `applyVignette(to:plan:)` → Sharp 之后、`CIColorClamp` 与 `OrderedDither` 之前
///
/// 两段都必须在量化与抖动**之前**完成，否则抖动会被后续滤波抹平，
/// 且黑位/高光预算会失效。
public enum FilterStage {

    /// 人像 + 风景（通透 / 色相分离饱和）。
    public static func apply(to image: CIImage, plan: FilterPlan?) -> CIImage {
        guard let plan, plan.needsPortraitStage || plan.needsLandscapeStage else {
            return image
        }
        var output = image
        if plan.needsPortraitStage {
            output = PortraitFilterStage.apply(to: output, recipe: plan.portrait)
        }
        if plan.needsLandscapeStage {
            output = LandscapeFilterStage.apply(to: output, recipe: plan.landscape)
        }
        return output
    }

    /// 暗角。
    public static func applyVignette(to image: CIImage, plan: FilterPlan?) -> CIImage {
        guard let plan, plan.needsLandscapeStage else { return image }
        return LandscapeFilterStage.applyVignette(to: image, recipe: plan.landscape)
    }

    /// 运行时 kernel 是否可用；不可用时人像阶段自动降级为 no-op。
    public static var isSkinMaskAvailable: Bool { SkinMaskKernel.isAvailable }

    /// 色相掩码 kernel 是否可用。
    public static var isHueMaskAvailable: Bool { HueMaskKernel.isAvailable }
}
