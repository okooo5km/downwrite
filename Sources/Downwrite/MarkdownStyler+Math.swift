import AppKit
import DownwriteCore

/// Inline formulas (D5): a hidden `$…$` or `$$…$$` keeps its source in the text, set in the 0.1 pt clear font like any hidden syntax,
/// and its first character carries a `MathMark` (what `DWLayoutManager` draws) plus the line's real font and a `.kern` that make it
/// advance by exactly the formula's width. A formula that cannot be typeset is never hidden: it styles as revealed source.
extension MarkdownStyler {
    /// The size a formula on `line` is typeset at: the line's own text size, a heading's in a heading (as `lineLook` sets it).
    func mathSize(_ line: LineStyle) -> CGFloat {
        if case .heading(let level) = line.kind { return typography.headingSize(level) }
        return typography.size
    }

    func mathLayout(_ formula: MathInfo, size: CGFloat) -> MathLayout {
        mathCache.layout(formula.source, display: formula.kind == .inlineDisplay, size: size)
    }

    /// Whether a layout can stand in for its source: typeset, and with something to show (`${}$` typesets to nothing, and hiding its
    /// source would leave the reader nothing at all).
    static func isDrawable(_ layout: MathLayout) -> Bool { layout.isTypeset && layout.width > 0 }

    /// The room a formula has on a line of `paragraph` in a column `column` wide: the column less the paragraph's indents. 0 when the
    /// column is not known, which means "do not scale".
    static func mathRoom(column: CGFloat, paragraph: NSParagraphStyle) -> CGFloat {
        guard column > 0 else { return 0 }
        let tail = paragraph.tailIndent < 0 ? -paragraph.tailIndent : 0
        return max(1, column - max(paragraph.headIndent, paragraph.firstLineHeadIndent) - tail)
    }

    /// `runs` with the formulas on line `index` that cannot be drawn shown as source: their `.hidden` and `.marker` taken away, so they
    /// style exactly as a revealed formula does. Those are the formulas that cannot be typeset, and every formula on a line that holds
    /// right-to-left text (review A2: the mark is drawn from its glyph's left edge, which in a right-to-left run is not where the
    /// formula's room is, so it would be drawn over the text beside it).
    func mathRuns(_ runs: ArraySlice<StyleRun>, line index: Int, analysis: MarkdownAnalysis, text: NSString) -> ArraySlice<StyleRun> {
        guard !analysis.math.isEmpty else { return runs }
        let formulas = analysis.math(onLine: index)
        guard !formulas.isEmpty else { return runs }
        var broken: [NSRange] = []
        let rightToLeft = Self.holdsRightToLeft(text, analysis.lines[index].range)
        for f in formulas where !f.isBlock && Self.isHidden(f, in: runs) {
            if rightToLeft || !Self.isDrawable(mathLayout(f, size: mathSize(analysis.lines[index]))) { broken.append(f.range) }
        }
        guard !broken.isEmpty else { return runs }
        return ArraySlice(runs.map { run in
            guard run.flags.contains(.math), broken.contains(where: { NSLocationInRange(run.range.location, $0) }) else { return run }
            var shown = run
            shown.flags.remove([.hidden, .marker])
            return shown
        })
    }

    /// Whether `range` of `text` holds a character of a right-to-left script (Hebrew, Arabic, Syriac, Thaana, N'Ko, Samaritan,
    /// Mandaic, their presentation forms, the right-to-left marks and embeddings, and the supplementary right-to-left blocks). A range
    /// check on UTF-16 units, so it costs one pass over the line, and only lines with a formula are checked.
    static func holdsRightToLeft(_ text: NSString, _ range: NSRange) -> Bool {
        let end = min(NSMaxRange(range), text.length)
        var i = max(0, range.location)
        while i < end {
            switch text.character(at: i) {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x200F, 0x202B, 0x202E, 0x2067: return true
            case 0xD802, 0xD803, 0xD83A, 0xD83B: return true              // high surrogates of U+10800–10FFF and U+1E800–1EFFF
            default: i += 1
            }
        }
        return false
    }

    private static func isHidden(_ f: MathInfo, in runs: ArraySlice<StyleRun>) -> Bool {
        runs.first { NSLocationInRange(f.range.location, $0.range) }.map { $0.flags.contains(.hidden) && $0.flags.contains(.math) } ?? false
    }

