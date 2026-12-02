import AppKit
import CoreImage

/// The tools available on the annotation toolbar. Raw values are persisted
/// (last-used tool) — don't rename without a migration.
enum AnnotationTool: String, CaseIterable {
    case select, arrow, line, rect, ellipse, text, step, blur, pixelate

    var symbolName: String {
        switch self {
        case .select:   return "cursorarrow"
        case .arrow:    return "arrow.up.right"
        case .line:     return "line.diagonal"
        case .rect:     return "rectangle"
        case .ellipse:  return "circle"
        case .text:     return "textformat"
        case .step:     return "1.circle"
        case .blur:     return "drop.fill"
        case .pixelate: return "square.grid.3x3.fill"
        }
    }

    var tooltip: String {
        switch self {
        case .select:
            return "Select — click an annotation to move it, drag its handles to reshape, "
                 + "double-click text to edit, Delete to remove"
        case .arrow:    return "Arrow — drag from tail to tip"
        case .line:     return "Line — drag between two points"
        case .rect:     return "Rectangle — drag to outline an area"
        case .ellipse:  return "Ellipse — drag to circle an area"
        case .text:     return "Text — click, type a label, press Return"
        case .step:     return "Step number — click to stamp ① ② ③ in order"
        case .blur:     return "Blur — drag over something to soften it"
        case .pixelate: return "Pixelate — drag over something to censor it"
        }
    }
}

/// Stroke/text size options offered on the toolbar.
enum StrokeSize: Int, CaseIterable {
    case small = 0, medium, large

    var lineWidth: CGFloat { [2, 3, 5][rawValue] }
    var fontSize: CGFloat { [13, 18, 26][rawValue] }
    var label: String { ["Small", "Medium", "Large"][rawValue] }
}

/// Shared color swatches for the toolbar; the selected index is persisted.
enum ToolbarPalette {
    static let colors: [(name: String, color: NSColor)] = [
        ("Red", .systemRed), ("Orange", .systemOrange), ("Yellow", .systemYellow),
        ("Green", .systemGreen), ("Blue", .systemBlue), ("Purple", .systemPurple),
        ("White", .white), ("Black", .black),
    ]
}

/// Fill opacity options for rectangles and ellipses. Solid is for covering
/// things up; translucent is a highlighter-style tint.
enum FillOpacity: Int, CaseIterable {
    case solid = 0, half, light

    var alpha: CGFloat { [1.0, 0.5, 0.25][rawValue] }
    var label: String { ["Solid", "50% Opacity", "25% Opacity"][rawValue] }
}

/// One annotation placed on the capture. Coordinates live in the overlay
/// view's space (bottom-left origin, points), so the same values drive both
/// the on-screen preview and the final composited image.
struct Annotation {
    var tool: AnnotationTool
    var start: CGPoint
    var end: CGPoint
    var color: NSColor
    /// Interior color for rect/ellipse (already includes its opacity); nil = outline only.
    var fillColor: NSColor?
    var lineWidth: CGFloat = StrokeSize.medium.lineWidth
    var fontSize: CGFloat = StrokeSize.medium.fontSize
    var text: String = ""

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    /// Whether the annotation is big enough to keep after a drag ends.
    var isMeaningful: Bool {
        switch tool {
        case .select:       return false
        case .arrow, .line: return hypot(end.x - start.x, end.y - start.y) >= 5
        case .text:         return !text.isEmpty
        case .step:         return true
        default:            return rect.width >= 4 && rect.height >= 4
        }
    }

    // MARK: - Editing geometry

    var stepDiameter: CGFloat { fontSize * 1.8 }

    private var stepBounds: CGRect {
        CGRect(x: start.x - stepDiameter / 2, y: start.y - stepDiameter / 2,
               width: stepDiameter, height: stepDiameter)
    }

    private var textBounds: CGRect {
        let size = AnnotationRenderer.attributedString(for: self).size()
        return CGRect(origin: start, size: size)
    }

    /// The area to outline when this annotation is selected with the
    /// select/move tool.
    var selectionBounds: CGRect {
        switch tool {
        case .line, .arrow:
            return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
                .insetBy(dx: -6, dy: -6)
        case .text: return textBounds.insetBy(dx: -4, dy: -4)
        case .step: return stepBounds.insetBy(dx: -3, dy: -3)
        default:    return rect.insetBy(dx: -4, dy: -4)
        }
    }

