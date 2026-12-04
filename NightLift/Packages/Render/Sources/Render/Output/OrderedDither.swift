import CoreImage
import Foundation

/// 8 位量化前的有序抖动（ordered dither）。
///
/// 目的：抵消 sRGB 编码域落到 8 位时的量化断层。暗部渐变段每个编码步长对应的
/// 亮度差最小，人眼最容易看出「一圈一圈」的阶跃；叠加半个步长的伪随机偏移后，
/// 阶跃被打散成不相关噪点，观感上等价于多出一位精度。
///
/// 为什么是 4×4 Bayer 有序抖动，而不是随机噪声：
/// - 随机方案此前用 `CIRandomGenerator` 生成一张与成片等大的随机图再叠加，每帧
///   都要分配并往返一次全尺寸缓冲，真机上疑似导致成片渲染失败（已摘除）；
/// - 有序抖动的阈值只由像素坐标决定，在 kernel 里用纯算术算出来，**零全尺寸
///   缓冲**，也不需要纹理读写。
///
/// 落点（顺序不能动）：必须放在最终 `CIColorClamp[blackFloor, ceiling]` **之后**、
/// `createCGImage(.RGBA8)` **之前**。若放在钳制之前，正向偏移被 ceiling 削平、
/// 负向偏移被 blackFloor 削平，暗部上下两端都被吃掉，等于白加。
///
/// 实现说明：走 Core Image Kernel Language 的 `CIColorKernel`（运行时编译，执行
/// 后端仍是 Metal）。不用随包 `.metal` + metallib 的原因是本机未安装 Metal
/// Toolchain，无法离线编译着色器；本包的 Metal 着色器同样统一走运行时编译。
public enum OrderedDither {

    /// 半个 8 位步长（1/255）作为抖动峰值。
    public static let step: Float = 1.0 / 255.0

    /// 阈值矩阵索引由 `destCoord()` 直接算出，全程无缓冲、无采样。
    ///
    /// 4×4 Bayer 矩阵（行列自左上起）：
    /// ```
    ///   0   8   2  10
    ///  12   4  14   6
    ///   3  11   1   9
    ///  15   7  13   5
    /// ```
    /// 该矩阵由 2×2 递归构造 `M4 = 4·M2(x1,y1) + M2(x0,y0)`，
    /// 其中 `M2(x,y) = 2x + 3y - 4xy`。注意 **坐标的低位参与高权重的 2×2 块索引、
    /// 高位负责块内偏移**（Bayer 的位序与传统写作顺序相反），所以
    /// `x1 = x mod 2` 才是「高位」那一项，写成 `x / 2` 会得到转置变体、
    /// 与上面这张经典矩阵对不上。于是不必写常量数组，直接算：
    /// `m = 4(2x1 + 3y1 - 4x1y1) + (2x0 + 3y0 - 4x0y0)`。
    private static let kernelSource = """
    kernel vec4 nightliftOrderedDither(__sample src) {
        vec2 p = floor(destCoord());
        // 取模用 x - 4·floor(x/4)，避免 GLSL mod 对负坐标返回负值。
        float x = p.x - 4.0 * floor(p.x * 0.25);
        float y = p.y - 4.0 * floor(p.y * 0.25);
        // 低位（x mod 2）用在高权重项上，见上方位序说明。
        float x1 = x - 2.0 * floor(x * 0.5);
        float y1 = y - 2.0 * floor(y * 0.5);
        float x0 = floor(x * 0.5);
        float y0 = floor(y * 0.5);

        float m = 4.0 * (2.0 * x1 + 3.0 * y1 - 4.0 * x1 * y1)
                + (2.0 * x0 + 3.0 * y0 - 4.0 * x0 * y0);

        // (m + 0.5) / 16 ∈ [0.03125, 0.96875]，减 0.5 后落在 ±0.5 个步长内，
        // 再除以 255 换成编码域数值偏移。均值约为 0，不改变整体亮度。
        float offset = ((m + 0.5) / 16.0 - 0.5) / 255.0;

        vec3 rgb = clamp(src.rgb + vec3(offset), 0.0, 1.0);
        return vec4(rgb, src.a);
    }
    """

    /// kernel 编译一次复用；编译失败时为 nil，后续一律降级为不加抖动。
    private static let kernel: CIColorKernel? = CIColorKernel(source: kernelSource)

    /// kernel 是否可用（供测试与诊断；不可用时输出链路仍能出片，只是没有抖动）。
    public static var isAvailable: Bool { kernel != nil }

    /// 对已钳制到编码范围、尚未量化的图像叠加有序抖动。
    ///
    /// - Parameter image: 输入图像（应已在 sRGB 编码域，且已完成黑位/白点钳制）。
    /// - Returns: 抖动后的图像；kernel 不可用或 extent 非法时原样返回。
    public static func apply(to image: CIImage) -> CIImage {
        guard let kernel else { return image }
        let extent = image.extent
        guard !extent.isEmpty, extent.isInfinite == false else { return image }
        return kernel.apply(extent: extent, arguments: [image]) ?? image
    }

    /// 给定像素坐标（矩阵左上角为原点）的阈值，[0,1) 内均匀铺开 16 个电平。
    /// 与 kernel 内算式保持一致的 Swift 镜像，供测试核对矩阵形状。
    public static func threshold(x: Int, y: Int) -> Double {
        let px = ((x % 4) + 4) % 4
        let py = ((y % 4) + 4) % 4
        let x1 = px % 2
        let x0 = px / 2
        let y1 = py % 2
        let y0 = py / 2
        let m = 4 * (2 * x1 + 3 * y1 - 4 * x1 * y1) + (2 * x0 + 3 * y0 - 4 * x0 * y0)
        return (Double(m) + 0.5) / 16.0
    }

    /// 给定像素坐标的编码域偏移，落在 ±半个 8 位步长内。
    public static func offset(x: Int, y: Int) -> Double {
        (threshold(x: x, y: y) - 0.5) / 255.0
    }
}
