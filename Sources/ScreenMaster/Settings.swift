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
        static let lastFillIndex = "annotate.lastFillIndex"
        static let lastFillOpacity = "annotate.lastFillOpacity"
        static let recordKeyCode = "recordHotkey.keyCode"
        static let recordModifiers = "recordHotkey.modifiers"
        static let recordCountdown = "record.countdown"
        static let recordQuality = "record.quality"
        static let recordFPS = "record.fps"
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

    /// Record-video hotkey. Defaults to ⌘⇧8 (also for existing installs).
    var recordKeyCode: UInt32 {
        get { (defaults.object(forKey: Keys.recordKeyCode) as? Int).map(UInt32.init) ?? 28 } // '8'
        set { defaults.set(Int(newValue), forKey: Keys.recordKeyCode) }
    }

    var recordModifiers: UInt32 {
        get {
            (defaults.object(forKey: Keys.recordModifiers) as? Int).map(UInt32.init)
                ?? UInt32(cmdKey | shiftKey)
        }
        set { defaults.set(Int(newValue), forKey: Keys.recordModifiers) }
    }

    /// Show a 3-2-1 countdown before a recording starts (default on).
    var recordCountdown: Bool {
        get { defaults.object(forKey: Keys.recordCountdown) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.recordCountdown) }
    }

    /// Maximum video resolution (default 1080p). Never upscales past the
    /// region's native Retina pixels.
    var recordQuality: RecordQuality {
        get { RecordQuality(rawValue: defaults.string(forKey: Keys.recordQuality) ?? "") ?? .p1080 }
        set { defaults.set(newValue.rawValue, forKey: Keys.recordQuality) }
    }

    /// Recording frame rate: 30 or 60 (default 60).
    var recordFPS: Int {
        get {
            let value = defaults.integer(forKey: Keys.recordFPS)
            return [30, 60].contains(value) ? value : 60
        }
        set { defaults.set(newValue, forKey: Keys.recordFPS) }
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

    /// Palette index for shape fill, or nil for no fill (the default).
    var lastFillIndex: Int? {
        get {
            guard let index = defaults.object(forKey: Keys.lastFillIndex) as? Int,
                  ToolbarPalette.colors.indices.contains(index) else { return nil }
            return index
        }
        set {
            if let newValue { defaults.set(newValue, forKey: Keys.lastFillIndex) }
            else { defaults.removeObject(forKey: Keys.lastFillIndex) }
        }
    }

    var lastFillOpacity: FillOpacity {
        get {
            guard let raw = defaults.object(forKey: Keys.lastFillOpacity) as? Int else { return .solid }
            return FillOpacity(rawValue: raw) ?? .solid
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.lastFillOpacity) }
    }

    private func defaultFolder() -> URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        return pictures.appendingPathComponent("ScreenMaster", isDirectory: true)
    }
}

/// Recording resolution cap: the video fits inside this box (either
/// orientation), at most the region's native pixels.
enum RecordQuality: String, CaseIterable {
    case p1080 = "1080p"
    case p4K = "4K"

    var label: String {
        switch self {
        case .p1080: return "1080p (smaller files)"
        case .p4K: return "4K (sharpest)"
        }
    }

    /// (long edge, short edge) in pixels.
    var box: (long: CGFloat, short: CGFloat) {
        switch self {
        case .p1080: return (1920, 1080)
        case .p4K: return (3840, 2160)
        }
    }
}
