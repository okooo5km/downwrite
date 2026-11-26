import Foundation

/// What one C-family language looks like to the shared lexer (plan D3). The languages differ mostly in their word lists
/// and string forms; everything here is a switch the lexer reads, so the linear-time and invariant arguments are made once.
///
/// A class, not a struct: the lexer reads a dozen of these switches per unit, and a debug build copied a struct with all its
/// sets on every read. Specs are built once (`Languages.swift`) and never changed afterwards.
final class CLikeSpec: @unchecked Sendable {
    /// What opens an interpolation inside a string: Swift `\(…)`, Kotlin and JavaScript templates `${…}`, PHP `{$…}` and `${…}`.
    enum Interpolation { case none, swift, dollarBrace, php }
    enum SingleQuote { case none, character, string(multiline: Bool) }
    enum Backtick { case none, rawString, template, identifier, string }
    enum Declares { case function, type }

    var keywords: Set<String> = []
    var types: Set<String> = []
    var constants: Set<String> = []
    /// Keywords that stay keywords after a `.` (`x.await` in Rust, `.self` and `.init` in Swift); every other word after a
    /// single `.` is a member name and is never a keyword or constant.
    var memberKeywords: Set<String> = []
    /// PHP: a word after `->` is a member too (`$q->list()`).
    var arrowMembers = false
    /// PHP: words are looked up lower-cased (the sets hold lower-case words).
    var caseInsensitiveWords = false
    /// Words that name the next identifier: `func foo` makes `foo` a function, `struct foo` makes it a type.
    var declarers: [String: Declares] = [:]

    var nestedBlockComments = false
    var hashLineComments = false
    var doubleQuoteMultiline = false
    var interpolation: Interpolation = .none
    var singleQuote: SingleQuote = .none
    var backtick: Backtick = .none
    /// `"""…"""`, and whether `\` escapes inside it (Kotlin's raw strings have no escapes).
    var tripleQuotes = false
    var tripleQuoteEscapes = true
    var swiftRawStrings = false
    /// Swift `#if`, `#available`, `#selector`, macros: `#word` is `meta`.
    var hashDirectives = false
    /// Rust `r"…"`, `r#"…"#`, `b"…"`, `br"…"`, `c"…"`, `b'x'`.
    var rustStrings = false
    var rustLifetimes = false
    /// Rust `name!` macros are `function`, the `!` included.
    var bangMacros = false
    /// Rust `#[…]`/`#![…]` and PHP 8 `#[…]` attributes are `meta`, to the closing bracket or the end of the line.
    var hashBracketAttributes = false
    /// C and C++ `L"…"`, `u8"…"`, `u'x'`; with `cppRawStrings` also `R"d(…)d"` and its prefixed forms.
    var cStringPrefixes = false
    var cppRawStrings = false
    var digitQuoteSeparators = false
    /// Objective-C `@"…"` strings and `@interface`-style keywords (the words, without `@`).
    var objcAt = false
    var atKeywords: Set<String> = []
    /// `#` first on a line runs to the end of the line (with backslash continuation) as `meta`.
    var preprocessor = false
    /// `@name` is `meta` (attributes, annotations, decorators).
    var attributes = false
    /// JavaScript: `/` starts a regex only where a value can start (spec R4).
    var regexLiterals = false
    /// Swift: a bare `/…/` regex literal where a value can start, which does not start or end with a blank and closes on its
    /// line (otherwise `/` is an operator), and the extended `#/…/#` with any number of `#`s, which may span lines.
    var swiftRegexLiterals = false
    var hashbang = false
    var capitalisedIsType = false
    /// Objective-C: a capitalised word before `(` is a function (`NSLog(`, `CGRectMake(`), not a type.
    var callBeatsCapital = false
    /// `$` may start and continue an identifier (`$0`, `$scope`, `$name`).
    var dollarIdentifiers = false
    /// PHP: outside `<?php`/`<?=` … `?>` nothing is lexed, unless the code has no opening tag at all (a snippet).
    var phpMode = false
    var phpHeredocs = false

    func isDeclarer(_ word: String) -> Declares? { declarers[word] }

    init() {}

