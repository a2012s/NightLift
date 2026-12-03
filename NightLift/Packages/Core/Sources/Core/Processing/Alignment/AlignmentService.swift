import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

/// 配准方式（TR-3.4.1）。
public enum AlignmentMethod: String, Sendable, Equatable {
    case homography
    case translation
    case identity
}

/// 配准结果。
public struct AlignmentResult: Sendable, Equatable {
    /// 全分辨率、参考帧 → 浮动帧、原点左上的变换（着色器使用，TR-3.4.7）。
    public let transform: Matrix3x3
    public let method: AlignmentMethod
    /// A/B 校验后的帧间平均亮度差；单位矩阵时为未对齐误差。
    public let meanBrightnessError: Double

    public init(transform: Matrix3x3, method: AlignmentMethod, meanBrightnessError: Double) {
        self.transform = transform
        self.method = method
        self.meanBrightnessError = meanBrightnessError
    }

    public static let identity = AlignmentResult(
        transform: .identity,
        method: .identity,
        meanBrightnessError: 0
    )
}

/// 配准服务协议（TR-3.1.1）。
public protocol AlignmentServicing: Sendable {
    func align(reference: CVPixelBuffer, floating: CVPixelBuffer) throws -> AlignmentResult
}

/// 两级配准服务（3.4）。
///
/// 1. 1/4 Lanczos 降采样（不做色彩空间转换）；
/// 2. 单应性优先，失败退平移；
/// 3. 四角位移合理性校验（画幅长边 12%）；
/// 4. A/B 兜底：变换后亮度差更大则退回单位矩阵。
public final class AlignmentService: AlignmentServicing, @unchecked Sendable {

    private let context: CIContext
    private let pool = DownsampleBufferPool()
    private let scale = AppConfiguration.Alignment.downsampleScale

