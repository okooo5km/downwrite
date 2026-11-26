import Foundation

// JSON, YAML and TOML (plan D3). Each is one forward pass: every turn of a loop consumes at least one unit, and the only
// look-ahead is over a run (blanks after a string, a key before `=`) that the scan then consumes, so each is linear in the
// length of the code (plan D2).

// MARK: - JSON

enum JSONLexer {
    static func lex(_ units: Units, into sink: inout TokenSink) {
        var s = Scanner(units)
        while !s.atEnd {
            let u = s.current
            let start = s.i
            if u == U.slash, s.peek(1) == U.slash {
                s.toLineEnd()
                sink.add(start, s.i, .comment)
                continue
            }
            if u == U.slash, s.peek(1) == U.star {
                s.i += 2
                s.until("*/")
                sink.add(start, s.i, .comment)
                continue
            }
            if u == U.dquote || u == U.squote {
                s.i += 1
                s.quoted(delimiter: u, multiline: false)
                sink.add(start, s.i, followedByColon(s, s.i) ? .property : .string)
                continue
            }
            let sign = u == U.minus || u == U.plus
            if U.isDigit(u) || (sign && (U.isDigit(s.peek(1)) || (s.peek(1) == U.dot && U.isDigit(s.peek(2)))))
                || (u == U.dot && U.isDigit(s.peek(1))) {
                if sign { s.i += 1 }
                s.number(suffix: false)
                sink.add(start, s.i, .number)
                continue
            }
            if U.isIdentifierStart(u) || u == U.dollar {
                // Bare words: the three literals, JSON5's `Infinity` and `NaN`, and JSON5's unquoted keys.
                s.i += 1
                s.skipWhile { U.isIdentifierPart($0) || $0 == U.dollar }
                switch s.word(start..<s.i) {
                case "true", "false", "null": sink.add(start, s.i, .constant)
                case "Infinity", "NaN": sink.add(start, s.i, .number)
                default: if followedByColon(s, s.i) { sink.add(start, s.i, .property) }
                }
                continue
            }
            s.i += 1
        }
    }

    /// Whether the first unit after `p` that is not a blank or a line break is `:` (a key). The blanks looked at here are
    /// the ones the scan consumes next, so the look-ahead adds no more than one more look at each.
    private static func followedByColon(_ s: Scanner, _ p: Int) -> Bool {
        var j = p
        while j < s.end, U.isBlank(s.units[j]) || U.isLineBreak(s.units[j]) { j += 1 }
        return j < s.end && s.units[j] == U.colon
    }
}

// MARK: - YAML

