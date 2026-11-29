import AppKit
import DownwriteCore

// A `[TOC]` line, drawn as a live list of the document's headings (R13–R20). Created by okooo5km(十里).

/// One heading row of a card, as an accessibility element: a button labelled with the heading's title.
final class TOCRowElement: NSAccessibilityElement {
    var onPress: (() -> Void)?
    override func accessibilityPerformPress() -> Bool { onPress?(); return onPress != nil }
}

/// The card: a plain view that draws its rows itself (one line each, indented by depth, truncated with an ellipsis). It takes the
/// clicks, shows a pointing hand over a row and exposes every row to VoiceOver.
final class TOCCardView: NSView {
    static let cornerRadius: CGFloat = 12
    static let verticalPadding: CGFloat = 10
    static let horizontalPadding: CGFloat = 16
    static let indent: CGFloat = 16
    /// Space the text keeps below the card's line on top of the card: 4 pt above it, 10 pt below (as for the preview cards).
    static let spacingAround: CGFloat = 14

    private(set) var rows: [TOCRow] = []
    private(set) var palette: Palette
    private(set) var font: NSFont
    /// Source line of the `[TOC]` placeholder this card stands for (follows edits above it).
    var line = 0
    /// Row click: the heading's index (`TOCRow.id`).
    var onSelect: ((Int) -> Void)?
    /// A click on the card outside any row.
    var onCardClick: (() -> Void)?
    private var elements: [TOCRowElement] = []

    init(palette: Palette, font: NSFont) {
        self.palette = palette
        self.font = font
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Table of contents")
        setAccessibilityIdentifier("toc-card")
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }

    // MARK: Metrics

    var rowHeight: CGFloat { ceil(font.pointSize * 1.6) }
    /// Lines the card shows: one per heading, or the single "No headings" line.
    var lineCount: Int { max(1, rows.count) }
    var cardHeight: CGFloat { Self.verticalPadding * 2 + CGFloat(lineCount) * rowHeight }
    /// What the text reserves under the placeholder's line.
    var reservedHeight: CGFloat { cardHeight + Self.spacingAround }

    func rowRect(_ index: Int) -> NSRect {
        NSRect(x: 0, y: Self.verticalPadding + CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight)
    }

    private func row(at point: NSPoint) -> Int? {
        guard !rows.isEmpty else { return nil }
        let k = Int(floor((point.y - Self.verticalPadding) / rowHeight))
        return rows.indices.contains(k) && point.y >= Self.verticalPadding ? k : nil
    }

    // MARK: Content

    /// Takes new content; redraws only when something changed (typing outside the headings must not touch the card).
    func apply(rows newRows: [TOCRow], palette newPalette: Palette, font newFont: NSFont) {
        var changed = false
        if rows != newRows { rows = newRows; rebuildElements(); titleSizes = []; changed = true }
        if palette != newPalette { palette = newPalette; changed = true }
        if !font.isEqual(newFont) {
            font = newFont
            titleSizes = []
            fontLineHeight = NSLayoutManager().defaultLineHeight(for: newFont)
            changed = true
        }
        if changed {
            hostNeedsDisplay()
            window?.invalidateCursorRects(for: self)
        }
    }

    private func rebuildElements() {
        elements = rows.map { row in
            let e = TOCRowElement()
            e.setAccessibilityRole(.button)
            e.setAccessibilityLabel(row.title.isEmpty ? "Untitled" : row.title)
            e.setAccessibilityParent(self)
            e.onPress = { [weak self] in self?.onSelect?(row.id) }
            return e
        }
    }

    // MARK: Drawn by the text view

    // The card has no `draw(_:)` of its own: the text view it is in draws it, inside its own drawing (`EditorTextView.draw`,
    // `drawCard`). A view that draws is given a backing store of its own the size of its visible part, in the window's pixel
    // format: 12.9 MB for this card on `bench.md` (729×573 pt at 2x, 8 bytes a pixel), which the text view's store already covers
    // (2026-11-28-everyday-ops, E4b). The view stays for what a view is for: clicks, cursor rectangles, the accessibility rows, and
    // its frame, which is where the card is. So everything that changes the picture tells the text view which part to draw again.

    /// Whether the text view draws the card: not folded away or behind the literal `[TOC]` (`isHidden`), and not parked.
    var isDrawn: Bool { !isHidden && !isParked }

    /// How far above and below its frame the card's drawing can reach (a title taller than its row, in the first or last row).
    var drawReach: CGFloat { drawSlack }

