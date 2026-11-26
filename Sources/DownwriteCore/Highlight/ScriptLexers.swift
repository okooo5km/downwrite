import Foundation

// Python, Ruby and Shell (plan D3). Each is one forward pass over the code's units: every turn of a lexer's loop consumes
// at least one unit, look-ahead is a constant or a run the scan then consumes, and a heredoc's terminator is compared once
// per line (`Scanner.heredocBody`), so each is linear in the length of the code (plan D2).

// MARK: - Python

enum PythonLexer {
    static let keywords = highlightWords("""
    and as assert async await break class continue def del elif else except finally for from global if import in is
    lambda nonlocal not or pass raise return try while with yield
    """)
    static let constants = highlightWords("True False None")
    static let types = highlightWords("int float complex str bytes bytearray bool list dict set frozenset tuple object")

    static func lex(_ units: Units, into sink: inout TokenSink) {
        var s = Scanner(units)
        // After `def` the next word is a function's name, after `class` a type's.
        var pending: TokenKind?
        var lineStart = true
        while !s.atEnd {
            let u = s.current
            if U.isLineBreak(u) { lineStart = true; s.i += 1; continue }
            if U.isBlank(u) { s.i += 1; continue }
            let start = s.i
            let first = lineStart
            lineStart = false
            if u == U.hash {
                s.toLineEnd()
                sink.add(start, s.i, .comment)
                continue
            }
            if u == U.dquote || u == U.squote {
                string(&s)
                sink.add(start, s.i, .string)
                pending = nil
                continue
            }
            if u == U.at, first, U.isIdentifierStart(s.peek(1)) {
                // A decorator: `@name`, `@module.name`; its arguments are lexed as usual.
                s.i += 1
                _ = s.identifier()
                while s.peek() == U.dot, U.isIdentifierStart(s.peek(1)) { s.i += 1; _ = s.identifier() }
                sink.add(start, s.i, .meta)
                continue
            }
            if U.isDigit(u) || (u == U.dot && U.isDigit(s.peek(1)) && !U.isIdentifierPart(s.before(start))
                                && s.before(start) != U.rparen && s.before(start) != U.rbracket) {
                s.number(suffix: true)
                sink.add(start, s.i, .number)
                pending = nil
                continue
            }
            if U.isIdentifierStart(u) {
                let range = s.identifier()
                if range.count <= 2, s.peek() == U.dquote || s.peek() == U.squote, isStringPrefix(s, range) {
                    string(&s)
                    sink.add(start, s.i, .string)
                    pending = nil
                    continue
                }
                let word = s.word(range)
                let isMember = s.before(start) == U.dot
                if let w = word, !isMember, keywords.contains(w) {
                    sink.add(range, .keyword)
                    pending = w == "def" ? .function : w == "class" ? .type : nil
                    continue
                }
                if let p = pending {
                    pending = nil
                    sink.add(range, p)
                    continue
                }
                if let w = word, !isMember, constants.contains(w) { sink.add(range, .constant); continue }
                if let w = word, !isMember, types.contains(w) { sink.add(range, .type); continue }
                if U.isUpper(units[start]), !s.isConstantCase(range) { sink.add(range, .type); continue }
                if s.peek(s.afterBlanks(s.i) - s.i) == U.lparen { sink.add(range, .function) }
                continue
            }
            s.i += 1
            pending = nil
        }
    }

    /// `r`, `b`, `f`, `u` and the two-letter combinations of `r` with `b` or `f`, in any case.
    private static func isStringPrefix(_ s: Scanner, _ range: Range<Int>) -> Bool {
        let letters = range.map { U.lower(s.units[$0]) }
        let r: UInt16 = 0x72, b: UInt16 = 0x62, f: UInt16 = 0x66, u: UInt16 = 0x75
        if letters.count == 1 { return [r, b, f, u].contains(letters[0]) }
        return Set(letters) == [r, b] || Set(letters) == [r, f]
    }

