import AppKit
import AVFoundation

/// Starts capture/edit sessions and handles their outcomes: saving PNGs,
/// clipboard, the post-capture thumbnail HUD, pins and OCR toasts.
enum ScreenshotManager {

    private static var session: CaptureSession?

    // MARK: - Entry points

    /// Begin an interactive area capture: the screen freezes (if enabled in
    /// Settings), the user drags a region or picks a window, annotates it
    /// with the floating toolbar, and confirms with Return / ✓.
    /// If the user presses Esc, nothing happens.
    static func captureArea() {
        start(mode: .capture(freeze: Settings.shared.freezeScreen))
    }

    /// Record-hotkey / menu: start picking a region to record — or, if a
    /// recording is running, stop and save it. If a screenshot selection is
    /// already open, record that selection instead.
    static func recordArea() {
        if RecordingController.shared.isActive {
            RecordingController.shared.stop()
        } else if let session {
            if session.phase == .annotating { session.startRecording() }
        } else {
            start(mode: .record)
        }
    }

    @MainActor static func recordBundle() {
        guard session == nil, !RecordingController.shared.isActive else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            presentError("Open ScreenMaster.app to use camera and audio capture.")
            return
        }
        Studio.show()
    }

    static func beginBundle(_ sources: BundleSources) {
        guard !RecordingController.shared.isActive else { return }
        start(mode: .record, sources: sources)
    }

    /// Reopen the most recent screenshot in the annotator. Saves as a new
    /// file on confirm (never overwrites the original).
    static func editLastCapture() {
        guard let url = recentCaptureURLs(limit: 1, includeVideos: false).first,
              let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data),
              let image = rep.cgImage
        else {
            presentError("No recent capture to edit.")
            return
        }
        // rep.size honors the PNG's DPI, so Retina captures keep their scale.
        let pointSize = rep.size.width > 0 ? rep.size
            : CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        start(mode: .edit(image: image, pointSize: pointSize))
    }

    private static func start(mode: CaptureSession.Mode, sources: BundleSources? = nil) {
        guard session == nil else { return }

        // Reading screen pixels needs Screen Recording permission.
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            presentError("ScreenMaster needs Screen Recording permission.\n\n"
                + "Open System Settings → Privacy & Security → Screen Recording, "
                + "enable ScreenMaster, then quit and reopen the app.")
            return
        }

        let folder = sources?.folder ?? Settings.shared.saveFolderURL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            presentError("Couldn't create the save folder:\n\(folder.path)\n\n\(error.localizedDescription)")
            return
        }

        if let id = sources?.display {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == id }) else {
                presentError("The selected display is no longer available.")
                return
            }
            RecordingController.shared.start(globalRect: screen.frame, screen: screen, overlay: nil,
                                             folder: folder, sources: sources)
            return
        }
        let newSession = CaptureSession(mode: mode) { outcome in
            session = nil
            guard let outcome else { return } // cancelled
            handle(outcome, folder: folder, sources: sources)
        }
        session = newSession
        newSession.begin()
    }

    // MARK: - Outcome handling

    private static func handle(_ outcome: CaptureOutcome, folder: URL, sources: BundleSources?) {
        switch outcome {
        case .image(let result, let pin):
            deliver(result, to: folder, pin: pin)

        case .record(let globalRect, let displayID, let overlay):
            guard let screen = NSScreen.screens.first(where: { $0.displayID == displayID })
            else { return }
            RecordingController.shared.start(globalRect: globalRect, screen: screen,
                                             overlay: overlay, folder: folder, sources: sources)

        case .text(let text, let globalRect):
            let screen = screenContaining(globalRect)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                ThumbnailHUD.showToast("No text found", on: screen)
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(trimmed, forType: .string)
            NSSound(named: "Pop")?.play()
            ThumbnailHUD.showToast("Copied \(trimmed.count) characters", on: screen)
        }
    }

    private static func deliver(_ result: CaptureResult, to folder: URL, pin: Bool) {
        let rep = NSBitmapImageRep(cgImage: result.image)
        // Point size ≠ pixel size on Retina: this bakes the right DPI into the PNG.
        rep.size = result.pointSize
        guard let png = rep.representation(using: .png, properties: [:]) else {
            presentError("Couldn't encode the screenshot.")
            return
        }

        let fileURL = folder.appendingPathComponent("Screenshot \(timestamp()).png")
        do {
            try png.write(to: fileURL)
        } catch {
            presentError("Couldn't save the screenshot to:\n\(fileURL.path)\n\n\(error.localizedDescription)")
            return
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = rep.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pasteboard.writeObjects([item])

        NSSound(named: "Pop")?.play()

        let nsImage = NSImage(cgImage: result.image, size: result.pointSize)
        if pin {
            PinnedPanel.pin(image: nsImage, at: result.globalRect)
        } else {
            ThumbnailHUD.showCapture(image: nsImage, fileURL: fileURL,
                                     on: screenContaining(result.globalRect))
        }
    }

    /// A finished recording: copy the file to the clipboard (paste into
    /// Slack, Mail, Finder…) and show the thumbnail card.
    static func deliverRecording(_ url: URL, globalRect: CGRect) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        NSSound(named: "Pop")?.play()

        let poster = videoPoster(url, maxPixelSize: 600)
            ?? NSImage(systemSymbolName: "video", accessibilityDescription: nil)
            ?? NSImage(size: globalRect.size)
        ThumbnailHUD.showCapture(image: poster, fileURL: url,
                                 on: screenContaining(globalRect), isVideo: true)
    }

    /// First frame of a video, for thumbnails.
    static func videoPoster(_ url: URL, maxPixelSize: CGFloat) -> NSImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        guard let cg = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
    }

    static func isBundle(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix("Editing Bundle ") && url.pathExtension == "zip"
    }

    static func isVideo(_ url: URL) -> Bool {
        ["mp4", "mov"].contains(url.pathExtension.lowercased())
    }

    // MARK: - Recent captures

    /// Newest screenshots (and, optionally, recordings) in the save folder,
    /// most recent first.
    static func recentCaptureURLs(limit: Int, includeVideos: Bool = true) -> [URL] {
        let folder = Settings.shared.saveFolderURL
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles])
        else { return [] }

        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "png" || (includeVideos && (isVideo($0) || isBundle($0))) }
            .sorted { modified($0) > modified($1) }
            .prefix(limit)
            .map { $0 }
    }

    /// Copy a saved capture back onto the clipboard (Recent Captures menu).
    static func copyImageFile(_ url: URL) {
        if isVideo(url) || isBundle(url) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([url as NSURL])
            NSSound(named: "Pop")?.play()
            ThumbnailHUD.showToast(isBundle(url) ? "Editing ZIP copied" : "Copied video to clipboard", on: NSScreen.main)
            return
        }
        guard let data = try? Data(contentsOf: url), let image = NSImage(data: data) else {
            presentError("Couldn't read:\n\(url.path)")
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pasteboard.writeObjects([item])
        NSSound(named: "Pop")?.play()
        ThumbnailHUD.showToast("Copied to clipboard", on: NSScreen.main)
    }

    // MARK: - Helpers

    private static func screenContaining(_ globalRect: CGRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.intersects(globalRect) } ?? NSScreen.main
    }

    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: Date())
    }

    static func presentError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "ScreenMaster"
        alert.informativeText = message
        alert.runModal()
    }
}
