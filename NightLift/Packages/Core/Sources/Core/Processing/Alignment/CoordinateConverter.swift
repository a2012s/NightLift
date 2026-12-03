import CoreGraphics
import Foundation

/// 3×3 齐次变换矩阵，行主序。
///
/// 用于配准结果的坐标转换与持久化，避免直接把 Vision 的坐标系语义
/// 泄漏到合成着色器（TR-3.4.7）。
public struct Matrix3x3: Sendable, Equatable {
    public let m11: Double
    public let m12: Double
    public let m13: Double
    public let m21: Double
    public let m22: Double
    public let m23: Double
    public let m31: Double
    public let m32: Double
    public let m33: Double

    public init(
        m11: Double, m12: Double, m13: Double,
        m21: Double, m22: Double, m23: Double,
        m31: Double, m32: Double, m33: Double
    ) {
        self.m11 = m11
        self.m12 = m12
        self.m13 = m13
        self.m21 = m21
        self.m22 = m22
        self.m23 = m23
        self.m31 = m31
        self.m32 = m32
        self.m33 = m33
    }

    public static let identity = Matrix3x3(
        m11: 1, m12: 0, m13: 0,
        m21: 0, m22: 1, m23: 0,
        m31: 0, m32: 0, m33: 1
    )

    public var isIdentity: Bool { self == .identity }

    public var isFinite: Bool {
        [m11, m12, m13, m21, m22, m23, m31, m32, m33].allSatisfy(\.isFinite)
    }

    public var determinant: Double {
        m11 * (m22 * m33 - m23 * m32)
            - m12 * (m21 * m33 - m23 * m31)
            + m13 * (m21 * m32 - m22 * m31)
    }

    /// 矩阵乘法（列向量约定：`self * other`，先应用 other 再应用 self）。
    public func multiplied(by other: Matrix3x3) -> Matrix3x3 {
        Matrix3x3(
            m11: m11 * other.m11 + m12 * other.m21 + m13 * other.m31,
            m12: m11 * other.m12 + m12 * other.m22 + m13 * other.m32,
            m13: m11 * other.m13 + m12 * other.m23 + m13 * other.m33,
            m21: m21 * other.m11 + m22 * other.m21 + m23 * other.m31,
            m22: m21 * other.m12 + m22 * other.m22 + m23 * other.m32,
            m23: m21 * other.m13 + m22 * other.m23 + m23 * other.m33,
            m31: m31 * other.m11 + m32 * other.m21 + m33 * other.m31,
            m32: m31 * other.m12 + m32 * other.m22 + m33 * other.m32,
            m33: m31 * other.m13 + m32 * other.m23 + m33 * other.m33
        )
    }

    public var inverse: Matrix3x3? {
        let det = determinant
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        let inv = 1.0 / det
        return Matrix3x3(
            m11: (m22 * m33 - m23 * m32) * inv,
            m12: (m13 * m32 - m12 * m33) * inv,
            m13: (m12 * m23 - m13 * m22) * inv,
            m21: (m23 * m31 - m21 * m33) * inv,
            m22: (m11 * m33 - m13 * m31) * inv,
            m23: (m13 * m21 - m11 * m23) * inv,
            m31: (m21 * m32 - m22 * m31) * inv,
            m32: (m12 * m31 - m11 * m32) * inv,
            m33: (m11 * m22 - m12 * m21) * inv
        )
    }

    /// 应用齐次变换，自动做透视除法；除数为 0 时返回 nil。
    public func applying(to point: CGPoint) -> CGPoint? {
        let x = m11 * Double(point.x) + m12 * Double(point.y) + m13
        let y = m21 * Double(point.x) + m22 * Double(point.y) + m23
        let w = m31 * Double(point.x) + m32 * Double(point.y) + m33
        guard w.isFinite, abs(w) > 1e-12 else { return nil }
        return CGPoint(x: x / w, y: y / w)
    }

    /// 当且仅当为仿射矩阵时转换为 `CGAffineTransform`。
    public var affineTransform: CGAffineTransform? {
        guard abs(m31) < 1e-12, abs(m32) < 1e-12, abs(m33 - 1) < 1e-12 else { return nil }
        return CGAffineTransform(
            a: m11, b: m21,
            c: m12, d: m22,
            tx: m13, ty: m23
        )
    }
}

/// Vision 坐标系到合成着色器坐标系的转换（TR-3.4.7）。
///
/// Vision：浮动帧 → 参考帧，归一化坐标，原点左下。
/// 着色器：参考帧 → 浮动帧，全分辨率像素坐标，原点左上。
public enum CoordinateConverter {

    /// - Parameters:
    ///   - visionTransform: Vision 输出的 3×3 变换（浮动 → 参考）。
    ///   - width: 参考帧全分辨率宽度（像素）。
    ///   - height: 参考帧全分辨率高度（像素）。
    public static func shaderTransform(
        fromVision visionTransform: Matrix3x3,
        width: Int,
        height: Int
    ) -> Matrix3x3? {
        guard width > 0, height > 0,
              visionTransform.isFinite,
              let inverse = visionTransform.inverse else {
            return nil
        }

        let w = Double(width)
        let h = Double(height)

        // 左上像素 → 归一化左下：(x/W, 1 − y/H)
        let pixelToNormalized = Matrix3x3(
            m11: 1 / w, m12: 0, m13: 0,
            m21: 0, m22: -1 / h, m23: 1,
            m31: 0, m32: 0, m33: 1
        )
        // 归一化左下 → 左上像素：(x·W, (1 − y)·H)
        let normalizedToPixel = Matrix3x3(
            m11: w, m12: 0, m13: 0,
            m21: 0, m22: -h, m23: h,
            m31: 0, m32: 0, m33: 1
        )

        let result = normalizedToPixel
            .multiplied(by: inverse)
            .multiplied(by: pixelToNormalized)
        return result.isFinite ? result : nil
    }

    /// 配准合理性校验（TR-3.4.8）：四角位移不得超过画幅长边的 12%。
    public static func isPlausible(
        _ transform: Matrix3x3,
        width: Int,
        height: Int,
        maxDisplacementRatio: Double = AppConfiguration.Alignment.plausibilityThresholdRatio
    ) -> Bool {
        guard transform.isFinite,
              transform.determinant > 0,
              width > 0, height > 0 else {
            return false
        }

        let w = Double(width)
        let h = Double(height)
        let corners = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: w, y: 0),
            CGPoint(x: 0, y: h),
            CGPoint(x: w, y: h)
        ]
        let limit = max(w, h) * maxDisplacementRatio

        for corner in corners {
            guard let mapped = transform.applying(to: corner) else { return false }
            let dx = mapped.x - corner.x
            let dy = mapped.y - corner.y
            if (dx * dx + dy * dy).squareRoot() > limit {
                return false
            }
        }
        return true
    }
}
