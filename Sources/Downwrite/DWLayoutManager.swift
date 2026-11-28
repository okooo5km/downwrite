import AppKit
import DownwriteCore

/// The colours of the copy control on a code card. Only roles every theme already has, so the legibility floors of the
/// built-in and imported themes cover it.
struct CopyControlStyle: Equatable {
    /// Opaque, so the control covers whatever the card's first line puts under it.
    var fill: NSColor
    var border: NSColor
    var glyph: NSColor
    /// The glyph while the pointer is on the control itself.
    var glyphHover: NSColor
    /// The tick that confirms a copy.
    var tick: NSColor

    init(fill: NSColor, border: NSColor, glyph: NSColor, glyphHover: NSColor, tick: NSColor) {
        self.fill = fill; self.border = border; self.glyph = glyph; self.glyphHover = glyphHover; self.tick = tick
    }

    init(palette p: Palette) {
        self.init(fill: p.background.nsColor, border: p.rule.nsColor, glyph: p.secondaryText.nsColor,
                  glyphHover: p.text.nsColor, tick: p.accent.nsColor)
    }

    /// Until the coordinator hands over the theme's palette.
    static let system = CopyControlStyle(fill: .textBackgroundColor, border: .separatorColor, glyph: .secondaryLabelColor,
                                         glyphHover: .labelColor, tick: .controlAccentColor)
}