    /// A string, the cursor on its opening quote (any prefix already consumed): `'''…'''` and `"""…"""` span lines, the
    /// others end at an unescaped line break. A backslash always skips the unit after it, in raw strings too (`r"\""` is
    /// one string in Python as well).
    private static func string(_ s: inout Scanner) {
        let q = s.current
        if s.peek(1) == q, s.peek(2) == q {
            s.i += 3
            while !s.atEnd {
                let u = s.current
                if u == U.backslash { s.i = min(s.i + 2, s.end); continue }
                if u == q, s.peek(1) == q, s.peek(2) == q { s.i += 3; return }
                s.i += 1
            }
            return
        }
        s.i += 1
        s.quoted(delimiter: q, multiline: false)
    }
}

// MARK: - Ruby

enum RubyLexer {
    static let keywords = highlightWords("""
    BEGIN END alias and begin break case class def defined? do else elsif end ensure for if in module next not or redo
    rescue retry return self super then undef unless until when while yield __method__ __FILE__ __LINE__ __dir__
    """)
    static let constants = highlightWords("true false nil")

    static func lex(_ units: Units, into sink: inout TokenSink) {
        var s = Scanner(units)
        var pending: TokenKind?
        var heredocs: [(label: [UInt16], indented: Bool)] = []
        while !s.atEnd {
            let u = s.current
            if U.isLineBreak(u) {
                s.skipLineBreak()
                if heredocs.isEmpty {
                    if s.matches("=begin"), s.i + 6 >= s.end || U.isBlank(s.peek(6)) || U.isLineBreak(s.peek(6)) {
                        let start = s.i
                        embeddedDocument(&s)
                        sink.add(start, s.i, .comment)
                    }
                    continue
                }
                // Heredoc bodies start on the line after their openers, one after another; the cursor ends at the last
                // terminator's line end, and the loop goes on from that line break.
                for (n, h) in heredocs.enumerated() {
                    let bodyStart = s.i
                    s.heredocBody(label: h.label, tabs: false, blanks: h.indented)
                    sink.add(bodyStart, s.i, .string)
                    if s.atEnd { break }
                    if n < heredocs.count - 1 { s.skipLineBreak() }
                }
                heredocs = []
                continue
            }
            if s.i == 0, s.matches("=begin"), s.end <= 6 || U.isBlank(s.peek(6)) || U.isLineBreak(s.peek(6)) {
                embeddedDocument(&s)
                sink.add(0, s.i, .comment)
                continue
            }
            if U.isBlank(u) { s.i += 1; continue }
            let start = s.i
            if u == U.hash {
                s.toLineEnd()
                sink.add(start, s.i, .comment)
                continue
            }
            if u == U.dquote || u == U.backtick {
                s.i += 1
                interpolated(&s, close: u)
                sink.add(start, s.i, .string)
                pending = nil
                continue
            }
            if u == U.squote {
                s.i += 1
                s.quoted(delimiter: U.squote, multiline: true)
                sink.add(start, s.i, .string)
                pending = nil
                continue
            }
            if u == U.colon {
                if s.peek(1) == U.colon { s.i += 2; continue }
                if U.isIdentifierStart(s.peek(1)), s.before(start) != U.colon, !U.isIdentifierPart(s.before(start)) {
                    // A symbol: `:name`, `:empty?`, `:name=`.
                    s.i += 1
                    _ = s.identifier()
                    if s.peek() == U.question || s.peek() == U.bang || (s.peek() == U.equals && s.peek(1) != U.equals
                                                                        && s.peek(1) != U.gt && s.peek(1) != U.tilde) {
                        s.i += 1
                    }
                    sink.add(start, s.i, .constant)
                    continue
                }
                s.i += 1
                continue
            }
            if u == U.lt, s.peek(1) == U.lt, let h = heredocOpener(&s) {
                heredocs.append(h)
                sink.add(start, s.i, .string)
                continue
            }
            if U.isDigit(u) {
                s.number(suffix: false)
                // Rational and imaginary suffixes only; `1.times` is a number and a method.
                if s.peek() == 0x72 || s.peek() == 0x69, !U.isIdentifierPart(s.peek(1)) { s.i += 1 }
                sink.add(start, s.i, .number)
                continue
            }
            if U.isIdentifierStart(u) {
                let range = s.identifier()
                // Method names may end in `?` or `!` (`empty?`, `save!`), but not `!=` or `?:`.
                var end = range.upperBound
                if (s.peek() == U.question || s.peek() == U.bang), s.peek(1) != U.equals, s.peek(1) != U.colon {
                    s.i += 1
                    end += 1
                }
                let word = s.word(start..<end)
                let isMember = s.before(start) == U.dot && s.before(start - 1) != U.dot
                if let w = word, !isMember, keywords.contains(w) {
                    sink.add(start, end, .keyword)
                    if w == "self", pending == .function { continue }  // `def self.name`
                    pending = w == "def" ? .function : (w == "class" || w == "module") ? .type : nil
                    continue
                }
                if let p = pending {
                    // `def self.name`: the receiver before a `.` is not the name.
                    if s.peek() == U.dot { continue }
                    pending = nil
                    sink.add(start, end, p)
                    continue
                }
                if let w = word, !isMember, constants.contains(w) { sink.add(start, end, .constant); continue }
                if U.isUpper(units[start]), !s.isConstantCase(range) { sink.add(start, end, .type); continue }
                if s.peek() == U.lparen { sink.add(start, end, .function) }
                continue
            }
            s.i += 1
            if u != U.dot { pending = nil }
        }
    }

