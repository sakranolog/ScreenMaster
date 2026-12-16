import AppKit
import AVFoundation

// Run via Tests/studio-smoke.sh. No camera, microphone, or screen capture.
@main struct StudioSmoke {
    static func feed(_ track: BundleTrack, file: URL, video: Bool, offset: Double) async throws {
        let asset = AVURLAsset(url: file)
        let reader = try AVAssetReader(asset: asset)
        let source = try await asset.loadTracks(withMediaType: video ? .video : .audio)[0]
        let settings: [String: Any] = video
            ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            : [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32]
        let output = AVAssetReaderTrackOutput(track: source, outputSettings: settings)
        reader.add(output)
        precondition(reader.startReading())
        track.arm(at: .zero)
        var peak: Float = 0
        while let sample = output.copyNextSampleBuffer() {
            if !video {
                guard let value = PreviewEngine.magnitude(sample) else { throw BundleError("No meter data") }
                peak = max(peak, value)
            }
            let host = sample.presentationTimeStamp + CMTime(seconds: offset, preferredTimescale: 48000)
            track.append(sample, host: host)
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        precondition(reader.status == .completed)
        if !video {
            precondition((0.09...0.20).contains(peak))
            print("Measured fixture peak", 20 * log10(peak), "dBFS")
        }
    }

    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let input = root.appendingPathComponent("fixture.mp4")
        if CommandLine.arguments.contains("--layout") {
            _ = NSApplication.shared
            Studio.show(previewsEnabled: false)
            try await Task.sleep(nanoseconds: 500_000_000)
            let view = NSApp.windows.first { $0.title.contains("Recording Studio") }!.contentView!
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("studio.png"))
        }
        let sources = BundleSources(cameras: [], microphones: [], systemAudio: true, title: "Test / cut")
        let bundle = EditingBundle(parent: root, sources: sources)
        try bundle.prepare()
        let video = BundleTrack(url: bundle.screenURL, role: "camera")
        try await feed(video, file: input, video: true, offset: 10.25)
        await video.finish(discard: false)
        if let error = video.failure { throw BundleError(error) }
        try await feed(bundle.system!, file: input, video: false, offset: 10)
        await bundle.finishTracks(discard: false)
        if let error = bundle.system?.failure { throw BundleError(error) }
        let timeline = try await bundle.package(screenStart: video.firstHost, screenError: nil, interruption: nil)
        precondition(timeline.tracks.count == 2 && timeline.warnings.isEmpty)
        precondition(abs(timeline.tracks[0].offsetSeconds - 0.25) < 0.001)
        precondition(timeline.tracks[1].offsetSeconds == 0)
        precondition(!FileManager.default.fileExists(atPath: bundle.folder.path))
        let partial = EditingBundle(parent: root, sources: sources)
        try partial.prepare()
        try FileManager.default.copyItem(at: input, to: partial.screenURL)
        await partial.finishTracks(discard: false)
        let result = try await partial.package(screenStart: .zero, screenError: nil, interruption: nil)
        precondition(result.tracks.count == 1 && result.warnings.count == 1)
        precondition(FileManager.default.fileExists(atPath: partial.screenURL.path))
        print("Passed timing and partial recovery checks")
    }
}
