import Foundation

/// Which lines of a document can look different after one edit (2026-11-27-perf-pass, stage 4a): the editor restyles only those
/// instead of the whole document. A line's look is a function of the analysis records that cover it, the selection (through the
/// markers' reveal ranges) and the editor's preview state; this compares the first two, and the editor compares its preview state
/// itself through `newLine(forOld:)`.
///
/// Every array of the analysis is compared as a common prefix and suffix around the edit: a record entirely before the edit must be
/// equal, a record entirely after it must be equal once its offsets are moved by the edit's change in length and its line numbers by
/// the change in line count, and every other record — on either side — makes every line it covers dirty. A record that covers the
/// edit is never "before" or "after", so it is always dirty, and a field a relocation does not move (an index into another array, a
/// number) only compares equal when it really is: the comparison can only fail towards more dirty lines. Anything it cannot decide
/// gives nil, and the editor styles everything.
public struct StyleChange: Equatable, Sendable {
    /// Lines of the new analysis that must be restyled, sorted.
    public let dirtyLines: IndexSet
    /// The old line holding the edit's start (also its new line: lines before the edit do not move).
    public let firstLine: Int
    /// The old and new lines holding the edit's end.
    public let lastOldLine: Int
    public let lastNewLine: Int

    /// The new line of an old line outside the edit, nil for a line the edit rewrote.
    public func newLine(forOld line: Int) -> Int? {
        if line < firstLine { return line }
        if line > lastOldLine { return line + lastNewLine - lastOldLine }
        return nil
    }

    /// The new lines covering old lines `lines` (the edit's own new lines for any part of it the edit rewrote).
    public func newLines(forOld lines: ClosedRange<Int>) -> ClosedRange<Int> {
        let lo = newLine(forOld: lines.lowerBound) ?? firstLine
        let hi = newLine(forOld: lines.upperBound) ?? lastNewLine
        return min(lo, hi)...max(lo, hi)
    }

    /// Beyond this share of the document's lines a full restyle is about as cheap, and nil is returned.
    public static let maxDirtyShare = 0.25

