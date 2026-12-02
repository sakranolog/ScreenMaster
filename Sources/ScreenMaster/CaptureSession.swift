import AppKit

/// The image produced by a completed capture, plus everything the output
/// side needs: point size (for PNG DPI) and where it came from on screen
/// (for pinning and the thumbnail HUD).
struct CaptureResult {
    let image: CGImage
    let pointSize: CGSize
    let globalRect: CGRect
}

/// What a session hands back when it finishes.
enum CaptureOutcome {
    case image(CaptureResult, pin: Bool)
    case text(String, globalRect: CGRect)
    /// Start a screen recording of this region. `overlay` holds annotations
    /// to keep on top of the region for the whole recording.
    case record(globalRect: CGRect, displayID: CGDirectDisplayID, overlay: NSImage?)
}

/// A privacy-scan suggestion: a proposed pixelate area the user can toggle.
struct Suggestion {
    var annotation: Annotation
    var enabled: Bool
    let reason: String
}

/// One interactive session, from hotkey (or "Edit Last Capture") to finished
/// outcome. Owns the overlay panels, the selection/annotation state, and the
/// floating toolbar. Calls `completion` exactly once — with nil if cancelled.
final class CaptureSession {

    enum Mode {
        case capture(freeze: Bool)
        /// Re-annotate an existing image (Edit Last Capture).
        case edit(image: CGImage, pointSize: CGSize)
        /// Pick a region (or window, or whole screen) and start recording it.
        case record
    }

    enum Phase {
        case selecting   // drag out a rectangle
        case windowPick  // Space: hover a window, click to grab its frame
        case annotating  // selection made; toolbar visible
    }

    let mode: Mode
    private(set) var phase: Phase = .selecting

    var isEditMode: Bool {
        if case .edit = mode { return true }
        return false
    }

    var isRecordMode: Bool {
        if case .record = mode { return true }
        return false
    }

    private var freeze: Bool {
        switch mode {
        case .capture(let freeze): return freeze
        case .edit: return true
        case .record: return false
        }
    }

    // MARK: - Tool state (persisted across sessions)

    var currentTool: AnnotationTool = .arrow {
        didSet {
            Settings.shared.lastTool = currentTool
            if currentTool != .select { selectedAnnotationIndex = nil }
            toolDidChange()
        }
    }

    private(set) var currentColorIndex: Int = 0
    var currentColor: NSColor { ToolbarPalette.colors[currentColorIndex].color }

    var currentSize: StrokeSize = .medium {
        didSet { Settings.shared.lastSize = currentSize }
    }

    func setColorIndex(_ index: Int) {
        guard ToolbarPalette.colors.indices.contains(index) else { return }
        currentColorIndex = index
        Settings.shared.lastColorIndex = index
    }

    /// Shape fill: palette index (nil = no fill) and opacity.
    private(set) var currentFillIndex: Int?
    private(set) var currentFillOpacity: FillOpacity = .solid

    var currentFillColor: NSColor? {
        currentFillIndex.map {
            ToolbarPalette.colors[$0].color.withAlphaComponent(currentFillOpacity.alpha)
        }
    }

    /// Change the fill for new shapes, and for the selected shape if any.
    func setFill(index: Int?, opacity: FillOpacity? = nil) {
        if let index, !ToolbarPalette.colors.indices.contains(index) { return }
        currentFillIndex = index
        if let opacity { currentFillOpacity = opacity }
        Settings.shared.lastFillIndex = currentFillIndex
        Settings.shared.lastFillOpacity = currentFillOpacity
        if let selected = selectedAnnotationIndex,
           let a = annotation(at: selected), a.tool == .rect || a.tool == .ellipse {
            let fill = currentFillColor
            updateAnnotation(at: selected) { $0.fillColor = fill }
        }
    }

