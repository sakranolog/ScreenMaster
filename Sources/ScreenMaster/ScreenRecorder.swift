import AppKit
import AVFoundation
import ScreenCaptureKit

// MARK: - Engine

/// Records one region of one display to an H.264 MP4: ScreenCaptureKit
/// stream → AVAssetWriter. ScreenMaster's own windows are left out of the
/// video, except the ones listed in `includedWindowNumbers` (the annotation
/// overlay, which should be burned in).
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate {

    enum RecorderError: LocalizedError {
        case displayNotFound
        case noFrames
        case writerFailed(String)

        var errorDescription: String? {
            switch self {
            case .displayNotFound: return "The display to record is no longer available."
            case .noFrames: return "No video frames were captured."
            case .writerFailed(let reason): return "Couldn't write the video: \(reason)"
            }
        }
    }

    let outputURL: URL
    let bundle: EditingBundle?
    private(set) var firstPTS = CMTime.invalid
    var interruption: String?
    /// Called on the main queue if the stream dies mid-recording.
    var onStreamError: ((Error) -> Void)?

    private let queue = DispatchQueue(label: "ScreenMaster.recorder")
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?

    // Touched only on `queue`.
    private var sessionStarted = false
    private var lastPTS: CMTime = .invalid
    private var lastPixelBuffer: CVPixelBuffer?

    init(outputURL: URL, bundle: EditingBundle? = nil) {
        self.bundle = bundle
        self.outputURL = outputURL
    }

    /// - Parameters:
    ///   - sourceRect: region in the display's own point space (top-left origin).
    ///   - pixelSize: output video size in pixels (must be even).
    func start(displayID: CGDirectDisplayID, sourceRect: CGRect, pixelSize: CGSize,
               fps: Int, includedWindowNumbers: Set<Int>) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw RecorderError.displayNotFound
        }

        // Hide all of ScreenMaster (border, stop pill, HUDs, tooltips…) but keep
        // the annotation overlay so arrows/boxes appear in the video.
        let myPID = ProcessInfo.processInfo.processIdentifier
        let myApps = content.applications.filter { $0.processID == myPID }
        let kept = content.windows.filter { includedWindowNumbers.contains(Int($0.windowID)) }
        let filter = SCContentFilter(display: display, excludingApplications: myApps,
                                     exceptingWindows: kept)

        let width = Int(pixelSize.width), height = Int(pixelSize.height)
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = true
        config.queueDepth = fps > 30 ? 8 : 6

        if bundle?.system != nil {
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48000
            config.channelCount = 2
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        // ~0.1 bits per pixel per frame: 1080p60 ≈ 12 Mbps, 4K60 ≈ 50 Mbps.
        let bitRate = max(1_500_000, Int(Double(width * height * fps) * 0.1))
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                           sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw RecorderError.writerFailed("bad video settings") }
        writer.add(input)
        guard writer.startWriting() else {
            throw RecorderError.writerFailed(writer.error?.localizedDescription ?? "unknown")
        }
        self.writer = writer
        self.input = input
        self.adaptor = adaptor

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if let system = bundle?.system {
            try stream.addStreamOutput(system, type: .audio, sampleHandlerQueue: system.queue)
        }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        bundle?.tracks.forEach { $0.arm(at: now) }
        try await stream.startCapture()
        self.stream = stream
    }

    /// Stop and finalize the file. Completion fires on the main queue.
    func stop(completion: @escaping (Result<URL, Error>) -> Void) {
        let stopTime = CMClockGetTime(CMClockGetHostTimeClock())
        let stream = self.stream
        self.stream = nil
        Task {
            try? await stream?.stopCapture()
            self.queue.async { self.finish(at: stopTime, completion: completion) }
        }
    }

    /// Stop and delete whatever was written.
    func discard() {
        stop { [outputURL, bundle] _ in
            Task {
                await bundle?.finishTracks(discard: true)
                try? FileManager.default.removeItem(at: bundle?.folder ?? outputURL)
            }
        }
    }

    private func finish(at stopTime: CMTime, completion: @escaping (Result<URL, Error>) -> Void) {
        func done(_ result: Result<URL, Error>) {
            DispatchQueue.main.async { completion(result) }
        }
        guard let writer, let input else { return done(.failure(RecorderError.noFrames)) }
        guard sessionStarted, writer.status == .writing else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            return done(.failure(writer.error ?? RecorderError.noFrames))
        }
        // ScreenCaptureKit only sends frames when something changes; repeat the
        // last one at the stop time so a still ending keeps its full length.
        if let pixelBuffer = lastPixelBuffer, stopTime > lastPTS, input.isReadyForMoreMediaData {
            adaptor?.append(pixelBuffer, withPresentationTime: stopTime)
        }
        lastPixelBuffer = nil
        input.markAsFinished()
        writer.finishWriting { [outputURL] in
            if writer.status == .completed {
                done(.success(outputURL))
            } else {
                done(.failure(RecorderError.writerFailed(
                    writer.error?.localizedDescription ?? "unknown")))
            }
        }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(
                  sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer,
              let writer, writer.status == .writing,
              let input, let adaptor
        else { return }

        let pts = sampleBuffer.presentationTimeStamp
        guard input.isReadyForMoreMediaData else { return }
        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
        } else if lastPTS.isValid, pts <= lastPTS {
            return
        }
        if adaptor.append(pixelBuffer, withPresentationTime: pts) {
            if !firstPTS.isValid { firstPTS = pts }
            lastPTS = pts
            lastPixelBuffer = pixelBuffer
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in self?.onStreamError?(error) }
    }
}

