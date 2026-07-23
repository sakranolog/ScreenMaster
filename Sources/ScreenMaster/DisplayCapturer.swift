import AppKit
import ScreenCaptureKit

/// Grabs still images of a display: ScreenCaptureKit on macOS 14+,
/// CGDisplayCreateImage as the macOS 13 fallback.
enum DisplayCapturer {

    /// True when the ScreenCaptureKit path is available, which can exclude
    /// ScreenMaster's own overlay windows from the capture. On macOS 13 the
    /// caller must hide the overlays itself before capturing.
    static var canExcludeWindows: Bool {
        if #available(macOS 14.0, *) { return true }
        return false
    }

    /// Capture one display. `excludedWindowNumbers` are NSWindow.windowNumber
    /// values to leave out of the image (macOS 14+ only; ignored on 13).
    /// The completion always fires on the main queue.
    static func capture(displayID: CGDirectDisplayID,
                        excludedWindowNumbers: Set<Int> = [],
                        completion: @escaping (CGImage?) -> Void) {
        if #available(macOS 14.0, *) {
            Task {
                let image = await sckCapture(displayID: displayID,
                                             excludedWindowNumbers: excludedWindowNumbers)
                await MainActor.run { completion(image) }
            }
        } else {
            completion(CGDisplayCreateImage(displayID))
        }
    }

    @available(macOS 14.0, *)
    private static func sckCapture(displayID: CGDirectDisplayID,
                                   excludedWindowNumbers: Set<Int>) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID })
            else { return nil }

            let excluded = content.windows.filter {
                excludedWindowNumbers.contains(Int($0.windowID))
            }
            let filter = SCContentFilter(display: display, excludingWindows: excluded)

            let scale = NSScreen.screens
                .first { $0.displayID == displayID }?.backingScaleFactor ?? 2
            let config = SCStreamConfiguration()
            config.width = Int(CGFloat(display.width) * scale)
            config.height = Int(CGFloat(display.height) * scale)
            config.showsCursor = false
            config.captureResolution = .best
            config.colorSpaceName = CGColorSpace.sRGB

            return try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                              configuration: config)
        } catch {
            NSLog("ScreenMaster: ScreenCaptureKit capture failed: \(error)")
            return nil
        }
    }

    /// Frames of all normal on-screen windows (front-to-back, AppKit global
    /// coordinates), for the Space window-snapping mode.
    static func onScreenWindowFrames() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }

        let myPID = Int(ProcessInfo.processInfo.processIdentifier)
        // CGWindowList uses a top-left global origin; AppKit's global origin is
        // the bottom-left of the primary screen.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0

        var frames: [CGRect] = []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int) != myPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat]
            else { continue }
            let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0,
                              width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            guard rect.width >= 40, rect.height >= 30 else { continue }
            frames.append(CGRect(x: rect.minX,
                                 y: primaryHeight - rect.maxY,
                                 width: rect.width,
                                 height: rect.height))
        }
        return frames
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return CGDirectDisplayID(number?.uint32Value ?? 0)
    }
}
