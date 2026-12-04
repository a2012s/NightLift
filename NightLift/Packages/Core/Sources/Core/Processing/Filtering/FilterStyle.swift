import Foundation

/// 一条**风格化滤镜**的色调节点（人像 / 风景共用，见 TR-3.5.33）。
///
/// 与 `PortraitRecipe` / `LandscapeRecipe` 的分工：
/// - 那两个描述的是「场景取向」的通用增强（磨皮、通透、蓝天饱和），
///   只关心「这张照片该怎么修」；
/// - `FilterStyle` 描述的是一条**具名风格的成品配方**（富士蓝 / 粉奶油 / 桂花香…），
///   关心的是「这张照片该长成什么样」，因此必须能独立决定亮度、白平衡、影调、
///   色彩与局部色相，而不是只做增强。
///
/// 所有字段都是「满强度」值；实际强度由 `scaled(by:)` 折算，渲染层不再二次缩放。
/// 影调部分（`contrast` / `brightness` / `shadowLift` / `highlightRecovery` / `fade`）
/// 全部收在 `toneMapped(_:)` 一个传递函数里算，Core 就能验收曲线形状，
/// 不必等到渲染层看图——这是「做得像」能被回归测试守住的前提。
public struct FilterStyle: Sendable, Equatable {

    /// 色相带微调：只动某个色相范围（蓝天、绿植、肤色、花色…）。
    ///
    /// 与 `LandscapeRecipe.hueBands` 的区别是可以同时带**色相旋转**与**亮度增量**，
    /// 这样才能做出「富士蓝把天往青里推」「桂花香把黄叶往金里推」这类风格位移。
    public struct HueAdjustment: Sendable, Equatable {
        /// 色相中心（度，`[0, 360)`）。
        public let centerDegrees: Double
        /// 半宽（度）：带内权重为 1。
        public let halfWidthDegrees: Double
        /// 羽化宽度（度）：`halfWidth … halfWidth + feather` 线性降到 0。
        public let featherDegrees: Double
        /// 带内饱和增量（`-1…1`）。
        public let saturation: Double
        /// 带内亮度增量（`-1…1`，乘性）。
        public let brightness: Double
        /// 带内色相旋转（度，正为顺时针）。
        public let hueShiftDegrees: Double

        public init(
            centerDegrees: Double,
            halfWidthDegrees: Double,
            featherDegrees: Double = 15,
            saturation: Double = 0,
            brightness: Double = 0,
            hueShiftDegrees: Double = 0
        ) {
            self.centerDegrees = centerDegrees
            self.halfWidthDegrees = halfWidthDegrees
            self.featherDegrees = featherDegrees
            self.saturation = saturation
            self.brightness = brightness
            self.hueShiftDegrees = hueShiftDegrees
        }

        /// 该带是否有可见效果。
        public var isIdentity: Bool {
            abs(saturation) <= 1e-6 && abs(brightness) <= 1e-6 && abs(hueShiftDegrees) <= 1e-6
        }

        /// 折算成人像/风景阶段已经在用的色相带类型，复用同一套掩码 kernel。
        public var hueBand: HueBand {
            HueBand(
                centerDegrees: centerDegrees,
                halfWidthDegrees: halfWidthDegrees,
                featherDegrees: featherDegrees
            )
        }

        public func scaled(by factor: Double) -> HueAdjustment {
            let f = min(max(factor, 0), 1)
            return HueAdjustment(
                centerDegrees: centerDegrees,
                halfWidthDegrees: halfWidthDegrees,
                featherDegrees: featherDegrees,
                saturation: saturation * f,
                brightness: brightness * f,
                hueShiftDegrees: hueShiftDegrees * f
            )
        }
    }

    // MARK: - 影调（收在 toneMapped 里）

    /// 曝光（EV）。先于曲线执行，改变的是整张的亮度锚点。
    public let exposureEV: Double
    /// 对比度（`-1…1`）：绕 0.5 中灰拉开 S 曲线，两端不动。
    public let contrast: Double
    /// 中间调偏移（`-1…1`），只抬/压中调，端点不动。
    public let brightness: Double
    /// 暗部提亮（`0…1`）。
    public let shadowLift: Double
    /// 高光回收（`0…1`）。
    public let highlightRecovery: Double
    /// 黑位抬起（`0…0.3`）：胶片 / 奶油 / 灰调的关键手感。
    public let fade: Double

