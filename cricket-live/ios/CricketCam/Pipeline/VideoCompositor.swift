import CoreImage
import CoreVideo
import Foundation
import Metal

/// Burns the scorebar into each camera frame on the GPU and fixes the image orientation for
/// clip-on lenses that flip the picture. Output is exactly what goes to YouTube.
final class VideoCompositor: @unchecked Sendable {
    private let context: CIContext
    private let lock = NSLock()
    private var overlay: CIImage?
    private var rotate180 = false
    private var mirror = false
    private var outputSize = CGSize(width: 1920, height: 1080)
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    init() {
        let options: [CIContextOption: Any] = [
            // Pass camera pixels straight through — no colour-space conversion, no washed-out picture.
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    func setOverlay(_ image: CGImage?) {
        let ci = image.map { CIImage(cgImage: $0) }
        lock.lock()
        overlay = ci
        lock.unlock()
    }

    func setOrientation(rotate180: Bool, mirror: Bool) {
        lock.lock()
        self.rotate180 = rotate180
        self.mirror = mirror
        lock.unlock()
    }

    func setOutputSize(_ size: CGSize) {
        lock.lock()
        outputSize = size
        lock.unlock()
    }

    func process(_ input: CVPixelBuffer) -> CVPixelBuffer? {
        lock.lock()
        let ov = overlay
        let rot = rotate180
        let mir = mirror
        let size = outputSize
        lock.unlock()

        var image = CIImage(cvPixelBuffer: input)
        if rot && mir {
            image = image.oriented(.downMirrored)
        } else if rot {
            image = image.oriented(.down)
        } else if mir {
            image = image.oriented(.upMirrored)
        }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let sx = size.width / image.extent.width
        let sy = size.height / image.extent.height
        if abs(sx - 1) > 0.001 || abs(sy - 1) > 0.001 {
            image = image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        if let ov {
            let ox = size.width / ov.extent.width
            let oy = size.height / ov.extent.height
            image = ov.transformed(by: CGAffineTransform(scaleX: ox, y: oy)).composited(over: image)
        }

        guard let out = makeBuffer(size) else { return nil }
        context.render(image, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: nil)
        return out
    }

    private func makeBuffer(_ size: CGSize) -> CVPixelBuffer? {
        if pool == nil || poolSize != size {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            var newPool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &newPool)
            pool = newPool
            poolSize = size
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }
}
