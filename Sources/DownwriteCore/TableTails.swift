import Foundation
import Markdown

/// Where a table ends (DW-025). GFM ends a table only at a blank line or the start of another block, so text typed straight under the
/// last row becomes more rows. Downwrite ends it at the last line that is a row: that line and everything after it read as if a blank
/// line separated them from the table. This type holds the one rule; the analyzer and the export both apply it, so the editor and the
/// paper agree.
enum TableTails {
    private static let space: UInt16 = 32, tab: UInt16 = 9, quote: UInt16 = 62, pipe: UInt16 = 124, backslash: UInt16 = 92

    /// The offset of the first character of `u[from..<end]` that is not part of a container prefix: the leading run of spaces, tabs and `>`.
    static func contentStart(_ u: [UInt16], from: Int, end: Int) -> Int {
        var i = from
        while i < end, u[i] == space || u[i] == tab || u[i] == quote { i += 1 }
        return i
    }

    /// Whether a delimiter row starts with a pipe (after any container prefix). It decides how strict the rows under it must be.
    static func isPipeLed(_ u: [UInt16], from: Int, end: Int) -> Bool {
        let i = contentStart(u, from: from, end: end)
        return i < end && u[i] == pipe
    }

    /// Whether the line `u[from..<end]` (no terminator) is a row of a table under a delimiter row that is `pipeLed` or not.
    ///
    /// Under a pipe-led delimiter row a row starts with a pipe, as every table Downwrite writes does. A table whose delimiter row has no
    /// leading pipe (`a | b` / `- | -`) is written without outer pipes, so its rows are the lines with at least one pipe that is not
    /// escaped (a backslash escapes the next character, as in `TableModel.cellSlices`). Anything else is text.
    static func isRow(_ u: [UInt16], from: Int, end: Int, pipeLed: Bool) -> Bool {
        var i = contentStart(u, from: from, end: end)
        if pipeLed { return i < end && u[i] == pipe }
        while i < end {
            if u[i] == backslash { i += 2; continue }
            if u[i] == pipe { return true }
            i += 1
        }
        return false
    }

    static func isPipeLed(delimiter line: String) -> Bool {
        let u = Array(line.utf16)
        return isPipeLed(u, from: 0, end: u.count)
    }

    static func isRow(_ line: String, pipeLed: Bool) -> Bool {
        let u = Array(line.utf16)
        return isRow(u, from: 0, end: u.count, pipeLed: pipeLed)
    }

    /// How many of `lines` (a header, a delimiter row and what follows, none of them blank) belong to the table. Fewer than two lines
    /// are all kept: there is no delimiter row to judge by.
    static func tableLength(of lines: [String]) -> Int {
        guard lines.count >= 2 else { return lines.count }
        let pipeLed = isPipeLed(delimiter: lines[1])
        var n = 2
        while n < lines.count, isRow(lines[n], pipeLed: pipeLed) { n += 1 }
        return n
    }
}

// MARK: - Parsing

extension TableTails {
    /// A document parsed so that every table ends at its last row.
    struct Parsed {
        let document: Document
        /// The text that was parsed: the input with a blank line inserted before each line that is not a row of the table above it.
        let text: String
        /// The lines of `text` (0-based, ascending) that were inserted. Empty when no table has a tail, which is nearly always.
        let inserted: [Int]
        /// How many times the text was parsed (1 when nothing had to be inserted).
        let passes: Int
        /// The inserted lines (a subset of `inserted`) that split the text above a table's header row off from the table (see
        /// `splitAboveHeaders`): cmark-gfm made a paragraph of that text and the table touch, so these lines separate nothing (a list
        /// is not made loose by one).
        var split: [Int] = []

        func isInserted(_ parsedLine: Int) -> Bool {
            let i = firstIndex(notBelow: parsedLine)
            return i < inserted.count && inserted[i] == parsedLine
        }

        /// The line of the input that a line of `text` is. An inserted line has no counterpart: it answers with the input line that follows it.
        func originalLine(ofParsed parsedLine: Int) -> Int { parsedLine - firstIndex(notBelow: parsedLine) }

        /// An offset in `parsed` (the line table of `text`) as an offset in `source` (the input's). A position on an inserted line is the
        /// start of the line that follows it, which is where cmark ends a node that a blank line follows.
        func original(_ parsedOffset: Int, parsed: SourceText, source: SourceText) -> Int {
            guard !inserted.isEmpty else { return parsedOffset }
            let line = parsed.lineIndex(containing: parsedOffset)
            let target = min(originalLine(ofParsed: line), source.lineCount - 1)
            if isInserted(line) { return source.lineStarts[target] }
            return min(source.lineStarts[target] + parsedOffset - parsed.lineStarts[line], source.length)
        }

