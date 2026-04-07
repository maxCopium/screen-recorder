import SwiftUI
import ScreenCaptureKit
import CoreMedia
import CoreImage
import AppKit

struct ContentView: View {
    @StateObject private var recorder = RecorderViewModel()

    var body: some View {
        VStack(spacing: 16) {
            Text("Screen Recorder")
                .font(.title.bold())

            // Preview
            ZStack {
                Color.black
                if let image = recorder.previewImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Text("Preview will appear here")
                        .foregroundColor(.gray)
                }
            }
            .frame(height: 220)
            .cornerRadius(10)

            // Settings
            VStack(spacing: 10) {
                HStack {
                    Text("Webcam size:")
                        .frame(width: 100, alignment: .leading)
                    Slider(value: $recorder.webcamSizePercent, in: 0.10...0.40, step: 0.02)
                    Text("\(Int(recorder.webcamSizePercent * 100))%")
                        .frame(width: 35)
                }

                HStack {
                    Text("Shape:")
                        .frame(width: 100, alignment: .leading)
                    Picker("", selection: $recorder.webcamShape) {
                        Text("Circle").tag(WebcamShape.circle)
                        Text("Rounded").tag(WebcamShape.rounded)
                        Text("Square").tag(WebcamShape.square)
                    }
                    .pickerStyle(.segmented)
                }

                HStack {
                    Text("Quality:")
                        .frame(width: 100, alignment: .leading)
                    Picker("", selection: $recorder.videoBitrate) {
                        Text("High").tag(5_000_000)
                        Text("Medium").tag(2_500_000)
                        Text("Low").tag(1_000_000)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .padding(.horizontal)

            // Timer
            if recorder.isRecording {
                HStack(spacing: 8) {
                    Circle()
                        .fill(.red)
                        .frame(width: 10, height: 10)
                        .opacity(recorder.dotOpacity)
                        .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: recorder.dotOpacity)
                    Text(recorder.timerString)
                        .font(.title2.monospacedDigit())
                        .foregroundColor(.red)
                }
            }

            // Controls
            HStack(spacing: 16) {
                if recorder.isRecording {
                    Button(action: { Task { await recorder.stopRecording() } }) {
                        Label("Stop", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .tint(.gray)
                } else {
                    Button(action: { Task { await recorder.startRecording() } }) {
                        Label("Start Recording", systemImage: "record.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
            .padding(.horizontal)

            if let error = recorder.errorMessage {
                Text(error)
                    .foregroundColor(.red)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            if let url = recorder.savedFileURL {
                HStack {
                    Text("Saved to Desktop")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .font(.caption)
                }
            }

            Spacer()
        }
        .padding()
        .frame(minWidth: 400, minHeight: 480)
        .onAppear {
            recorder.startDotAnimation()
        }
    }
}

// MARK: - ViewModel

enum WebcamShape: String, CaseIterable, Sendable {
    case circle, rounded, square
}

@MainActor
class RecorderViewModel: ObservableObject {
    @Published var isRecording = false
    @Published var previewImage: NSImage?
    @Published var timerString = "0:00"
    @Published var dotOpacity: Double = 1.0
    @Published var errorMessage: String?
    @Published var savedFileURL: URL?

    @Published var webcamSizePercent: Double = 0.22
    @Published var webcamShape: WebcamShape = .circle
    @Published var videoBitrate: Int = 2_500_000

    private var screenManager: ScreenCaptureManager?
    private var webcamManager: WebcamManager?
    private var compositor: CompositorService?
    private var writer: RecordingWriter?
    private var recordingBridge: RecordingBridge?
    private var timer: Timer?
    private var startTime: Date?

    func startDotAnimation() {
        dotOpacity = 0.3
    }

    func startRecording() async {
        errorMessage = nil
        savedFileURL = nil

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else {
                errorMessage = "No display found"
                return
            }

            // Compute capture resolution (1080p scaled to display aspect ratio)
            let aspect = Double(display.width) / Double(display.height)
            let captureH = 1080
            let captureW = Int(Double(captureH) * aspect) & ~1

            // Setup compositor at 1080p
            let compositor = CompositorService(screenWidth: captureW, screenHeight: captureH)
            self.compositor = compositor

            // Setup writer
            let desktopURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let timestamp = formatter.string(from: Date())
            let outputURL = desktopURL.appendingPathComponent("recording-\(timestamp).mov")

            let writer = try RecordingWriter(
                outputURL: outputURL,
                width: captureW,
                height: captureH,
                bitrate: videoBitrate
            )
            self.writer = writer

            // Setup webcam
            let webcamManager = WebcamManager()
            self.webcamManager = webcamManager

            // Setup screen capture
            let screenManager = ScreenCaptureManager()
            self.screenManager = screenManager

            // Create bridge and wire up delegates BEFORE starting capture
            let bridge = RecordingBridge(
                compositor: compositor,
                writer: writer,
                webcamManager: webcamManager,
                webcamSizePercent: webcamSizePercent,
                webcamShape: webcamShape
            )
            bridge.onPreviewFrame = { [weak self] nsImage in
                Task { @MainActor [weak self] in
                    self?.previewImage = nsImage
                }
            }
            self.recordingBridge = bridge
            screenManager.delegate = bridge
            webcamManager.delegate = bridge

            // Now start capturing
            try webcamManager.startCapture()
            try await screenManager.startCapture(display: display)

            // Start the 30fps compositing timer (decoupled from screen capture rate)
            bridge.startCompositing()

            isRecording = true
            startTime = Date()
            startTimer()

            print("[Recorder] Recording started -> \(outputURL.path)")

        } catch {
            errorMessage = error.localizedDescription
            print("[Recorder] Error: \(error)")
            cleanup()
        }
    }

    func stopRecording() async {
        isRecording = false
        timer?.invalidate()
        timer = nil

        // Stop compositing timer first, then captures
        recordingBridge?.stopCompositing()
        screenManager?.stopCapture()
        webcamManager?.stopCapture()

        if let writer = writer {
            await writer.finishWriting()
            savedFileURL = writer.outputURL
            print("[Recorder] Saved to \(writer.outputURL.path)")
        }

        cleanup()
    }

    private func cleanup() {
        screenManager = nil
        webcamManager = nil
        compositor = nil
        writer = nil
        recordingBridge = nil
    }

    private func startTimer() {
        let startTime = self.startTime
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            guard let start = startTime else { return }
            let elapsed = Int(Date().timeIntervalSince(start))
            let mins = elapsed / 60
            let secs = elapsed % 60
            Task { @MainActor [weak self] in
                self?.timerString = String(format: "%d:%02d", mins, secs)
            }
        }
    }
}

// MARK: - Bridge (connects capture callbacks to compositor + writer)

/// Timer-driven compositing bridge.
/// ScreenCaptureKit only delivers frames when pixels change (can be <10fps for static screens).
/// This bridge caches the latest screen frame and runs a 30fps timer to always composite
/// the latest screen + latest webcam, ensuring smooth webcam overlay regardless of screen activity.
class RecordingBridge: @unchecked Sendable, ScreenCaptureDelegate, WebcamDelegate {
    private let compositor: CompositorService
    private let writer: RecordingWriter
    private weak var webcamManager: WebcamManager?
    private let webcamSizePercent: Double
    private let webcamShape: WebcamShape

    // Cached latest screen frame — we store the CMSampleBuffer to keep pixel buffer alive via ARC
    private let frameLock = NSLock()
    private var latestScreenSample: CMSampleBuffer?
    private var sessionStartTime: CMTime?

    // 30fps compositing timer
    private var compositeTimer: DispatchSourceTimer?
    private let compositeQueue = DispatchQueue(label: "compositor.timer", qos: .userInteractive)
    private var frameCount = 0

    var onPreviewFrame: ((NSImage) -> Void)?

    init(compositor: CompositorService, writer: RecordingWriter, webcamManager: WebcamManager, webcamSizePercent: Double, webcamShape: WebcamShape) {
        self.compositor = compositor
        self.writer = writer
        self.webcamManager = webcamManager
        self.webcamSizePercent = webcamSizePercent
        self.webcamShape = webcamShape
    }

    /// Start the 30fps compositing timer
    func startCompositing() {
        let timer = DispatchSource.makeTimerSource(queue: compositeQueue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30.0, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.compositeFrame()
        }
        compositeTimer = timer
        timer.resume()
        print("[Bridge] 30fps compositing timer started")
    }

    func stopCompositing() {
        compositeTimer?.cancel()
        compositeTimer = nil
    }

    // Called by ScreenCaptureKit when screen content changes — just cache the sample buffer
    func screenCaptureDidOutputVideo(_ sampleBuffer: CMSampleBuffer) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        frameLock.lock()
        latestScreenSample = sampleBuffer  // ARC retains the sample buffer + its pixel buffer
        if sessionStartTime == nil {
            sessionStartTime = pts
        }
        frameLock.unlock()
    }

    // 30fps timer callback — composite latest screen + webcam
    private func compositeFrame() {
        // Get the latest screen sample buffer (ARC keeps it alive)
        frameLock.lock()
        guard let screenSample = latestScreenSample, let startTime = sessionStartTime else {
            frameLock.unlock()
            return
        }
        frameLock.unlock()

        guard let screenPB = CMSampleBufferGetImageBuffer(screenSample) else { return }

        // Get the latest webcam frame
        let webcamSample = webcamManager?.latestSampleBuffer
        let webcamPB = webcamSample.flatMap { CMSampleBufferGetImageBuffer($0) }

        // Generate a smooth presentation time based on frame count
        // This ensures consistent 30fps in the output regardless of screen capture rate
        let frameDuration = CMTime(value: 1, timescale: 30)
        let presentationTime = CMTimeAdd(startTime, CMTimeMultiply(frameDuration, multiplier: Int32(frameCount)))

        guard let composited = compositor.composite(
            screenBuffer: screenPB,
            webcamBuffer: webcamPB,
            webcamSizePercent: webcamSizePercent,
            shape: webcamShape
        ) else { return }

        // Write to file
        writer.appendVideoBuffer(composited, presentationTime: presentationTime)

        frameCount += 1
        if frameCount % 90 == 0 {
            print("[Bridge] frame \(frameCount) (30fps timer), webcam=\(webcamPB != nil)")
        }

        // Update preview every 30th frame (~1fps)
        if frameCount % 30 == 0, let onPreviewFrame = onPreviewFrame {
            CVPixelBufferLockBaseAddress(composited, .readOnly)
            let w = CVPixelBufferGetWidth(composited)
            let h = CVPixelBufferGetHeight(composited)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(composited)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let base = CVPixelBufferGetBaseAddress(composited),
               let ctx = CGContext(
                data: base, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            ), let cgImage = ctx.makeImage() {
                let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: w / 2, height: h / 2))
                onPreviewFrame(nsImage)
            }
            CVPixelBufferUnlockBaseAddress(composited, .readOnly)
        }
    }

    // Called on screen capture queue for system audio
    func screenCaptureDidOutputAudio(_ sampleBuffer: CMSampleBuffer) {
        writer.appendSystemAudio(sampleBuffer)
    }

    // Called on webcam audio queue for mic audio
    func webcamDidOutputAudio(_ sampleBuffer: CMSampleBuffer) {
        writer.appendMicAudio(sampleBuffer)
    }
}
