import Foundation
import Markdown

/// Where an inline node really is. cmark counts an inline position from the start of its paragraph's (or heading's) content: the
/// paragraph's start column plus the UTF-8 offset from the start of the *logical* line it is on (a line break counting one byte), and
/// a line number that only a soft break or a two-space hard break moves on. A line's content is the line without the container
/// prefixes it matched (quote markers, list indentation) and, unless it is a lazy continuation, without its leading blanks. So the
/// source position differs from cmark's when a continuation line's prefix is not as wide as the first line's (a lazy `> a` / `b`,
/// extra indentation, a tab), after a backslash hard break (`a\` + newline: cmark goes on counting on the line before, and every later
/// line number of the paragraph is one short), and at the end of an inline node that runs over a line break (reported on the node's
/// first line, with the column on its last). This puts such positions back on the characters they mean. Block nodes' positions are
/// cmark's own.
enum InlinePositions {
    /// The UTF-16 range of `node` in `source` (the text its tree was parsed from), or nil when cmark reports none.
    static func range(of node: Markup, in source: SourceText) -> NSRange? {
        guard let r = node.range else { return nil }
        guard node is InlineMarkup, var block = block(of: node) else { return plain(r, source) }
        // A table cell's positions run on from the table's start, the way a paragraph's do from its own: cmark starts a table on a text
        // line directly above its header, reports the header there and every row's columns from that line's indentation.
        let inTable = block is Table.Cell
        if inTable, let table = block.parent?.parent, table is Table || table.parent is Table {
            block = table is Table ? table : table.parent!
        }
        guard let b = block.range, b.lowerBound.line >= 1, b.upperBound.line <= source.lineCount, r.lowerBound.line >= b.lowerBound.line else {
            return plain(r, source)
        }
        let layout = Layout(block: block, start: b.lowerBound, lastLine: max(b.lowerBound.line, b.upperBound.line) - 1, source: source,
                            hardBreaks: !inTable)
        let startLine = layout.physicalLine(reported: r.lowerBound.line)
        let s = layout.offset(onPhysicalLine: startLine, column: r.lowerBound.column)
        // cmark ends an inline node that holds line breaks on the line it starts on: its real last line is that many lines further.
        let breaks = breakCount(node)
        let endLine = breaks > 0 && r.upperBound.line == r.lowerBound.line ? startLine + breaks : layout.physicalLine(reported: r.upperBound.line)
        var e = layout.offset(onPhysicalLine: min(endLine, layout.lastLine), column: r.upperBound.column)
        if node is InlineCode, let end = codeSpanEnd(from: s, in: source) { e = end }
        if let h = node as? InlineHTML, !h.rawHTML.contains("\n") { e = min(source.length, s + h.rawHTML.utf16.count) }
        guard s >= 0, e <= source.length, e >= s else { return plain(r, source) }
        return NSRange(location: s, length: e - s)
    }

    /// The UTF-16 offset of `location`, a position of `node`: the start of its range if it is the node's start, else the end.
    static func offset(_ location: SourceLocation, of node: Markup, in source: SourceText) -> Int {
        guard let r = node.range, let range = range(of: node, in: source) else { return source.offset(line: location.line, column: location.column) }
        return location == r.lowerBound ? range.location : NSMaxRange(range)
    }

    private static func plain(_ r: SourceRange, _ source: SourceText) -> NSRange? {
        let s = source.offset(line: r.lowerBound.line, column: r.lowerBound.column)
        let e = source.offset(line: r.upperBound.line, column: r.upperBound.column)
        guard s >= 0, e <= source.length, e >= s else { return nil }
        return NSRange(location: s, length: e - s)
    }

    /// How a block's lines lie in the source.
    private struct Layout {
        let source: SourceText
        let containers: [Container]
        let firstLine: Int          // 0-based
        let lastLine: Int           // 0-based
        let startColumn: Int        // cmark's column of the block's first character
        let startOffset: Int

