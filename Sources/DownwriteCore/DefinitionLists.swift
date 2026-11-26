import Foundation
import Markdown

/// What a line is to a definition list (D3): the editor sets a term in bold and indents a definition.
public enum DefinitionRole: Equatable, Sendable {
    case none, term, definition
}

/// One paragraph that is a definition list, in the document's coordinates.
public struct DefinitionListInfo: Equatable, Sendable {
    /// The source lines of each term, in order (a term can run over two lines when an inline element spans the break).
    public var terms: [ClosedRange<Int>]
    /// The source lines of each definition, from its marker line to the line before the next term or definition.
    public var definitions: [ClosedRange<Int>]
    /// Each definition's marker: the `:` and the whitespace after it. This is what hides.
    public var markers: [NSRange]
}

/// What the recogniser found in a paragraph (offsets and lines in the text it was given). `items` are the terms and definitions in order,
/// each as the range of the paragraph's inline children it holds (the break before it excluded).
struct DefinitionListMatch: Equatable {
    struct Item: Equatable {
        var isTerm: Bool
        var children: Range<Int>
        var lines: ClosedRange<Int>
        /// The `:` and its whitespace, for a definition.
        var marker: NSRange?
    }
    var items: [Item]
}

/// The one rule for "is this paragraph a definition list" (D1, D2, D5), used by the analyzer (the editor) and the renderer (the export), so
/// the two agree on what a definition list is. cmark does the block structure; this reads the paragraph's direct children for the line
/// breaks and the source line for the marker's characters, because a `Text` on an indented continuation line is reported from column 1
/// and `\:` arrives as a plain `:` (plan D3, D7).
enum DefinitionListSyntax {
    private static let colon: UInt16 = 58, greater: UInt16 = 62, space: UInt16 = 32, tab: UInt16 = 9

    /// The definition list `paragraph` is, or nil. `src` must be the text the paragraph was parsed from.
    ///
    /// - The paragraph is not the first paragraph of a callout (its first line is the `[!TYPE]` marker).
    /// - A definition line starts at a line break that is a direct child of the paragraph and is followed by a `Text` that starts with `:`
    ///   and a space or tab. In the source line, past the quote prefixes, the `:` is indented at most three columns beyond where the
    ///   paragraph's first line starts, and one to four spaces or one tab follow it, then text.
    /// - Every line of the paragraph that reads as a definition line is one (so an emphasis or link spanning the break means "plain").
    /// - The first line is a term (it is not itself such a marker), and there is at least one definition.
    static func match(_ paragraph: Paragraph, in src: SourceText) -> DefinitionListMatch? {
        guard let range = paragraph.range, range.lowerBound.line >= 1 else { return nil }
        let firstLine = range.lowerBound.line - 1
        guard firstLine < src.lineCount else { return nil }
        var lastLine = range.upperBound.line - 1
        if range.upperBound.column == 1, lastLine > firstLine { lastLine -= 1 }
        lastLine = min(max(lastLine, firstLine), src.lineCount - 1)
        let start = src.offset(line: range.lowerBound.line, column: range.lowerBound.column)
        // The first line's own indentation past its quote prefixes: where the list item's or the quote's content starts.
        let base = start - afterQuotePrefixes(line: firstLine, in: src)
        // A definition needs a marker line after the first: read the source lines before touching the paragraph's children (building
        // them is most of the cost, and nearly every paragraph has no such line). Every marker found below is one of these lines.
        guard lastLine > firstLine, ((firstLine + 1)...lastLine).contains(where: { marker(atLine: $0, base: base, in: src) != nil }) else { return nil }
        if let quote = paragraph.parent as? BlockQuote, paragraph.indexInParent == 0, CalloutSyntax.match(quote, in: src) != nil { return nil }
        guard paragraph.childCount > 1 else { return nil }
        if marker(atLine: firstLine, from: start, in: src) != nil { return nil }

        let kids = Array(paragraph.children)

        // Segments start at the paragraph and after each direct break.
        var segments: [(children: Range<Int>, line: Int, marker: NSRange?)] = []
        var segStart = 0, segLine = firstLine
        func close(_ end: Int) {
            guard end > segStart else { return }
            var m: NSRange?
            if !segments.isEmpty || segStart > 0, let text = kids[segStart] as? Text, startsWithMarker(text.string) {
                m = marker(atLine: segLine, base: base, in: src)
            }
            segments.append((segStart..<end, segLine, m))
        }
        for (i, kid) in kids.enumerated() where kid is SoftBreak || kid is LineBreak {
            close(i)
            segStart = i + 1
            if segStart < kids.count, let r = kids[segStart].range, r.lowerBound.line >= 1 {
                segLine = min(max(r.lowerBound.line - 1, segLine + 1), lastLine)
            } else {
                segLine = min(segLine + 1, lastLine)
            }
        }
        close(kids.count)
        guard segments.count > 1, segments[0].marker == nil, segments.contains(where: { $0.marker != nil }) else { return nil }
        // Every line that reads as a definition must be one: a marker line inside an inline element that spans the break (`: *em` /
        // `: x*`) means the paragraph is no definition list at all.
        let markerLines = Set(segments.filter { $0.marker != nil }.map(\.line))
        if lastLine > firstLine {
            for l in (firstLine + 1)...lastLine where !markerLines.contains(l) && marker(atLine: l, base: base, in: src) != nil { return nil }
        }

        // Before the first marker every segment is a term; after it a marker starts a definition and anything else continues one.
        var items: [DefinitionListMatch.Item] = []
        var seenDefinition = false
        for s in segments {
            if s.marker != nil {
                seenDefinition = true
                items.append(.init(isTerm: false, children: s.children, lines: s.line...s.line, marker: s.marker))
            } else if seenDefinition, let last = items.last {
                items[items.count - 1].children = last.children.lowerBound..<s.children.upperBound
            } else {
                items.append(.init(isTerm: true, children: s.children, lines: s.line...s.line, marker: nil))
            }
        }
        // Each item runs to the line before the next one, the last to the paragraph's last line.
        for i in items.indices {
            let end = i + 1 < items.count ? items[i + 1].lines.lowerBound - 1 : lastLine
            items[i].lines = items[i].lines.lowerBound...max(items[i].lines.lowerBound, end)
        }
        return DefinitionListMatch(items: items)
    }