    /// The lines of `new` that can look different from `old` after `edit` (the single replacement turning the old text into the new
    /// one, `TextDiff.replacement`), given the markers `oldHidden` that were hidden when `old` was last applied and the `selection`
    /// now. Nil when it cannot be proven local.
    public static func between(_ old: MarkdownAnalysis, _ new: MarkdownAnalysis, edit: TextEdit, oldHidden: Set<Int>,
                               selection: NSRange) -> StyleChange? {
        let start = edit.range.location, oldEnd = NSMaxRange(edit.range)
        let delta = edit.replacement.utf16.count - edit.range.length
        // (`footnotes.numberForKey` is not compared: the styler reads a note's or a reference's number from the record itself.)
        guard !old.lines.isEmpty, !new.lines.isEmpty, oldEnd <= old.length, new.length == old.length + delta else { return nil }
        let firstLine = old.lineIndex(at: start)
        let lastOld = old.lineIndex(at: oldEnd), lastNew = new.lineIndex(at: start + edit.replacement.utf16.count)
        guard new.lineIndex(at: start) == firstLine, old.lines.count - lastOld == new.lines.count - lastNew else { return nil }
        let lineDelta = lastNew - lastOld
        let before = Relocation(offset: { $0 <= start ? $0 : nil }, line: { $0 <= firstLine ? $0 : nil }, whole: (old.length, new.length))
        let after = Relocation(offset: { $0 >= oldEnd ? $0 + delta : nil }, line: { $0 >= lastOld ? $0 + lineDelta : nil }, whole: (old.length, new.length))
        let beforeNew = Relocation(offset: { $0 <= start ? $0 : nil }, line: { $0 <= firstLine ? $0 : nil }, whole: (new.length, new.length))
        let change = StyleChange(dirtyLines: [], firstLine: firstLine, lastOldLine: lastOld, lastNewLine: lastNew)

        var dirty = IndexSet(integersIn: max(0, firstLine - 1)...min(new.lines.count - 1, lastNew + 1))
        let newEnd = start + edit.replacement.utf16.count
        let afterNew = Relocation(offset: { $0 >= newEnd ? $0 : nil }, line: { $0 >= lastNew ? $0 : nil }, whole: (new.length, new.length))
        var cx = Comparison(old: old, new: new, before: before, after: after, beforeNew: beforeNew, afterNew: afterNew, change: change)
        // Which compares decide a look on their own (each one dropped in turn against `IncrementalRestyleTests` and `StyleChangeTests`,
        // 2026-11-27): `lines`, `spans`, `footnotes.notes` and `footnotes.references` do. Every other array is covered twice: the
        // analyzer writes each of its records together with a span, a marker or a line field over the same lines, from the same text,
        // so whenever the record is dirty that one is too. They are compared all the same, because the comparison can only fail
        // towards more dirty lines and a later analyzer change could take the cover away. The note on each line says what covers it.
        cx.compare(old.lines, new.lines, into: &dirty)
        cx.compare(old.spans, new.spans, into: &dirty)
        // Every marker comes with a span, a line kind or a record over its lines (fences: the `.codeBlock` span; headings: the line's
        // kind; `>`: the `.quote` span; emphasis, links, images, inline HTML, sub/superscripts, highlights, formulas: a span over the
        // pair; emoji: `emoji`; footnote tokens: `footnotes`), and its hidden state is compared below from `markers`' pairs. Lines
        // only this compare dirties come from the order: a footnote definition typed above them adds markers to the analyzer's write
        // order ahead of theirs, so a run of unchanged markers falls between the matched prefix and suffix (more lines, same look).
        let markers = cx.compare(old.markers, new.markers, into: &dirty)
        cx.compare(old.links, new.links, into: &dirty)                   // (the styler never reads `links`; the `.link` span and markers)
        cx.compare(old.images, new.images, into: &dirty)                 // (never read by the styler; the `.image` span and markers)
        cx.compare(old.taskBoxes, new.taskBoxes, into: &dirty)           // (`checked` and the prefix: the `.task` span and the prefix marker)
        cx.compare(old.mermaid, new.mermaid, into: &dirty)               // (its range is the `.codeBlock` span's; the card is preview state)
        cx.compare(old.tables, new.tables, into: &dirty)                 // (each line's table kind and the row spans; grids are preview state)
        cx.compare(old.headings, new.headings, into: &dirty)             // (never read by the styler; the line's heading kind and marker)
        cx.compare(old.imageBlocks, new.imageBlocks, into: &dirty)       // (its line's `.image` span; the card is preview state)
        cx.compare(old.htmlBlocks, new.htmlBlocks, into: &dirty)         // (the `.html` span and line kind over the same lines)
        // A code block's range is its `.codeBlock` span's range (both are the same `whole` in `MarkdownAnalyzer.codeBlock`), and its
        // language, code and line starts come from the text of those lines (`testRenamingAFencesLanguageRecoloursTheWholeBlock`).
        cx.compare(old.codeBlocks, new.codeBlocks, into: &dirty)
        cx.compare(old.callouts, new.callouts, into: &dirty)             // (the kind and bar: the `.quote` span over the same quote)
        // `foldRegions` are not compared here: a heading's region runs to the next heading, so nearly every edit changes one, and the
        // styler reads them only through the editor's `PreviewState.setFolds` (which headers show a chevron, which lines a fold hides),
        // which the editor compares itself.
        cx.compare(old.math, new.math, into: &dirty)                     // (the `.math` span or marker over each formula; cards: preview)
        // A note's and a reference's number is drawn from the record, so a renumbering (a first reference added or removed far above)
        // changes no span, marker or line field there: only these two see it (`StyleChangeTests.testANewFirstReference…`, `…Renumbers…`).
        cx.compare(old.footnotes.notes, new.footnotes.notes, into: &dirty)
        cx.compare(old.footnotes.references, new.footnotes.references, into: &dirty)
        cx.compare(old.footnotes.unusedDefinitions, new.footnotes.unusedDefinitions, into: &dirty)        // (its `.footnote | .dim` span)
        cx.compare(old.footnotes.duplicateDefinitions, new.footnotes.duplicateDefinitions, into: &dirty)  // (its `.footnote | .dim` span)
        cx.compare(old.tocBlocks, new.tocBlocks, into: &dirty)           // (the line itself; the card and its room are preview state)
        cx.compare(old.emoji, new.emoji, into: &dirty)                   // (a marker of the same range, from the same shortcode)
        cx.compare(old.definitionLists, new.definitionLists, into: &dirty)  // (each line's `definition` role and the `: ` markers)
        cx.compare(old.dataTables, new.dataTables, into: &dirty)         // (its range is the `.codeBlock` span's; the card is preview state)

        // The selection: a marker kept on both sides whose hidden state differs restyles its line (one dropped or added already does).
        func hiddenNow(_ i: Int) -> Bool { !MarkdownAnalysis.isRevealed(new.markers[i].reveal, by: selection) }
        for (oi, ni) in markers where oldHidden.contains(oi) != hiddenNow(ni) {
            dirty.insert(integersIn: cx.newSpan(new.markers[ni]))
        }
        guard Double(dirty.count) <= Double(new.lines.count) * maxDirtyShare || dirty.count <= 8 else { return nil }
        return StyleChange(dirtyLines: dirty, firstLine: firstLine, lastOldLine: lastOld, lastNewLine: lastNew)
    }

