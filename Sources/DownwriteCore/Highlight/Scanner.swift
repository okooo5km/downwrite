import Foundation

/// UTF-16 code units the lexers compare against, by name.
enum U {
    static let tab: UInt16 = 0x09, lf: UInt16 = 0x0A, cr: UInt16 = 0x0D, space: UInt16 = 0x20
    static let bang: UInt16 = 0x21, dquote: UInt16 = 0x22, hash: UInt16 = 0x23, dollar: UInt16 = 0x24
    static let percent: UInt16 = 0x25, amp: UInt16 = 0x26, squote: UInt16 = 0x27
    static let lparen: UInt16 = 0x28, rparen: UInt16 = 0x29, star: UInt16 = 0x2A, plus: UInt16 = 0x2B
    static let comma: UInt16 = 0x2C, minus: UInt16 = 0x2D, dot: UInt16 = 0x2E, slash: UInt16 = 0x2F
    static let zero: UInt16 = 0x30, nine: UInt16 = 0x39, colon: UInt16 = 0x3A, semicolon: UInt16 = 0x3B
    static let lt: UInt16 = 0x3C, equals: UInt16 = 0x3D, gt: UInt16 = 0x3E, question: UInt16 = 0x3F
    static let at: UInt16 = 0x40, lbracket: UInt16 = 0x5B, backslash: UInt16 = 0x5C, rbracket: UInt16 = 0x5D
    static let caret: UInt16 = 0x5E, underscore: UInt16 = 0x5F, backtick: UInt16 = 0x60
    static let lbrace: UInt16 = 0x7B, pipe: UInt16 = 0x7C, rbrace: UInt16 = 0x7D, tilde: UInt16 = 0x7E

    static func isDigit(_ u: UInt16) -> Bool { u >= 0x30 && u <= 0x39 }
    static func isHexDigit(_ u: UInt16) -> Bool { isDigit(u) || (u >= 0x41 && u <= 0x46) || (u >= 0x61 && u <= 0x66) }
    static func isLetter(_ u: UInt16) -> Bool { (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) }
    static func isUpper(_ u: UInt16) -> Bool { u >= 0x41 && u <= 0x5A }
    /// Identifier characters: ASCII letters, digits, `_`, and every unit at or above 0x80, so a word never ends inside a
    /// surrogate pair or a non-ASCII letter.
    static func isIdentifierStart(_ u: UInt16) -> Bool { isLetter(u) || u == underscore || u >= 0x80 }
    static func isIdentifierPart(_ u: UInt16) -> Bool { isIdentifierStart(u) || isDigit(u) }
    static func isHighSurrogate(_ u: UInt16) -> Bool { u >= 0xD800 && u <= 0xDBFF }
    static func isLowSurrogate(_ u: UInt16) -> Bool { u >= 0xDC00 && u <= 0xDFFF }
    static func isLineBreak(_ u: UInt16) -> Bool { u == lf || u == cr }
    static func isBlank(_ u: UInt16) -> Bool { u == space || u == tab }
    static func lower(_ u: UInt16) -> UInt16 { (u >= 0x41 && u <= 0x5A) ? u + 0x20 : u }
}

/// The code's UTF-16 units, borrowed for the length of one `Highlighter.tokens` call (an unsafe buffer: a debug build
/// checks bounds but does not retain an array on every access, which made lexing several times slower there).
typealias Units = UnsafeBufferPointer<UInt16>

/// A forward cursor over the code's UTF-16 units. Every helper either consumes at least one unit or consumes nothing and
/// says so, and none of them moves backwards, so a lexer loop built from them is linear as long as each turn consumes.
struct Scanner {
    let units: Units
    var i: Int = 0
    var end: Int { units.count }

    init(_ units: Units) { self.units = units }

    var atEnd: Bool { i >= units.count }
    var current: UInt16 { units[i] }

    /// The unit `k` places ahead of the cursor, or 0 past the end.
    func peek(_ k: Int = 0) -> UInt16 {
        let j = i + k
        return j >= 0 && j < units.count ? units[j] : 0
    }

    /// Whether the units at the cursor spell `ascii` (exact case).
    func matches(_ ascii: String) -> Bool { matches(ascii, at: i) }

