import Foundation

/// 一条具名滤镜（TR-3.5.33）。
///
/// 命名对齐成熟照片滤镜产品的分类习惯：先分「人像 / 风景」，再在分类下排一组
/// 有名字的风格。名字不是装饰——它对应一组固定的色调节点，用户点「富士蓝」
/// 得到的是胶片蓝调，不是「随便加点饱和」。
public struct FilterPreset: Sendable, Equatable, Identifiable {

    /// 滤镜分类。
    public enum Category: String, Sendable, CaseIterable, Codable {
        case portrait
        case landscape

        public var id: String { rawValue }

        /// 本地化键，由 UI 层解析。
        public var displayNameKey: String { "filter.category.\(rawValue)" }
    }

    /// 稳定标识（`分类.风格`），也是缩略图缓存键。
    public let id: String
    public let category: Category
    /// 本地化键（`filter.preset.<id>`）。
    public let nameKey: String
    /// 满强度配方。
    public let style: FilterStyle

    public init(id: String, category: Category, style: FilterStyle) {
        self.id = id
        self.category = category
        self.nameKey = "filter.preset.\(id)"
        self.style = style
    }

    /// 是否等价「原图」（配方恒等）。UI 用它决定要不要显示强度滑杆。
    public var isOriginal: Bool { style.isIdentity }

    /// 该滤镜是否需要跑人像磨皮阶段。
    public var needsPortraitStage: Bool { style.portrait.skinMaskEnabled && !style.portrait.isIdentity }
}

/// 滤镜目录（TR-3.5.33）。
///
/// 参数依据（每条都按「同一批照片来回比对」的方式定过，改动前请先看
/// `docs/reference/notes/NightLift-人像与风景滤镜开发文档_20261204.md` 的风格说明）：
///
/// - **饱和度一律优先走 `vibrance`**：全局 `saturation` 会先炸肤色和霓虹，
///   而轻饱和对已经饱和的区域几乎不动，视觉上更「专业」。
/// - **`fade`（黑位抬起）是风格滤味的最大分水岭**：胶片蓝、奶油粉、清透灰
///   三种完全不同的观感，主要差别就在黑位与对比度这两个数上，而不是色相。
/// - **色相带只动「题材色」**：风景动天 / 绿 / 黄 / 花色，人像只动橙红肤色带，
///   其余色相保持原样，否则整张会显得「洗过一遍」。
public enum FilterPresetCatalog {

    /// 「原图」的稳定 ID。
    public static let originalID = "portrait.original"