enum YAMLLexer {
    static func lex(_ units: Units, into sink: inout TokenSink) {
        var s = Scanner(units)
        // Inside a `|` or `>` block scalar: the indentation of the line that opened it; more indented lines (and blank
        // lines) belong to it.
        var block: Int?
        var opensBlock = false
        var lineIndent = 0
        var flow = 0
        var lineStart = true
        while !s.atEnd {
            if lineStart {
                lineStart = false
                let ls = s.i
                s.skipWhile { $0 == U.space }
                lineIndent = s.i - ls
                if let parent = block {
                    if s.atEnd || U.isLineBreak(s.current) { continue }
                    if lineIndent > parent || U.isBlank(s.current) {
                        let content = s.i
                        s.toLineEnd()
                        sink.add(content, s.i, .string)
                        continue
                    }
                    block = nil
                }
                if lineIndent == 0, flow == 0 {
                    if (s.matches("---") || s.matches("...")), s.i + 3 >= s.end || U.isBlank(s.peek(3)) || U.isLineBreak(s.peek(3)) {
                        sink.add(s.i, s.i + 3, .meta)
                        s.i += 3
                        continue
                    }
                    if s.current == U.percent {
                        let start = s.i
                        s.toLineEnd()
                        sink.add(start, s.i, .meta)
                        continue
                    }
                }
                continue
            }
            let u = s.current
            if U.isLineBreak(u) {
                s.skipLineBreak()
                lineStart = true
                if opensBlock { block = lineIndent; opensBlock = false }
                continue
            }
            if U.isBlank(u) { s.i += 1; continue }
            let start = s.i
            let next = s.peek(1)
            let nextEndsWord = s.i + 1 >= s.end || U.isBlank(next) || U.isLineBreak(next)
            if u == U.hash, start == 0 || U.isBlank(s.before(start)) || U.isLineBreak(s.before(start)) {
                s.toLineEnd()
                sink.add(start, s.i, .comment)
                continue
            }
            switch u {
            case U.minus where nextEndsWord, U.question where nextEndsWord:
                s.i += 1  // a sequence entry or a complex key
                continue
            case U.colon where nextEndsWord || (flow > 0 && isFlowIndicator(next)):
                s.i += 1
                continue
            case U.lbracket, U.lbrace:
                flow += 1
                s.i += 1
                continue
            case U.rbracket, U.rbrace:
                flow = max(0, flow - 1)
                s.i += 1
                continue
            case U.comma where flow > 0:
                s.i += 1
                continue
            case U.amp, U.star, U.bang:
                // An anchor, an alias or a tag: to the next blank (or flow indicator).
                s.i += 1
                s.skipWhile { !U.isBlank($0) && !U.isLineBreak($0) && !(flow > 0 && isFlowIndicator($0)) }
                sink.add(start, s.i, .meta)
                continue
            case U.pipe where flow == 0, U.gt where flow == 0:
                if blockIndicator(&s) {
                    opensBlock = true
                    continue
                }
            case U.dquote:
                s.i += 1
                s.quoted(delimiter: U.dquote, multiline: true)
                sink.add(start, s.i, isKey(s, s.i, flow: flow) ? .property : .string)
                continue
            case U.squote:
                s.i += 1
                while !s.atEnd {
                    if s.current == U.squote {
                        if s.peek(1) == U.squote { s.i += 2; continue }
                        s.i += 1
                        break
                    }
                    s.i += 1
                }
                sink.add(start, s.i, isKey(s, s.i, flow: flow) ? .property : .string)
                continue
            default:
                break
            }
            plainScalar(&s, flow: flow, into: &sink)
        }
    }

    private static func isFlowIndicator(_ u: UInt16) -> Bool {
        u == U.comma || u == U.lbracket || u == U.rbracket || u == U.lbrace || u == U.rbrace
    }

    /// `|` or `>` with optional indentation and chomping indicators, then only blanks or a comment: a block scalar.
    /// Consumes the indicator and returns true, or consumes nothing and returns false.
    private static func blockIndicator(_ s: inout Scanner) -> Bool {
        var j = s.i + 1
        while j < s.end, U.isDigit(s.units[j]) || s.units[j] == U.plus || s.units[j] == U.minus { j += 1 }
        let indicatorsEnd = j
        while j < s.end, U.isBlank(s.units[j]) { j += 1 }
        guard j >= s.end || U.isLineBreak(s.units[j]) || (s.units[j] == U.hash && j > indicatorsEnd) else { return false }
        s.i = indicatorsEnd
        return true
    }

    /// Whether `:` follows `p` after blanks and is a mapping colon (followed by a blank, the line's end, or in flow
    /// collections a flow indicator).
    private static func isKey(_ s: Scanner, _ p: Int, flow: Int) -> Bool {
        let j = s.afterBlanks(p)
        guard j < s.end, s.units[j] == U.colon else { return false }
        let n = j + 1 < s.end ? s.units[j + 1] : U.lf
        return U.isBlank(n) || U.isLineBreak(n) || (flow > 0 && isFlowIndicator(n))
    }

