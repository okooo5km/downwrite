import Foundation
import Markdown

/// Where an inline node really is, for the sub/superscript recogniser (`SupSubSyntax`) only: ordinary inline styling in the editor
/// uses cmark's own positions (`MarkdownAnalyzer`'s `range(of:)`), which are wrong on some later lines of a paragraph; putting those
/// right everywhere is a separate change.
///
/// cmark counts an inline position from the start of its paragraph's (or heading's) content: the paragraph's start column plus the
/// UTF-8 offset from the start of the *logical* line it is on (a line break counting one byte), and a line number that a soft break,
/// a two-space hard break and a line break inside a code span or raw HTML move on, and a backslash hard break does not. A line's
/// content is the line without the container prefixes it matched (quote markers, list indentation measured in columns with tab stops
/// of 4) and, unless it is a lazy continuation, without its leading blanks. So the source position differs from cmark's when a
/// continuation line's prefix is not as wide as the first line's (a lazy `> a` / `b`, extra indentation, a tab), after a backslash
/// hard break (`a\` + newline: cmark goes on counting on the line before, and every later line number of the paragraph is one short),
/// at the end of an inline node that runs over a line break (reported on the node's first line, with the column on its last), and
/// in a table cell after an escaped pipe (`\|`, which cmark-gfm unescapes before parsing the cell). This puts such positions back on
/// the characters they mean. Block nodes' positions are cmark's own.
///
/// One instance serves one source text and keeps one `Layout` per block it was asked about, so a block's lines are measured once
/// however many of its nodes are looked up.
final class InlinePositions {
    let source: SourceText
    private var layouts: [BlockKey: Layout?] = [:]
    private var tildes: [BlockKey: Bool] = [:]

    init(_ source: SourceText) { self.source = source }

    /// The UTF-16 range of `node` in `source` (the text its tree was parsed from), or nil when cmark reports none. A one-off lookup:
    /// callers with more than one node keep an instance.
    static func range(of node: Markup, in source: SourceText) -> NSRange? { InlinePositions(source).range(of: node) }

    /// The UTF-16 range of `node` in `source`, or nil when cmark reports none.
    func range(of node: Markup) -> NSRange? {
        guard node is InlineMarkup, let (block, inTable) = Self.block(of: node) else { return node.range.flatMap(plain) }
        // A paragraph without a position (text cmark-gfm split off above a table header, see `TableTails.splitAboveHeaders`): cmark
        // counts its nodes from the first line of the whole text, so they are nowhere that can be told.
        if block is Paragraph, block.range == nil { return nil }
        return range(of: node, in: scope(block: block, inTable: inTable))
    }

    /// The block an inline container's nodes are measured in, looked up once for all of them.
    struct Scope {
        fileprivate let layout: Layout?
        fileprivate let inTable: Bool
    }

    /// The scope of the inline container `container` (a paragraph, heading or table cell): its nodes are `range(of:in:)`'s.
    func scope(of container: Markup) -> Scope {
        if container is Table.Cell, let (table, _) = Self.block(of: container, cellsToo: true) { return scope(block: table, inTable: true) }
        return scope(block: container, inTable: false)
    }

    private func scope(block: Markup, inTable: Bool) -> Scope { Scope(layout: layout(of: block, inTable: inTable), inTable: inTable) }

    /// The UTF-16 range of `node`, an inline node of the container whose scope is `scope`, or nil when cmark reports none.
    func range(of node: Markup, in scope: Scope) -> NSRange? {
        guard let r = node.range else { return nil }
        guard let layout = scope.layout, r.lowerBound.line - 1 >= layout.firstLine else { return plain(r) }
        let startLine = layout.physicalLine(reported: r.lowerBound.line)
        func offset(_ line: Int, _ column: Int) -> Int {
            scope.inTable ? layout.offsetUnescapingPipes(onLine: line, column: column) : layout.offset(onLine: line, column: column)
        }
        let s = offset(startLine, r.lowerBound.column)
        // cmark ends an inline node that holds line breaks on the line it starts on: its real last line is that many lines further.
        let breaks = r.upperBound.line == r.lowerBound.line && node.childCount > 0 ? Self.breakCount(node) : 0
        let endLine = breaks > 0 ? startLine + breaks : layout.physicalLine(reported: r.upperBound.line)
        var e = offset(min(endLine, layout.lineCount - 1), r.upperBound.column)
        if node is InlineCode, let end = Self.codeSpanEnd(from: s, in: source) { e = end }
        if let h = node as? InlineHTML, !h.rawHTML.contains("\n") { e = min(source.length, s + h.rawHTML.utf16.count) }
        guard s >= 0, e <= source.length, e >= s else { return plain(r) }
        return NSRange(location: s, length: e - s)
    }

