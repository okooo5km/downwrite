import AppKit
import CoreText
import DownwriteCore
import SwiftMath

/// The one place that talks to the vendored SwiftMath (`Vendor/SwiftMath`, `PATCHES.md`): it typesets a LaTeX source into a
/// `MathLayout` that the editor, the display card and the export draw or outline. Nothing else in the app imports SwiftMath.
enum MathRenderer {
    /// The math font's file name in `Sources/Downwrite/Resources` (`.otf` plus its math-table `.plist`).
    static let fontName = "latinmodern-math"

    /// Points the vendored SwiftMath at Downwrite's resources (patch P1) and picks TeX's layout conventions (limits beside the
    /// operator and script-size fractions in text style), once. A Swift `static let` is initialised exactly once, thread-safely.
    static func configure() { _ = configured }

    /// How many threads the editor's cache may typeset on when a restyle meets many new formulas at once (D8). Tests set it to 1, so
    /// every formula is typeset on the calling thread and its cost shows in that thread's CPU time.
    static var parallelism = ProcessInfo.processInfo.activeProcessorCount

    private static let configured: Void = {
        MTFont.fontFile = { name, ext in AppResources.url(name, ext) }
        MTLayoutConventions.current = .tex
    }()

    /// Typesets `source` (the text between the delimiters, as typed) at `size` points: display style for a block or `$$…$$`,
    /// text style for `$…$`. Safe to call from any thread at once; never throws or traps on bad LaTeX, which comes back as a
    /// layout whose `failure` says why.
    static func typeset(_ source: String, display: Bool, size: CGFloat) -> MathLayout {
        configure()
        // D8: a source over the limits never reaches SwiftMath (deep nesting makes it slow without bound).
        switch MathLimits.check(source) {
        case .tooLong?: return MathLayout(failure: MathFailure(kind: .tooLong))
        case .tooDeep?: return MathLayout(failure: MathFailure(kind: .tooDeep))
        case nil: break
        }
        guard let font = MTFontManager.manager.latinModernFont(withSize: size) else {
            return MathLayout(failure: MathFailure(kind: .fontMissing))
        }
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: source, error: &error)
        if let error {
            return MathLayout(failure: MathFailure(code: error.code, message: error.localizedDescription))
        }
        guard let list,
              let display = MTTypesetter.createLineForMathList(list, font: font, style: display ? .display : .text, maxWidth: 0)
        else {
            return MathLayout(failure: MathFailure(kind: .internalError))
        }
        return MathLayout(display: display)
    }
}

/// Why a formula could not be typeset: the `MathError.Kind` (Core) and the pieces of source its sentence names, read from SwiftMath's
/// error code and its fixed message (pinned by the vendored copy, `Vendor/SwiftMath`). `note` is what the reader is shown (R17);
/// `message` is SwiftMath's own text, for logs and tests only.
struct MathFailure: Equatable, Sendable {
    let kind: MathError.Kind
    let message: String
    /// The offending piece of source (a command, a delimiter, an environment's name, what is missing), or empty.
    let detail: String
    /// A second piece some kinds name: the command a bad delimiter follows, the `\begin` an `\end` does not close.
    let context: String

    init(kind: MathError.Kind, message: String = "", detail: String = "", context: String = "") {
        self.kind = kind
        self.message = message
        self.detail = detail
        self.context = context
    }

    /// The one sentence shown for this failure.
    var note: String { MathError.note(kind: kind, detail: detail, context: context) }

