import AppKit
import DownwriteCore

// MARK: - Card view

/// A display formula under its block (D6): the typeset formula, centred in the column, drawn natively (no web view) in the page's
/// text colour with no border or background. It never takes mouse events, so clicks and scrolling fall through to the text view.
/// VoiceOver reads it as an image labelled "Math" and the source (R22).
final class MathCardView: NSView {
    private(set) var source = ""
    private(set) var layout: MathLayout?
    /// At most 1: a formula wider than the column is scaled down to it (R16).
    private(set) var scale: CGFloat = 1
    private(set) var color: NSColor = .textColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityIdentifier("math-card")
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(source: String, layout: MathLayout, scale: CGFloat, color: NSColor) {
        let changed = source != self.source || layout !== self.layout || scale != self.scale || !color.isEqual(self.color)
        self.source = source
        self.layout = layout
        self.scale = scale
        self.color = color
        setAccessibilityLabel("Math " + source)
        if changed { needsDisplay = true }
    }

    /// Where the formula is drawn, in the card's own (flipped) coordinates: centred across the card, from its top.
    var formulaRect: NSRect {
        guard let layout else { return .zero }
        let w = layout.width * scale
        return NSRect(x: ((bounds.width - w) / 2).rounded(.down), y: 0, width: w, height: layout.height * scale)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let layout, layout.isTypeset, let context = NSGraphicsContext.current?.cgContext else { return }
        let r = formulaRect
        layout.draw(in: context, baseline: NSPoint(x: r.minX, y: r.minY + layout.ascent * scale), scale: scale, color: color)
    }
}

// MARK: - Overlay controller

/// Keeps one `MathCardView` per display block (a `PreviewBlock` of kind `.math`), keyed by the block's first line, places it under the
/// block's last line as `DiagramOverlay` places its cards, and tells the editor how much room to reserve there. Typesetting is
/// synchronous (no web view), through the overlay's own cache, so a block is typeset once per distinct source and size.
@MainActor
final class MathOverlay {
    private struct Entry {
        var source: String
        var view: MathCardView
        var reserved: CGFloat
    }

    /// The room under a card, as the other cards keep: 4 pt above it and 10 below.
    static let gap: CGFloat = 14

    private weak var textView: EditorTextView?
    private var entries: [Int: Entry] = [:]
    /// Typeset display formulas (display style, keyed by source and size).
    let cache = MathCache()
    var onReservedHeightsChanged: (() -> Void)?
    private(set) var palette: Palette
    /// The body text size the formulas are typeset at.
    private(set) var size: CGFloat = 17
    /// Source lines hidden by folds: a card in them is hidden and reserves no room, but is kept for when the fold opens.
    private(set) var hiddenLines = FoldedLines()

    init(textView: EditorTextView, palette: Palette) {
        self.textView = textView
        self.palette = palette
    }

    var reservedHeights: [Int: CGFloat] { entries.filter { !hiddenLines.contains($0.key) }.mapValues(\.reserved) }
    var cards: [MathCardView] { entries.keys.sorted().compactMap { entries[$0]?.view } }
    func card(forBlockAt firstLine: Int) -> MathCardView? { entries[firstLine]?.view }

    /// The typeset display formula of `source` at the current size (typeset now if it is new).
    func layout(for source: String) -> MathLayout { cache.layout(source, display: true, size: size) }

    /// Whether a block's source must stay open: its formula cannot be drawn.
    func staysOpen(_ source: String) -> Bool { !MarkdownStyler.isDrawable(layout(for: source)) }

    /// The width of the text column, where a card sits and what a formula is scaled to.
    private var column: (x: CGFloat, width: CGFloat) {
        guard let tv = textView else { return (0, 600) }
        let padding = tv.textContainer?.lineFragmentPadding ?? 0
        return (tv.textContainerOrigin.x + padding, max(1, tv.bounds.width - 2 * tv.textContainerInset.width - 2 * padding))
    }

    private func scale(_ layout: MathLayout, width: CGFloat) -> CGFloat {
        layout.width > width ? width / layout.width : 1
    }

    private func reserve(_ layout: MathLayout, scale: CGFloat) -> CGFloat {
        (layout.height * scale).rounded(.up) + Self.gap
    }

    func setHiddenLines(_ lines: FoldedLines) {
        hiddenLines = lines
        for (key, e) in entries where e.view.isHidden != lines.contains(key) { e.view.isHidden = lines.contains(key) }
    }

    func setPalette(_ p: Palette) {
        palette = p
        for e in entries.values { if let layout = e.view.layout { e.view.show(source: e.source, layout: layout, scale: e.view.scale, color: p.text.nsColor) } }
    }

