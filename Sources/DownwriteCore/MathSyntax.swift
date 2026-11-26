import Foundation
import Markdown

/// One formula in a document, as `MathSyntax` decides it (spec R1 to R5).
public struct MathInfo: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// `$…$`, typeset in text style on the line.
        case inline
        /// `$$…$$` that is not a display block (text around it on its line, or inside a list item, a quote or a table cell):
        /// typeset on the line in display style.
        case inlineDisplay
        /// A display block: a top-level `$$` block (`fenced` false) or a ```` ```math ```` fence (`fenced` true).
        case block(fenced: Bool)
    }

    public var kind: Kind
    /// The whole formula, delimiters included. For a block, from the start of its first line to the end of its last line's content.
    public var range: NSRange
    /// The source between the delimiters, without the whitespace at its ends (for a fence, its content lines).
    public var sourceRange: NSRange
    /// The LaTeX handed to the typesetter: the text of `sourceRange` as typed, except that a fence's is cmark's code (no fence
    /// lines, one final line break removed) and a table cell's `\|` is the `|` the table's syntax made the author escape.
    public var source: String
    /// The first and last source line the formula occupies (0-based; the same line for inline formulas).
    public var firstLine: Int
    public var lastLine: Int

    public var isBlock: Bool { if case .block = kind { return true } else { return false } }
}

/// The one recogniser of LaTeX math (decision D1): the editor's analysis and the export decide what is math through it.
///
/// It parses the text with cmark (through `TableTails`), finds the formulas from the tree plus a line scan, replaces each formula's
/// content with as many inert UTF-16 units, and parses again, until what it finds repeats. The masked text keeps every offset, so
/// ranges in the final tree are in the document's coordinates, and cmark never sees Markdown inside a formula (R6).
enum MathSyntax {
    /// What the formulas' content becomes in the text cmark parses: one UTF-16 unit (three UTF-8 bytes, so a parse of masked text
    /// needs its own `SourceText`), neither whitespace nor punctuation, special to nothing in cmark, outside the export's U+E000–E004.
    static let inert: UInt16 = 0xE005

    /// The most parses of one text. A document without math takes one, a typical one with math two.
    static let maxPasses = 4

    struct Parsed {
        /// The final parse: its `text` is the input with every formula masked (and table tails split, as `TableTails` does).
        let tails: TableTails.Parsed
        /// The formulas, in document order; their ranges never overlap.
        let formulas: [MathInfo]
        /// How many times the text was parsed.
        let passes: Int
        /// The ranges no formula may touch in the final parse (code spans, inline HTML, autolinks, link and image tails, whole images).
        let protected: [NSRange]
        /// Whether the parsed text differs from the input in its units (masked formulas or inserted lines), so that positions in the
        /// tree must be read against `SourceText(tails.text)`, not against the input.
        let isMasked: Bool
    }

    /// Finds the formulas of `text`, which already has its front matter blanked (the analyzer's `maskFrontMatter`).
    static func parse(_ text: String, options: ParseOptions = []) -> Parsed {
        let src = SourceText(text)
        let hasDollar = src.units.contains(36)
        var tails = TableTails.parse(text, options: options)
        var finder = Finder(src: src, tails: tails, hasDollar: hasDollar)
        var found = finder.find()
        var maskedWith: [MathInfo] = []
        var previous: [MathInfo] = []
        var passes = 1
        while true {
            let wanted = found.formulas.filter { $0.kind != MathInfo.Kind.block(fenced: true) }
            if wanted == maskedWith { break }                        // the parse already reflects what it holds
            if passes >= maxPasses {
                let kept = found.formulas.filter { previous.contains($0) }
                found = Finder.Result(formulas: kept, protected: found.protected)
                break
            }
            tails = TableTails.parse(masked(src, wanted), options: options)
            maskedWith = wanted
            previous = found.formulas
            passes += 1
            finder = Finder(src: src, tails: tails, hasDollar: hasDollar)
            found = finder.find()
        }
        return Parsed(tails: tails, formulas: found.formulas, passes: passes, protected: found.protected,
                      isMasked: !maskedWith.isEmpty || !tails.inserted.isEmpty)
    }