    /// Reads SwiftMath's error `code` and `message` (every `setError` and `NSError` in `MTMathListBuilder` and `MTMathAtomFactory`).
    init(code: Int, message: String) {
        func after(_ prefix: String) -> String? {
            message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : nil
        }
        func command(_ name: String) -> String { name.hasPrefix("\\") ? name : "\\" + name }
        switch code {
        case 1:
            // "Missing closing brace"; "Mismatched braces." and "Mismatched braces: <source>" are a `}` with no `{`.
            self.init(kind: message.hasPrefix("Mismatched braces") ? .extraClosingBrace : .mismatchBraces, message: message)
        case 2:
            if let name = after("Invalid command ") {
                self.init(kind: .invalidCommand, message: message, detail: name)
            } else if message.hasPrefix("Missing operator name") {
                self.init(kind: .missingOperatorName, message: message)
            } else if let rest = after("Unsupported \\not"), rest.hasSuffix(" combination") {
                let negated = String(rest.dropLast(" combination".count))      // (`\not 3` reports a bare backslash)
                self.init(kind: .unsupportedNot, message: message, detail: negated == "\\" ? "" : negated)
            } else {
                self.init(kind: .invalidCommand, message: message)
            }
        case 3:
            let missing: String
            if let c = after("Expected character not found: ") { missing = c }
            else if message.hasPrefix("Missing alignment specifier") { missing = "l, c or r after [" }
            else if message.hasPrefix("Missing ] ") { missing = "]" }
            else if let c = after("Missing ") { missing = c }
            else { missing = "" }
            self.init(kind: .characterNotFound, message: message, detail: missing)
        case 4:
            self.init(kind: .missingDelimiter, message: message, detail: after("Missing delimiter for ").map(command) ?? "")
        case 5:
            // "Invalid delimiter for \Big: x", or "for left: x" from the boundary reader. A delimiter of more than one character was a
            // command: `\left\foo` reports `foo`.
            if let rest = after("Invalid delimiter for "), let colon = rest.range(of: ": ") {
                let delimiter = String(rest[colon.upperBound...])
                self.init(kind: .invalidDelimiter, message: message, detail: delimiter.count > 1 ? command(delimiter) : delimiter,
                          context: command(String(rest[..<colon.lowerBound])))
            } else {
                self.init(kind: .invalidDelimiter, message: message)
            }
        case 8:
            if let name = after("Unknown environment ") {
                self.init(kind: .invalidEnv, message: message, detail: name)
            } else if let rest = after("Begin environment name "), let split = rest.range(of: " does not match end name: ") {
                let begin = String(rest[..<split.lowerBound])
                let end = String(rest[split.upperBound...])
                if begin == "(none)" { self.init(kind: .missingBegin, message: message) }
                else { self.init(kind: .mismatchedEnd, message: message, detail: end, context: begin) }
            } else if let rest = after("Invalid alignment specifier: ") {
                self.init(kind: .invalidAlignment, message: message, detail: String(rest.prefix { $0 != "." }))
            } else {
                self.init(kind: .invalidEnv, message: message)
            }
        case 12:
            // "split environment can have at most 2 columns", "cases environment can have 1 or 2 columns", …
            let name = message.components(separatedBy: " environment").first ?? ""
            self.init(kind: .invalidNumColumns, message: message, detail: name.contains(" ") ? "" : name)
        case 14:
            self.init(kind: .invalidLimits, message: message, detail: message.hasPrefix("No limits") ? "\\nolimits" : "\\limits")
        default:
            self.init(kind: MathError.Kind(code: code), message: message)
        }
    }
}

/// A typeset formula, or the reason it is not one. Metrics are in points at the size it was typeset at, with the baseline at
/// y = 0: `ascent` above it, `descent` below it. Built once and then only read, except for the colour the display is drawn
/// in, which `draw` sets on the main thread.
final class MathLayout: @unchecked Sendable {
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let failure: MathFailure?
    private let display: MTMathListDisplay?

    init(display: MTMathListDisplay) {
        self.display = display
        width = display.width
        ascent = display.ascent
        descent = display.descent
        failure = nil
    }

    init(failure: MathFailure) {
        display = nil
        width = 0
        ascent = 0
        descent = 0
        self.failure = failure
    }

