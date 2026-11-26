import Foundation

// HTML/XML and CSS (plan D3). One forward pass each; look-ahead is bounded (an entity's 32 units) or over a run the scan
// then consumes (a CSS statement up to its `;`, `{` or `}`), so each is linear in the length of the code (plan D2).

// MARK: - HTML and XML

enum MarkupLexer {
    /// `html`: `<script>` and `<style>` bodies are skipped (plain), as the spec's out-of-scope list says.
    static func lex(_ units: Units, html: Bool, into sink: inout TokenSink) {
        var s = Scanner(units)
        while !s.atEnd {
            let u = s.current
            let start = s.i
            if u == U.lt {
                if s.matches("<!--") {
                    s.i += 4
                    s.until("-->")
                    sink.add(start, s.i, .comment)
                    continue
                }
                if s.matches("<![CDATA[") {
                    s.i += 9
                    s.until("]]>")
                    sink.add(start, s.i, .string)
                    continue
                }
                if s.peek(1) == U.question {
                    s.i += 2
                    s.until("?>")
                    sink.add(start, s.i, .meta)
                    continue
                }
                if s.peek(1) == U.bang {
                    // `<!DOCTYPE …>` and other declarations, to their `>`.
                    s.i += 2
                    s.skipWhile { $0 != U.gt }
                    if !s.atEnd { s.i += 1 }
                    sink.add(start, s.i, .meta)
                    continue
                }
                let closing = s.peek(1) == U.slash
                let nameStart = start + (closing ? 2 : 1)
                if nameStart < s.end, isNameStart(s.units[nameStart]) {
                    s.i = nameStart
                    s.skipWhile(isNameUnit)
                    sink.add(nameStart, s.i, .tag)
                    let name = s.word(nameStart..<s.i, limit: 8, lowercased: true)
                    let selfClosed = attributes(&s, into: &sink)
                    if html, !closing, !selfClosed, let n = name, n == "script" || n == "style" {
                        // Raw text: plain up to the closing tag, which the loop then reads as a tag.
                        while !s.atEnd, !(s.current == U.lt && s.peek(1) == U.slash && s.matchesIgnoringCase(n, at: s.i + 2)) {
                            s.i += 1
                        }
                    }
                    continue
                }
                s.i += 1
                continue
            }
            if u == U.amp, let end = entityEnd(s, start) {
                sink.add(start, end, .constant)
                s.i = end
                continue
            }
            s.i += 1
        }
    }

    private static func isNameStart(_ u: UInt16) -> Bool { U.isLetter(u) || u == U.underscore || u == U.colon || u >= 0x80 }
    private static func isNameUnit(_ u: UInt16) -> Bool { isNameStart(u) || U.isDigit(u) || u == U.minus || u == U.dot }

    /// `&name;`, `&#123;`, `&#x1F;`: the end of the entity at `p` (after its `;`), or nil. At most 32 units are looked at.
    private static func entityEnd(_ s: Scanner, _ p: Int) -> Int? {
        var j = p + 1
        let limit = min(s.end, p + 32)
        if j < limit, s.units[j] == U.hash {
            j += 1
            let hex = j < limit && (s.units[j] == 0x78 || s.units[j] == 0x58)
            if hex { j += 1 }
            let digitsStart = j
            while j < limit, hex ? U.isHexDigit(s.units[j]) : U.isDigit(s.units[j]) { j += 1 }
            guard j > digitsStart else { return nil }
        } else {
            let nameStart = j
            while j < limit, U.isLetter(s.units[j]) || U.isDigit(s.units[j]) { j += 1 }
            guard j > nameStart, U.isLetter(s.units[nameStart]) else { return nil }
        }
        return j < limit && s.units[j] == U.semicolon ? j + 1 : nil
    }

    /// The inside of a start or end tag after its name: attribute names, `=`, values (quoted values span lines). Ends after
    /// `>` or `/>` (true for `/>`), or before a `<`, where a half-typed tag gives way to the next one.
    private static func attributes(_ s: inout Scanner, into sink: inout TokenSink) -> Bool {
        while !s.atEnd {
            let u = s.current
            let start = s.i
            switch u {
            case U.space, U.tab, U.lf, U.cr:
                s.i += 1
            case U.gt:
                s.i += 1
                return false
            case U.slash where s.peek(1) == U.gt:
                s.i += 2
                return true
            case U.lt:
                return false
            case U.dquote, U.squote:
                s.i += 1
                s.quoted(delimiter: u, escape: nil, multiline: true)
                sink.add(start, s.i, .string)
            case U.equals:
                s.i += 1
                s.skipWhile { U.isBlank($0) || U.isLineBreak($0) }
                guard !s.atEnd else { return false }
                let v = s.current, valueStart = s.i
                if v == U.dquote || v == U.squote {
                    s.i += 1
                    s.quoted(delimiter: v, escape: nil, multiline: true)
                } else {
                    s.skipWhile { !U.isBlank($0) && !U.isLineBreak($0) && $0 != U.gt && $0 != U.lt }
                }
                sink.add(valueStart, s.i, .string)
            default:
                s.skipWhile { !U.isBlank($0) && !U.isLineBreak($0) && $0 != U.slash && $0 != U.gt && $0 != U.equals
                    && $0 != U.dquote && $0 != U.squote && $0 != U.lt }
                if s.i == start {
                    s.i += 1  // a stray `/`
                } else {
                    sink.add(start, s.i, .attribute)
                }
            }
        }
        return false
    }
}

