import Foundation

/// 色相带（度，`[0, 360)`），用于「只给蓝天 / 绿植提饱和」（TR-3.5.31）。
public struct HueBand: Sendable, Equatable {
    public let centerDegrees: Double
    public let halfWidthDegrees: Double
    public let featherDegrees: Double

    public init(centerDegrees: Double, halfWidthDegrees: Double, featherDegrees: Double) {
        self.centerDegrees = centerDegrees
        self.halfWidthDegrees = halfWidthDegrees
        self.featherDegrees = featherDegrees
    }

    /// 蓝天。
    public static let sky = HueBand(
        centerDegrees: AppConfiguration.Filter.skyHueCenter,
        halfWidthDegrees: AppConfiguration.Filter.skyHueHalfWidth,
        featherDegrees: AppConfiguration.Filter.hueFeather
    )

    /// 绿植。
    public static let foliage = HueBand(
        centerDegrees: AppConfiguration.Filter.foliageHueCenter,
        halfWidthDegrees: AppConfiguration.Filter.foliageHueHalfWidth,
        featherDegrees: AppConfiguration.Filter.hueFeather
    )

    /// 计算权重：中心为 1，越过 `halfWidth` 后由 `feather` 线性降到 0。
    public func weight(forHueDegrees hue: Double) -> Double {
        var distance = abs(hue - centerDegrees)
        if distance > 180 {
            distance = 360 - distance
        }
        let inner = halfWidthDegrees
        let outer = halfWidthDegrees + featherDegrees
        if distance <= inner {
            return 1
        }
        if distance >= outer {
            return 0
        }
        return (outer - distance) / max(outer - inner, 1e-6)
    }
}

/// 人像滤镜配方（TR-3.5.29）。
///
/// 所有字段都是「满强度」值；实际生效强度由 `FilterStrengthProfile` 折算后
/// 通过 `scaled(by:)` 预处理，渲染层不再重复缩放。
public struct PortraitRecipe: Sendable, Equatable {
    /// 是否生成肤色掩码（关闭时磨皮 / 提亮 / 额外饱和全部失效）。
    public let skinMaskEnabled: Bool
    /// 细节回贴比例，越大越保留毛孔纹理。
    public let smoothingKeepDetail: Double
    /// base 层高斯半径，相对长边的比例。
    public let smoothingRadiusRatio: Double
    /// 掩码内提亮（EV）。
    public let faceLiftEV: Double
    /// 掩码内额外饱和。
    public let vibranceBoost: Double

    public init(
        skinMaskEnabled: Bool,
        smoothingKeepDetail: Double,
        smoothingRadiusRatio: Double,
        faceLiftEV: Double,
        vibranceBoost: Double
    ) {
        self.skinMaskEnabled = skinMaskEnabled
        self.smoothingKeepDetail = smoothingKeepDetail
        self.smoothingRadiusRatio = smoothingRadiusRatio
        self.faceLiftEV = faceLiftEV
        self.vibranceBoost = vibranceBoost
    }

    /// 全关。
    public static let off = PortraitRecipe(
        skinMaskEnabled: false,
        smoothingKeepDetail: 1,
        smoothingRadiusRatio: 0,
        faceLiftEV: 0,
        vibranceBoost: 0
    )

    /// 默认满强度（参数见 `AppConfiguration.Filter`）。
    public static let standard = PortraitRecipe(
        skinMaskEnabled: true,
        smoothingKeepDetail: AppConfiguration.Filter.portraitSmoothingKeepDetail,
        smoothingRadiusRatio: AppConfiguration.Filter.portraitSmoothingRadiusRatio,
        faceLiftEV: AppConfiguration.Filter.portraitFaceLiftEV,
        vibranceBoost: AppConfiguration.Filter.portraitVibranceBoost
    )

    public var isIdentity: Bool {
        !skinMaskEnabled || (faceLiftEV <= 0 && vibranceBoost <= 0 && smoothingRadiusRatio <= 0)
    }

    /// 按强度因子缩放。
    ///
    /// `keepDetail` 朝 1 收敛（越弱越保留细节），半径与增益线性缩放。
    public func scaled(by factor: Double) -> PortraitRecipe {
        let f = min(max(factor, 0), 1)
        guard skinMaskEnabled, f < 0.999 else {
            return f >= 0.999 ? self : .off
        }
        return PortraitRecipe(
            skinMaskEnabled: true,
            smoothingKeepDetail: smoothingKeepDetail + (1 - smoothingKeepDetail) * (1 - f),
            smoothingRadiusRatio: smoothingRadiusRatio * f,
            faceLiftEV: faceLiftEV * f,
            vibranceBoost: vibranceBoost * f
        )
    }
}

/// 风景滤镜配方（TR-3.5.30 / TR-3.5.31）。
public struct LandscapeRecipe: Sendable, Equatable {
    /// 双半径 USM 的中低频增益。
    public let clarityAmount: Double
    /// 大半径高斯半径，相对长边的比例。
    public let clarityRadiusRatio: Double
    /// 色相带内饱和增量。
    public let hueSaturationAmount: Double
    /// 目标色相带。
    public let hueBands: [HueBand]
    /// 暗角强度。
    public let vignetteIntensity: Double
    /// 暗角半径（相对短边）。
    public let vignetteRadius: Double
    /// 去雾强度（夜景默认 0）。
    public let dehazeAmount: Double

    public init(
        clarityAmount: Double,
        clarityRadiusRatio: Double,
        hueSaturationAmount: Double,
        hueBands: [HueBand],
        vignetteIntensity: Double,
        vignetteRadius: Double,
        dehazeAmount: Double
    ) {
        self.clarityAmount = clarityAmount
        self.clarityRadiusRatio = clarityRadiusRatio
        self.hueSaturationAmount = hueSaturationAmount
        self.hueBands = hueBands
        self.vignetteIntensity = vignetteIntensity
        self.vignetteRadius = vignetteRadius
        self.dehazeAmount = dehazeAmount
    }

    public static let off = LandscapeRecipe(
        clarityAmount: 0,
        clarityRadiusRatio: 0,
        hueSaturationAmount: 0,
        hueBands: [],
        vignetteIntensity: 0,
        vignetteRadius: 1,
        dehazeAmount: 0
    )

    public static let standard = LandscapeRecipe(
        clarityAmount: AppConfiguration.Filter.landscapeClarityAmount,
        clarityRadiusRatio: AppConfiguration.Filter.landscapeClarityRadiusRatio,
        hueSaturationAmount: AppConfiguration.Filter.landscapeHueSaturationAmount,
        hueBands: [.sky, .foliage],
        vignetteIntensity: AppConfiguration.Filter.landscapeVignetteIntensity,
        vignetteRadius: AppConfiguration.Filter.landscapeVignetteRadius,
        dehazeAmount: AppConfiguration.Filter.landscapeDehazeAmount
    )

    public var isIdentity: Bool {
        clarityAmount <= 0
            && hueSaturationAmount <= 0
            && vignetteIntensity <= 0
            && dehazeAmount <= 0
    }

    public func scaled(by factor: Double) -> LandscapeRecipe {
        let f = min(max(factor, 0), 1)
        guard f > 0 else { return .off }
        guard f < 0.999 else { return self }
        return LandscapeRecipe(
            clarityAmount: clarityAmount * f,
            clarityRadiusRatio: clarityRadiusRatio,
            hueSaturationAmount: hueSaturationAmount * f,
            hueBands: hueBands,
            vignetteIntensity: vignetteIntensity * f,
            vignetteRadius: vignetteRadius,
            dehazeAmount: dehazeAmount * f
        )
    }
}
