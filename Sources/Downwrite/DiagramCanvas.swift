import AppKit
import CoreText
import DownwriteDiagrams

/// Draws a diagram's draw operations (plan D5) with CoreGraphics and CoreText: vector at any backing scale, fitted into
/// the bounds (aspect kept, centred, never larger than the picture's own size). It takes no mouse events.
final class DiagramCanvas: NSView {
    var drawing: DiagramDrawing? {
        didSet { if drawing != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Diagram")
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// The picture is fitted to the bounds, so a new size is a new picture: without a redraw the layer would stretch the
    /// old bitmap to the new shape (the column narrowing squashed diagrams). A new backing scale needs one too.
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    /// "Diagram: flowchart", with the source's title when it has one (spec R19).
    func setDescription(kind: String, title: String?) {
        var label = "Diagram: \(kind)"
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { label += ", \(title)" }
        setAccessibilityLabel(label)
    }

    /// How many times the view drew, and at what size the last time (tests).
    private(set) var drawCount = 0
    private(set) var lastDrawnSize: CGSize?

    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        lastDrawnSize = bounds.size
        guard let drawing, let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.draw(drawing, in: ctx, fitting: bounds)
    }

    /// Where the picture lands in `rect`: the scale and the top-left corner.
    static func placement(of size: DiagramSize, in rect: CGRect) -> (scale: CGFloat, origin: CGPoint) {
        guard size.width > 0, size.height > 0 else { return (1, rect.origin) }
        let scale = min(1, rect.width / CGFloat(size.width), rect.height / CGFloat(size.height))
        let w = CGFloat(size.width) * scale, h = CGFloat(size.height) * scale
        return (scale, CGPoint(x: rect.minX + (rect.width - w) / 2, y: rect.minY + (rect.height - h) / 2))
    }

    /// Replays `drawing` into `ctx`, whose user space runs top to bottom (a flipped view, or a bitmap context flipped by
    /// the caller), fitted into `rect`.
    static func draw(_ drawing: DiagramDrawing, in ctx: CGContext, fitting rect: CGRect) {
        let (scale, origin) = placement(of: drawing.size, in: rect)
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setMiterLimit(4)        // (SVG's default; CoreGraphics' is 10)
        ctx.setShouldSmoothFonts(false)     // (as a layer draws text, and as WebKit does: no stem darkening)
        for op in drawing.ops {
            switch op {
            case .shape(let shape): draw(shape, in: ctx)
            case .text(let text): draw(text, in: ctx)
            }
        }
        ctx.restoreGState()
    }

    // MARK: Shapes

    static func cgColor(_ c: DiagramColor) -> CGColor {
        CGColor(srgbRed: CGFloat(c.red) / 255, green: CGFloat(c.green) / 255, blue: CGFloat(c.blue) / 255, alpha: CGFloat(c.alpha))
    }

    static func affine(_ t: DiagramTransform) -> CGAffineTransform {
        CGAffineTransform(a: t.a, b: t.b, c: t.c, d: t.d, tx: t.tx, ty: t.ty)
    }

    /// The shape's outline in its own coordinates; `nil` for a shape SVG does not draw (a zero-sized rectangle or circle).
    static func path(_ geometry: DiagramGeometry) -> (path: CGPath, closed: Bool)? {
        switch geometry {
        case let .rect(x, y, w, h, rx, ry):
            guard w > 0, h > 0 else { return nil }
            let r = CGRect(x: x, y: y, width: w, height: h)
            if rx > 0, ry > 0 { return (CGPath(roundedRect: r, cornerWidth: rx, cornerHeight: ry, transform: nil), true) }
            return (CGPath(rect: r, transform: nil), true)
        case let .circle(cx, cy, r):
            guard r > 0 else { return nil }
            return (CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r), transform: nil), true)
        case let .ellipse(cx, cy, rx, ry):
            guard rx > 0, ry > 0 else { return nil }
            return (CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: 2 * rx, height: 2 * ry), transform: nil), true)
        case let .line(a, b):
            let p = CGMutablePath()
            p.move(to: CGPoint(x: a.x, y: a.y))
            p.addLine(to: CGPoint(x: b.x, y: b.y))
            return (p, false)
        case .polyline(let pts), .polygon(let pts):
            guard let first = pts.first else { return nil }
            let p = CGMutablePath()
            p.move(to: CGPoint(x: first.x, y: first.y))
            for q in pts.dropFirst() { p.addLine(to: CGPoint(x: q.x, y: q.y)) }
            if case .polygon = geometry { p.closeSubpath() }
            return (p, true)
        case .path(let commands):
            let p = CGMutablePath()
            for c in commands {
                switch c {
                case .move(let q): p.move(to: CGPoint(x: q.x, y: q.y))
                case .line(let q): p.addLine(to: CGPoint(x: q.x, y: q.y))
                case let .quad(c1, q): p.addQuadCurve(to: CGPoint(x: q.x, y: q.y), control: CGPoint(x: c1.x, y: c1.y))
                case let .cubic(c1, c2, q):
                    p.addCurve(to: CGPoint(x: q.x, y: q.y), control1: CGPoint(x: c1.x, y: c1.y), control2: CGPoint(x: c2.x, y: c2.y))
                case .close: p.closeSubpath()
                }
            }
            return (p, true)
        }
    }

    static func draw(_ shape: DiagramShape, in ctx: CGContext) {
        let paint = shape.paint
        let stroked = paint.stroke != nil && paint.strokeWidth > 0
        guard paint.fill != nil || stroked, paint.opacity > 0, let (outline, fillable) = path(shape.geometry) else { return }
        ctx.saveGState()
        if let clip = shape.clip {
            var t = affine(clip.transform)
            ctx.addPath(CGPath(rect: CGRect(x: clip.x, y: clip.y, width: clip.width, height: clip.height), transform: &t))
            ctx.clip()
        }
        ctx.concatenate(affine(shape.transform))
        // Fill and stroke fade together, as one element (SVG's opacity), when both are drawn.
        let layered = paint.opacity < 1 && paint.fill != nil && stroked && fillable
        if layered {
            ctx.setAlpha(paint.opacity)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setAlpha(1)
        } else {
            ctx.setAlpha(paint.opacity)
        }
        if fillable, let fill = paint.fill {
            ctx.addPath(outline)
            ctx.setFillColor(cgColor(fill))
            ctx.fillPath()
        }
        if stroked, let stroke = paint.stroke {
            ctx.addPath(outline)
            ctx.setStrokeColor(cgColor(stroke))
            ctx.setLineWidth(paint.strokeWidth)
            switch paint.lineJoin {
            case .miter: ctx.setLineJoin(.miter)
            case .round: ctx.setLineJoin(.round)
            case .bevel: ctx.setLineJoin(.bevel)
            }
            switch paint.lineCap {
            case .butt: ctx.setLineCap(.butt)
            case .round: ctx.setLineCap(.round)
            case .square: ctx.setLineCap(.square)
            }
            if !paint.dash.isEmpty { ctx.setLineDash(phase: 0, lengths: paint.dash.map { CGFloat($0) }) }
            ctx.strokePath()
        }
        if layered { ctx.endTransparencyLayer() }
        ctx.restoreGState()
    }

    // MARK: Text

    /// The oblique angle WebKit gives a face that has no italic (Inter is bundled upright only).
    static let syntheticObliqueSkew = tan(14 * CGFloat.pi / 180)

    /// The font a run is drawn with: the bundled Inter for the sans stack, the system's monospaced font for the mono
    /// stack (what `ui-monospace` is), at the run's size and weight. (Italic is slanted by the text matrix in `draw`, as
    /// a browser slants a face without one: a font matrix is not applied by `CTLineDraw`.)
    static func font(for span: DiagramTextSpan) -> CTFont {
        let size = CGFloat(span.fontSize)
        let base: NSFont
        switch span.family {
        case .sans: base = DiagramFonts.font(size: size, weight: span.fontWeight)
        case .mono:
            let weight: NSFont.Weight
            switch span.fontWeight {
            case ..<450: weight = .regular
            case ..<550: weight = .medium
            case ..<650: weight = .semibold
            default: weight = .bold
            }
            base = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
        return base as CTFont
    }

    static func line(_ span: DiagramTextSpan, font: CTFont) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        attributes[NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)] = true
        return CTLineCreateWithAttributedString(NSAttributedString(string: span.text, attributes: attributes))
    }

    /// Each run's line and advance, and where the chunk starts once its anchor is applied.
    static func layout(_ text: DiagramText) -> (runs: [(span: DiagramTextSpan, font: CTFont, line: CTLine, width: CGFloat)], start: CGFloat) {
        let runs = text.spans.map { span -> (DiagramTextSpan, CTFont, CTLine, CGFloat) in
            let font = font(for: span)
            let line = line(span, font: font)
            return (span, font, line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        let total = runs.reduce(0) { $0 + $1.3 }
        let start: CGFloat
        switch text.anchor {
        case .start: start = CGFloat(text.x)
        case .middle: start = CGFloat(text.x) - total / 2
        case .end: start = CGFloat(text.x) - total
        }
        return (runs.map { (span: $0.0, font: $0.1, line: $0.2, width: $0.3) }, start)
    }

    static func draw(_ text: DiagramText, in ctx: CGContext) {
        guard text.opacity > 0 else { return }
        let (runs, start) = layout(text)
        ctx.saveGState()
        ctx.concatenate(affine(text.transform))
        ctx.setAlpha(text.opacity)
        var x = start
        for run in runs {
            defer { x += run.width }
            guard let fill = run.span.fill else { continue }
            let color = cgColor(fill)
            ctx.setFillColor(color)
            // User space runs down the page; CoreText draws up it. An italic run leans its tops to the right.
            ctx.textMatrix = CGAffineTransform(a: 1, b: 0, c: run.span.italic ? syntheticObliqueSkew : 0, d: -1, tx: 0, ty: 0)
            let baseline = CGFloat(run.span.y)
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(run.line, ctx)
            switch run.span.decoration {
            case .none: break
            case .underline:
                let thickness = max(CTFontGetUnderlineThickness(run.font), 0.5)
                let y = baseline - CTFontGetUnderlinePosition(run.font)
                ctx.fill(CGRect(x: x, y: y - thickness / 2, width: run.width, height: thickness))
            case .lineThrough:
                let thickness = max(CTFontGetUnderlineThickness(run.font), 0.5)
                let y = baseline - CTFontGetXHeight(run.font) / 2
                ctx.fill(CGRect(x: x, y: y - thickness / 2, width: run.width, height: thickness))
            }
        }
        ctx.restoreGState()
    }
}