    /// The stored properties `between` decides on (`MarkdownAnalysis` and `FootnoteTable`), for the test that fails when a new one is
    /// added without being compared.
    public static let comparedProperties: Set<String> = [
        "length", "spans", "markers", "lines", "links", "images", "taskBoxes", "mermaid", "tables", "headings", "imageBlocks",
        "htmlBlocks", "codeBlocks", "callouts", "foldRegions", "math", "footnotes", "tocBlocks", "emoji", "definitionLists", "dataTables",
    ]
    public static let comparedFootnoteProperties: Set<String> = ["notes", "references", "unusedDefinitions", "duplicateDefinitions", "numberForKey"]
}

/// Moves a record's offsets and line numbers, or refuses (nil) when one of them is not on the side of the edit it is for.
struct Relocation {
    let offset: (Int) -> Int?
    let line: (Int) -> Int?
    /// The whole text on the side a record comes from and on the side it is moved to: a marker that is always shown (in a table, as
    /// source) has the whole document as its reveal range, which is the whole document on the other side too.
    var whole: (from: Int, to: Int) = (-1, -1)

    func reveal(_ r: NSRange) -> NSRange? {
        if r.location == 0, r.length == whole.from { return NSRange(location: 0, length: whole.to) }
        return range(r)
    }

    func range(_ r: NSRange) -> NSRange? {
        guard let a = offset(r.location), let b = offset(NSMaxRange(r)) else { return nil }
        return NSRange(location: a, length: b - a)
    }
    /// `.some(nil)` for no range, nil when the range is refused.
    func range(_ r: NSRange?) -> NSRange?? {
        guard let r else { return .some(nil) }
        return range(r).map { .some($0) }
    }
    func ranges(_ rs: [NSRange]) -> [NSRange]? {
        var out: [NSRange] = []
        out.reserveCapacity(rs.count)
        for r in rs { guard let m = range(r) else { return nil }; out.append(m) }
        return out
    }
    func lines(_ r: ClosedRange<Int>) -> ClosedRange<Int>? {
        guard let a = line(r.lowerBound), let b = line(r.upperBound) else { return nil }
        return a...b
    }
}

/// A record of the analysis that `StyleChange` can move across an edit.
protocol Relocatable: Equatable {
    func relocated(_ m: Relocation) -> Self?
    /// The offsets it covers (every range it holds lies inside); nil for a record known only by its lines.
    var extent: NSRange? { get }
    /// Line numbers it holds, if any.
    var lineFields: ClosedRange<Int>? { get }
}

extension Relocatable { var lineFields: ClosedRange<Int>? { nil } }

private struct Comparison {
    let old: MarkdownAnalysis, new: MarkdownAnalysis
    let before: Relocation, after: Relocation, beforeNew: Relocation, afterNew: Relocation
    let change: StyleChange