    /// 人像分类（顺序即 UI 从左到右的排列，「原图」永远排第一）。
    public static let portraitPresets: [FilterPreset] = [
        FilterPreset(
            id: originalID,
            category: .portrait,
            style: .off
        ),

        // 自然高清：只做「干净通透」，不夺肤色。clarity 控厚度，磨皮控肤质，
        // 饱和走 vibrance，避免口红与衣服先过饱和。
        FilterPreset(
            id: "portrait.natural-hd",
            category: .portrait,
            style: FilterStyle(
                exposureEV: 0.04,
                contrast: 0.06,
                shadowLift: 0.08,
                saturation: 0.02,
                vibrance: 0.10,
                clarity: 0.12,
                hueAdjustments: [
                    .init(centerDegrees: 25, halfWidthDegrees: 18, saturation: 0.04)
                ],
                portrait: PortraitRecipe(
                    skinMaskEnabled: true,
                    smoothingKeepDetail: 0.80,
                    smoothingRadiusRatio: 0.0035,
                    faceLiftEV: 0.04,
                    vibranceBoost: 0.08
                )
            )
        ),

        // 粉奶油：低对比 + 抬黑位 + 微品红，高光压一点避免奶白糊成一片。
        // 磨皮保留细节少一些（奶油感靠「柔」而不是靠「糊」）。
        FilterPreset(
            id: "portrait.cream-pink",
            category: .portrait,
            style: FilterStyle(
                exposureEV: 0.12,
                contrast: -0.10,
                shadowLift: 0.20,
                highlightRecovery: 0.10,
                fade: 0.08,
                saturation: -0.06,
                vibrance: 0.12,
                temperature: 0.14,
                tint: 0.12,
                clarity: 0,
                hueAdjustments: [
                    .init(
                        centerDegrees: 340,
                        halfWidthDegrees: 25,
                        saturation: 0.08,
                        brightness: 0.05
                    ),
                    .init(
                        centerDegrees: 25,
                        halfWidthDegrees: 15,
                        saturation: 0.05,
                        brightness: 0.03
                    )
                ],
                portrait: PortraitRecipe(
                    skinMaskEnabled: true,
                    smoothingKeepDetail: 0.70,
                    smoothingRadiusRatio: 0.0045,
                    faceLiftEV: 0.06,
                    vibranceBoost: 0.10
                )
            )
        ),

        // 原生好气色：几乎不改影调，只把肤色带的红润度与亮度抬起来。
        // 这是「朋友圈直出」的常见需求：看得出来气色好，但说不出改了什么。
        FilterPreset(
            id: "portrait.rosy",
            category: .portrait,
            style: FilterStyle(
                exposureEV: 0.04,
                contrast: 0.02,
                shadowLift: 0.06,
                vibrance: 0.16,
                temperature: 0.16,
                tint: 0.06,
                hueAdjustments: [
                    .init(
                        centerDegrees: 20,
                        halfWidthDegrees: 20,
                        saturation: 0.18,
                        brightness: 0.03
                    ),
                    .init(centerDegrees: 0, halfWidthDegrees: 12, saturation: 0.08)
                ],
                portrait: PortraitRecipe(
                    skinMaskEnabled: true,
                    smoothingKeepDetail: 0.74,
                    smoothingRadiusRatio: 0.0042,
                    faceLiftEV: 0.07,
                    vibranceBoost: 0.10
                )
            )
        ),

        // 清透浅灰：去饱和 + 抬黑位 + 压对比，灰调但要求「透」，
        // 所以保留少量 clarity，否则会变成蒙了一层灰。
        FilterPreset(
            id: "portrait.gray-clear",
            category: .portrait,
            style: FilterStyle(
                exposureEV: 0.06,
                contrast: -0.06,
                shadowLift: 0.18,
                highlightRecovery: 0.06,
                fade: 0.12,
                saturation: -0.22,
                vibrance: 0.02,
                temperature: -0.08,
                clarity: 0.06,
                portrait: PortraitRecipe(
                    skinMaskEnabled: true,
                    smoothingKeepDetail: 0.82,
                    smoothingRadiusRatio: 0.0035,
                    faceLiftEV: 0.03,
                    vibranceBoost: 0.02
                )
            )
        ),

        // 超清自然感：靠 clarity 拿「锐利但不脏」的清透感，颜色只微调。
        FilterPreset(
            id: "portrait.ultra-clear",
            category: .portrait,
            style: FilterStyle(
                exposureEV: 0.05,
                contrast: 0.10,
                shadowLift: 0.04,
                highlightRecovery: 0.06,
                saturation: 0.02,
                vibrance: 0.14,
                clarity: 0.30,
                hueAdjustments: [
                    .init(centerDegrees: 25, halfWidthDegrees: 18, saturation: 0.03)
                ],
                portrait: PortraitRecipe(
                    skinMaskEnabled: true,
                    smoothingKeepDetail: 0.82,
                    smoothingRadiusRatio: 0.0030,
                    faceLiftEV: 0.04,
                    vibranceBoost: 0.06
                )
            )
        ),

        // 经典黑白：`saturation = -1` 直接落到 `CIColorControls` 的 0，输出纯灰。
        // 黑白没有色彩帮忙分层，只能靠影调：对比拉到 0.28 撑骨架，高光回收压到
        // 0.16 留住黑白片最容易糊掉的高光层次，clarity 0.24 拿质感。
        // 白平衡与色相带一律留空——灰度下它们只剩无谓计算。
        FilterPreset(
            id: "portrait.classic-mono",
            category: .portrait,
            style: FilterStyle(
                exposureEV: 0.06,
                contrast: 0.28,
                shadowLift: 0.06,
                highlightRecovery: 0.16,
                saturation: -1,
                clarity: 0.24,
                vignetteIntensity: 0.16,
                portrait: PortraitRecipe(
                    // 黑白更显肤质，磨皮保留的细节要比彩色版更多才不显得「塑料」。
                    skinMaskEnabled: true,
                    smoothingKeepDetail: 0.86,
                    smoothingRadiusRatio: 0.0030,
                    faceLiftEV: 0.04,
                    vibranceBoost: 0
                )
            )
        ),

        // 港风复古：暖中调 + 偏绿的暗部 + 抬黑位 + 暗角，是港片调色的四个标志。
        // `tint` 取负值（偏绿）而不是加青，是因为青会同时吃掉肤色的红，
        // 偏绿只压中间调，脸还能留一点血色。
        FilterPreset(
            id: "portrait.hk-retro",
            category: .portrait,
            style: FilterStyle(
                exposureEV: -0.02,
                contrast: 0.16,
                shadowLift: 0.10,
                highlightRecovery: 0.10,
                fade: 0.13,
                saturation: -0.16,
                vibrance: 0.06,
                temperature: 0.22,
                tint: -0.12,
                clarity: 0.10,
                vignetteIntensity: 0.20,
                hueAdjustments: [
                    .init(
                        centerDegrees: 25,
                        halfWidthDegrees: 18,
                        saturation: 0.06,
                        brightness: 0.03
                    ),
                    .init(centerDegrees: 350, halfWidthDegrees: 15, saturation: 0.12)
                ],
                portrait: PortraitRecipe(
                    skinMaskEnabled: true,
                    smoothingKeepDetail: 0.76,
                    smoothingRadiusRatio: 0.0042,
                    faceLiftEV: 0.05,
                    vibranceBoost: 0.06
                )
            )
        ),

        // 日系清新：高亮 + 低对比 + 抬暗部，配色偏青而不偏蓝。
        // 关键在「亮而不灰」：曝光抬 0.22 的同时把阴影提 0.30，
        // 面部再用 faceLiftEV 单独提，不然逆光人像会先黑脸。
        FilterPreset(
            id: "portrait.jp-fresh",
            category: .portrait,
            style: FilterStyle(
                exposureEV: 0.16,
                contrast: -0.30,
                shadowLift: 0.20,
                highlightRecovery: 0.30,
                fade: 0.03,
                saturation: -0.10,
                vibrance: 0.12,
                temperature: -0.08,
                tint: 0.04,
                clarity: 0.04,
                hueAdjustments: [
                    .init(centerDegrees: 190, halfWidthDegrees: 25, saturation: 0.10),
                    .init(
                        centerDegrees: 25,
                        halfWidthDegrees: 20,
                        saturation: 0.02,
                        brightness: 0.06
                    )
                ],
                portrait: PortraitRecipe(
                    skinMaskEnabled: true,
                    smoothingKeepDetail: 0.72,
                    smoothingRadiusRatio: 0.0046,
                    faceLiftEV: 0.08,
                    vibranceBoost: 0.10
                )
            )
        )
    ]