    /// Shows a card for each display block that can be typeset and drops the others. `blocks` may hold any kind: only `.math` ones count.
    /// It does not call `onReservedHeightsChanged`: the caller (`reanalyze`) reads `reservedHeights` right after.
    func sync(blocks: [PreviewBlock], size: CGFloat) {
        guard let tv = textView else { return }
        self.size = size
        let math: [(line: Int, source: String)] = blocks.compactMap {
            if case .math(let source) = $0.kind { return ($0.firstLine, source) } else { return nil }
        }
        cache.beginPass()
        defer { cache.endPass(formulas: math.count) }
        var old = entries
        var next: [Int: Entry] = [:]
        let width = column.width
        for (line, source) in math {
            let layout = layout(for: source)
            guard MarkdownStyler.isDrawable(layout) else { continue }
            // The card already filed under this line, or else one showing the same source (lines were typed above it), or a new one.
            let view: MathCardView
            if let e = old.removeValue(forKey: line) {
                view = e.view
            } else if let key = old.first(where: { $0.value.source == source })?.key, let e = old.removeValue(forKey: key) {
                view = e.view
            } else {
                view = MathCardView(frame: NSRect(x: column.x, y: 0, width: width, height: 1))
                tv.addSubview(view)
            }
            let s = scale(layout, width: width)
            view.show(source: source, layout: layout, scale: s, color: palette.text.nsColor)
            view.isHidden = hiddenLines.contains(line)
            next[line] = Entry(source: source, view: view, reserved: reserve(layout, scale: s))
        }
        for e in old.values { e.view.removeFromSuperview() }
        entries = next
    }

    /// Places every card just under its block and scales it to the column; when the column's width changed a card's room, the editor is
    /// told (R16).
    func reposition(analysis: MarkdownAnalysis?) {
        guard let tv = textView, let lm = tv.layoutManager, let analysis, let storage = tv.textStorage,
              storage.length > 0, analysis.length == storage.length else { return }
        let col = column
        var changed = false
        for block in analysis.previewBlocks {
            guard case .math = block.kind, var e = entries[block.firstLine], let layout = e.view.layout,
                  block.lastLine < analysis.lines.count, !hiddenLines.contains(block.firstLine) else { continue }
            let s = scale(layout, width: col.width)
            if s != e.view.scale { e.view.show(source: e.source, layout: layout, scale: s, color: palette.text.nsColor) }
            let reserved = reserve(layout, scale: s)
            if reserved != e.reserved { e.reserved = reserved; entries[block.firstLine] = e; changed = true }
            let frame = NSRect(x: col.x, y: lastLineBottom(block, analysis: analysis, lm: lm, length: storage.length) + tv.textContainerOrigin.y + 4,
                               width: col.width, height: reserved - Self.gap)
            if e.view.frame != frame { e.view.frame = frame; e.view.needsDisplay = true }
        }
        if changed { onReservedHeightsChanged?() }
    }

    /// The bottom of the text on a block's last line (its used rect: the fragment also holds the room reserved for the card).
    private func lastLineBottom(_ block: PreviewBlock, analysis: MarkdownAnalysis, lm: NSLayoutManager, length: Int) -> CGFloat {
        let line = analysis.lines[block.lastLine]
        lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(length, NSMaxRange(line.range))))
        let glyph = lm.glyphIndexForCharacter(at: min(max(0, line.range.location), length - 1))
        return lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxY
    }

    /// Disagreements between the cards and the text: a card not directly under its block's last line, not as wide as the column, a
    /// formula drawn outside the column, cards that overlap. Empty when everything is in place.
    func layoutProblems(analysis: MarkdownAnalysis) -> [String] {
        guard let tv = textView, let lm = tv.layoutManager, let storage = tv.textStorage, storage.length > 0,
              analysis.length == storage.length else { return [] }
        let col = column
        var out: [String] = []
        var previousBottom = -CGFloat.infinity
        for block in analysis.previewBlocks {
            guard case .math = block.kind, let e = entries[block.firstLine], block.lastLine < analysis.lines.count,
                  !hiddenLines.contains(block.firstLine) else { continue }
            let expectedY = lastLineBottom(block, analysis: analysis, lm: lm, length: storage.length) + tv.textContainerOrigin.y + 4
            let frame = e.view.frame
            if abs(frame.minY - expectedY) > 1 { out.append("math card for line \(block.firstLine) is at y \(Int(frame.minY)), its text ends at \(Int(expectedY))") }
            if abs(frame.minX - col.x) > 1 || abs(frame.width - col.width) > 1 {
                out.append("math card for line \(block.firstLine) spans x \(Int(frame.minX))…\(Int(frame.maxX)), the column \(Int(col.x))…\(Int(col.x + col.width))")
            }
            let drawn = e.view.formulaRect.offsetBy(dx: frame.minX, dy: frame.minY)
            if drawn.minX < col.x - 0.5 || drawn.maxX > col.x + col.width + 0.5 { out.append("math card for line \(block.firstLine) draws outside the column") }
            if frame.minY < previousBottom - 0.5 { out.append("math card for line \(block.firstLine) overlaps the one above it") }
            previousBottom = frame.maxY
        }
        return out
    }
}