    /// A plain scalar, to `: `, ` #`, the line's end or (in flow collections) a flow indicator. Before a mapping colon it
    /// is a key (`property`); otherwise numbers are `number` and `true`/`false`/`null`/`yes`/`no`/`~` are `constant`.
    private static func plainScalar(_ s: inout Scanner, flow: Int, into sink: inout TokenSink) {
        let start = s.i
        var isKey = false
        while !s.atEnd {
            let u = s.current
            if U.isLineBreak(u) { break }
            if u == U.colon {
                let n = s.i + 1 < s.end ? s.peek(1) : U.lf
                if U.isBlank(n) || U.isLineBreak(n) || (flow > 0 && isFlowIndicator(n)) { isKey = true; break }
            }
            if u == U.hash, U.isBlank(s.before(s.i)) { break }
            if flow > 0, isFlowIndicator(u) { break }
            s.i += 1
        }
        var end = s.i
        while end > start, U.isBlank(s.units[end - 1]) { end -= 1 }
        guard end > start else {
            if s.i == start { s.i += 1 }
            return
        }
        if isKey { sink.add(start, end, .property); return }
        if let kind = scalarKind(s, start..<end) { sink.add(start, end, kind) }
    }

    /// `number` for YAML numbers (`12`, `-1.5e3`, `0x1F`, `0o17`, `.inf`, `-.nan`), `constant` for the booleans and nulls.
    private static func scalarKind(_ s: Scanner, _ range: Range<Int>) -> TokenKind? {
        guard let word = s.word(range, lowercased: true) else { return nil }
        if ["true", "false", "null", "yes", "no", "~"].contains(word) { return .constant }
        if [".inf", "+.inf", "-.inf", ".nan"].contains(word) { return .number }
        var u = Array(word.utf16)
        if u.first == U.plus || u.first == U.minus { u.removeFirst() }
        guard let first = u.first else { return nil }
        if u.count > 2, first == U.zero, u[1] == 0x78 { return u.dropFirst(2).allSatisfy(U.isHexDigit) ? .number : nil }
        if u.count > 2, first == U.zero, u[1] == 0x6F { return u.dropFirst(2).allSatisfy { $0 >= 0x30 && $0 <= 0x37 } ? .number : nil }
        // digits [. digits] [e [+-] digits], with `_` between digits
        var k = 0, digits = 0
        func run() { while k < u.count, U.isDigit(u[k]) || (u[k] == U.underscore && digits > 0) { if U.isDigit(u[k]) { digits += 1 }; k += 1 } }
        run()
        if k < u.count, u[k] == U.dot { k += 1; run() }
        guard digits > 0 else { return nil }
        if k < u.count, u[k] == 0x65 {
            k += 1
            if k < u.count, u[k] == U.plus || u[k] == U.minus { k += 1 }
            let before = digits
            run()
            guard digits > before else { return nil }
        }
        return k == u.count ? .number : nil
    }
}

// MARK: - TOML

enum TOMLLexer {
    static func lex(_ units: Units, into sink: inout TokenSink) {
        var s = Scanner(units)
        var open: [UInt16] = []  // `[` and `{` of the values being read
        var keyPosition = true
        var lineStart = true
        while !s.atEnd {
            let u = s.current
            if U.isLineBreak(u) {
                s.i += 1
                if open.isEmpty { keyPosition = true; lineStart = true }
                continue
            }
            if U.isBlank(u) { s.i += 1; continue }
            let start = s.i
            let first = lineStart
            lineStart = false
            if u == U.hash {
                s.toLineEnd()
                sink.add(start, s.i, .comment)
                continue
            }
            if first, open.isEmpty, u == U.lbracket {
                // `[table]` or `[[array.of.tables]]`: the whole header.
                let double = s.peek(1) == U.lbracket
                s.i += double ? 2 : 1
                while !s.atEnd, !U.isLineBreak(s.current) {
                    let v = s.current
                    if v == U.dquote || v == U.squote {
                        s.i += 1
                        s.quoted(delimiter: v, escape: v == U.dquote ? U.backslash : nil, multiline: false)
                        continue
                    }
                    if v == U.hash { break }
                    s.i += 1
                    if v == U.rbracket {
                        if double, s.peek() == U.rbracket { s.i += 1 }
                        break
                    }
                }
                sink.add(start, s.i, .property)
                keyPosition = false
                continue
            }
            if keyPosition {
                keyPosition = false
                if let end = keyEnd(s, from: start) {
                    sink.add(start, end, .property)
                    s.i = end
                    continue
                }
            }
            switch u {
            case U.dquote, U.squote:
                string(&s, quote: u)
                sink.add(start, s.i, .string)
            case U.lbracket:
                open.append(u)
                s.i += 1
            case U.lbrace:
                open.append(u)
                keyPosition = true
                s.i += 1
            case U.rbracket, U.rbrace:
                if !open.isEmpty { open.removeLast() }
                s.i += 1
            case U.comma:
                keyPosition = open.last == U.lbrace
                s.i += 1
            default:
                if isBare(u) || u == U.plus {
                    bareValue(&s, into: &sink)
                } else {
                    s.i += 1
                }
            }
        }
    }