    // MARK: - 色彩

    /// 全局饱和（`-1…1`）。
    public let saturation: Double
    /// 轻饱和（`-1…1`）：优先提未饱和区域，避免肤色与霓虹先炸。
    public let vibrance: Double
    /// 色温（`-1…1`，正为暖）。
    public let temperature: Double
    /// 色调（`-1…1`，正为品红，负为绿）。
    public let tint: Double

    // MARK: - 质感

    /// 中低频局部对比（clarity）。
    public let clarity: Double
    /// Clarity 大半径（相对长边）。
    public let clarityRadiusRatio: Double
    /// 暗角强度。
    public let vignetteIntensity: Double
    /// 暗角半径（相对短边）。
    public let vignetteRadius: Double

    // MARK: - 局部

    /// 色相带微调。
    public let hueAdjustments: [HueAdjustment]
    /// 肤色掩码内的磨皮 / 提亮 / 饱和（风景配方为 `.off`）。
    public let portrait: PortraitRecipe

    public init(
        exposureEV: Double = 0,
        contrast: Double = 0,
        brightness: Double = 0,
        shadowLift: Double = 0,
        highlightRecovery: Double = 0,
        fade: Double = 0,
        saturation: Double = 0,
        vibrance: Double = 0,
        temperature: Double = 0,
        tint: Double = 0,
        clarity: Double = 0,
        clarityRadiusRatio: Double = AppConfiguration.Filter.landscapeClarityRadiusRatio,
        vignetteIntensity: Double = 0,
        vignetteRadius: Double = AppConfiguration.Filter.landscapeVignetteRadius,
        hueAdjustments: [HueAdjustment] = [],
        portrait: PortraitRecipe = .off
    ) {
        self.exposureEV = exposureEV
        self.contrast = contrast
        self.brightness = brightness
        self.shadowLift = shadowLift
        self.highlightRecovery = highlightRecovery
        self.fade = fade
        self.saturation = saturation
        self.vibrance = vibrance
        self.temperature = temperature
        self.tint = tint
        self.clarity = clarity
        self.clarityRadiusRatio = clarityRadiusRatio
        self.vignetteIntensity = vignetteIntensity
        self.vignetteRadius = vignetteRadius
        self.hueAdjustments = hueAdjustments
        self.portrait = portrait
    }

    /// 全关（「原图」）。
    public static let off = FilterStyle()

    public var isIdentity: Bool {
        abs(exposureEV) <= 1e-6
            && abs(contrast) <= 1e-6
            && abs(brightness) <= 1e-6
            && shadowLift <= 1e-6
            && highlightRecovery <= 1e-6
            && fade <= 1e-6
            && abs(saturation) <= 1e-6
            && abs(vibrance) <= 1e-6
            && abs(temperature) <= 1e-6
            && abs(tint) <= 1e-6
            && clarity <= 1e-6
            && vignetteIntensity <= 1e-6
            && hueAdjustments.allSatisfy(\.isIdentity)
            && portrait.isIdentity
    }

    /// 该配方是否需要色相带阶段。
    public var needsHueStage: Bool {
        hueAdjustments.contains { !$0.isIdentity }
    }

    /// 按强度因子缩放。
    ///
    /// 语义：`f = 0` 回到原图，`f = 1` 是满强度，中间线性过渡。
    /// 磨皮交给 `PortraitRecipe.scaled` 自己收（它要让 keepDetail 朝 1 收敛），
    /// 这里不重复处理。
    public func scaled(by factor: Double) -> FilterStyle {
        let f = min(max(factor, 0), 1)
        guard f > 0 else { return .off }
        guard f < 0.999 else { return self }
        return FilterStyle(
            exposureEV: exposureEV * f,
            contrast: contrast * f,
            brightness: brightness * f,
            shadowLift: shadowLift * f,
            highlightRecovery: highlightRecovery * f,
            fade: fade * f,
            saturation: saturation * f,
            vibrance: vibrance * f,
            temperature: temperature * f,
            tint: tint * f,
            clarity: clarity * f,
            clarityRadiusRatio: clarityRadiusRatio,
            vignetteIntensity: vignetteIntensity * f,
            vignetteRadius: vignetteRadius,
            hueAdjustments: hueAdjustments.map { $0.scaled(by: f) },
            portrait: portrait.scaled(by: f)
        )
    }

