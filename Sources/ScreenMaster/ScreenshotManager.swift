import AppKit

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

    /// Reopen the most recent screenshot in the annotator. Saves as a new
    /// file on confirm (never overwrites the original).
    static func editLastCapture() {
        guard let url = recentCaptureURLs(limit: 1).first,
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

    private static func start(mode: CaptureSession.Mode) {
        guard session == nil else { return }

        // Reading screen pixels needs Screen Recording permission.
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            presentError("ScreenMaster needs Screen Recording permission.\n\n"
                + "Open System Settings → Privacy & Security → Screen Recording, "
                + "enable ScreenMaster, then quit and reopen the app.")
            return
        }

        let folder = Settings.shared.saveFolderURL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            presentError("Couldn't create the save folder:\n\(folder.path)\n\n\(error.localizedDescription)")
            return
        }

        let newSession = CaptureSession(mode: mode) { outcome in
            session = nil
            guard let outcome else { return } // cancelled
            handle(outcome, folder: folder)
        }
        session = newSession
        newSession.begin()
    }

    // MARK: - Outcome handling

    private static func handle(_ outcome: CaptureOutcome, folder: URL) {
        switch outcome {
        case .image(let result, let pin):
            deliver(result, to: folder, pin: pin)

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

    // MARK: - Recent captures

    /// Newest screenshots in the save folder, most recent first.
    static func recentCaptureURLs(limit: Int) -> [URL] {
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
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { modified($0) > modified($1) }
            .prefix(limit)
            .map { $0 }
    }

    /// Copy a saved capture back onto the clipboard (Recent Captures menu).
    static func copyImageFile(_ url: URL) {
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

    private static func timestamp() -> String {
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
