import Foundation

/// 一次拍摄要跑的滤镜方案（TR-3.5.29 ~ TR-3.5.32）。
///
/// 渲染层只读这里，不再做任何场景判断或强度换算：`portrait` / `landscape`
/// 都是**已折算**的最终值。
public struct FilterPlan: Sendable, Equatable {
    public let kind: FilterKind
    public let flags: SceneFlags
    public let strength: FilterStrengthProfile
    public let portrait: PortraitRecipe
    public let landscape: LandscapeRecipe
    /// 具名风格配方（TR-3.5.33）。拍摄链路的场景取向滤镜为 `.off`，
    /// 只有「给已有照片加滤镜」的具名滤镜才带值。
    public let style: FilterStyle

    public init(
        kind: FilterKind,
        flags: SceneFlags,
        strength: FilterStrengthProfile,
        portrait: PortraitRecipe,
        landscape: LandscapeRecipe,
        style: FilterStyle = .off
    ) {
        self.kind = kind
        self.flags = flags
        self.strength = strength
        self.portrait = portrait
        self.landscape = landscape
        self.style = style
    }

    /// 全关。
    public static let none = FilterPlan(
        kind: .neutral,
        flags: .none,
        strength: .full,
        portrait: .off,
        landscape: .off
    )

    /// 人像阶段是否需要执行。
    public var needsPortraitStage: Bool { portrait.skinMaskEnabled && !portrait.isIdentity }

    /// 风景阶段是否需要执行。
    public var needsLandscapeStage: Bool { !landscape.isIdentity }

    /// 具名风格阶段是否需要执行。
    public var needsStyleStage: Bool { !style.isIdentity }
}

/// 由场景统计构造 `FilterPlan`（TR-3.5.29 ~ TR-3.5.32）。
public enum FilterPlanBuilder {

    public static func make(
        kind: FilterKind,
        signals: SceneSignals,
        iso: Double,
        effectiveFrameCount: Int
    ) -> FilterPlan {
        guard kind != .neutral else {
            return .none
        }

        let flags = SceneClassifier.flags(for: signals, selection: kind)
        let strength = FilterStrengthProfile.resolve(
            iso: iso,
            effectiveFrameCount: effectiveFrameCount,
            meanLuma: signals.meanLuma
        )

        let portrait: PortraitRecipe
        if kind.allowsPortrait && flags.isPortrait {
            portrait = PortraitRecipe.standard.scaled(by: strength.portraitScale)
        } else {
            portrait = .off
        }

        let landscape = makeLandscape(kind: kind, flags: flags, strength: strength)

        return FilterPlan(
            kind: kind,
            flags: flags,
            strength: strength,
            portrait: portrait,
            landscape: landscape
        )
    }

    /// 由具名滤镜构造方案（TR-3.5.33，给已有照片加滤镜用）。
    ///
    /// 具名滤镜是「成品配方」：风格强度由配方自己决定，不再乘场景强度档
    /// （场景档是给拍摄时的自动增强用的，套到具名滤镜上会把「富士蓝」的风格量削掉）。
    public static func make(preset: FilterPreset) -> FilterPlan {
        guard !preset.style.isIdentity else { return .none }
        return FilterPlan(
            kind: preset.category == .portrait ? .portrait : .landscape,
            flags: .none,
            strength: .full,
            portrait: preset.style.portrait,
            landscape: .off,
            style: preset.style
        )
    }

    private static func makeLandscape(
        kind: FilterKind,
        flags: SceneFlags,
        strength: FilterStrengthProfile
    ) -> LandscapeRecipe {
        guard kind.allowsLandscape else {
            return .off
        }
        // 人像场景不叠加通透与色相增益，否则脸部会被一起「拉厚」。
        guard !flags.isPortrait else {
            return LandscapeRecipe.off
        }

        let base = LandscapeRecipe.standard.scaled(by: strength.landscapeScale)
        let dehaze = base.dehazeAmount * strength.dehazeScale

        if flags.prefersLandscapeStyle {
            return LandscapeRecipe(
                clarityAmount: base.clarityAmount,
                clarityRadiusRatio: base.clarityRadiusRatio,
                hueSaturationAmount: base.hueSaturationAmount,
                hueBands: base.hueBands,
                vignetteIntensity: base.vignetteIntensity,
                vignetteRadius: base.vignetteRadius,
                dehazeAmount: dehaze
            )
        }

        // 夜景街景：不做通透与色相增益（会放大霓虹串色与暗部噪点），只留弱暗角。
        return LandscapeRecipe(
            clarityAmount: 0,
            clarityRadiusRatio: base.clarityRadiusRatio,
            hueSaturationAmount: 0,
            hueBands: base.hueBands,
            vignetteIntensity: base.vignetteIntensity
                * AppConfiguration.Filter.nightVignetteScale,
            vignetteRadius: base.vignetteRadius,
            dehazeAmount: 0
        )
    }
}