    /// A fresh annotation pre-filled with the current tool/color/size.
    func makeAnnotation(at point: CGPoint) -> Annotation {
        var annotation = Annotation(tool: currentTool, start: point, end: point,
                                    color: currentColor)
        annotation.lineWidth = currentSize.lineWidth
        if currentTool == .rect || currentTool == .ellipse {
            annotation.fillColor = currentFillColor
        }
        annotation.fontSize = currentSize.fontSize
        if currentTool == .step {
            annotation.text = String(nextStepNumber())
        }
        return annotation
    }

    private func nextStepNumber() -> Int {
        annotations.filter { $0.tool == .step }.count + 1
    }

    // MARK: - Annotations & selection state

    private(set) var annotations: [Annotation] = []

    var selectedAnnotationIndex: Int? {
        didSet { selectionView?.needsDisplay = true }
    }

    /// Privacy-scan suggestions (🛡). Rendered under the user's annotations.
    private(set) var suggestions: [Suggestion] = []
    private(set) var shieldActive = false
    private var scanGeneration = 0
    private var rescanWork: DispatchWorkItem?

    /// Frames of other apps' windows for window-pick mode (global coordinates).
    private(set) var snapWindowFrames: [CGRect] = []

    /// The view the user made the selection on (annotations live there).
    private(set) var selectionView: SelectionView?

    private var panels: [OverlayPanel] = []
    private(set) var toolbar: AnnotationToolbar?
    private let completion: (CaptureOutcome?) -> Void
    private var finished = false

    init(mode: Mode, completion: @escaping (CaptureOutcome?) -> Void) {
        self.mode = mode
        self.completion = completion
        currentTool = Settings.shared.lastTool
        currentColorIndex = Settings.shared.lastColorIndex
        currentSize = Settings.shared.lastSize
        currentFillIndex = Settings.shared.lastFillIndex
        currentFillOpacity = Settings.shared.lastFillOpacity
    }

    // MARK: - Lifecycle

    func begin() {
        AnnotationRenderer.clearCache()

        switch mode {
        case .edit(let image, let pointSize):
            beginEditing(image: image, pointSize: pointSize)

        case .record:
            snapWindowFrames = DisplayCapturer.onScreenWindowFrames()
            showPanels(frozenImages: [:])

        case .capture(let freeze):
            snapWindowFrames = DisplayCapturer.onScreenWindowFrames()
            guard freeze else {
                showPanels(frozenImages: [:])
                return
            }
            // Snapshot every display *before* any overlay window exists, so
            // the frozen frame is exactly what was on screen at the hotkey.
            let group = DispatchGroup()
            var images: [CGDirectDisplayID: CGImage] = [:]
            for screen in NSScreen.screens {
                let id = screen.displayID
                group.enter()
                DisplayCapturer.capture(displayID: id) { image in
                    if let image { images[id] = image }
                    group.leave()
                }
            }
            group.notify(queue: .main) { [weak self] in
                guard let self else { return }
                guard !images.isEmpty else {
                    self.finish(nil)
                    ScreenshotManager.presentError(
                        "Couldn't read the screen. Check that ScreenMaster is enabled in "
                        + "System Settings → Privacy & Security → Screen Recording.")
                    return
                }
                self.showPanels(frozenImages: images)
            }
        }
    }