    var isTypeset: Bool { display != nil }
    /// How many times `draw` changed the colour the display is drawn in (tests: a layout is never flipped between two colours).
    private(set) var colourChanges = 0
    var height: CGFloat { ascent + descent }

    /// Draws the formula with its baseline's left end at `baseline`, in a **flipped** context (y grows downward, as in an
    /// `NSTextView`), scaled uniformly by `scale` around that point. Does nothing for a failure.
    func draw(in context: CGContext, baseline: CGPoint, scale: CGFloat = 1, color: NSColor) {
        guard let display else { return }
        // The CTLine display's setter rebuilds its line (and traps on nil), so set the colour only when it changes. The editor's cache
        // hands each colour a layout of its own (`MathCache.layout(_:display:size:drawnIn:)`), so this happens once per layout.
        if !(display.textColor?.isEqual(color) ?? false) {
            display.textColor = color
            colourChanges += 1
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: baseline.x, y: baseline.y)
        context.scaleBy(x: scale, y: -scale)
        context.textMatrix = .identity
        // Fraction bars and radicals stroke through NSBezierPath, which draws into the current NSGraphicsContext.
        let isCurrent = NSGraphicsContext.current?.cgContext === context
        if !isCurrent {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        }
        display.draw(context)
        if !isCurrent { NSGraphicsContext.restoreGraphicsState() }
    }
}

/// The editor's cache of typeset formulas, keyed by (source, style, size), so a formula is typeset once and reused while
/// typing elsewhere (R19), plus the two widths the kern of a hidden formula is made of (D4). It is bounded: a full restyle is a
/// pass (`beginPass`/`endPass`), and once the cache holds over 2 × the document's formulas + 512 entries the entries that pass did
/// not touch are dropped. It belongs to one `MarkdownStyler` and is used only where the styler is, on the main thread (it is not
/// `@MainActor` because the styler is not; `prewarm` is the one place that typesets on other threads, and it writes the results back
/// on the calling one).
final class MathCache {
    struct Key: Hashable {
        let source: String
        let display: Bool
        let size: CGFloat
    }

    /// The text of a hidden formula (delimiters included) and the font its first character keeps.
    struct WidthKey: Hashable {
        let text: String
        let fontName: String
        let fontSize: CGFloat
    }

    /// One formula drawn in one colour: the layouts for every colour but the first a key was drawn in (review A4).
    struct TintKey: Hashable {
        let key: Key
        let colour: NSColor
    }

    private var entries: [Key: MathLayout] = [:]
    /// The colour each entry's layout is drawn in, claimed by the first colour asked for since the palette last changed.
    private var colours: [Key: NSColor] = [:]
    private var tinted: [TintKey: MathLayout] = [:]
    private var touchedTints: Set<TintKey>?
    private var widths: [WidthKey: (first: CGFloat, rest: CGFloat)] = [:]
    private var touched: Set<Key>?
    private var touchedWidths: Set<WidthKey>?
    /// How many times this cache has called the typesetter (tests: typing outside a formula must not raise it).
    private(set) var typesetCount = 0
    /// Testing seam (mutation M6): when false every lookup typesets again.
    var isEnabled = true

    var count: Int { entries.count }

    /// Whether a full pass would drop entries now (`endPass`): a restyle that styles only some lines runs no pass, so it gives way to
    /// a full one when the cache has outgrown the document's formulas.
    func needsTrim(formulas: Int) -> Bool {
        let limit = 2 * formulas + Self.slack
        return entries.count > limit || tinted.count > limit || widths.count > limit
    }

    /// Spare room over the document's own formulas before a pass drops anything.
    static let slack = 512

    func layout(_ source: String, display: Bool, size: CGFloat) -> MathLayout {
        let key = Key(source: source, display: display, size: size)
        touched?.insert(key)
        if isEnabled, let hit = entries[key] { return hit }
        typesetCount += 1
        let layout = MathRenderer.typeset(source, display: display, size: size)
        entries[key] = layout
        return layout
    }