    private static func isBare(_ u: UInt16) -> Bool { U.isLetter(u) || U.isDigit(u) || u == U.underscore || u == U.minus }

    /// The end of a key (bare or quoted parts joined by `.`) at `p` that is followed by `=`, or nil. Scans only to the
    /// first unit that cannot be part of a key, which is before the next key position, so a failed try costs at most one
    /// more look at the units the scan then reads as a value.
    private static func keyEnd(_ s: Scanner, from p: Int) -> Int? {
        var j = p
        while j < s.end {
            let u = s.units[j]
            if u == U.dquote || u == U.squote {
                j += 1
                while j < s.end, s.units[j] != u, !U.isLineBreak(s.units[j]) {
                    j += (u == U.dquote && s.units[j] == U.backslash) ? 2 : 1
                }
                guard j < s.end, s.units[j] == u else { return nil }
                j += 1
            } else if isBare(u) {
                while j < s.end, isBare(s.units[j]) { j += 1 }
            } else {
                return nil
            }
            let partEnd = j
            let k = s.afterBlanks(j)
            guard k < s.end else { return nil }
            if s.units[k] == U.equals { return partEnd }
            guard s.units[k] == U.dot else { return nil }
            j = s.afterBlanks(k + 1)
        }
        return nil
    }

    /// The four string forms: `"…"` and `"""…"""` with escapes, `'…'` and `'''…'''` without. The cursor on the quote.
    private static func string(_ s: inout Scanner, quote q: UInt16) {
        let escape: UInt16? = q == U.dquote ? U.backslash : nil
        if s.peek(1) == q, s.peek(2) == q {
            s.i += 3
            while !s.atEnd {
                let u = s.current
                if let e = escape, u == e { s.i = min(s.i + 2, s.end); continue }
                if u == q, s.peek(1) == q, s.peek(2) == q {
                    s.i += 3
                    // Up to two more quotes belong to the content (`""""a"""""`).
                    if s.peek() == q { s.i += 1; if s.peek() == q { s.i += 1 } }
                    return
                }
                s.i += 1
            }
            return
        }
        s.i += 1
        s.quoted(delimiter: q, escape: escape, multiline: false)
    }

    /// A bare value: `true`/`false` as `constant`; numbers, `inf`, `nan`, dates and times as `number`.
    private static func bareValue(_ s: inout Scanner, into sink: inout TokenSink) {
        let start = s.i
        func isValueUnit(_ u: UInt16) -> Bool { isBare(u) || u == U.dot || u == U.colon || u == U.plus }
        s.skipWhile(isValueUnit)
        // A date and a time may be separated by a space: `1979-05-27 07:32:00`.
        if s.i - start == 10, s.units[start + 4] == U.minus, s.units[start + 7] == U.minus, s.peek() == U.space,
           U.isDigit(s.peek(1)), U.isDigit(s.peek(2)), s.peek(3) == U.colon {
            s.i += 1
            s.skipWhile(isValueUnit)
        }
        let first = s.units[start]
        guard let word = s.word(start..<s.i, limit: 64) else { return }
        if word == "true" || word == "false" {
            sink.add(start, s.i, .constant)
        } else if U.isDigit(first) || ["inf", "nan", "+inf", "-inf", "+nan", "-nan"].contains(word)
                    || ((first == U.plus || first == U.minus) && s.i - start > 1 && U.isDigit(s.units[start + 1])) {
            sink.add(start, s.i, .number)
        }
    }
}