    /// A spec that starts as a copy of `other` (C++ and Objective-C start from C).
    init(copying other: CLikeSpec) {
        keywords = other.keywords; types = other.types; constants = other.constants
        memberKeywords = other.memberKeywords; arrowMembers = other.arrowMembers; caseInsensitiveWords = other.caseInsensitiveWords; declarers = other.declarers
        nestedBlockComments = other.nestedBlockComments; hashLineComments = other.hashLineComments
        doubleQuoteMultiline = other.doubleQuoteMultiline; interpolation = other.interpolation
        singleQuote = other.singleQuote; backtick = other.backtick; tripleQuotes = other.tripleQuotes
        tripleQuoteEscapes = other.tripleQuoteEscapes; swiftRawStrings = other.swiftRawStrings
        hashDirectives = other.hashDirectives; rustStrings = other.rustStrings; rustLifetimes = other.rustLifetimes
        bangMacros = other.bangMacros; hashBracketAttributes = other.hashBracketAttributes
        cStringPrefixes = other.cStringPrefixes; cppRawStrings = other.cppRawStrings
        digitQuoteSeparators = other.digitQuoteSeparators; objcAt = other.objcAt; atKeywords = other.atKeywords
        preprocessor = other.preprocessor; attributes = other.attributes; regexLiterals = other.regexLiterals
        swiftRegexLiterals = other.swiftRegexLiterals
        hashbang = other.hashbang; capitalisedIsType = other.capitalisedIsType; callBeatsCapital = other.callBeatsCapital
        dollarIdentifiers = other.dollarIdentifiers; phpMode = other.phpMode; phpHeredocs = other.phpHeredocs
    }
}

/// The C-family lexer: one forward pass over the code's units. Every branch of `run` consumes at least one unit; look-ahead
/// is a constant, or a run that the scan then consumes (plan D2).
struct CLikeLexer {
    private var s: Scanner
    private let spec: CLikeSpec

    /// What came before, for the JavaScript regex rule (no scanning backwards).
    private enum Last { case regexAllowed, value }
    private var last: Last = .regexAllowed
    /// Swift: no bare regex literal starts before this offset. A `/` whose literal found no closer looked as far as the end of
    /// its line (or the first `/` it could not close at); no `/` before that point is tried again, so the scan stays linear.
    private var bareRegexBlockedUntil = 0
    private var atLineStart = true
    private var pending: CLikeSpec.Declares?

    init(_ units: Units, spec: CLikeSpec) {
        s = Scanner(units)
        self.spec = spec
    }

    private var units: Units { s.units }

    static func lex(_ units: Units, _ spec: CLikeSpec, into sink: inout TokenSink) {
        var lexer = CLikeLexer(units, spec: spec)
        lexer.run(into: &sink)
    }

    mutating func run(into sink: inout TokenSink) {
        var inPHP = !spec.phpMode || !containsPHPOpenTag()
        while !s.atEnd {
            if !inPHP {
                guard let tagEnd = skipToPHPOpenTag() else { return }
                sink.add(s.i, tagEnd, .meta)
                s.i = tagEnd
                inPHP = true
                last = .regexAllowed
                continue
            }
            let u = s.current
            if U.isLineBreak(u) { atLineStart = true; s.i += 1; continue }
            if U.isBlank(u) { s.i += 1; continue }
            let lineStart = atLineStart
            atLineStart = false
            let start = s.i

            if spec.phpMode, u == U.question, s.peek(1) == U.gt {
                sink.add(start, start + 2, .meta)
                s.i += 2
                inPHP = false
                continue
            }
            if u == U.slash, s.peek(1) == U.slash { lineComment(into: &sink); continue }
            if u == U.slash, s.peek(1) == U.star {
                s.i += 2
                if spec.nestedBlockComments { s.nestedComment(open: "/*", close: "*/") } else { s.until("*/") }
                sink.add(start, s.i, .comment)
                continue
            }
            if u == U.hash, hash(lineStart: lineStart, into: &sink) { continue }
            if u == U.dquote {
                if spec.tripleQuotes, s.matches("\"\"\"") {
                    s.i += 3
                    triple(escapes: spec.tripleQuoteEscapes)
                } else {
                    s.i += 1
                    quoted(U.dquote, escapes: true, multiline: spec.doubleQuoteMultiline, interpolation: spec.interpolation)
                }
                sink.add(start, s.i, .string)
                pending = nil
                last = .value
                continue
            }
            if u == U.squote, singleQuote(into: &sink) { continue }
            if u == U.backtick, backtick(into: &sink) { continue }
            if u == U.at, at(into: &sink) { continue }
            if spec.phpHeredocs, u == U.lt, s.matches("<<<"), heredoc(into: &sink) { continue }
            if U.isDigit(u) || (u == U.dot && U.isDigit(s.peek(1)) && !followsValue(start)) {
                number()
                sink.add(start, s.i, .number)
                pending = nil
                last = .value
                continue
            }
            if isIdentifierStart(u) { identifier(into: &sink); continue }
            if u == U.slash, spec.regexLiterals, last == .regexAllowed {
                regex()
                sink.add(start, s.i, .string)
                last = .value
                continue
            }
            if u == U.slash, spec.swiftRegexLiterals, last == .regexAllowed, start >= bareRegexBlockedUntil, let end = swiftBareRegexEnd() {
                s.i = end
                sink.add(start, end, .string)
                pending = nil
                last = .value
                continue
            }
            // Punctuation and operators: plain.
            s.i += 1
            // `=>` ends with `>`, but a value starts after an arrow too (`x => /re/.test(x)`).
            if spec.regexLiterals { last = Self.regexMayFollow(u) || (u == U.gt && s.before(start) == U.equals) ? .regexAllowed : .value }
            if spec.swiftRegexLiterals { last = Self.regexMayFollow(u) ? .regexAllowed : .value }
            if u != U.dot { pending = nil }
        }
    }