    /// `=begin` … a line that starts with `=end`, to that line's end (or the end of the code).
    private static func embeddedDocument(_ s: inout Scanner) {
        s.toLineEnd()
        while !s.atEnd {
            s.skipLineBreak()
            if s.matches("=end"), s.i + 4 >= s.end || !U.isIdentifierPart(s.peek(4)) {
                s.toLineEnd()
                return
            }
            s.toLineEnd()
        }
    }

    /// `<<~ID`, `<<-ID`, `<<ID` (a capital first, so `a <<b` stays a shift) or the label in quotes, the cursor on the first
    /// `<`. Consumes the opener and returns its label, or consumes nothing and returns nil.
    private static func heredocOpener(_ s: inout Scanner) -> (label: [UInt16], indented: Bool)? {
        var j = s.i + 2
        var indented = false
        if j < s.end, s.units[j] == U.tilde || s.units[j] == U.minus { indented = true; j += 1 }
        var quote: UInt16?
        if j < s.end, s.units[j] == U.squote || s.units[j] == U.dquote || s.units[j] == U.backtick { quote = s.units[j]; j += 1 }
        guard j < s.end, U.isIdentifierStart(s.units[j]) else { return nil }
        if quote == nil, !indented, !U.isUpper(s.units[j]) { return nil }
        let labelStart = j
        while j < s.end, U.isIdentifierPart(s.units[j]) { j += 1 }
        let label = Array(s.units[labelStart..<j])
        if let q = quote {
            guard j < s.end, s.units[j] == q else { return nil }
            j += 1
        }
        s.i = j
        return (label, indented)
    }

    /// A double-quoted or backtick string after its opening quote: escapes, and `#{…}` interpolations whose own quotes and
    /// braces do not end it. Spans lines; unclosed, it runs to the end of the code.
    private static func interpolated(_ s: inout Scanner, close: UInt16) {
        while !s.atEnd {
            let u = s.current
            if u == U.backslash { s.i = min(s.i + 2, s.end); continue }
            if u == close { s.i += 1; return }
            if u == U.hash, s.peek(1) == U.lbrace {
                s.i += 2
                var depth = 1
                while !s.atEnd, depth > 0 {
                    let v = s.current
                    if v == U.lbrace { depth += 1 } else if v == U.rbrace { depth -= 1 } else if v == U.dquote || v == U.squote {
                        s.i += 1
                        s.quoted(delimiter: v, multiline: true)
                        continue
                    }
                    s.i += 1
                }
                continue
            }
            s.i += 1
        }
    }
}

// MARK: - Shell

enum ShellLexer {
    static let keywords = highlightWords("""
    if then else elif fi case esac for select while until do done in function time coproc
    break continue return exit local export readonly declare typeset unset shift source alias trap eval exec
    """)
    static let constants = highlightWords("true false")

