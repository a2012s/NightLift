import Core
import CoreImage

/// 滤镜总调度（TR-3.5.32 / TR-3.5.33）。
///
/// 分工是硬约束，改链路前先看 `OutputService.makeCGImage`：
/// - `apply(to:plan:)`         → gamma 之后、Vibrance / Sharpen 之前
/// - `applyVignette(to:plan:)` → Sharp 之后、`CIColorClamp` 与 `OrderedDither` 之前
///
/// 两段都必须在量化与抖动**之前**完成，否则抖动会被后续滤波抹平，
/// 且黑位/高光预算会失效。
///
/// 阶段顺序（具名滤镜与场景取向滤镜共用同一条链）：
/// 1. 人像磨皮（肤色掩码内）——先做，避免磨皮把风格调色又抹一遍；
/// 2. 具名风格（白平衡 → 影调曲线 → 饱和度 → clarity → 色相带）；
/// 3. 风景通透 / 色相分离饱和（拍摄链路）；
/// 4. 暗角（锐化之后）。
public enum FilterStage {

    /// 人像磨皮 + 具名风格 + 风景通透。
    public static func apply(to image: CIImage, plan: FilterPlan?) -> CIImage {
        guard let plan,
              plan.needsPortraitStage || plan.needsStyleStage || plan.needsLandscapeStage
        else {
            return image
        }
        var output = image
        if plan.needsPortraitStage {
            output = PortraitFilterStage.apply(to: output, recipe: plan.portrait)
        }
        if plan.needsStyleStage {
            output = StyleFilterStage.apply(to: output, style: plan.style)
        }
        if plan.needsLandscapeStage {
            output = LandscapeFilterStage.apply(to: output, recipe: plan.landscape)
        }
        return output
    }

    /// 暗角。
    public static func applyVignette(to image: CIImage, plan: FilterPlan?) -> CIImage {
        guard let plan else { return image }
        var output = image
        if plan.needsStyleStage {
            output = StyleFilterStage.applyVignette(to: output, style: plan.style)
        }
        if plan.needsLandscapeStage {
            output = LandscapeFilterStage.applyVignette(to: output, recipe: plan.landscape)
        }
        return output
    }

    /// 运行时 kernel 是否可用；不可用时人像阶段自动降级为 no-op。
    public static var isSkinMaskAvailable: Bool { SkinMaskKernel.isAvailable }

    /// 色相掩码 kernel 是否可用。
    public static var isHueMaskAvailable: Bool { HueMaskKernel.isAvailable }
}