    /// 风景分类。
    public static let landscapePresets: [FilterPreset] = [
        // 自然增色：一眼「更鲜活」但不假。clarity 给厚度，色相带只提绿与天。
        FilterPreset(
            id: "landscape.nature",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.03,
                contrast: 0.10,
                shadowLift: 0.10,
                saturation: 0.05,
                vibrance: 0.22,
                clarity: 0.16,
                hueAdjustments: [
                    .init(centerDegrees: 120, halfWidthDegrees: 40, saturation: 0.16),
                    .init(centerDegrees: 220, halfWidthDegrees: 25, saturation: 0.10)
                ]
            )
        ),

        // 好晴朗：明亮通透。压高光让云有层次，抬暗部让阴影不死，
        // 天蓝色相带额外提饱和并轻微压暗——「天更蓝」的经典做法。
        FilterPreset(
            id: "landscape.sunny",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.16,
                contrast: -0.04,
                shadowLift: 0.26,
                highlightRecovery: 0.18,
                saturation: 0.10,
                vibrance: 0.14,
                temperature: -0.06,
                clarity: 0.12,
                hueAdjustments: [
                    .init(
                        centerDegrees: 220,
                        halfWidthDegrees: 28,
                        saturation: 0.30,
                        brightness: -0.03
                    ),
                    .init(centerDegrees: 120, halfWidthDegrees: 40, saturation: 0.10)
                ]
            )
        ),

        // 富士蓝：胶片蓝调。关键三件事——整体偏冷、黑位抬起、绿往青里推。
        // 饱和反而要降一点，否则「胶片」会变成「网红浓郁」。
        FilterPreset(
            id: "landscape.fuji-blue",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.02,
                contrast: 0.16,
                shadowLift: 0.06,
                highlightRecovery: 0.10,
                fade: 0.07,
                saturation: -0.04,
                vibrance: 0.10,
                temperature: -0.22,
                tint: -0.04,
                clarity: 0.06,
                hueAdjustments: [
                    .init(
                        centerDegrees: 200,
                        halfWidthDegrees: 30,
                        saturation: 0.18,
                        hueShiftDegrees: 6
                    ),
                    .init(centerDegrees: 130, halfWidthDegrees: 30, saturation: 0.04, hueShiftDegrees: -8)
                ]
            )
        ),

        // 高清透：主打清晰度，影调只做「去灰」，颜色基本不动。
        FilterPreset(
            id: "landscape.hd-clear",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.04,
                contrast: 0.18,
                shadowLift: 0.04,
                highlightRecovery: 0.12,
                saturation: 0.04,
                vibrance: 0.08,
                clarity: 0.45,
                vignetteIntensity: 0.12
            )
        ),

        // 桂花香：暖金秋。色温大幅偏暖，黄/橙两条色相带各自提饱和与亮度，
        // 绿往黄绿推——银杏、桂花、夕阳都吃这一套。
        FilterPreset(
            id: "landscape.osmanthus",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.10,
                contrast: 0.06,
                shadowLift: 0.08,
                fade: 0.05,
                vibrance: 0.14,
                temperature: 0.22,
                tint: 0.04,
                clarity: 0.10,
                hueAdjustments: [
                    .init(
                        centerDegrees: 50,
                        halfWidthDegrees: 25,
                        saturation: 0.12,
                        brightness: 0.02
                    ),
                    .init(centerDegrees: 25, halfWidthDegrees: 20, saturation: 0.12),
                    .init(centerDegrees: 120, halfWidthDegrees: 30, saturation: 0.05, hueShiftDegrees: 10)
                ]
            )
        ),

        // 鲜花增色：只放花色（品红 / 红 / 紫），绿叶与天空保持原样，
        // 这样花更艳、画面不会整体变脏。
        FilterPreset(
            id: "landscape.bloom",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.05,
                contrast: 0.06,
                shadowLift: 0.06,
                saturation: 0.03,
                vibrance: 0.06,
                clarity: 0.08,
                hueAdjustments: [
                    .init(centerDegrees: 330, halfWidthDegrees: 22, saturation: 0.30),
                    .init(centerDegrees: 0, halfWidthDegrees: 15, saturation: 0.22),
                    .init(centerDegrees: 285, halfWidthDegrees: 20, saturation: 0.18)
                ]
            )
        ),

        // 青橙电影：好莱坞调色的老套路——暗部往青走、亮部往橙走。
        // 色相带只能按色相挑，分不了色阶，所以做法是：青带（200°）提饱和并压暗，
        // 让它更自然地落在阴影一侧；橙带（30°）提饱和并提亮，正好抓高光里的皮肤与灯。
        // 整体对比拉到 0.20、饱和反而降 0.04，避免变成「网红浓郁」。
        FilterPreset(
            id: "landscape.teal-orange",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.02,
                contrast: 0.26,
                shadowLift: 0.03,
                highlightRecovery: 0.12,
                fade: 0,
                saturation: -0.08,
                vibrance: 0.16,
                temperature: 0.08,
                clarity: 0.14,
                vignetteIntensity: 0.16,
                hueAdjustments: [
                    .init(
                        centerDegrees: 200,
                        halfWidthDegrees: 30,
                        saturation: 0.24,
                        brightness: -0.04
                    ),
                    .init(
                        centerDegrees: 30,
                        halfWidthDegrees: 20,
                        saturation: 0.26,
                        brightness: 0.07
                    )
                ]
            )
        ),

        // 柯达金：暖黄偏橙的胶片色。与「桂花香」的分工——桂花香是秋天题材滤镜
        // （只挑黄叶花色），柯达金是通用胶片底味（整张暖起来，绿往黄里偏）。
        // 黑位抬 0.05 是关键，不抬就是「过曝的暖」，不是胶片。
        FilterPreset(
            id: "landscape.koda-gold",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.02,
                contrast: 0.18,
                shadowLift: 0.05,
                highlightRecovery: 0.08,
                fade: 0.02,
                saturation: 0.04,
                vibrance: 0.18,
                temperature: 0.18,
                tint: 0.03,
                clarity: 0.10,
                hueAdjustments: [
                    .init(
                        centerDegrees: 50,
                        halfWidthDegrees: 25,
                        saturation: 0.16,
                        brightness: 0.02
                    ),
                    .init(
                        centerDegrees: 120,
                        halfWidthDegrees: 30,
                        saturation: 0.06,
                        hueShiftDegrees: -8
                    ),
                    .init(centerDegrees: 20, halfWidthDegrees: 18, saturation: 0.08)
                ]
            )
        ),

        // 深黑黑白：风景版黑白要比人像版更「硬」——对比 0.34、clarity 0.34，
        // 阴影只提 0.02（几乎不提），保的是山体与建筑的深黑重量；
        // 高光照旧压 0.18，白云才不会糊成一块。
        FilterPreset(
            id: "landscape.ilford-mono",
            category: .landscape,
            style: FilterStyle(
                exposureEV: 0.02,
                contrast: 0.40,
                shadowLift: 0,
                highlightRecovery: 0.12,
                saturation: -1,
                clarity: 0.34,
                vignetteIntensity: 0.14
            )
        )
    ]

    /// 某个分类下的全部滤镜。
    public static func presets(in category: FilterPreset.Category) -> [FilterPreset] {
        switch category {
        case .portrait:
            return portraitPresets
        case .landscape:
            return landscapePresets
        }
    }

    /// 全部滤镜（缩略图预渲染用）。
    public static var allPresets: [FilterPreset] {
        portraitPresets + landscapePresets
    }

    public static func preset(id: String) -> FilterPreset? {
        allPresets.first { $0.id == id }
    }

    /// 进入编辑页时的默认选择：人像分类的「原图」——先给原片，不擅自加效果。
    public static var defaultSelection: FilterPreset {
        portraitPresets.first { $0.isOriginal } ?? portraitPresets[0]
    }
}
