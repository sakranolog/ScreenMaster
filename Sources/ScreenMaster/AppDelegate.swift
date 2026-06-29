import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    private var settingsController: SettingsWindowController?
    private var aboutController: AboutWindowController?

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

        let shortcut = KeyCodes.describe(keyCode: Settings.shared.keyCode,
                                         modifiers: Settings.shared.modifiers)
        let captureItem = NSMenuItem(title: "Capture Area  (\(shortcut))",
                                     action: #selector(capture), keyEquivalent: "")
        captureItem.target = self
        menu.addItem(captureItem)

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

        // Refresh the shortcut label each time the menu opens.
        menu.delegate = self
        statusItem.menu = menu
    }

    @objc private func capture() {
        ScreenshotManager.captureArea()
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
        let shortcut = KeyCodes.describe(keyCode: Settings.shared.keyCode,
                                         modifiers: Settings.shared.modifiers)
        menu.items.first?.title = "Capture Area  (\(shortcut))"
    }
}
