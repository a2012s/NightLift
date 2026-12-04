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
