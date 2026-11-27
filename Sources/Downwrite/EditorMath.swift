import AppKit
import DownwriteCore

/// Inline formulas in the editor (D5): the column width the styler scales wide formulas to, the restyle when that width changes, and
/// the line-fragment delegate that grows a line holding a formula taller than its text (R11).
extension EditorCoordinator {
    /// The width of the text column: what a line fragment can hold.
    var mathColumnWidth: CGFloat {
        guard let tv = textView else { return 0 }
        let padding = tv.textContainer?.lineFragmentPadding ?? 0
        return max(0, tv.bounds.width - 2 * tv.textContainerInset.width - 2 * padding)
    }

    /// Hands the styler the current column width (before a full restyle).
    func syncMathColumn() {
        preview.mathColumn = mathColumnWidth
    }

    /// The text view's width changed: the restyle waits for the next turn of the run loop, as `scheduleReposition` does, because
    /// `setFrameSize` can run while the layout manager is laying out (a legacy scroller appearing as the text grows past the window
    /// resizes the view from inside layout), and writing the storage there would edit it mid-layout (review A1). Several width changes
    /// in one turn restyle once, for the last width.
    func scheduleMathColumnCheck() {
        guard !mathColumnCheckScheduled else { return }
        mathColumnCheckScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.mathColumnCheckScheduled = false
            self.mathColumnMayHaveChanged()
        }
    }

    /// The text view's width changed (window, sidebar, scroller): restyles the lines whose formulas are wider than the room the
    /// narrower of the old and new column leaves them, so each is scaled to the new column (R12). Nothing else is written.
    func mathColumnMayHaveChanged() {
        guard let tv = textView, let storage = tv.textStorage, styler != nil, !sourceMode, analysis.length == storage.length else { return }
        let old = preview.mathColumn, new = mathColumnWidth
        guard abs(new - old) > 0.25 else { return }
        preview.mathColumn = new
        guard !analysis.math.isEmpty else { return }
        let narrower = old > 0 ? min(old, new) : new
        var lines = Set<Int>()
        for f in analysis.math where !f.isBlock && f.range.location < storage.length {
            guard let mark = storage.attribute(.dwMath, at: f.range.location, effectiveRange: nil) as? MathMark,
                  let paragraph = storage.attribute(.paragraphStyle, at: f.range.location, effectiveRange: nil) as? NSParagraphStyle
            else { continue }
            if mark.layout.width > MarkdownStyler.mathRoom(column: narrower, paragraph: paragraph) { lines.insert(f.firstLine) }
        }
        guard !lines.isEmpty else { return }
        isStyling = true
        styler.style(lines: lines, storage: storage, analysis: analysis, selection: tv.selectedRange(), preview: preview)
        isStyling = false
        tv.finishLayoutAfterLiveResizeEdit()           // (see there: an edit during a live resize, with the tail not laid out)
        scheduleReposition()
    }

    /// Hands the display blocks to their cards (D6): none in the source view, hidden ones in folded lines, typeset at the body size.
    func syncMath() {
        mathOverlay.setHiddenLines(preview.folded)
        mathOverlay.sync(blocks: sourceMode ? [] : analysis.previewBlocks, size: typography.size, noteFont: typography.font())
    }

    /// Whether a preview block's source must stay shown whatever the caret does: a display formula that cannot be typeset (R17).
    func mathBlockStaysOpen(_ block: PreviewBlock) -> Bool {
        guard case .math(let source) = block.kind else { return false }
        return mathOverlay.staysOpen(source)
    }

    /// The note of the inline formula that cannot be typeset at `index`, if there is one (R17): what its tooltip says.
    func mathErrorNote(at index: Int) -> String? {
        guard !sourceMode, styler != nil, index >= 0, index < analysis.length else { return nil }
        let line = analysis.lineIndex(at: index)
        guard !MarkdownStyler.isTableLine(analysis.lines[line]),             // (always source, never typeset)
              let f = analysis.math(onLine: line).first(where: { !$0.isBlock && NSLocationInRange(index, $0.range) }) else { return nil }
        return styler.mathLayout(f, size: styler.mathSize(analysis.lines[line])).failure?.note
    }

    /// The tooltip over a formula that cannot be typeset is its note (D7): the `.toolTip` attribute carries it, and this hands it
    /// over even when the text view asks with another string.
    func textView(_ textView: NSTextView, willDisplayToolTip tooltip: String, forCharacterAt characterIndex: Int) -> String? {
        mathErrorNote(at: characterIndex) ?? tooltip
    }

    /// A line fragment that holds a drawn formula reaching further above or below the baseline than the line's text grows by the
    /// difference (`MathLineGrowth`); every other fragment is left as the typesetter made it.
    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                                   lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                                   in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard let storage = layoutManager.textStorage, storage.length > 0, glyphRange.length > 0 else { return false }
        let chars = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let range = NSIntersectionRange(chars, NSRange(location: 0, length: storage.length))
        guard range.length > 0 else { return false }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        storage.enumerateAttribute(.dwMath, in: range, options: []) { value, _, _ in
            guard let mark = value as? MathMark else { return }
            ascent = max(ascent, mark.ascent)
            descent = max(descent, mark.descent)
        }
        guard ascent > 0 || descent > 0 else { return false }
        return MathLineGrowth.grow(fragment: &lineFragmentRect.pointee, used: &lineFragmentUsedRect.pointee,
                                   baselineOffset: &baselineOffset.pointee, ascent: ascent, descent: descent)
    }
}