    /// Whether a click at `point` should pick this annotation up.
    func hitTest(_ point: CGPoint) -> Bool {
        let pad: CGFloat = 7
        switch tool {
        case .select:
            return false
        case .line, .arrow:
            return Self.distance(from: point, toSegment: start, end) <= max(lineWidth, 4) + pad
        case .text:
            return textBounds.insetBy(dx: -pad, dy: -pad).contains(point)
        case .step:
            return stepBounds.insetBy(dx: -pad, dy: -pad).contains(point)
        case .blur, .pixelate:
            // Filled areas: anywhere inside grabs them.
            return rect.insetBy(dx: -pad, dy: -pad).contains(point)
        case .rect, .ellipse:
            // Filled shapes: anywhere inside grabs them.
            if fillColor != nil { return rect.insetBy(dx: -pad, dy: -pad).contains(point) }
            // Outlines: near the border only, so clicks inside a big frame
            // can still target whatever is drawn within it.
            let outer = rect.insetBy(dx: -pad, dy: -pad)
            let inner = rect.insetBy(dx: pad + lineWidth, dy: pad + lineWidth)
            guard outer.contains(point) else { return false }
            return inner.isEmpty || !inner.contains(point)
        }
    }

    mutating func move(by delta: CGPoint) {
        start.x += delta.x; start.y += delta.y
        end.x += delta.x; end.y += delta.y
    }

    /// Draggable edit handles for the selected annotation: endpoints for
    /// lines/arrows, corners for boxy shapes, none for text/steps (move only).
    var editHandles: [CGPoint] {
        switch tool {
        case .line, .arrow:
            return [start, end]
        case .rect, .ellipse, .blur, .pixelate:
            let r = rect
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        default:
            return []
        }
    }

    mutating func moveHandle(_ index: Int, to point: CGPoint) {
        switch tool {
        case .line, .arrow:
            if index == 0 { start = point } else { end = point }
        case .rect, .ellipse, .blur, .pixelate:
            let handles = editHandles
            guard handles.indices.contains(index) else { return }
            start = handles[(index + 2) % 4] // opposite corner stays put
            end = point
        default:
            break
        }
    }

    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let lengthSq = ab.x * ab.x + ab.y * ab.y
        guard lengthSq > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / lengthSq))
        let proj = CGPoint(x: a.x + t * ab.x, y: a.y + t * ab.y)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}

/// Draws annotations into the current NSGraphicsContext. Used by the overlay
/// view (preview) and by the session's compositor (final image) so both
/// render identically.
enum AnnotationRenderer {

    private static let ciContext = CIContext()
    /// Cache of filtered blur/pixelate patches so we don't run Core Image on
    /// every draw pass. Keyed by tool + rect + source identity.
    private static var patchCache: [String: (image: CGImage, viewRect: CGRect)] = [:]

    static func clearCache() { patchCache.removeAll() }

    /// `source` is the screen image blur/pixelate sample from; `imageRect` is
    /// the view-space rectangle that `source` covers (the full view bounds
    /// during capture; the centered canvas in edit mode).
    static func draw(_ a: Annotation, source: CGImage?, imageRect: CGRect) {
        guard let cg = NSGraphicsContext.current?.cgContext else { return }
        switch a.tool {
        case .select:           break
        case .arrow:            drawArrow(a, in: cg)
        case .line:             drawLine(a, in: cg)
        case .rect:             drawShape(NSBezierPath(rect: a.rect), for: a, in: cg)
        case .ellipse:          drawShape(NSBezierPath(ovalIn: a.rect), for: a, in: cg)
        case .text:             drawText(a)
        case .step:             drawStep(a, in: cg)
        case .blur, .pixelate:  drawCensor(a, source: source, imageRect: imageRect, in: cg)
        }
    }

    static func attributedString(for a: Annotation) -> NSAttributedString {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        return NSAttributedString(string: a.text, attributes: [
            .font: NSFont.systemFont(ofSize: a.fontSize, weight: .semibold),
            .foregroundColor: a.color,
            .shadow: shadow,
        ])
    }

    // MARK: - Shapes