    // MARK: - Pieces

    private func isIdentifierStart(_ u: UInt16) -> Bool { U.isIdentifierStart(u) || (spec.dollarIdentifiers && u == U.dollar) }
    private func isIdentifierPart(_ u: UInt16) -> Bool { U.isIdentifierPart(u) || (spec.dollarIdentifiers && u == U.dollar) }

    /// `( , = : [ ! & | ? { } ;`: after these a `/` starts a regex literal.
    private static func regexMayFollow(_ u: UInt16) -> Bool {
        switch u {
        case U.lparen, U.comma, U.equals, U.colon, U.lbracket, U.bang, U.amp, U.pipe, U.question, U.lbrace, U.rbrace, U.semicolon:
            return true
        default:
            return false
        }
    }

    /// Whether the unit before `p` ends a value or a range (`x.5` is a member and `0..5` a range, not fractions).
    private func followsValue(_ p: Int) -> Bool {
        guard p > 0 else { return false }
        let u = units[p - 1]
        return isIdentifierPart(u) || u == U.rparen || u == U.rbracket || u == U.dot
    }

    private mutating func lineComment(into sink: inout TokenSink) {
        let start = s.i
        while !s.atEnd, !U.isLineBreak(s.current) {
            // In PHP a line comment ends at `?>` too.
            if spec.phpMode, s.current == U.question, s.peek(1) == U.gt { break }
            s.i += 1
        }
        sink.add(start, s.i, .comment)
    }

    /// The `#` forms; false when `#` is plain here (the caller consumes it as punctuation).
    private mutating func hash(lineStart: Bool, into sink: inout TokenSink) -> Bool {
        let start = s.i
        if spec.hashbang, start == 0, s.peek(1) == U.bang {
            s.toLineEnd()
            sink.add(start, s.i, .comment)
            return true
        }
        if spec.preprocessor, lineStart {
            s.i += 1
            while !s.atEnd {
                let u = s.current
                if u == U.backslash, U.isLineBreak(s.peek(1)) {
                    s.i += (s.peek(1) == U.cr && s.peek(2) == U.lf) ? 3 : 2
                    continue
                }
                if U.isLineBreak(u) { break }
                if u == U.slash, s.peek(1) == U.slash || s.peek(1) == U.star { break }
                s.i += 1
            }
            sink.add(start, s.i, .meta)
            return true
        }
        if spec.hashBracketAttributes, s.peek(1) == U.lbracket || (s.peek(1) == U.bang && s.peek(2) == U.lbracket) {
            s.i += s.peek(1) == U.bang ? 2 : 1
            var depth = 0
            while !s.atEnd, !U.isLineBreak(s.current) {
                let u = s.current
                if u == U.dquote {
                    s.i += 1
                    quoted(U.dquote, escapes: true, multiline: false, interpolation: .none)
                    continue
                }
                s.i += 1
                if u == U.lbracket { depth += 1 } else if u == U.rbracket { depth -= 1; if depth == 0 { break } }
            }
            sink.add(start, s.i, .meta)
            return true
        }
        if spec.swiftRawStrings {
            var j = start
            while j < units.count, units[j] == U.hash { j += 1 }
            if j < units.count, units[j] == U.dquote {
                s.i = j
                swiftRaw(hashes: j - start)
                sink.add(start, s.i, .string)
                pending = nil
                last = .value
                return true
            }
            if spec.swiftRegexLiterals, j < units.count, units[j] == U.slash {
                s.i = j
                swiftExtendedRegex(hashes: j - start)
                sink.add(start, s.i, .string)
                pending = nil
                last = .value
                return true
            }
            if j > start + 1 {
                // A run of `#`s that opens nothing: plain, consumed whole so the run is not scanned again from each `#`.
                s.i = j
                return true
            }
        }
        if spec.hashDirectives, U.isIdentifierStart(s.peek(1)) {
            s.i += 1
            _ = s.identifier()
            sink.add(start, s.i, .meta)
            return true
        }
        if spec.hashLineComments {
            lineComment(into: &sink)
            return true
        }
        return false
    }

