import Foundation
import Markdown

// MARK: - The result (spec R6)

/// One footnote definition as written: `[^label]: first line` and the lines that continue it (spec R1, R2). All ranges are UTF-16 in
/// the document's coordinates.
public struct FootnoteDefinition: Equatable, Sendable {
    /// The label as typed, between `[^` and `]`.
    public var label: String
    /// The whole definition: from the start of its first line (leading spaces included) to the end of its last line's content.
    public var range: NSRange
    /// `[^label]:`, which the editor hides (and draws the number in place of) for a numbered note.
    public var tokenRange: NSRange
    /// The label's characters inside the token.
    public var labelRange: NSRange
    /// The note's text: from after the token and one optional space or tab to the end of the definition. May be empty.
    public var bodyRange: NSRange
    /// The content of the definition's first line (the line the token is on), from its start to the end of its content.
    public var firstLineRange: NSRange
    /// Index of the definition's first and last source line.
    public var firstLine: Int
    public var lastLine: Int
    /// The body as Markdown: the first line after the token, then every following line with its continuation indentation (four
    /// columns) removed, separated by `\n`. A lazy `===` line is escaped (`\===`), because inside the note it is text, never an underline.
    public var markdown: String

    /// `label` as it is matched (`Footnotes.key`).
    var key: String
    /// Where each line of `markdown` comes from, so offsets in it can be put back into the document.
    var lineMap: [Footnotes.BodyLine]

    /// A document offset for an offset into `markdown`. An offset inside an inserted escape maps to the start of its line's text.
    func documentOffset(ofBody offset: Int) -> Int {
        var lo = 0, hi = lineMap.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineMap[mid].bodyStart <= offset { lo = mid } else { hi = mid - 1 }
        }
        let line = lineMap[lo]
        return line.docStart + max(0, offset - line.bodyStart - line.shift)
    }

    /// An offset into `markdown` for a document offset inside the body, or nil if it is not part of the body's text.
    func bodyOffset(ofDocument offset: Int) -> Int? {
        for (i, line) in lineMap.enumerated() {
            let end = i + 1 < lineMap.count ? lineMap[i + 1].bodyStart - 1 : markdown.utf16.count
            let length = end - line.bodyStart - line.shift
            if offset >= line.docStart, offset <= line.docStart + length { return line.bodyStart + line.shift + offset - line.docStart }
        }
        return nil
    }
}

/// A numbered note: the first definition of its label that is referenced from outside its own body (spec R4, R5).
public struct FootnoteNote: Equatable, Sendable {
    public var definition: FootnoteDefinition
    /// 1, 2, 3 … in the order of the notes' first references.
    public var number: Int
    /// Indices into `FootnoteTable.references` of every reference to this note that appears in the output, in occurrence order
    /// (`references[i].occurrence == i + 1`).
    public var references: [Int]
    /// Index into `FootnoteTable.references` of the reference that gave the note its number: its first reference in document order
    /// outside its own body. The editor's "Back to Footnote Reference" goes just after it.
    public var firstReference: Int

    public var label: String { definition.label }
    public var range: NSRange { definition.range }
    public var tokenRange: NSRange { definition.tokenRange }
    public var labelRange: NSRange { definition.labelRange }
    public var bodyRange: NSRange { definition.bodyRange }
    public var firstLineRange: NSRange { definition.firstLineRange }
    public var markdown: String { definition.markdown }
    public var firstLine: Int { definition.firstLine }
    public var lastLine: Int { definition.lastLine }
}

/// A resolved reference: `[^label]` in inline text whose label matches a numbered note (spec R3).
public struct FootnoteReference: Equatable, Sendable {
    /// `[^label]`, brackets included. The editor hides it and draws `number` in its place.
    public var range: NSRange
    /// The label's characters.
    public var labelRange: NSRange
    /// Index into `FootnoteTable.notes` (always `number - 1`).
    public var note: Int
    /// The note's number.
    public var number: Int
    /// 1 … n among the references to this note that appear in the output, in document order (`fnref-N`, `fnref-N-2` …). 0 for a
    /// reference inside an unused or duplicate definition, which the export leaves out with the definition.
    public var occurrence: Int
}

/// What `Footnotes` decided for a whole document: the numbered notes, every resolved reference, and the definitions that are not
/// notes. `MarkdownAnalysis.footnotes` holds it for the editor; `DocumentHTML` exports from the same value.
public struct FootnoteTable: Equatable, Sendable {
    /// Numbered notes in number order: `notes[i].number == i + 1`.
    public var notes: [FootnoteNote]
    /// Every resolved reference, in document order (ascending `range.location`). A `[^label]` that matches no numbered note is not here.
    public var references: [FootnoteReference]
    /// Definitions that are never referenced, or only from their own body (or from other definitions that are not notes). Document order.
    public var unusedDefinitions: [FootnoteDefinition]
    /// Definitions whose label an earlier definition already has. Document order.
    public var duplicateDefinitions: [FootnoteDefinition]
    /// The note number for each matched label (`Footnotes.key`).
    public var numberForKey: [String: Int]

