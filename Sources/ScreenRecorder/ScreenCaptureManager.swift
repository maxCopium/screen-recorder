import Foundation
import ScreenCaptureKit
import CoreMedia

protocol ScreenCaptureDelegate: AnyObject {
    func screenCaptureDidOutputVideo(_ sampleBuffer: CMSampleBuffer)
    func screenCaptureDidOutputAudio(_ sampleBuffer: CMSampleBuffer)
}

class ScreenCaptureManager: NSObject, @unchecked Sendable {
    private var stream: SCStream?
    private var streamOutput: StreamOutput?
    weak var delegate: ScreenCaptureDelegate?

    /// The actual capture dimensions (after scaling)
    private(set) var captureWidth: Int = 1920
    private(set) var captureHeight: Int = 1080

    func startCapture(display: SCDisplay) async throws {
        let filter = SCContentFilter(display: display, excludingWindows: [])

        // Scale down to 1080p — ScreenCaptureKit does this in hardware
        let aspect = Double(display.width) / Double(display.height)
        let targetHeight = 1080
        let targetWidth = Int(Double(targetHeight) * aspect)
        // Round to even numbers (required by H.264)
        captureWidth = targetWidth & ~1
        captureHeight = targetHeight & ~1

        let config = SCStreamConfiguration()
        config.width = captureWidth
        config.height = captureHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 8
        config.capturesAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true

        print("[ScreenCapture] Display: \(display.width)x\(display.height) -> Capture: \(captureWidth)x\(captureHeight)")

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        self.stream = stream

        let output = StreamOutput()
        output.owner = self
        self.streamOutput = output

        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "screen.video", qos: .userInteractive))
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: DispatchQueue(label: "screen.audio", qos: .userInteractive))

        try await stream.startCapture()
    }

    func stopCapture() {
        stream?.stopCapture { _ in }
        stream = nil
        streamOutput = nil
    }
}

private class StreamOutput: NSObject, SCStreamOutput {
    weak var owner: ScreenCaptureManager?

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete else {
                return
            }
            owner?.delegate?.screenCaptureDidOutputVideo(sampleBuffer)
        case .audio:
            owner?.delegate?.screenCaptureDidOutputAudio(sampleBuffer)
        case .microphone:
            break
        @unknown default:
            break
        }
    }
}
