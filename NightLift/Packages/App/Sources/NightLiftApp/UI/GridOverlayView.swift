import SwiftUI

/// 三分法九宫格网格线（TR-3.7.8 ~ TR-3.7.10）。
///
/// - 独立 SwiftUI Overlay，不绘制进预览层；
/// - 线宽 1 pt 基准，按取景器宽度相对 390 pt 等比缩放，范围 [0.8, 1.6]；
/// - 覆盖整个取景器区域，zoom 变化时随布局刷新。
struct GridOverlayView: View {
    private static let referenceWidth: CGFloat = 390

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let scale = min(max(size.width / Self.referenceWidth, 0.8), 1.6)
            let lineWidth = 1.0 * scale

            Path { path in
                for index in 1...2 {
                    let x = size.width * CGFloat(index) / 3
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))

                    let y = size.height * CGFloat(index) / 3
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: lineWidth)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