/// Draws what plain text attributes cannot: rounded code-block cards, inline "pills" (code, highlight),
/// block-quote bars and horizontal rules. Everything is drawn *behind* the glyphs.
final class DWLayoutManager: NSLayoutManager {
    /// Set by `StyleDiff.apply` around an edit whose every change is one of colour (`ColourOnly`): the glyphs and the layout are
    /// kept and the text is only drawn again. `NSLayoutManager` itself throws away the layout of every character whose attributes
    /// were written, whatever was written, and with contiguous layout the next draw laid the text out again from the start of the
    /// document to the bottom of the view: most of what an appearance switch cost.
    var editChangesColoursOnly = false
    /// Edits kept out of `NSLayoutManager`'s hands this way (tests, the probe).
    private(set) var colourOnlyEdits = 0
    /// Tests: every attribute edit is handed on as before.
    static var keepsLayoutOnColourEdits = true

    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions, range newCharRange: NSRange,
                                 changeInLength delta: Int, invalidatedRange invalidatedCharRange: NSRange) {
        if editChangesColoursOnly, Self.keepsLayoutOnColourEdits, editMask == .editedAttributes, delta == 0 {
            colourOnlyEdits += 1
            for container in textContainers { container.textView?.needsDisplay = true }
            return
        }
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta, invalidatedRange: invalidatedCharRange)
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        // Our cards, pills and bars go down first and the system's own background (which includes the selection
        // highlight) last, so a selection inside a code block or inline code stays visible instead of being painted over.
        drawCustomBackgrounds(forGlyphRange: glyphsToShow, at: origin)
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// Vertical breathing room between an inline pill's edge and the nearest ink (capital letters above, descenders
    /// below), as a fraction of the font size.
    static let pillGapRatio: CGFloat = 0.14

    /// The rectangles (text-container coordinates) to fill for an inline pill covering `charRange`, one per line the
    /// range occupies. A pill runs from just above the capital letters to just below the descenders of its font, with
    /// the same gap at both ends, rather than filling the whole line height.
    func pillRects(forCharacterRange charRange: NSRange) -> [NSRect] {
        guard let storage = textStorage, let container = textContainers.first, storage.length > 0 else { return [] }
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        var out: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, lineGlyphs, _ in
            let part = NSIntersectionRange(glyphs, lineGlyphs)
            guard part.length > 0 else { return }
            let box = self.boundingRect(forGlyphRange: part, in: container)
            let firstChar = min(self.characterIndexForGlyph(at: part.location), storage.length - 1)
            let font = (storage.attribute(.font, at: firstChar, effectiveRange: nil) as? NSFont) ?? NSFont.systemFont(ofSize: 14)
            let baseline = lineRect.minY + self.location(forGlyphAt: part.location).y
            let gap = max(1.5, font.pointSize * Self.pillGapRatio)
            let top = baseline - font.capHeight - gap
            let bottom = baseline - font.descender + gap          // `descender` is negative
            out.append(NSRect(x: box.minX, y: top, width: box.width, height: bottom - top))
        }
        return out
    }

    /// Where the checkbox attached to the character at `index` (the first character of a hidden `- [ ] ` prefix) is
    /// drawn, in text container coordinates; `nil` if that character carries none.
    func checkboxRect(forCharacterAt index: Int) -> NSRect? {
        guard let storage = textStorage, index >= 0, index < storage.length, let container = textContainers.first,
              let mark = storage.attribute(.dwCheckbox, at: index, effectiveRange: nil) as? CheckboxMark else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let x = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).minX
        let baseline = line.minY + location(forGlyphAt: glyph).y
        return NSRect(x: x, y: baseline - mark.centerAboveBaseline - mark.side / 2, width: mark.side, height: mark.side)
    }

    /// Where the label of the callout mark on the character at `index` is drawn, in text container coordinates: the icon (a square
    /// centred on the capital letters of the name), the origin of the name (its top left, baseline-aligned) and the box around both.
    private func calloutLabelGeometry(forCharacterAt index: Int) -> (mark: CalloutMark, icon: NSRect, name: NSPoint, box: NSRect)? {
        guard let storage = textStorage, index >= 0, index < storage.length,
              let mark = storage.attribute(.dwCallout, at: index, effectiveRange: nil) as? CalloutMark else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let at = location(forGlyphAt: glyph)
        let x = line.minX + at.x, baseline = line.minY + at.y
        let font = mark.font
        let icon = NSRect(x: x, y: baseline - font.capHeight / 2 - mark.iconSide / 2, width: mark.iconSide, height: mark.iconSide)
        let name = NSPoint(x: x + mark.iconSide + mark.gap, y: baseline - font.ascender)
        let nameBox = NSRect(x: name.x, y: name.y, width: mark.nameWidth, height: font.ascender - font.descender)
        return (mark, icon, name, icon.union(nameBox))
    }

    /// Where the label of the callout mark on the character at `index` (the first character of a hidden `[!TYPE]` marker) is drawn, in
    /// text container coordinates: the icon and the type name, from that character's x. `nil` if the character carries no mark.
    func calloutLabelRect(forCharacterAt index: Int) -> NSRect? {
        calloutLabelGeometry(forCharacterAt: index)?.box
    }

    private func drawCalloutLabel(forCharacterAt index: Int, origin: NSPoint) {
        guard let g = calloutLabelGeometry(forCharacterAt: index) else { return }
        CalloutIcon.draw(g.mark.kind, in: g.icon.offsetBy(dx: origin.x, dy: origin.y), color: g.mark.color)
        (g.mark.name as NSString).draw(at: NSPoint(x: g.name.x + origin.x, y: g.name.y + origin.y),
                                        withAttributes: [.font: g.mark.font, .foregroundColor: g.mark.color])
    }

    // MARK: Footnotes

    /// Where the number of the footnote mark on the character at `index` (the first character of a hidden `[^label]` or `[^label]:`) is
    /// drawn, in text container coordinates: from that character's x, its baseline raised by the mark's `raise`, as wide as the mark's
    /// advance and as tall as its font. `nil` if the character carries no mark.
    func footnoteRect(forCharacterAt index: Int) -> NSRect? {
        guard let storage = textStorage, index >= 0, index < storage.length,
              let mark = storage.attribute(.dwFootnote, at: index, effectiveRange: nil) as? FootnoteMark else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let at = location(forGlyphAt: glyph)
        let baseline = line.minY + at.y - mark.raise
        return NSRect(x: line.minX + at.x, y: baseline - mark.font.ascender, width: max(mark.width, mark.advance),
                      height: mark.font.ascender - mark.font.descender)
    }

    private func drawFootnote(forCharacterAt index: Int, origin: NSPoint) {
        guard let storage = textStorage, let rect = footnoteRect(forCharacterAt: index),
              let mark = storage.attribute(.dwFootnote, at: index, effectiveRange: nil) as? FootnoteMark else { return }
        (mark.text as NSString).draw(at: NSPoint(x: rect.minX + origin.x, y: rect.minY + origin.y),
                                     withAttributes: [.font: mark.font, .foregroundColor: mark.color])
    }

    // MARK: Emoji

    /// Where the emoji of the `EmojiMark` on the character at `index` (the first character of a hidden `:shortcode:`) is drawn, in text
    /// container coordinates: from that character's x, as wide as its advance, from the emoji's ascent above the line's baseline to its
    /// descent below. `nil` if the character carries no mark.
    func emojiRect(forCharacterAt index: Int) -> NSRect? {
        guard let storage = textStorage, index >= 0, index < storage.length,
              let mark = storage.attribute(.dwEmoji, at: index, effectiveRange: nil) as? EmojiMark else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let at = location(forGlyphAt: glyph)
        let baseline = line.minY + at.y
        return NSRect(x: line.minX + at.x, y: baseline - mark.ascent, width: mark.width, height: mark.ascent + mark.descent)
    }

    private func drawEmoji(forCharacterAt index: Int, origin: NSPoint) {
        guard let storage = textStorage, let rect = emojiRect(forCharacterAt: index),
              let mark = storage.attribute(.dwEmoji, at: index, effectiveRange: nil) as? EmojiMark,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let flipped = NSGraphicsContext.current?.isFlipped ?? true
        context.saveGState()
        // CoreText draws upwards from the baseline; the text view is flipped.
        context.translateBy(x: rect.minX + origin.x, y: rect.minY + mark.ascent + origin.y)
        if flipped { context.scaleBy(x: 1, y: -1) }
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(mark.line, context)
        context.restoreGState()
    }

    // MARK: Fold controls

    /// Edge length of a chevron's click target, and the gap between it and the text.
    static let foldTarget: CGFloat = 16
    static let foldGap: CGFloat = 4
    /// The characters of the header the pointer is over; its chevron shows even while the region is open.
    var hoveredFoldRange: NSRange?

    /// The font of the nearest character at or before `index` on its line that shows (a header can end in hidden syntax).
    private func visibleFont(atOrBefore index: Int, in storage: NSTextStorage) -> NSFont {
        let whole = storage.string as NSString
        let lineStart = whole.lineRange(for: NSRange(location: index, length: 0)).location
        var i = index
        while i >= lineStart {
            if let f = storage.attribute(.font, at: i, effectiveRange: nil) as? NSFont, f.pointSize > 1 { return f }
            i -= 1
        }
        return (storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont) ?? NSFont.systemFont(ofSize: 14)
    }

    /// The chevron's click target (text container coordinates) for the `FoldMark` on the character at `index`: a square to the
    /// left of that character, clear of the text and of a drawn checkbox. `nil` if the character carries none.
    func foldChevronRect(forCharacterAt index: Int) -> NSRect? {
        guard let storage = textStorage, index >= 0, index < storage.length, let container = textContainers.first,
              storage.attribute(.dwFold, at: index, effectiveRange: nil) is FoldMark else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let x = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).minX
        let font = visibleFont(atOrBefore: index, in: storage)
        let centre = line.minY + location(forGlyphAt: glyph).y - (font.capHeight + font.xHeight) / 4
        return NSRect(x: x - Self.foldGap - Self.foldTarget, y: centre - Self.foldTarget / 2, width: Self.foldTarget, height: Self.foldTarget)
    }

    /// The ⋯ chip (text container coordinates) for the `FoldMark` on the header's last character at `index`: right after that
    /// character, as tall as an inline pill. It may run into the right margin when the line is full, but never over text.
    func foldChipRect(forCharacterAt index: Int) -> NSRect? {
        guard let storage = textStorage, index >= 0, index < storage.length, let container = textContainers.first,
              storage.attribute(.dwFoldChip, at: index, effectiveRange: nil) is FoldMark else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let box = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let font = visibleFont(atOrBefore: index, in: storage)
        let baseline = line.minY + location(forGlyphAt: glyph).y
        let gap = max(1.5, font.pointSize * Self.pillGapRatio)
        let top = baseline - font.capHeight - gap, bottom = baseline - font.descender + gap
        return NSRect(x: box.maxX + Self.foldGap + 2, y: top, width: (font.pointSize * 1.45).rounded(), height: bottom - top)
    }

    /// Draws the chevron and the chip of every foldable header on the lines that meet `rect` (text view coordinates): a chevron
    /// always on a folded header and otherwise only under the pointer, a chip on a folded header. They reach outside the text
    /// container — the chevron into the left margin, a chip on a full line into the right one — where this layout manager's own
    /// drawing is clipped away, so the text view calls this from its background pass. That still puts them behind the text and
    /// behind the system selection highlight.
    func drawFoldControls(in rect: NSRect, origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first, storage.length > 0 else { return }
        let band = NSRect(x: 0, y: rect.minY - origin.y, width: container.size.width, height: rect.height)
        let chars = characterRange(forGlyphRange: glyphRange(forBoundingRect: band, in: container), actualGlyphRange: nil)
        storage.enumerateAttribute(.dwFold, in: chars, options: []) { value, range, _ in
            guard let mark = value as? FoldMark else { return }
            let hovered = self.hoveredFoldRange.map { NSLocationInRange(range.location, $0) } ?? false
            guard mark.folded || hovered, let target = self.foldChevronRect(forCharacterAt: range.location) else { return }
            self.drawChevron(mark, in: target.offsetBy(dx: origin.x, dy: origin.y))
        }
        storage.enumerateAttribute(.dwFoldChip, in: chars, options: []) { value, range, _ in
            guard let mark = value as? FoldMark, let chip = self.foldChipRect(forCharacterAt: range.location) else { return }
            self.drawChip(mark, in: chip.offsetBy(dx: origin.x, dy: origin.y))
        }
    }

    private func drawChevron(_ mark: FoldMark, in target: NSRect) {
        let c = NSPoint(x: target.midX, y: target.midY)
        let path = NSBezierPath()
        if mark.folded {                                  // ▸
            path.move(to: NSPoint(x: c.x - 2, y: c.y - 3.6))
            path.line(to: NSPoint(x: c.x + 2, y: c.y))
            path.line(to: NSPoint(x: c.x - 2, y: c.y + 3.6))
        } else {                                          // ▾
            path.move(to: NSPoint(x: c.x - 3.6, y: c.y - 2))
            path.line(to: NSPoint(x: c.x, y: c.y + 2))
            path.line(to: NSPoint(x: c.x + 3.6, y: c.y - 2))
        }
        path.lineWidth = 1.7
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        mark.chevron.setStroke()
        path.stroke()
    }

    private func drawChip(_ mark: FoldMark, in rect: NSRect) {
        mark.chipFill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: min(4.5, rect.height / 2), yRadius: min(4.5, rect.height / 2)).fill()
        let r = max(1.1, rect.height * 0.08), spacing = r * 3.4
        mark.chipInk.setFill()
        for k in -1...1 {
            NSBezierPath(ovalIn: NSRect(x: rect.midX + CGFloat(k) * spacing - r, y: rect.midY - r, width: r * 2, height: r * 2)).fill()
        }
    }

    // MARK: Code copy controls

    /// How far a card reaches above its first line and below its last one.
    static let cardPad: CGFloat = 6
    /// The copy control is a square this long, this far in from the card's top and right edges.
    static let copyControlSide: CGFloat = 22
    static let copyControlInset: CGFloat = 6
    /// How many line fragments from a block's start `copyControlRect` looks at before deciding the block shows no card.
    static let copyControlProbeFragments = 6

    /// The code blocks of the current analysis, and which of them show a copy control (indices into `codeBlocks`): the one under
    /// the pointer, the one holding the caret, and the one just copied (drawn with a tick). Set by the coordinator, which clears
    /// them whenever the text changes; ranges are clamped to the storage because an analysis can be a moment older than the text.
    var codeBlocks: [CodeBlockInfo] = []
    var hoveredCodeBlock: Int?
    var activeCodeBlock: Int?
    var copiedCodeBlock: Int?
    /// The pointer is on the hovered block's control itself (the glyph darkens).
    var pointerOnCopyControl = false
    var copyControlStyle = CopyControlStyle.system

    /// The control's rectangle (text container coordinates) at the top right of the block's card: measured from the card's first
    /// visible line, that is the first line taller than a point that carries the card's background. A folded block has no such line
    /// (its lines are about 0 pt), and neither has a collapsed Mermaid source, whose last line is tall only because it reserves the
    /// room for the diagram card, and which has no code card behind it.
    func copyControlRect(forBlock block: CodeBlockInfo) -> NSRect? {
        guard let storage = textStorage, textContainers.first != nil else { return nil }
        let range = NSIntersectionRange(block.range, NSRange(location: 0, length: storage.length))
        guard range.length > 0 else { return nil }
        // Walk the first few line fragments from the block's start, laying out only those: the card's first visible line is the
        // fence (revealed) or the line after it (collapsed), so a block that has none within a few is folded or collapsed, and a huge
        // block that the caret just entered is not laid out whole to find that out.
        var glyph = glyphIndexForCharacter(at: range.location)
        var first: NSRect?
        for _ in 0..<Self.copyControlProbeFragments {
            guard glyph < numberOfGlyphs else { break }
            let index = characterIndexForGlyph(at: glyph)
            guard index < NSMaxRange(range) else { break }
            var fragment = NSRange()
            let lineRect = lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragment)
            if lineRect.height > 1, storage.attribute(.dwBlockBackground, at: index, effectiveRange: nil) != nil {
                first = lineRect
                break
            }
            glyph = max(NSMaxRange(fragment), glyph + 1)
        }
        guard let line = first else { return nil }
        let side = Self.copyControlSide
        return NSRect(x: line.maxX - Self.copyControlInset - side, y: line.minY - Self.cardPad + Self.copyControlInset, width: side, height: side)
    }

    // MARK: Drop marker

    /// Where an image dragged over the editor would go (a character index), marked with a thin bar like the caret's. The editor
    /// draws it itself for an image drag because AppKit does not mark one (it refuses image data, and there is no way to see whether
    /// it marks a file). nil: no image drag is over the text.
    var dropMarkerIndex: Int?
    var dropMarkerColor = NSColor.controlAccentColor
    static let dropMarkerWidth: CGFloat = 2

    /// The marker's rectangle (text container coordinates): a bar as tall as the line, centred on the left edge of the character at
    /// `index`, or on the end of the text.
    func dropMarkerRect(forCharacterAt index: Int) -> NSRect? {
        guard let storage = textStorage, textContainers.first != nil else { return nil }
        let at = min(max(index, 0), storage.length)
        let width = Self.dropMarkerWidth
        if at < storage.length {
            let glyph = glyphIndexForCharacter(at: at)
            let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX + location(forGlyphAt: glyph).x
            return NSRect(x: x - width / 2, y: used.minY, width: width, height: used.height)
        }
        if numberOfGlyphs > 0 {
            let glyph = numberOfGlyphs - 1
            let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let atEndOfLine = extraLineFragmentRect.height > 0
            if atEndOfLine { return NSRect(x: extraLineFragmentRect.minX - width / 2, y: extraLineFragmentRect.minY, width: width, height: extraLineFragmentRect.height) }
            let x = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainers[0]).maxX
            return NSRect(x: x - width / 2, y: used.minY, width: width, height: used.height)
        }
        let extra = extraLineFragmentRect
        return extra.height > 0 ? NSRect(x: extra.minX - width / 2, y: extra.minY, width: width, height: extra.height) : nil
    }

    /// Draws the marker over the text; the text view calls this after the text. `rect` is the dirty rectangle in view coordinates.
    func drawDropMarker(in rect: NSRect, origin: NSPoint) {
        guard let index = dropMarkerIndex, let box = dropMarkerRect(forCharacterAt: index) else { return }
        let target = box.offsetBy(dx: origin.x, dy: origin.y)
        guard target.intersects(rect) else { return }
        dropMarkerColor.setFill()
        NSBezierPath(roundedRect: target, xRadius: 1, yRadius: 1).fill()
    }

    /// Draws the control of every block that shows one on top of everything else, so it covers the code that runs under it. The text
    /// view calls this after the text; `rect` is the dirty rectangle in view coordinates.
    func drawCodeCopyControls(in rect: NSRect, origin: NSPoint) {
        var drawn = Set<Int>()
        for index in [copiedCodeBlock, hoveredCodeBlock, activeCodeBlock].compactMap({ $0 }) where drawn.insert(index).inserted {
            guard codeBlocks.indices.contains(index), let box = copyControlRect(forBlock: codeBlocks[index]) else { continue }
            let target = box.offsetBy(dx: origin.x, dy: origin.y)
            guard target.intersects(rect) else { continue }
            drawCopyControl(in: target, copied: index == copiedCodeBlock, emphasised: pointerOnCopyControl && index == hoveredCodeBlock)
        }
    }

    private func drawCopyControl(in box: NSRect, copied: Bool, emphasised: Bool) {
        let style = copyControlStyle
        let body = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        style.fill.setFill()
        body.fill()
        body.lineWidth = 1
        style.border.setStroke()
        body.stroke()
        let c = NSPoint(x: box.midX, y: box.midY)
        if copied {                                       // ✓
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: c.x - 4.5, y: c.y + 0.3))
            tick.line(to: NSPoint(x: c.x - 1.5, y: c.y + 3.3))
            tick.line(to: NSPoint(x: c.x + 4.5, y: c.y - 3.5))
            tick.lineWidth = 2
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            style.tick.setStroke()
            tick.stroke()
            return
        }
        // Two overlapping rounded squares: the back one outlined, the front one filled with the control's own fill to hide the part of
        // the back one it covers.
        let ink = emphasised ? style.glyphHover : style.glyph
        let back = NSBezierPath(roundedRect: NSRect(x: c.x - 5, y: c.y - 5, width: 8, height: 8), xRadius: 2, yRadius: 2)
        let front = NSBezierPath(roundedRect: NSRect(x: c.x - 3, y: c.y - 3, width: 8, height: 8), xRadius: 2, yRadius: 2)
        back.lineWidth = 1.3
        front.lineWidth = 1.3
        ink.setStroke()
        back.stroke()
        style.fill.setFill()
        front.fill()
        front.stroke()
    }

    private func drawCheckbox(_ mark: CheckboxMark, in box: NSRect) {
        let radius = box.width * 0.3
        if mark.checked {
            mark.accent.setFill()
            NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: box.minX + box.width * 0.26, y: box.minY + box.height * 0.53))
            tick.line(to: NSPoint(x: box.minX + box.width * 0.43, y: box.minY + box.height * 0.70))
            tick.line(to: NSPoint(x: box.minX + box.width * 0.75, y: box.minY + box.height * 0.32))
            tick.lineWidth = max(1.6, box.width * 0.13)
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            mark.tick.setStroke()
            tick.stroke()
        } else {
            let line = max(1.4, box.width * 0.1)
            let path = NSBezierPath(roundedRect: box.insetBy(dx: line / 2, dy: line / 2), xRadius: radius, yRadius: radius)
            path.lineWidth = line
            mark.outline.setStroke()
            path.stroke()
        }
    }

    private func drawCustomBackgrounds(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, textContainers.first != nil, storage.length > 0 else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let whole = NSRange(location: 0, length: storage.length)

        // Block cards (code blocks, tables, front matter).
        var drawn = Set<Int>()
        storage.enumerateAttribute(.dwBlockBackground, in: charRange, options: []) { value, range, _ in
            guard let color = value as? NSColor else { return }
            var full = NSRange()
            _ = storage.attribute(.dwBlockBackground, at: range.location, longestEffectiveRange: &full, in: whole)
            guard drawn.insert(full.location).inserted else { return }
            let glyphs = self.glyphRange(forCharacterRange: full, actualCharacterRange: nil)
            var rect = NSRect.null
            self.enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, _, _ in
                if lineRect.height > 1 { rect = rect.union(lineRect) }
            }
            guard !rect.isNull else { return }
            let card = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0, dy: -Self.cardPad)
            color.setFill()
            NSBezierPath(roundedRect: card, xRadius: 9, yRadius: 9).fill()
        }

        // Inline pills (inline code, highlights).
        storage.enumerateAttribute(.dwPill, in: charRange, options: []) { value, range, _ in
            guard let color = value as? NSColor else { return }
            for rect in self.pillRects(forCharacterRange: range) {
                let r = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2.5, dy: 0)
                color.setFill()
                NSBezierPath(roundedRect: r, xRadius: min(4.5, r.height / 2), yRadius: min(4.5, r.height / 2)).fill()
            }
        }

        // Task checkboxes (they stand in for hidden `- [ ] ` prefixes).
        storage.enumerateAttribute(.dwCheckbox, in: charRange, options: []) { value, range, _ in
            guard let mark = value as? CheckboxMark, let box = self.checkboxRect(forCharacterAt: range.location) else { return }
            self.drawCheckbox(mark, in: box.offsetBy(dx: origin.x, dy: origin.y))
        }

        // Callout labels (they stand in for hidden `[!TYPE]` markers).
        storage.enumerateAttribute(.dwCallout, in: charRange, options: []) { value, range, _ in
            guard value is CalloutMark else { return }
            self.drawCalloutLabel(forCharacterAt: range.location, origin: origin)
        }
        drawMath(in: charRange, origin: origin)              // inline formulas, over their hidden source (DWLayoutManager+Math.swift)

        // Footnote numbers (they stand in for hidden `[^label]` references and `[^label]:` label tokens).
        storage.enumerateAttribute(.dwFootnote, in: charRange, options: []) { value, range, _ in
            guard value is FootnoteMark else { return }
            self.drawFootnote(forCharacterAt: range.location, origin: origin)
        }

        // Emoji (they stand in for hidden `:shortcode:`s). A selection that could cover one touches its shortcode and so shows it.
        storage.enumerateAttribute(.dwEmoji, in: charRange, options: []) { value, range, _ in
            guard value is EmojiMark else { return }
            self.drawEmoji(forCharacterAt: range.location, origin: origin)
        }

        // Block-quote bars: one bar per nesting level, spanning contiguous quoted lines.
        var barsDrawn = Set<Int>()
        storage.enumerateAttribute(.dwQuoteDepth, in: charRange, options: []) { value, range, _ in
            guard let depth = value as? Int, depth > 0 else { return }
            var full = NSRange()
            _ = storage.attribute(.dwQuoteDepth, at: range.location, longestEffectiveRange: &full, in: whole)
            guard barsDrawn.insert(full.location).inserted else { return }
            let glyphs = self.glyphRange(forCharacterRange: full, actualCharacterRange: nil)
            var rect = NSRect.null
            self.enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, _, _ in
                if lineRect.height > 1 { rect = rect.union(lineRect) }
            }
            guard !rect.isNull else { return }
            let color = (storage.attribute(.dwQuoteBarColor, at: full.location, effectiveRange: nil) as? NSColor) ?? NSColor.tertiaryLabelColor
            // The first level of a callout's bar is the callout colour; a quote nested inside keeps the ordinary colour for its own.
            let firstLevel = (storage.attribute(.dwCalloutBar, at: full.location, effectiveRange: nil) as? NSColor) ?? color
            for level in 1...depth {
                let x = rect.minX + origin.x + 2 + CGFloat(level - 1) * 16
                let bar = NSRect(x: x, y: rect.minY + origin.y + 2, width: 3, height: max(0, rect.height - 4))
                (level == 1 ? firstLevel : color).setFill()
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
            }
        }

        // Horizontal rules.
        storage.enumerateAttribute(.dwRule, in: charRange, options: []) { value, range, _ in
            guard let color = value as? NSColor else { return }
            let glyphs = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            self.enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, _, _ in
                let y = (lineRect.midY + origin.y).rounded() + 0.5
                color.setFill()
                NSRect(x: lineRect.minX + origin.x, y: y, width: lineRect.width, height: 1).fill()
            }
        }
    }
}

extension NSAttributedString.Key {
    static let dwQuoteBarColor = NSAttributedString.Key("dw.quoteBarColor")
}