    /// The layout to draw `source` with in `colour`. A layout's colour is set on its display when it is drawn, which rebuilds the
    /// display's lines, so one layout shared by a formula drawn in two colours (in a link and outside one) would be flipped back and
    /// forth on every repaint (review A4). The first colour asked for takes the cached layout; any other colour gets one of its own,
    /// typeset once and reused. `forgetColours()` (a palette change) lets the next colour asked for take the cached layout again.
    func layout(_ source: String, display: Bool, size: CGFloat, drawnIn colour: NSColor) -> MathLayout {
        let base = layout(source, display: display, size: size)
        guard base.isTypeset else { return base }
        let key = Key(source: source, display: display, size: size)
        guard let owner = colours[key], !owner.isEqual(colour) else {
            colours[key] = colour
            return base
        }
        let tint = TintKey(key: key, colour: colour)
        touchedTints?.insert(tint)
        if isEnabled, let hit = tinted[tint] { return hit }
        typesetCount += 1
        let layout = MathRenderer.typeset(source, display: display, size: size)
        tinted[tint] = layout
        return layout
    }

    /// The palette changed: every formula is about to be drawn in new colours, which may take the cached layouts again (each is then
    /// recoloured once), instead of typesetting a layout per new colour.
    func forgetColours() { colours.removeAll() }

    /// Typesets the keys not in the cache yet on several threads at once, when there are enough of them to be worth it (opening a
    /// document with many formulas). With `MathRenderer.parallelism` 1 it does nothing, and `layout` typesets each on first use.
    func prewarm(_ keys: [Key]) {
        guard isEnabled, MathRenderer.parallelism > 1 else { return }
        var seen = Set<Key>()
        let misses = keys.filter { entries[$0] == nil && seen.insert($0).inserted }
        guard misses.count > 16 else { return }
        var results = [MathLayout?](repeating: nil, count: misses.count)
        results.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let buffer = out          // (each iteration writes its own slot)
            DispatchQueue.concurrentPerform(iterations: misses.count) { i in
                let k = misses[i]
                buffer[i] = MathRenderer.typeset(k.source, display: k.display, size: k.size)
            }
        }
        for (k, layout) in zip(misses, results) { if let layout { entries[k] = layout } }
        typesetCount += misses.count
    }

    /// The advance of `text`'s first character in `font` and of the rest in `hidden` (the 0.1 pt font hidden syntax is set in):
    /// the kern on the first character is the formula's width minus both, so the formula advances exactly its width.
    func hiddenWidths(of text: String, font: NSFont, hidden: NSFont) -> (first: CGFloat, rest: CGFloat) {
        let key = WidthKey(text: text, fontName: font.fontName, fontSize: font.pointSize)
        touchedWidths?.insert(key)
        if isEnabled, let hit = widths[key] { return hit }
        let ns = NSString(string: text)
        guard ns.length > 0 else { return (0, 0) }
        let firstLength = ns.rangeOfComposedCharacterSequence(at: 0).length
        let first = ns.substring(to: firstLength).size(withAttributes: [.font: font]).width
        let rest = ns.substring(from: firstLength).size(withAttributes: [.font: hidden]).width
        widths[key] = (first, rest)
        return (first, rest)
    }

    /// A full restyle starts: from now on, note which entries are used.
    func beginPass() {
        touched = []
        touchedWidths = []
        touchedTints = []
    }

    /// The full restyle is over: if the cache has grown past 2 × `formulas` + `slack`, drop what it did not use.
    func endPass(formulas: Int) {
        defer { touched = nil; touchedWidths = nil; touchedTints = nil }
        let limit = 2 * formulas + Self.slack
        if entries.count > limit, let touched {
            entries = entries.filter { touched.contains($0.key) }
            colours = colours.filter { entries[$0.key] != nil }
        }
        if tinted.count > limit, let touchedTints { tinted = tinted.filter { touchedTints.contains($0.key) } }
        if widths.count > limit, let touchedWidths { widths = widths.filter { touchedWidths.contains($0.key) } }
    }

    func removeAll() {
        entries.removeAll()
        colours.removeAll()
        tinted.removeAll()
        widths.removeAll()
    }
}

