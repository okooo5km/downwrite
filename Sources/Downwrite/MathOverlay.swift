import AppKit
import DownwriteCore

// MARK: - Card view

/// A display formula under its block (D6): the typeset formula, centred in the column, drawn natively (no web view) in the page's
/// text colour with no border or background. It never takes mouse events, so clicks and scrolling fall through to the text view.
/// VoiceOver reads it as an image labelled "Math" and the source (R22). A block that cannot be typeset shows its note instead, in the
/// secondary text colour, where the formula would be (R17).
final class MathCardView: NSView {
    private(set) var source = ""
    private(set) var layout: MathLayout?
    /// At most 1: a formula wider than the column is scaled down to it (R16).
    private(set) var scale: CGFloat = 1
    private(set) var color: NSColor = .textColor
    /// The sentence shown instead of a formula that cannot be typeset; nil while a formula is shown.
    private(set) var note: String?
    private(set) var noteFont: NSFont = .systemFont(ofSize: 13)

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
        let changed = source != self.source || layout !== self.layout || scale != self.scale || !color.isEqual(self.color) || note != nil
        self.source = source
        self.layout = layout
        self.scale = scale
        self.color = color
        note = nil
        setAccessibilityLabel("Math " + source)
        setAccessibilityValue(nil)
        if changed { needsDisplay = true }
    }

    func show(source: String, note: String, font: NSFont, color: NSColor) {
        let changed = source != self.source || note != self.note || font != noteFont || !color.isEqual(self.color) || layout != nil
        self.source = source
        self.note = note
        noteFont = font
        self.color = color
        layout = nil
        scale = 1
        setAccessibilityLabel("Math " + source)
        setAccessibilityValue(note)
        if changed { needsDisplay = true }
    }

    private static func noteAttributes(_ font: NSFont, _ color: NSColor) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        return [.font: font, .foregroundColor: color, .paragraphStyle: p]
    }

    /// How tall `note` is in `font` when it wraps at `width`.
    static func noteSize(_ note: String, font: NSFont, width: CGFloat) -> NSSize {
        let r = NSString(string: note).boundingRect(with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude),
                                                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                    attributes: noteAttributes(font, .textColor))
        return NSSize(width: min(width, r.width.rounded(.up)), height: r.height.rounded(.up))
    }

    /// Where the formula (or the note) is drawn, in the card's own (flipped) coordinates: centred across the card, from its top.
    var formulaRect: NSRect {
        let size: NSSize
        if let note { size = Self.noteSize(note, font: noteFont, width: bounds.width) }
        else if let layout { size = NSSize(width: layout.width * scale, height: layout.height * scale) }
        else { return .zero }
        return NSRect(x: ((bounds.width - size.width) / 2).rounded(.down), y: 0, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if let note {
            NSString(string: note).draw(with: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: Self.noteAttributes(noteFont, color))
            return
        }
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
        /// The note shown instead of the formula (R17), or nil.
        var note: String?
    }

    /// The room under a card, as the other cards keep: 4 pt above it and 10 below.
    static let gap: CGFloat = 14

    private weak var textView: EditorTextView?
    private var entries: [Int: Entry] = [:]
    /// Typeset display formulas (display style, keyed by source and size).
    let cache = MathCache()
    var onReservedHeightsChanged: (() -> Void)?
    private(set) var palette: Palette
    /// The body text size the formulas are typeset at, and the font a note is set in.
    private(set) var size: CGFloat = 17
    private(set) var noteFont: NSFont = .systemFont(ofSize: 17)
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
        for e in entries.values {
            if let note = e.note { e.view.show(source: e.source, note: note, font: noteFont, color: p.secondaryText.nsColor) }
            else if let layout = e.view.layout { e.view.show(source: e.source, layout: layout, scale: e.view.scale, color: p.text.nsColor) }
        }
    }

    private func noteReserve(_ note: String, width: CGFloat) -> CGFloat {
        MathCardView.noteSize(note, font: noteFont, width: width).height + Self.gap
    }

    /// Shows a card for each display block: its formula, or the note of one that cannot be typeset (R17; one that typesets to nothing
    /// gets no card). `blocks` may hold any kind: only `.math` ones count. It does not call `onReservedHeightsChanged`: the caller
    /// (`reanalyze`) reads `reservedHeights` right after.
    func sync(blocks: [PreviewBlock], size: CGFloat, noteFont: NSFont) {
        guard let tv = textView else { return }
        self.size = size
        self.noteFont = noteFont
        let math: [(line: Int, source: String)] = blocks.compactMap {
            if case .math(let source) = $0.kind { return ($0.firstLine, source) } else { return nil }
        }
        cache.beginPass()
        defer { cache.endPass(formulas: math.count) }
        var old = entries
        var next: [Int: Entry] = [:]
        let width = column.width
        // Which old card each block takes, decided for all blocks before any is taken: the card filed under the block's line if
        // it shows the same source; else the nearest one that does (lines were typed above it: it moves with its block instead of
        // standing in for another, as `DiagramOverlay.sync` matches); else the card left under its line (the block itself was
        // edited); else a new one.
        var taken: [Int: Int] = [:]                          // block's line → the old line of the card it takes
        var claimed = Set<Int>()
        for (line, source) in math where old[line]?.source == source { taken[line] = line; claimed.insert(line) }
        for (line, source) in math where taken[line] == nil {
            if let key = old.filter({ !claimed.contains($0.key) && $0.value.source == source })
                .min(by: { (abs($0.key - line), $0.key) < (abs($1.key - line), $1.key) })?.key {
                taken[line] = key; claimed.insert(key)
            }
        }
        for (line, _) in math where taken[line] == nil && old[line] != nil && !claimed.contains(line) { taken[line] = line; claimed.insert(line) }
        for (line, source) in math {
            let layout = layout(for: source)
            let note = layout.failure?.note
            guard MarkdownStyler.isDrawable(layout) || note != nil else { continue }
            let view: MathCardView
            if let key = taken[line], let e = old.removeValue(forKey: key) {
                view = e.view
            } else {
                view = MathCardView(frame: NSRect(x: column.x, y: 0, width: width, height: 1))
                view.isParked = true                   // (in the text view once placed near the screen: `updateCardAttachment`)
            }
            view.isHidden = hiddenLines.contains(line)
            if let note {
                view.show(source: source, note: note, font: noteFont, color: palette.secondaryText.nsColor)
                next[line] = Entry(source: source, view: view, reserved: noteReserve(note, width: width), note: note)
            } else {
                let s = scale(layout, width: width)
                view.show(source: source, layout: layout, scale: s, color: palette.text.nsColor)
                next[line] = Entry(source: source, view: view, reserved: reserve(layout, scale: s))
            }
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
        let reach = entries.isEmpty ? nil : tv.placementReach()      // (during a live resize, the cards past it wait for its end)
        var changed = false
        for block in analysis.previewBlocks {
            guard case .math = block.kind, var e = entries[block.firstLine],
                  block.lastLine < analysis.lines.count, !hiddenLines.contains(block.firstLine) else { continue }
            if let reach, analysis.lines[block.lastLine].range.location > reach { e.view.isParked = true; continue }
            e.view.isParked = false
            let reserved: CGFloat
            if let note = e.note {
                reserved = noteReserve(note, width: col.width)             // (a note wraps at the column)
            } else if let layout = e.view.layout {
                let s = scale(layout, width: col.width)
                if s != e.view.scale { e.view.show(source: e.source, layout: layout, scale: s, color: palette.text.nsColor) }
                reserved = reserve(layout, scale: s)
            } else { continue }
            if reserved != e.reserved { e.reserved = reserved; entries[block.firstLine] = e; changed = true }
            let frame = NSRect(x: col.x, y: lastLineBottom(block, analysis: analysis, lm: lm, length: storage.length) + tv.textContainerOrigin.y + 4,
                               width: col.width, height: reserved - Self.gap)
            if e.view.frame != frame { e.view.frame = frame; e.view.needsDisplay = true }
        }
        tv.coordinator?.updateCardAttachment()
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
    /// `lines`: only the blocks whose last line is in it (what is in view; nil checks every block).
    func layoutProblems(analysis: MarkdownAnalysis, lines: ClosedRange<Int>? = nil) -> [String] {
        guard let tv = textView, let lm = tv.layoutManager, let storage = tv.textStorage, storage.length > 0,
              analysis.length == storage.length else { return [] }
        let col = column
        var out: [String] = []
        var previousBottom = -CGFloat.infinity
        for block in analysis.previewBlocks {
            guard case .math = block.kind, let e = entries[block.firstLine], block.lastLine < analysis.lines.count,
                  !hiddenLines.contains(block.firstLine) else { continue }
            if let lines, !lines.contains(block.lastLine) { continue }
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
