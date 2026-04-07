import Foundation
import CoreImage
import CoreMedia
import CoreVideo
import CoreGraphics
import AppKit

/// High-performance compositor: uses memcpy for screen (fastest possible),
/// then draws only the small webcam overlay region via CGContext.
class CompositorService: @unchecked Sendable {
    private let screenWidth: Int
    private let screenHeight: Int
    private var pixelBufferPool: CVPixelBufferPool?
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    init(screenWidth: Int, screenHeight: Int) {
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        setupPixelBufferPool()
    }

    private func setupPixelBufferPool() {
        let poolAttrs: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 8,
        ]
        let bufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: screenWidth,
            kCVPixelBufferHeightKey as String: screenHeight,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        CVPixelBufferPoolCreate(nil, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &pixelBufferPool)
    }

    /// Composite from CMSampleBuffer (convenience wrapper)
    func composite(
        screenSample: CMSampleBuffer,
        webcamBuffer: CVPixelBuffer?,
        webcamSizePercent: Double,
        shape: WebcamShape
    ) -> CVPixelBuffer? {
        guard let screenPB = CMSampleBufferGetImageBuffer(screenSample) else { return nil }
        return composite(screenBuffer: screenPB, webcamBuffer: webcamBuffer, webcamSizePercent: webcamSizePercent, shape: shape)
    }

    /// Core composite: screen CVPixelBuffer + optional webcam overlay
    func composite(
        screenBuffer: CVPixelBuffer,
        webcamBuffer: CVPixelBuffer?,
        webcamSizePercent: Double,
        shape: WebcamShape
    ) -> CVPixelBuffer? {
        let screenPB = screenBuffer
        guard let pool = pixelBufferPool else { return nil }

        var outputBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outputBuffer)
        guard status == kCVReturnSuccess, let output = outputBuffer else { return nil }

        CVPixelBufferLockBaseAddress(screenPB, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(screenPB, .readOnly)
        }

        let outW = CVPixelBufferGetWidth(output)
        let outH = CVPixelBufferGetHeight(output)
        let outBPR = CVPixelBufferGetBytesPerRow(output)
        guard let outBase = CVPixelBufferGetBaseAddress(output) else { return nil }

        let screenW = CVPixelBufferGetWidth(screenPB)
        let screenH = CVPixelBufferGetHeight(screenPB)
        let screenBPR = CVPixelBufferGetBytesPerRow(screenPB)
        guard let screenBase = CVPixelBufferGetBaseAddress(screenPB) else { return nil }

        // FAST PATH: memcpy the screen pixels directly (no CGContext overhead)
        if screenBPR == outBPR && screenW == outW && screenH == outH {
            memcpy(outBase, screenBase, screenBPR * screenH)
        } else {
            // Row-by-row copy if strides differ
            let copyBytes = min(screenBPR, outBPR)
            let rows = min(screenH, outH)
            for row in 0..<rows {
                memcpy(outBase + row * outBPR, screenBase + row * screenBPR, copyBytes)
            }
        }

        // Only create CGContext for the webcam overlay region (small area)
        if let webcamPB = webcamBuffer {
            guard let ctx = CGContext(
                data: outBase,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: outBPR,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return output }

            drawWebcam(ctx: ctx, webcam: webcamPB, outW: outW, outH: outH, sizePercent: webcamSizePercent, shape: shape)
        }

        return output
    }

    private func drawWebcam(ctx: CGContext, webcam: CVPixelBuffer, outW: Int, outH: Int, sizePercent: Double, shape: WebcamShape) {
        CVPixelBufferLockBaseAddress(webcam, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(webcam, .readOnly) }

        let camW = CVPixelBufferGetWidth(webcam)
        let camH = CVPixelBufferGetHeight(webcam)
        let camBPR = CVPixelBufferGetBytesPerRow(webcam)
        guard let camBase = CVPixelBufferGetBaseAddress(webcam) else { return }

        // Create CGImage wrapping the pixel buffer memory (zero-copy, buffer is retained via CMSampleBuffer)
        guard let provider = CGDataProvider(dataInfo: nil, data: camBase, size: camBPR * camH,
                                             releaseData: { _, _, _ in }),
              let camImage = CGImage(
                width: camW, height: camH,
                bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: camBPR,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil, shouldInterpolate: true,
                intent: .defaultIntent
              ) else { return }

        let overlayW = CGFloat(outW) * sizePercent
        let overlayH = overlayW * CGFloat(camH) / CGFloat(camW)
        let padding: CGFloat = 20

        ctx.saveGState()

        switch shape {
        case .circle:
            let diameter = min(overlayW, overlayH)
            let circleRect = CGRect(x: padding, y: padding, width: diameter, height: diameter)
            ctx.addEllipse(in: circleRect)
            ctx.clip()
            let drawRect = CGRect(
                x: padding - (overlayW - diameter) / 2,
                y: padding - (overlayH - diameter) / 2,
                width: overlayW, height: overlayH
            )
            ctx.draw(camImage, in: drawRect)
            ctx.restoreGState()
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.4))
            ctx.setLineWidth(3)
            ctx.addEllipse(in: circleRect)
            ctx.strokePath()

        case .rounded:
            let cornerRadius: CGFloat = 16
            let rect = CGRect(x: padding, y: padding, width: overlayW, height: overlayH)
            let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            ctx.addPath(path)
            ctx.clip()
            ctx.draw(camImage, in: rect)
            ctx.restoreGState()
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.4))
            ctx.setLineWidth(3)
            ctx.addPath(path)
            ctx.strokePath()

        case .square:
            let rect = CGRect(x: padding, y: padding, width: overlayW, height: overlayH)
            ctx.draw(camImage, in: rect)
            ctx.restoreGState()
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.4))
            ctx.setLineWidth(3)
            ctx.stroke(rect)
        }
    }
}