    func span(_ r: NSRange?, lines: ClosedRange<Int>?, in a: MarkdownAnalysis) -> ClosedRange<Int> {
        var lo = Int.max, hi = Int.min
        if let r { lo = a.lineIndex(at: r.location); hi = a.lineIndex(at: max(r.location, NSMaxRange(r) - 1)) }
        if let l = lines { lo = min(lo, l.lowerBound); hi = max(hi, l.upperBound) }
        if lo > hi { return 0...(a.lines.count - 1) }             // (a record with neither: everything, never the case)
        let last = a.lines.count - 1
        return min(max(0, lo), last)...min(max(0, hi), last)
    }
    func newSpan<T: Relocatable>(_ x: T) -> ClosedRange<Int> { span(x.extent, lines: x.lineFields, in: new) }

    /// The records entirely before the edit must be the same on both sides, and the records entirely after it the same once moved;
    /// each side is compared in the order the analyzer wrote it (spans and markers are not in document order, so the two groups are
    /// picked out first), and a run that differs makes the lines of its records dirty — the old ones' mapped to the new lines — like
    /// every record that is on neither side of the edit. Returns the pairs of indices matched (old, new).
    @discardableResult
    mutating func compare<T: Relocatable>(_ a: [T], _ b: [T], into dirty: inout IndexSet) -> [(old: Int, new: Int)] {
        var oldBefore: [(Int, T)] = [], oldAfter: [(Int, T)] = [], newBefore: [Int] = [], newAfter: [Int] = []
        for (i, x) in a.enumerated() {
            if let kept = x.relocated(before) { oldBefore.append((i, kept)) }
            else if let moved = x.relocated(after) { oldAfter.append((i, moved)) }
            else { dirty.insert(integersIn: change.newLines(forOld: span(x.extent, lines: x.lineFields, in: old))) }
        }
        for (i, x) in b.enumerated() {
            if x.relocated(beforeNew) != nil { newBefore.append(i) }
            else if x.relocated(afterNew) != nil { newAfter.append(i) }
            else { dirty.insert(integersIn: newSpan(x)) }
        }
        var pairs: [(old: Int, new: Int)] = []
        pairs.reserveCapacity(min(a.count, b.count))
        match(oldBefore.count, newBefore.count, same: { oldBefore[$0].1 == b[newBefore[$1]] },
              pair: { pairs.append((oldBefore[$0].0, newBefore[$1])) },
              oldDirty: { dirty.insert(integersIn: newSpan(oldBefore[$0].1)) },
              newDirty: { dirty.insert(integersIn: newSpan(b[newBefore[$0]])) })
        match(oldAfter.count, newAfter.count, same: { oldAfter[$0].1 == b[newAfter[$1]] },
              pair: { pairs.append((oldAfter[$0].0, newAfter[$1])) },
              oldDirty: { dirty.insert(integersIn: newSpan(oldAfter[$0].1)) },
              newDirty: { dirty.insert(integersIn: newSpan(b[newAfter[$0]])) })
        return pairs
    }

    /// Common prefix and suffix of two sequences of `n` and `m` records; what is left between them on either side is dirty.
    private func match(_ n: Int, _ m: Int, same: (Int, Int) -> Bool, pair: (Int, Int) -> Void, oldDirty: (Int) -> Void, newDirty: (Int) -> Void) {
        var p = 0
        while p < min(n, m), same(p, p) { pair(p, p); p += 1 }
        var s = 0
        while s < min(n, m) - p, same(n - 1 - s, m - 1 - s) { pair(n - 1 - s, m - 1 - s); s += 1 }
        for i in p..<(n - s) { oldDirty(i) }
        for j in p..<(m - s) { newDirty(j) }
    }
}

// MARK: - The records

extension LineStyle: Relocatable {
    func relocated(_ m: Relocation) -> LineStyle? {
        guard let r = m.range(range), let e = m.offset(contentEnd) else { return nil }
        var c = self; c.range = r; c.contentEnd = e; return c
    }
    var extent: NSRange? { range }
}

extension FormatSpan: Relocatable {
    func relocated(_ m: Relocation) -> FormatSpan? { m.range(range).map { FormatSpan(range: $0, flags: flags) } }
    var extent: NSRange? { range }
}

extension Marker: Relocatable {
    func relocated(_ m: Relocation) -> Marker? {
        guard let r = m.range(range), let v = m.reveal(reveal) else { return nil }
        var c = self; c.range = r; c.reveal = v; return c
    }
    var extent: NSRange? { range }
}

