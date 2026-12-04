import XCTest

@testable import Core

/// 具名滤镜目录（`FilterPresetCatalog`）的配方自检。
///
/// 渲染层的 `StyleFilterStageTests` 管「像素往哪走」，这里管「配方本身站得住」：
/// ID 唯一、曲线单调、强度可插值、名字名副其实。曲线一旦不单调，`CIToneCurve`
/// 的样条会出现局部反折，画面会冒出灰色断层——这种问题在模拟器上不一定看得出，
/// 只能靠测试挡。
final class FilterPresetTests: XCTestCase {

    func testCatalogIDsAreUniqueAndGrouped() {
        let all = FilterPresetCatalog.allPresets
        XCTAssertEqual(all.count, Set(all.map(\.id)).count, "ID 必须唯一，否则缩略图缓存会互相覆盖")
        XCTAssertTrue(
            FilterPresetCatalog.portraitPresets.allSatisfy { $0.category == .portrait },
            "人像列表里不能混进风景滤镜"
        )
        XCTAssertTrue(
            FilterPresetCatalog.landscapePresets.allSatisfy { $0.category == .landscape },
            "风景列表里不能混进人像滤镜"
        )
        XCTAssertGreaterThanOrEqual(FilterPresetCatalog.portraitPresets.count, 6)
        XCTAssertGreaterThanOrEqual(FilterPresetCatalog.landscapePresets.count, 6)
    }

    func testOriginalIsIdentityAndFirstInPortraitList() {
        let original = FilterPresetCatalog.defaultSelection
        XCTAssertTrue(original.isOriginal, "默认选中项必须是「原图」")
        XCTAssertEqual(FilterPresetCatalog.portraitPresets.first?.id, FilterPresetCatalog.originalID)
        XCTAssertEqual(original.style, .off)
    }

    func testToneCurvesAreMonotonicAndBounded() {
        for preset in FilterPresetCatalog.allPresets {
            let points = preset.style.toneCurveControlPoints
            XCTAssertEqual(points.count, 5, "CIToneCurve 需要 5 个控制点")
            XCTAssertEqual(points.map(\.x), [0, 0.25, 0.5, 0.75, 1])

            var last = -Double.infinity
            for point in points {
                XCTAssertGreaterThanOrEqual(point.y, last - 1e-9, "\(preset.id) 的影调曲线必须单调不减")
                XCTAssertGreaterThanOrEqual(point.y, 0, "\(preset.id) 曲线输出越界")
                XCTAssertLessThanOrEqual(point.y, 1, "\(preset.id) 曲线输出越界")
                last = point.y
            }
        }
    }

    func testIntensityScalingIsInterpolative() throws {
        let preset = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.fuji-blue"))

        XCTAssertEqual(preset.style.scaled(by: 0), .off, "强度 0 必须回到原图")
        XCTAssertEqual(preset.style.scaled(by: 1), preset.style, "强度 1 必须等于满强度配方")

        let half = preset.style.scaled(by: 0.5)
        XCTAssertEqual(half.temperature, preset.style.temperature * 0.5, accuracy: 1e-9)
        XCTAssertEqual(half.fade, preset.style.fade * 0.5, accuracy: 1e-9)
        XCTAssertEqual(half.hueAdjustments.count, preset.style.hueAdjustments.count)
    }

    func testNamedStylesGoTheirOwnWay() throws {
        // 名字必须名副其实：方向感最强的几条逐项钉死，参数改动会被立刻挡住。
        let fuji = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.fuji-blue"))
        XCTAssertLessThan(fuji.style.temperature, 0, "富士蓝必须偏冷")
        XCTAssertGreaterThan(fuji.style.fade, 0, "富士蓝要有胶片抬黑位")

        let osmanthus = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.osmanthus"))
        XCTAssertGreaterThan(osmanthus.style.temperature, 0.2, "桂花香必须明显偏暖")

        let cream = try XCTUnwrap(FilterPresetCatalog.preset(id: "portrait.cream-pink"))
        XCTAssertGreaterThan(cream.style.tint, 0, "粉奶油必须偏品红")
        XCTAssertLessThan(cream.style.contrast, 0, "粉奶油必须低对比")

        let gray = try XCTUnwrap(FilterPresetCatalog.preset(id: "portrait.gray-clear"))
        XCTAssertLessThan(gray.style.saturation, -0.1, "清透浅灰必须明显降饱和")

        let ultra = try XCTUnwrap(FilterPresetCatalog.preset(id: "portrait.ultra-clear"))
        XCTAssertGreaterThan(ultra.style.clarity, 0.2, "超清自然感必须靠 clarity 拿清晰度")
    }

