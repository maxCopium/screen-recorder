import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

class RecordingWriter: @unchecked Sendable {
    let outputURL: URL
    private let assetWriter: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let micAudioInput: AVAssetWriterInput
    private let systemAudioInput: AVAssetWriterInput
    private let pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor
    private var isSessionStarted = false
    private var videoFrameCount = 0
    private var micSampleCount = 0
    private var sysSampleCount = 0
    private let lock = NSLock()

    init(outputURL: URL, width: Int, height: Int, bitrate: Int) throws {
        self.outputURL = outputURL

        try? FileManager.default.removeItem(at: outputURL)

        assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mov)

        // Video input
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoMaxKeyFrameIntervalKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ]
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
        pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: sourcePixelBufferAttributes
        )

        // Mic audio - encode to AAC
        let micAudioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128000,
        ]
        micAudioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: micAudioSettings)
        micAudioInput.expectsMediaDataInRealTime = true

        // System audio - encode to AAC
        let sysAudioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128000,
        ]
        systemAudioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: sysAudioSettings)
        systemAudioInput.expectsMediaDataInRealTime = true

        let canAddVideo = assetWriter.canAdd(videoInput)
        let canAddMic = assetWriter.canAdd(micAudioInput)
        let canAddSys = assetWriter.canAdd(systemAudioInput)
        print("[RecordingWriter] canAdd — video: \(canAddVideo), mic: \(canAddMic), sys: \(canAddSys)")

        if canAddVideo { assetWriter.add(videoInput) }
        if canAddMic { assetWriter.add(micAudioInput) }
        if canAddSys { assetWriter.add(systemAudioInput) }

        print("[RecordingWriter] Writer created for \(outputURL.lastPathComponent) (\(width)x\(height))")
    }

    private func ensureSessionStarted(at time: CMTime) {
        if !isSessionStarted {
            guard assetWriter.startWriting() else {
                print("[RecordingWriter] FAILED to start writing: \(assetWriter.error?.localizedDescription ?? "unknown")")
                return
            }
            assetWriter.startSession(atSourceTime: time)
            isSessionStarted = true
            print("[RecordingWriter] Session started at \(time.seconds)s, status: \(assetWriter.status.rawValue)")
        }
    }

    func appendVideoBuffer(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        lock.lock()
        defer { lock.unlock() }

        ensureSessionStarted(at: presentationTime)
        guard isSessionStarted, assetWriter.status == .writing else {
            if assetWriter.status == .failed {
                print("[RecordingWriter] Writer failed: \(assetWriter.error?.localizedDescription ?? "unknown")")
            }
            return
        }

        if videoInput.isReadyForMoreMediaData {
            let success = pixelBufferAdaptor.append(pixelBuffer, withPresentationTime: presentationTime)
            if success {
                videoFrameCount += 1
                if videoFrameCount % 30 == 0 {
                    print("[RecordingWriter] Video frames: \(videoFrameCount)")
                }
            } else {
                print("[RecordingWriter] Failed to append video frame, status: \(assetWriter.status.rawValue), error: \(assetWriter.error?.localizedDescription ?? "none")")
            }
        }
    }

    func appendMicAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }

        guard isSessionStarted, assetWriter.status == .writing else { return }

        if micAudioInput.isReadyForMoreMediaData {
            let success = micAudioInput.append(sampleBuffer)
            if success {
                micSampleCount += 1
            } else if micSampleCount == 0 {
                print("[RecordingWriter] Failed to append mic audio, status: \(assetWriter.status.rawValue), error: \(assetWriter.error?.localizedDescription ?? "none")")
            }
        }
    }

    func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }

        guard isSessionStarted, assetWriter.status == .writing else { return }

        if systemAudioInput.isReadyForMoreMediaData {
            let success = systemAudioInput.append(sampleBuffer)
            if success {
                sysSampleCount += 1
            } else if sysSampleCount == 0 {
                print("[RecordingWriter] Failed to append sys audio, status: \(assetWriter.status.rawValue), error: \(assetWriter.error?.localizedDescription ?? "none")")
            }
        }
    }

    func finishWriting() async {
        let started = lock.withLock { isSessionStarted }
        guard started else {
            print("[RecordingWriter] Nothing was written — session never started")
            return
        }

        print("[RecordingWriter] Finishing... video:\(videoFrameCount) mic:\(micSampleCount) sys:\(sysSampleCount)")

        videoInput.markAsFinished()
        micAudioInput.markAsFinished()
        systemAudioInput.markAsFinished()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            assetWriter.finishWriting {
                print("[RecordingWriter] Done. Status: \(self.assetWriter.status.rawValue), error: \(self.assetWriter.error?.localizedDescription ?? "none")")
                continuation.resume()
            }
        }
    }
}
