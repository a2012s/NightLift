import Foundation

/// 单调三次插值色调曲线（TR-3.5.21）。
public struct ToneCurve: Sendable, Equatable {

    public struct Point: Sendable, Equatable {
        public let x: Double
        public let y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public let points: [Point]
    private let slopes: [Double]

    public init(points: [Point]) {
        let sorted = points.sorted { $0.x < $1.x }
        self.points = sorted
        self.slopes = Self.computeSlopes(sorted)
    }

    /// 求值；超出端点时钳制到端点值。
    public func value(at x: Double) -> Double {
        guard let first = points.first, let last = points.last else { return x }
        guard points.count >= 2 else { return first.y }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }

        var index = 0
        while index < points.count - 2, x > points[index + 1].x {
            index += 1
        }

        let p0 = points[index]
        let p1 = points[index + 1]
        let dx = p1.x - p0.x
        guard dx > 0 else { return p1.y }

        let t = (x - p0.x) / dx
        let t2 = t * t
        let t3 = t2 * t

        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2

        let m0 = slopes[index]
        let m1 = slopes[index + 1]
        let result = h00 * p0.y + h10 * dx * m0 + h01 * p1.y + h11 * dx * m1

        // 单调曲线不应越界；数值误差严格钳制。
        let lower = min(p0.y, p1.y)
        let upper = max(p0.y, p1.y)
        return min(max(result, lower), upper)
    }

    /// Fritsch–Carlson 单调斜率。
    private static func computeSlopes(_ points: [Point]) -> [Double] {
        let count = points.count
        guard count >= 2 else { return [Double](repeating: 0, count: count) }

        var deltas = [Double](repeating: 0, count: count - 1)
        for index in 0..<(count - 1) {
            let dx = points[index + 1].x - points[index].x
            deltas[index] = dx > 0
                ? (points[index + 1].y - points[index].y) / dx
                : 0
        }

        var slopes = [Double](repeating: 0, count: count)
        slopes[0] = deltas[0]
        slopes[count - 1] = deltas[count - 2]
        for index in 1..<(count - 1) {
            slopes[index] = (deltas[index - 1] + deltas[index]) / 2
        }

        for index in 0..<(count - 1) {
            if deltas[index] == 0 {
                slopes[index] = 0
                slopes[index + 1] = 0
                continue
            }
            let a = slopes[index] / deltas[index]
            let b = slopes[index + 1] / deltas[index]
            let sum = a * a + b * b
            if sum > 9 {
                let t = 3 / sum.squareRoot()
                slopes[index] = t * a * deltas[index]
                slopes[index + 1] = t * b * deltas[index]
            }
        }
        return slopes
    }
}
