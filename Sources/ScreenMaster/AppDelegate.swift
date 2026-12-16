import AppKit
import ImageIO

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    private var settingsController: SettingsWindowController?
    private var aboutController: AboutWindowController?

    private var captureItem: NSMenuItem!
    private var recordItem: NSMenuItem!
    private var editLastItem: NSMenuItem!
    private var statusMenu: NSMenu!
    private let recentsMenu = NSMenu()
    private var thumbnailCache: [URL: (modified: Date, image: NSImage)] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        if CommandLine.arguments.contains("--studio") {
            DispatchQueue.main.async { ScreenshotManager.recordBundle() }
        }

        // Launch at login is on by default — applied once, so a later opt-out sticks.
        if !Settings.shared.appliedDefaultLoginItem {
            LoginItem.setEnabled(true)
            Settings.shared.appliedDefaultLoginItem = true
        }

        HotKeyManager.shared.onHotKey = {
            ScreenshotManager.captureArea()
        }
        HotKeyManager.shared.register(keyCode: Settings.shared.keyCode,
                                      modifiers: Settings.shared.modifiers)

        HotKeyManager.shared.setHandler(for: .record) {
            ScreenshotManager.recordArea()
        }
        HotKeyManager.shared.register(.record, keyCode: Settings.shared.recordKeyCode,
                                      modifiers: Settings.shared.recordModifiers)

        RecordingController.shared.onStateChange = { [weak self] state in
            self?.updateStatusItem(for: state)
        }
    }

    // MARK: - Recording indicator

    /// While recording, the menu-bar icon becomes a red "● 0:12" timer and a
    /// click on it stops the recording. Otherwise it's the normal menu.
    private func updateStatusItem(for state: RecordingController.State) {
        guard let button = statusItem.button else { return }
        switch state {
        case .idle:
            button.image = NSImage(systemSymbolName: "camera.viewfinder",
                                   accessibilityDescription: "ScreenMaster")
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = nil
            button.target = nil
            button.action = nil
            statusItem.menu = statusMenu
        case .saving:
            button.image = NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: "Saving")
            button.title = " Saving ZIP…"
            button.toolTip = "Finalizing editing bundle"
            button.action = nil
        case .countdown, .recording:
            let config = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
            let image = NSImage(systemSymbolName: "record.circle.fill",
                                accessibilityDescription: "Stop recording")?
                .withSymbolConfiguration(config)
            image?.isTemplate = false
            button.image = image
            button.imagePosition = .imageLeading
            let time = state == .countdown
                ? "…" : RecordingController.format(RecordingController.shared.elapsed)
            button.attributedTitle = NSAttributedString(string: " " + time, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            ])
            button.toolTip = "Click to stop recording"
            statusItem.menu = nil
            button.target = self
            button.action = #selector(stopRecording)
        }
    }

    @objc private func stopRecording() {
        RecordingController.shared.stop()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera.viewfinder",
                                   accessibilityDescription: "ScreenMaster")
        }

        let menu = NSMenu()
        menu.autoenablesItems = false

        let shortcut = KeyCodes.describe(keyCode: Settings.shared.keyCode,
                                         modifiers: Settings.shared.modifiers)
        captureItem = NSMenuItem(title: "Capture Area  (\(shortcut))",
                                 action: #selector(capture), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)

        recordItem = NSMenuItem(title: "Record Area", action: #selector(record), keyEquivalent: "")
        recordItem.target = self
        recordItem.image = NSImage(systemSymbolName: "record.circle",
                                   accessibilityDescription: "Record")
        menu.addItem(recordItem)

        let bundle = NSMenuItem(title: "Recording Studio…",
                                action: #selector(recordBundle), keyEquivalent: "")
        bundle.target = self
        bundle.image = NSImage(systemSymbolName: "video.badge.plus", accessibilityDescription: nil)
        menu.addItem(bundle)

        editLastItem = NSMenuItem(title: "Edit Last Capture",
                                  action: #selector(editLast), keyEquivalent: "")
        editLastItem.target = self
        menu.addItem(editLastItem)

        let recentsItem = NSMenuItem(title: "Recent Captures", action: nil, keyEquivalent: "")
        recentsMenu.autoenablesItems = false
        recentsItem.submenu = recentsMenu
        menu.addItem(recentsItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings),
                                      keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let aboutItem = NSMenuItem(title: "About ScreenMaster", action: #selector(openAbout),
                                   keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit ScreenMaster", action: #selector(quit),
                                  keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        // Refresh the shortcut label + recents each time the menu opens.
        menu.delegate = self
        statusMenu = menu
        statusItem.menu = menu
    }

    // MARK: - Recent captures submenu

    private func rebuildRecentsMenu() {
        recentsMenu.removeAllItems()
        let urls = ScreenshotManager.recentCaptureURLs(limit: 6)

        if urls.isEmpty {
            let empty = NSMenuItem(title: "No captures yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentsMenu.addItem(empty)
        }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated

        for url in urls {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? Date()
            let title = formatter.localizedString(for: modified, relativeTo: Date())
            let thumb = thumbnail(for: url, modified: modified)

            let item = NSMenuItem(title: title, action: #selector(copyRecent(_:)), keyEquivalent: "")
            item.target = self
            item.image = thumb
            item.representedObject = url
            item.toolTip = "\(url.lastPathComponent)\nClick to copy · Hold ⌥ to reveal in Finder"
            if ScreenshotManager.isBundle(url) { item.title = "Editing bundle · " + title }
            if ScreenshotManager.isVideo(url) { item.title = "▶ " + title }
            recentsMenu.addItem(item)

            // ⌥-variant: reveal in Finder instead of copying.
            let alternate = NSMenuItem(title: "Reveal in Finder  (\(title))",
                                       action: #selector(revealRecent(_:)), keyEquivalent: "")
            alternate.target = self
            alternate.image = thumb
            alternate.representedObject = url
            alternate.isAlternate = true
            alternate.keyEquivalentModifierMask = .option
            recentsMenu.addItem(alternate)
        }

        // Drop cache entries for files that fell out of the list.
        thumbnailCache = thumbnailCache.filter { urls.contains($0.key) }

        recentsMenu.addItem(.separator())
        let openFolder = NSMenuItem(title: "Open Screenshots Folder",
                                    action: #selector(openScreenshotsFolder), keyEquivalent: "")
        openFolder.target = self
        recentsMenu.addItem(openFolder)
    }

    /// Fast downsampled thumbnail via ImageIO (never decodes the full PNG).
    private func thumbnail(for url: URL, modified: Date) -> NSImage? {
        if let cached = thumbnailCache[url], cached.modified == modified {
            return cached.image
        }
        if ScreenshotManager.isBundle(url) {
            return NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: "Editing bundle")
        }
        if ScreenshotManager.isVideo(url) {
            guard let poster = ScreenshotManager.videoPoster(url, maxPixelSize: 320) else { return nil }
            let scale = min(130 / poster.size.width, 84 / poster.size.height, 1)
            let size = NSSize(width: poster.size.width * scale, height: poster.size.height * scale)
            let image = NSImage(size: size, flipped: false) { rect in
                poster.draw(in: rect)
                let play = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 22, weight: .regular)
                        .applying(.init(paletteColors: [.white])))
                let side: CGFloat = 24
                play?.draw(in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2,
                                      width: side, height: side))
                return true
            }
            thumbnailCache[url] = (modified, image)
            return image
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        let scale = min(130 / width, 84 / height, 1)
        let image = NSImage(cgImage: cg,
                            size: NSSize(width: width * scale, height: height * scale))
        thumbnailCache[url] = (modified, image)
        return image
    }

    // MARK: - Actions

    @objc private func capture() {
        ScreenshotManager.captureArea()
    }

    @MainActor @objc private func recordBundle() {
        ScreenshotManager.recordBundle()
    }

    @objc private func record() {
        ScreenshotManager.recordArea()
    }

    @objc private func editLast() {
        ScreenshotManager.editLastCapture()
    }

    @objc private func copyRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        ScreenshotManager.copyImageFile(url)
    }

    @objc private func revealRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func openScreenshotsFolder() {
        let folder = Settings.shared.saveFolderURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    @objc private func openSettings() {
        if settingsController == nil {
            settingsController = SettingsWindowController()
        }
        settingsController?.show()
    }

    @objc private func openAbout() {
        if aboutController == nil {
            aboutController = AboutWindowController()
        }
        aboutController?.show()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        let shortcut = KeyCodes.describe(keyCode: Settings.shared.keyCode,
                                         modifiers: Settings.shared.modifiers)
        captureItem.title = "Capture Area  (\(shortcut))"
        let recordShortcut = KeyCodes.describe(keyCode: Settings.shared.recordKeyCode,
                                               modifiers: Settings.shared.recordModifiers)
        recordItem.title = "Record Area  (\(recordShortcut))"
        editLastItem.isEnabled =
            !ScreenshotManager.recentCaptureURLs(limit: 1, includeVideos: false).isEmpty
        rebuildRecentsMenu()
    }
}