    func matches(_ ascii: String, at position: Int) -> Bool {
        var j = position
        for u in ascii.utf16 {
            guard j < units.count, units[j] == u else { return false }
            j += 1
        }
        return true
    }

    /// Whether the units at `position` spell `ascii` ignoring ASCII case (`ascii` given in lower case).
    func matchesIgnoringCase(_ ascii: String, at position: Int) -> Bool {
        var j = position
        for u in ascii.utf16 {
            guard j < units.count, U.lower(units[j]) == u else { return false }
            j += 1
        }
        return true
    }

    mutating func skipWhile(_ predicate: (UInt16) -> Bool) {
        while i < units.count, predicate(units[i]) { i += 1 }
    }

    /// Consumes an identifier (see `U.isIdentifierPart`) and returns its range; the cursor must be on an identifier start.
    mutating func identifier() -> Range<Int> {
        let start = i
        i += 1
        skipWhile(U.isIdentifierPart)
        return start..<i
    }

    /// The position of the end of the cursor's line (the next line break or the end of the code); does not move.
    func lineEnd(from position: Int? = nil) -> Int {
        var j = position ?? i
        while j < units.count, !U.isLineBreak(units[j]) { j += 1 }
        return j
    }

    /// Moves to the end of the line (before its line break).
    mutating func toLineEnd() {
        while i < units.count, !U.isLineBreak(units[i]) { i += 1 }
    }

    /// Consumes a quoted run whose opening delimiter is already consumed: up to and including `delimiter`, a `escape`
    /// unit skipping the unit after it (when `escape` is non-nil). A single-line run stops before a line break that is
    /// not escaped. An unclosed run ends at the end of its line or of the code.
    mutating func quoted(delimiter: UInt16, escape: UInt16? = U.backslash, multiline: Bool) {
        while i < units.count {
            let u = units[i]
            if let e = escape, u == e {
                i = min(i + 2, units.count)
                continue
            }
            if u == delimiter { i += 1; return }
            if !multiline, U.isLineBreak(u) { return }
            i += 1
        }
    }

    /// Consumes up to and including `close` (ASCII), or to the end of the code.
    mutating func until(_ close: String) {
        while i < units.count {
            if matches(close) { i += close.utf16.count; return }
            i += 1
        }
    }

    /// Consumes a comment that opens with `open` (already consumed) and may nest: a depth counter, each `open` adds one and
    /// each `close` takes one, ending at depth zero or the end of the code.
    mutating func nestedComment(open: String, close: String) {
        var depth = 1
        while i < units.count {
            if matches(close) {
                i += close.utf16.count
                depth -= 1
                if depth == 0 { return }
            } else if matches(open) {
                i += open.utf16.count
                depth += 1
            } else {
                i += 1
            }
        }
    }

    /// The text of `range` as a String, or nil when it is longer than `limit` units (no keyword is that long).
    func word(_ range: Range<Int>, limit: Int = 32, lowercased: Bool = false) -> String? {
        guard range.count <= limit else { return nil }
        if lowercased {
            return String(decoding: units[range].map(U.lower), as: UTF16.self)
        }
        return String(decoding: units[range], as: UTF16.self)
    }
}

/// Where every lexer puts its tokens. It enforces the R3 invariants whatever a lexer hands it: empty ranges and ranges that
/// are only line breaks are dropped, a range that starts before the previous token's end is clipped, ranges are clipped to
/// the code, and an edge that falls between the two halves of a surrogate pair moves forward past the pair. So the output is
/// sorted, never overlaps and never splits a pair.
struct TokenSink {
    let units: Units
    private(set) var tokens: [CodeToken] = []
    private var lastEnd = 0

    init(_ units: Units) { self.units = units }

    mutating func add(_ range: Range<Int>, _ kind: TokenKind) { add(range.lowerBound, range.upperBound, kind) }

    mutating func add(_ start: Int, _ end: Int, _ kind: TokenKind) {
        var s = max(start, lastEnd, 0)
        var e = min(end, units.count)
        if s > 0, s < units.count, U.isLowSurrogate(units[s]), U.isHighSurrogate(units[s - 1]) { s += 1 }
        if e > 0, e < units.count, U.isLowSurrogate(units[e]), U.isHighSurrogate(units[e - 1]) { e += 1 }
        guard s < e else { return }
        var onlyBreaks = true
        for j in s..<e where !U.isLineBreak(units[j]) { onlyBreaks = false; break }
        if onlyBreaks { return }
        tokens.append(CodeToken(range: NSRange(location: s, length: e - s), kind: kind))
        lastEnd = e
    }
}