    /// A quoted run after its opening delimiter: escapes, interpolations (whose own quotes do not end it), the line rule.
    private mutating func quoted(_ delimiter: UInt16, escapes: Bool, multiline: Bool, interpolation: CLikeSpec.Interpolation) {
        while !s.atEnd {
            let u = s.current
            if escapes, u == U.backslash {
                if interpolation == .swift, s.peek(1) == U.lparen {
                    s.i += 2
                    skipInterpolation(open: U.lparen, close: U.rparen, multiline: multiline, style: interpolation)
                    continue
                }
                // An escaped line break continues the string; past the end there is nothing to escape.
                s.i = min(s.i + 2, s.end)
                continue
            }
            if interpolation == .dollarBrace || interpolation == .php, u == U.dollar, s.peek(1) == U.lbrace {
                s.i += 2
                skipInterpolation(open: U.lbrace, close: U.rbrace, multiline: multiline, style: interpolation)
                continue
            }
            if interpolation == .php, u == U.lbrace, s.peek(1) == U.dollar {
                s.i += 2
                skipInterpolation(open: U.lbrace, close: U.rbrace, multiline: multiline, style: interpolation)
                continue
            }
            if u == delimiter { s.i += 1; return }
            if !multiline, U.isLineBreak(u) { return }
            s.i += 1
        }
    }

    /// Inside `\(…)` or `${…}`: to the matching close, skipping quoted runs (one level), so their quotes do not end the
    /// string. Stops at a line break in a single-line string, leaving it to the string to stop there too.
    private mutating func skipInterpolation(open: UInt16, close: UInt16, multiline: Bool, style: CLikeSpec.Interpolation) {
        var depth = 1
        while !s.atEnd {
            let u = s.current
            if !multiline, U.isLineBreak(u) { return }
            if u == open { depth += 1 } else if u == close {
                depth -= 1
                s.i += 1
                if depth == 0 { return }
                continue
            }
            if u == U.dquote || (style != .swift && (u == U.squote || (u == U.backtick && spec.backtick == .template))) {
                s.i += 1
                quoted(u, escapes: true, multiline: u == U.backtick || multiline, interpolation: .none)
                continue
            }
            s.i += 1
        }
    }

    /// After an opening `"""`: to the closing `"""` or the end of the code.
    private mutating func triple(escapes: Bool) {
        while !s.atEnd {
            let u = s.current
            if escapes, u == U.backslash {
                if spec.interpolation == .swift, s.peek(1) == U.lparen {
                    s.i += 2
                    skipInterpolation(open: U.lparen, close: U.rparen, multiline: true, style: .swift)
                    continue
                }
                s.i = min(s.i + 2, s.end)
                continue
            }
            if spec.interpolation == .dollarBrace, u == U.dollar, s.peek(1) == U.lbrace {
                s.i += 2
                skipInterpolation(open: U.lbrace, close: U.rbrace, multiline: true, style: .dollarBrace)
                continue
            }
            if u == U.dquote, s.matches("\"\"\"") { s.i += 3; return }
            s.i += 1
        }
    }

    /// Swift `#"…"#` with `hashes` `#`s, the cursor on the `"`; `#"""…"""#` is multi-line. Only `"` (or `"""`) followed by
    /// the same number of `#`s closes it; each `#` after a quote is looked at once, so the cost stays linear.
    private mutating func swiftRaw(hashes: Int) {
        let multi = s.matches("\"\"\"")
        s.i += multi ? 3 : 1
        while !s.atEnd {
            let u = s.current
            if !multi, U.isLineBreak(u) { return }
            if u == U.dquote, !multi || s.matches("\"\"\"") {
                var j = s.i + (multi ? 3 : 1), k = 0
                while k < hashes, j < units.count, units[j] == U.hash { j += 1; k += 1 }
                if k == hashes { s.i = j; return }
            }
            s.i += 1
        }
    }