        /// Whether a line can end in a backslash hard break (not in a table, where a row is one line).
        let hardBreaks: Bool

        init(block: Markup, start: SourceLocation, lastLine: Int, source: SourceText, hardBreaks: Bool) {
            self.source = source
            self.hardBreaks = hardBreaks
            containers = InlinePositions.containers(of: block, in: source)
            firstLine = start.line - 1
            self.lastLine = min(max(lastLine, firstLine), source.lineCount - 1)
            startColumn = start.column
            startOffset = source.offset(line: start.line, column: start.column)
        }

        /// Whether physical line `li` ends in a backslash hard break: an odd number of backslashes, and not the block's last line.
        func endsInBackslashBreak(_ li: Int) -> Bool {
            guard hardBreaks, li < lastLine else { return false }
            var p = source.lineContentEnds[li], n = 0
            while p > source.lineStarts[li], source.units[p - 1] == 92 { p -= 1; n += 1 }
            return n % 2 == 1
        }

        /// The physical line (0-based) where cmark's reported line `reported` (1-based) starts.
        func physicalLine(reported: Int) -> Int {
            var li = firstLine, logical = firstLine + 1
            while logical < reported, li < lastLine {
                if !endsInBackslashBreak(li) { logical += 1 }
                li += 1
            }
            return li
        }

        /// The offset of cmark's `column` for a position on physical line `li`: counted from the start of the logical line `li` is part of.
        func offset(onPhysicalLine li0: Int, column: Int) -> Int {
            var li = li0
            while li > firstLine, endsInBackslashBreak(li - 1) { li -= 1 }
            var p = li == firstLine ? startOffset : InlinePositions.contentStart(li, containers, source)
            var remaining = max(0, column - startColumn)
            while true {
                let length = InlinePositions.utf8Length(source, from: p, to: source.lineContentEnds[li])
                if remaining <= length { return source.offset(from: p, utf8: remaining) }
                remaining -= length + 1
                guard source.lineEnds[li] > source.lineContentEnds[li], li + 1 < source.lineCount else { return source.lineEnds[li] }
                if remaining < 0 { return source.lineContentEnds[li] }
                li += 1
                p = InlinePositions.contentStart(li, containers, source)
            }
        }
    }

    /// A link's (or image's, or inline attributes') opening syntax (`[`, `![`, `^[`, `<`), its text, and its closing syntax (`](dest)`,
    /// `][ref]`, `]`, `>`), in `source`, `r` being the node's range there. The text ends where the last child ends; when cmark gives
    /// that child no range, at the `]` that closes the opening bracket (escapes and code spans skipped).
    static func linkParts(of node: Markup, range r: NSRange, in source: SourceText) -> (head: NSRange, text: NSRange, tail: NSRange) {
        let u = source.units
        let end = NSMaxRange(r)
        var a = r.location
        if a < end, u[a] == 33 || u[a] == 94 { a += 1 }                // `![`, `^[`
        if a < end, u[a] == 91 || u[a] == 60 { a += 1 }                // `[`, `<`
        if let first = node.child(at: 0), !(first is SoftBreak || first is LineBreak), let fr = range(of: first, in: source),
           fr.location >= r.location, fr.location <= end {
            a = fr.location
        }
        var b: Int?
        if node.childCount > 0, let last = node.child(at: node.childCount - 1), let lr = range(of: last, in: source), NSMaxRange(lr) <= end, NSMaxRange(lr) >= a {
            b = NSMaxRange(lr)
        }
        if b == nil, node.childCount > 0 {
            if r.length > 0, u[r.location] == 60 {
                b = max(a, end - 1)                                   // `<…>`
            } else {
                var depth = 1, p = a
                while p < end {
                    let c = u[p]
                    if c == 92 { p += 2; continue }
                    if c == 96 {                                     // a code span: skip to its closing run
                        if let close = codeSpanEnd(from: p, in: source), close <= end { p = close; continue }
                    }
                    if c == 91 { depth += 1 }
                    if c == 93 { depth -= 1; if depth == 0 { b = p; break } }
                    p += 1
                }
            }
        }
        let textEnd = min(max(b ?? a, a), end)
        if node.childCount == 0 { a = min(a, end) }
        return (NSRange(location: r.location, length: a - r.location), NSRange(location: a, length: textEnd - a),
                NSRange(location: textEnd, length: end - textEnd))
    }