    /// `console` (a session transcript, whose output lines are not shell): a quoted string not closed on its own line ends at
    /// the end of that line, so an apostrophe in the output (`Don't`) cannot swallow the rest of the block. Heredocs are as in
    /// shell.
    static func lex(_ units: Units, console: Bool = false, into sink: inout TokenSink) {
        let multiline = !console
        var s = Scanner(units)
        var heredocs: [(label: [UInt16], tabs: Bool)] = []
        var pendingFunction = false
        while !s.atEnd {
            let u = s.current
            if U.isLineBreak(u) {
                s.skipLineBreak()
                for (n, h) in heredocs.enumerated() {
                    let bodyStart = s.i
                    s.heredocBody(label: h.label, tabs: h.tabs, blanks: false)
                    sink.add(bodyStart, s.i, .string)
                    if s.atEnd { break }
                    if n < heredocs.count - 1 { s.skipLineBreak() }
                }
                heredocs = []
                continue
            }
            if U.isBlank(u) { s.i += 1; continue }
            let start = s.i
            if u == U.hash, isWordStart(s.before(start)) || start == 0 {
                s.toLineEnd()
                sink.add(start, s.i, .comment)
                continue
            }
            switch u {
            case U.backslash:
                // An escaped character is part of a word: `\"` opens no string, `\$` names no variable.
                s.i = min(s.i + 2, s.end)
                continue
            case U.squote:
                s.i += 1
                s.quoted(delimiter: U.squote, escape: nil, multiline: multiline)
                sink.add(start, s.i, .string)
                continue
            case U.dquote:
                s.i += 1
                doubleQuoted(&s, multiline: multiline)
                sink.add(start, s.i, .string)
                continue
            case U.dollar:
                if dollar(&s, multiline: multiline, into: &sink) { continue }
                s.i += 1
                continue
            case U.lt:
                if s.peek(1) == U.lt, s.peek(2) == U.lt {
                    s.i += 3  // a here-string: the word after it is lexed as usual
                    continue
                }
                if s.peek(1) == U.lt, let h = heredocOpener(&s) {
                    heredocs.append(h)
                    sink.add(start, s.i, .string)
                    continue
                }
                s.i += 1
                continue
            default:
                break
            }
            if isWordUnit(u) {
                while !s.atEnd, isWordUnit(s.current) { s.i += 1 }
                let range = start..<s.i
                if pendingFunction {
                    pendingFunction = false
                    sink.add(range, .function)
                    continue
                }
                if let w = s.word(range) {
                    if keywords.contains(w) {
                        sink.add(range, .keyword)
                        pendingFunction = w == "function"
                        continue
                    }
                    if constants.contains(w) { sink.add(range, .constant); continue }
                }
                // `name() {`: a function definition.
                let open = s.afterBlanks(s.i)
                if open < s.end, s.units[open] == U.lparen, s.peek(s.afterBlanks(open + 1) - s.i) == U.rparen {
                    sink.add(range, .function)
                }
                continue
            }
            s.i += 1
            pendingFunction = false
        }
    }

    /// Units that separate words for `#`: a `#` after one of these starts a comment; anywhere else it is part of a word.
    private static func isWordStart(_ u: UInt16) -> Bool {
        U.isBlank(u) || U.isLineBreak(u) || u == U.semicolon || u == U.amp || u == U.pipe || u == U.lparen || u == U.rparen
            || u == U.lbrace || u == U.rbrace || u == U.backtick
    }

    /// Units a word is made of: everything but blanks, line breaks, quotes, `$`, `\`, and the shell's operators.
    private static func isWordUnit(_ u: UInt16) -> Bool {
        switch u {
        case U.space, U.tab, U.lf, U.cr, U.squote, U.dquote, U.backtick, U.dollar, U.backslash, U.semicolon, U.amp,
             U.pipe, U.lparen, U.rparen, U.lt, U.gt, U.lbrace, U.rbrace:
            return false
        default:
            return true
        }
    }