    /// Asks the text view to draw `rect` (the card's frame when nil; its coordinates) again, grown by `drawReach`.
    private func hostNeedsDisplay(_ rect: NSRect? = nil) {
        guard let host = superview as? EditorTextView else { return }
        host.cardNeedsDisplay(in: (rect ?? frame).insetBy(dx: 0, dy: -drawReach))
    }

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { hostNeedsDisplay() } }
    }

    /// (`isParked` is an alpha of 0, which hides nothing the text view draws: `isDrawn` reads it.)
    override var alphaValue: CGFloat {
        didSet { if alphaValue != oldValue { hostNeedsDisplay() } }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        let old = frame
        super.setFrameOrigin(newOrigin)
        if frame != old { hostNeedsDisplay(old); hostNeedsDisplay() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame
        super.setFrameSize(newSize)
        if frame != old { hostNeedsDisplay(old); hostNeedsDisplay() }
        if frame.width != old.width { window?.invalidateCursorRects(for: self) }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        hostNeedsDisplay()                                      // (the text view it leaves)
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        hostNeedsDisplay()
    }

    // MARK: Drawing

    /// Rows whose title was measured (`size(withAttributes:)`) since the card was made: a counter for tests and probes.
    private(set) var rowsMeasured = 0
    /// Test seam: draw as the card did before E4a, measuring every row's title on every draw and keeping nothing. The reference
    /// the pixel tests compare with, and the probe's "before".
    var measuresEveryRowOnDraw = false
    /// Each row's measured title, by row index; nil until a draw needs it. A size depends on the title and the font only, so
    /// `apply` empties it when the rows or the font change (never for a palette or a width).
    private var titleSizes: [NSSize?] = []
    /// The font's own line height, for `drawSlack`.
    private lazy var fontLineHeight: CGFloat = NSLayoutManager().defaultLineHeight(for: font)

    /// How far above and below its row a title's box is allowed to reach and still be found by a partial redraw. The box is the
    /// measured line, centred in the row: it stays inside the row unless the line is taller than the row (a fallback font for
    /// another script, or a font with a very tall line), and then it sticks out by half the difference on each side. Half a row
    /// (or half the font's own line, if that is more) covers the font's own line whatever its height and a fallback font's line up
    /// to twice the row's height, 3.2 times the font size.
    private var drawSlack: CGFloat { max(rowHeight, fontLineHeight) / 2 }

    /// The rows a redraw of `dirtyRect` has to look at: those whose row, grown by `drawSlack`, touches it. Rows are a fixed
    /// height, so this is arithmetic; whether a row is really drawn is still decided by its measured box, as before.
    func rowsToDraw(in dirtyRect: NSRect) -> Range<Int> {
        let count = lineCount
        if measuresEveryRowOnDraw { return 0..<count }
        let h = rowHeight, slack = drawSlack
        guard h > 0, dirtyRect.height > 0 else { return 0..<0 }
        // Row k spans [pad + k·h, pad + (k+1)·h); grown by the slack it touches the rect when its top is under the rect's bottom
        // and its bottom is over the rect's top (strictly, as `intersects` is).
        let first = Int(floor((dirtyRect.minY - slack - Self.verticalPadding) / h))
        let last = Int(ceil((dirtyRect.maxY + slack - Self.verticalPadding) / h)) - 1
        let lo = max(0, first), hi = min(count - 1, last)
        return lo <= hi ? lo..<(hi + 1) : 0..<0
    }

    private func titleSize(_ text: String, row index: Int, attributes: [NSAttributedString.Key: Any]) -> NSSize {
        if !measuresEveryRowOnDraw, index < titleSizes.count, let size = titleSizes[index] { return size }
        rowsMeasured += 1
        let size = (text as NSString).size(withAttributes: attributes)
        if !measuresEveryRowOnDraw {
            if titleSizes.count != lineCount { titleSizes = Array(repeating: nil, count: lineCount) }
            titleSizes[index] = size
        }
        return size
    }

    /// Draws the card in its own coordinates (the caller has moved the context to the card's origin); `dirtyRect` is what has to
    /// be drawn again, in those coordinates.
    func drawCard(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.cornerRadius, yRadius: Self.cornerRadius)
        palette.codeBackground.nsColor.setFill()
        card.fill()
        palette.rule.nsColor.setStroke()
        card.lineWidth = 1
        card.stroke()

        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        func draw(_ text: String, row index: Int, depth: Int, color: NSColor) {
            let r = rowRect(index)
            let x = Self.horizontalPadding + CGFloat(depth) * Self.indent
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
            let size = titleSize(text, row: index, attributes: attrs)
            let box = NSRect(x: x, y: r.minY + (r.height - size.height) / 2, width: max(0, bounds.width - x - Self.horizontalPadding), height: size.height)
            guard box.width > 0, box.intersects(dirtyRect) else { return }
            (text as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
        let visible = rowsToDraw(in: dirtyRect)
        if rows.isEmpty {
            if visible.contains(0) { draw("No headings", row: 0, depth: 0, color: palette.secondaryText.nsColor) }
        } else {
            for k in visible {
                let row = rows[k]
                let blank = row.title.isEmpty
                draw(blank ? "Untitled" : row.title, row: k, depth: row.depth,
                     color: blank ? palette.secondaryText.nsColor : palette.text.nsColor)
            }
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let k = row(at: point) { onSelect?(rows[k].id) } else { onCardClick?() }
    }

    override func resetCursorRects() {
        for k in rows.indices { addCursorRect(rowRect(k), cursor: .pointingHand) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? {
        for (k, e) in elements.enumerated() { e.setAccessibilityFrameInParentSpace(accessibilityRowRect(k)) }
        return elements
    }

    /// Row `index` in the space AppKit reads an element's parent-space frame in: the view's bounds with the origin at the bottom
    /// left, whatever `isFlipped` says. Handing it `rowRect` put VoiceOver's cursor on the row mirrored from top to bottom.
    func accessibilityRowRect(_ index: Int) -> NSRect {
        let r = rowRect(index)
        return NSRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
    }
}

/// Keeps one `TOCCardView` per `[TOC]` placeholder in the document and sits it under the placeholder's collapsed line. Like the
/// other overlays it reserves room in the text (`reservedHeights`, keyed by the line) and is placed from the text view's geometry.
/// The height is known from the row count alone: there is nothing to render and nothing asynchronous.
@MainActor
final class TOCCardOverlay {
    unowned let coordinator: EditorCoordinator
    private weak var textView: EditorTextView?
    private(set) var cards: [TOCCardView] = []
    private(set) var blocks: [TOCBlock] = []
    /// Source lines hidden by folds: a card on one of them is not shown (nothing replaces it).
    private(set) var hiddenLines = FoldedLines()

    init(coordinator: EditorCoordinator, textView: EditorTextView) {
        self.coordinator = coordinator
        self.textView = textView
    }

    private var analysis: MarkdownAnalysis { coordinator.analysis }

    private var availableWidth: CGFloat {
        guard let tv = textView else { return 600 }
        return max(200, tv.bounds.width - tv.textContainerInset.width * 2)
    }

    /// Whether the card of `block` is out of sight: its line is folded away, or the selection touches the line (the literal
    /// `[TOC]` shows instead, R16).
    private func isHidden(_ block: TOCBlock) -> Bool {
        guard let tv = textView else { return true }
        return hiddenLines.contains(block.line) || MarkdownAnalysis.isRevealed(block.range, by: tv.selectedRange())
    }

    // MARK: Sync

    /// Re-reads the placeholders and the headings into the cards (creating, updating and removing views as needed). `blocks` is
    /// empty in the source view.
    func sync(blocks newBlocks: [TOCBlock], rows: [TOCRow]) {
        guard let tv = textView else { return }
        blocks = newBlocks
        while cards.count > newBlocks.count { cards.removeLast().removeFromSuperview() }
        let palette = coordinator.styler.palette
        let font = coordinator.styler.typography.font()
        for (k, block) in newBlocks.enumerated() {
            let card: TOCCardView
            if k < cards.count {
                card = cards[k]
            } else {
                card = TOCCardView(palette: palette, font: font)
                card.onSelect = { [weak self] id in self?.coordinator.revealHeading(at: id) }
                card.onCardClick = { [weak self, weak card] in
                    guard let self, let card else { return }
                    self.placeCaret(onLine: card.line)
                }
                card.isParked = true                   // (in the text view once placed near the screen: `updateCardAttachment`)
                cards.append(card)
            }
            card.line = block.line
            card.apply(rows: rows, palette: palette, font: font)
        }
        updateVisibility()
    }

    func setHiddenLines(_ lines: FoldedLines) {
        hiddenLines = lines
        updateVisibility()
    }

    /// Shows and hides the cards for the folds and the selection.
    func updateVisibility() {
        for (k, block) in blocks.enumerated() where k < cards.count {
            let hidden = isHidden(block)
            if cards[k].isHidden != hidden { cards[k].isHidden = hidden }
        }
    }

    /// Reserved vertical space under each shown placeholder's line (keyed by the line, like the other cards).
    func reservedHeights() -> [Int: CGFloat] {
        var out: [Int: CGFloat] = [:]
        for (k, block) in blocks.enumerated() where k < cards.count && !isHidden(block) { out[block.line] = cards[k].reservedHeight }
        return out
    }

    /// A click on the card outside its rows: the caret goes onto the placeholder's line, which reveals `[TOC]`.
    private func placeCaret(onLine line: Int) {
        guard let tv = textView, let block = blocks.first(where: { $0.line == line }) else { return }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: block.range.location, length: 0))
    }

    // MARK: Placement

    /// The line's text ends where the card begins: anchor to the *used* rect, the fragment rect includes the spacing reserved
    /// for the card.
    private func lineBottom(of block: TOCBlock, in tv: EditorTextView, layout lm: NSLayoutManager, total: Int) -> CGFloat? {
        guard block.line < analysis.lines.count else { return nil }
        let line = analysis.lines[block.line]
        lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(total, NSMaxRange(line.range))))
        let glyph = lm.glyphIndexForCharacter(at: min(max(0, line.range.location), total - 1))
        return lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxY
    }

    /// Places every shown card under its line. Call after layout changes.
    func reposition() {
        guard let tv = textView, let lm = tv.layoutManager else { return }
        let total = tv.textStorage?.length ?? 0
        guard total > 0, analysis.length == total, blocks.count == cards.count else { return }
        updateVisibility()
        let origin = tv.textContainerOrigin
        let reach = cards.isEmpty ? nil : tv.placementReach()        // (during a live resize, the cards past it wait for its end)
        for (k, block) in blocks.enumerated() where !cards[k].isHidden {
            if let reach, block.line < analysis.lines.count, analysis.lines[block.line].range.location > reach {
                cards[k].isParked = true
                continue
            }
            cards[k].isParked = false
            guard let bottom = lineBottom(of: block, in: tv, layout: lm, total: total) else { continue }
            let frame = NSRect(x: origin.x, y: bottom + origin.y + 4, width: availableWidth, height: cards[k].cardHeight)
            if cards[k].frame != frame { cards[k].frame = frame }
        }
        tv.coordinator?.updateCardAttachment()
    }

    /// Every way a shown card disagrees with the text around it (empty means consistent): not directly under its line, not as
    /// wide as the column, the text reserving another height, or overlapping the line below. Never changes anything.
    /// `lines`: only the blocks whose last line is in it (what is in view; nil checks every block).
    func layoutProblems(lines: ClosedRange<Int>? = nil) -> [String] {
        guard let tv = textView, let lm = tv.layoutManager, let storage = tv.textStorage else { return ["no text view"] }
        let total = storage.length
        guard total > 0, analysis.length == total else { return ["analysis is stale (\(analysis.length) vs \(total) characters)"] }
        guard blocks.count == cards.count else { return ["\(blocks.count) placeholders but \(cards.count) cards"] }
        var out: [String] = []
        func f(_ v: CGFloat) -> String { String(format: "%.1f", Double(v)) }
        for (k, block) in blocks.enumerated() where !cards[k].isHidden {
            if let lines, !lines.contains(block.line) { continue }
            guard let bottom = lineBottom(of: block, in: tv, layout: lm, total: total) else { out.append("card \(k) has no line"); continue }
            let card = cards[k]
            let expectedY = bottom + tv.textContainerOrigin.y + 4
            if abs(card.frame.minY - expectedY) > 1 { out.append("card \(k) is at y=\(f(card.frame.minY)) but its line ends at y=\(f(expectedY))") }
            if abs(card.frame.width - availableWidth) > 1 { out.append("card \(k) is \(f(card.frame.width)) pt wide, the column \(f(availableWidth))") }
            if abs(card.frame.minX - tv.textContainerOrigin.x) > 1 { out.append("card \(k) is not at the left of the column") }
            let line = analysis.lines[block.line]
            let spacing = (storage.attribute(.paragraphStyle, at: line.range.location, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? -1
            if abs(spacing - card.reservedHeight) > 1 { out.append("card \(k): the text reserves \(f(spacing)) pt but the card needs \(f(card.reservedHeight)) pt") }
            let glyph = lm.glyphIndexForCharacter(at: min(max(0, line.range.location), total - 1))
            let frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let overlap = card.frame.maxY - (frag.maxY + tv.textContainerOrigin.y)
            if overlap > 1 { out.append("card \(k) overlaps the text below it by \(f(overlap)) pt") }
        }
        return out
    }
}
