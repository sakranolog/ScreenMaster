import AppKit
import ImageIO

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    private var settingsController: SettingsWindowController?
    private var aboutController: AboutWindowController?

    private var captureItem: NSMenuItem!
    private var editLastItem: NSMenuItem!
    private let recentsMenu = NSMenu()
    private var thumbnailCache: [URL: (modified: Date, image: NSImage)] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()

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
        editLastItem.isEnabled = !ScreenshotManager.recentCaptureURLs(limit: 1).isEmpty
        rebuildRecentsMenu()
    }
}
