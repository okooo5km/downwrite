import Foundation
import Markdown

/// The cells of a ```` ```csv ```` or ```` ```tsv ```` fence (V1–V3, V6): row 0 is the header, and every row has the same number of cells
/// (ragged rows are padded with empty cells). Cells are plain text, never Markdown.
public struct DataTable: Equatable, Sendable {
    public var rows: [[String]]
    /// A hash of what the table was parsed from (or of its cells), so the editor can find the card of an unchanged table among many
    /// without comparing their cells; equal tables from the same source have the same one. Not stable across launches.
    public var fingerprint: Int

    public var columnCount: Int { rows.first?.count ?? 0 }

    /// A block with more rows than this (the header included) is not a data table (V3).
    public static let maxRows = 2_000
    /// A block with a row of more cells than this is not a data table (V3).
    public static let maxColumns = 64
    /// A block whose code is longer than this in UTF-8 is not a data table (V3). Checked before anything is parsed.
    public static let maxBytes = 262_144

    public init(rows: [[String]]) {
        self.rows = rows
        var h = Hasher()
        h.combine(rows)
        fingerprint = h.finalize()
    }

    /// Equal cells are equal tables, whatever they were parsed from.
    public static func == (a: DataTable, b: DataTable) -> Bool { a.rows == b.rows }

    init(rows: [[String]], fingerprint: Int) {
        self.rows = rows
        self.fingerprint = fingerprint
    }

    /// The table `code` holds, or nil when it is blank or over a limit. One forward pass over the scalars with no backtracking, so no input
    /// can make it fail or hang. CSV follows RFC 4180: a field that starts with `"` is quoted, `""` inside it is a quote, CR, LF and CRLF
    /// end a record outside quotes, text after a closing quote is kept as it is, and an unterminated quote runs to the end of the block.
    /// TSV splits on tabs and line breaks only; its quotes are literal. Trailing empty lines are ignored (spec correction 5).
    public static func parse(_ code: String, tsv: Bool) -> DataTable? {
        guard code.utf8.count <= maxBytes else { return nil }
        guard code.unicodeScalars.contains(where: { !($0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r") }) else { return nil }
        let scalars = Array(code.unicodeScalars)
        var rows: [[String]] = []
        var pendingEmpty = 0              // blank records seen since the last record with content (dropped if nothing follows)
        var record: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false                // inside a quoted field
        var atFieldStart = true
        var recordQuoted = false          // the record had a quoted field, so `""` alone on a line is a row, not a blank line
        var widest = 0
        var tooBig = false

        func endField() {
            record.append(String(field))
            field = String.UnicodeScalarView()
            atFieldStart = true
            if record.count > maxColumns { tooBig = true }
        }
        func endRecord() {
            endField()
            defer { recordQuoted = false }
            if record.count == 1 && record[0].isEmpty && !recordQuoted {
                pendingEmpty += 1
            } else {
                if rows.count + pendingEmpty + 1 > maxRows { tooBig = true; return }
                for _ in 0..<pendingEmpty { rows.append([""]) }
                pendingEmpty = 0
                widest = max(widest, record.count)
                rows.append(record)
            }
            record = []
        }

        var i = 0
        let n = scalars.count
        while i < n && !tooBig {
            let c = scalars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < n && scalars[i + 1] == "\"" { field.append("\""); i += 2; continue }
                    quoted = false
                } else {
                    field.append(c)
                }
                i += 1
                continue
            }
            switch c {
            case "\"" where !tsv && atFieldStart:
                quoted = true
                recordQuoted = true
                atFieldStart = false
            case "," where !tsv, "\t" where tsv:
                endField()
            case "\r":
                endRecord()
                if i + 1 < n && scalars[i + 1] == "\n" { i += 1 }
            case "\n":
                endRecord()
            default:
                field.append(c)
                atFieldStart = false
            }
            i += 1
        }
        if tooBig { return nil }
        // The last record, unless the block ended with a line break (and nothing is open).
        if !field.isEmpty || !record.isEmpty || quoted || !atFieldStart { endRecord() }
        if tooBig || rows.isEmpty { return nil }
        for r in rows.indices where rows[r].count < widest {
            rows[r] += [String](repeating: "", count: widest - rows[r].count)
        }
        var h = Hasher()
        h.combine(tsv)
        h.combine(code)
        return DataTable(rows: rows, fingerprint: h.finalize())
    }
}

/// The one rule for "is this code block a data table" (V1, V3), used by the analyzer (the editor's card) and the renderer (the export's
/// `<table>`), on the same inputs: the info string's first word and cmark's code.
public enum DataTableSyntax {
    /// Whether an info string names TSV (`true`) or CSV (`false`) as its first word (ASCII, any case); nil for anything else.
    public static func isTSV(info: String?) -> Bool? {
        let word = (info ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "{" }).first.map(String.init) ?? ""
        switch word.lowercased() {
        case "csv": return false
        case "tsv": return true
        default: return nil
        }
    }