    private func showPanels(frozenImages: [CGDirectDisplayID: CGImage]) {
        guard !finished else { return }
        for screen in NSScreen.screens {
            let panel = OverlayPanel(screen: screen, session: self,
                                     frozenImage: frozenImages[screen.displayID],
                                     canvasRect: nil)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        // Give keyboard focus (Esc, Space, Return) to the screen with the cursor.
        let mouse = NSEvent.mouseLocation
        let target = panels.first { $0.frame.contains(mouse) } ?? panels.first
        target?.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.set()
    }

    private func beginEditing(image: CGImage, pointSize: CGSize) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) }
            ?? NSScreen.main ?? NSScreen.screens[0]

        // Fit the image (at its point size) into the screen, centered.
        let visible = screen.visibleFrame.offsetBy(dx: -screen.frame.minX,
                                                   dy: -screen.frame.minY)
        let fit = min(1, min(visible.width * 0.88 / pointSize.width,
                             visible.height * 0.88 / pointSize.height))
        let size = CGSize(width: pointSize.width * fit, height: pointSize.height * fit)
        let canvas = CGRect(x: visible.midX - size.width / 2,
                            y: visible.midY - size.height / 2,
                            width: size.width, height: size.height)

        let panel = OverlayPanel(screen: screen, session: self,
                                 frozenImage: image, canvasRect: canvas)
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panels.append(panel)

        guard let view = panel.contentView as? SelectionView else { return }
        phase = .annotating
        selectionView = view
        view.selectionRect = canvas
        view.previewSource = image
        showToolbar(near: canvas, on: view)
    }

    func cancel() { finish(nil) }

    private func finish(_ outcome: CaptureOutcome?) {
        guard !finished else { return }
        finished = true
        rescanWork?.cancel()
        toolbar?.orderOut(nil)
        toolbar = nil
        for panel in panels {
            (panel.contentView as? SelectionView)?.teardown()
            panel.orderOut(nil)
        }
        panels = []
        completion(outcome)
    }

    // MARK: - Selection

    /// Called by a view when the user finishes dragging a region (or clicks a
    /// window in window-pick mode).
    func select(rect: CGRect, in view: SelectionView) {
        if isRecordMode {
            // Record mode: letting go of the drag starts the recording.
            finish(.record(globalRect: view.globalRect(for: rect), displayID: view.displayID,
                           overlay: nil))
            return
        }
        phase = .annotating
        selectionView = view
        view.selectionRect = rect

        if freeze {
            view.previewSource = view.frozenImage
        } else {
            // Grab a still now so blur/pixelate previews and the privacy scan
            // have pixels to sample. The final image is re-captured at
            // confirm time.
            let excluded = overlayWindowNumbers()
            DisplayCapturer.capture(displayID: view.displayID,
                                    excludedWindowNumbers: excluded) { [weak self, weak view] image in
                guard let self, !self.finished, let view else { return }
                view.previewSource = image
                view.needsDisplay = true
                if self.shieldActive { self.runScan() }
            }
        }

        showToolbar(near: rect, on: view)
        view.window?.makeKeyAndOrderFront(nil)
        refreshAllViews()
    }

    private func showToolbar(near rect: CGRect, on view: SelectionView) {
        let toolbar = AnnotationToolbar(session: self)
        toolbar.position(near: view.globalRect(for: rect), on: view.screenFrame)
        toolbar.orderFrontRegardless()
        self.toolbar = toolbar
    }

    /// Called by the view while the selection is moved/resized. `commit` is
    /// true once the gesture ends (mouse up / after a nudge).
    func selectionDidChange(commit: Bool) {
        selectionView?.needsDisplay = true
        guard commit, let view = selectionView, let sel = view.selectionRect else { return }
        if let toolbar, !toolbar.userMoved {
            toolbar.position(near: view.globalRect(for: sel), on: view.screenFrame)
        }
        if shieldActive { scheduleRescan() }
    }

    func toggleWindowPickMode() {
        switch phase {
        case .selecting:  phase = .windowPick
        case .windowPick: phase = .selecting
        case .annotating: return
        }
        clearSnapCandidates(except: nil)
        refreshAllViews()
    }

    /// Frontmost snap-window frame under the given global point.
    func snapWindowFrame(at globalPoint: CGPoint) -> CGRect? {
        snapWindowFrames.first { $0.contains(globalPoint) }
    }

    /// Only the view under the cursor may show a window-pick highlight.
    func clearSnapCandidates(except view: SelectionView?) {
        for panel in panels {
            if let other = panel.contentView as? SelectionView, other !== view {
                other.clearSnapCandidate()
            }
        }
    }

    // MARK: - Annotation editing

    func append(_ annotation: Annotation) {
        annotations.append(annotation)
        selectionView?.needsDisplay = true
    }

    func hitAnnotation(at point: CGPoint) -> Int? {
        annotations.indices.reversed().first { annotations[$0].hitTest(point) }
    }

    func annotation(at index: Int) -> Annotation? {
        annotations.indices.contains(index) ? annotations[index] : nil
    }

    func updateAnnotation(at index: Int, _ mutate: (inout Annotation) -> Void) {
        guard annotations.indices.contains(index) else { return }
        mutate(&annotations[index])
        selectionView?.needsDisplay = true
    }

    func deleteAnnotation(at index: Int) {
        guard annotations.indices.contains(index) else { return }
        annotations.remove(at: index)
        selectedAnnotationIndex = nil
        selectionView?.needsDisplay = true
    }

    func undo() {
        guard phase == .annotating, !annotations.isEmpty else { return }
        annotations.removeLast()
        if let selected = selectedAnnotationIndex, !annotations.indices.contains(selected) {
            selectedAnnotationIndex = nil
        }
        selectionView?.needsDisplay = true
    }

    private func toolDidChange() {
        toolbar?.refreshToolSelection()
        guard let view = selectionView else { return }
        view.commitTextEditing()
        view.window?.invalidateCursorRects(for: view)
        view.needsDisplay = true
    }

    private func refreshAllViews() {
        for panel in panels {
            panel.contentView?.needsDisplay = true
            if let view = panel.contentView as? SelectionView {
                panel.invalidateCursorRects(for: view)
            }
        }
    }

    // MARK: - Privacy shield

    func setShield(_ active: Bool) {
        guard phase == .annotating else { return }
        shieldActive = active
        toolbar?.refreshShield()
        if active {
            runScan()
        } else {
            suggestions = []
            selectionView?.needsDisplay = true
        }
    }

    private func scheduleRescan() {
        rescanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runScan() }
        rescanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func runScan() {
        guard shieldActive, let view = selectionView, let sel = view.selectionRect else { return }
        guard let source = view.previewSource,
              let cropped = Self.pixelCrop(of: source, viewRect: sel, imageRect: view.imageRect)
        else {
            view.showTransientMessage("Nothing to scan yet")
            return
        }
        scanGeneration += 1
        let generation = scanGeneration
        let scale = CGFloat(source.width) / view.imageRect.width
        view.showTransientMessage("Scanning for sensitive info…")

        PrivacyScanner.scan(image: cropped) { [weak self] hits in
            guard let self, self.shieldActive, generation == self.scanGeneration,
                  !self.finished, let view = self.selectionView else { return }
            self.suggestions = hits.compactMap { hit in
                let viewRect = CGRect(x: sel.minX + hit.pixelRect.minX / scale,
                                      y: sel.maxY - hit.pixelRect.maxY / scale,
                                      width: hit.pixelRect.width / scale,
                                      height: hit.pixelRect.height / scale)
                    .insetBy(dx: -3, dy: -3)
                    .intersection(sel)
                guard viewRect.width >= 2, viewRect.height >= 2 else { return nil }
                var annotation = Annotation(tool: .blur,
                                            start: viewRect.origin,
                                            end: CGPoint(x: viewRect.maxX, y: viewRect.maxY),
                                            color: .systemYellow)
                annotation.lineWidth = 1.5
                return Suggestion(annotation: annotation, enabled: true, reason: hit.reason)
            }
            let count = self.suggestions.count
            view.showTransientMessage(count == 0
                ? "No sensitive text found"
                : "\(count) sensitive area\(count == 1 ? "" : "s") suggested — click any to toggle")
            view.needsDisplay = true
        }
    }

    /// Toggle the suggestion under `point`, if any. Returns true if one was hit.
    func toggleSuggestion(at point: CGPoint) -> Bool {
        guard shieldActive else { return false }
        for index in suggestions.indices.reversed()
        where suggestions[index].annotation.rect.insetBy(dx: -2, dy: -2).contains(point) {
            suggestions[index].enabled.toggle()
            selectionView?.needsDisplay = true
            return true
        }
        return false
    }

    // MARK: - Keyboard

    func handleKey(_ event: NSEvent) {
        let shift = event.modifierFlags.contains(.shift)
        let step: CGFloat = shift ? 10 : 1
        switch event.keyCode {
        case 53: // Esc
            if selectedAnnotationIndex != nil {
                selectedAnnotationIndex = nil
            } else {
                cancel()
            }
        case 36, 76: // Return / keypad Enter
            if phase == .annotating { confirm() }
        case 49: // Space
            toggleWindowPickMode()
        case 51, 117: // Delete / forward delete
            if let index = selectedAnnotationIndex { deleteAnnotation(at: index) }
        case 123: nudge(dx: -step, dy: 0)
        case 124: nudge(dx: step, dy: 0)
        case 125: nudge(dx: 0, dy: -step)
        case 126: nudge(dx: 0, dy: step)
        case 6 where event.modifierFlags.contains(.command): // ⌘Z
            undo()
        default:
            break
        }
    }

    /// Arrow keys move the selected annotation, or the selection itself.
    private func nudge(dx: CGFloat, dy: CGFloat) {
        guard phase == .annotating, let view = selectionView else { return }
        if let index = selectedAnnotationIndex {
            updateAnnotation(at: index) { $0.move(by: CGPoint(x: dx, y: dy)) }
        } else if var sel = view.selectionRect {
            let limit = view.canvasBounds
            sel.origin.x = min(max(sel.origin.x + dx, limit.minX), limit.maxX - sel.width)
            sel.origin.y = min(max(sel.origin.y + dy, limit.minY), limit.maxY - sel.height)
            view.selectionRect = sel
            selectionDidChange(commit: true)
        }
    }

    // MARK: - Outcomes

    func confirm(pin: Bool = false) {
        guard phase == .annotating,
              let view = selectionView,
              let selection = view.selectionRect else { return }
        view.commitTextEditing()

        let imageRect = view.imageRect
        let toDraw = suggestions.filter(\.enabled).map(\.annotation) + annotations
        let pointSize = resultPointSize(selection: selection, imageRect: imageRect)
        let globalRect = view.globalRect(for: selection)

        acquireFinalSource { [weak self] source in
            guard let self, !self.finished else { return }
            guard let source,
                  let image = Self.composite(source: source, selection: selection,
                                             imageRect: imageRect, annotations: toDraw)
            else {
                self.finish(nil)
                ScreenshotManager.presentError("Couldn't render the screenshot.")
                return
            }
            let result = CaptureResult(image: image, pointSize: pointSize, globalRect: globalRect)
            self.finish(.image(result, pin: pin))
        }
    }

    /// Toolbar ● / ⌘R: record the selected area as video instead. Annotations
    /// and enabled privacy blurs stay on top of the region while recording.
    func startRecording() {
        guard phase == .annotating, !isEditMode,
              let view = selectionView,
              let selection = view.selectionRect else { return }
        view.commitTextEditing()
        let toDraw = suggestions.filter(\.enabled).map(\.annotation) + annotations
        let overlay = Self.overlayImage(annotations: toDraw, selection: selection,
                                        source: view.previewSource, imageRect: view.imageRect,
                                        fallbackScale: view.window?.backingScaleFactor ?? 2)
        finish(.record(globalRect: view.globalRect(for: selection), displayID: view.displayID,
                       overlay: overlay))
    }

    /// Annotations alone on a transparent canvas the size of the selection.
    private static func overlayImage(annotations: [Annotation], selection: CGRect,
                                     source: CGImage?, imageRect: CGRect,
                                     fallbackScale: CGFloat) -> NSImage? {
        guard !annotations.isEmpty else { return nil }
        let scale = source.map { CGFloat($0.width) / imageRect.width } ?? fallbackScale
        let width = max(1, Int((selection.width * scale).rounded()))
        let height = max(1, Int((selection.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -selection.minX, y: -selection.minY)
        for annotation in annotations {
            AnnotationRenderer.draw(annotation, source: source, imageRect: imageRect)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        return NSImage(cgImage: image, size: selection.size)
    }

    /// OCR the selection and finish with the recognized text (copy-text tool).
    func ocrCopy() {
        guard phase == .annotating,
              let view = selectionView,
              let selection = view.selectionRect else { return }
        view.commitTextEditing()
        let imageRect = view.imageRect
        let globalRect = view.globalRect(for: selection)
        view.showTransientMessage("Recognizing text…")

        acquireFinalSource { [weak self] source in
            guard let self, !self.finished else { return }
            guard let source,
                  let cropped = Self.pixelCrop(of: source, viewRect: selection, imageRect: imageRect)
            else {
                self.finish(nil)
                return
            }
            TextRecognizer.plainText(in: cropped) { [weak self] text in
                guard let self, !self.finished else { return }
                self.finish(.text(text, globalRect: globalRect))
            }
        }
    }

    /// The image the final composite should be built from.
    private func acquireFinalSource(_ completion: @escaping (CGImage?) -> Void) {
        guard let view = selectionView else { completion(nil); return }
        switch mode {
        case .edit(let image, _):
            completion(image)
        case .record:
            completion(nil)
        case .capture(let freeze):
            if freeze, let frozen = view.frozenImage {
                completion(frozen)
            } else if DisplayCapturer.canExcludeWindows {
                // Live mode on macOS 14+: capture with our overlay windows
                // filtered out — no visible blink.
                DisplayCapturer.capture(displayID: view.displayID,
                                        excludedWindowNumbers: overlayWindowNumbers(),
                                        completion: completion)
            } else {
                // macOS 13 fallback: hide the overlays, give the compositor a
                // moment, then capture.
                toolbar?.orderOut(nil)
                for panel in panels { panel.orderOut(nil) }
                let displayID = view.displayID
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    DisplayCapturer.capture(displayID: displayID, completion: completion)
                }
            }
        }
    }

    private func resultPointSize(selection: CGRect, imageRect: CGRect) -> CGSize {
        if case .edit(_, let originalPointSize) = mode {
            // Keep the original image's DPI even when it's displayed scaled.
            return CGSize(width: originalPointSize.width * selection.width / imageRect.width,
                          height: originalPointSize.height * selection.height / imageRect.height)
        }
        return selection.size
    }

    private func overlayWindowNumbers() -> Set<Int> {
        var numbers = Set(panels.map(\.windowNumber))
        if let toolbar { numbers.insert(toolbar.windowNumber) }
        return numbers
    }

    // MARK: - Compositing

    static func pixelCrop(of source: CGImage, viewRect: CGRect, imageRect: CGRect) -> CGImage? {
        let scale = CGFloat(source.width) / imageRect.width
        let pixelRect = CGRect(x: (viewRect.minX - imageRect.minX) * scale,
                               y: (imageRect.maxY - viewRect.maxY) * scale,
                               width: viewRect.width * scale,
                               height: viewRect.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !pixelRect.isEmpty else { return nil }
        return source.cropping(to: pixelRect)
    }

    /// Crop `source` to the selection and draw the annotations on top, at the
    /// source's full pixel resolution.
    private static func composite(source: CGImage, selection: CGRect,
                                  imageRect: CGRect, annotations: [Annotation]) -> CGImage? {
        guard let cropped = pixelCrop(of: source, viewRect: selection, imageRect: imageRect)
        else { return nil }
        let scale = CGFloat(source.width) / imageRect.width

        guard let ctx = CGContext(data: nil,
                                  width: cropped.width, height: cropped.height,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))

        if !annotations.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            // Draw in view coordinates: scale to pixels, shift to the selection.
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -selection.minX, y: -selection.minY)
            for annotation in annotations {
                AnnotationRenderer.draw(annotation, source: source, imageRect: imageRect)
            }
            ctx.restoreGState()
            NSGraphicsContext.restoreGraphicsState()
        }
        return ctx.makeImage()
    }
}