    /// `src` with each formula's content made inert. Inline delimiters stay `$`, so emphasis flanks exactly as before; a block's
    /// first and last lines become `# ` plus inert units (pseudo-headings, which end the paragraph above and below and turn a `---`
    /// under the block into a rule), and its content lines are inert entirely, leading spaces included (so none is indented code).
    static func masked(_ src: SourceText, _ formulas: [MathInfo]) -> String {
        var u = src.units
        func blank(_ a: Int, _ b: Int) { if b > a { for i in a..<b { u[i] = inert } } }
        for f in formulas {
            switch f.kind {
            case .inline:
                blank(f.range.location + 1, NSMaxRange(f.range) - 1)
            case .inlineDisplay:
                blank(f.range.location + 2, NSMaxRange(f.range) - 2)
            case .block(fenced: false):
                for l in f.firstLine...f.lastLine {
                    let s = src.lineStarts[l], e = src.lineContentEnds[l]
                    if l == f.firstLine || l == f.lastLine, e - s >= 2 {
                        u[s] = 35; u[s + 1] = 32
                        blank(s + 2, e)
                    } else {
                        blank(s, e)
                    }
                }
            case .block(fenced: true):
                break
            }
        }
        return String(decoding: u, as: UTF16.self)
    }
}

// MARK: - Lookups

extension MarkdownAnalysis {
    /// Index into `math` of the first formula the selection touches, ends included (the rule every marker follows). The formulas are
    /// in order and do not overlap, so this is a binary search.
    public func mathIndex(touching selection: NSRange) -> Int? {
        var lo = 0, hi = math.count
        while lo < hi {                                   // the first formula that ends at or after the selection starts
            let mid = (lo + hi) / 2
            if NSMaxRange(math[mid].range) < selection.location { lo = mid + 1 } else { hi = mid }
        }
        guard lo < math.count, math[lo].range.location <= NSMaxRange(selection) else { return nil }
        return lo
    }

    /// Index into `math` of the first formula that occupies source line `line`.
    public func mathIndex(containingLine line: Int) -> Int? {
        var lo = 0, hi = math.count
        while lo < hi {                                   // the first formula that ends on or after the line
            let mid = (lo + hi) / 2
            if math[mid].lastLine < line { lo = mid + 1 } else { hi = mid }
        }
        guard lo < math.count, math[lo].firstLine <= line else { return nil }
        return lo
    }

    /// Every formula that occupies source line `line`, in order.
    public func math(onLine line: Int) -> ArraySlice<MathInfo> {
        guard let first = mathIndex(containingLine: line) else { return [] }
        var end = first + 1
        while end < math.count, math[end].firstLine <= line { end += 1 }
        return math[first..<end]
    }
}

// MARK: - Finding formulas in one parse

private struct Finder {
    let src: SourceText
    let tails: TableTails.Parsed
    let parsedSrc: SourceText
    let hasDollar: Bool
    /// Units no formula may touch: accepted blocks, then the protected inline ranges of each container.
    var mask: [Bool]
    var protected: [NSRange] = []
    var blocks: [MathInfo] = []
    var inlines: [MathInfo] = []
    /// Lines that belong to an accepted `$$` block.
    var blockLines: [Bool]

    struct Result {
        var formulas: [MathInfo]
        var protected: [NSRange]
    }

    init(src: SourceText, tails: TableTails.Parsed, hasDollar: Bool) {
        self.src = src
        self.tails = tails
        let sameUnits = tails.inserted.isEmpty && tails.text.utf16.count == src.length && !tails.text.utf16.contains(MathSyntax.inert)
        parsedSrc = sameUnits ? src : SourceText(tails.text)
        self.hasDollar = hasDollar
        mask = hasDollar ? [Bool](repeating: false, count: src.length) : []
        blockLines = [Bool](repeating: false, count: src.lineCount)
    }

    mutating func find() -> Result {
        let document = tails.document
        var fences: [MathInfo] = []
        if hasDollar { findBlocks(in: document) }
        for child in document.children {
            if let c = child as? CodeBlock, let f = fence(c) { fences.append(f) }
        }
        if hasDollar { walk(document, inCell: false) }
        let all = (blocks + fences + inlines).sorted { $0.range.location < $1.range.location }
        return Result(formulas: all, protected: protected)
    }