    public static let empty = FootnoteTable(notes: [], references: [], unusedDefinitions: [], duplicateDefinitions: [], numberForKey: [:])

    public var isEmpty: Bool { notes.isEmpty && unusedDefinitions.isEmpty && duplicateDefinitions.isEmpty }

    /// Every definition (numbered, unused and duplicate), in document order.
    public var allDefinitions: [FootnoteDefinition] {
        (notes.map(\.definition) + unusedDefinitions + duplicateDefinitions).sorted { $0.range.location < $1.range.location }
    }

    /// Index into `references` of the reference whose characters include the one at `offset` (`location <= offset < end`): what the
    /// pointer is over.
    public func referenceIndex(at offset: Int) -> Int? {
        let i = firstReference(endingAfter: offset)
        guard i < references.count, references[i].range.location <= offset, offset < NSMaxRange(references[i].range) else { return nil }
        return i
    }

    /// The reference whose characters include the one at `offset`.
    public func reference(at offset: Int) -> FootnoteReference? { referenceIndex(at: offset).map { references[$0] } }

    /// Index into `references` of the first reference the selection touches, both ends included (the reveal rule): for a caret, the
    /// reference it is in or next to.
    public func referenceIndex(touching selection: NSRange) -> Int? {
        var lo = 0, hi = references.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(references[mid].range) < selection.location { lo = mid + 1 } else { hi = mid }
        }
        guard lo < references.count, references[lo].range.location <= NSMaxRange(selection) else { return nil }
        return lo
    }

    /// Index into `notes` of the note whose label token holds the character at `offset` (`location <= offset < end`).
    public func noteIndex(tokenAt offset: Int) -> Int? {
        notes.firstIndex { $0.tokenRange.location <= offset && offset < NSMaxRange($0.tokenRange) }
    }

    /// Index into `notes` of the note whose first line holds `offset`, both ends of the line's content included (a caret anywhere on it).
    public func noteIndex(firstLineContaining offset: Int) -> Int? {
        notes.firstIndex { $0.firstLineRange.location <= offset && offset <= NSMaxRange($0.firstLineRange) }
    }

    /// Index into `notes` of the note whose definition (any line of it) holds `offset`, both ends included.
    public func noteIndex(containing offset: Int) -> Int? {
        notes.firstIndex { $0.range.location <= offset && offset <= NSMaxRange($0.range) }
    }

    /// The note's text for a popover (spec R10): Markdown markers removed, a line break inside a paragraph as a space, a hard break as
    /// a line break, blocks separated by a blank line, list items on lines of their own. Not truncated.
    public func plainText(of note: FootnoteNote) -> String { Footnotes.plainText(ofMarkdown: note.markdown) }

    /// The ids the export gives the footnotes (`fn-N`, `fnref-N`, `fnref-N-k`), which a heading's id must not take (spec R15).
    public var reservedIDs: Set<String> {
        var ids = Set<String>()
        for note in notes {
            ids.insert("fn-\(note.number)")
            ids.insert("fnref-\(note.number)")
            if note.references.count > 1 { for k in 2...note.references.count { ids.insert("fnref-\(note.number)-\(k)") } }
        }
        return ids
    }

    private func firstReference(endingAfter offset: Int) -> Int {
        var lo = 0, hi = references.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(references[mid].range) <= offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

// MARK: - The resolver

/// GFM footnotes, which swift-markdown does not expose: this is the one place that decides what a definition, a reference, a note and a
/// number are. `MarkdownAnalyzer` runs it (`MarkdownAnalysis.footnotes`) and `DocumentHTML` exports from its result, so the editor and
/// the export agree by construction.
///
/// To cmark a definition line is a link reference definition (it would vanish and turn every `[^1]` into a link), so every *candidate*
/// line (outside code fences: a container prefix of quote `>` and list markers, at most three spaces at each step, then `[^label]:`)
/// is changed before cmark sees it: the analyzer replaces its `[` with `mask` (same UTF-16 length) and the export puts a backslash before
/// it. Which candidates are definitions is then read from the top-level blocks of that parse (`definitions(in:candidates:blocks:)`).
public enum Footnotes {
    /// What the analyzer's parse sees instead of a candidate's `[` (`mask(for:)` picks another when the text already holds this one).
    /// Never written to the editor, the file or any output.
    static let mask: UInt16 = 0xE00F

    /// The mask for a text: the first of U+E00F … U+E0FF that the text does not contain, so that putting a mask back into `[` never
    /// touches a character of the document's own. (A text holding all 241 of them keeps U+E00F.)
    static func mask(for units: [UInt16]) -> UInt16 {
        var used = Set<UInt16>()
        for u in units where u >= 0xE00F && u <= 0xE0FF { used.insert(u) }
        return (mask...0xE0FF).first { !used.contains($0) } ?? mask
    }

    /// `s` with every `mask` scalar put back to the `[` it stands for.
    static func unmask(_ s: String, _ mask: UInt16) -> String {
        guard s.unicodeScalars.contains(where: { $0.value == UInt32(mask) }) else { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars.map { $0.value == UInt32(mask) ? "[" : $0 }))
    }
    /// The export's reference sentinel: `[` U+E003 `N-k` U+E004 `]` stands for occurrence k of note N.
    static let sentinelOpen: Unicode.Scalar = "\u{E003}"
    static let sentinelClose: Unicode.Scalar = "\u{E004}"

    /// How many characters `line` shows once its sentinels are drawn: each `[` U+E003 `N-k` U+E004 `]` is printed as `N` (the table
    /// weights in `DocumentRenderer` count what is drawn, not the sentinel; review finding C11).
    static func drawnLength(_ line: String) -> Int {
        guard line.unicodeScalars.contains(sentinelOpen) else { return line.count }
        var count = 0
        var scalars = Array(line.unicodeScalars)[...]
        while let first = scalars.first {
            if first == "[", scalars.dropFirst().first == sentinelOpen,
               let close = scalars.firstIndex(of: sentinelClose), scalars.index(after: close) < scalars.endIndex,
               scalars[scalars.index(after: close)] == "]" {
                let inner = scalars[(scalars.startIndex + 2)..<close]
                count += inner.prefix { $0 != "-" }.count
                scalars = scalars[(scalars.index(after: close) + 1)...]
                continue
            }
            count += 1
            scalars = scalars.dropFirst()
        }
        return count
    }

    /// How labels are matched: Unicode case folding, so `[^N]` finds `[^n]: …` and `[^Straße]` finds `[^STRASSE]` only as far as
    /// `folding(options: .caseInsensitive)` takes it.
    public static func key(_ label: String) -> String {
        label.folding(options: [.caseInsensitive], locale: nil).lowercased()
    }

    // MARK: Candidates

    /// A line that reads `[^label]:` after its container prefix.
    struct Candidate: Equatable {
        var line: Int
        /// Offset of the `[`.
        var bracket: Int
        var labelRange: NSRange
        /// Offset just after the `:`.
        var tokenEnd: Int
        /// Nothing but up to three spaces before it: it can be a definition. Others (after `>` or a list marker) never are.
        var isPlain: Bool
    }

    /// Where one body line comes from: `markdown[bodyStart + shift ..< …]` is the document's text from `docStart` on.
    struct BodyLine: Equatable, Sendable {
        var docStart: Int
        var bodyStart: Int
        /// Characters inserted at the start of the line (the backslash of an escaped `===`).
        var shift: Int
    }

    private static let space: UInt16 = 32, tab: UInt16 = 9, greater: UInt16 = 62, open: UInt16 = 91, close: UInt16 = 93
    private static let caret: UInt16 = 94, colon: UInt16 = 58, backtick: UInt16 = 96, tilde: UInt16 = 126, equals: UInt16 = 61

    /// The start of a line's content after its container prefix (quote markers, list markers, and at most three spaces before each),
    /// and whether the prefix was spaces only. Nil when four or more spaces (or a tab) come where content could start: that is code or
    /// a deeper continuation, never a candidate.
    static func contentStart(_ u: [UInt16], from: Int, end: Int) -> (start: Int, plain: Bool)? {
        var p = from
        var plain = true
        while true {
            var spaces = 0
            while p < end, u[p] == space, spaces < 4 { p += 1; spaces += 1 }
            if spaces > 3 { return nil }
            guard p < end else { return (p, plain) }
            let c = u[p]
            if c == tab { return nil }
            if c == greater {
                p += 1
                plain = false
                if p < end, u[p] == space || u[p] == tab { p += 1 }
                continue
            }
            if c == 45 || c == 43 || c == 42 {                       // - + *
                guard p + 1 < end, u[p + 1] == space || u[p + 1] == tab else { return (p, plain) }
                p += 2
                plain = false
                continue
            }
            if c >= 48 && c <= 57 {
                var q = p
                while q < end, u[q] >= 48, u[q] <= 57, q - p < 9 { q += 1 }
                guard q < end, u[q] == 46 || u[q] == 41, q + 1 < end, u[q + 1] == space || u[q + 1] == tab else { return (p, plain) }
                p = q + 2
                plain = false
                continue
            }
            return (p, plain)
        }
    }

    /// Every candidate line from `firstLine` on, in order. Lines inside a code fence are skipped: a fence opened on a plain line runs to a
    /// closing fence on a plain line (or the end), a fence inside a quote or list item also ends at a line that does not carry its
    /// container's prefix.
    static func candidates(in src: SourceText, from firstLine: Int = 0) -> [Candidate] {
        let u = src.units
        var hasToken = false
        for i in 0..<max(0, u.count - 1) where u[i] == open && u[i + 1] == caret { hasToken = true; break }
        guard hasToken, firstLine < src.lineCount else { return [] }
        var states: [Bool]? = nil
        return scan(src, from: firstLine, states: &states)
    }

    /// Whether the candidates' fence tracker (`candidates`) is inside a fence at the start of each line (false before `firstLine`), for
    /// the incremental analysis: a stretch that starts and ends outside a fence finds the same candidates as the whole text does there.
    static func fenceStates(in src: SourceText, from firstLine: Int = 0) -> [Bool] {
        var states: [Bool]? = [Bool](repeating: false, count: src.lineCount)
        guard firstLine < src.lineCount else { return states! }
        _ = scan(src, from: firstLine, states: &states)
        return states!
    }

    private static func scan(_ src: SourceText, from firstLine: Int, states: inout [Bool]?) -> [Candidate] {
        let u = src.units
        var out: [Candidate] = []
        var fence: (char: UInt16, length: Int, indent: Int, contained: Bool)?
        for l in firstLine..<src.lineCount {
            if states != nil { states![l] = fence != nil }
            let s = src.lineStarts[l], e = src.lineContentEnds[l]
            if let f = fence, f.contained {
                // A fence in a container ends with it: a line that is not blank and does not start with the container's prefix.
                var p = s
                while p < e, p - s < f.indent, u[p] == space || u[p] == tab || u[p] == greater { p += 1 }
                if p - s < f.indent && p < e { fence = nil }
            }
            guard let (c, plain) = contentStart(u, from: s, end: e) else { continue }
            if c < e, u[c] == backtick || u[c] == tilde {
                var q = c
                while q < e, u[q] == u[c] { q += 1 }
                let run = q - c
                if run >= 3 {
                    if let f = fence {
                        var rest = q
                        while rest < e, u[rest] == space || u[rest] == tab { rest += 1 }
                        // A fence opened on a plain line (the top level, or a list item's continuation) closes only on a plain line:
                        // `> ```` inside it is code, not a quote with a fence of its own.
                        if f.char == u[c], run >= f.length, rest == e, plain || f.contained { fence = nil }
                    } else if !(u[c] == backtick && u[q..<e].contains(backtick)) {
                        fence = (u[c], run, c - s, !plain)
                    }
                    continue
                }
            }
            guard fence == nil, let candidate = token(in: src, line: l, at: c, end: e, plain: plain) else { continue }
            out.append(candidate)
        }
        return out
    }

    private static func token(in src: SourceText, line: Int, at c: Int, end e: Int, plain: Bool) -> Candidate? {
        let u = src.units
        guard c + 2 < e, u[c] == open, u[c + 1] == caret else { return nil }
        var q = c + 2
        while q < e, u[q] != close {
            if u[q] == space || u[q] == tab { return nil }
            q += 1
        }
        guard q < e, q > c + 2, q + 1 < e, u[q + 1] == colon else { return nil }
        let labelRange = NSRange(location: c + 2, length: q - c - 2)
        guard !src.string(labelRange).contains(where: { $0.isWhitespace }) else { return nil }
        return Candidate(line: line, bracket: c, labelRange: labelRange, tokenEnd: q + 2, isPlain: plain)
    }

    /// `text` with a backslash before the `[` of every candidate line, which makes it plain text to cmark (as the analyzer's mask does).
    public static func protectCandidates(_ text: String) -> String {
        let src = SourceText(text)
        let found = candidates(in: src)
        guard !found.isEmpty else { return text }
        var units: [UInt16] = []
        units.reserveCapacity(src.units.count + found.count)
        var copied = 0
        for c in found {
            units += src.units[copied..<c.bracket]
            units.append(92)
            copied = c.bracket
        }
        units += src.units[copied...]
        return String(decoding: units, as: UTF16.self)
    }

    // MARK: Definitions

    /// A block that is a direct child of the document, as the analyzer's (masked) parse saw it, in document lines.
    struct TopLevelBlock: Equatable {
        enum Kind: Equatable {
            case paragraph
            /// A setext heading; `lines` are its text lines and `underline` the line of `===` or `---`.
            case setextHeading(underline: Int)
            case indentedCode
            case other
        }
        var kind: Kind
        /// The lines with content (trailing blank lines are not included).
        var lines: ClosedRange<Int>
    }

    /// Applies R1 and R2 to the candidates. A plain candidate that begins a top-level paragraph or setext heading, or lies inside one
    /// (a definition interrupts a paragraph), starts a definition. It runs to the next candidate in the block or the block's end (cmark
    /// has already applied lazy continuation and the block starters that end a paragraph); an `===` underline is lazy text, a `---` one
    /// ends it. Then each following top-level indented code block after blank lines only continues it, and so does a paragraph directly
    /// under a continuation whose Markdown ends with a paragraph (a lazy line), up to the next candidate.
    static func definitions(in src: SourceText, candidates: [Candidate], blocks: [TopLevelBlock]) -> [FootnoteDefinition] {
        var byLine: [Int: Candidate] = [:]
        for c in candidates where c.isPlain { byLine[c.line] = c }
        guard !byLine.isEmpty else { return [] }
        func isBlank(_ l: Int) -> Bool {
            var p = src.lineStarts[l]
            while p < src.lineContentEnds[l] { if !src.isSpaceOrTab(p) { return false }; p += 1 }
            return true
        }
        func isBlankAfter(_ p: Int, line l: Int) -> Bool {
            var q = p
            while q < src.lineContentEnds[l] { if !src.isSpaceOrTab(q) { return false }; q += 1 }
            return true
        }
        /// Four or more columns of indentation (a tab reaches the next multiple of four).
        func isIndented(_ l: Int) -> Bool {
            var q = src.lineStarts[l], column = 0
            while q < src.lineContentEnds[l], column < 4 {
                if src.units[q] == space { column += 1 } else if src.units[q] == tab { column = (column / 4 + 1) * 4 } else { break }
                q += 1
            }
            return column >= 4
        }
        func isEqualsUnderline(_ l: Int) -> Bool {
            var p = src.lineStarts[l]
            while p < src.lineContentEnds[l], src.units[p] == space { p += 1 }
            return p < src.lineContentEnds[l] && src.units[p] == equals
        }

        var out: [FootnoteDefinition] = []
        for (bi, block) in blocks.enumerated() {
            var underline: Int?
            switch block.kind {
            case .paragraph: break
            case .setextHeading(let u): underline = u
            default: continue
            }
            let starts = block.lines.filter { byLine[$0] != nil }
            for (k, first) in starts.enumerated() {
                let candidate = byLine[first]!
                let blockEnd = k + 1 < starts.count ? starts[k + 1] - 1 : block.lines.upperBound
                // With nothing after the token, the note has no paragraph yet: only an indented line continues it (and opens one), so the
                // first unindented line of the block (lazy text to cmark's masked parse) is the document's again, as in cmark-gfm.
                var emptyNote = false
                var cut: Int?
                if isBlankAfter(candidate.tokenEnd, line: first) {
                    emptyNote = true
                    if first < blockEnd {
                        for l in (first + 1)...blockEnd {
                            if isIndented(l) { emptyNote = false } else if emptyNote { cut = l - 1; break }
                        }
                    }
                }
                if let cut {
                    out.append(definition(src, candidate, through: cut))
                    continue
                }
                if k + 1 < starts.count {
                    out.append(definition(src, candidate, through: blockEnd))
                    continue
                }
                var end = block.lines.upperBound
                var endsWithParagraph: Bool? = !emptyNote
                var done = false
                if let u = underline {
                    if isEqualsUnderline(u), !emptyNote { end = u } else { done = true }
                }
                var bj = bi + 1
                while !done, bj < blocks.count {
                    let next = blocks[bj]
                    if next.kind == .indentedCode, next.lines.lowerBound > end, (end + 1..<next.lines.lowerBound).allSatisfy(isBlank) {
                        end = next.lines.upperBound
                        endsWithParagraph = nil
                        bj += 1
                        continue
                    }
                    var nextUnderline: Int?
                    switch next.kind {
                    case .paragraph: break
                    case .setextHeading(let u): nextUnderline = u
                    default: done = true; continue
                    }
                    guard next.lines.lowerBound == end + 1 else { break }
                    if endsWithParagraph == nil {
                        let markdown = definition(src, candidate, through: end).markdown
                        let document = Document(parsing: maskedText(markdown).text, options: [.disableSmartOpts])
                        endsWithParagraph = document.childCount > 0 && document.child(at: document.childCount - 1) is Paragraph
                    }
                    guard endsWithParagraph == true else { break }
                    if let firstStart = next.lines.first(where: { byLine[$0] != nil }) {
                        end = max(end, firstStart - 1)
                        break
                    }
                    end = next.lines.upperBound
                    if let u = nextUnderline {
                        if isEqualsUnderline(u) { end = u } else { break }
                    }
                    bj += 1
                }
                out.append(definition(src, candidate, through: end))
            }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// The definition that starts at `candidate` and ends with line `last`.
    private static func definition(_ src: SourceText, _ candidate: Candidate, through last: Int) -> FootnoteDefinition {
        let first = candidate.line
        let lineStart = src.lineStarts[first], contentEnd = src.lineContentEnds[first]
        var bodyStart = candidate.tokenEnd
        if bodyStart < contentEnd, src.isSpaceOrTab(bodyStart) { bodyStart += 1 }
        var p = bodyStart
        while p < contentEnd, src.isSpaceOrTab(p) { p += 1 }
        var units = Array(src.units[p..<contentEnd])
        var map = [BodyLine(docStart: p, bodyStart: 0, shift: 0)]
        if last > first {
            for l in (first + 1)...last {
                units.append(10)
                let s = src.lineStarts[l], e = src.lineContentEnds[l]
                var q = s, column = 0
                while q < e, column < 4 {
                    if src.units[q] == space { column += 1 } else if src.units[q] == tab { column = (column / 4 + 1) * 4 } else { break }
                    q += 1
                }
                if q == e {                                           // blank
                    map.append(BodyLine(docStart: s, bodyStart: units.count, shift: 0))
                    continue
                }
                if column < 4 {                                       // a lazy line: its leading spaces mean nothing
                    while q < e, src.isSpaceOrTab(q) { q += 1 }
                }
                var shift = 0
                if column < 4, isUnderline(src.units[q..<e], equals) {
                    shift = 1
                }
                map.append(BodyLine(docStart: q, bodyStart: units.count, shift: shift))
                if shift == 1 { units.append(92) }
                units += src.units[q..<e]
            }
        }
        let end = src.lineContentEnds[last]
        let label = src.string(candidate.labelRange)
        return FootnoteDefinition(
            label: label,
            range: NSRange(location: lineStart, length: end - lineStart),
            tokenRange: NSRange(location: candidate.bracket, length: candidate.tokenEnd - candidate.bracket),
            labelRange: candidate.labelRange,
            bodyRange: NSRange(location: bodyStart, length: max(0, end - bodyStart)),
            firstLineRange: NSRange(location: lineStart, length: contentEnd - lineStart),
            firstLine: first, lastLine: last,
            markdown: String(decoding: units, as: UTF16.self),
            key: key(label), lineMap: map)
    }

    /// Whether the characters are a setext underline made of `char` (trailing spaces and tabs allowed).
    private static func isUnderline(_ u: ArraySlice<UInt16>, _ char: UInt16) -> Bool {
        guard let first = u.first, first == char else { return false }
        var i = u.startIndex
        while i < u.endIndex, u[i] == char { i += 1 }
        while i < u.endIndex, u[i] == space || u[i] == tab { i += 1 }
        return i == u.endIndex
    }

    /// `text` with every candidate masked, for a parse that must not see definitions as link reference definitions.
    static func maskedText(_ text: String) -> (text: String, mask: UInt16) {
        let src = SourceText(text)
        let found = candidates(in: src)
        guard !found.isEmpty else { return (text, mask) }
        var units = src.units
        let m = mask(for: units)
        for c in found { units[c.bracket] = m }
        return (String(decoding: units, as: UTF16.self), m)
    }

    // MARK: References

    private static let referencePattern = try! NSRegularExpression(pattern: "\\[\\^([^\\]\\s]+)\\]")

    /// The `[^label]` tokens in the source text of one cmark `Text` node (`units`, starting at document offset `base`): not escaped
    /// (an odd run of backslashes before the `[`). Ranges are in the document's coordinates.
    static func referenceTokens(in units: ArraySlice<UInt16>, base: Int) -> [(range: NSRange, labelRange: NSRange, key: String)] {
        guard units.count >= 4, units.contains(caret) else { return [] }
        let text = String(decoding: units, as: UTF16.self)
        var out: [(NSRange, NSRange, String)] = []
        let start = units.startIndex
        for m in referencePattern.matches(in: text, range: NSRange(location: 0, length: units.count)) {
            var slashes = 0
            var i = start + m.range.location - 1
            while i >= start, units[i] == 92 { slashes += 1; i -= 1 }
            guard slashes % 2 == 0 else { continue }
            let labelRange = m.range(at: 1)
            let label = String(decoding: units[(start + labelRange.location)..<(start + NSMaxRange(labelRange))], as: UTF16.self)
            guard !label.contains(where: { $0.isWhitespace }) else { continue }
            out.append((NSRange(location: base + m.range.location, length: m.range.length),
                        NSRange(location: base + labelRange.location, length: labelRange.length), key(label)))
        }
        return out
    }

    // MARK: Numbering

    /// A `[^label]` the analyzer found in inline text (document coordinates), before it is matched against the definitions.
    struct FoundReference: Equatable {
        var range: NSRange
        var labelRange: NSRange
        var key: String
    }

    /// Matches references to definitions and numbers the notes (R3 to R5). The first definition of a key is its note, later ones are
    /// duplicates. A note is used when a reference outside every definition, or inside another used note, points at it; a note
    /// referenced only from its own body (or from definitions that are not notes) is unused. Used notes are numbered by their first
    /// such reference in document order.
    static func number(definitions: [FootnoteDefinition], references found: [FoundReference]) -> FootnoteTable {
        guard !definitions.isEmpty else { return .empty }
        let defs = definitions.sorted { $0.range.location < $1.range.location }
        var primary: [String: Int] = [:]
        var duplicates: [Int] = []
        for (i, d) in defs.enumerated() {
            if primary[d.key] == nil { primary[d.key] = i } else { duplicates.append(i) }
        }
        let duplicateSet = Set(duplicates)
        func container(of r: NSRange) -> Int? {
            var lo = 0, hi = defs.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if NSMaxRange(defs[mid].range) < r.location { lo = mid + 1 } else { hi = mid }
            }
            guard lo < defs.count, defs[lo].range.location <= r.location, NSMaxRange(r) <= NSMaxRange(defs[lo].range) else { return nil }
            return lo
        }
        struct Ref { var found: FoundReference; var target: Int; var container: Int? }
        let refs: [Ref] = found.compactMap { f in primary[f.key].map { Ref(found: f, target: $0, container: container(of: f.range)) } }
            .sorted { $0.found.range.location < $1.found.range.location }

        // The targets referenced from inside each definition, grouped once, so the walk costs one visit per reference.
        var targetsInside: [Int: [Int]] = [:]
        for r in refs { if let c = r.container, r.target != c { targetsInside[c, default: []].append(r.target) } }
        var used = Set<Int>()
        var queue: [Int] = []
        for r in refs where r.container == nil && used.insert(r.target).inserted { queue.append(r.target) }
        while let d = queue.popLast() {
            for t in targetsInside[d] ?? [] where used.insert(t).inserted { queue.append(t) }
        }

        var numberOf: [Int: Int] = [:]
        var firstRef: [Int: Int] = [:]
        var order: [Int] = []
        for (i, r) in refs.enumerated() where r.target != r.container && (r.container == nil || used.contains(r.container!)) {
            guard numberOf[r.target] == nil else { continue }
            order.append(r.target)
            numberOf[r.target] = order.count
            firstRef[r.target] = i
        }

        var references: [FootnoteReference] = []
        var indexOfRef: [Int: Int] = [:]
        var occurrences: [Int: [Int]] = [:]
        for (i, r) in refs.enumerated() {
            guard let n = numberOf[r.target] else { continue }       // a note that is not numbered: plain text
            let exported = r.container == nil || numberOf[r.container!] != nil
            var occurrence = 0
            if exported {
                occurrences[r.target, default: []].append(references.count)
                occurrence = occurrences[r.target]!.count
            }
            indexOfRef[i] = references.count
            references.append(FootnoteReference(range: r.found.range, labelRange: r.found.labelRange, note: n - 1, number: n, occurrence: occurrence))
        }
        let notes = order.enumerated().map { (i, d) in
            FootnoteNote(definition: defs[d], number: i + 1, references: occurrences[d] ?? [], firstReference: indexOfRef[firstRef[d]!]!)
        }
        var numberForKey: [String: Int] = [:]
        for note in notes { numberForKey[note.definition.key] = note.number }
        let unused = defs.indices.filter { !duplicateSet.contains($0) && numberOf[$0] == nil }.map { defs[$0] }
        return FootnoteTable(notes: notes, references: references, unusedDefinitions: unused,
                             duplicateDefinitions: duplicates.map { defs[$0] }, numberForKey: numberForKey)
    }

    // MARK: Plain text

    static func plainText(ofMarkdown markdown: String) -> String {
        let masked = maskedText(markdown)
        let document = Document(parsing: masked.text, options: [.disableSmartOpts])
        var blocks: [String] = []
        func inline(_ node: Markup) -> String {
            var out = ""
            for child in node.children {
                switch child {
                case let t as Text: out += t.string
                case let c as InlineCode: out += c.code
                case is SoftBreak: out += " "
                case is LineBreak: out += "\n"
                case is InlineHTML: break
                case let i as Image: out += i.plainText
                default: out += inline(child)
                }
            }
            return out
        }
        func block(_ node: Markup) {
            switch node {
            case is Paragraph, is Heading: blocks.append(inline(node))
            case let c as CodeBlock: blocks.append(c.code.hasSuffix("\n") ? String(c.code.dropLast()) : c.code)
            case let h as HTMLBlock: blocks.append(h.rawHTML.trimmingCharacters(in: .newlines))
            case is ThematicBreak: break
            case is UnorderedList, is OrderedList:
                var items: [String] = []
                for item in node.children {
                    let saved = blocks
                    blocks = []
                    for c in item.children { block(c) }
                    items.append(blocks.joined(separator: "\n"))
                    blocks = saved
                }
                blocks.append(items.joined(separator: "\n"))
            case let t as Table:
                var rows: [String] = [t.head.children.map(inline).joined(separator: " ")]
                for row in t.body.children { rows.append(row.children.map(inline).joined(separator: " ")) }
                blocks.append(rows.joined(separator: "\n"))
            default:
                for c in node.children { block(c) }
            }
        }
        for c in document.children { block(c) }
        let text = blocks.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return masked.text == markdown ? text : unmask(text, masked.mask)
    }

    // MARK: Export

    /// The text the export parses for the document's body: front matter cut, every definition's lines blank (the line count is kept, so
    /// a blank line also stops a `---` under a definition from becoming an underline, as in the analyzer's parse), every other
    /// candidate protected with a backslash, and every reference replaced by its sentinel (`[` U+E003 `N-k` U+E004 `]`, brackets kept so
    /// cmark reads the text around it as before). The document's own U+E003 and U+E004 become U+FFFD, so it cannot forge a reference.
    ///
    /// `replacements` (document ranges, in order, none inside a definition or the front matter) are written in place of their text in the
    /// same pass: the formula slots (`MathExport.exported`), so that the U+E003/U+E004 they carry are not turned into U+FFFD. A
    /// replacement may run over several lines (a `$$` block becomes one line), and a protected candidate inside one is not protected.
    /// `emoji` are the analyzer's shortcodes (`MarkdownAnalysis.emoji`), written as their emoji in the same pass (syntax-extensions E5).
    static func exportText(_ text: String, table: FootnoteTable, emoji: [EmojiSpan] = [], replacements extra: [(NSRange, String)] = []) -> String {
        let src = SourceText(text)
        let firstLine = FrontMatter.endLine(in: src).map { $0 + 1 } ?? 0
        var blank = Set<Int>()
        for d in table.allDefinitions { for l in d.firstLine...d.lastLine { blank.insert(l) } }
        let starts = Set(table.allDefinitions.map(\.tokenRange.location))
        let protect = candidates(in: src, from: firstLine).map(\.bracket).filter { !starts.contains($0) }
        let exported = table.references.filter { $0.occurrence > 0 }
        return rewrite(src, lines: firstLine..<src.lineCount, blank: blank, protect: protect,
                       replacements: merged(exported.map { ($0.range, sentinel($0)) }, emoji.map { ($0.range, $0.emoji) }, extra))
    }

    /// A note's body Markdown for the export: references inside it replaced by sentinels, shortcodes by their emoji, candidates protected,
    /// and `replacements` (ranges in the note's Markdown: its formula slots, as in `exportText`) written in the same pass.
    static func exportMarkdown(of note: FootnoteNote, table: FootnoteTable, emoji: [EmojiSpan] = [], replacements extra: [(NSRange, String)] = []) -> String {
        let d = note.definition
        let body = SourceText(d.markdown)
        func inBody(_ r: NSRange) -> NSRange? {
            guard r.location >= d.range.location, NSMaxRange(r) <= NSMaxRange(d.range),
                  let a = d.bodyOffset(ofDocument: r.location), let b = d.bodyOffset(ofDocument: NSMaxRange(r)), b > a else { return nil }
            return NSRange(location: a, length: b - a)
        }
        var refs: [(NSRange, String)] = []
        for r in table.references where r.occurrence > 0 { if let b = inBody(r.range) { refs.append((b, sentinel(r))) } }
        var shortcodes: [(NSRange, String)] = []
        for e in emoji { if let b = inBody(e.range) { shortcodes.append((b, e.emoji)) } }
        let protect = candidates(in: body).map(\.bracket)
        return rewrite(body, lines: 0..<body.lineCount, blank: [], protect: protect, replacements: merged(refs, shortcodes, extra))
    }

    /// References, shortcodes and other replacements (formula slots) as one sorted list; a shortcode that overlaps a reference
    /// (`[^:tada:]`) or a formula is dropped (the analyzer never finds one inside a formula; this keeps the rewrite well formed anyway).
    private static func merged(_ refs: [(NSRange, String)], _ shortcodes: [(NSRange, String)], _ extra: [(NSRange, String)] = []) -> [(NSRange, String)] {
        let kept = shortcodes.filter { s in !(refs + extra).contains { NSIntersectionRange($0.0, s.0).length > 0 } }
        return (refs + kept + extra).sorted { $0.0.location < $1.0.location }
    }

    private static func sentinel(_ r: FootnoteReference) -> String {
        "[" + String(sentinelOpen) + "\(r.number)-\(r.occurrence)" + String(sentinelClose) + "]"
    }

    private static func rewrite(_ src: SourceText, lines: Range<Int>, blank: Set<Int>, protect: [Int], replacements: [(NSRange, String)]) -> String {
        let protectSet = Set(protect)
        var out: [UInt16] = []
        out.reserveCapacity(src.units.count + 16)
        var r = 0
        var l = lines.lowerBound
        while l < lines.upperBound {
            defer { l += 1 }
            if l > lines.lowerBound { out.append(10) }
            if blank.contains(l) { continue }
            var p = src.lineStarts[l]
            var e = src.lineContentEnds[l]
            while r < replacements.count, replacements[r].0.location < p { r += 1 }
            while p < e {
                if r < replacements.count, replacements[r].0.location == p {
                    // Directly after a `^` (a superscript's closer, `x^2^[^1]`) the sentinel's `[` is escaped: to cmark-gfm `^[` opens
                    // inline attributes, and with a second bracket pair after it (`^[^1][^2]`) it drops that pair from the tree.
                    if out.last == 94 { out.append(92) }
                    out += Array(replacements[r].1.utf16)
                    p = NSMaxRange(replacements[r].0)
                    r += 1
                    if p > e {                                   // it ran over line breaks: go on from where it ends, on that line
                        l = min(src.lineIndex(containing: p), lines.upperBound - 1)
                        e = src.lineContentEnds[l]
                    }
                    continue
                }
                if protectSet.contains(p) { out.append(92) }
                let u = src.units[p]
                out.append(u == 0xE003 || u == 0xE004 ? 0xFFFD : u)
                p += 1
            }
        }
        return String(decoding: out, as: UTF16.self)
    }
}
