import AppKit

/// The floating tool palette shown once a region is selected: select/move,
/// drawing tools, the privacy shield, size and color pickers, OCR copy-text,
/// pin, undo, cancel and save. Drag anywhere on its background to move it.
/// Non-activating, so keyboard focus stays on the capture overlay.
final class AnnotationToolbar: NSPanel {

    private unowned let session: CaptureSession
    private var toolButtons: [(tool: AnnotationTool, button: NSButton)] = []
    private var colorButton: NSButton!
    private var fillButton: NSButton!
    private var shieldButton: NSButton!

    /// True once the user has dragged the bar; the session stops
    /// auto-repositioning it after selection changes.
    private(set) var userMoved = false
    private var moveObserver: NSObjectProtocol?

    // Custom tooltip state (native tooltips can't appear over the overlay).
    private var tipTarget: NSView?
    private var tipWork: DispatchWorkItem?

    private let barHeight: CGFloat = 44
    private let buttonSize: CGFloat = 30

    init(session: CaptureSession) {
        self.session = session
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 44),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        buildUI()
        refreshToolSelection()
        refreshShield()

        // willMove fires only for user drags, not programmatic positioning.
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willMoveNotification, object: self, queue: .main) { [weak self] _ in
            self?.userMoved = true
            ToolTipBubble.shared.hide()
        }
    }

    deinit {
        if let moveObserver { NotificationCenter.default.removeObserver(moveObserver) }
    }

    override var canBecomeKey: Bool { false }

    override func orderOut(_ sender: Any?) {
        tipWork?.cancel()
        ToolTipBubble.shared.hide()
        super.orderOut(sender)
    }

    // MARK: - Layout

    private func buildUI() {
        let root = TrackingEffectView()
        root.material = .hudWindow
        root.blendingMode = .behindWindow
        root.state = .active
        root.appearance = NSAppearance(named: .vibrantDark)
        root.wantsLayer = true
        root.layer?.cornerRadius = 10
        root.layer?.masksToBounds = true
        root.onHover = { [weak self] point in self?.hoverChanged(point) }

        var x: CGFloat = 10
        let y = (barHeight - buttonSize) / 2

        // Drag grip — a visual hint that the bar is movable.
        let grip = NSImageView(frame: NSRect(x: x, y: y + 4, width: 12, height: buttonSize - 8))
        grip.image = NSImage(systemSymbolName: "line.3.horizontal",
                             accessibilityDescription: "Move toolbar")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        grip.contentTintColor = NSColor.white.withAlphaComponent(0.35)
        grip.toolTip = "Drag to move the toolbar"
        root.addSubview(grip)
        x += 12 + 8

        for tool in AnnotationTool.allCases {
            let button = makeButton(symbol: tool.symbolName, tooltip: tool.tooltip,
                                    action: #selector(toolClicked(_:)), x: x, y: y)
            root.addSubview(button)
            toolButtons.append((tool, button))
            x += buttonSize + 2
        }

        x = addSeparator(to: root, x: x)

        shieldButton = makeButton(
            symbol: "shield",
            tooltip: "Privacy shield — auto-detects emails, phone numbers, names, cards "
                   + "and API keys, and suggests blurring them. Click a dashed suggestion "
                   + "to toggle it. Everything runs on this Mac.",
            action: #selector(shieldClicked), x: x, y: y)
        root.addSubview(shieldButton)
        x += buttonSize + 2

        x = addSeparator(to: root, x: x)

        let sizeButton = makeButton(symbol: "lineweight",
                                    tooltip: "Stroke & text size — Small, Medium or Large",
                                    action: #selector(sizeClicked(_:)), x: x, y: y)
        root.addSubview(sizeButton)
        x += buttonSize + 2

        colorButton = makeButton(symbol: nil, tooltip: "Color for new annotations",
                                 action: #selector(colorClicked(_:)), x: x, y: y)
        colorButton.image = Self.swatchImage(session.currentColor, diameter: 16)
        root.addSubview(colorButton)
        x += buttonSize + 2

        fillButton = makeButton(symbol: nil,
                                tooltip: "Fill for rectangles & ellipses — none, a color, "
                                       + "solid or see-through. Applies to the selected shape too.",
                                action: #selector(fillClicked(_:)), x: x, y: y)
        refreshFillButton()
        root.addSubview(fillButton)
        x += buttonSize + 2

        x = addSeparator(to: root, x: x)

        let ocr = makeButton(
            symbol: "text.viewfinder",
            tooltip: "Copy text (OCR) — reads the text inside the selection and puts it "
                   + "on the clipboard instead of an image",
            action: #selector(ocrClicked), x: x, y: y)
        root.addSubview(ocr)
        x += buttonSize + 2

        let pin = makeButton(
            symbol: "pin",
            tooltip: "Pin to screen — keeps this capture floating on top right where you "
                   + "grabbed it (and still saves + copies it)",
            action: #selector(pinClicked), x: x, y: y)
        root.addSubview(pin)
        x += buttonSize + 2

        x = addSeparator(to: root, x: x)

        let undo = makeButton(symbol: "arrow.uturn.backward",
                              tooltip: "Undo the last annotation (⌘Z)",
                              action: #selector(undoClicked), x: x, y: y)
        root.addSubview(undo)
        x += buttonSize + 2

        x = addSeparator(to: root, x: x)

        let cancel = makeButton(symbol: "xmark", tooltip: "Cancel the capture (Esc)",
                                action: #selector(cancelClicked), x: x, y: y)
        cancel.contentTintColor = .systemRed
        root.addSubview(cancel)
        x += buttonSize + 2

        if !session.isEditMode {
            x = addSeparator(to: root, x: x)
            let record = makeButton(
                symbol: "record.circle",
                tooltip: "Record this area as video (⌘R) — your annotations stay on top. "
                       + "Stop with the red pill, the menu-bar timer or the record hotkey.",
                action: #selector(recordClicked), x: x, y: y)
            record.contentTintColor = .systemRed
            root.addSubview(record)
            x += buttonSize + 2
        }

        let confirm = makeButton(symbol: "checkmark",
                                 tooltip: "Save & copy (Return, or double-click the selection)",
                                 action: #selector(confirmClicked), x: x, y: y)
        confirm.contentTintColor = .systemGreen
        root.addSubview(confirm)
        x += buttonSize + 10

        setContentSize(NSSize(width: x, height: barHeight))
        root.frame = NSRect(x: 0, y: 0, width: x, height: barHeight)
        contentView = root
    }

    private func makeButton(symbol: String?, tooltip: String, action: Selector,
                            x: CGFloat, y: CGFloat) -> NSButton {
        let button = FirstMouseButton(frame: NSRect(x: x, y: y, width: buttonSize, height: buttonSize))
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        }
        button.setButtonType(.momentaryChange)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .white
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        return button
    }

    private func addSeparator(to root: NSView, x: CGFloat) -> CGFloat {
        let line = NSView(frame: NSRect(x: x + 4, y: 10, width: 1, height: barHeight - 20))
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
        root.addSubview(line)
        return x + 9
    }

    /// Place the bar under the selection; above it (or inside it) when there
    /// is no room. The user can drag it anywhere afterwards.
    func position(near selectionGlobal: CGRect, on screenFrame: CGRect) {
        let size = frame.size
        var x = selectionGlobal.midX - size.width / 2
        x = min(max(x, screenFrame.minX + 8), screenFrame.maxX - size.width - 8)
        var y = selectionGlobal.minY - size.height - 10
        if y < screenFrame.minY + 8 {
            y = selectionGlobal.maxY + 10
            if y + size.height > screenFrame.maxY - 8 {
                y = selectionGlobal.maxY - size.height - 10
            }
        }
        setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: - Custom tooltips

    /// Native help tags never appear over our screenSaver-level overlay (and
    /// the app is never active during a capture), so we show our own bubble.
    private func hoverChanged(_ point: NSPoint?) {
        guard let root = contentView else { return }
        let target: NSView? = point.flatMap { p in
            root.subviews.first { $0.toolTip != nil && $0.frame.contains(p) }
        }
        guard target !== tipTarget else { return }
        tipTarget = target
        tipWork?.cancel()
        guard let target, let text = target.toolTip else {
            ToolTipBubble.shared.hide()
            return
        }
        // First tooltip needs a hover pause; moving along the bar switches fast.
        let delay = ToolTipBubble.shared.isShowing ? 0.05 : 0.55
        let work = DispatchWorkItem { [weak self, weak target] in
            guard let self, let target else { return }
            let global = CGRect(x: self.frame.minX + target.frame.minX,
                                y: self.frame.minY + target.frame.minY,
                                width: target.frame.width,
                                height: target.frame.height)
            let screen = NSScreen.screens.first { $0.frame.intersects(self.frame) }?.frame
                ?? .zero
            ToolTipBubble.shared.show(text: text, near: global,
                                      barFrame: self.frame, screenFrame: screen)
        }
        tipWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func refreshToolSelection() {
        for (tool, button) in toolButtons {
            button.layer?.backgroundColor =
                tool == session.currentTool ? NSColor.controlAccentColor.cgColor : nil
        }
    }

    func refreshShield() {
        let active = session.shieldActive
        shieldButton.image = NSImage(systemSymbolName: active ? "shield.fill" : "shield",
                                     accessibilityDescription: "Privacy shield")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        shieldButton.layer?.backgroundColor =
            active ? NSColor.systemYellow.withAlphaComponent(0.85).cgColor : nil
        shieldButton.contentTintColor = active ? .black : .white
    }

    // MARK: - Actions

    @objc private func toolClicked(_ sender: NSButton) {
        guard let entry = toolButtons.first(where: { $0.button === sender }) else { return }
        session.currentTool = entry.tool
    }

    @objc private func shieldClicked() {
        session.setShield(!session.shieldActive)
    }

    @objc private func sizeClicked(_ sender: NSButton) {
        let menu = NSMenu()
        for size in StrokeSize.allCases {
            let item = NSMenuItem(title: size.label, action: #selector(sizePicked(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.state = size == session.currentSize ? .on : .off
            item.representedObject = size.rawValue
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.frame.height + 4), in: sender)
    }

    @objc private func sizePicked(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? Int,
              let size = StrokeSize(rawValue: raw) else { return }
        session.currentSize = size
    }

    @objc private func colorClicked(_ sender: NSButton) {
        let menu = NSMenu()
        for (index, entry) in ToolbarPalette.colors.enumerated() {
            let item = NSMenuItem(title: entry.name, action: #selector(colorPicked(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.image = Self.swatchImage(entry.color, diameter: 14)
            item.representedObject = index
            item.state = index == session.currentColorIndex ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.frame.height + 4), in: sender)
    }

    @objc private func colorPicked(_ item: NSMenuItem) {
        guard let index = item.representedObject as? Int else { return }
        session.setColorIndex(index)
        colorButton.image = Self.swatchImage(session.currentColor, diameter: 16)
    }

    @objc private func fillClicked(_ sender: NSButton) {
        let menu = NSMenu()
        let none = NSMenuItem(title: "No Fill", action: #selector(fillPicked(_:)), keyEquivalent: "")
        none.target = self
        none.image = Self.noFillImage(diameter: 14)
        none.representedObject = -1
        none.state = session.currentFillIndex == nil ? .on : .off
        menu.addItem(none)
        menu.addItem(.separator())
        for (index, entry) in ToolbarPalette.colors.enumerated() {
            let item = NSMenuItem(title: entry.name, action: #selector(fillPicked(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.image = Self.fillSwatchImage(entry.color, diameter: 14)
            item.representedObject = index
            item.state = index == session.currentFillIndex ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for opacity in FillOpacity.allCases {
            let item = NSMenuItem(title: opacity.label, action: #selector(fillOpacityPicked(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = opacity.rawValue
            item.state = opacity == session.currentFillOpacity ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.frame.height + 4), in: sender)
    }

    @objc private func fillPicked(_ item: NSMenuItem) {
        guard let index = item.representedObject as? Int else { return }
        session.setFill(index: index < 0 ? nil : index)
        refreshFillButton()
    }

    @objc private func fillOpacityPicked(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? Int,
              let opacity = FillOpacity(rawValue: raw) else { return }
        // Picking an opacity with no fill set implies "fill with the stroke color".
        session.setFill(index: session.currentFillIndex ?? session.currentColorIndex,
                        opacity: opacity)
        refreshFillButton()
    }

    private func refreshFillButton() {
        fillButton.image = session.currentFillColor.map { Self.fillSwatchImage($0, diameter: 16) }
            ?? Self.noFillImage(diameter: 16)
    }

    @objc private func ocrClicked() { session.ocrCopy() }
    @objc private func pinClicked() { session.confirm(pin: true) }
    @objc private func undoClicked() { session.undo() }
    @objc private func cancelClicked() { session.cancel() }
    @objc private func confirmClicked() { session.confirm() }
    @objc private func recordClicked() { session.startRecording() }

    private static func swatchImage(_ color: NSColor, diameter: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            color.setFill()
            circle.fill()
            NSColor.white.withAlphaComponent(0.9).setStroke()
            circle.lineWidth = 1
            circle.stroke()
            return true
        }
    }
}

extension AnnotationToolbar {
    /// A rounded square — reads as "fill" next to the round stroke-color dot.
    static func fillSwatchImage(_ color: NSColor, diameter: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            let box = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            if color.alphaComponent < 1 {
                // Checkerboard hint behind see-through fills.
                NSColor(white: 0.55, alpha: 1).setFill(); box.fill()
                NSColor(white: 0.85, alpha: 1).setFill()
                let s = rect.width / 4
                for row in 0..<4 { for col in 0..<4 where (row + col) % 2 == 0 {
                    NSRect(x: CGFloat(col) * s, y: CGFloat(row) * s, width: s, height: s)
                        .intersection(rect.insetBy(dx: 1, dy: 1)).fill()
                } }
            }
            color.setFill()
            box.fill()
            NSColor.white.withAlphaComponent(0.9).setStroke()
            box.lineWidth = 1
            box.stroke()
            return true
        }
    }

    /// An empty square with a red diagonal slash: "no fill".
    static func noFillImage(diameter: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: diameter, height: diameter), flipped: false) { rect in
            let inner = rect.insetBy(dx: 1, dy: 1)
            let box = NSBezierPath(roundedRect: inner, xRadius: 3, yRadius: 3)
            NSColor.white.withAlphaComponent(0.9).setStroke()
            box.lineWidth = 1
            box.stroke()
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: inner.minX + 1, y: inner.minY + 1))
            slash.line(to: NSPoint(x: inner.maxX - 1, y: inner.maxY - 1))
            slash.lineWidth = 1.5
            NSColor.systemRed.setStroke()
            slash.stroke()
            return true
        }
    }
}

/// Buttons on the toolbar must react to the first click even though the
/// panel never becomes key.
private final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        ToolTipBubble.shared.hide()
        super.mouseDown(with: event)
    }
}

/// The toolbar's root effect view: reports hover position so the toolbar can
/// drive the custom tooltip bubble.
private final class TrackingEffectView: NSVisualEffectView {
    var onHover: ((NSPoint?) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        onHover?(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
    }
}

/// A tooltip that actually shows over the capture overlay: a tiny ignore-mouse
/// panel one level above the toolbar, styled like the rest of the HUD.
final class ToolTipBubble: NSPanel {

    static let shared = ToolTipBubble()

    private(set) var isShowing = false
    private let label = NSTextField(wrappingLabelWithString: "")

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 30),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.94).cgColor
        content.layer?.cornerRadius = 8
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor

        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.95)
        label.lineBreakMode = .byWordWrapping
        content.addSubview(label)
        contentView = content
    }

    override var canBecomeKey: Bool { false }

    /// `targetGlobal` is the hovered button's frame in global coordinates;
    /// the bubble sits above the bar (below it when there's no room).
    func show(text: String, near targetGlobal: CGRect, barFrame: CGRect, screenFrame: CGRect) {
        let maxWidth: CGFloat = 264
        let attributes: [NSAttributedString.Key: Any] = [.font: label.font as Any]
        let bounding = (text as NSString).boundingRect(
            with: NSSize(width: maxWidth, height: 400),
            options: [.usesLineFragmentOrigin],
            attributes: attributes)
        let textSize = NSSize(width: ceil(bounding.width), height: ceil(bounding.height))
        let padding = NSSize(width: 10, height: 7)
        let size = NSSize(width: textSize.width + padding.width * 2,
                          height: textSize.height + padding.height * 2)

        label.stringValue = text
        label.frame = NSRect(x: padding.width, y: padding.height,
                             width: textSize.width, height: textSize.height)
        setContentSize(size)

        var x = targetGlobal.midX - size.width / 2
        if screenFrame.width > 0 {
            x = min(max(x, screenFrame.minX + 8), screenFrame.maxX - size.width - 8)
        }
        var y = barFrame.maxY + 8
        if screenFrame.height > 0, y + size.height > screenFrame.maxY - 8 {
            y = barFrame.minY - size.height - 8
        }
        setFrameOrigin(NSPoint(x: x, y: y))
        orderFrontRegardless()
        isShowing = true
    }

    func hide() {
        guard isShowing || isVisible else { return }
        orderOut(nil)
        isShowing = false
    }
}