    // MARK: Positions

    private func range(of node: Markup) -> NSRange? {
        guard let r = node.range else { return nil }
        let s = tails.original(parsedSrc.offset(line: r.lowerBound.line, column: r.lowerBound.column), parsed: parsedSrc, source: src)
        let e = tails.original(parsedSrc.offset(line: r.upperBound.line, column: r.upperBound.column), parsed: parsedSrc, source: src)
        return NSRange(location: s, length: max(0, e - s))
    }

    private func lineSpan(_ r: NSRange) -> ClosedRange<Int> {
        let a = src.lineIndex(containing: r.location)
        let b = src.lineIndex(containing: max(r.location, NSMaxRange(r) - 1))
        return a...max(a, b)
    }

    private func isBlank(_ a: Int, _ b: Int) -> Bool {
        var p = a
        while p < b {
            let c = src.units[p]
            if c != 32, c != 9, c != 10, c != 13 { return false }
            p += 1
        }
        return true
    }

    /// `a..<b` without the spaces, tabs and line breaks at its ends.
    private func trimmed(_ a: Int, _ b: Int) -> NSRange {
        var s = a, e = b
        func ws(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }
        while s < e, ws(src.units[s]) { s += 1 }
        while e > s, ws(src.units[e - 1]) { e -= 1 }
        return NSRange(location: s, length: e - s)
    }

    // MARK: Display blocks (R3)

    /// Accepts each `$$` candidate whose opener line lies in a top-level paragraph or heading of this parse (so not in a quote, a
    /// list item, a lazy continuation of either, an HTML block or code), scanning the lines in order.
    private mutating func findBlocks(in document: Document) {
        var topLevel = [Bool](repeating: false, count: src.lineCount)
        for child in document.children where child is Paragraph || child is Heading {
            guard let r = range(of: child) else { continue }
            for l in lineSpan(r) { topLevel[l] = true }
        }
        var l = 0
        while l < src.lineCount {
            guard topLevel[l], let block = candidate(at: l) else { l += 1; continue }
            blocks.append(block)
            for k in block.firstLine...block.lastLine { blockLines[k] = true }
            for p in block.range.location..<NSMaxRange(block.range) { mask[p] = true }
            l = block.lastLine + 1
        }
    }

    /// A `$$` block starting on line `l`, read from the text alone: the line starts (after at most three spaces) with `$$` and has no
    /// other unescaped `$$` except at its end; it closes on itself (`$$ x $$`) or on the first later line whose content ends with an
    /// unescaped `$$`, with no blank line before it; the content between is not blank.
    private func candidate(at l: Int) -> MathInfo? {
        let u = src.units
        let start = src.lineStarts[l], end = src.lineContentEnds[l]
        var p = start
        while p < end, u[p] == 32, p - start < 3 { p += 1 }
        guard p + 1 < end, u[p] == 36, u[p + 1] == 36 else { return nil }
        let open = p + 2
        var e = end
        while e > open, src.isSpaceOrTab(e - 1) { e -= 1 }
        let closesHere = e - open >= 2 && u[e - 1] == 36 && u[e - 2] == 36 && u[e - 3] != 92
        let limit = closesHere ? e - 2 : e
        var q = open
        while q + 1 < limit {
            if u[q] == 36, u[q + 1] == 36, u[q - 1] != 92 { return nil }
            q += 1
        }
        if closesHere {
            guard !isBlank(open, e - 2) else { return nil }
            return block(lines: l...l, open: open, close: e - 2)
        }
        var k = l + 1
        while k < src.lineCount {
            let ks = src.lineStarts[k]
            var ke = src.lineContentEnds[k]
            while ke > ks, src.isSpaceOrTab(ke - 1) { ke -= 1 }
            if ke == ks { return nil }                                  // a blank line: never closed
            if ke - ks >= 2, u[ke - 1] == 36, u[ke - 2] == 36, ke - 3 < ks || u[ke - 3] != 92 {
                guard !isBlank(open, ke - 2) else { return nil }
                return block(lines: l...k, open: open, close: ke - 2)
            }
            k += 1
        }
        return nil
    }

