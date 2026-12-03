import CoreGraphics
import Foundation
import ImageIO

/// 人脸帧权重选择（TR-3.5.10）。
///
/// 参考帧始终以权重 1 参与合成，因此“前 2 帧满权”等价于：
/// 有效帧总数 ≥ 3 时，非参考帧中仅最清晰的一帧为 1.0，其余为 0.5；
/// 总数为 2 时该帧为 1.0。
public enum FaceFrameSelector {

    public static func factors(
        sharpness: [Double],
        totalFrameCount: Int
    ) -> [Float] {
        guard !sharpness.isEmpty else { return [] }
        guard totalFrameCount >= 3 else {
            return [Float](repeating: 1, count: sharpness.count)
        }

        let bestIndex = sharpness.enumerated().max { lhs, rhs in
            lhs.element < rhs.element
        }?.offset

        return sharpness.indices.map { index in
            index == bestIndex ? 1.0 : 0.5
        }
    }
}

/// 人脸区域在逐块权重上的额外降权（TR-3.5.10）。
public enum FaceRegionWeighting {

    /// 将 Vision 归一化人脸框映射回原始帧的归一化坐标（原点左上）。
    public static func rawRect(
        forVisionBox box: CGRect,
        orientation: CGImagePropertyOrientation
    ) -> CGRect {
        let uxMin = box.minX
        let uxMax = box.maxX
        let uyTop = 1 - box.maxY
        let uyBottom = 1 - box.minY

        let rxMin: CGFloat
        let rxMax: CGFloat
        let ryMin: CGFloat
        let ryMax: CGFloat

        switch orientation {
        case .right:
            rxMin = uyTop
            rxMax = uyBottom
            ryMin = 1 - uxMax
            ryMax = 1 - uxMin
        case .left:
            rxMin = 1 - uyBottom
            rxMax = 1 - uyTop
            ryMin = uxMin
            ryMax = uxMax
        case .leftMirrored:
            rxMin = 1 - uyBottom
            rxMax = 1 - uyTop
            ryMin = 1 - uxMax
            ryMax = 1 - uxMin
        default:
            rxMin = uxMin
            rxMax = uxMax
            ryMin = uyTop
            ryMax = uyBottom
        }

        return CGRect(
            x: max(0, min(1, rxMin)),
            y: max(0, min(1, ryMin)),
            width: max(0, min(1, rxMax) - max(0, min(1, rxMin))),
            height: max(0, min(1, ryMax) - max(0, min(1, ryMin)))
        )
    }

    /// 对块中心落在人脸框（外扩后）内的块乘以 `factor`。
    public static func apply(
        faceBoxes: [CGRect],
        orientation: CGImagePropertyOrientation,
        expansionRatio: Double,
        factor: Float,
        weights: inout [Float],
        gridWidth: Int,
        gridHeight: Int
    ) {
        guard factor < 1, gridWidth > 0, gridHeight > 0,
              weights.count >= gridWidth * gridHeight else {
            return
        }

        let boxes = faceBoxes.map {
            expanded(
                rawRect(forVisionBox: $0, orientation: orientation),
                ratio: expansionRatio
            )
        }
        guard !boxes.isEmpty else { return }

        for blockY in 0..<gridHeight {
            let centerY = (Double(blockY) + 0.5) / Double(gridHeight)
            for blockX in 0..<gridWidth {
                let centerX = (Double(blockX) + 0.5) / Double(gridWidth)
                let inside = boxes.contains { box in
                    Double(box.minX) <= centerX && centerX <= Double(box.maxX)
                        && Double(box.minY) <= centerY && centerY <= Double(box.maxY)
                }
                guard inside else { continue }
                weights[blockY * gridWidth + blockX] *= factor
            }
        }
    }

    private static func expanded(_ rect: CGRect, ratio: Double) -> CGRect {
        let dx = rect.width * ratio / 2
        let dy = rect.height * ratio / 2
        return rect.insetBy(dx: -dx, dy: -dy)
    }
}