// MARK: - CSS

enum CSSLexer {
    /// What a `{` opened: rules (top level, `@media`), keyframe selectors (`@keyframes`), or declarations.
    private enum Block { case rules, keyframes, declarations }
    /// Where the scan is: in a selector, at the start of a statement inside declarations (not yet known to be a property
    /// or a nested rule), in a property name, in a value, or in an at-rule's prelude.
    private enum Mode { case selector, statement, property, value, prelude }

    private static let ruleListAtRules: Set<String> = [
        "media", "supports", "document", "layer", "container", "scope", "starting-style", "-moz-document",
    ]
    private static let keyframesAtRules: Set<String> = ["keyframes", "-webkit-keyframes", "-moz-keyframes"]

    static func lex(_ units: Units, lineComments: Bool, into sink: inout TokenSink) {
        var s = Scanner(units)
        var stack: [Block] = []
        var mode = Mode.selector
        var prelude = Block.declarations  // what the current at-rule's block will hold
        var inAttributeSelector = false
        func startMode() -> Mode { stack.last == .declarations ? .statement : .selector }
        while !s.atEnd {
            let u = s.current
            if U.isBlank(u) || U.isLineBreak(u) { s.i += 1; continue }
            let start = s.i
            if u == U.slash, s.peek(1) == U.star {
                s.i += 2
                s.until("*/")
                sink.add(start, s.i, .comment)
                continue
            }
            if lineComments, u == U.slash, s.peek(1) == U.slash {
                s.toLineEnd()
                sink.add(start, s.i, .comment)
                continue
            }
            if u == U.dquote || u == U.squote {
                s.i += 1
                s.quoted(delimiter: u, multiline: false)
                sink.add(start, s.i, .string)
                continue
            }
            if mode == .statement, u != U.rbrace, u != U.semicolon {
                mode = statementIsRule(s, from: start, lineComments: lineComments) ? .selector : .property
            }
            switch u {
            case U.lbrace:
                s.i += 1
                stack.append(mode == .prelude ? prelude : .declarations)
                mode = startMode()
                inAttributeSelector = false
                continue
            case U.rbrace:
                s.i += 1
                if !stack.isEmpty { stack.removeLast() }
                mode = startMode()
                continue
            case U.semicolon:
                s.i += 1
                mode = startMode()
                continue
            case U.at where isIdentStart(s, at: start + 1):
                s.i += 1
                identifier(&s)
                sink.add(start, s.i, .keyword)
                let name = s.word((start + 1)..<s.i, lowercased: true) ?? ""
                prelude = ruleListAtRules.contains(name) ? .rules : keyframesAtRules.contains(name) ? .keyframes : .declarations
                mode = .prelude
                continue
            case U.dollar where isIdentStart(s, at: start + 1):
                // A Sass variable; a `$name:` statement is a declaration.
                s.i += 1
                identifier(&s)
                sink.add(start, s.i, .meta)
                if mode == .selector || mode == .statement { mode = .property }
                continue
            case U.colon:
                s.i += 1
                if mode == .property {
                    mode = .value
                } else if mode == .selector {
                    // A pseudo-class or pseudo-element: plain, so `a:hover` is not two element names.
                    if s.peek() == U.colon { s.i += 1 }
                    if isIdentStart(s, at: s.i) { identifier(&s) }
                }
                continue
            case U.lbracket where mode == .selector:
                inAttributeSelector = true
                s.i += 1
                continue
            case U.rbracket where mode == .selector:
                inAttributeSelector = false
                s.i += 1
                continue
            case U.bang where mode == .value:
                s.i += 1
                let word = s.afterBlanks(s.i)
                if isIdentStart(s, at: word) {
                    s.i = word
                    identifier(&s)
                    sink.add(start, s.i, .keyword)  // `!important`
                }
                continue
            case U.hash:
                if mode == .selector, !inAttributeSelector, isIdentStart(s, at: start + 1) || U.isDigit(s.peek(1)) {
                    s.i += 1
                    identifier(&s)
                    sink.add(start, s.i, .attribute)
                    continue
                }
                if mode == .value || mode == .prelude, U.isHexDigit(s.peek(1)) {
                    s.i += 1
                    s.skipWhile(isIdentUnit)
                    sink.add(start, s.i, .number)  // `#fff`, `#00000080`
                    continue
                }
                s.i += 1
                continue
            case U.dot where mode == .selector && !inAttributeSelector && isIdentStart(s, at: start + 1):
                s.i += 1
                identifier(&s)
                sink.add(start, s.i, .attribute)
                continue
            default:
                break
            }
            let signed = (u == U.minus || u == U.plus) && !isIdentUnit(s.before(start))
                && (U.isDigit(s.peek(1)) || (s.peek(1) == U.dot && U.isDigit(s.peek(2))))
            if U.isDigit(u) || (u == U.dot && U.isDigit(s.peek(1))) || signed {
                if signed { s.i += 1 }
                s.number(suffix: true, percent: true)
                sink.add(start, s.i, .number)
                continue
            }
            if isIdentStart(s, at: start) {
                identifier(&s)
                let word = (start..<s.i)
                switch mode {
                case .selector:
                    if inAttributeSelector || s.before(start) == U.amp || s.before(start) == U.percent { break }
                    sink.add(word, stack.last == .keyframes ? .keyword : .tag)  // `from`, `to` in @keyframes
                case .property, .statement:
                    sink.add(word, .property)
                case .value, .prelude:
                    guard s.peek() == U.lparen else { break }
                    sink.add(word, .function)
                    if s.word(word, lowercased: true) == "url" {
                        // An unquoted URL is a string to its `)`; a quoted one is lexed as a string anyway.
                        s.i += 1
                        let body = s.afterBlanks(s.i)
                        if body < s.end, s.units[body] != U.dquote, s.units[body] != U.squote {
                            s.i = body
                            s.skipWhile { $0 != U.rparen && !U.isLineBreak($0) }
                            sink.add(body, s.i, .string)
                        }
                    }
                }
                continue
            }
            s.i += 1
        }
    }