    private func block(lines: ClosedRange<Int>, open: Int, close: Int) -> MathInfo {
        let start = src.lineStarts[lines.lowerBound]
        let source = trimmed(open, close)
        return MathInfo(kind: .block(fenced: false),
                        range: NSRange(location: start, length: src.lineContentEnds[lines.upperBound] - start),
                        sourceRange: source, source: src.string(source), firstLine: lines.lowerBound, lastLine: lines.upperBound)
    }

    // MARK: Fences (R4)

    /// A top-level fenced code block whose info string's first word is `math` in ASCII case and whose code is not blank.
    private func fence(_ c: CodeBlock) -> MathInfo? {
        guard let word = (c.language ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "{" }).first,
              word.utf8.count == 4, word.utf8.elementsEqual("math".utf8, by: { $0 | 0x20 == $1 }),
              let r = range(of: c) else { return nil }
        let ls = lineSpan(r)
        guard !blockLines[ls.lowerBound] else { return nil }
        let u = src.units
        var first = src.lineStarts[ls.lowerBound]
        let end0 = src.lineContentEnds[ls.lowerBound]
        while first < end0, src.isSpaceOrTab(first) { first += 1 }
        guard first < end0, u[first] == 96 || u[first] == 126 else { return nil }   // an indented block has no info string anyway
        let fenceChar = u[first]
        var q = first
        while q < end0, u[q] == fenceChar { q += 1 }
        let fenceLen = q - first
        var code = c.code
        if code.last == "\n" || code.last == "\r\n" { code.removeLast() }
        guard !code.allSatisfy({ $0.isWhitespace }) else { return nil }
        let l0 = ls.lowerBound, l1 = ls.upperBound
        var innerEnd = l1
        if l1 > l0 {
            var cf = src.lineStarts[l1]
            let ce = src.lineContentEnds[l1]
            while cf < ce, src.isSpaceOrTab(cf) { cf += 1 }
            var t = cf
            while t < ce, u[t] == fenceChar { t += 1 }
            let run = t - cf
            while t < ce, src.isSpaceOrTab(t) { t += 1 }
            if run >= fenceLen, t == ce { innerEnd = l1 - 1 }
        }
        guard innerEnd > l0 else { return nil }
        let start = src.lineStarts[l0]
        let sourceStart = src.lineStarts[l0 + 1]
        return MathInfo(kind: .block(fenced: true),
                        range: NSRange(location: start, length: src.lineContentEnds[l1] - start),
                        sourceRange: NSRange(location: sourceStart, length: src.lineContentEnds[innerEnd] - sourceStart),
                        source: code, firstLine: l0, lastLine: l1)
    }

    // MARK: Inline (R1, R2)

    private mutating func walk(_ node: Markup, inCell: Bool) {
        for child in node.children {
            switch child {
            case is Paragraph, is Heading: scan(child, inCell: false)
            case is Table.Cell: scan(child, inCell: true)
            case is CodeBlock, is HTMLBlock, is ThematicBreak: break
            default: walk(child, inCell: inCell)
            }
        }
    }

    private mutating func protect(_ r: NSRange) {
        guard r.length > 0 else { return }
        protected.append(r)
        let a = max(0, r.location), b = min(mask.count, NSMaxRange(r))
        if b > a { for p in a..<b { mask[p] = true } }
    }

    /// Code spans, inline HTML, autolinks, whole images, symbol links and the `](…)` tail of every link: no formula may touch them.
    private mutating func collectProtected(_ node: Markup) {
        for child in node.children {
            switch child {
            case is InlineCode, is InlineHTML, is SymbolLink, is Image:
                if let r = range(of: child) { protect(r) }
            case let link as Link:
                guard let r = range(of: link) else { collectProtected(link); continue }
                if r.length > 0, src.units[r.location] == 60 { protect(r); continue }      // `<…>` autolink
                protect(tail(of: link, r))
                collectProtected(link)
            default:
                collectProtected(child)
            }
        }
    }

    /// The `](dest "title")` (or `][ref]`) after a link's text, derived from its children as the analyzer does.
    private func tail(of node: Markup, _ r: NSRange) -> NSRange {
        let kids = Array(node.children)
        var lastEnd: Int
        if let l = kids.last, let lr = range(of: l) { lastEnd = NSMaxRange(lr) } else { lastEnd = r.location + 1 }
        lastEnd = max(r.location, min(lastEnd, NSMaxRange(r)))
        return NSRange(location: lastEnd, length: NSMaxRange(r) - lastEnd)
    }

    private mutating func scan(_ container: Markup, inCell: Bool) {
        guard let cr = range(of: container), cr.length > 0 else { return }
        let end = NSMaxRange(cr)
        guard src.units[cr.location..<end].contains(36) else { return }
        collectProtected(container)
        var closers = Closers()
        var p = cr.location
        while p < end {
            guard src.units[p] == 36, !mask[p], let f = formula(at: p, end: end, closers: &closers) else { p += 1; continue }
            if (f.range.location..<NSMaxRange(f.range)).contains(where: { mask[$0] }) { p += 1; continue }
            var info = f
            if inCell, info.source.contains("\\|") { info.source = info.source.replacingOccurrences(of: "\\|", with: "|") }
            inlines.append(info)
            p = NSMaxRange(f.range)
        }
    }

    /// The first `$` not preceded by a backslash (or the first such `$$`) at or after a position on its line. It does not depend on
    /// the opener, so the answer only moves forward as the openers do: one cached answer keeps a line of many `$` linear.
    private struct Closers {
        var single = Cache()
        var double = Cache()
        struct Cache {
            var from = Int.max
            /// The closer found from `from`, or nil when the line (or the container) ends at `stop` first.
            var at: Int?
            var stop = -1
            func answer(_ p: Int) -> Int?? {
                guard p >= from else { return nil }
                if let at { return p <= at ? .some(at) : nil }
                return p <= stop ? .some(nil) : nil
            }
        }
    }

    private func isLineBreak(_ c: UInt16) -> Bool { c == 10 || c == 13 }

    /// Whether the unescaped `$` at `q` may close `$…$`.
    private func closesSingle(_ q: Int) -> Bool {
        if let before = scalar(before: q), before.properties.isWhitespace { return false }
        if let after = scalar(at: q + 1), after == "$" || Self.isASCIILetterOrDigit(after) { return false }
        return true
    }

    private func closesDouble(_ q: Int, end: Int) -> Bool {
        q + 1 < end && src.units[q + 1] == 36 && src.units[q - 1] != 92
    }

    private func firstCloser(from p: Int, end: Int, cache: inout Closers.Cache, double: Bool) -> Int? {
        if let known = cache.answer(p) { return known }
        var q = p
        while q < end, !isLineBreak(src.units[q]) {
            if src.units[q] == 36, double ? closesDouble(q, end: end) : src.units[q - 1] != 92 {
                cache = Closers.Cache(from: p, at: q, stop: q)
                return q
            }
            q += 1
        }
        cache = Closers.Cache(from: p, at: nil, stop: q)
        return nil
    }

    /// The formula opening at the `$` at `p`, if any. `$$` is tried first (R2: non-blank content, no line break, closed by the first
    /// `$$` not preceded by a backslash); otherwise R1 on scalars: the opener is not preceded by `\`, `$`, an ASCII letter or digit and
    /// not followed by whitespace or `$`; it ends at the next `$` not preceded by `\`, which must not be preceded by whitespace
    /// nor followed by `$`, an ASCII letter or digit. A formula holds no unescaped `$`, so `$5 or $x$` is a price and a formula, as before.
    /// (R1 says "the first closing `$` that qualifies"; read that way `$5 or $x$` would be one formula, `5 or $x`.)
    private func formula(at p: Int, end: Int, closers: inout Closers) -> MathInfo? {
        let u = src.units
        let before = scalar(before: p)
        if before == "\\" { return nil }
        if p + 1 < end, u[p + 1] == 36 {
            guard let q = firstCloser(from: p + 2, end: end, cache: &closers.double, double: true), !isBlank(p + 2, q) else { return nil }
            return inline(.inlineDisplay, range: NSRange(location: p, length: q + 2 - p), content: trimmed(p + 2, q))
        }
        if let before, before == "$" || Self.isASCIILetterOrDigit(before) { return nil }
        guard p + 1 < end, let after = scalar(at: p + 1), !after.properties.isWhitespace, after != "$" else { return nil }
        guard let q = firstCloser(from: p + 1, end: end, cache: &closers.single, double: false), q > p + 1, closesSingle(q) else { return nil }
        return inline(.inline, range: NSRange(location: p, length: q + 1 - p), content: NSRange(location: p + 1, length: q - p - 1))
    }

    private func inline(_ kind: MathInfo.Kind, range: NSRange, content: NSRange) -> MathInfo {
        let line = src.lineIndex(containing: range.location)
        return MathInfo(kind: kind, range: range, sourceRange: content, source: src.string(content), firstLine: line, lastLine: line)
    }

    // MARK: Scalars

    private func scalar(at i: Int) -> Unicode.Scalar? {
        let u = src.units
        guard i >= 0, i < u.count else { return nil }
        let c = u[i]
        if c >= 0xD800, c < 0xDC00, i + 1 < u.count, u[i + 1] >= 0xDC00, u[i + 1] < 0xE000 {
            return Unicode.Scalar(0x10000 + ((UInt32(c) - 0xD800) << 10) + (UInt32(u[i + 1]) - 0xDC00))
        }
        return Unicode.Scalar(UInt32(c))
    }

    private func scalar(before i: Int) -> Unicode.Scalar? {
        let u = src.units
        guard i > 0, i <= u.count else { return nil }
        let c = u[i - 1]
        if c >= 0xDC00, c < 0xE000, i >= 2, u[i - 2] >= 0xD800, u[i - 2] < 0xDC00 { return scalar(at: i - 2) }
        return Unicode.Scalar(UInt32(c))
    }

    /// Only ASCII letters and digits block a delimiter (R1): `US$5` and `10$x` are text, but Chinese written against a formula with
    /// no space, `设$x$为实数`, is math, as are full-width punctuation neighbours.
    static func isASCIILetterOrDigit(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
        default: return false
        }
    }
}

