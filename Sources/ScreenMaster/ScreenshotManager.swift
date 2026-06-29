import AppKit

/// Drives the interactive area capture and handles saving + clipboard.
enum ScreenshotManager {

    private static var isCapturing = false

    /// Begin an interactive area selection (native macOS crosshair drag).
    /// On completion the PNG is saved to the configured folder and copied
    /// to the clipboard. If the user presses Esc, nothing happens.
    static func captureArea() {
        guard !isCapturing else { return }
        isCapturing = true

        let folder = Settings.shared.saveFolderURL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            isCapturing = false
            presentError("Couldn't create the save folder:\n\(folder.path)\n\n\(error.localizedDescription)")
            return
        }

        let fileURL = folder.appendingPathComponent("Screenshot \(timestamp()).png")

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -i interactive selection (drag an area, or press Space for window capture).
        task.arguments = ["-i", fileURL.path]
        task.terminationHandler = { _ in
            DispatchQueue.main.async {
                isCapturing = false
                // File only exists if the user actually completed a selection.
                guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
                copyToClipboard(fileURL: fileURL)
                NSSound(named: "Pop")?.play()
            }
        }

        do {
            try task.run()
        } catch {
            isCapturing = false
            presentError("Couldn't start screen capture.\n\n\(error.localizedDescription)")
        }
    }

    private static func copyToClipboard(fileURL: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        if let pngData = try? Data(contentsOf: fileURL) {
            item.setData(pngData, forType: .png)
        }
        if let image = NSImage(contentsOf: fileURL), let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pasteboard.writeObjects([item])
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: Date())
    }

    private static func presentError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "ScreenMaster"
        alert.informativeText = message
        alert.runModal()
    }
}
