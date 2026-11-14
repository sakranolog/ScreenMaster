import AppKit

/// A borderless, non-activating panel that covers one screen during a capture
/// session. Non-activating means it can take keyboard input (Esc, Space,
/// Return) without switching the frontmost app — like the system capture UI.
final class OverlayPanel: NSPanel {

    private weak var session: CaptureSession?

    init(screen: NSScreen, session: CaptureSession, frozenImage: CGImage?, canvasRect: CGRect?) {
        self.session = session
        super.init(contentRect: screen.frame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size),
                                 session: session, screen: screen,
                                 frozenImage: frozenImage, canvasRect: canvasRect)
        contentView = view
        makeFirstResponder(view)
    }

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            session?.undo()
            return true
        }
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "r" {
            session?.startRecording()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Fills one screen's overlay panel: draws the frozen frame (or the edit-mode
/// canvas), the dimming, the rubber-band selection with resize handles,
/// window-pick highlights, annotations, privacy suggestions and the loupe.
/// All annotation coordinates are in this view's space.
final class SelectionView: NSView, NSTextFieldDelegate {

    private weak var session: CaptureSession?

    /// Snapshot taken at the hotkey press (capture mode), or the image being
    /// edited (edit mode). Nil in live capture mode.
    let frozenImage: CGImage?
    /// Image blur/pixelate previews and the privacy scan sample from.
    var previewSource: CGImage?

    let displayID: CGDirectDisplayID
    let screenFrame: NSRect

    /// Where `frozenImage`/`previewSource` maps in view coordinates: the full
    /// bounds during capture, a centered canvas in edit mode.
    private let canvasRect: CGRect?
    var imageRect: CGRect { canvasRect ?? bounds }
    var canvasBounds: CGRect { imageRect }
    private var isEditCanvas: Bool { canvasRect != nil }

    /// Set by the session once a region has been chosen on this view.
    var selectionRect: CGRect?

    // MARK: - Interaction state

    private enum SelHandle: Int, CaseIterable {
        case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left
    }

    private enum ActiveDrag {
        case none
        case selectRect                       // rubber-banding a new selection
        case selectionHandle(SelHandle)       // resizing the selection
        case draft                            // drawing a new annotation
        case moveAnnotation(index: Int, last: CGPoint)
        case annotationHandle(index: Int, handle: Int)
    }

    private var activeDrag: ActiveDrag = .none
    private var dragOrigin: CGPoint?
    private var dragRect: CGRect?
    private var snapCandidate: CGRect?
    private var draft: Annotation?
    private var lastMousePoint: CGPoint = .zero
    private var pendingClickPoint: CGPoint?

    // Text editing
    private var textField: NSTextField?
    private var editingAnnotationIndex: Int?
    private var editingFontSize: CGFloat = StrokeSize.medium.fontSize
    private var editingColor: NSColor = .systemRed

    // Transient status message ("3 sensitive areas suggested…")
    private var transientMessage: String?
    private var transientWork: DispatchWorkItem?

    private var pixelScale: CGFloat {
        if let source = previewSource ?? frozenImage {
            return CGFloat(source.width) / imageRect.width
        }
        return window?.backingScaleFactor ?? 2
    }

    init(frame: NSRect, session: CaptureSession, screen: NSScreen,
         frozenImage: CGImage?, canvasRect: CGRect?) {
        self.session = session
        self.frozenImage = frozenImage
        self.canvasRect = canvasRect
        self.displayID = screen.displayID
        self.screenFrame = screen.frame
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Coordinate helpers

    func globalRect(for viewRect: CGRect) -> CGRect {
        viewRect.offsetBy(dx: screenFrame.minX, dy: screenFrame.minY)
    }

    private func viewRect(fromGlobal rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
    }

    // MARK: - Tracking & cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.activeAlways, .mouseMoved, .inVisibleRect],
                                       owner: self))
    }

    override func resetCursorRects() {
        guard let session else { return }
        let cursor: NSCursor
        if session.phase == .annotating {
            switch session.currentTool {
            case .select: cursor = .arrow
            case .text:   cursor = .iBeam
            default:      cursor = .crosshair
            }
        } else {
            cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        guard let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        lastMousePoint = point
        pendingClickPoint = nil

        switch session.phase {
        case .selecting:
            dragOrigin = point
            dragRect = nil
            activeDrag = .selectRect

        case .windowPick:
            if let candidate = snapCandidate {
                snapCandidate = nil
                session.select(rect: candidate, in: self)
            }

        case .annotating:
            guard session.selectionView === self else { return }
            if textField != nil {
                commitTextEditing()
                return
            }
            // Selection resize handles win over every tool.
            if let selection = selectionRect, let handle = selHandle(at: point, in: selection) {
                activeDrag = .selectionHandle(handle)
                break
            }
            switch session.currentTool {
            case .select:
                mouseDownWithSelectTool(event, at: point, session: session)
            case .text:
                beginTextEditing(at: point)
            case .step:
                session.append(session.makeAnnotation(at: point))
            default:
                if event.clickCount == 2, selectionRect?.contains(point) == true {
                    session.confirm()
                    return
                }
                draft = session.makeAnnotation(at: point)
                activeDrag = .draft
            }
        }
        needsDisplay = true
    }

    private func mouseDownWithSelectTool(_ event: NSEvent, at point: CGPoint, session: CaptureSession) {
        // Edit handles of the already-selected annotation first.
        if let index = session.selectedAnnotationIndex,
           let annotation = session.annotation(at: index) {
            for (handleIndex, handlePoint) in annotation.editHandles.enumerated()
            where hypot(point.x - handlePoint.x, point.y - handlePoint.y) <= 8 {
                activeDrag = .annotationHandle(index: index, handle: handleIndex)
                return
            }
        }
        if let index = session.hitAnnotation(at: point) {
            session.selectedAnnotationIndex = index
            if event.clickCount == 2, session.annotation(at: index)?.tool == .text {
                editTextAnnotation(at: index)
                return
            }
            activeDrag = .moveAnnotation(index: index, last: point)
        } else {
            session.selectedAnnotationIndex = nil
            pendingClickPoint = point // may become a suggestion toggle on mouse-up
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let session else { return }
        let point = convert(event.locationInWindow, from: nil)
        lastMousePoint = point

        switch activeDrag {
        case .selectRect:
            if let origin = dragOrigin {
                dragRect = CGRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                                  width: abs(point.x - origin.x), height: abs(point.y - origin.y))
                    .intersection(bounds)
            }
        case .selectionHandle(let handle):
            if let selection = selectionRect {
                selectionRect = resize(selection, handle: handle, to: point, limit: canvasBounds)
                session.selectionDidChange(commit: false)
            }
        case .draft:
            draft?.end = point
        case .moveAnnotation(let index, let last):
            session.updateAnnotation(at: index) {
                $0.move(by: CGPoint(x: point.x - last.x, y: point.y - last.y))
            }
            activeDrag = .moveAnnotation(index: index, last: point)
        case .annotationHandle(let index, let handle):
            session.updateAnnotation(at: index) { $0.moveHandle(handle, to: point) }
        case .none:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let session else { return }
        let point = convert(event.locationInWindow, from: nil)

        switch activeDrag {
        case .selectRect:
            defer { dragOrigin = nil; dragRect = nil }
            if let rect = dragRect, rect.width >= 4, rect.height >= 4 {
                session.select(rect: rect, in: self)
            } else if session.isRecordMode {
                // Record mode: a plain click records the whole screen.
                session.select(rect: bounds, in: self)
            }
        case .selectionHandle:
            session.selectionDidChange(commit: true)
        case .draft:
            if let draft, draft.isMeaningful {
                session.append(draft)
            } else if session.toggleSuggestion(at: point) {
                // A plain click on a privacy suggestion toggles it.
            }
            draft = nil
        case .moveAnnotation, .annotationHandle:
            break
        case .none:
            if session.phase == .annotating, let down = pendingClickPoint,
               hypot(point.x - down.x, point.y - down.y) < 3 {
                _ = session.toggleSuggestion(at: point)
            }
        }
        activeDrag = .none
        pendingClickPoint = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        guard let session else { return }
        if session.phase == .windowPick {
            let frame = session.snapWindowFrame(at: NSEvent.mouseLocation)
            let local = frame.map { viewRect(fromGlobal: $0).intersection(bounds) }
            let candidate = (local?.isEmpty == false) ? local : nil
            if candidate != snapCandidate {
                snapCandidate = candidate
                needsDisplay = true
            }
            session.clearSnapCandidates(except: self)
        }
        if session.phase != .annotating {
            NSCursor.crosshair.set()
        }
    }

    override func keyDown(with event: NSEvent) {
        session?.handleKey(event)
    }

    func clearSnapCandidate() {
        if snapCandidate != nil {
            snapCandidate = nil
            needsDisplay = true
        }
    }

    /// Break the NSTrackingArea → owner reference and drop subviews so the
    /// view (and its frozen screen image) is released when the session ends.
    func teardown() {
        commitTextEditing(cancel: true)
        transientWork?.cancel()
        trackingAreas.forEach(removeTrackingArea)
    }

    // MARK: - Selection handles

    private func selHandle(at point: CGPoint, in selection: CGRect) -> SelHandle? {
        SelHandle.allCases.first {
            let p = handlePoint($0, in: selection)
            return hypot(point.x - p.x, point.y - p.y) <= 8
        }
    }

    private func handlePoint(_ handle: SelHandle, in r: CGRect) -> CGPoint {
        switch handle {
        case .bottomLeft:  return CGPoint(x: r.minX, y: r.minY)
        case .bottom:      return CGPoint(x: r.midX, y: r.minY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.minY)
        case .right:       return CGPoint(x: r.maxX, y: r.midY)
        case .topRight:    return CGPoint(x: r.maxX, y: r.maxY)
        case .top:         return CGPoint(x: r.midX, y: r.maxY)
        case .topLeft:     return CGPoint(x: r.minX, y: r.maxY)
        case .left:        return CGPoint(x: r.minX, y: r.midY)
        }
    }

    private func resize(_ r: CGRect, handle: SelHandle, to p: CGPoint, limit: CGRect) -> CGRect {
        let minSide: CGFloat = 4
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        let px = min(max(p.x, limit.minX), limit.maxX)
        let py = min(max(p.y, limit.minY), limit.maxY)

        switch handle {
        case .left, .topLeft, .bottomLeft:    minX = min(px, maxX - minSide)
        case .right, .topRight, .bottomRight: maxX = max(px, minX + minSide)
        default: break
        }
        switch handle {
        case .bottom, .bottomLeft, .bottomRight: minY = min(py, maxY - minSide)
        case .top, .topLeft, .topRight:          maxY = max(py, minY + minSide)
        default: break
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // MARK: - Text tool

    func beginTextEditing(at point: CGPoint) {
        guard let session else { return }
        beginTextEditing(origin: CGPoint(x: point.x, y: point.y - 26),
                         text: "",
                         fontSize: session.currentSize.fontSize,
                         color: session.currentColor,
                         replacing: nil)
    }

    private func editTextAnnotation(at index: Int) {
        guard let annotation = session?.annotation(at: index), annotation.tool == .text else { return }
        editingAnnotationIndex = index
        beginTextEditing(origin: CGPoint(x: annotation.start.x - 2, y: annotation.start.y - 4),
                         text: annotation.text,
                         fontSize: annotation.fontSize,
                         color: annotation.color,
                         replacing: index)
        needsDisplay = true
    }

    private func beginTextEditing(origin: CGPoint, text: String, fontSize: CGFloat,
                                  color: NSColor, replacing index: Int?) {
        commitTextEditing()
        editingAnnotationIndex = index
        editingFontSize = fontSize
        editingColor = color

        let height = fontSize + 10
        let field = NSTextField(frame: NSRect(x: origin.x, y: origin.y, width: 160, height: height))
        field.font = .systemFont(ofSize: fontSize, weight: .semibold)
        field.textColor = color
        field.drawsBackground = true
        field.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        field.isBordered = false
        field.focusRingType = .none
        field.placeholderString = "Text"
        field.stringValue = text
        field.delegate = self
        addSubview(field)
        window?.makeFirstResponder(field)
        textField = field
        resizeTextFieldToFit()
    }

    /// Turns the in-progress text field into an annotation (unless cancelled
    /// or empty) and removes it.
    func commitTextEditing(cancel: Bool = false) {
        guard let field = textField else { return }
        let string = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Match NSTextField's internal text padding so the committed
        // annotation lands where the field showed it.
        let origin = CGPoint(x: field.frame.minX + 2, y: field.frame.minY + 4)
        let replacing = editingAnnotationIndex
        field.removeFromSuperview()
        textField = nil
        editingAnnotationIndex = nil
        window?.makeFirstResponder(self)

        if let session {
            if let index = replacing {
                if cancel {
                    // keep the original annotation untouched
                } else if string.isEmpty {
                    session.deleteAnnotation(at: index)
                } else {
                    session.updateAnnotation(at: index) { $0.text = string }
                }
            } else if !cancel, !string.isEmpty {
                var annotation = Annotation(tool: .text, start: origin, end: origin,
                                            color: editingColor)
                annotation.fontSize = editingFontSize
                annotation.text = string
                session.append(annotation)
            }
        }
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            commitTextEditing()
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            commitTextEditing(cancel: true)
            return true
        }
        return false
    }

    func controlTextDidChange(_ notification: Notification) {
        resizeTextFieldToFit()
    }

    private func resizeTextFieldToFit() {
        guard let field = textField else { return }
        var frame = field.frame
        frame.size.width = max(120, field.attributedStringValue.size().width + 24)
        field.frame = frame
    }

    // MARK: - Transient message

    func showTransientMessage(_ text: String) {
        transientMessage = text
        needsDisplay = true
        transientWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.transientMessage = nil
            self?.needsDisplay = true
        }
        transientWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let session, let cg = NSGraphicsContext.current?.cgContext else { return }

        if isEditCanvas {
            // Edit mode: dark backdrop, white base under the image (in case
            // it has transparency), then the image itself.
            NSColor.black.withAlphaComponent(0.55).setFill()
            bounds.fill()
            NSColor.white.setFill()
            imageRect.fill()
        }
        if let frozenImage {
            cg.interpolationQuality = .high
            cg.draw(frozenImage, in: imageRect)
        }

        // Dim everything except the current "hole" (selection, drag, or
        // hovered window). In live mode the un-dimmed hole shows the live
        // screen through the transparent window.
        let hole = currentHole()
        let dim = NSBezierPath(rect: bounds)
        if let hole, !hole.isEmpty {
            dim.appendRect(hole)
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.25).setFill()
        dim.fill()

        if session.phase == .windowPick, let candidate = snapCandidate {
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            candidate.fill()
            let border = NSBezierPath(rect: candidate)
            border.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            border.stroke()
        } else if let hole, !hole.isEmpty {
            let outline = NSBezierPath(rect: hole.insetBy(dx: -1, dy: -1))
            outline.lineWidth = 2.5
            NSColor.black.withAlphaComponent(0.35).setStroke()
            outline.stroke()
            let border = NSBezierPath(rect: hole)
            border.lineWidth = 1.5
            NSColor.white.setStroke()
            border.stroke()
            drawSizeBadge(for: hole)
            if session.phase == .annotating {
                drawSelectionHandles(for: hole)
            }
        }

        if session.selectionView === self {
            drawSuggestions(session)
            for (index, annotation) in session.annotations.enumerated()
            where index != editingAnnotationIndex {
                AnnotationRenderer.draw(annotation, source: previewSource, imageRect: imageRect)
            }
            if let draft {
                AnnotationRenderer.draw(draft, source: previewSource, imageRect: imageRect)
            }
            if let index = session.selectedAnnotationIndex,
               let annotation = session.annotation(at: index) {
                drawSelectedHighlight(annotation)
            }
        }

        if case .selectRect = activeDrag {
            drawLoupe(at: lastMousePoint)
        } else if case .selectionHandle = activeDrag {
            drawLoupe(at: lastMousePoint)
        }

        drawHintIfNeeded()
        drawTransientMessage()
    }

    private func currentHole() -> CGRect? {
        if let selectionRect { return selectionRect }
        if let dragRect { return dragRect }
        if session?.phase == .windowPick { return snapCandidate }
        return nil
    }

    private func drawSuggestions(_ session: CaptureSession) {
        for suggestion in session.suggestions {
            if suggestion.enabled {
                AnnotationRenderer.draw(suggestion.annotation, source: previewSource,
                                        imageRect: imageRect)
            }
            let border = NSBezierPath(rect: suggestion.annotation.rect)
            border.setLineDash([4, 3], count: 2, phase: 0)
            border.lineWidth = 1.5
            (suggestion.enabled ? NSColor.systemYellow
                                : NSColor.white.withAlphaComponent(0.45)).setStroke()
            border.stroke()
        }
    }

    private func drawSelectedHighlight(_ annotation: Annotation) {
        let outline = NSBezierPath(rect: annotation.selectionBounds)
        outline.setLineDash([5, 3], count: 2, phase: 0)
        outline.lineWidth = 1.5
        NSColor.controlAccentColor.setStroke()
        outline.stroke()

        for point in annotation.editHandles {
            let rect = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: rect)
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    private func drawSelectionHandles(for rect: CGRect) {
        for handle in SelHandle.allCases {
            let p = handlePoint(handle, in: rect)
            let square = CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
            NSColor.black.withAlphaComponent(0.5).setFill()
            square.insetBy(dx: -1, dy: -1).fill()
            NSColor.white.setFill()
            square.fill()
        }
    }

    private func drawLoupe(at point: CGPoint) {
        guard let source = frozenImage, bounds.contains(point) else { return }
        let diameter: CGFloat = 110
        let zoom: CGFloat = 8

        var origin = CGPoint(x: point.x + 24, y: point.y - 24 - diameter)
        if origin.x + diameter > bounds.maxX - 8 { origin.x = point.x - 24 - diameter }
        if origin.y < 8 { origin.y = point.y + 24 }
        let loupeRect = CGRect(origin: origin, size: CGSize(width: diameter, height: diameter))

        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        cg.saveGState()
        NSBezierPath(ovalIn: loupeRect).addClip()
        NSColor.black.setFill()
        loupeRect.fill()
        cg.interpolationQuality = .none
        // Draw the source scaled up so `point` lands at the loupe's center.
        let target = CGRect(
            x: loupeRect.midX - (point.x - imageRect.minX) * zoom,
            y: loupeRect.midY - (point.y - imageRect.minY) * zoom,
            width: imageRect.width * zoom,
            height: imageRect.height * zoom)
        cg.draw(source, in: target)
        // Center crosshair.
        NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
        let cross = NSBezierPath()
        cross.move(to: CGPoint(x: loupeRect.midX - 8, y: loupeRect.midY))
        cross.line(to: CGPoint(x: loupeRect.midX + 8, y: loupeRect.midY))
        cross.move(to: CGPoint(x: loupeRect.midX, y: loupeRect.midY - 8))
        cross.line(to: CGPoint(x: loupeRect.midX, y: loupeRect.midY + 8))
        cross.lineWidth = 1
        cross.stroke()
        cg.restoreGState()

        let ring = NSBezierPath(ovalIn: loupeRect)
        ring.lineWidth = 2
        NSColor.white.setStroke()
        ring.stroke()
        let outerRing = NSBezierPath(ovalIn: loupeRect.insetBy(dx: -1.5, dy: -1.5))
        outerRing.lineWidth = 1
        NSColor.black.withAlphaComponent(0.4).setStroke()
        outerRing.stroke()
    }

    private func drawSizeBadge(for rect: CGRect) {
        let rec = session?.isRecordMode == true ? "● REC   " : ""
        let text = rec + "\(Int(round(rect.width * pixelScale))) × \(Int(round(rect.height * pixelScale)))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let padding = CGSize(width: 6, height: 3)
        var badge = CGRect(x: rect.maxX - size.width - padding.width * 2,
                           y: rect.minY - size.height - padding.height * 2 - 6,
                           width: size.width + padding.width * 2,
                           height: size.height + padding.height * 2)
        if badge.minY < 4 { badge.origin.y = rect.minY + 6 }
        badge.origin.x = max(badge.origin.x, 4)

        let pill = NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4)
        (rec.isEmpty ? NSColor.black.withAlphaComponent(0.65)
                     : NSColor.systemRed.withAlphaComponent(0.85)).setFill()
        pill.fill()
        (text as NSString).draw(at: CGPoint(x: badge.minX + padding.width,
                                            y: badge.minY + padding.height),
                                withAttributes: attributes)
    }

    private func drawHintIfNeeded() {
        guard let session, selectionRect == nil, dragRect == nil, dragOrigin == nil else { return }
        let text: String
        switch session.phase {
        case .selecting where session.isRecordMode:
            text = "● Drag to record an area   ·   Click: whole screen   ·   Space: window   ·   Esc: cancel"
        case .windowPick where session.isRecordMode:
            text = "● Click a window to record it   ·   Space: area mode   ·   Esc: cancel"
        case .selecting:
            text = "Drag to select an area   ·   Space: window mode   ·   Esc: cancel"
        case .windowPick:
            text = "Click a window to capture it   ·   Space: area mode   ·   Esc: cancel"
        case .annotating:
            return
        }
        drawPill(text, centerX: bounds.midX, topY: bounds.maxY - 62, emphasized: false)
    }

    private func drawTransientMessage() {
        guard let transientMessage else { return }
        let anchor = selectionRect ?? imageRect
        let topY = min(anchor.maxY + 44, bounds.maxY - 10)
        drawPill(transientMessage, centerX: anchor.midX, topY: topY, emphasized: true)
    }

    private func drawPill(_ text: String, centerX: CGFloat, topY: CGFloat, emphasized: Bool) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        var pillRect = CGRect(x: centerX - size.width / 2 - 14,
                              y: topY - size.height - 14,
                              width: size.width + 28,
                              height: size.height + 14)
        pillRect.origin.x = min(max(pillRect.origin.x, 8), bounds.maxX - pillRect.width - 8)

        let pill = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2,
                                yRadius: pillRect.height / 2)
        NSColor.black.withAlphaComponent(emphasized ? 0.75 : 0.55).setFill()
        pill.fill()
        (text as NSString).draw(at: CGPoint(x: pillRect.minX + 14, y: pillRect.minY + 7),
                                withAttributes: attributes)
    }
}