    /// Rust raw strings, the cursor on the first `#` or the `"`: `"` followed by as many `#`s closes. Multi-line.
    private mutating func rustRaw() {
        var hashes = 0
        while !s.atEnd, s.current == U.hash { hashes += 1; s.i += 1 }
        guard !s.atEnd, s.current == U.dquote else { return }
        s.i += 1
        while !s.atEnd {
            if s.current == U.dquote {
                var j = s.i + 1, k = 0
                while k < hashes, j < units.count, units[j] == U.hash { j += 1; k += 1 }
                if k == hashes { s.i = j; return }
            }
            s.i += 1
        }
    }

    /// C++ `R"delim(…)delim"`, the cursor after `R`; false (nothing consumed) when the delimiter is not valid. The delimiter
    /// is at most 16 units, as the standard says, so each `)` costs at most 17 comparisons.
    private mutating func cppRaw() -> Bool {
        guard s.peek() == U.dquote else { return false }
        var j = s.i + 1
        while j < units.count, j - s.i - 1 <= 16 {
            let u = units[j]
            if u == U.lparen { break }
            if u == U.rparen || u == U.backslash || U.isBlank(u) || U.isLineBreak(u) || u == U.dquote { return false }
            j += 1
        }
        guard j < units.count, units[j] == U.lparen, j - s.i - 1 <= 16 else { return false }
        let delimiter = Array(units[(s.i + 1)..<j])
        s.i = j + 1
        while !s.atEnd {
            if s.current == U.rparen {
                var k = 0
                while k < delimiter.count, s.i + 1 + k < units.count, units[s.i + 1 + k] == delimiter[k] { k += 1 }
                if k == delimiter.count, s.i + 1 + k < units.count, units[s.i + 1 + k] == U.dquote {
                    s.i += delimiter.count + 2
                    return true
                }
            }
            s.i += 1
        }
        return true
    }

    /// `'…'`: a string, a character, or (Rust) a lifetime; false when `'` is plain here.
    private mutating func singleQuote(into sink: inout TokenSink) -> Bool {
        let start = s.i
        switch spec.singleQuote {
        case .none:
            return false
        case let .string(multiline):
            s.i += 1
            quoted(U.squote, escapes: true, multiline: multiline, interpolation: .none)
        case .character:
            if spec.rustLifetimes {
                let a = s.peek(1)
                let isChar = a == U.backslash
                    || (!U.isLineBreak(a) && a != U.squote && a != 0 && s.peek(2) == U.squote)
                    || (U.isHighSurrogate(a) && U.isLowSurrogate(s.peek(2)) && s.peek(3) == U.squote)
                if !isChar {
                    // A lifetime or label (`'a`, `'static`): plain, and its word is not a keyword.
                    s.i += 1
                    if U.isIdentifierStart(s.peek()) { _ = s.identifier() }
                    return true
                }
            }
            s.i += 1
            quoted(U.squote, escapes: true, multiline: false, interpolation: .none)
        }
        sink.add(start, s.i, .string)
        pending = nil
        last = .value
        return true
    }

    private mutating func backtick(into sink: inout TokenSink) -> Bool {
        let start = s.i
        switch spec.backtick {
        case .none:
            return false
        case .identifier:
            // Swift and Kotlin `` `name` ``: an identifier, plain. Unclosed on its line, the backtick alone is plain.
            // Scan only to the next backtick or line break: a later backtick on the line would have closed this one, so
            // at most one scan per line fails, and the cost stays linear.
            var j = start + 1
            while j < units.count, units[j] != U.backtick, !U.isLineBreak(units[j]) { j += 1 }
            s.i = j < units.count && units[j] == U.backtick ? j + 1 : start + 1
            last = .value
            return true
        case .rawString:
            s.i += 1
            quoted(U.backtick, escapes: false, multiline: true, interpolation: .none)
        case .template:
            s.i += 1
            quoted(U.backtick, escapes: true, multiline: true, interpolation: .dollarBrace)
        case .string:
            s.i += 1
            quoted(U.backtick, escapes: true, multiline: true, interpolation: .none)
        }
        sink.add(start, s.i, .string)
        pending = nil
        last = .value
        return true
    }