    private static func startsWithMarker(_ s: String) -> Bool {
        var it = s.unicodeScalars.makeIterator()
        guard it.next() == ":", let next = it.next() else { return false }
        return next == " " || next == "\t"
    }

    /// The offset just past the line's `>` prefixes (up to three spaces before each `>`, one optional space after), as `quoteMarkers` reads
    /// them.
    private static func afterQuotePrefixes(line: Int, in src: SourceText) -> Int {
        var p = src.lineStarts[line]
        let end = src.lineContentEnds[line]
        while true {
            var q = p, spaces = 0
            while q < end, src.units[q] == space, spaces < 3 { q += 1; spaces += 1 }
            guard q < end, src.units[q] == greater else { return p }
            q += 1
            if q < end, src.units[q] == space { q += 1 }
            p = q
        }
    }

    /// The marker on `line`, measured against the paragraph's first-line indentation `base`.
    private static func marker(atLine line: Int, base: Int, in src: SourceText) -> NSRange? {
        let prefix = afterQuotePrefixes(line: line, in: src)
        let end = src.lineContentEnds[line]
        var p = prefix
        while p < end, src.isSpaceOrTab(p) { p += 1 }
        guard p - prefix - base <= 3 else { return nil }
        return marker(atLine: line, from: p, in: src)
    }

    /// A marker starting exactly at `p`: `:`, then one to four spaces or one tab, then something that is not blank.
    private static func marker(atLine line: Int, from p: Int, in src: SourceText) -> NSRange? {
        let end = src.lineContentEnds[line]
        guard p < end, src.units[p] == colon else { return nil }
        var q = p + 1
        if q < end, src.units[q] == tab {
            q += 1
        } else {
            while q < end, src.units[q] == space, q - p - 1 < 5 { q += 1 }
            guard q - p - 1 >= 1, q - p - 1 <= 4 else { return nil }
        }
        guard q < end, !src.isSpaceOrTab(q) else { return nil }
        return NSRange(location: p, length: q - p)
    }
}