    /// Puts the mark, the font and the kern on the first character of every hidden formula on line `index`. `font` is the line's own
    /// font: the first character keeps it (clear, so invisible), which gives the line the height and baseline of a line of text.
    func applyInlineMath(line index: Int, analysis: MarkdownAnalysis, runs: ArraySlice<StyleRun>, storage: NSTextStorage,
                         look: LineLook, font: NSFont, preview: PreviewState) {
        guard !analysis.math.isEmpty else { return }
        let line = analysis.lines[index]
        for f in analysis.math(onLine: index) where !f.isBlock && NSMaxRange(f.range) <= storage.length {
            guard let run = runs.first(where: { NSLocationInRange(f.range.location, $0.range) }), run.flags.contains(.math) else { continue }
            guard run.flags.contains(.hidden) else {
                // Shown as source. If it cannot be typeset, it says why (R17); a table line's formulas are always source, never typeset.
                if !Self.isTableLine(line), let failure = mathLayout(f, size: mathSize(line)).failure {
                    markError(failure, range: f.range, storage: storage)
                }
                continue
            }
            guard Self.isDrawable(mathLayout(f, size: look.size)) else { continue }
            let colour = formulaColor(run.flags, line: analysis.lines[index], look: look)
            let layout = mathCache.layout(f.source, display: f.kind == .inlineDisplay, size: look.size, drawnIn: colour)
            let room = Self.mathRoom(column: preview.mathColumn, paragraph: look.paragraph)
            let scale = room > 0 && layout.width > room ? room / layout.width : 1
            let mark = MathMark(source: f.source, display: f.kind == .inlineDisplay, size: look.size,
                                color: colour, scale: scale, layout: layout)
            let text = storage.mutableString.substring(with: f.range)
            let widths = mathCache.hiddenWidths(of: text, font: font, hidden: hiddenFont)
            storage.addAttributes([.dwMath: mark, .font: font, .kern: mark.width - widths.first - widths.rest],
                                  range: NSRange(location: f.range.location, length: 1))
        }
    }

    static func isTableLine(_ line: LineStyle) -> Bool {
        switch line.kind {
        case .tableHeader, .tableRow, .tableDelimiter: return true
        default: return false
        }
    }

    /// The look of an inline formula that cannot be typeset (R17, D7): its source, which stays shown, gets a dotted underline in the
    /// theme's warning colour, and the note is its tooltip (`.toolTip`; `EditorMath.swift` also hands it to the text view's tooltip
    /// delegate).
    func markError(_ failure: MathFailure, range: NSRange, storage: NSTextStorage) {
        storage.addAttributes([
            .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
            .underlineColor: palette.calloutColor(.warning).nsColor,
            .toolTip: failure.note,
        ], range: range)
    }

    /// The colour the formula's source would have if it were ordinary text where it stands (R18): the body colour, a link's colour in a
    /// link, a callout title's colour in a title, the secondary colour in an H6.
    private func formulaColor(_ flags: StyleFlags, line: LineStyle, look: LineLook) -> NSColor {
        var f = flags
        f.remove([.hidden, .marker, .math])
        return (runAttributes(f, line: line, look: look)[.foregroundColor] as? NSColor) ?? look.color
    }

    /// A full restyle starts: the cache notes what it uses (its bound), and the formulas it is about to draw are typeset on several
    /// threads at once when there are many new ones (opening a document full of math, D8).
    func beginMathPass(analysis: MarkdownAnalysis, selection: NSRange, preview: PreviewState) {
        mathCache.beginPass()
        guard !analysis.math.isEmpty, MathRenderer.parallelism > 1 else { return }
        var keys: [MathCache.Key] = []
        for f in analysis.math where !f.isBlock && !preview.folded.contains(f.firstLine)
            && !MarkdownAnalysis.isRevealed(f.range, by: selection) {
            let line = analysis.lines[f.firstLine]
            switch line.kind {
            case .tableHeader, .tableRow, .tableDelimiter: continue        // always shown as source
            default: keys.append(MathCache.Key(source: f.source, display: f.kind == .inlineDisplay, size: mathSize(line)))
            }
        }
        mathCache.prewarm(keys)
    }
}