    /// `@` forms; false when `@` is plain here.
    private mutating func at(into sink: inout TokenSink) -> Bool {
        let start = s.i
        if spec.objcAt {
            if s.peek(1) == U.dquote {
                s.i += 2
                quoted(U.dquote, escapes: true, multiline: false, interpolation: .none)
                sink.add(start, s.i, .string)
                return true
            }
            if U.isIdentifierStart(s.peek(1)) {
                s.i += 1
                let r = s.identifier()
                if let w = s.word(r), spec.atKeywords.contains(w) {
                    sink.add(start, s.i, .keyword)
                } else {
                    s.i = start + 1  // `@YES`, `@42`: the `@` is plain and the rest is lexed as usual
                }
                return true
            }
        }
        if spec.attributes, U.isIdentifierStart(s.peek(1)), !(start > 0 && isIdentifierPart(units[start - 1])) {
            s.i += 1
            _ = s.identifier()
            sink.add(start, s.i, .meta)
            pending = nil
            return true
        }
        return false
    }

    /// PHP `<<<ID`, `<<<"ID"`, `<<<'ID'` to the line whose content (after blanks) starts with `ID` not followed by an
    /// identifier character. The terminator is compared once per line. False (nothing consumed) when no label follows.
    private mutating func heredoc(into sink: inout TokenSink) -> Bool {
        let start = s.i
        var j = start + 3
        while j < units.count, U.isBlank(units[j]) { j += 1 }
        var quote: UInt16?
        if j < units.count, units[j] == U.dquote || units[j] == U.squote { quote = units[j]; j += 1 }
        guard j < units.count, U.isIdentifierStart(units[j]) else { return false }
        let labelStart = j
        while j < units.count, U.isIdentifierPart(units[j]) { j += 1 }
        let label = Array(units[labelStart..<j])
        if let q = quote {
            guard j < units.count, units[j] == q else { return false }
            j += 1
        }
        s.i = s.lineEnd(from: j)
        while !s.atEnd {
            s.i += 1  // the line break
            var k = s.i
            while k < units.count, U.isBlank(units[k]) { k += 1 }
            var m = 0
            while m < label.count, k + m < units.count, units[k + m] == label[m] { m += 1 }
            if m == label.count, k + m >= units.count || !U.isIdentifierPart(units[k + m]) {
                s.i = k + m
                break
            }
            s.i = s.lineEnd()
        }
        sink.add(start, s.i, .string)
        last = .value
        return true
    }

    /// A number: `0x`/`0b`/`0o` forms, digits with `_` (and `'` in C and C++) separators, a fraction, an exponent (`e`, or
    /// `p` after hex), and a letter suffix (`u`, `L`, `f`, `i32`, `n`) — all one token.
    private mutating func number() {
        func separator(_ u: UInt16, next: UInt16, digit: (UInt16) -> Bool) -> Bool {
            (u == U.underscore || (spec.digitQuoteSeparators && u == U.squote)) && digit(next)
        }
        func digits(_ digit: (UInt16) -> Bool) {
            while !s.atEnd, digit(s.current) || separator(s.current, next: s.peek(1), digit: digit) { s.i += 1 }
        }
        let u = s.current, next = U.lower(s.peek(1))
        if u == U.zero, next == 0x78, U.isHexDigit(s.peek(2)) {  // 0x
            s.i += 2
            digits(U.isHexDigit)
            if s.peek() == U.dot, U.isHexDigit(s.peek(1)) { s.i += 1; digits(U.isHexDigit) }
            exponent(0x70)
        } else if u == U.zero, next == 0x62 || next == 0x6F, U.isDigit(s.peek(2)) {  // 0b, 0o
            s.i += 2
            digits(U.isDigit)
        } else {
            if u == U.dot { s.i += 1 }
            digits(U.isDigit)
            if s.peek() == U.dot, U.isDigit(s.peek(1)) { s.i += 1; digits(U.isDigit) }
            exponent(0x65)
        }
        // Suffix: ASCII letters, digits and `_` only.
        while !s.atEnd, U.isLetter(s.current) || U.isDigit(s.current) || s.current == U.underscore { s.i += 1 }
    }