    /// Identifier units: letters, digits, `-`, `_` and everything at or above 0x80.
    private static func isIdentUnit(_ u: UInt16) -> Bool { U.isIdentifierPart(u) || u == U.minus }

    /// An identifier starts with a letter, `_`, a non-ASCII unit, or `-` followed by one of those or another `-`.
    private static func isIdentStart(_ s: Scanner, at p: Int) -> Bool {
        guard p < s.end else { return false }
        let u = s.units[p]
        if U.isIdentifierStart(u) { return true }
        guard u == U.minus, p + 1 < s.end else { return false }
        let n = s.units[p + 1]
        return U.isIdentifierStart(n) || n == U.minus
    }

    /// Consumes an identifier (at least one unit), with backslash escapes inside it.
    private static func identifier(_ s: inout Scanner) {
        s.i += 1
        while !s.atEnd {
            if s.current == U.backslash, s.i + 1 < s.end, !U.isLineBreak(s.peek(1)) { s.i += 2; continue }
            guard isIdentUnit(s.current) else { return }
            s.i += 1
        }
    }

    /// Whether the statement at `p` inside a declaration block is a nested rule (`&:hover {`, `.child {`): a `{` comes before
    /// the next `;` or `}`. Strings and comments are skipped. The units looked at are the statement's own, which the scan
    /// reads next and the next statement starts after, so each unit is looked at here at most once.
    private static func statementIsRule(_ s: Scanner, from p: Int, lineComments: Bool) -> Bool {
        var j = p
        while j < s.end {
            let u = s.units[j]
            switch u {
            case U.lbrace: return true
            case U.semicolon, U.rbrace: return false
            case U.dquote, U.squote:
                j += 1
                while j < s.end, s.units[j] != u, !U.isLineBreak(s.units[j]) { j += s.units[j] == U.backslash ? 2 : 1 }
                j += 1
            case U.slash where j + 1 < s.end && s.units[j + 1] == U.star:
                j += 2
                while j + 1 < s.end, !(s.units[j] == U.star && s.units[j + 1] == U.slash) { j += 1 }
                j += 2
            case U.slash where lineComments && j + 1 < s.end && s.units[j + 1] == U.slash:
                while j < s.end, !U.isLineBreak(s.units[j]) { j += 1 }
            default:
                j += 1
            }
        }
        return false
    }
}