    /// 新增的 6 条经典滤镜：方向感逐条钉死，防止以后调参把风格调没。
    func testClassicPresetsKeepTheirDirection() throws {
        // 黑白两条：全灰 + 不带色相带（灰度下色相带只剩无谓计算）。
        for id in ["portrait.classic-mono", "landscape.ilford-mono"] {
            let mono = try XCTUnwrap(FilterPresetCatalog.preset(id: id), "\(id) 必须存在")
            XCTAssertEqual(mono.style.saturation, -1, accuracy: 1e-9, "\(id) 必须彻底去色")
            XCTAssertTrue(mono.style.hueAdjustments.isEmpty, "\(id) 是黑白滤镜，不该带色相带")
            XCTAssertEqual(mono.style.temperature, 0, accuracy: 1e-9, "\(id) 不该有冷暖偏移")
            XCTAssertFalse(mono.style.needsHueStage, "\(id) 不该跑色相带阶段")
        }

        let portraitMono = try XCTUnwrap(FilterPresetCatalog.preset(id: "portrait.classic-mono"))
        XCTAssertGreaterThan(portraitMono.style.clarity, 0.2, "人像黑白要靠 clarity 拿质感")
        XCTAssertGreaterThan(portraitMono.style.vignetteIntensity, 0.1, "人像黑白要有暗角收边")
        XCTAssertGreaterThan(
            portraitMono.style.portrait.smoothingKeepDetail, 0.8,
            "黑白更显肤质，保留细节必须比彩色人像更多"
        )

        // 风景黑白要比人像黑白更硬（对比与 clarity 双高）。
        let landscapeMono = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.ilford-mono"))
        XCTAssertGreaterThan(landscapeMono.style.contrast, portraitMono.style.contrast, "风景黑白应更硬")
        XCTAssertGreaterThan(landscapeMono.style.clarity, portraitMono.style.clarity, "风景黑白应更锐")

        // 港风复古：暖调 + 偏绿 + 抬黑位 + 暗角。
        let hk = try XCTUnwrap(FilterPresetCatalog.preset(id: "portrait.hk-retro"))
        XCTAssertGreaterThan(hk.style.temperature, 0, "港风必须偏暖")
        XCTAssertLessThan(hk.style.tint, -0.05, "港风的暗部要偏绿")
        XCTAssertGreaterThan(hk.style.fade, 0.1, "港风必须有胶片抬黑位")
        XCTAssertGreaterThan(hk.style.vignetteIntensity, 0.15, "港风要有明显暗角")

        // 日系清新：亮 + 低对比 + 抬暗部 + 压高光。
        let jp = try XCTUnwrap(FilterPresetCatalog.preset(id: "portrait.jp-fresh"))
        XCTAssertGreaterThan(jp.style.exposureEV, 0.08, "日系必须提亮")
        XCTAssertLessThan(jp.style.contrast, -0.18, "日系必须低对比")
        XCTAssertGreaterThan(jp.style.shadowLift, 0.15, "日系必须抬暗部")
        XCTAssertGreaterThan(
            jp.style.highlightRecovery, 0.15,
            "日系靠压高光换取通透，退化会把画面推成一片惨白"
        )

        // 青橙电影：一条青带压暗、一条橙带提亮，且整体不靠全局饱和堆色。
        let tealOrange = try XCTUnwrap(
            FilterPresetCatalog.preset(id: "landscape.teal-orange")
        )
        let tealBand = try XCTUnwrap(
            tealOrange.style.hueAdjustments.first { abs($0.centerDegrees - 200) < 1 },
            "青橙电影必须有青带"
        )
        let orangeBand = try XCTUnwrap(
            tealOrange.style.hueAdjustments.first { abs($0.centerDegrees - 30) < 1 },
            "青橙电影必须有橙带"
        )
        XCTAssertGreaterThan(tealBand.saturation, 0, "青带要提饱和")
        XCTAssertLessThan(tealBand.brightness, 0, "青带要压在暗部一侧")
        XCTAssertGreaterThan(orangeBand.saturation, 0, "橙带要提饱和")
        XCTAssertGreaterThan(orangeBand.brightness, 0, "橙带要抬在亮部一侧")
        XCTAssertLessThan(tealOrange.style.saturation, 0, "青橙不该靠全局饱和堆色")
        XCTAssertGreaterThan(tealOrange.style.contrast, 0.15, "青橙要有电影感对比")

        // 柯达金：整体偏暖、绿往黄里偏。
        let koda = try XCTUnwrap(FilterPresetCatalog.preset(id: "landscape.koda-gold"))
        XCTAssertGreaterThan(koda.style.temperature, 0.1, "柯达金必须偏暖")
        XCTAssertGreaterThan(koda.style.fade, 0, "柯达金要有胶片抬黑位")
        let greenBand = try XCTUnwrap(
            koda.style.hueAdjustments.first { abs($0.centerDegrees - 120) < 1 },
            "柯达金要有绿带"
        )
        XCTAssertLessThan(greenBand.hueShiftDegrees, 0, "柯达金要把绿往黄里推")
    }