    private mutating func exponent(_ letter: UInt16) {
        guard U.lower(s.peek()) == letter else { return }
        let sign = s.peek(1) == U.plus || s.peek(1) == U.minus
        guard U.isDigit(s.peek(sign ? 2 : 1)) else { return }
        s.i += sign ? 2 : 1
        while !s.atEnd, U.isDigit(s.current) || (s.current == U.underscore && U.isDigit(s.peek(1))) { s.i += 1 }
    }

    /// A JavaScript regex literal after its `/`: escapes, `[…]` classes (a `/` inside does not end it), flags. Unclosed on
    /// its line, it is a string to the end of the line, like an unclosed string.
    private mutating func regex() {
        s.i += 1
        var inClass = false
        while !s.atEnd {
            let u = s.current
            if U.isLineBreak(u) { return }
            if u == U.backslash {
                s.i += U.isLineBreak(s.peek(1)) ? 1 : 2
                continue
            }
            s.i += 1
            if u == U.lbracket { inClass = true } else if u == U.rbracket { inClass = false } else if u == U.slash, !inClass {
                while !s.atEnd, U.isLetter(s.current) { s.i += 1 }
                return
            }
        }
        if s.i > s.end { s.i = s.end }
    }

    /// Swift: where a bare regex literal that starts at the cursor's `/` ends (after its closing `/`), or nil when the `/` is
    /// an operator: the next unit is a blank or a line break, or no closing `/` outside a character class follows on the line,
    /// or the unit before the closer is a blank (SE-0354). A nil also blocks every `/` up to the point the scan reached.
    private mutating func swiftBareRegexEnd() -> Int? {
        let next = s.peek(1)
        guard s.i + 1 < s.end, !U.isBlank(next), !U.isLineBreak(next) else { return nil }
        var j = s.i + 1, depth = 0
        while j < s.end {
            let u = units[j]
            if U.isLineBreak(u) { break }
            if u == U.backslash {
                j += (j + 1 < s.end && !U.isLineBreak(units[j + 1])) ? 2 : 1
                continue
            }
            if u == U.lbracket { depth += 1 } else if u == U.rbracket, depth > 0 { depth -= 1 } else if u == U.slash, depth == 0 {
                if U.isBlank(units[j - 1]) { bareRegexBlockedUntil = j; return nil }
                return j + 1
            }
            j += 1
        }
        bareRegexBlockedUntil = j
        return nil
    }

    /// Swift `#/…/#` with `hashes` `#`s, the cursor on the `/`: `/` followed by as many `#`s closes it. It is multi-line when a
    /// line break follows the opener; otherwise an unclosed one ends at its line, like an unclosed string. Each `#` after a `/`
    /// is looked at once, so the cost stays linear.
    private mutating func swiftExtendedRegex(hashes: Int) {
        s.i += 1
        let multi = U.isLineBreak(s.peek())
        while !s.atEnd {
            let u = s.current
            if !multi, U.isLineBreak(u) { return }
            if u == U.backslash, !U.isLineBreak(s.peek(1)) { s.i = min(s.i + 2, s.end); continue }
            if u == U.slash {
                var j = s.i + 1, k = 0
                while k < hashes, j < units.count, units[j] == U.hash { j += 1; k += 1 }
                if k == hashes { s.i = j; return }
            }
            s.i += 1
        }
    }

    // MARK: - Identifiers

    private mutating func identifier(into sink: inout TokenSink) {
        let start = s.i
        s.i += 1
        while !s.atEnd, isIdentifierPart(s.current) { s.i += 1 }
        let range = start..<s.i

        if stringPrefix(range, into: &sink) { return }

        if spec.bangMacros, s.peek() == U.bang, s.peek(1) != U.equals {
            s.i += 1
            sink.add(start, s.i, .function)
            pending = nil
            last = .value
            return
        }

        let isMember = (start > 0 && units[start - 1] == U.dot && !(start > 1 && units[start - 2] == U.dot))
            || (spec.arrowMembers && start > 1 && units[start - 1] == U.gt && units[start - 2] == U.minus)
        let word = s.word(range, lowercased: spec.caseInsensitiveWords)
        last = .value
        // After `function`, `fun`, `fn` or `func` the next word is the function's name even when it is also a keyword
        // (PHP `function list()`); after a type declarer a keyword keeps it waiting (`enum class Color`).
        let isKeyword = word.map { spec.keywords.contains($0) && (!isMember || spec.memberKeywords.contains($0)) } ?? false
        if let w = word, isKeyword, !(pending == .function && spec.isDeclarer(w) == nil) {
            sink.add(range, .keyword)
            if spec.regexLiterals, w == "return" { last = .regexAllowed }
            // In Swift a value can follow any keyword but those that are values themselves (`case /x/`, `try /x/`).
            if spec.swiftRegexLiterals, w != "self", w != "Self", w != "super", w != "init" { last = .regexAllowed }
            if let d = spec.isDeclarer(w) { pending = d }
            return
        }
        if let d = pending {
            // `fun String.ext()`: the receiver before a `.` is not the declared name.
            if s.peek() != U.dot {
                pending = nil
                sink.add(range, d == .function ? .function : .type)
                return
            }
        }
        if let w = word, !isMember, spec.constants.contains(w) { sink.add(range, .constant); return }
        if let w = word, spec.types.contains(w) { sink.add(range, .type); return }
        var j = s.i
        while j < units.count, U.isBlank(units[j]) { j += 1 }
        let isCall = j < units.count && units[j] == U.lparen
        // Constant case (`MAX_VALUE`, `HTTP_OK`) is a constant's name by convention, not a type's; `URL` still is a type.
        if spec.capitalisedIsType, U.isUpper(units[start]), !s.isConstantCase(range), !(isCall && spec.callBeatsCapital) {
            sink.add(range, .type)
            return
        }
        if isCall { sink.add(range, .function) }
    }