    public static func match(info: String?, code: String) -> DataTable? {
        guard let tsv = isTSV(info: info) else { return nil }
        return DataTable.parse(code, tsv: tsv)
    }

    static func match(_ c: CodeBlock) -> DataTable? { match(info: c.language, code: c.code) }

    /// The table of a code block, or nil when it is no data table. The analysis runs on every keystroke and a keystroke changes at most one
    /// fence, so the table of every other fence comes from `cards`, keyed by what decides it (TSV or CSV, and the code); the editor's card
    /// of an unchanged fence is then the same value, which it recognises by ``DataTable/fingerprint`` without comparing cells. Bounded: past
    /// `maxCachedEntries` entries or `maxCachedBytes` of code it starts again from empty, so editing a table (a new key per keystroke) cannot
    /// make it grow without limit.
    static func table(for c: CodeBlock) -> DataTable? {
        guard let tsv = isTSV(info: c.language) else { return nil }
        let key = CardKey(tsv: tsv, code: c.code)
        cardLock.lock()
        let hit = cards[key]
        cardLock.unlock()
        if let hit { return hit.table }
        let table = DataTable.parse(key.code, tsv: tsv)
        // (A parsed table holds about as much as its code again.)
        let bytes = 2 * key.code.utf8.count
        cardLock.lock()
        defer { cardLock.unlock() }
        if cards.count >= maxCachedEntries || cachedBytes + bytes > maxCachedBytes {
            cards.removeAll(keepingCapacity: true)
            cachedBytes = 0
        }
        if bytes <= maxCachedBytes {
            cards[key] = CachedCard(table: table)
            cachedBytes += bytes
        }
        return table
    }

    static let maxCachedEntries = 1_024
    static let maxCachedBytes = 16 << 20

    private struct CardKey: Hashable { var tsv: Bool; var code: String }
    private struct CachedCard { var table: DataTable? }
    private static let cardLock = NSLock()
    nonisolated(unsafe) private static var cards: [CardKey: CachedCard] = [:]
    nonisolated(unsafe) private static var cachedBytes = 0

    /// Empties the table cache (for tests that measure the cost of a fence the cache has not seen, as while typing in it).
    static func clearCardCache() {
        cardLock.lock(); defer { cardLock.unlock() }
        cards.removeAll()
        cachedBytes = 0
    }

    /// How many tables are cached and how many bytes they are counted as (for tests).
    static var cacheSize: (entries: Int, bytes: Int) {
        cardLock.lock(); defer { cardLock.unlock() }
        return (cards.count, cachedBytes)
    }
}

/// The table markup (V5), written for the export: exactly what ``DocumentRenderer`` writes for a GFM table of
/// the same cells (`<div class="dw-table">`, the `--w` weights, `<thead>`, a `<tbody>` when there are rows), with every cell escaped as text
/// and a line break inside a quoted cell written as `<br>`.
public enum DataTableHTML {
    public static func table(_ t: DataTable) -> String {
        var longest = [Int](repeating: 0, count: t.columnCount)
        for row in t.rows {
            for (i, cell) in row.enumerated() where i < longest.count {
                for line in lines(of: cell) { longest[i] = max(longest[i], line.count) }
            }
        }
        let weights = PrintStyle.columnWeights(longest)
        var html = "<div class=\"dw-table\"><table" + (weights.isEmpty ? "" : " style=\"\(weights)\"") + ">\n<thead>\n"
        func row(_ cells: [String], tag: String) {
            html += "<tr>"
            for cell in cells {
                html += "<\(tag)>" + lines(of: cell).map(DocumentRenderer.escapeText).joined(separator: "<br>") + "</\(tag)>"
            }
            html += "</tr>\n"
        }
        if let head = t.rows.first { row(head, tag: "th") }
        html += "</thead>\n"
        if t.rows.count > 1 {
            html += "<tbody>\n"
            for cells in t.rows.dropFirst() { row(cells, tag: "td") }
            html += "</tbody>\n"
        }
        html += "</table></div>\n"
        return html
    }

    static func lines(of cell: String) -> [String] {
        guard cell.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) else { return [cell] }
        return cell.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    }
}