    public init() {
        context = CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false
        ])
    }

    public func align(reference: CVPixelBuffer, floating: CVPixelBuffer) throws -> AlignmentResult {
        let width = CVPixelBufferGetWidth(reference)
        let height = CVPixelBufferGetHeight(reference)
        guard width > 0, height > 0 else {
            throw NightError.alignmentFailed(validFrameCount: 0)
        }

        let referenceSmall = try downsample(reference)
        let floatingSmall = try downsample(floating)

        let candidates: [(AlignmentMethod, Matrix3x3?)] = [
            (.homography, homographyTransform(reference: referenceSmall, floating: floatingSmall)),
            (.translation, translationTransform(reference: referenceSmall, floating: floatingSmall))
        ]

        let identityError = meanBrightnessError(
            reference: referenceSmall,
            floating: floatingSmall,
            transform: nil,
            fullWidth: width,
            fullHeight: height
        ) ?? .infinity

        for (method, visionTransform) in candidates {
            guard let visionTransform,
                  let shaderTransform = CoordinateConverter.shaderTransform(
                      fromVision: visionTransform,
                      width: width,
                      height: height
                  ),
                  CoordinateConverter.isPlausible(shaderTransform, width: width, height: height) else {
                continue
            }

            guard let error = meanBrightnessError(
                reference: referenceSmall,
                floating: floatingSmall,
                transform: shaderTransform,
                fullWidth: width,
                fullHeight: height
            ), error < identityError else {
                // TR-3.4.9：变换后误差更大，改用单位矩阵（并继续尝试下一级）。
                continue
            }

            return AlignmentResult(
                transform: shaderTransform,
                method: method,
                meanBrightnessError: error
            )
        }

        return AlignmentResult(
            transform: .identity,
            method: .identity,
            meanBrightnessError: identityError.isFinite ? identityError : 0
        )
    }

    // MARK: - Vision

    private func homographyTransform(
        reference: CVPixelBuffer,
        floating: CVPixelBuffer
    ) -> Matrix3x3? {
        let request = VNHomographicImageRegistrationRequest(
            targetedCVPixelBuffer: floating,
            options: [:]
        )
        let handler = VNImageRequestHandler(cvPixelBuffer: reference, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first as? VNImageHomographicAlignmentObservation else {
            return nil
        }

        let transform = observation.warpTransform
        return Matrix3x3(
            m11: Double(transform.columns.0.x),
            m12: Double(transform.columns.1.x),
            m13: Double(transform.columns.2.x),
            m21: Double(transform.columns.0.y),
            m22: Double(transform.columns.1.y),
            m23: Double(transform.columns.2.y),
            m31: Double(transform.columns.0.z),
            m32: Double(transform.columns.1.z),
            m33: Double(transform.columns.2.z)
        )
    }

    private func translationTransform(
        reference: CVPixelBuffer,
        floating: CVPixelBuffer
    ) -> Matrix3x3? {
        let request = VNTranslationalImageRegistrationRequest(
            targetedCVPixelBuffer: floating,
            options: [:]
        )
        let handler = VNImageRequestHandler(cvPixelBuffer: reference, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first as? VNImageTranslationAlignmentObservation else {
            return nil
        }

        let transform = observation.alignmentTransform
        return Matrix3x3(
            m11: Double(transform.a),
            m12: Double(transform.c),
            m13: Double(transform.tx),
            m21: Double(transform.b),
            m22: Double(transform.d),
            m23: Double(transform.ty),
            m31: 0,
            m32: 0,
            m33: 1
        )
    }

    // MARK: - 降采样

    private func downsample(_ pixelBuffer: CVPixelBuffer) throws -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let targetWidth = max(Int((Double(width) * scale).rounded()), 1)
        let targetHeight = max(Int((Double(height) * scale).rounded()), 1)

        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let scaled = input.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale,
            kCIInputAspectRatioKey: 1.0
        ])

        let output = try pool.makeBuffer(width: targetWidth, height: targetHeight)
        let bounds = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        // colorSpace 传 nil：不执行色彩空间转换（TR-3.4.4）。
        context.render(scaled, to: output, bounds: bounds, colorSpace: nil)
        return output
    }

    // MARK: - A/B 误差

    /// 按 4 像素网格采样平均亮度绝对差（TR-3.4.10）。
    ///
    /// `transform` 为全分辨率参考→浮动变换；nil 表示不对齐。
    private func meanBrightnessError(
        reference: CVPixelBuffer,
        floating: CVPixelBuffer,
        transform: Matrix3x3?,
        fullWidth: Int,
        fullHeight: Int
    ) -> Double? {
        guard CVPixelBufferLockBaseAddress(reference, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(reference, .readOnly) }

        guard CVPixelBufferLockBaseAddress(floating, .readOnly) == kCVReturnSuccess else {
            return nil
        }
        defer { CVPixelBufferUnlockBaseAddress(floating, .readOnly) }

        guard let referenceBase = CVPixelBufferGetBaseAddress(reference),
              let floatingBase = CVPixelBufferGetBaseAddress(floating) else {
            return nil
        }

        let width = CVPixelBufferGetWidth(reference)
        let height = CVPixelBufferGetHeight(reference)
        let referenceRow = CVPixelBufferGetBytesPerRow(reference)
        let floatingRow = CVPixelBufferGetBytesPerRow(floating)
        let floatingWidth = CVPixelBufferGetWidth(floating)
        let floatingHeight = CVPixelBufferGetHeight(floating)

        let referenceBytes = referenceBase.assumingMemoryBound(to: UInt8.self)
        let floatingBytes = floatingBase.assumingMemoryBound(to: UInt8.self)

        func luma(_ bytes: UnsafePointer<UInt8>, _ x: Int, _ y: Int, _ row: Int) -> Double {
            let offset = y * row + x * 4
            let b = Double(bytes[offset])
            let g = Double(bytes[offset + 1])
            let r = Double(bytes[offset + 2])
            return 0.114 * b + 0.587 * g + 0.299 * r
        }

        var sum = 0.0
        var count = 0

        var y = 0
        while y < height {
            var x = 0
            while x < width {
                var targetX = x
                var targetY = y

                if let transform {
                    let fullPoint = CGPoint(
                        x: Double(x) / scale,
                        y: Double(y) / scale
                    )
                    guard let mapped = transform.applying(to: fullPoint) else {
                        x += 4
                        continue
                    }
                    targetX = Int((mapped.x * scale).rounded())
                    targetY = Int((mapped.y * scale).rounded())
                }

                if targetX >= 0, targetX < floatingWidth, targetY >= 0, targetY < floatingHeight {
                    let referenceLuma = luma(referenceBytes, x, y, referenceRow)
                    let floatingLuma = luma(floatingBytes, targetX, targetY, floatingRow)
                    sum += abs(referenceLuma - floatingLuma)
                    count += 1
                }

                x += 4
            }
            y += 4
        }

        guard count > 0 else { return nil }
        return sum / Double(count)
    }
}

/// 1/4 降采样缓冲池（TR-3.4.6）。
private final class DownsampleBufferPool: @unchecked Sendable {

    private var pool: CVPixelBufferPool?
    private var width = 0
    private var height = 0
    private let lock = NSLock()

    func makeBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        lock.lock()
        defer { lock.unlock() }

        if pool == nil || self.width != width || self.height != height {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            var newPool: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(
                nil,
                nil,
                attributes as CFDictionary,
                &newPool
            )
            guard status == kCVReturnSuccess, let newPool else {
                throw NightError.outOfMemory(stage: "alignmentDownsamplePool")
            }
            pool = newPool
            self.width = width
            self.height = height
        }

        var buffer: CVPixelBuffer?
        guard let pool else {
            throw NightError.outOfMemory(stage: "alignmentDownsamplePool")
        }
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw NightError.outOfMemory(stage: "alignmentDownsampleBuffer")
        }
        return buffer
    }
}