    /// Whether the source of the block `node` belongs to has a lone `~` (one not next to another), without which no strikethrough in
    /// it can be a subscript. Measured once per block.
    func blockHasLoneTilde(_ node: Markup) -> Bool {
        guard let (block, _) = Self.block(of: node), let b = block.range, let key = BlockKey(b) else { return true }
        if let known = tildes[key] { return known }
        let first = max(0, b.lowerBound.line - 1), last = min(source.lineCount - 1, max(first, b.upperBound.line - 1))
        let u = source.units
        let from = source.lineStarts[first], to = source.lineEnds[last]
        var found = false
        var p = from
        while p < to {
            if u[p] == 126, (p == from || u[p - 1] != 126), (p + 1 >= to || u[p + 1] != 126) { found = true; break }
            p += 1
        }
        tildes[key] = found
        return found
    }

    private func plain(_ r: SourceRange) -> NSRange? {
        let s = source.offset(line: r.lowerBound.line, column: r.lowerBound.column)
        let e = source.offset(line: r.upperBound.line, column: r.upperBound.column)
        guard s >= 0, e <= source.length, e >= s else { return nil }
        return NSRange(location: s, length: e - s)
    }

    private func layout(of block: Markup, inTable: Bool) -> Layout? {
        guard let b = block.range, let key = BlockKey(b) else { return nil }
        if let known = layouts[key] { return known }
        let made = Layout(block: block, source: source, inTable: inTable)
        layouts[key] = made
        return made
    }

    private struct BlockKey: Hashable {
        var a, b, c, d: Int
        init?(_ r: SourceRange) {
            guard r.lowerBound.line >= 1 else { return nil }
            (a, b, c, d) = (r.lowerBound.line, r.lowerBound.column, r.upperBound.line, r.upperBound.column)
        }
    }

    // MARK: A block's lines