// MARK: - Controller

/// Owns one recording from countdown to saved file: the on-screen chrome
/// (dashed border, stop pill, annotation overlay), the menu-bar timer, and
/// the engine. Only one recording runs at a time.
final class RecordingController {

    static let shared = RecordingController()

    enum State: Equatable {
        case idle
        case countdown
        case recording(started: Date)
        case saving
    }

    private(set) var state: State = .idle {
        didSet { onStateChange?(state) }
    }
    var isActive: Bool { state != .idle }

    /// Fired on every state change and once a second while recording
    /// (the status item uses it for its red timer).
    var onStateChange: ((State) -> Void)?

    private var recorder: ScreenRecorder?
    private var frameWindow: RecordingFrameWindow?
    private var overlayWindow: NSPanel?
    private var pill: RecordingPill?
    private var ticker: Timer?
    private var countdownWork: [DispatchWorkItem] = []
    private var globalRect: CGRect = .zero

    private init() {}

    var elapsed: TimeInterval {
        if case .recording(let started) = state { return Date().timeIntervalSince(started) }
        return 0
    }

    /// Begin recording `globalRect` (AppKit global coordinates) on `screen`.
    /// `overlay` is drawn on top of the region for the whole recording.
    func start(globalRect rawRect: CGRect, screen: NSScreen, overlay: NSImage?, folder: URL,
               sources: BundleSources? = nil) {
        guard !isActive else { return }
        let rect = rawRect.integral.intersection(screen.frame)
        guard rect.width >= 8, rect.height >= 8 else { return }
        globalRect = rect

        let url = folder.appendingPathComponent(
            "Screen Recording \(ScreenshotManager.timestamp()).mp4")
        let bundle = sources.map { EditingBundle(parent: folder, sources: $0) }
        let recorder = ScreenRecorder(outputURL: bundle?.screenURL ?? url, bundle: bundle)
        recorder.onStreamError = { [weak self, weak recorder] error in
            guard let self, let recorder, self.recorder === recorder else { return }
            recorder.interruption = error.localizedDescription
            NSLog("ScreenMaster: recording stream stopped: \(error)")
            self.stop() // save whatever we have
        }
        self.recorder = recorder

        let frame = RecordingFrameWindow(selection: rect)
        frame.orderFrontRegardless()
        frameWindow = frame

        if let overlay {
            let panel = Self.makeOverlayWindow(image: overlay, rect: rect)
            panel.orderFrontRegardless()
            overlayWindow = panel
        }

        let pill = RecordingPill(controller: self)
        pill.position(near: rect, on: screen)
        pill.orderFrontRegardless()
        self.pill = pill

        state = .countdown
        if sources?.countdown ?? Settings.shared.recordCountdown {
            for (index, number) in [3, 2, 1].enumerated() {
                let work = DispatchWorkItem { [weak self] in
                    self?.frameWindow?.showCountdown(number)
                }
                countdownWork.append(work)
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 0.75, execute: work)
            }
            let go = DispatchWorkItem { [weak self] in self?.beginCapture(on: screen) }
            countdownWork.append(go)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.25, execute: go)
        } else {
            // Let the border/pill windows reach the window server first, so
            // ScreenCaptureKit can see (and exclude) them.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.beginCapture(on: screen)
            }
        }
    }

    private func beginCapture(on screen: NSScreen) {
        guard state == .countdown, let recorder else { return }
        countdownWork = []
        frameWindow?.showCountdown(nil)

        let local = CGRect(x: globalRect.minX - screen.frame.minX,
                           y: screen.frame.maxY - globalRect.maxY,
                           width: globalRect.width, height: globalRect.height)
        let pixelSize = Self.outputPixelSize(points: globalRect.size,
                                             scale: screen.backingScaleFactor,
                                             quality: recorder.bundle?.sources.quality ?? Settings.shared.recordQuality)
        let included: Set<Int> = overlayWindow.map { [$0.windowNumber] } ?? []

        Task { @MainActor in
            do {
                if let bundle = recorder.bundle {
                    try await Task.detached { try bundle.prepare() }.value
                    guard self.recorder === recorder else { recorder.discard(); return }
                }
                try await recorder.start(displayID: screen.displayID, sourceRect: local,
                                         pixelSize: pixelSize, fps: recorder.bundle?.sources.fps ?? Settings.shared.recordFPS,
                                         includedWindowNumbers: included)
                guard self.state == .countdown, self.recorder === recorder else {
                    recorder.discard() // cancelled while starting
                    return
                }
                self.state = .recording(started: Date())
                if recorder.bundle == nil { NSSound(named: "Tink")?.play() }
                self.ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    self.pill?.update(elapsed: self.elapsed)
                    self.onStateChange?(self.state)
                }
                self.pill?.update(elapsed: 0)
            } catch {
                if recorder.bundle?.prepared == true {
                    recorder.discard()
                }
                guard self.recorder === recorder else { return }
                self.teardown()
                ScreenshotManager.presentError("Couldn't start recording.\n\n\(error.localizedDescription)")
            }
        }
    }

    /// Stop and save. During the countdown this cancels instead.
    func stop() {
        switch state {
        case .idle, .saving:
            return
        case .countdown:
            cancel()
        case .recording:
            let recorder = self.recorder
            let rect = globalRect
            if let recorder, let bundle = recorder.bundle {
                teardown(next: .saving)
                Task { @MainActor in
                    async let tracks: Void = bundle.finishTracks(discard: false)
                    let result = await withCheckedContinuation { continuation in
                        recorder.stop { continuation.resume(returning: $0) }
                    }
                    await tracks
                    var screenError: Error?
                    if case .failure(let error) = result { screenError = error }
                    do {
                        let timeline = try await bundle.package(screenStart: recorder.firstPTS,
                                                                screenError: screenError,
                                                                interruption: recorder.interruption)
                        self.state = .idle
                        ScreenshotManager.copyImageFile(bundle.archive)
                        if !timeline.warnings.isEmpty {
                            ScreenshotManager.presentError("Partial ZIP saved. Original files kept in \(bundle.folder.path)\n\n"
                                + timeline.warnings.joined(separator: "\n"))
                        }
                    } catch {
                        self.state = .idle
                        ScreenshotManager.presentError("Couldn’t finish ZIP. Check \(bundle.folder.path)\n\n"
                            + error.localizedDescription)
                    }
                }
                return
            }
            teardown()
            recorder?.stop { result in
                switch result {
                case .success(let url):
                    ScreenshotManager.deliverRecording(url, globalRect: rect)
                case .failure(let error):
                    ScreenshotManager.presentError(error.localizedDescription)
                }
            }
        }
    }

    /// Stop and throw the recording away.
    func cancel() {
        guard isActive else { return }
        let recorder = self.recorder
        let wasRecording = state != .countdown
        teardown()
        if wasRecording { recorder?.discard() }
    }

    private func teardown(next: State = .idle) {
        countdownWork.forEach { $0.cancel() }
        countdownWork = []
        ticker?.invalidate()
        ticker = nil
        frameWindow?.orderOut(nil)
        frameWindow = nil
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
        pill?.orderOut(nil)
        pill = nil
        recorder = nil
        state = next
    }

    // MARK: Helpers

    /// Native Retina pixels, scaled down to fit the quality's box (1920×1080
    /// or 3840×2160, either orientation), rounded to even numbers for H.264.
    static func outputPixelSize(points: CGSize, scale: CGFloat, quality: RecordQuality) -> CGSize {
        var width = points.width * scale
        var height = points.height * scale
        let box = quality.box
        let fit = min(1, box.long / max(width, height), box.short / max(1, min(width, height)))
        width *= fit
        height *= fit
        func even(_ value: CGFloat) -> CGFloat { max(2, (value / 2).rounded() * 2) }
        return CGSize(width: even(width), height: even(height))
    }

    private static func makeOverlayWindow(image: NSImage, rect: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let view = NSImageView(frame: NSRect(origin: .zero, size: rect.size))
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        panel.contentView = view
        return panel
    }

    static func format(_ elapsed: TimeInterval) -> String {
        let total = Int(elapsed)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Recording chrome

/// Click-through window that draws a red dashed frame just *outside* the
/// recorded region (so it never appears in the video) and the 3-2-1 countdown.
private final class RecordingFrameWindow: NSPanel {

    private let frameView: FrameView
    static let margin: CGFloat = 5

    init(selection: CGRect) {
        let outer = selection.insetBy(dx: -Self.margin, dy: -Self.margin)
        frameView = FrameView(frame: NSRect(origin: .zero, size: outer.size))
        super.init(contentRect: outer, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        contentView = frameView
    }

    func showCountdown(_ number: Int?) {
        frameView.countdown = number
        frameView.needsDisplay = true
        if number != nil { NSSound(named: "Morse")?.play() }
    }

    private final class FrameView: NSView {
        var countdown: Int?

        override func draw(_ dirtyRect: NSRect) {
            let margin = RecordingFrameWindow.margin
            let inner = bounds.insetBy(dx: margin, dy: margin)

            if let countdown {
                NSColor.black.withAlphaComponent(0.35).setFill()
                inner.fill()
                let text = "\(countdown)" as NSString
                let fontSize = min(120, max(36, min(inner.width, inner.height) * 0.4))
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                    .foregroundColor: NSColor.white,
                ]
                let size = text.size(withAttributes: attributes)
                let diameter = max(size.width, size.height) + fontSize * 0.5
                let circle = NSBezierPath(ovalIn: CGRect(x: inner.midX - diameter / 2,
                                                         y: inner.midY - diameter / 2,
                                                         width: diameter, height: diameter))
                NSColor.systemRed.withAlphaComponent(0.85).setFill()
                circle.fill()
                text.draw(at: CGPoint(x: inner.midX - size.width / 2,
                                      y: inner.midY - size.height / 2),
                          withAttributes: attributes)
            }

            let border = NSBezierPath(rect: bounds.insetBy(dx: margin / 2, dy: margin / 2))
            border.lineWidth = 2
            border.setLineDash([7, 4], count: 2, phase: 0)
            NSColor.systemRed.setStroke()
            border.stroke()
        }
    }
}

/// The floating control next to the recorded region: blinking red dot,
/// timer, Stop (saves) and ✕ (discards). Drag its background to move it.
private final class RecordingPill: NSPanel {

    private unowned let controller: RecordingController
    private let dot = NSView()
    private let timeLabel = NSTextField(labelWithString: "Starting…")
    private var blinkOn = true

    init(controller: RecordingController) {
        self.controller = controller
        super.init(contentRect: NSRect(x: 0, y: 0, width: 168, height: 36),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        buildUI()
    }

    override var canBecomeKey: Bool { false }

    private func buildUI() {
        let width: CGFloat = 168, height: CGFloat = 36
        let root = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active
        root.appearance = NSAppearance(named: .vibrantDark)
        root.wantsLayer = true
        root.layer?.cornerRadius = height / 2
        root.layer?.masksToBounds = true

        dot.frame = NSRect(x: 14, y: (height - 10) / 2, width: 10, height: 10)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        root.addSubview(dot)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.frame = NSRect(x: 30, y: (height - 18) / 2, width: 70, height: 18)
        root.addSubview(timeLabel)

        let stop = PillButton(frame: NSRect(x: width - 70, y: 4, width: 28, height: 28))
        stop.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Stop")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
        stop.contentTintColor = .systemRed
        stop.toolTip = "Stop and save (or press the record hotkey again)"
        stop.target = self
        stop.action = #selector(stopClicked)
        root.addSubview(stop)

        let discard = PillButton(frame: NSRect(x: width - 38, y: 4, width: 28, height: 28))
        discard.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Discard")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        discard.contentTintColor = NSColor.white.withAlphaComponent(0.8)
        discard.toolTip = "Discard this recording"
        discard.target = self
        discard.action = #selector(discardClicked)
        root.addSubview(discard)

        contentView = root
    }

    /// Just outside the region's bottom-right corner; above it, or inside it,
    /// when there's no room.
    func position(near rect: CGRect, on screen: NSScreen) {
        let visible = screen.visibleFrame
        let size = frame.size
        var x = rect.maxX - size.width
        var y = rect.minY - size.height - 12
        if y < visible.minY + 6 {
            y = rect.maxY + 12
            if y + size.height > visible.maxY - 6 {
                y = rect.minY + 14 // inside; the pill is excluded from the video anyway
                x = rect.maxX - size.width - 14
            }
        }
        x = min(max(x, visible.minX + 6), visible.maxX - size.width - 6)
        setFrameOrigin(NSPoint(x: x, y: y))
    }

    func update(elapsed: TimeInterval) {
        timeLabel.stringValue = RecordingController.format(elapsed)
        blinkOn.toggle()
        dot.layer?.opacity = blinkOn ? 1 : 0.25
    }

    @objc private func stopClicked() { controller.stop() }
    @objc private func discardClicked() { controller.cancel() }

    private final class PillButton: NSButton {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            isBordered = false
            setButtonType(.momentaryChange)
            imagePosition = .imageOnly
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
    }
}
