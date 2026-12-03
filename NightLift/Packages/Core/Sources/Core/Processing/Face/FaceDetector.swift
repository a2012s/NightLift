import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Vision

/// 人脸框（Vision 归一化坐标，原点左下）。
public struct FaceBox: Sendable, Equatable {
    public let boundingBox: CGRect

    public init(boundingBox: CGRect) {
        self.boundingBox = boundingBox
    }
}

/// 基于 Vision 的人脸检测（TR-3.5.10 / 4.2）。
///
/// - 检测在 512 px 长边的降采样图上执行，避免全分辨率耗时；
/// - 单次检测受 `AppConfiguration.Face.detectionTimeBudgetSeconds` 约束，
///   超时直接返回空结果，合成流程不等待（TR-3.5.11）。
public final class FaceDetector: @unchecked Sendable {

    private let context: CIContext
    private let queue = DispatchQueue(
        label: "com.nightlift.face-detection",
        qos: .userInitiated
    )

    public init(context: CIContext? = nil) {
        self.context = context ?? CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false
        ])
    }

    public func detect(
        in pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation = .up,
        timeBudget: TimeInterval = AppConfiguration.Face.detectionTimeBudgetSeconds
    ) -> [FaceBox] {
        guard let detectionFrame = makeDetectionFrame(from: pixelBuffer) else {
            return []
        }

        let result = DetectionResult()
        let semaphore = DispatchSemaphore(value: 0)
        let frameBox = PixelBufferBox(buffer: detectionFrame)
        queue.async {
            let request = VNDetectFaceRectanglesRequest()
            let handler = VNImageRequestHandler(
                cvPixelBuffer: frameBox.buffer,
                orientation: orientation,
                options: [:]
            )
            do {
                try handler.perform([request])
                result.store(request.results?.map(\.boundingBox) ?? [])
            } catch {
                result.store([])
            }
            semaphore.signal()
        }

        guard semaphore.wait(timeout: .now() + timeBudget) == .success else {
            return []
        }
        return result.load().map { FaceBox(boundingBox: $0) }
    }

    private func makeDetectionFrame(from pixelBuffer: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }

        let maximumDimension = 512.0
        let scale = min(1.0, maximumDimension / Double(max(width, height)))
        let targetWidth = max(1, Int(Double(width) * scale))
        let targetHeight = max(1, Int(Double(height) * scale))

        var output: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        guard CVPixelBufferCreate(
            nil,
            targetWidth,
            targetHeight,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &output
        ) == kCVReturnSuccess, let output else {
            return nil
        }

        let image = CIImage(cvPixelBuffer: pixelBuffer)
        context.render(
            image,
            to: output,
            bounds: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight),
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
        return output
    }
}

private final class PixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer

    init(buffer: CVPixelBuffer) {
        self.buffer = buffer
    }
}

private final class DetectionResult: @unchecked Sendable {
    private let lock = NSLock()
    private var boxes: [CGRect]?

    func store(_ boxes: [CGRect]) {
        lock.lock()
        self.boxes = boxes
        lock.unlock()
    }

    func load() -> [CGRect] {
        lock.lock()
        defer { lock.unlock() }
        return boxes ?? []
    }
}