    /// How a block's lines lie in the source, measured once: lines are indexed from the block's first line (`k`, 0-based).
    fileprivate struct Layout {
        let source: SourceText
        let containers: [Container]
        let firstLine: Int          // 0-based line of the source
        let startColumn: Int        // cmark's column of the block's first character
        /// Per line: where its content starts, its content's UTF-8 length, whether that content is ASCII.
        var starts: [Int] = [], lengths: [Int] = [], ascii: [Bool] = []
        /// Per line: the UTF-8 offset of its content from the start of the block's content, line breaks counted as one byte.
        var cumulative: [Int] = []
        /// Per line: the first line of the logical line it belongs to (lines joined by backslash hard breaks are one logical line).
        var logicalStart: [Int] = []
        /// The first line of each logical line, in order (index = cmark's line number minus the block's first).
        var logicalFirst: [Int] = []
        /// Per line: whether it holds an escaped pipe (a table row only).
        var pipes: [Bool] = []

        var lineCount: Int { starts.count }

        init?(block: Markup, source: SourceText, inTable: Bool) {
            guard let b = block.range, b.lowerBound.line >= 1, b.upperBound.line <= source.lineCount else { return nil }
            self.source = source
            containers = InlinePositions.containers(of: block, in: source)
            firstLine = b.lowerBound.line - 1
            let lastLine = min(max(b.upperBound.line - 1, firstLine), source.lineCount - 1)
            startColumn = b.lowerBound.column
            let n = lastLine - firstLine + 1
            let u = source.units
            for k in 0..<n {
                let li = firstLine + k
                let p = k == 0 ? source.offset(line: b.lowerBound.line, column: b.lowerBound.column)
                               : InlinePositions.contentStart(li, containers, source)
                let end = max(p, source.lineContentEnds[li])
                var bytes = 0, isASCII = true, q = p
                while q < end {
                    let c = u[q]
                    if c < 0x80 { bytes += 1; q += 1 }
                    else if c < 0x800 { bytes += 2; q += 1; isASCII = false }
                    else if c >= 0xD800 && c < 0xDC00 { bytes += 4; q += 2; isASCII = false }
                    else { bytes += 3; q += 1; isASCII = false }
                }
                starts.append(p)
                lengths.append(bytes)
                ascii.append(isASCII)
                if inTable {
                    var has = false
                    var i = source.lineStarts[li]
                    while i + 1 < source.lineContentEnds[li] { if u[i] == 92 && u[i + 1] == 124 { has = true; break }; i += 1 }
                    pipes.append(has)
                }
            }
            // Which line ends are backslash hard breaks (cmark's line number does not move there): an odd number of backslashes at the
            // end of a line that is not the block's last, unless the backslash is inside a code span or raw HTML, whose line breaks
            // move it like a soft break does.
            var joined = [Bool](repeating: false, count: n)
            if !inTable {
                for k in 0..<(n - 1) {
                    let li = firstLine + k
                    var p = source.lineContentEnds[li], slashes = 0
                    while p > source.lineStarts[li], u[p - 1] == 92 { p -= 1; slashes += 1 }
                    joined[k] = slashes % 2 == 1
                }
                if joined.contains(true) {
                    Self.unjoinLineBreaksInsideNodes(of: block, firstLine: firstLine, startColumn: startColumn, lengths: lengths, joined: &joined)
                }
            }
            var total = 0
            for k in 0..<n {
                cumulative.append(total)
                total += lengths[k] + 1
                if k > 0, joined[k - 1] { logicalStart.append(logicalStart[k - 1]) } else { logicalStart.append(k); logicalFirst.append(k) }
            }
        }

        /// A code span or raw HTML that runs over lines moves cmark's line number at each of its line breaks (its reported range spans
        /// that many lines), so a backslash at the end of one of those lines is the node's text, not a hard break. Nodes are taken in
        /// document order, each placed with what is already known about the lines before it.
        private static func unjoinLineBreaksInsideNodes(of block: Markup, firstLine: Int, startColumn: Int, lengths: [Int],
                                                        joined: inout [Bool]) {
            func visit(_ node: Markup) {
                for child in node.children {
                    if child is InlineCode || child is InlineHTML, let r = child.range, r.upperBound.line > r.lowerBound.line {
                        // The line the node starts on: walk logical lines with the joins known so far, then along its logical line
                        // while the column is past a joined line's content.
                        var k = 0, logical = firstLine + 1
                        while logical < r.lowerBound.line, k < joined.count - 1 {
                            if !joined[k] { logical += 1 }
                            k += 1
                        }
                        var remaining = r.lowerBound.column - startColumn
                        while k < joined.count - 1, joined[k], remaining > lengths[k] { remaining -= lengths[k] + 1; k += 1 }
                        for j in k..<min(joined.count, k + r.upperBound.line - r.lowerBound.line) { joined[j] = false }
                    }
                    visit(child)
                }
            }
            visit(block)
        }

        /// The line (block-relative) where cmark's reported line `reported` (1-based) starts.
        func physicalLine(reported: Int) -> Int {
            let i = reported - firstLine - 1
            if i < 0 { return 0 }
            return i < logicalFirst.count ? logicalFirst[i] : lineCount - 1
        }

        /// The offset of cmark's `column` for a position on line `k`: counted from the start of the logical line `k` is part of, and
        /// running on over line ends while the column is past a line's content.
        func offset(onLine k0: Int, column: Int) -> Int {
            let k = logicalStart[k0]
            let target = cumulative[k] + max(0, column - startColumn)
            let last = lineCount - 1
            if target <= cumulative[last] + lengths[last] {
                // The first line from `k` whose content reaches the target.
                var lo = k, hi = last
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if cumulative[mid] + lengths[mid] >= target { hi = mid } else { lo = mid + 1 }
                }
                return position(onLine: lo, utf8: target - cumulative[lo])
            }
            // Past the block's last line (a malformed report): go on over the source's lines as cmark would have counted them.
            var li = firstLine + last
            var remaining = target - cumulative[last]
            var p = starts[last]
            while true {
                let length = InlinePositions.utf8Length(source, from: p, to: source.lineContentEnds[li])
                if remaining <= length { return source.offset(from: p, utf8: remaining) }
                remaining -= length + 1
                guard source.lineEnds[li] > source.lineContentEnds[li], li + 1 < source.lineCount else { return source.lineEnds[li] }
                li += 1
                p = InlinePositions.contentStart(li, containers, source)
            }
        }

