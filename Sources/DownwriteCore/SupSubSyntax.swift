import Foundation
import Markdown

/// One subscript or superscript run, in the coordinates of the source it was found in (delimiters included in `range`).
struct SupSubRun: Equatable {
    enum Kind: Equatable { case sub, sup }
    var kind: Kind
    var range: NSRange
    var open: NSRange
    var close: NSRange
    /// For a superscript: which caret of the container's text each delimiter is, counting every `^` of the text nodes in document
    /// order (an image's alt text not). This is how the export finds the delimiters in its text nodes, whose strings are not the
    /// source (escapes and entities are decoded, and cmark-gfm drops text in places) and whose ranges cmark sometimes leaves out.
    var openCaret = -1
    var closeCaret = -1
}

/// Subscript and superscript shorthand (`H~2~O`, `x^2^`): the ONE recogniser. The editor (`MarkdownAnalyzer`) and the export
/// (`DocumentRenderer`) each hand it their own parsed tree and the exact text that tree was parsed from, and use the runs it returns,
/// so the two read a document the same way by construction (as `CalloutSyntax` and `TableTails` do for callouts and tables). The only
/// disagreement left is where the two trees differ, which the recogniser cannot see: the export's footnote-definition protection
/// (`DocumentHTML.protectFootnoteDefinitions`) makes a paragraph of `[^note]: E=mc^2^`, which the editor's cmark reads as a link
/// reference definition and so holds no run (spec R2, known exception).
///
/// A subscript is a cmark `Strikethrough` node: `~two words~` and `~~x~~` stay strikethrough, a single-tilde run without whitespace
/// is a subscript (R1). A superscript is found in the source text of an inline container, with what may not hold one taken out (R2).
enum SupSubSyntax {
    // MARK: Subscript (R1)