    /// The `$` forms, the cursor on `$`; false (nothing consumed) when the `$` is plain (`$(`, `$ ` in a prompt).
    private static func dollar(_ s: inout Scanner, multiline: Bool, into sink: inout TokenSink) -> Bool {
        let start = s.i
        let next = s.peek(1)
        if next == U.squote {
            // ANSI-C quoting: backslash escapes, spans lines (not in `console`, where an escaped line break ends it too).
            s.i += 2
            if multiline {
                s.quoted(delimiter: U.squote, multiline: true)
            } else {
                while !s.atEnd, !U.isLineBreak(s.current) {
                    let v = s.current
                    if v == U.backslash, s.i + 1 < s.end, !U.isLineBreak(s.units[s.i + 1]) { s.i += 2; continue }
                    s.i += 1
                    if v == U.squote { break }
                }
            }
            sink.add(start, s.i, .string)
            return true
        }
        if next == U.lbrace {
            // `${…}` to its matching brace on the line.
            s.i += 2
            var depth = 1
            while !s.atEnd, !U.isLineBreak(s.current) {
                let v = s.current
                s.i += 1
                if v == U.lbrace { depth += 1 } else if v == U.rbrace { depth -= 1; if depth == 0 { break } }
            }
            sink.add(start, s.i, .meta)
            return true
        }
        if U.isIdentifierStart(next) {
            s.i += 1
            _ = s.identifier()
            sink.add(start, s.i, .meta)
            return true
        }
        if U.isDigit(next) || next == U.at || next == U.star || next == U.hash || next == U.question || next == U.dollar
            || next == U.bang || next == U.minus {
            s.i += 2
            sink.add(start, s.i, .meta)
            return true
        }
        return false
    }

    /// A double-quoted string after its opening quote: backslash escapes, and `$(…)` command substitutions whose own quotes
    /// and parentheses do not end it (`"$(dirname "$0")"` is one string). The nesting is a stack, not recursion, so a hostile
    /// `"$("$("$(…` cannot overflow; each unit is looked at once. Spans lines; unclosed, it runs to the end of the code. With
    /// `multiline` false (`console`) it stops before the first line break, at whatever depth.
    private static func doubleQuoted(_ s: inout Scanner, multiline: Bool) {
        var inQuotes: [Bool] = [true]  // per level: inside `"…"` (true) or inside `$(…)` (false)
        while !s.atEnd, let top = inQuotes.last {
            let u = s.current
            if !multiline, U.isLineBreak(u) { return }
            if u == U.backslash {
                if !multiline, s.i + 1 < s.end, U.isLineBreak(s.units[s.i + 1]) { s.i += 1; return }
                s.i = min(s.i + 2, s.end)
                continue
            }
            if top {
                if u == U.dquote { inQuotes.removeLast(); s.i += 1; continue }
                if u == U.dollar, s.peek(1) == U.lparen { inQuotes.append(false); s.i += 2; continue }
            } else {
                if u == U.lparen { inQuotes.append(false) } else if u == U.rparen { inQuotes.removeLast() } else if u == U.dquote {
                    inQuotes.append(true)
                } else if u == U.squote {
                    s.i += 1
                    s.quoted(delimiter: U.squote, escape: nil, multiline: multiline)
                    if !multiline, !s.atEnd, U.isLineBreak(s.current) { return }
                    continue
                }
            }
            s.i += 1
        }
    }

    /// `<<EOF`, `<<-EOF`, `<< EOF`, `<<'EOF'`, `<<"EOF"`, `<<\EOF`, the cursor on the first `<`. Consumes the opener and
    /// returns its label, or consumes nothing and returns nil. With `-` the terminator may be indented with tabs.
    private static func heredocOpener(_ s: inout Scanner) -> (label: [UInt16], tabs: Bool)? {
        var j = s.i + 2
        var tabs = false
        if j < s.end, s.units[j] == U.minus { tabs = true; j += 1 }
        while j < s.end, U.isBlank(s.units[j]) { j += 1 }
        var quote: UInt16?
        if j < s.end, s.units[j] == U.squote || s.units[j] == U.dquote { quote = s.units[j]; j += 1 } else if j < s.end,
            s.units[j] == U.backslash { j += 1 }
        // A label starts with a letter or `_` unless quoted, so an arithmetic `1 << 2` opens nothing.
        guard j < s.end, quote != nil || U.isIdentifierStart(s.units[j]) else { return nil }
        let labelStart = j
        while j < s.end, U.isIdentifierPart(s.units[j]) || s.units[j] == U.minus || s.units[j] == U.dot { j += 1 }
        guard j > labelStart else { return nil }
        let label = Array(s.units[labelStart..<j])
        if let q = quote {
            guard j < s.end, s.units[j] == q else { return nil }
            j += 1
        }
        s.i = j
        return (label, tabs)
    }
}
