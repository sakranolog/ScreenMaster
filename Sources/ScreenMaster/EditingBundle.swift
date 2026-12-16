import AVFoundation

struct BundleTimeline: Codable {
    struct Track: Codable {
        let role: String
        let name: String
        let file: String
        let offsetSeconds: Double
        let durationSeconds: Double
        let droppedBuffers: Int
        let lastSampleOffsetSeconds: Double?
        let lastSampleFileSeconds: Double?
    }
    var version = 1
    var instructions = "Place file time zero at offsetSeconds. Keep gaps. For clock drift, map lastSampleFileSeconds to lastSampleOffsetSeconds on the common timeline. Screen is the primary picture."
    let tracks: [Track]
    let warnings: [String]
}

final class EditingBundle {
    let sources: BundleSources
    private(set) var prepared = false
    let folder: URL
    let archive: URL
    let tracks: [BundleTrack]
    var system: BundleTrack? { tracks.first { $0.role == "system" } }
    var screenURL: URL { folder.appendingPathComponent("screen.mp4") }

    init(parent: URL, sources: BundleSources) {
        self.sources = sources
        let title = String(sources.title.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters))
            .joined(separator: "-").prefix(40)).trimmingCharacters(in: .whitespaces)
        let prefix = title.isEmpty ? "" : title + " "
        let base = "Editing Bundle \(prefix)\(ScreenshotManager.timestamp()) \(UUID().uuidString.prefix(6))"
        let directory = parent.appendingPathComponent(base, isDirectory: true)
        folder = directory
        archive = parent.appendingPathComponent(base + ".zip")
        var list = sources.cameras.enumerated().map { index, device in
            BundleTrack(url: directory.appendingPathComponent("camera-\(index + 1).mp4"),
                        role: "camera", device: device)
        }
        for (index, mic) in sources.microphones.enumerated() {
            list.append(BundleTrack(url: directory.appendingPathComponent("microphone-\(index + 1).m4a"),
                                    role: "microphone", device: mic))
        }
        if sources.systemAudio {
            list.append(BundleTrack(url: directory.appendingPathComponent("system.m4a"), role: "system"))
        }
        tracks = list
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            for track in tracks { try track.prepare() }
            prepared = true
        } catch {
            for track in tracks { track.halt() }
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    func finishTracks(discard: Bool) async {
        for track in tracks { track.arm(at: .positiveInfinity) }
        for track in tracks { track.halt() }
        for track in tracks { await track.finish(discard: discard) }
    }

    func package(screenStart: CMTime, screenError: Error?, interruption: String?) async throws -> BundleTimeline {
        var warnings = [interruption].compactMap { $0 }
        var files: [(URL, String, String, CMTime, BundleTrack?)] = []
        if let screenError { warnings.append("Screen: " + screenError.localizedDescription) }
        else if screenStart.isNumeric { files.append((screenURL, "screen", "Screen", screenStart, nil)) }
        for track in tracks {
            if let interruption = track.interruption { warnings.append("\(track.name): \(interruption)") }
            if let failure = track.failure { warnings.append("\(track.name): \(failure)") }
            else if track.firstHost.isNumeric {
                files.append((track.url, track.role, track.name, track.firstHost, track))
            }
        }
        guard let zero = files.map({ $0.3 }).min() else {
            throw BundleError((warnings + ["No usable tracks."]).joined(separator: "\n"))
        }
        var entries: [BundleTimeline.Track] = []
        for (url, role, name, start, track) in files {
            let duration = try await AVURLAsset(url: url).load(.duration).seconds
            if let track, track.role != "system", track.interruption == nil,
               let screen = entries.first(where: { $0.role == "screen" }),
               screen.offsetSeconds + screen.durationSeconds - (track.lastHost - zero).seconds > 1 {
                warnings.append("\(name): Track ended over a second before the screen.")
            }
            entries.append(.init(role: role, name: name, file: url.lastPathComponent,
                                 offsetSeconds: (start - zero).seconds, durationSeconds: duration,
                                 droppedBuffers: track?.dropped ?? 0,
                                 lastSampleOffsetSeconds: track.map { ($0.lastHost - zero).seconds },
                                 lastSampleFileSeconds: track?.lastFileSeconds))
        }
        let timeline = BundleTimeline(tracks: entries, warnings: warnings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(timeline).write(to: folder.appendingPathComponent("timeline.json"), options: .atomic)
        // Store pre-compressed media, testing CRCs before removing the originals.
        let temp = folder.appendingPathComponent("packing.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = folder
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.arguments = ["-0", "-q", "-X", "-T", temp.lastPathComponent, "timeline.json"] + entries.map(\.file)
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw BundleError("ZIP creation or verification failed.") }
        try FileManager.default.moveItem(at: temp, to: archive)
        if warnings.isEmpty { try? FileManager.default.removeItem(at: folder) }
        return timeline
    }
}
