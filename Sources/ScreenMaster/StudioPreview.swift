import SwiftUI
import AVFoundation
import ScreenCaptureKit
import Accelerate

/// All preview outputs are in memory only. Serialize start/stop per source
/// so a permission response or a slow device cannot reopen a closed preview.
@MainActor final class StudioPreview: ObservableObject {
    @Published private(set) var feeds: [String: PreviewFeed] = [:]
    static let systemKey = "system"
    private var stopping: [Task<Void, Never>] = []
    private var closed = false
    let enabled: Bool

    init(enabled: Bool = true) { self.enabled = enabled }

    func update(_ sources: BundleSources, refresh: Bool = false) {
        guard enabled, !closed else { return }
        var wanted = sources.cameras.map { ("video:" + $0.uniqueID, Optional($0), true) }
        wanted += sources.microphones.map { ("audio:" + $0.uniqueID, Optional($0), false) }
        if sources.systemAudio { wanted.append((Self.systemKey, nil, false)) }
        let keys = Set(wanted.map { $0.0 })
        for (key, feed) in feeds where refresh || !keys.contains(key) {
            feeds[key] = nil
            stopping.append(feed.stop())
        }
        for (key, device, video) in wanted where feeds[key] == nil {
            let feed = PreviewFeed()
            feeds[key] = feed
            feed.start(device: device, video: video, after: stopping)
        }
    }

    func close() async {
        closed = true
        for feed in feeds.values { stopping.append(feed.stop()) }
        feeds = [:]
        for task in stopping { await task.value }
        stopping = []
    }
}

@MainActor final class PreviewFeed: ObservableObject {
    @Published var cameraLayer: AVCaptureVideoPreviewLayer?
    @Published var level: Float = -60
    @Published var status: String? = "Connecting…"
    private let engine = PreviewEngine()
    private var startup: Task<Void, Never>?
    private var active = true
    private var decay: Task<Void, Never>?

    func start(device: AVCaptureDevice?, video: Bool, after pending: [Task<Void, Never>]) {
        engine.onPeak = { [weak self] db in
            guard let self, self.active else { return }
            self.status = nil
            self.level = max(db, self.level - 3)
            self.decay?.cancel()
            self.decay = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
                self?.level = -60
            }
        }
        engine.onError = { [weak self] message in self?.status = message }
        startup = Task {
            for task in pending { await task.value }
            guard active else { return }
            do {
                if let device {
                    let allowed = await AVCaptureDevice.requestAccess(for: video ? .video : .audio)
                    guard active else { return }
                    guard allowed else {
                        status = video ? "Allow Camera in Settings" : "Allow Microphone in Settings"
                        return
                    }
                    try await engine.configure(device, video: video)
                    guard active else { return }
                    if video {
                        let layer = AVCaptureVideoPreviewLayer(session: engine.session)
                        layer.videoGravity = .resizeAspect
                        cameraLayer = layer
                    }
                    try await engine.run()
                } else {
                    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                        status = "Allow Screen Recording in Settings"
                        return
                    }
                    try await engine.startSystem()
                }
                if active { status = nil }
            } catch {
                cameraLayer?.session = nil
                cameraLayer = nil
                status = error.localizedDescription
            }
        }
    }

    func stop() -> Task<Void, Never> {
        active = false
        decay?.cancel()
        return Task { [self, startup, engine] in
            await startup?.value
            cameraLayer?.session = nil
            cameraLayer = nil
            await engine.stop()
        }
    }
}

final class PreviewEngine: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, SCStreamOutput,
                           SCStreamDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "ScreenMaster.preview.audio")
    private var peak: Float = 0
    private var lastUpdate: TimeInterval = 0
    var onPeak: (@MainActor (Float) -> Void)?
    var onError: (@MainActor (String) -> Void)?

    func configure(_ device: AVCaptureDevice, video: Bool) async throws {
        let input = try AVCaptureDeviceInput(device: device)
        let unavailable = BundleError("Device unavailable")
        guard session.canAddInput(input) else { throw unavailable }
        session.addInput(input)
        if video {
            if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
        } else {
            let output = AVCaptureAudioDataOutput()
            output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
                                    AVLinearPCMBitDepthKey: 32, AVLinearPCMIsBigEndianKey: false]
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw unavailable }
            session.addOutput(output)
        }
    }

    func run() async throws {
        session.startRunning()
        guard session.isRunning else { throw BundleError("Device unavailable") }
    }

    func startSystem() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw BundleError("Display unavailable") }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        if let stream { try? await stream.stopCapture() }
        stream = nil
        if session.isRunning { session.stopRunning() }
        for input in session.inputs { session.removeInput(input) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in onError?("System audio stopped · Refresh") }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        if type == .audio { measure(sampleBuffer) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        measure(sampleBuffer)
    }

    // Both outputs provide native Float32 PCM. Use the loudest sample across
    // all channels and retain brief transients between UI refreshes.
    static func magnitude(_ sample: CMSampleBuffer) -> Float? {
        guard let format = sample.formatDescription?.audioStreamBasicDescription,
              format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return nil }
        return try? sample.withAudioBufferList { buffers, _ in
            var result: Float = 0
            for buffer in buffers {
                guard let data = buffer.mData, buffer.mDataByteSize > 0 else { continue }
                var value: Float = 0
                vDSP_maxmgv(data.assumingMemoryBound(to: Float.self), 1, &value,
                            vDSP_Length(buffer.mDataByteSize) / 4)
                result = max(result, value)
            }
            return result
        }
    }

    private func measure(_ sample: CMSampleBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let value = Self.magnitude(sample) else {
            if now - lastUpdate > 1 {
                lastUpdate = now
                Task { @MainActor in onError?("Unsupported audio format") }
            }
            return
        }
        peak = max(value, peak)
        guard now - lastUpdate >= 0.05 else { return }
        let db = 20 * log10(max(peak, 0.001))
        lastUpdate = now
        peak = 0
        Task { @MainActor in onPeak?(db) }
    }
}

struct CameraTile: View {
    @ObservedObject var feed: PreviewFeed
    let name: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Color.black
                if let layer = feed.cameraLayer {
                    CameraLayer(layer: layer)
                } else {
                    Text(feed.status ?? "Connecting…").font(.caption).padding(6)
                }
            }.aspectRatio(16/9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 8))
            Text(name).font(.caption).lineLimit(1).truncationMode(.middle).help(name)
        }
    }
}

private struct CameraLayer: NSViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = layer
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if nsView.layer !== layer { nsView.layer = layer }
    }
}

struct AudioMeter: View {
    @ObservedObject var feed: PreviewFeed
    var body: some View {
        if let status = feed.status {
            Text(status).font(.caption).lineLimit(1).help(status)
        } else {
            HStack(spacing: 8) {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    Capsule().fill(.white.opacity(0.14))
                    LinearGradient(stops: [.init(color: .mint, location: 0),
                                           .init(color: .green, location: 0.68),
                                           .init(color: .yellow, location: 0.8),
                                           .init(color: .red, location: 0.95)],
                                   startPoint: .leading, endPoint: .trailing)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: width * CGFloat(min(1, max(0, (feed.level + 60) / 60))))
                        }.clipShape(Capsule())
                }.frame(height: 6)
                Text(feed.level <= -60 ? "−∞ dBFS" : String(format: "%.0f dBFS", feed.level))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(feed.level >= -1 ? .red : .white)
                    .frame(width: 60, alignment: .trailing)
            }.help("Peak level · −60 to 0 dBFS")
        }
    }
}