        /// The number of inserted lines before `parsedLine`.
        private func firstIndex(notBelow parsedLine: Int) -> Int {
            var lo = 0, hi = inserted.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if inserted[mid] < parsedLine { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
    }

    /// The most times a text is parsed. Tables stacked without a blank line between them are swallowed whole by cmark, so each pass
    /// can only show the next one's tail (a chain of N costs N parses of the whole text); no real document comes near this, and
    /// past it the rest of such a chain keeps GFM's reading rather than costing every keystroke more.
    static let maxPasses = 16

    /// Parses `text` as cmark does and, for every table whose last lines are not rows (see `isRow`), parses it again with a blank line
    /// before each such line, as if one had been typed there: cmark then ends the table and reads what follows as ordinary blocks (a
    /// paragraph, a setext heading over `---`, a second table headed by the last pipeless line). The inserted line carries the break
    /// line's own prefix of spaces, tabs and `>`, so inside a quote or a list item it stays in the container. A second parse can reveal
    /// another table with a tail (the one that now starts), so this repeats until no table has one; each pass adds at least one line, up to `maxPasses`.
    static func parse(_ text: String, options: ParseOptions = []) -> Parsed {
        var current = text
        var inserted: [Int] = []
        var document = Document(parsing: current, options: options)
        var passes = 1
        // (No shortcut for a text without `|`: cmark-gfm also reads `a` over `:---` as a table, and whether its tail is cut must not depend
        // on a pipe somewhere else in the document, or a stretch of it would read differently alone: `IncrementalAnalysis`, 2026-11-28.)
        while true {
            var tables: [Table] = []
            collectTables(in: document, into: &tables)
            if tables.isEmpty { break }
            let source = SourceText(current)
            let known = Set(inserted)
            let breaks = Set(tables.compactMap { breakLine(of: $0, in: source) }).filter { !known.contains($0 - 1) }.sorted()
            if breaks.isEmpty || passes >= maxPasses { break }

            var units: [UInt16] = []
            units.reserveCapacity(source.units.count + 4 * breaks.count)
            var copied = 0
            for line in breaks {
                let start = source.lineStarts[line]
                units += source.units[copied..<start]
                let prefixEnd = contentStart(source.units, from: start, end: source.lineContentEnds[line])
                units += source.units[start..<prefixEnd]
                units.append(10)
                copied = start
            }
            units += source.units[copied...]
            current = String(decoding: units, as: UTF16.self)
            // Earlier insertions move down by the lines now inserted above them; the new ones sit at their break line plus those before it.
            inserted = (inserted.map { old in old + breaks.lazy.filter { $0 <= old }.count }
                        + breaks.enumerated().map { $0.element + $0.offset }).sorted()
            document = Document(parsing: current, options: options)
            passes += 1
        }
        var parsed = Parsed(document: document, text: current, inserted: inserted, passes: passes)
        splitAboveHeaders(&parsed, options: options)
        return parsed
    }

    /// When a paragraph's last line is a table header, cmark-gfm's table extension (`try_inserting_table_header_paragraph`) moves the
    /// lines above it into a NEW paragraph node that has no source position (line 0, column 0), and parses its inline content with
    /// positions counted from the first line of the whole text, not from the paragraph: everything in it (emphasis, code, links, HTML,
    /// footnote references, emoji) would be placed near the top of the document, its first line not at all, and the table's range
    /// would start on that text. Parsing the text again with a blank line (carrying the header line's own container prefix) before the
    /// header line gives the same blocks, with the text a paragraph of its own that has real positions. It is kept only when it is the
    /// same document: the top-level block it is in must read the same (the trees without positions equal), which refuses every case where the two readings differ (the header
    /// line read afresh as indented code, an ordered list not starting at 1 or an HTML block; a lazy header line, which the blank line
    /// would take out of its container; a link reference definition at the start of the text, which cmark never resolves there; a `\|`
    /// in a code span, which cmark unescapes in the split-off text). A refused split keeps cmark's own parse.
    static func splitAboveHeaders(_ parsed: inout Parsed, options: ParseOptions) {
        var tables: [Table] = []
        collectTables(in: parsed.document, into: &tables)
        guard !tables.isEmpty else { return }
        let source = SourceText(parsed.text)
        var lines = Set(tables.compactMap { splitLine(of: $0, in: source) }).sorted()
        guard !lines.isEmpty else { return }
        // The old top-level blocks, by their lines: a split can only change the reading of the block it is in (the text around it is
        // unchanged and starts afresh after that block, and a reference definition the split would make is a change of that block).
        let old = Array(parsed.document.children)
        let oldLines = old.map { blockLines($0) }
        func containing(_ line: Int) -> Int? { oldLines.firstIndex { $0.map { $0.contains(line) } ?? false } }
        // A block with the position-less paragraphs cmark put before it at the top level (they read as part of its lines).
        func described(_ b: Int) -> String {
            var first = b
            while first > 0, oldLines[first - 1] == nil, old[first - 1] is Paragraph { first -= 1 }
            return old[first...b].map { $0.debugDescription() }.joined(separator: "\n")
        }
        while !lines.isEmpty {
            var units: [UInt16] = []
            units.reserveCapacity(source.units.count + 4 * lines.count)
            var copied = 0
            for line in lines {
                let start = source.lineStarts[line]
                units += source.units[copied..<start]
                units += source.units[start..<contentStart(source.units, from: start, end: source.lineContentEnds[line])]
                units.append(10)
                copied = start
            }
            units += source.units[copied...]
            let text = String(decoding: units, as: UTF16.self)
            let document = Document(parsing: text, options: options)
            let moved = { (old: Int) in old + lines.lazy.filter { $0 <= old }.count }
            let new = Array(document.children)
            let newLines = new.map { blockLines($0) }
            // Every block a split is in must read the same: the new blocks covering exactly its (moved) lines, without positions.
            var refused: Set<Int> = []
            for b in Set(lines.compactMap(containing)) {
                guard let r = oldLines[b] else { refused.insert(b); continue }
                let from = moved(r.lowerBound), to = moved(r.upperBound)
                let cover = new.indices.filter { newLines[$0].map { $0.upperBound >= from && $0.lowerBound <= to } ?? false }
                guard let f = cover.first, let l = cover.last, newLines[f]?.lowerBound == from, newLines[l]?.upperBound == to,
                      cover.map({ new[$0].debugDescription() }).joined(separator: "\n") == described(b)
                else { refused.insert(b); continue }
            }
            let kept = lines.filter { l in containing(l).map { !refused.contains($0) } ?? false }
            if kept.count == lines.count {
                let added = lines.enumerated().map { $0.element + $0.offset }
                parsed = Parsed(document: document, text: text, inserted: (parsed.inserted.map(moved) + added).sorted(),
                                passes: parsed.passes + 1, split: (parsed.split.map(moved) + added).sorted())
                return
            }
            lines = kept
        }
    }

    /// The lines (0-based) a block occupies, its last one the last with content (cmark ends a block that a blank line follows at the
    /// start of the next line).
    private static func blockLines(_ block: Markup) -> ClosedRange<Int>? {
        guard let r = block.range, r.lowerBound.line >= 1 else { return nil }
        let last = r.upperBound.column == 1 && r.upperBound.line > r.lowerBound.line ? r.upperBound.line - 1 : r.upperBound.line
        return (r.lowerBound.line - 1)...max(r.lowerBound.line - 1, last - 1)
    }

    /// The line (0-based) of `table`'s header row when cmark started the table's range on text above it, or nil.
    private static func splitLine(of table: Table, in source: SourceText) -> Int? {
        guard let range = table.range else { return nil }
        let first = range.lowerBound.line - 1
        let last = (range.upperBound.column == 1 && range.upperBound.line > range.lowerBound.line ? range.upperBound.line - 1 : range.upperBound.line) - 1
        // The delimiter row is the line above the first body row, or the table's last line when it has none.
        let delimiter = table.body.child(at: 0)?.range.map { $0.lowerBound.line - 2 } ?? last
        let header = delimiter - 1
        guard first >= 0, header > first, header < source.lineCount else { return nil }
        return header
    }

    /// Every table in the block containers, at any depth. Paragraphs, headings, code and HTML hold none, so they are not entered.
    private static func collectTables(in node: Markup, into out: inout [Table]) {
        for child in node.children {
            switch child {
            case let table as Table: out.append(table)
            case is BlockQuote, is ListItem, is UnorderedList, is OrderedList: collectTables(in: child, into: &out)
            default: break
            }
        }
    }

    /// The first line (0-based) of `table`'s range, under its delimiter row, that is not a row, or nil when every line is.
    private static func breakLine(of table: Table, in source: SourceText) -> Int? {
        guard let range = table.range else { return nil }
        let first = range.lowerBound.line - 1
        let last = (range.upperBound.column == 1 && range.upperBound.line > range.lowerBound.line ? range.upperBound.line - 1 : range.upperBound.line) - 1
        // cmark starts the range (and the header's) on a text line directly above the header, so the delimiter row is found from the
        // first body row, which it always precedes; a table with no body row has nothing under its delimiter.
        guard first >= 0, last < source.lineCount, let firstBody = table.body.child(at: 0)?.range else { return nil }
        let delimiter = firstBody.lowerBound.line - 2
        guard delimiter > first, last > delimiter else { return nil }
        let pipeLed = isPipeLed(source.units, from: source.lineStarts[delimiter], end: source.lineContentEnds[delimiter])
        for line in (delimiter + 1)...last
        where !isRow(source.units, from: source.lineStarts[line], end: source.lineContentEnds[line], pipeLed: pipeLed) {
            return line
        }
        return nil
    }
}