    /// Whether a strikethrough whose opening run is `open` tildes long and whose source between the delimiters is `content` is a
    /// subscript: exactly one tilde, and no space, tab or line break inside.
    static func isSubscript(open: Int, content: String) -> Bool {
        guard open == 1, !content.isEmpty else { return false }
        return !content.unicodeScalars.contains { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
    }

    /// Whether `node` is a subscript, read from `source`, the text its tree was parsed from.
    static func isSubscript(_ node: Strikethrough, in source: SourceText) -> Bool {
        isSubscript(node, positions: InlinePositions(source))
    }

    /// Whether `node` is a subscript, read from `positions.source`, the text its tree was parsed from. A block without a lone `~`
    /// costs one scan of its text and nothing else.
    static func isSubscript(_ node: Strikethrough, positions: InlinePositions) -> Bool {
        let source = positions.source
        guard positions.blockHasLoneTilde(node), !containsBreak(node), let r = positions.range(of: node) else { return false }
        var open = 0
        while open < r.length, source.units[r.location + open] == 126, open < 2 { open += 1 }
        guard open == 1, r.length >= 2 else { return false }
        return isSubscript(open: open, content: source.string(NSRange(location: r.location + 1, length: r.length - 2)))
    }

    // MARK: All runs

    /// Every subscript and superscript run in the inline container `container` (a paragraph, heading or table cell), in source order.
    static func runs(in container: Markup, source: SourceText) -> [SupSubRun] {
        let positions = InlinePositions(source)
        var out = superscripts(in: container, positions: positions)
        func walk(_ node: Markup) {
            for child in node.children {
                if let s = child as? Strikethrough, isSubscript(s, positions: positions), let r = positions.range(of: s) {
                    out.append(SupSubRun(kind: .sub, range: r, open: NSRange(location: r.location, length: 1),
                                         close: NSRange(location: NSMaxRange(r) - 1, length: 1)))
                }
                walk(child)
            }
        }
        walk(container)
        return out.sorted { $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length > $1.range.length }
    }

    // MARK: Superscript (R2)

    /// The superscript runs of the inline container `container`, read from `source`, the text its tree was parsed from. Left to right
    /// and without overlap, a run is `^`, one or more characters that are not whitespace or `^`, and `^`, where:
    /// - the whole run lies in ordinary text: code spans, raw HTML, images, inline attributes and a link's own syntax (`[`, `](dest)`,
    ///   `][ref]`, `]`) are taken out of the text first, and an autolink (`<…>`) or a bare URL is taken out whole, so a run never
    ///   spans a link boundary (it lies wholly inside one link's text or wholly outside every link) and never touches a destination;
    /// - a `^` directly after `[` (a footnote, `[^1]`) neither opens nor closes one, and neither does an escaped `\^`;
    ///   a resolved footnote reference in the export's text, `[` U+E003 `N-k` U+E004 `]` (`Footnotes.exportText`), stands where the
    ///   editor's `[^label]` is and stops a run as that `^` does, so `a^b[^1]c^` has none on both sides;
    /// - the opening `^` is not directly after another `^`;
    /// - it does not overlap math (`$…$`, `$$…$$`). Both trees were parsed from text in which `MathSyntax`'s formulas are already
    ///   masked (the analyzer's inert units, the export's `$` U+E003 n U+E004 `$` slots), so a formula's content holds no `^` and
    ///   only a run around a formula is left to refuse: the masked formulas are exempt (`maskedFormulas(in:)`), and a `$` that
    ///   `MathSyntax` does not take for a delimiter is ordinary text.
    static func superscripts(in container: Markup, source: SourceText) -> [SupSubRun] {
        superscripts(in: container, positions: InlinePositions(source))
    }

    private static let sentinel = UInt16(Footnotes.sentinelOpen.value)

    /// The formulas in `units` as `MathSyntax` left them masked, with their dollars: `$`s, then inert units (the analyzer) or
    /// U+E003 digits U+E004 (the export's slot), then `$`s.
    static func maskedFormulas(in units: [UInt16]) -> [NSRange] {
        var out: [NSRange] = []
        var i = 0
        while i < units.count {
            guard units[i] == 36 else { i += 1; continue }
            var start = i
            while i < units.count, units[i] == 36 { i += 1 }
            var j = i
            if j < units.count, units[j] == MathSyntax.inert {
                while j < units.count, units[j] == MathSyntax.inert { j += 1 }
            } else if j < units.count, units[j] == MathExport.open {
                j += 1
                while j < units.count, units[j] >= 48, units[j] <= 57 { j += 1 }
                guard j < units.count, units[j] == MathExport.close, j > i + 1 else { continue }
                j += 1
            } else { continue }
            guard j < units.count, units[j] == 36 else { i = j; continue }
            while j < units.count, units[j] == 36 { j += 1 }
            if start > 0, units[start - 1] == 36 { start -= 1 }
            out.append(NSRange(location: start, length: j - start))
            i = j
        }
        return out
    }

    /// The superscript runs of `container` (see `superscripts(in:source:)`), its nodes placed through `positions`. A container whose
    /// source has no `^` costs one scan of its text and nothing else.
    static func superscripts(in container: Markup, positions: InlinePositions) -> [SupSubRun] {
        let source = positions.source
        guard let cr = positions.range(of: container), cr.length > 0 else { return [] }
        // One pass over the text: is there a `^` at all, and could it hold math (`$`) or a bare URL (`:`, `www.`'s `.`)?
        var hasCaret = false, hasDollar = false, hasURL = false
        for i in cr.location..<NSMaxRange(cr) {
            switch source.units[i] {
            case 94: hasCaret = true
            case 36: hasDollar = true
            case 58, 46: hasURL = true
            default: break
            }
        }
        guard hasCaret else { return [] }
        let base = cr.location
        let scope = positions.scope(of: container)
        var units = Array(source.units[base..<NSMaxRange(cr)])
        var links: [NSRange] = []           // whole links, in container coordinates
        var exempt: [NSRange] = []          // no run may touch these
        func local(_ r: NSRange) -> NSRange? {
            let a = max(r.location, base), b = min(NSMaxRange(r), NSMaxRange(cr))
            return b >= a ? NSRange(location: a - base, length: b - a) : nil
        }
        func blank(_ r: NSRange) {
            guard let l = local(r) else { return }
            for i in l.location..<NSMaxRange(l) { units[i] = 1 }
        }
        func walk(_ node: Markup) {
            for child in node.children {
                switch child {
                case is InlineCode, is InlineHTML, is Image, is SymbolLink:
                    if let r = positions.range(of: child, in: scope) { blank(r) }
                case is Link, is InlineAttributes:
                    guard let r = positions.range(of: child, in: scope) else { walk(child); continue }
                    if let lr = local(r) {
                        links.append(lr)
                        // An autolink (`<https://…>`) and inline attributes (`^[text](attrs)`) hold no run at all.
                        if child is InlineAttributes || (r.length > 0 && source.units[r.location] == 60) { exempt.append(lr) }
                    }
                    let (head, text, tail) = positions.linkParts(of: child, range: r)
                    blank(head)
                    blank(tail)
                    if text.length == 0 { blank(r) }
                    walk(child)
                default:
                    walk(child)
                }
            }
        }
        walk(container)

        // Math and bare URLs, looked for only where the text could hold them.
        let text = String(decoding: units, as: UTF16.self)
        let whole = NSRange(location: 0, length: units.count)
        if hasDollar { exempt += maskedFormulas(in: units) }
        // A bare URL (outside every link) is a link whole: no run starts or ends in one.
        if hasURL {
            exempt += InlineExtensions.bareURL.matches(in: text, range: whole).map(\.range).filter { u in
                !links.contains { NSIntersectionRange($0, u).length > 0 }
            }
        }

        /// A `^` that is not a delimiter: after `[` (a footnote) or escaped by an odd number of backslashes.
        func isLiteral(_ i: Int) -> Bool {
            let p = base + i
            if p > 0, source.units[p - 1] == 91 { return true }
            var slashes = 0
            while p - slashes - 1 >= 0, source.units[p - slashes - 1] == 92 { slashes += 1 }
            return slashes % 2 == 1
        }

        /// The opening of an export reference sentinel (`[` U+E003), which takes the place of a reference's literal `^`.
        func isReferenceSentinel(_ i: Int) -> Bool {
            let p = base + i
            return units[i] == sentinel && p > 0 && source.units[p - 1] == 91
        }

        // Which source carets are carets of the tree's text, and which caret of that text each is (see `SupSubRun.openCaret`).
        let caretAt = textCarets(of: container, positions: positions, scope: scope, from: base, to: NSMaxRange(cr))

        var out: [SupSubRun] = []
        var i = 0
        while i < units.count {
            guard units[i] == 94, !isLiteral(i), base + i == 0 || source.units[base + i - 1] != 94 else { i += 1; continue }
            var j = i + 1
            while j < units.count, units[j] != 94, units[j] != 1, !isWhitespace(units[j]), !isReferenceSentinel(j) { j += 1 }
            guard j > i + 1, j < units.count, units[j] == 94, !isLiteral(j) else { i += 1; continue }
            let r = NSRange(location: i, length: j + 1 - i)
            // Both delimiters must be characters of the tree's text: cmark-gfm drops source in places (`[^1][a^2^](u)` keeps no `[a^2^]`),
            // and what is not in the tree the export cannot write.
            if !exempt.contains(where: { NSIntersectionRange($0, r).length > 0 }), let open = caretAt[base + i], let close = caretAt[base + j] {
                out.append(SupSubRun(kind: .sup, range: NSRange(location: base + i, length: r.length),
                                     open: NSRange(location: base + i, length: 1), close: NSRange(location: base + j, length: 1),
                                     openCaret: open, closeCaret: close))
            }
            i = j + 1
        }
        return out
    }

    // MARK: Helpers

    /// How many characters of the text past a choice must read on for `textCarets` to take it, and the longest stretch of dropped
    /// source it skips (a link label is at most 999 characters).
    private static let lookahead = 4
    private static let maxSkip = 1024

    /// The source offset of every caret of the container's text nodes that is a `^` in the source too, with which caret of the text it
    /// is: every `^` of the text nodes counts, in document order (an image's alt text is not text the export writes, so it is left out).
    /// Each text node is read off the source in order, from its range (or, without one, from where the previous node ended): a
    /// character the source does not have at that point (smart punctuation, a decoded entity, text cmark made up) is passed over, and a
    /// stretch of source the text does not have (an escape's backslash, text cmark-gfm dropped) is skipped, the shortest one after
    /// which the next `lookahead` characters of the text read on. An entity (`&lt;`) stands for the character it decodes to. Each
    /// choice is checked against the characters after it, so a character the source does not have where the text has it cannot carry
    /// the search over a delimiter, and a dropped stretch with a `^` in it is skipped instead of numbering every later caret one early.
    private static func textCarets(of container: Markup, positions: InlinePositions, scope: InlinePositions.Scope,
                                   from start: Int, to end: Int) -> [Int: Int] {
        let source = positions.source
        let u = source.units
        var out: [Int: Int] = [:]
        var ordinal = 0
        var cursor = start
        func walk(_ node: Markup) {
            for child in node.children {
                if child is Image { continue }
                guard let t = child as? Text else {
                    if child is InlineCode || child is InlineHTML || child is SymbolLink, let r = positions.range(of: child, in: scope) {
                        cursor = max(cursor, min(NSMaxRange(r), end))
                    }
                    walk(child)
                    continue
                }
                let string = t.string
                let range = positions.range(of: t, in: scope)
                // A text without a caret only moves the cursor on.
                guard string.utf16.contains(94) else {
                    if let range { cursor = max(cursor, min(NSMaxRange(range), end)) }
                    continue
                }
                let window: NSRange = range.map {
                    NSIntersectionRange($0, NSRange(location: start, length: end - start))
                } ?? NSRange(location: cursor, length: max(0, end - cursor))
                let text = Array(string.utf16)
                var p = window.location
                let stop = NSMaxRange(window)
                // The source lengths that read the text's character `c` at `q`: the character itself, or a backslash escape or an
                // entity that stands for it (a caret entity only for a caret; an escaped caret is never a delimiter, its length being
                // 2); 0 for none.
                func reads(_ q: Int, _ c: UInt16) -> (Int, Int) {
                    guard q < stop else { return (0, 0) }
                    // A backslash before ASCII punctuation is always an escape (cmark reads it so): it reads only the character after it.
                    if u[q] == 92, q + 1 < stop, isASCIIPunctuation(u[q + 1]) { return (0, u[q + 1] == c ? 2 : 0) }
                    let direct = u[q] == c ? 1 : 0
                    guard u[q] == 38 else { return (direct, 0) }
                    if let n = caretEntityLength(u, at: q, end: stop) { return (direct, c == 94 ? n : 0) }
                    return (direct, c != 94 ? entityLength(u, at: q, end: stop) ?? 0 : 0)
                }
                // Whether the next `n` characters of the text from `k` read off the source from `q`. Running out of source refutes
                // it unless the text runs out too.
                func aligns(_ q: Int, _ k: Int, _ n: Int) -> Bool {
                    if n == 0 || k == text.count { return true }
                    if q >= stop { return false }
                    let (a, b) = reads(q, text[k])
                    return (a > 0 && aligns(q + a, k + 1, n - 1)) || (b > 0 && aligns(q + b, k + 1, n - 1))
                }
                // The length of the first reading of `c` at `q` that the text after it agrees with, or nil.
                func reading(_ q: Int, _ k: Int) -> Int? {
                    let (a, b) = reads(q, text[k])
                    if a > 0, aligns(q + a, k + 1, lookahead) { return a }
                    if b > 0, aligns(q + b, k + 1, lookahead) { return b }
                    return nil
                }
                for k in text.indices {
                    let c = text[k]
                    let last = k + 1 == text.count
                    var match: (at: Int, length: Int)?
                    if p < stop, u[p] == c, c != 38, c != 92 {
                        // The character itself at the cursor, and no entity or escape it could be part of: nothing to weigh.
                        if c == 94 { out[p] = ordinal; ordinal += 1 }
                        p += 1
                        continue
                    }
                    let here = reads(p, c)
                    if let len = reading(p, k) ?? (here.0 > 0 ? here.0 : here.1 > 0 ? here.1 : nil) {
                        // At the cursor: the reading the text after it agrees with, or, when the text drops source a few characters
                        // on, the character itself.
                        match = (p, len)
                    } else if !last, aligns(p, k + 1, lookahead) {
                        // A character the source does not have (text cmark made up): passed over.
                    } else if !last, p < stop, aligns(p + 1, k + 1, lookahead) {
                        p += 1                                  // one the source has in another form
                    } else if !last || c == 94 {
                        // A stretch of source the text does not have (an escape's backslash, text cmark-gfm dropped, such as the
                        // second of two bracket pairs straight after a `^`): skip the shortest one after which the text reads on.
                        var q = p + 1
                        while q < min(stop, p + 1 + maxSkip) {
                            if let len = reading(q, k) { match = (q, len); break }
                            q += 1
                        }
                    }
                    if let m = match {
                        if c == 94, m.length == 1 { out[m.at] = ordinal }
                        p = m.at + m.length
                    }
                    if c == 94 { ordinal += 1 }
                }
                cursor = max(cursor, p)
            }
        }
        walk(container)
        return out
    }

    /// Whether an inline node holds a line break, which is whitespace: decided from the tree, because cmark's ranges for an inline node
    /// that runs over a line break are not usable.
    private static func containsBreak(_ node: Markup) -> Bool {
        node.children.contains { $0 is SoftBreak || $0 is LineBreak || containsBreak($0) }
    }

    /// The length of an entity at `p` that means `^` (`&#94;`, `&#x5E;`, `&Hat;`), looking no further than `end`, or nil.
    static func caretEntityLength(_ u: [UInt16], at p: Int, end: Int? = nil) -> Int? {
        let end = min(end ?? u.count, u.count)
        var q = p + 1
        guard q < end else { return nil }
        if u[q] == 35 {                                         // #
            q += 1
            let hex = q < end && (u[q] == 120 || u[q] == 88)
            if hex { q += 1 }
            var v = 0, digits = 0
            while q < end, digits < 8 {
                let c = Int(u[q])
                if (48...57).contains(c) { v = v * (hex ? 16 : 10) + c - 48 }
                else if hex, (97...102).contains(c) { v = v * 16 + c - 87 }
                else if hex, (65...70).contains(c) { v = v * 16 + c - 55 }
                else { break }
                q += 1
                digits += 1
            }
            guard digits > 0, v == 94 else { return nil }
        } else {
            let name = Array("Hat".utf16)
            guard q + name.count <= end, Array(u[q..<(q + name.count)]) == name else { return nil }
            q += name.count
        }
        guard q < end, u[q] == 59 else { return nil }           // ;
        return q + 1 - p
    }

    /// The length of something shaped like an entity at `p` (`&name;`, `&#123;`, `&#x7B;`), looking no further than `end`, or nil.
    /// Whether the name is one cmark knows does not matter: the caller only meets one where the text has a character the source does
    /// not, which an entity cmark did not decode cannot be.
    static func entityLength(_ u: [UInt16], at p: Int, end: Int) -> Int? {
        var q = p + 1
        guard q < end else { return nil }
        var digits = 0
        if u[q] == 35 {                                         // #
            q += 1
            let hex = q < end && (u[q] == 120 || u[q] == 88)
            if hex { q += 1 }
            while q < end, digits < 7 {
                let c = u[q]
                guard (48...57).contains(c) || (hex && ((97...102).contains(c) || (65...70).contains(c))) else { break }
                q += 1; digits += 1
            }
        } else {
            while q < end, digits < 32 {
                let c = u[q]
                guard (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) else { break }
                q += 1; digits += 1
            }
        }
        guard digits > 0, q < end, u[q] == 59 else { return nil }
        return q + 1 - p
    }

    /// ASCII punctuation, the characters a backslash escapes.
    private static func isASCIIPunctuation(_ c: UInt16) -> Bool {
        (33...47).contains(c) || (58...64).contains(c) || (91...96).contains(c) || (123...126).contains(c)
    }

    /// The characters a regular expression's `\s` means.
    private static func isWhitespace(_ c: UInt16) -> Bool {
        switch c {
        case 9...13, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }
}