    private static func withShadow(_ cg: CGContext, _ body: () -> Void) {
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -1), blur: 3,
                     color: NSColor.black.withAlphaComponent(0.45).cgColor)
        body()
        cg.restoreGState()
    }

    private static func drawShape(_ path: NSBezierPath, for a: Annotation, in cg: CGContext) {
        if let fill = a.fillColor, a.tool == .rect || a.tool == .ellipse {
            withShadow(cg) {
                fill.setFill()
                path.fill()
            }
        }
        withShadow(cg) {
            path.lineWidth = a.lineWidth
            path.lineJoinStyle = .round
            a.color.setStroke()
            path.stroke()
        }
    }

    private static func drawLine(_ a: Annotation, in cg: CGContext) {
        let path = NSBezierPath()
        path.move(to: a.start)
        path.line(to: a.end)
        path.lineCapStyle = .round
        drawShape(path, for: a, in: cg)
    }

    private static func drawArrow(_ a: Annotation, in cg: CGContext) {
        let dx = a.end.x - a.start.x, dy = a.end.y - a.start.y
        let length = hypot(dx, dy)
        guard length > 1 else { return }
        let angle = atan2(dy, dx)
        let head = min(max(a.lineWidth * 4.5, 12), length)

        withShadow(cg) {
            // Shaft stops inside the head so the round cap doesn't poke out.
            let shaftEnd = CGPoint(x: a.end.x - cos(angle) * head * 0.7,
                                   y: a.end.y - sin(angle) * head * 0.7)
            let shaft = NSBezierPath()
            shaft.move(to: a.start)
            shaft.line(to: shaftEnd)
            shaft.lineWidth = a.lineWidth
            shaft.lineCapStyle = .round
            a.color.setStroke()
            shaft.stroke()

            let base = CGPoint(x: a.end.x - cos(angle) * head,
                               y: a.end.y - sin(angle) * head)
            let half = head * 0.42
            let tri = NSBezierPath()
            tri.move(to: a.end)
            tri.line(to: CGPoint(x: base.x - sin(angle) * half, y: base.y + cos(angle) * half))
            tri.line(to: CGPoint(x: base.x + sin(angle) * half, y: base.y - cos(angle) * half))
            tri.close()
            a.color.setFill()
            tri.fill()
        }
    }

    private static func drawText(_ a: Annotation) {
        guard !a.text.isEmpty else { return }
        attributedString(for: a).draw(at: a.start)
    }

    private static func drawStep(_ a: Annotation, in cg: CGContext) {
        let d = a.stepDiameter
        let circle = CGRect(x: a.start.x - d / 2, y: a.start.y - d / 2, width: d, height: d)
        withShadow(cg) {
            a.color.setFill()
            NSBezierPath(ovalIn: circle).fill()
        }
        let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
        ring.lineWidth = 1.5
        NSColor.white.withAlphaComponent(0.9).setStroke()
        ring.stroke()

        let number = a.text as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: a.fontSize * 0.95, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let size = number.size(withAttributes: attributes)
        number.draw(at: CGPoint(x: circle.midX - size.width / 2,
                                y: circle.midY - size.height / 2),
                    withAttributes: attributes)
    }

    // MARK: - Blur / pixelate

    private static func drawCensor(_ a: Annotation, source: CGImage?, imageRect: CGRect, in cg: CGContext) {
        guard let source else {
            // Live-mode grab hasn't arrived yet: placeholder wash.
            NSColor.black.withAlphaComponent(0.4).setFill()
            a.rect.fill()
            return
        }
        let key = "\(a.tool)-\(a.rect)-\(imageRect)-\(ObjectIdentifier(source).hashValue)"
        if patchCache[key] == nil {
            if patchCache.count > 400 { patchCache.removeAll() }
            guard let patch = filteredPatch(a, source: source, imageRect: imageRect) else { return }
            patchCache[key] = patch
        }
        if let patch = patchCache[key] {
            cg.draw(patch.image, in: patch.viewRect)
        }
    }

    private static func filteredPatch(_ a: Annotation, source: CGImage,
                                      imageRect: CGRect) -> (image: CGImage, viewRect: CGRect)? {
        let scale = CGFloat(source.width) / imageRect.width
        // CGImage cropping uses top-left-origin pixel coordinates.
        let pixelRect = CGRect(x: (a.rect.minX - imageRect.minX) * scale,
                               y: (imageRect.maxY - a.rect.maxY) * scale,
                               width: a.rect.width * scale,
                               height: a.rect.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !pixelRect.isEmpty, let cropped = source.cropping(to: pixelRect) else { return nil }

        let input = CIImage(cgImage: cropped)
        let output: CIImage
        switch a.tool {
        case .blur:
            let radius = min(30, max(8, min(pixelRect.width, pixelRect.height) / 8))
            guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
            filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
            filter.setValue(radius, forKey: kCIInputRadiusKey)
            guard let result = filter.outputImage?.cropped(to: input.extent) else { return nil }
            output = result
        default: // .pixelate
            let block = min(40, max(8, min(pixelRect.width, pixelRect.height) / 10))
            guard let filter = CIFilter(name: "CIPixellate") else { return nil }
            filter.setValue(input, forKey: kCIInputImageKey)
            filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
            filter.setValue(block, forKey: kCIInputScaleKey)
            guard let result = filter.outputImage?.cropped(to: input.extent) else { return nil }
            output = result
        }
        guard let cgOut = ciContext.createCGImage(output, from: output.extent) else { return nil }

        // The rect may have been clipped to the image bounds; map the clipped
        // pixel rect back to view coordinates so the patch lands exactly.
        let viewRect = CGRect(x: imageRect.minX + pixelRect.minX / scale,
                              y: imageRect.maxY - pixelRect.maxY / scale,
                              width: pixelRect.width / scale,
                              height: pixelRect.height / scale)
        return (cgOut, viewRect)
    }
}