// MARK: - Export (plan D4, D8, D9)

extension MathRenderer {
    /// The most source units the export typesets in one document (D8). Counted in document order; every formula past the bound is
    /// shown as typed, so the output still depends on the text alone.
    static let exportBudget = 500_000

    /// Typesets every slot of an export (`DocumentHTML.Prepared.math`) into numbers for `DocumentHTML.assemble`. Bounded work, safe on
    /// any thread, and deterministic: the formulas are typeset on several threads at once, each on its own layout, and the results
    /// do not depend on the order.
    static func exportOutcomes(_ slots: [MathSlot]) -> [MathOutcome] {
        var spent = 0
        let within = slots.map { slot -> Bool in
            spent += slot.source.utf16.count
            return spent <= exportBudget
        }
        var results = [MathOutcome](repeating: .failed, count: slots.count)
        // `concurrentPerform` blocks the calling thread until every iteration is done. The caller is the detached task of
        // `DocumentOutputController`'s math stage, so what waits is one thread of Swift's cooperative pool, never the main actor, and
        // only for bounded work (`MathLimits` per formula, `exportBudget` per document). GCD runs the iterations on its worker threads
        // (512 KB stacks, which `MathLimits` is measured against) and spreads them over at most as many as there are cores (review A7).
        results.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let buffer = out          // (each iteration writes its own slot)
            DispatchQueue.concurrentPerform(iterations: slots.count) { i in
                guard within[i] else { return }
                let layout = typeset(slots[i].source, display: slots[i].display, size: CGFloat(MathDrawing.unitsPerEm))
                buffer[i] = layout.drawing().map { .typeset($0) } ?? .failed
            }
        }
        return results
    }
}

extension MathLayout {
    /// The colour the export draws "in the text colour" with: anything else a piece is drawn in is a `\color` of the source's own.
    private static let exportInk = NSColor(srgbRed: 0.0123, green: 0.0456, blue: 0.0789, alpha: 1)

    /// The formula as outlines and rules for the export (`DocumentHTML.assemble` writes the SVG), in this layout's points (the export
    /// typesets at `MathDrawing.unitsPerEm`), y up from the baseline. Glyphs are outlined through the vendored walker (patch P3), and
    /// a clipped piece (the parts of a stretched arrow) is cut to its clip with `CGPath.intersection`, so the page needs no clip path.
    /// Nil for a failure. Call it on the thread that owns the layout: it sets the display's colour.
    func drawing() -> MathDrawing? {
        guard let display else { return nil }
        if !(display.textColor?.isEqual(Self.exportInk) ?? false) { display.textColor = Self.exportInk }
        let sink = OutlineCollector(ink: Self.exportInk)
        display.outline(into: sink)
        return MathDrawing(width: Double(width), ascent: Double(ascent), descent: Double(descent), paths: sink.paths)
    }
}

/// Collects what the outline walker reports as `MathDrawing` paths: one per glyph, rule or frame.
private final class OutlineCollector: MTOutlineSink {
    private(set) var paths: [MathDrawing.Path] = []
    private var clips: [CGPath] = []
    private let ink: NSColor

    init(ink: NSColor) { self.ink = ink }