extension LinkSpan: Relocatable {
    func relocated(_ m: Relocation) -> LinkSpan? {
        guard let r = m.range(range), let t = m.range(textRange) else { return nil }
        var c = self; c.range = r; c.textRange = t; return c
    }
    var extent: NSRange? { NSUnionRange(range, textRange) }
}

extension ImageSpan: Relocatable {
    func relocated(_ m: Relocation) -> ImageSpan? { m.range(range).map { var c = self; c.range = $0; return c } }
    var extent: NSRange? { range }
}

extension TaskBox: Relocatable {
    func relocated(_ m: Relocation) -> TaskBox? {
        guard let r = m.range(range), let p = m.range(prefix) else { return nil }
        var c = self; c.range = r; c.prefix = p; return c
    }
    var extent: NSRange? { prefix.map { NSUnionRange($0, range) } ?? range }
}

extension MermaidBlock: Relocatable {
    func relocated(_ m: Relocation) -> MermaidBlock? {
        guard let r = m.range(range), let l = m.lines(firstLine...lastLine) else { return nil }
        var c = self; c.range = r; c.firstLine = l.lowerBound; c.lastLine = l.upperBound; return c
    }
    var extent: NSRange? { range }
    var lineFields: ClosedRange<Int>? { firstLine...lastLine }
}

extension TableBlock: Relocatable {
    func relocated(_ m: Relocation) -> TableBlock? {
        guard let r = m.range(range), let l = m.lines(firstLine...lastLine) else { return nil }
        var cells: [[NSRange]] = []
        cells.reserveCapacity(cellRanges.count)
        for row in cellRanges { guard let moved = m.ranges(row) else { return nil }; cells.append(moved) }
        var c = self; c.range = r; c.firstLine = l.lowerBound; c.lastLine = l.upperBound; c.cellRanges = cells; return c
    }
    var extent: NSRange? { range }
    var lineFields: ClosedRange<Int>? { firstLine...lastLine }
}

extension HeadingInfo: Relocatable {
    func relocated(_ m: Relocation) -> HeadingInfo? { m.range(range).map { var c = self; c.range = $0; return c } }
    var extent: NSRange? { range }
}

extension ImageBlock: Relocatable {
    func relocated(_ m: Relocation) -> ImageBlock? {
        guard let r = m.range(range), let l = m.line(line) else { return nil }
        var c = self; c.range = r; c.line = l; return c
    }
    var extent: NSRange? { range }
    var lineFields: ClosedRange<Int>? { line...line }
}

extension RawHTMLBlock: Relocatable {
    func relocated(_ m: Relocation) -> RawHTMLBlock? {
        guard let r = m.range(range), let l = m.lines(firstLine...lastLine) else { return nil }
        var c = self; c.range = r; c.firstLine = l.lowerBound; c.lastLine = l.upperBound; return c
    }
    var extent: NSRange? { range }
    var lineFields: ClosedRange<Int>? { firstLine...lastLine }
}

extension CodeBlockInfo: Relocatable {
    func relocated(_ m: Relocation) -> CodeBlockInfo? {
        guard let r = m.range(range), let l = m.lines(firstLine...lastLine) else { return nil }
        var c = self; c.range = r; c.firstLine = l.lowerBound; c.lastLine = l.upperBound
        if let starts = lineStarts {
            var moved: [Int] = []
            moved.reserveCapacity(starts.count)
            for s in starts { guard let o = m.offset(s) else { return nil }; moved.append(o) }
            c.lineStarts = moved
        }
        return c
    }
    var extent: NSRange? { range }
    var lineFields: ClosedRange<Int>? { firstLine...lastLine }
}

extension CalloutInfo: Relocatable {
    func relocated(_ m: Relocation) -> CalloutInfo? {
        guard let r = m.range(range), let l = m.lines(firstLine...lastLine), let ml = m.line(markerLine),
              let mr = m.range(markerRange), let t = m.range(titleRange) else { return nil }
        var c = self; c.range = r; c.firstLine = l.lowerBound; c.lastLine = l.upperBound; c.markerLine = ml; c.markerRange = mr; c.titleRange = t
        return c
    }
    var extent: NSRange? { range }
    var lineFields: ClosedRange<Int>? { firstLine...lastLine }
}