    // MARK: - 影调传递函数

    /// 显示域影调映射（输入输出都是 `0…1` 的 sRGB 值）。
    ///
    /// 五段依次叠加，每一段都保持单调、且只在各自的目标区间起作用：
    /// 1. S 曲线：`contrast` 绕 0.5 拉开，权重 `4x(1-x)` 保证 0/1 端点不动；
    /// 2. 暗部提亮：权重 `(1-2y)²`，只抬暗部，中高调不受影响；
    /// 3. 高光回收：权重 `((y-0.55)/0.45)²`，只压 0.55 以上；
    /// 4. 中调偏移：权重 `4y(1-y)`，端点不动，避免整张发灰；
    /// 5. 黑位抬起：`fade + (1-fade)·y`，压白点的同时抬黑位，就是胶片褪色。
    ///
    /// 结果钳到 `[0,1]`；曲线点由 `toneCurveControlPoints` 采样本函数得到，
    /// 渲染层只负责把点喂给 `CIToneCurve`，不再自己算形状。
    public func toneMapped(_ input: Double) -> Double {
        let x = min(max(input, 0), 1)
        var y = x

        let s = min(max(contrast, -1), 1)
        if abs(s) > 1e-6 {
            y += s * 0.42 * (x - 0.5) * 4 * x * (1 - x)
        }

        let shadow = min(max(shadowLift, 0), 1)
        if shadow > 1e-6 {
            let weight = max(0, 1 - y * 2)
            y += shadow * 0.18 * weight * weight
        }

        let highlight = min(max(highlightRecovery, 0), 1)
        if highlight > 1e-6 {
            let weight = max(0, (y - 0.55) / 0.45)
            y -= highlight * 0.16 * weight * weight
        }

        let mid = min(max(brightness, -1), 1)
        if abs(mid) > 1e-6 {
            y += mid * 0.12 * (y * (1 - y) * 4)
        }

        let blackLift = min(max(fade, 0), 0.3)
        if blackLift > 1e-6 {
            y = blackLift + (1 - blackLift) * y
        }

        return min(max(y, 0), 1)
    }

    /// 采样点（`CIToneCurve` 要 5 个点，`x` 固定 0 / 0.25 / 0.5 / 0.75 / 1）。
    ///
    /// 采样后做一次单调修正：极端参数组合下相邻点可能倒挂，倒挂会让
    /// `CIToneCurve` 的样条出现局部反折（画面出灰带），这里直接夹住。
    public var toneCurveControlPoints: [(x: Double, y: Double)] {
        let samples: [Double] = [0, 0.25, 0.5, 0.75, 1]
        var last = 0.0
        return samples.map { x in
            var y = toneMapped(x)
            if y < last { y = last }
            y = min(max(y, 0), 1)
            last = y
            return (x: x, y: y)
        }
    }

    /// 白平衡通道增益（渲染层直接拿去喂 `CIColorMatrix`）。
    ///
    /// - 色温为正（暖）：抬红、压蓝；
    /// - 色调为正（品红）：抬红蓝、压绿。
    ///
    /// 增益之和刻意保持接近 3（三点均值 ≈ 1），暖调不至于把整张亮度也抬起来，
    /// 否则「桂花香」会变成「桂花香 + 过曝」。
    public var whiteBalanceGains: (red: Double, green: Double, blue: Double) {
        let t = min(max(temperature, -1), 1)
        let g = min(max(tint, -1), 1)

        var red = 1 + 0.16 * t + 0.05 * g
        var green = 1 + 0.02 * t - 0.10 * g
        var blue = 1 - 0.18 * t + 0.04 * g

        let mean = (red + green + blue) / 3
        if mean > 1e-6 {
            red /= mean
            green /= mean
            blue /= mean
        }
        return (red: red, green: green, blue: blue)
    }
}