/// A set of words written one string apart by spaces or line breaks (the lexers' keyword lists).
func highlightWords(_ s: String) -> Set<String> {
    Set(s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
}

extension Scanner {
    /// Whether `range` is written in constant case: a capital first, then only capitals, digits and `_`, with at least one
    /// `_` (`MAX_VALUE`, `HTTP_OK`). Such a name is a constant by convention, not a type (`URL` without `_` still is).
    func isConstantCase(_ range: Range<Int>) -> Bool {
        guard !range.isEmpty, U.isUpper(units[range.lowerBound]) else { return false }
        var underscore = false
        for j in range {
            let u = units[j]
            if u == U.underscore { underscore = true } else if !U.isUpper(u) && !U.isDigit(u) { return false }
        }
        return underscore
    }

    /// The first position at or after `position` that is not a space or tab (the end of the code at most); does not move.
    func afterBlanks(_ position: Int) -> Int {
        var j = position
        while j < units.count, U.isBlank(units[j]) { j += 1 }
        return j
    }

    /// The unit before `position`, or 0 at the start.
    func before(_ position: Int) -> UInt16 { position > 0 && position <= units.count ? units[position - 1] : 0 }

    /// A number at the cursor (a digit, or a `.` before a digit): `0x`/`0o`/`0b` forms, digits with `_` separators, a
    /// fraction, an exponent, and, when `suffix` is true, a run of ASCII letters (`1j`, `10L`, `2px`; `%` when `percent`).
    /// Consumes at least one unit.
    mutating func number(suffix: Bool, percent: Bool = false) {
        func digits(_ digit: (UInt16) -> Bool) {
            while i < units.count, digit(units[i]) || (units[i] == U.underscore && digit(peek(1))) { i += 1 }
        }
        let first = current, next = U.lower(peek(1))
        if first == U.zero, next == 0x78, U.isHexDigit(peek(2)) {
            i += 2
            digits(U.isHexDigit)
        } else if first == U.zero, next == 0x6F || next == 0x62, U.isDigit(peek(2)) {
            i += 2
            digits(U.isDigit)
        } else {
            if first == U.dot { i += 1 }
            digits(U.isDigit)
            if peek() == U.dot, U.isDigit(peek(1)) { i += 1; digits(U.isDigit) }
            if U.lower(peek()) == 0x65 {
                let sign = peek(1) == U.plus || peek(1) == U.minus
                if U.isDigit(peek(sign ? 2 : 1)) {
                    i += sign ? 2 : 1
                    digits(U.isDigit)
                }
            }
        }
        if suffix { while i < units.count, U.isLetter(units[i]) { i += 1 } }
        if percent, i < units.count, units[i] == U.percent { i += 1 }
    }

    /// Moves past one line break (`\r\n` counts as one); does nothing elsewhere.
    mutating func skipLineBreak() {
        guard i < units.count, U.isLineBreak(units[i]) else { return }
        i += (units[i] == U.cr && peek(1) == U.lf) ? 2 : 1
    }

    /// A heredoc's body, the cursor at the start of its first line: every line up to and including the terminator line,
    /// whose content is exactly `label` (after leading tabs when `tabs`, or any blanks when `blanks`). The cursor ends at
    /// the terminator line's end, before its line break, or at the end of the code when there is none. The terminator is
    /// compared once per line, at the line's start, so the cost is linear (plan D2).
    mutating func heredocBody(label: [UInt16], tabs: Bool, blanks: Bool) {
        while i < units.count {
            var k = i
            if blanks {
                while k < units.count, U.isBlank(units[k]) { k += 1 }
            } else if tabs {
                while k < units.count, units[k] == U.tab { k += 1 }
            }
            var m = 0
            while m < label.count, k + m < units.count, units[k + m] == label[m] { m += 1 }
            let after = k + m
            if m == label.count, after >= units.count || U.isLineBreak(units[after]) {
                i = after
                return
            }
            toLineEnd()
            if i >= units.count { return }
            skipLineBreak()
        }
    }
}
