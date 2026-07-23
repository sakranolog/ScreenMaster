import AppKit

/// A settings window: record the hotkey, choose the save folder, toggle the
/// freeze-screen capture mode and launch at login, and a quick "how to
/// capture" guide (including the Space trick).
final class SettingsWindowController: NSWindowController {

    private var folderButton: NSButton!
    private var loginCheckbox: NSButton!
    private var freezeCheckbox: NSButton!

    private let winWidth: CGFloat = 480
    private let winHeight: CGFloat = 676
    private let pad: CGFloat = 28

    /// Top-down layout cursor: the y-coordinate of the top edge of the next row.
    private var cursor: CGFloat = 0

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 676),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ScreenMaster Settings"
        window.isReleasedWhenClosed = false
        self.init(window: window)
        buildUI()
    }

    private var contentWidth: CGFloat { winWidth - pad * 2 }
    private var rightEdge: CGFloat { winWidth - pad }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        cursor = winHeight - 24

        // ───────────────────────── Hotkey ─────────────────────────
        addHeader("HOTKEY", to: content)

        let rowTop = cursor
        let recorder = ShortcutRecorderView(keyCode: Settings.shared.keyCode,
                                            modifiers: Settings.shared.modifiers)
        recorder.frame = NSRect(x: pad, y: rowTop - 32, width: 150, height: 32)
        recorder.onRecord = { keyCode, modifiers in
            Settings.shared.keyCode = keyCode
            Settings.shared.modifiers = modifiers
            HotKeyManager.shared.register(keyCode: keyCode, modifiers: modifiers)
        }
        content.addSubview(recorder)

        let hint = makeBody("Click the button, then press a key combo. It must include ⌘, ⌥, ⌃ or ⇧.",
                            size: 11, color: .secondaryLabelColor)
        hint.frame = NSRect(x: pad + 162, y: rowTop - 42, width: contentWidth - 162, height: 42)
        content.addSubview(hint)
        cursor = rowTop - 44 - 14

        addSeparator(to: content)

        // ──────────────────────── Save folder ─────────────────────
        addHeader("SAVE FOLDER", to: content)

        let folderTop = cursor
        let chooseButton = NSButton(title: "Choose…", target: self, action: #selector(chooseFolder))
        chooseButton.bezelStyle = .rounded
        chooseButton.frame = NSRect(x: rightEdge - 96, y: folderTop - 30, width: 96, height: 30)
        content.addSubview(chooseButton)

        folderButton = LinkButton(title: "", target: self, action: #selector(openFolderInFinder))
        folderButton.isBordered = false
        folderButton.alignment = .left
        folderButton.frame = NSRect(x: pad, y: folderTop - 26, width: contentWidth - 110, height: 22)
        updateFolderButton()
        content.addSubview(folderButton)
        cursor = folderTop - 30 - 14

        addSeparator(to: content)

        // ───────────────────────── Capture ────────────────────────
        addHeader("CAPTURE", to: content)

        freezeCheckbox = NSButton(checkboxWithTitle: "Freeze the screen while capturing",
                                  target: self, action: #selector(toggleFreeze(_:)))
        freezeCheckbox.state = Settings.shared.freezeScreen ? .on : .off
        freezeCheckbox.frame = NSRect(x: pad, y: cursor - 22, width: contentWidth, height: 22)
        content.addSubview(freezeCheckbox)
        cursor -= 22 + 4

        let freezeHint = makeBody("The screen holds still from the moment you press the hotkey. "
                                  + "Turn off to keep it live (useful for catching the right video frame) — "
                                  + "the pixels are grabbed when you save.",
                                  size: 11, color: .secondaryLabelColor)
        freezeHint.frame = NSRect(x: pad + 18, y: cursor - 42, width: contentWidth - 18, height: 42)
        content.addSubview(freezeHint)
        cursor -= 42 + 12

        addSeparator(to: content)

        // ────────────────────────── Startup ───────────────────────
        addHeader("STARTUP", to: content)

        loginCheckbox = NSButton(checkboxWithTitle: "Launch ScreenMaster at login",
                                 target: self, action: #selector(toggleLogin(_:)))
        loginCheckbox.state = LoginItem.isEnabled ? .on : .off
        loginCheckbox.sizeToFit()
        loginCheckbox.frame = NSRect(x: pad, y: cursor - 22,
                                     width: contentWidth, height: 22)
        content.addSubview(loginCheckbox)
        cursor -= 22 + 14

        addSeparator(to: content)

        // ─────────────────────── How to capture ───────────────────
        addHeader("HOW TO CAPTURE", to: content)

        let steps: [(String, String)] = [
            ("⌨︎", "Press your hotkey anywhere to start a capture."),
            ("⤢", "Drag to select an area, or press Space and click a window to grab it."),
            ("✏︎", "Annotate with the toolbar — drag handles or use the ↑↓←→ keys to adjust."),
            ("🛡", "The shield suggests blur over emails, keys and other sensitive info."),
            ("⏎", "Return / double-click / ✓ saves and copies. ⌘Z undoes, Esc cancels.")
        ]
        for (glyph, text) in steps {
            let top = cursor
            let bullet = makeBody(glyph, size: 13, color: .controlAccentColor)
            bullet.alignment = .center
            bullet.frame = NSRect(x: pad, y: top - 32, width: 24, height: 32)
            content.addSubview(bullet)

            let line = makeBody(text, size: 12, color: .labelColor)
            line.frame = NSRect(x: pad + 30, y: top - 32, width: contentWidth - 30, height: 32)
            content.addSubview(line)
            cursor = top - 32 - 6
        }

        // ──────────────────────────── Footer ──────────────────────
        let footer = makeBody("Every capture is saved to your folder and copied to the clipboard, ready to paste.",
                              size: 11, color: .secondaryLabelColor)
        footer.frame = NSRect(x: pad, y: cursor - 34, width: contentWidth, height: 34)
        content.addSubview(footer)
    }

    // MARK: - Layout helpers

    private func addHeader(_ text: String, to content: NSView) {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11, weight: .semibold)
        field.textColor = .tertiaryLabelColor
        field.frame = NSRect(x: pad, y: cursor - 16, width: contentWidth, height: 16)
        content.addSubview(field)
        cursor -= 16 + 8
    }

    private func addSeparator(to content: NSView) {
        let box = NSBox(frame: NSRect(x: pad, y: cursor - 1, width: contentWidth, height: 1))
        box.boxType = .separator
        content.addSubview(box)
        cursor -= 1 + 16
    }

    private func makeBody(_ text: String, size: CGFloat, color: NSColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.isEditable = false
        field.isSelectable = false
        field.isBordered = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: size)
        field.textColor = color
        field.lineBreakMode = .byWordWrapping
        field.cell?.truncatesLastVisibleLine = true
        return field
    }

    // MARK: - Actions

    @objc private func toggleFreeze(_ sender: NSButton) {
        Settings.shared.freezeScreen = sender.state == .on
    }

    @objc private func toggleLogin(_ sender: NSButton) {
        let nowEnabled = LoginItem.setEnabled(sender.state == .on)
        // Re-sync the checkbox in case the OS rejected the change.
        sender.state = nowEnabled ? .on : .off
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = Settings.shared.saveFolderURL
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            Settings.shared.saveFolderURL = url
            updateFolderButton()
        }
    }

    @objc private func openFolderInFinder() {
        let folder = Settings.shared.saveFolderURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    private func updateFolderButton() {
        let path = Settings.shared.saveFolderURL.path
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        style.alignment = .left
        folderButton.attributedTitle = NSAttributedString(string: path, attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.linkColor,
            .paragraphStyle: style,
        ])
        folderButton.toolTip = "\(path)\nClick to open in Finder"
    }

    func show() {
        // Reflect any external changes to the login-item state.
        loginCheckbox?.state = LoginItem.isEnabled ? .on : .off
        freezeCheckbox?.state = Settings.shared.freezeScreen ? .on : .off
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// A borderless text button that shows the pointing-hand cursor, so the save
/// folder path reads as the link it is.
private final class LinkButton: NSButton {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
