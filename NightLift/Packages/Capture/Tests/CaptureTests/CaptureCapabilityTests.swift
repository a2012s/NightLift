import Core
import XCTest
@testable import Capture

/// Capture 层纯逻辑单测：镜头档位、位置枚举、像素尺寸与可读标签。
/// 采集会话、陀螺仪等依赖运行时设备的行为不在本文件覆盖。
final class CaptureCapabilityTests: XCTestCase {

    func testCameraPositionLabels() {
        XCTAssertEqual(CameraPosition.front.localizedLabel, "前置")
        XCTAssertEqual(CameraPosition.back.localizedLabel, "后置")
        XCTAssertEqual(CameraPosition.unspecified.localizedLabel, "未知位置")
    }

    func testLensKindLabels() {
        XCTAssertEqual(LensKind.front.localizedLabel, "前置")
        XCTAssertEqual(LensKind.ultraWide.localizedLabel, "后置超广角")
        XCTAssertEqual(LensKind.wide.localizedLabel, "后置主摄")
        XCTAssertEqual(LensKind.telephoto.localizedLabel, "后置长焦")
        XCTAssertEqual(LensKind.other.localizedLabel, "后置其他")
    }

    func testPixelDimensionsDerivedValues() {
        let dim = PixelDimensions(width: 4032, height: 3024)
        XCTAssertEqual(dim.area, 4032 * 3024)
        XCTAssertEqual(dim.descriptionText, "4032×3024")
        XCTAssertEqual(dim.megapixels, Double(dim.area) / 1_000_000, accuracy: 1e-9)
    }

    func testFrameStreamStatsRecordsRejectionReasons() {
        var stats = FrameStreamStats()
        stats.recordRejection(.exposure)
        stats.recordRejection(.sharpness)
        stats.recordRejection(.sharpness)

        XCTAssertEqual(stats.rejected, 3)
        XCTAssertEqual(stats.rejectionReasons[.exposure], 1)
        XCTAssertEqual(stats.rejectionReasons[.sharpness], 2)
    }

    func testCameraLensClassification() {
        XCTAssertTrue(CameraLens.front.isFront)
        XCTAssertFalse(CameraLens.wide.isFront)
        XCTAssertEqual(CameraLens.telephoto.zoomFactor, 2.0)
        XCTAssertNil(CameraLens.ultraWide.zoomFactor)
        XCTAssertNil(CameraLens.wide.zoomFactor)
        XCTAssertEqual(CameraLens.rearLenses, [.ultraWide, .wide, .telephoto])
        XCTAssertEqual(CameraLens.front.id, "front")
    }
}
