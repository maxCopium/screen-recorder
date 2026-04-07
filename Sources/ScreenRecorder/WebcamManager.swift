import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CoreGraphics

protocol WebcamDelegate: AnyObject {
    func webcamDidOutputAudio(_ sampleBuffer: CMSampleBuffer)
}

class WebcamManager: NSObject, @unchecked Sendable {
    private var captureSession: AVCaptureSession?
    private var outputDelegate: CaptureOutputDelegate?
    weak var delegate: WebcamDelegate?

    /// Thread-safe access to the latest webcam frame.
    /// Returns a retained CMSampleBuffer (keeps the pixel buffer alive).
    var latestSampleBuffer: CMSampleBuffer? {
        outputDelegate?.latestSampleBuffer
    }

    func startCapture() throws {
        let session = AVCaptureSession()
        session.sessionPreset = .medium

        // Video input (webcam)
        guard let camera = AVCaptureDevice.default(for: .video) else {
            throw WebcamError.noCameraFound
        }
        try camera.lockForConfiguration()

        // Find a ~480p format at 30fps
        var bestFormat: AVCaptureDevice.Format?
        var bestFrameRate: Double = 0
        var bestWidth: Int32 = 0
        for format in camera.formats {
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            if dims.width <= 640 {
                for range in format.videoSupportedFrameRateRanges {
                    let fps = min(range.maxFrameRate, 30.0)
                    if fps > bestFrameRate || (fps == bestFrameRate && dims.width > bestWidth) {
                        bestFrameRate = fps
                        bestFormat = format
                        bestWidth = dims.width
                    }
                }
            }
        }
        // Fallback
        if bestFormat == nil {
            for format in camera.formats {
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                if dims.width <= 1280 {
                    for range in format.videoSupportedFrameRateRanges {
                        if range.maxFrameRate > bestFrameRate {
                            bestFrameRate = range.maxFrameRate
                            bestFormat = format
                        }
                    }
                }
            }
        }
        if let format = bestFormat {
            camera.activeFormat = format
            let targetFPS: Int32 = 30
            camera.activeVideoMinFrameDuration = CMTime(value: 1, timescale: targetFPS)
            camera.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: targetFPS)
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            print("[Webcam] Format: \(dims.width)x\(dims.height) @ 30fps (device max: \(bestFrameRate)fps)")
        }
        camera.unlockForConfiguration()

        let videoInput = try AVCaptureDeviceInput(device: camera)
        if session.canAddInput(videoInput) {
            session.addInput(videoInput)
        }

        // Audio input (microphone)
        guard let mic = AVCaptureDevice.default(for: .audio) else {
            throw WebcamError.noMicrophoneFound
        }
        let audioInput = try AVCaptureDeviceInput(device: mic)
        if session.canAddInput(audioInput) {
            session.addInput(audioInput)
        }

        let delegate = CaptureOutputDelegate()
        delegate.owner = self
        self.outputDelegate = delegate

        // Video output
        let videoOutput = AVCaptureVideoDataOutput()
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(delegate, queue: DispatchQueue(label: "webcam.video", qos: .userInteractive))
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }

        // Mirror the webcam
        if let connection = videoOutput.connection(with: .video) {
            connection.isVideoMirrored = true
        }

        // Audio output
        let audioOutput = AVCaptureAudioDataOutput()
        audioOutput.setSampleBufferDelegate(delegate, queue: DispatchQueue(label: "webcam.audio", qos: .userInteractive))
        if session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
        }

        self.captureSession = session
        session.startRunning()
    }

    func stopCapture() {
        captureSession?.stopRunning()
        captureSession = nil
        outputDelegate = nil
    }
}

/// Retains the entire CMSampleBuffer so the pixel buffer stays valid across queues.
private class CaptureOutputDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    weak var owner: WebcamManager?
    private let lock = NSLock()
    private var _latestSampleBuffer: CMSampleBuffer?
    private var webcamFrameCount = 0

    /// Thread-safe accessor — returns a retained CMSampleBuffer
    var latestSampleBuffer: CMSampleBuffer? {
        lock.lock()
        let buf = _latestSampleBuffer
        lock.unlock()
        return buf
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output is AVCaptureVideoDataOutput {
            // Retain the entire sample buffer — this keeps the pixel buffer alive
            // CMSampleBuffer is reference-counted, so just storing it is sufficient
            lock.lock()
            _latestSampleBuffer = sampleBuffer
            webcamFrameCount += 1
            let count = webcamFrameCount
            lock.unlock()

            if count % 30 == 0 {
                print("[Webcam] frames delivered: \(count)")
            }
        } else if output is AVCaptureAudioDataOutput {
            owner?.delegate?.webcamDidOutputAudio(sampleBuffer)
        }
    }
}

enum WebcamError: LocalizedError {
    case noCameraFound
    case noMicrophoneFound

    var errorDescription: String? {
        switch self {
        case .noCameraFound: return "No camera found on this Mac"
        case .noMicrophoneFound: return "No microphone found on this Mac"
        }
    }
}