// MARK: - Limits (D8)

/// The bounded work of typesetting: a formula over these limits is never handed to the typesetter (deeply nested LaTeX makes it
/// slow without bound: `\sqrt{` nested 1,000 deep took 9 s in the probe, 32 deep under 10 ms).
public enum MathLimits {
    /// The longest source, in UTF-16 units.
    public static let maxLength = 4096
    /// The deepest nesting of `{`, `\left` and `\begin`, counted together.
    public static let maxDepth = 32

    public enum Violation: Equatable, Sendable {
        case tooLong
        case tooDeep
    }

    /// Why `source` must not be typeset, or nil when it may be. `\{` and `\}` are delimiters, not groups; `\right` and `\end` close
    /// what `\left` and `\begin` opened.
    public static func check(_ source: String) -> Violation? {
        let u = Array(source.utf16)
        if u.count > maxLength { return .tooLong }
        var depth = 0
        var i = 0
        func word(at j: Int) -> String {
            var k = j
            while k < u.count, (u[k] >= 65 && u[k] <= 90) || (u[k] >= 97 && u[k] <= 122) { k += 1 }
            return String(decoding: u[j..<k], as: UTF16.self)
        }
        while i < u.count {
            switch u[i] {
            case 92:                                                     // backslash
                guard i + 1 < u.count else { i += 1; continue }
                let name = word(at: i + 1)
                if name.isEmpty { i += 2; continue }                     // `\{`, `\}`, `\\`, `\,` …
                if name == "left" || name == "begin" { depth += 1 }
                if name == "right" || name == "end" { depth -= 1 }
                i += 1 + name.utf16.count
            case 123: depth += 1; i += 1
            case 125: depth -= 1; i += 1
            default: i += 1
            }
            if depth > maxDepth { return .tooDeep }
        }
        return nil
    }
}