    func glyphs(_ glyphs: [CGGlyph], positions: [CGPoint], font: CTFont, transform: CGAffineTransform, color: MTColor?) {
        for (glyph, position) in zip(glyphs, positions) {
            guard let outline = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }      // (a space, a bitmap glyph)
            var t = CGAffineTransform(translationX: position.x, y: position.y).concatenating(transform)
            guard let placed = outline.copy(using: &t) else { continue }
            add(placed, color)
        }
    }

    func line(from a: CGPoint, to b: CGPoint, thickness: CGFloat, transform: CGAffineTransform, color: MTColor?) {
        let dx = b.x - a.x, dy = b.y - a.y, length = (dx * dx + dy * dy).squareRoot()
        guard length > 0, thickness > 0 else { return }
        // A butt-capped stroke is the rectangle around the segment.
        let nx = -dy / length * thickness / 2, ny = dx / length * thickness / 2
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: a.x + nx, y: a.y + ny), CGPoint(x: b.x + nx, y: b.y + ny),
                                CGPoint(x: b.x - nx, y: b.y - ny), CGPoint(x: a.x - nx, y: a.y - ny)], transform: transform)
        path.closeSubpath()
        add(path, color)
    }

    func frame(_ rect: CGRect, thickness: CGFloat, transform: CGAffineTransform, color: MTColor?) {
        guard thickness > 0 else { return }
        let outer = rect.insetBy(dx: -thickness / 2, dy: -thickness / 2), inner = rect.insetBy(dx: thickness / 2, dy: thickness / 2)
        let path = CGMutablePath()
        // The outer edge one way round and the inner the other, so the non-zero rule leaves the inside empty.
        path.addLines(between: [CGPoint(x: outer.minX, y: outer.minY), CGPoint(x: outer.maxX, y: outer.minY),
                                CGPoint(x: outer.maxX, y: outer.maxY), CGPoint(x: outer.minX, y: outer.maxY)], transform: transform)
        path.closeSubpath()
        if inner.width > 0, inner.height > 0 {
            path.addLines(between: [CGPoint(x: inner.minX, y: inner.minY), CGPoint(x: inner.minX, y: inner.maxY),
                                    CGPoint(x: inner.maxX, y: inner.maxY), CGPoint(x: inner.maxX, y: inner.minY)], transform: transform)
            path.closeSubpath()
        }
        add(path, color)
    }

    func pushClip(_ rect: CGRect, transform: CGAffineTransform) {
        var t = transform
        let clip = CGPath(rect: rect, transform: &t)
        clips.append(clips.last.map { $0.intersection(clip) } ?? clip)
    }

    func popClip() { _ = clips.popLast() }

    func unknown(_ name: String) {}

    private func add(_ path: CGPath, _ color: MTColor?) {
        let shape = clips.last.map { path.intersection($0) } ?? path
        var d = MathDrawing.PathBuilder()
        shape.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: d.move(Double(p[0].x), Double(p[0].y))
            case .addLineToPoint: d.line(Double(p[0].x), Double(p[0].y))
            case .addQuadCurveToPoint: d.quad(Double(p[0].x), Double(p[0].y), Double(p[1].x), Double(p[1].y))
            case .addCurveToPoint:
                d.curve(Double(p[0].x), Double(p[0].y), Double(p[1].x), Double(p[1].y), Double(p[2].x), Double(p[2].y))
            case .closeSubpath: d.close()
            @unknown default: break
            }
        }
        guard !d.isEmpty else { return }
        paths.append(MathDrawing.Path(d: d.d, fill: fill(color)))
    }

    /// Nil for the text colour (the page's `currentColor`), else the piece's own colour as `#rrggbb`.
    private func fill(_ color: MTColor?) -> String? {
        guard let c = color?.usingColorSpace(.sRGB) else { return nil }
        let i = ink.usingColorSpace(.sRGB)!
        if abs(c.redComponent - i.redComponent) < 0.002, abs(c.greenComponent - i.greenComponent) < 0.002,
           abs(c.blueComponent - i.blueComponent) < 0.002 { return nil }
        func hex(_ v: CGFloat) -> String {
            let n = Int((min(max(v, 0), 1) * 255).rounded())
            return (n < 16 ? "0" : "") + String(n, radix: 16)
        }
        return "#" + hex(c.redComponent) + hex(c.greenComponent) + hex(c.blueComponent)
    }
}