        private func position(onLine k: Int, utf8 bytes: Int) -> Int {
            ascii[k] ? starts[k] + bytes : source.offset(from: starts[k], utf8: bytes)
        }

        /// The offset of cmark's `column` on line `k` in a table cell, whose text has every `\|` unescaped to `|` (one byte fewer
        /// each): the column is moved on by the escaped pipes of its cell that lie before the position, counted in UTF-8 as cmark
        /// counts (moving the UTF-16 result instead lands inside a character that is more than one byte long).
        func offsetUnescapingPipes(onLine k: Int, column: Int) -> Int {
            var p = offset(onLine: k, column: column)
            guard !pipes.isEmpty else { return p }
            for _ in 0..<64 {
                let next = offset(onLine: k, column: column + escapedPipes(before: p))
                if next == p { break }
                p = next
            }
            return p
        }

        /// The escaped pipes before `p` in the table cell `p` is in (a bare `|` starts a cell; `\` escapes the next character).
        private func escapedPipes(before p: Int) -> Int {
            guard p >= 0, p < source.length else { return 0 }
            let li = source.lineIndex(containing: p)
            let k = li - firstLine
            guard k >= 0, k < pipes.count, pipes[k] else { return 0 }
            let u = source.units
            let start = source.lineStarts[li], end = source.lineContentEnds[li]
            guard p <= end else { return 0 }
            var count = 0, i = start
            while i < p {
                if u[i] == 92, i + 1 < end {
                    if u[i + 1] == 124 { count += 1 }
                    i += 2
                } else {
                    if u[i] == 124 { count = 0 }
                    i += 1
                }
            }
            return count
        }
    }

    // MARK: Links

    /// A link's (or image's, or inline attributes') opening syntax (`[`, `![`, `^[`, `<`), its text, and its closing syntax (`](dest)`,
    /// `][ref]`, `]`, `>`), in `source`, `r` being the node's range there. The text ends where the last child ends; when cmark gives
    /// that child no range, at the `]` that closes the opening bracket (escapes and code spans skipped).
    func linkParts(of node: Markup, range r: NSRange) -> (head: NSRange, text: NSRange, tail: NSRange) {
        let u = source.units
        let end = NSMaxRange(r)
        var a = r.location
        if a < end, u[a] == 33 || u[a] == 94 { a += 1 }                // `![`, `^[`
        if a < end, u[a] == 91 || u[a] == 60 { a += 1 }                // `[`, `<`
        if let first = node.child(at: 0), !(first is SoftBreak || first is LineBreak), let fr = range(of: first),
           fr.location >= r.location, fr.location <= end {
            a = fr.location
        }
        var b: Int?
        if node.childCount > 0, let last = node.child(at: node.childCount - 1), let lr = range(of: last), NSMaxRange(lr) <= end, NSMaxRange(lr) >= a {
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
                        if let close = Self.codeSpanEnd(from: p, in: source), close <= end { p = close; continue }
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

    // MARK: Helpers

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

    /// The block (paragraph, heading, table) an inline node belongs to, and whether it is a table. A table cell's positions run on
    /// from the table's start, the way a paragraph's do from its own: cmark starts a table on a text line directly above its header,
    /// reports the header there and every row's columns from that line's indentation.
    private static func block(of node: Markup, cellsToo: Bool = false) -> (Markup, Bool)? {
        var p = cellsToo ? node : node.parent
        while let n = p {
            if !(n is InlineMarkup) {
                guard n is Table.Cell else { return (n, false) }
                if let table = n.parent?.parent, table is Table { return (table, true) }
                if let table = n.parent?.parent?.parent, table is Table { return (table, true) }
                return (n, true)
            }
            p = n.parent
        }
        return nil
    }

    /// What a line of `block` must start with to continue its containers, outermost first: a quote's `>`, or a list item's
    /// indentation up to its content's column (tab stops of 4, counted from the line's start).
    fileprivate enum Container { case quote, item(column: Int) }

    fileprivate static func containers(of block: Markup, in source: SourceText) -> [Container] {
        var out: [Container] = []
        var p = block.parent
        while let n = p {
            if n is BlockQuote {
                out.append(.quote)
            } else if let item = n as? ListItem, let column = contentColumn(of: item, in: source) {
                out.append(.item(column: column))
            }
            p = n.parent
        }
        return out.reversed()
    }

    /// The column a list item's content starts at, as cmark decides it from the item's marker line: the marker's column, the marker,
    /// and the blanks after it (one to four columns; one when there are five or more, or none before the line's end). A task item's
    /// checkbox is content, so it does not move the column.
    static func contentColumn(of item: ListItem, in source: SourceText) -> Int? {
        guard let lb = item.range?.lowerBound, lb.line >= 1, lb.line <= source.lineCount else { return nil }
        let u = source.units
        let start = source.lineStarts[lb.line - 1], end = source.lineContentEnds[lb.line - 1]
        let marker = source.offset(line: lb.line, column: lb.column)
        guard marker < end else { return nil }
        var column = 0
        for p in start..<marker { column = u[p] == 9 ? column + 4 - column % 4 : column + 1 }
        var p = marker, width = 0
        if u[p] == 45 || u[p] == 43 || u[p] == 42 {                    // - + *
            p += 1; width = 1
        } else {
            while p < end, u[p] >= 48, u[p] <= 57 { p += 1; width += 1 }
            guard width > 0, p < end, u[p] == 46 || u[p] == 41 else { return nil }   // . )
            p += 1; width += 1
        }
        let markerEnd = column + width
        var c = markerEnd
        while p < end, source.isSpaceOrTab(p) { c = u[p] == 9 ? c + 4 - c % 4 : c + 1; p += 1 }
        let after = c - markerEnd
        return markerEnd + (p >= end || after >= 5 || after < 1 ? 1 : after)
    }

    /// Where a continuation line's content starts: after the container prefixes it has and, when it has all of them (it is not a lazy
    /// continuation), after its leading blanks. Columns are counted with tab stops of 4, and a tab may be taken in part (a list item's
    /// indentation that ends inside it, a quote's optional blank).
    fileprivate static func contentStart(_ li: Int, _ containers: [Container], _ source: SourceText) -> Int {
        let u = source.units
        let start = source.lineStarts[li], end = source.lineContentEnds[li]
        var p = start, column = 0
        var partial = 0          // columns of the tab at `p` not yet taken (0: the character at `p` is whole)
        var lazy = false
        for c in containers {
            switch c {
            case .quote:
                var q = p, col = column, spaces = 0
                if partial == 0 { while q < end, u[q] == 32, spaces < 3 { q += 1; col += 1; spaces += 1 } }
                guard partial == 0 || q != p, q < end, u[q] == 62 else { lazy = true; break }
                q += 1; col += 1
                var rest = 0
                if q < end, u[q] == 32 {
                    q += 1; col += 1
                } else if q < end, u[q] == 9 {
                    let w = 4 - col % 4
                    col += 1
                    if w == 1 { q += 1 } else { rest = w - 1 }
                }
                p = q; column = col; partial = rest
            case .item(let target):
                var q = p, col = column, rest = partial
                while col < target, q < end {
                    if u[q] == 9 {
                        let w = rest > 0 ? rest : 4 - col % 4
                        let take = min(w, target - col)
                        col += take
                        if take == w { q += 1; rest = 0 } else { rest = w - take }
                    } else if u[q] == 32 {
                        q += 1; col += 1; rest = 0
                    } else {
                        break
                    }
                }
                if col < target { lazy = true } else { p = q; column = col; partial = rest }    // an item that does not match takes nothing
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
