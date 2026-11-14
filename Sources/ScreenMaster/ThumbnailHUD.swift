import AppKit

/// The little post-capture card that slides into the corner: a thumbnail you
/// can click to open or drag straight into other apps as a file, plus
/// Open / Reveal / Undo actions. Also doubles as a plain toast for messages
/// like "Copied text".
final class ThumbnailHUD: NSPanel {

    private static var current: ThumbnailHUD?

    private var dismissWork: DispatchWorkItem?
    private var fileURL: URL?
    private var autoDismissDelay: TimeInterval = 6

    // MARK: - Entry points

    /// Show the capture card in the bottom-right of `screen`.
    static func showCapture(image: NSImage, fileURL: URL, on screen: NSScreen?,
                            isVideo: Bool = false) {
        let hud = ThumbnailHUD()
        hud.buildCaptureUI(image: image, fileURL: fileURL, isVideo: isVideo)
        hud.present(on: screen)
    }

    /// Show a small text-only toast (e.g. OCR feedback).
    static func showToast(_ message: String, on screen: NSScreen?) {
        let hud = ThumbnailHUD()
        hud.autoDismissDelay = 2.8
        hud.buildToastUI(message: message)
        hud.present(on: screen)
    }

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 140),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }

    // MARK: - UI

    private func makeRoot(size: NSSize) -> NSVisualEffectView {
        let root = HoverEffectView()
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active
        root.appearance = NSAppearance(named: .vibrantDark)
        root.wantsLayer = true
        root.layer?.cornerRadius = 12
        root.layer?.masksToBounds = true
        root.frame = NSRect(origin: .zero, size: size)
        root.onHoverChange = { [weak self] hovering in
            if hovering {
                self?.dismissWork?.cancel()
            } else {
                self?.scheduleDismiss(after: 2)
            }
        }
        return root
    }

    private func buildCaptureUI(image: NSImage, fileURL: URL, isVideo: Bool) {
        self.fileURL = fileURL

        let maxThumb = NSSize(width: 224, height: 150)
        let scale = min(1, min(maxThumb.width / max(1, image.size.width),
                               maxThumb.height / max(1, image.size.height)))
        let thumbSize = NSSize(width: max(90, image.size.width * scale),
                               height: max(50, image.size.height * scale))

        let pad: CGFloat = 8
        let buttonRow: CGFloat = 24
        let width = max(thumbSize.width + pad * 2, 170)
        let height = thumbSize.height + buttonRow + pad * 3
        let root = makeRoot(size: NSSize(width: width, height: height))

        let thumb = DraggableThumbnailView(frame: NSRect(
            x: (width - thumbSize.width) / 2,
            y: pad * 2 + buttonRow,
            width: thumbSize.width, height: thumbSize.height))
        thumb.image = image
        thumb.imageScaling = .scaleProportionallyDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 6
        thumb.layer?.masksToBounds = true
        thumb.layer?.borderWidth = 1
        thumb.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        thumb.fileURL = fileURL
        thumb.toolTip = isVideo ? "Click to play — or drag into another app"
                                : "Click to open — or drag into another app"
        thumb.onClick = { [weak self] in
            NSWorkspace.shared.open(fileURL)
            self?.dismiss()
        }
        thumb.onDragStarted = { [weak self] in self?.dismissWork?.cancel() }
        root.addSubview(thumb)

        if isVideo {
            // ▶ badge so a recording reads as a video at a glance.
            let badge = NSImageView(frame: NSRect(x: thumb.frame.midX - 18, y: thumb.frame.midY - 18,
                                                  width: 36, height: 36))
            badge.image = NSImage(systemSymbolName: "play.circle.fill",
                                  accessibilityDescription: "Video")?
                .withSymbolConfiguration(.init(pointSize: 30, weight: .regular))
            badge.contentTintColor = NSColor.white.withAlphaComponent(0.92)
            badge.shadow = {
                let shadow = NSShadow()
                shadow.shadowBlurRadius = 6
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
                return shadow
            }()
            // Clicks fall through to the thumbnail underneath.
            let passthrough = PassthroughView(frame: badge.frame)
            badge.frame.origin = .zero
            passthrough.addSubview(badge)
            root.addSubview(passthrough)
        }

        // Action row: Open · Reveal · Undo
        let actions: [(String, String, Selector)] = [
            ("Open", "Open in the default app", #selector(openClicked)),
            ("Reveal", "Show in Finder", #selector(revealClicked)),
            ("Undo", "Move to Trash and clear the clipboard", #selector(undoClicked)),
        ]
        let buttonWidth = (width - pad * 2) / CGFloat(actions.count)
        for (index, action) in actions.enumerated() {
            let button = HUDTextButton(frame: NSRect(x: pad + CGFloat(index) * buttonWidth,
                                                     y: pad, width: buttonWidth, height: buttonRow))
            button.title = action.0
            button.toolTip = action.1
            button.target = self
            button.action = action.2
            root.addSubview(button)
        }

        setContentSize(root.frame.size)
        contentView = root
    }

    private func buildToastUI(message: String) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (message as NSString).size(withAttributes: attributes)
        let size = NSSize(width: textSize.width + 36, height: textSize.height + 20)
        let root = makeRoot(size: size)

        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: (size.height - textSize.height) / 2 - 1,
                             width: size.width, height: textSize.height + 2)
        root.addSubview(label)

        setContentSize(size)
        contentView = root
    }

    // MARK: - Present / dismiss

    private func present(on screen: NSScreen?) {
        Self.current?.dismiss(animated: false)
        Self.current = self

        let target = screen ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = target.visibleFrame
        let final = NSPoint(x: visible.maxX - frame.width - 16, y: visible.minY + 16)
        setFrameOrigin(NSPoint(x: visible.maxX + 8, y: final.y)) // start off-screen
        orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrameOrigin(final)
        }
        scheduleDismiss(after: autoDismissDelay)
    }

    private func scheduleDismiss(after delay: TimeInterval) {
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func dismiss(animated: Bool = true) {
        dismissWork?.cancel()
        if Self.current === self { Self.current = nil }
        guard animated else { orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.orderOut(nil)
            self?.alphaValue = 1
        })
    }

    // MARK: - Actions

    @objc private func openClicked() {
        if let fileURL { NSWorkspace.shared.open(fileURL) }
        dismiss()
    }

    @objc private func revealClicked() {
        if let fileURL { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
        dismiss()
    }

    @objc private func undoClicked() {
        if let fileURL {
            NSWorkspace.shared.recycle([fileURL])
            NSPasteboard.general.clearContents()
        }
        dismiss()
    }
}

// MARK: - Helper views

/// Effect view that reports hover changes (pauses auto-dismiss).
private final class HoverEffectView: NSVisualEffectView {
    var onHoverChange: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
}

/// The thumbnail: click to open, drag to export the file into another app.
private final class DraggableThumbnailView: NSImageView, NSDraggingSource {
    var fileURL: URL?
    var onClick: (() -> Void)?
    var onDragStarted: (() -> Void)?

    private var downPoint: NSPoint?
    private var didDrag = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didDrag, let downPoint, let fileURL else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - downPoint.x, point.y - downPoint.y) > 4 else { return }
        didDrag = true
        onDragStarted?()

        let item = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if !didDrag { onClick?() }
        downPoint = nil
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Ignores the mouse so the thumbnail under it gets clicks and drags.
private final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Small borderless text button used on the HUD's action row.
private final class HUDTextButton: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        setButtonType(.momentaryChange)
        font = .systemFont(ofSize: 11, weight: .medium)
        contentTintColor = NSColor.white.withAlphaComponent(0.85)
        wantsLayer = true
        layer?.cornerRadius = 5
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}
