import Foundation
import Carbon

/// Persistent user settings, stored in UserDefaults.
final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let keyCode = "hotkey.keyCode"
        static let modifiers = "hotkey.modifiers"
        static let saveFolder = "saveFolder.path"
        static let configured = "configured"
        static let appliedDefaultLoginItem = "appliedDefaultLoginItem"
        static let freezeScreen = "capture.freezeScreen"
        static let lastTool = "annotate.lastTool"
        static let lastColorIndex = "annotate.lastColorIndex"
        static let lastSize = "annotate.lastSize"
    }

    private init() {
        // First-launch defaults: ⌘⇧7 and ~/Pictures/ScreenMaster
        if !defaults.bool(forKey: Keys.configured) {
            keyCode = 26 // '7'
            modifiers = UInt32(cmdKey | shiftKey)
            saveFolderURL = defaultFolder()
            defaults.set(true, forKey: Keys.configured)
        }
    }

    var keyCode: UInt32 {
        get { UInt32(defaults.integer(forKey: Keys.keyCode)) }
        set { defaults.set(Int(newValue), forKey: Keys.keyCode) }
    }

    var modifiers: UInt32 {
        get { UInt32(defaults.integer(forKey: Keys.modifiers)) }
        set { defaults.set(Int(newValue), forKey: Keys.modifiers) }
    }

    /// Whether we've already applied the "on by default" login-item setting once.
    /// Lets us default it on without overriding a later opt-out by the user.
    var appliedDefaultLoginItem: Bool {
        get { defaults.bool(forKey: Keys.appliedDefaultLoginItem) }
        set { defaults.set(newValue, forKey: Keys.appliedDefaultLoginItem) }
    }

    /// Freeze the screen at the moment the capture starts (default on).
    /// When off, the screen stays live under the selection overlay and the
    /// pixels are grabbed when the capture is confirmed.
    var freezeScreen: Bool {
        get { defaults.object(forKey: Keys.freezeScreen) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.freezeScreen) }
    }

    var saveFolderURL: URL {
        get {
            if let path = defaults.string(forKey: Keys.saveFolder) {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return defaultFolder()
        }
        set { defaults.set(newValue.path, forKey: Keys.saveFolder) }
    }

    // Last-used annotation tool, color and size, restored per session.

    var lastTool: AnnotationTool {
        get {
            let raw = defaults.string(forKey: Keys.lastTool) ?? ""
            return AnnotationTool(rawValue: raw) ?? .arrow
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.lastTool) }
    }

    var lastColorIndex: Int {
        get {
            let index = defaults.integer(forKey: Keys.lastColorIndex)
            return ToolbarPalette.colors.indices.contains(index) ? index : 0
        }
        set { defaults.set(newValue, forKey: Keys.lastColorIndex) }
    }

    var lastSize: StrokeSize {
        get {
            guard let raw = defaults.object(forKey: Keys.lastSize) as? Int else { return .medium }
            return StrokeSize(rawValue: raw) ?? .medium
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.lastSize) }
    }

    private func defaultFolder() -> URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        return pictures.appendingPathComponent("ScreenMaster", isDirectory: true)
    }
}