    /// 目录扩容后仍要保证两页长度一致、且新滤镜不越界（fade 上限 0.3）。
    func testExpandedCatalogStaysWithinBounds() {
        XCTAssertEqual(
            FilterPresetCatalog.portraitPresets.count,
            FilterPresetCatalog.landscapePresets.count,
            "两页滤镜数量应保持对齐，横向条长度才一致"
        )
        for preset in FilterPresetCatalog.allPresets {
            XCTAssertLessThanOrEqual(preset.style.fade, 0.3, "\(preset.id) 的 fade 超出可表达范围")
            XCTAssertLessThanOrEqual(abs(preset.style.saturation), 1, "\(preset.id) 饱和越界")
            XCTAssertLessThanOrEqual(preset.style.vignetteIntensity, 1, "\(preset.id) 暗角越界")
            XCTAssertGreaterThanOrEqual(preset.style.clarity, 0, "\(preset.id) clarity 不应为负")
            for band in preset.style.hueAdjustments {
                XCTAssertTrue(
                    (0..<360).contains(band.centerDegrees),
                    "\(preset.id) 的色相中心必须在 0..<360"
                )
            }
        }
    }

    func testPortraitPresetsCarrySkinMaskAndLandscapeDoNot() {
        for preset in FilterPresetCatalog.portraitPresets where !preset.isOriginal {
            XCTAssertTrue(preset.style.portrait.skinMaskEnabled, "人像滤镜 \(preset.id) 应启用肤色掩码")
            XCTAssertTrue(preset.needsPortraitStage, "人像滤镜 \(preset.id) 应真的跑人像阶段")
        }
        for preset in FilterPresetCatalog.landscapePresets {
            XCTAssertFalse(preset.style.portrait.skinMaskEnabled, "风景滤镜 \(preset.id) 不该跑磨皮")
        }
    }

    func testPlanBuilderMirrorsPresetCategory() {
        for preset in FilterPresetCatalog.allPresets {
            let plan = FilterPlanBuilder.make(preset: preset)
            if preset.isOriginal {
                XCTAssertEqual(plan, .none, "原图应返回空方案")
            } else {
                XCTAssertEqual(plan.kind, preset.category == .portrait ? .portrait : .landscape)
                XCTAssertTrue(plan.needsStyleStage, "\(preset.id) 的方案必须带风格阶段")
            }
        }
    }
}
