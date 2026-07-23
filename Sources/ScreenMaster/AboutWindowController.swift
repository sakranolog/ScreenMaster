import AppKit

/// A small "About" window with the app's story and usage tips.
final class AboutWindowController: NSWindowController {

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "About ScreenMaster"
        window.isReleasedWhenClosed = false
        self.init(window: window)
        buildUI()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let width: CGFloat = 420
        let pad: CGFloat = 28

        var y: CGFloat = 380 - 24

        // App icon (system symbol).
        let iconView = NSImageView(frame: NSRect(x: (width - 52) / 2, y: y - 52, width: 52, height: 52))
        var config = NSImage.SymbolConfiguration(pointSize: 44, weight: .regular)
        if #available(macOS 12.0, *) {
            config = config.applying(.init(hierarchicalColor: .controlAccentColor))
        }
        iconView.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        content.addSubview(iconView)
        y -= 64

        // Title
        let title = makeLabel("ScreenMaster", size: 22, weight: .bold, align: .center)
        title.frame = NSRect(x: 0, y: y - 28, width: width, height: 28)
        content.addSubview(title)
        y -= 30

        // Version
        let version = makeLabel("Version 2.0", size: 11, weight: .regular, align: .center)
        version.textColor = .secondaryLabelColor
        version.frame = NSRect(x: 0, y: y - 16, width: width, height: 16)
        content.addSubview(version)
        y -= 30

        // Story
        let story = makeLabel(
            "I came from Windows, where dragging out a region and pasting a "
            + "screenshot anywhere just works. macOS had no nice way to do that — "
            + "so I built one because I could.",
            size: 12, weight: .regular, align: .center)
        story.frame = NSRect(x: pad, y: y - 64, width: width - pad * 2, height: 64)
        story.maximumNumberOfLines = 4
        story.lineBreakMode = .byWordWrapping
        content.addSubview(story)
        y -= 76

        // Made by
        let madeBy = makeLabel("Made by Sakranolog", size: 13, weight: .semibold, align: .center)
        madeBy.frame = NSRect(x: 0, y: y - 18, width: width, height: 18)
        content.addSubview(madeBy)
        y -= 38

        // Tips box
        let tips = makeLabel(
            "Tips while selecting:\n"
            + "•  Drag to grab a rectangular area\n"
            + "•  Press Space to switch to window mode, then click a window\n"
            + "•  Annotate with the floating toolbar, then press Return to save\n"
            + "•  Press Esc to cancel",
            size: 11, weight: .regular, align: .left)
        tips.frame = NSRect(x: pad, y: y - 92, width: width - pad * 2, height: 92)
        tips.maximumNumberOfLines = 6
        tips.textColor = .secondaryLabelColor
        content.addSubview(tips)
    }

    private func makeLabel(_ text: String, size: CGFloat,
                           weight: NSFont.Weight, align: NSTextAlignment) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.isEditable = false
        field.isBordered = false
        field.drawsBackground = false
        field.alignment = align
        field.font = .systemFont(ofSize: size, weight: weight)
        return field
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