    /// The line breaks (soft and hard) inside an inline node.
    private static func breakCount(_ node: Markup) -> Int {
        node.children.reduce(0) { $0 + ($1 is SoftBreak || $1 is LineBreak ? 1 : breakCount($1)) }
    }

    /// The end of the code span that opens at `start`: after the next run of exactly as many backticks.
    private static func codeSpanEnd(from start: Int, in source: SourceText) -> Int? {
        let u = source.units
        var n = 0
        while start + n < u.count, u[start + n] == 96 { n += 1 }
        guard n > 0 else { return nil }
        var p = start + n
        while p < u.count {
            guard u[p] == 96 else { p += 1; continue }
            var m = 0
            while p + m < u.count, u[p + m] == 96 { m += 1 }
            if m == n { return p + m }
            p += m
        }
        return nil
    }

    /// The block (paragraph, heading, table cell) an inline node belongs to.
    private static func block(of node: Markup) -> Markup? {
        var p = node.parent
        while let n = p {
            if !(n is InlineMarkup) { return n }
            p = n.parent
        }
        return nil
    }

    /// What a line of `block` must start with to continue its containers, outermost first: a quote's `>`, or a list item's
    /// indentation up to its content's UTF-16 column (from the line start).
    fileprivate enum Container { case quote, item(column: Int) }

    fileprivate static func containers(of block: Markup, in source: SourceText) -> [Container] {
        var out: [Container] = []
        var p = block.parent
        while let n = p {
            if n is BlockQuote {
                out.append(.quote)
            } else if n is ListItem, let first = n.child(at: 0)?.range?.lowerBound, first.line >= 1, first.line <= source.lineCount {
                out.append(.item(column: source.offset(line: first.line, column: first.column) - source.lineStarts[first.line - 1]))
            }
            p = n.parent
        }
        return out.reversed()
    }

    /// Where a continuation line's content starts: after the container prefixes it has and, when it has all of them (it is not a lazy
    /// continuation), after its leading blanks.
    fileprivate static func contentStart(_ li: Int, _ containers: [Container], _ source: SourceText) -> Int {
        let start = source.lineStarts[li], end = source.lineContentEnds[li]
        var p = start
        var lazy = false
        for c in containers {
            switch c {
            case .quote:
                var q = p, spaces = 0
                while q < end, source.units[q] == 32, spaces < 3 { q += 1; spaces += 1 }
                guard q < end, source.units[q] == 62 else { lazy = true; break }
                p = q + 1
                if p < end, source.isSpaceOrTab(p) { p += 1 }
            case .item(let column):
                var q = p
                while q < end, q - start < column, source.isSpaceOrTab(q) { q += 1 }
                if q - start < column { lazy = true } else { p = q }    // an item that does not match takes nothing
            }
            if lazy { break }
        }
        if !lazy { while p < end, source.isSpaceOrTab(p) { p += 1 } }
        return p
    }

    fileprivate static func utf8Length(_ source: SourceText, from a: Int, to b: Int) -> Int {
        var n = 0
        var p = a
        while p < b {
            let u = source.units[p]
            if u < 0x80 { n += 1; p += 1 }
            else if u < 0x800 { n += 2; p += 1 }
            else if u >= 0xD800 && u < 0xDC00 { n += 4; p += 2 }
            else { n += 3; p += 1 }
        }
        return n
    }
}