extension MathInfo: Relocatable {
    func relocated(_ m: Relocation) -> MathInfo? {
        guard let r = m.range(range), let s = m.range(sourceRange), let l = m.lines(firstLine...lastLine) else { return nil }
        var c = self; c.range = r; c.sourceRange = s; c.firstLine = l.lowerBound; c.lastLine = l.upperBound; return c
    }
    var extent: NSRange? { NSUnionRange(range, sourceRange) }
    var lineFields: ClosedRange<Int>? { firstLine...lastLine }
}

extension FootnoteDefinition: Relocatable {
    func relocated(_ m: Relocation) -> FootnoteDefinition? {
        guard let r = m.range(range), let t = m.range(tokenRange), let lr = m.range(labelRange), let b = m.range(bodyRange),
              let f = m.range(firstLineRange), let l = m.lines(firstLine...max(firstLine, lastLine)) else { return nil }
        var map: [Footnotes.BodyLine] = []
        map.reserveCapacity(lineMap.count)
        for line in lineMap { guard let d = m.offset(line.docStart) else { return nil }; var x = line; x.docStart = d; map.append(x) }
        var c = self; c.range = r; c.tokenRange = t; c.labelRange = lr; c.bodyRange = b; c.firstLineRange = f; c.lineMap = map
        c.firstLine = l.lowerBound; c.lastLine = lastLine < firstLine ? lastLine : l.upperBound
        return c
    }
    var extent: NSRange? { [tokenRange, labelRange, bodyRange, firstLineRange].reduce(range) { NSUnionRange($0, $1) } }
    var lineFields: ClosedRange<Int>? { firstLine...max(firstLine, lastLine) }
}

extension FootnoteNote: Relocatable {
    func relocated(_ m: Relocation) -> FootnoteNote? { definition.relocated(m).map { var c = self; c.definition = $0; return c } }
    var extent: NSRange? { definition.extent }
    var lineFields: ClosedRange<Int>? { definition.lineFields }
}

extension FootnoteReference: Relocatable {
    func relocated(_ m: Relocation) -> FootnoteReference? {
        guard let r = m.range(range), let l = m.range(labelRange) else { return nil }
        var c = self; c.range = r; c.labelRange = l; return c
    }
    var extent: NSRange? { NSUnionRange(range, labelRange) }
}

extension TOCBlock: Relocatable {
    func relocated(_ m: Relocation) -> TOCBlock? {
        guard let r = m.range(range), let l = m.line(line) else { return nil }
        var c = self; c.range = r; c.line = l; return c
    }
    var extent: NSRange? { range }
    var lineFields: ClosedRange<Int>? { line...line }
}

extension EmojiSpan: Relocatable {
    func relocated(_ m: Relocation) -> EmojiSpan? { m.range(range).map { var c = self; c.range = $0; return c } }
    var extent: NSRange? { range }
}

extension DefinitionListInfo: Relocatable {
    func relocated(_ m: Relocation) -> DefinitionListInfo? {
        var c = self
        var terms: [ClosedRange<Int>] = [], definitions: [ClosedRange<Int>] = []
        for t in self.terms { guard let x = m.lines(t) else { return nil }; terms.append(x) }
        for d in self.definitions { guard let x = m.lines(d) else { return nil }; definitions.append(x) }
        guard let markers = m.ranges(self.markers) else { return nil }
        c.terms = terms; c.definitions = definitions; c.markers = markers
        return c
    }
    var extent: NSRange? { markers.first.map { first in markers.dropFirst().reduce(first) { NSUnionRange($0, $1) } } }
    var lineFields: ClosedRange<Int>? {
        let all = terms + definitions
        guard let lo = all.map(\.lowerBound).min(), let hi = all.map(\.upperBound).max() else { return nil }
        return lo...hi
    }
}

extension DataTableBlock: Relocatable {
    func relocated(_ m: Relocation) -> DataTableBlock? {
        guard let r = m.range(range), let l = m.lines(firstLine...lastLine) else { return nil }
        var c = self; c.range = r; c.firstLine = l.lowerBound; c.lastLine = l.upperBound; return c
    }
    var extent: NSRange? { range }
    var lineFields: ClosedRange<Int>? { firstLine...lastLine }
}
