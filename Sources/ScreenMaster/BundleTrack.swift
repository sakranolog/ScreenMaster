import AVFoundation
import ScreenCaptureKit

/// One writer and serial sample queue per source. A separate AVCaptureSession
/// per physical input avoids automatic connections between unrelated devices.
final class BundleTrack: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                         AVCaptureAudioDataOutputSampleBufferDelegate, SCStreamOutput, @unchecked Sendable {
    let url: URL
    let role: String
    let name: String
    let queue: DispatchQueue
    private let device: AVCaptureDevice?
    private var session: AVCaptureSession?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var earliest = CMTime.positiveInfinity
    private var last = CMTime.invalid
    private var first = CMTime.invalid
    var lastFileSeconds: Double { (last - first).seconds }
    private(set) var firstHost = CMTime.invalid
    private(set) var lastHost = CMTime.invalid
    private(set) var dropped = 0
    private(set) var failure: String?
    private(set) var interruption: String?

    init(url: URL, role: String, device: AVCaptureDevice? = nil) {
        self.url = url
        self.role = role
        self.device = device
        name = device?.localizedName ?? "System audio"
        queue = DispatchQueue(label: "ScreenMaster." + url.lastPathComponent)
    }

    func prepare() throws {
        guard let device else { return }
        let session = AVCaptureSession()
        let source = try AVCaptureDeviceInput(device: device)
        let unavailable = BundleError("Cannot record \(name). Check the connection or select fewer devices.")
        guard session.canAddInput(source) else { throw unavailable }
        session.addInput(source)
        if role == "camera" {
            if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw unavailable }
            session.addOutput(output)
        } else {
            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw unavailable }
            session.addOutput(output)
        }
        self.session = session
        session.startRunning()
        guard session.isRunning else { throw unavailable }
    }

    func arm(at time: CMTime) { queue.sync { earliest = time } }
    func halt() {
        if let session {
            if !session.isRunning || device?.isConnected == false {
                interruption = "Device stopped or disconnected"
            }
            session.stopRunning()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if earliest.isNumeric { dropped += 1 }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard earliest.isNumeric, let clock = session?.synchronizationClock else { return }
        let host = CMSyncConvertTime(sampleBuffer.presentationTimeStamp, from: clock,
                                     to: CMClockGetHostTimeClock())
        append(sampleBuffer, host: host)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        if type == .audio { append(sampleBuffer, host: sampleBuffer.presentationTimeStamp) }
    }

    // Encode on the source timebase. Keep the host-clock mapping at both ends
    // so the editor can account for independent audio device clock rates.
    func append(_ sample: CMSampleBuffer, host: CMTime) {
        let pts = sample.presentationTimeStamp
        guard host.isNumeric, host >= earliest, pts.isNumeric, CMSampleBufferDataIsReady(sample),
              failure == nil else { return }
        do {
            if writer == nil { try open(sample) }
            guard let writer, let input, writer.status == .writing else {
                throw writer?.error ?? BundleError("Encoder stopped")
            }
            guard (!last.isValid || pts > last), input.isReadyForMoreMediaData else {
                dropped += 1
                return
            }
            if !firstHost.isValid { writer.startSession(atSourceTime: pts) }
            guard input.append(sample) else { throw writer.error ?? BundleError("Write failed") }
            if !firstHost.isValid { firstHost = host; first = pts }
            last = pts
            lastHost = host
        } catch { failure = error.localizedDescription }
    }

    private func open(_ sample: CMSampleBuffer) throws {
        let video = role == "camera"
        let writer = try AVAssetWriter(outputURL: url, fileType: video ? .mp4 : .m4a)
        let settings: [String: Any]
        if video, let image = sample.imageBuffer {
            settings = [AVVideoCodecKey: AVVideoCodecType.h264,
                        AVVideoWidthKey: CVPixelBufferGetWidth(image),
                        AVVideoHeightKey: CVPixelBufferGetHeight(image)]
        } else if !video, let format = sample.formatDescription?.audioStreamBasicDescription {
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                        AVNumberOfChannelsKey: min(2, Int(format.mChannelsPerFrame)),
                        AVEncoderBitRateKey: 160000]
        } else { throw BundleError("Unsupported sample format") }
        let input = AVAssetWriterInput(mediaType: video ? .video : .audio, outputSettings: settings,
                                       sourceFormatHint: sample.formatDescription)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw BundleError("Unsupported encoder settings") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? BundleError("Encoder unavailable") }
        self.writer = writer
        self.input = input
    }

    func finish(discard: Bool) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.earliest = .positiveInfinity
                guard !discard, let writer = self.writer, writer.status == .writing,
                      self.firstHost.isValid else {
                    if self.writer?.status == .writing { self.writer?.cancelWriting() }
                    self.failure = self.failure ?? self.writer?.error?.localizedDescription ?? "No samples received"
                    continuation.resume()
                    return
                }
                self.input?.markAsFinished()
                writer.finishWriting {
                    if writer.status != .completed {
                        self.failure = writer.error?.localizedDescription ?? "Could not finish file"
                    }
                    continuation.resume()
                }
            }
        }
    }
}
