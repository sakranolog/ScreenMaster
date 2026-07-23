import AppKit

/// A screenshot pinned as a small always-on-top window, placed exactly where
/// it was captured. Drag to move; hover shows a ✕; right-click for more.
final class PinnedPanel: NSPanel {

    /// Keeps pinned windows alive; they close themselves via ✕ / context menu.
    private static var pins: [PinnedPanel] = []

    static func pin(image: NSImage, at globalRect: CGRect) {
        let panel = PinnedPanel(image: image, globalRect: globalRect)
        pins.append(panel)
        panel.orderFrontRegardless()
    }

    static func closeAll() {
        for pin in pins { pin.orderOut(nil) }
        pins.removeAll()
    }

    private static func remove(_ panel: PinnedPanel) {
        panel.orderOut(nil)
        pins.removeAll { $0 === panel }
    }

    private let image: NSImage

    private init(image: NSImage, globalRect: CGRect) {
        self.image = image

        // Keep the captured position, but never larger than 85% of the screen.
        var frame = globalRect
        let screen = NSScreen.screens.first { $0.frame.intersects(globalRect) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let maxSize = NSSize(width: screen.visibleFrame.width * 0.85,
                             height: screen.visibleFrame.height * 0.85)
        if frame.width > maxSize.width || frame.height > maxSize.height {
            let scale = min(maxSize.width / frame.width, maxSize.height / frame.height)
            frame = CGRect(x: frame.minX, y: frame.maxY - frame.height * scale,
                           width: frame.width * scale, height: frame.height * scale)
        }

        super.init(contentRect: frame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        let content = PinContentView(frame: NSRect(origin: .zero, size: frame.size))
        content.image = image
        content.onClose = { [weak self] in
            guard let self else { return }
            Self.remove(self)
        }
        content.onCloseAll = { Self.closeAll() }
        content.onCopy = { [weak self] in
            guard let self else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([self.image])
        }
        contentView = content
    }

    override var canBecomeKey: Bool { false }
}

private final class PinContentView: NSView {
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?
    var onCopy: (() -> Void)?

    var image: NSImage? {
        didSet { imageView.image = image }
    }

    private let imageView = NSImageView()
    private let closeButton = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.3).cgColor

        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.isEditable = false
        addSubview(imageView)

        closeButton.frame = NSRect(x: bounds.maxX - 24, y: bounds.maxY - 24, width: 18, height: 18)
        closeButton.autoresizingMask = [.minXMargin, .minYMargin]
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill",
                                    accessibilityDescription: "Close pin")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        closeButton.isBordered = false
        closeButton.contentTintColor = NSColor.white.withAlphaComponent(0.9)
        closeButton.wantsLayer = true
        closeButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        closeButton.layer?.cornerRadius = 9
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        closeButton.toolTip = "Close pin"
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy Image", action: #selector(copyClicked), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close Pin", action: #selector(closeClicked), keyEquivalent: "")
        menu.addItem(withTitle: "Close All Pins", action: #selector(closeAllClicked), keyEquivalent: "")
        for item in menu.items { item.target = self }
        return menu
    }

    @objc private func closeClicked() { onClose?() }
    @objc private func closeAllClicked() { onCloseAll?() }
    @objc private func copyClicked() { onCopy?() }
}