    /// String prefixes glued to a quote: Rust `r"`, `r#"`, `b"`, `br"`, `c"`, `cr"`, `b'`; C and C++ `L"`, `u8"`, `u'`, and
    /// C++ `R"(…)"`. True when a string was consumed.
    private mutating func stringPrefix(_ range: Range<Int>, into sink: inout TokenSink) -> Bool {
        let next = s.peek()
        guard next == U.dquote || next == U.squote || next == U.hash, range.count <= 3,
              let w = s.word(range) else { return false }
        let start = range.lowerBound
        if spec.rustStrings {
            if w == "r", next == U.hash, U.isIdentifierStart(s.peek(1)) {
                // A raw identifier (`r#type`): plain, and its word is not a keyword.
                s.i += 1
                _ = s.identifier()
                last = .value
                return true
            }
            if (w == "r" || w == "br" || w == "cr"), next == U.dquote || (next == U.hash && rustRawFollows()) {
                rustRaw()
            } else if (w == "b" || w == "c"), next == U.dquote {
                s.i += 1
                quoted(U.dquote, escapes: true, multiline: true, interpolation: .none)
            } else if w == "b", next == U.squote {
                s.i += 1
                quoted(U.squote, escapes: true, multiline: false, interpolation: .none)
            } else {
                return false
            }
            sink.add(start, s.i, .string)
            last = .value
            return true
        }
        if spec.cStringPrefixes {
            if spec.cppRawStrings, ["R", "LR", "uR", "UR", "u8R"].contains(w), next == U.dquote {
                if cppRaw() {
                    sink.add(start, s.i, .string)
                    return true
                }
                return false
            }
            if ["L", "u", "U", "u8"].contains(w), next == U.dquote || next == U.squote {
                s.i += 1
                quoted(next, escapes: true, multiline: false, interpolation: .none)
                sink.add(start, s.i, .string)
                return true
            }
        }
        return false
    }

    /// Whether the `#`s at the cursor are followed by `"` (a Rust raw string, not `r#ident`).
    private func rustRawFollows() -> Bool {
        var j = s.i
        while j < units.count, units[j] == U.hash { j += 1 }
        return j < units.count && units[j] == U.dquote
    }

    // MARK: - PHP mode

    private func containsPHPOpenTag() -> Bool {
        var j = 0
        while j + 1 < units.count {
            if units[j] == U.lt, units[j + 1] == U.question, isPHPOpenTag(at: j) { return true }
            j += 1
        }
        return false
    }

    private func isPHPOpenTag(at j: Int) -> Bool {
        (j + 2 < units.count && units[j + 2] == U.equals) || s.matchesIgnoringCase("php", at: j + 2)
    }

    /// Moves to the next `<?php` or `<?=` and returns the end of the tag, or nil (cursor at the end) when there is none.
    private mutating func skipToPHPOpenTag() -> Int? {
        while s.i + 1 < units.count {
            if units[s.i] == U.lt, units[s.i + 1] == U.question, isPHPOpenTag(at: s.i) {
                return s.i + (units[s.i + 2] == U.equals ? 3 : 5)
            }
            s.i += 1
        }
        s.i = s.end
        return nil
    }
}
