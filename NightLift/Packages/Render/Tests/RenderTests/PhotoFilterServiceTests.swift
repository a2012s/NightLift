import Core
import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest

@testable import Render

/// 已有照片滤镜链路（PhotoFilterService）的机械验证：
/// 解码 / 统计 / 预览尺寸 / 缩略图 / 全分辨率另存 / 方向烘焙，不涉及 UI。
final class PhotoFilterServiceTests: XCTestCase {

    private let service = PhotoFilterService()

    // MARK: - 主链路

    func testImportedPhotoRendersPreviewAndSavesFullResolution() throws {
        let data = try makeJPEGData(width: 2400, height: 1800, orientation: 1)
        let source = try service.makeSource(from: data)

        XCTAssertEqual(source.pixelSize.width, 2400, accuracy: 1)
        XCTAssertEqual(source.pixelSize.height, 1800, accuracy: 1)

        // 统计桥接：肤色块存在时占比必须为正，否则说明像素缓冲渲染没生效。
        let signals = try service.signals(for: source)
        XCTAssertGreaterThan(signals.skinCoverage, 0.05)
        XCTAssertGreaterThan(signals.meanLuma, 0.05)
        XCTAssertLessThan(signals.meanLuma, 0.95)
        XCTAssertEqual(signals.faceCount, 0)

        let plan = service.makePlan(kind: .portrait, signals: signals)
        XCTAssertEqual(plan.kind, .portrait)

        // 预览按长边 1800 出图。
        let preview = try service.previewImage(source: source, plan: plan)
        let previewCG = try XCTUnwrap(preview.cgImage)
        XCTAssertEqual(CGFloat(max(previewCG.width, previewCG.height)), 1800, accuracy: 1)

        // 缩略图按长边 220 出图，四个风格尺寸一致才能横向对比。
        let thumb = try service.thumbnail(source: source, plan: plan)
        let thumbCG = try XCTUnwrap(thumb.cgImage)
        XCTAssertEqual(CGFloat(max(thumbCG.width, thumbCG.height)), 220, accuracy: 1)

        // 保存走全分辨率。
        let photo = try service.encodeJPEG(source: source, plan: plan)
        XCTAssertFalse(photo.jpegData.isEmpty)
        XCTAssertEqual(photo.image.size.width, 2400, accuracy: 1)
        XCTAssertEqual(photo.image.size.height, 1800, accuracy: 1)
        XCTAssertTrue(photo.filename.hasSuffix("_NightLift.jpg"))
    }

    func testNeutralPlanKeepsOriginalSize() throws {
        let data = try makeJPEGData(width: 1600, height: 1200, orientation: 1)
        let source = try service.makeSource(from: data)

        let photo = try service.encodeJPEG(source: source, plan: .none)
        XCTAssertEqual(photo.image.size.width, 1600, accuracy: 1)
        XCTAssertEqual(photo.image.size.height, 1200, accuracy: 1)
    }

    // MARK: - 方向

    func testOrientationIsBakedAndResetOnOutput() throws {
        // 竖拍照片常见形态：像素 2400×1800 + EXIF orientation 6（顺时针转 90°）。
        let data = try makeJPEGData(width: 2400, height: 1800, orientation: 6)
        let source = try service.makeSource(from: data)

        XCTAssertEqual(source.pixelSize.width, 1800, accuracy: 1)
        XCTAssertEqual(source.pixelSize.height, 2400, accuracy: 1)

        let photo = try service.encodeJPEG(source: source, plan: .none)
        XCTAssertEqual(photo.image.size.width, 1800, accuracy: 1)
        XCTAssertEqual(photo.image.size.height, 2400, accuracy: 1)

        // 方向已烘进像素，输出必须写回 1，否则相册会再转一次。
        let outputSource = try XCTUnwrap(
            CGImageSourceCreateWithData(photo.jpegData as CFData, nil)
        )
        let properties = try XCTUnwrap(
            CGImageSourceCopyPropertiesAtIndex(outputSource, 0, nil) as? [CFString: Any]
        )
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? UInt32, 1)
    }

    // MARK: - 强度

    func testIntensityScalesPlanAndNeutralStaysIdentity() throws {
        let data = try makeJPEGData(width: 1200, height: 900, orientation: 1)
        let source = try service.makeSource(from: data)
        let signals = try service.signals(for: source)

        let neutral = service.makePlan(kind: .neutral, signals: signals)
        XCTAssertEqual(neutral, FilterPlan.none)
        XCTAssertEqual(service.plan(neutral, intensity: 0.5), FilterPlan.none)

        let base = service.makePlan(kind: .landscape, signals: signals)
        let full = service.plan(base, intensity: 1)
        let half = service.plan(base, intensity: 0.5)
        XCTAssertEqual(full, base)
        // 只缩放配方，不换风格。
        XCTAssertEqual(half.kind, base.kind)
        XCTAssertEqual(half.flags, base.flags)
    }

    // MARK: - 异常输入

    func testUnreadableDataThrows() {
        XCTAssertThrowsError(try service.makeSource(from: Data([0x00, 0x01, 0x02])))
    }

    // MARK: - 构造测试图

    /// 深色背景 + 居中肤色块 + 顶部偏亮区域，模拟一张普通照片。
    private func makeJPEGData(width: Int, height: Int, orientation: UInt32) throws -> Data {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        )

        let full = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0.22, 0.23, 0.26, 1])))
        context.fill(full)

        // 顶部偏亮，避免整张图落在“夜景”认定里。
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0.62, 0.64, 0.70, 1])))
        context.fill(CGRect(x: 0, y: height * 3 / 4, width: width, height: height / 4))

        // 肤色块约占画面 20%。
        let patchWidth = Int(Double(width) * 0.44)
        let patchHeight = Int(Double(height) * 0.44)
        context.setFillColor(try XCTUnwrap(CGColor(colorSpace: colorSpace, components: [0.88, 0.70, 0.60, 1])))
        context.fill(
            CGRect(
                x: (width - patchWidth) / 2,
                y: (height - patchHeight) / 2,
                width: patchWidth,
                height: patchHeight
            )
        )

        let cgImage = try XCTUnwrap(context.makeImage())

        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(
                output,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            )
        )
        CGImageDestinationAddImage(
            destination,
            cgImage,
            [
                kCGImagePropertyOrientation: orientation,
                kCGImageDestinationLossyCompressionQuality: 0.95
            ] as CFDictionary
        )
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
