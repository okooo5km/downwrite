import Foundation

// SQL, Markdown and diff (plan D3). SQL is a plain forward pass; Markdown and diff decide line by line. Every search
// inside a Markdown line either consumes what it scanned or fails once per line and kind, so the cost stays linear
// (plan D2).

// MARK: - SQL

enum SQLLexer {
    static let keywords = highlightWords("""
    ADD ALL ALTER ANALYZE AND ANY AS ASC AUTOINCREMENT AUTO_INCREMENT BEGIN BETWEEN BY CASCADE CASE CHECK COLLATE COLUMN
    COMMIT CONFLICT CONSTRAINT CREATE CROSS DATABASE DECLARE DEFAULT DELETE DESC DISTINCT DO DROP EACH ELSE END ESCAPE
    EXCEPT EXISTS EXPLAIN FETCH FIRST FOR FOREIGN FROM FULL FUNCTION GRANT GROUP HAVING IF ILIKE IN INDEX INNER INSERT
    INTERSECT INTO IS JOIN KEY LANGUAGE LEFT LIKE LIMIT LOOP NATURAL NEXT NOT NOTHING OFFSET ON ONLY OR ORDER OUTER OVER
    PARTITION PRIMARY PROCEDURE RECURSIVE REFERENCES RENAME REPLACE RETURN RETURNING RETURNS REVOKE RIGHT ROLLBACK ROW
    ROWS SCHEMA SELECT SET SHOW TABLE TEMP TEMPORARY THEN TO TRANSACTION TRIGGER TRUNCATE UNION UNIQUE UPDATE USE USING
    VALUES VIEW WHEN WHERE WHILE WINDOW WITH
    """)
    static let types = highlightWords("""
    BIGINT BIGSERIAL BINARY BIT BLOB BOOL BOOLEAN BYTEA CHAR CHARACTER CLOB DATE DATETIME DECIMAL DOUBLE FLOAT INT
    INTEGER INTERVAL JSON JSONB MONEY NCHAR NUMERIC NVARCHAR PRECISION REAL SERIAL SMALLINT TEXT TIME TIMESTAMP
    TIMESTAMPTZ TINYINT UUID VARBINARY VARCHAR VARYING
    """)
    static let constants = highlightWords("NULL TRUE FALSE")

    static func lex(_ units: Units, into sink: inout TokenSink) {
        var s = Scanner(units)
        while !s.atEnd {
            let u = s.current
            let start = s.i
            if u == U.minus, s.peek(1) == U.minus {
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
            if u == U.squote {
                s.i += 1
                doubled(&s, U.squote)
                sink.add(start, s.i, .string)
                continue
            }
            if u == U.dquote || u == U.backtick {
                // A quoted identifier: plain, read whole so its contents are not words.
                s.i += 1
                doubled(&s, u)
                continue
            }
            if (U.isDigit(u) || (u == U.dot && U.isDigit(s.peek(1)))) && !U.isIdentifierPart(s.before(start)) {
                s.number(suffix: false)
                sink.add(start, s.i, .number)
                continue
            }
            if U.isIdentifierStart(u) {
                let range = s.identifier()
                let word = s.word(range).map(CodeLanguage.asciiUppercased)
                if s.before(start) != U.dot, let w = word {
                    if keywords.contains(w) { sink.add(range, .keyword); continue }
                    if types.contains(w) { sink.add(range, .type); continue }
                    if constants.contains(w) { sink.add(range, .constant); continue }
                }
                if s.peek() == U.lparen { sink.add(range, .function) }  // `COUNT(*)`, but not `users (id)`
                continue
            }
            s.i += 1
        }
    }

    /// A quoted run after its opening `q`, where `qq` is a `q` inside it; spans lines.
    private static func doubled(_ s: inout Scanner, _ q: UInt16) {
        while !s.atEnd {
            if s.current == q {
                if s.peek(1) == q { s.i += 2; continue }
                s.i += 1
                return
            }
            s.i += 1
        }
    }
}

// MARK: - Markdown

enum MarkdownLexer {
    /// The longest backtick run a code span is looked for with; longer runs are plain (a code span is searched for at most
    /// once per run length per line, so this bounds the failed searches).
    static let maxTicks = 16

    static func lex(_ units: Units, into sink: inout TokenSink) {
        var s = Scanner(units)
        var fence: (char: UInt16, length: Int)?
        while !s.atEnd {
            let lineStart = s.i
            let lineEnd = s.lineEnd()
            var j = lineStart
            while j < lineEnd, j - lineStart < 3, s.units[j] == U.space { j += 1 }
            if let f = fence {
                // Inside a fence every line is code, the closing fence too.
                if fenceRun(s, at: j, lineEnd: lineEnd).map({ $0.char == f.char && $0.length >= f.length && $0.onlyFence }) == true {
                    fence = nil
                }
                sink.add(lineStart, lineEnd, .string)
            } else if let f = fenceRun(s, at: j, lineEnd: lineEnd), f.opens {
                fence = (f.char, f.length)
                sink.add(j, lineEnd, .string)
            } else if j < lineEnd, s.units[j] == U.gt {
                sink.add(j, lineEnd, .comment)
            } else if let hashes = headingMarks(s, at: j, lineEnd: lineEnd) {
                sink.add(j, j + hashes, .keyword)
                inline(s, from: j + hashes, to: lineEnd, into: &sink)
            } else if !isThematicBreak(s, from: j, to: lineEnd) {
                inline(s, from: listContent(s, at: j, lineEnd: lineEnd), to: lineEnd, into: &sink)
            }
            s.i = lineEnd
            s.skipLineBreak()
        }
    }

    /// A run of three or more backticks or tildes at `p`: its character, its length, whether it can open a fence (a
    /// backtick fence's info string has no backtick) and whether nothing but blanks follows it (a closing fence).
    private static func fenceRun(_ s: Scanner, at p: Int, lineEnd: Int) -> (char: UInt16, length: Int, opens: Bool, onlyFence: Bool)? {
        guard p < lineEnd, s.units[p] == U.backtick || s.units[p] == U.tilde else { return nil }
        let c = s.units[p]
        var j = p
        while j < lineEnd, s.units[j] == c { j += 1 }
        guard j - p >= 3 else { return nil }
        var opens = true, onlyFence = true
        for k in j..<lineEnd {
            if c == U.backtick, s.units[k] == U.backtick { opens = false }
            if !U.isBlank(s.units[k]) { onlyFence = false }
        }
        return (c, j - p, opens, onlyFence)
    }

    /// The number of `#`s of an ATX heading at `p` (one to six, then a blank or the line's end), or nil.
    private static func headingMarks(_ s: Scanner, at p: Int, lineEnd: Int) -> Int? {
        var j = p
        while j < lineEnd, s.units[j] == U.hash, j - p < 7 { j += 1 }
        let n = j - p
        guard n >= 1, n <= 6, j == lineEnd || U.isBlank(s.units[j]) else { return nil }
        return n
    }

    /// `***`, `---`, `___` (three or more of one, blanks between): a rule, plain rather than read as emphasis.
    private static func isThematicBreak(_ s: Scanner, from p: Int, to lineEnd: Int) -> Bool {
        guard p < lineEnd else { return false }
        let c = s.units[p]
        guard c == U.star || c == U.minus || c == U.underscore else { return false }
        var count = 0
        for k in p..<lineEnd {
            if s.units[k] == c { count += 1 } else if !U.isBlank(s.units[k]) { return false }
        }
        return count >= 3
    }

    /// Where a list item's text starts: after `- `, `* `, `+ ` or `1. `/`1) `; otherwise `p`.
    private static func listContent(_ s: Scanner, at p: Int, lineEnd: Int) -> Int {
        guard p < lineEnd else { return p }
        let c = s.units[p]
        if (c == U.minus || c == U.star || c == U.plus), p + 1 == lineEnd || U.isBlank(s.units[p + 1]) { return p + 1 }
        var j = p
        while j < lineEnd, j - p < 9, U.isDigit(s.units[j]) { j += 1 }
        if j > p, j < lineEnd, s.units[j] == U.dot || s.units[j] == U.rparen, j + 1 == lineEnd || U.isBlank(s.units[j + 1]) {
            return j + 1
        }
        return p
    }

    /// Code spans as `string`, emphasis and strikethrough marks as `keyword`, link destinations as `string`, in one line.
    private static func inline(_ s: Scanner, from p: Int, to lineEnd: Int, into sink: inout TokenSink) {
        var failedTicks = Set<Int>()   // backtick run lengths with no closing run left on this line
        var noCloseParen = false       // no `)` left on this line
        var i = p
        while i < lineEnd {
            let u = s.units[i]
            if u == U.backslash { i = min(i + 2, lineEnd); continue }
            if u == U.backtick {
                var j = i
                while j < lineEnd, s.units[j] == U.backtick { j += 1 }
                let n = j - i
                if n <= maxTicks, !failedTicks.contains(n), let close = closingTicks(s, n, from: j, to: lineEnd) {
                    sink.add(i, close, .string)
                    i = close
                } else {
                    if n <= maxTicks { failedTicks.insert(n) }
                    i = j
                }
                continue
            }
            if u == U.star || u == U.underscore || u == U.tilde {
                var j = i
                while j < lineEnd, s.units[j] == u { j += 1 }
                let before = i > p ? s.units[i - 1] : U.space
                let after = j < lineEnd ? s.units[j] : U.space
                let opens = !U.isBlank(after), closes = !U.isBlank(before)
                let intraword = isWordUnit(before) && isWordUnit(after)
                let fits = u == U.tilde ? j - i == 2 : j - i <= 3
                if fits, opens || closes, !(u == U.underscore && intraword) { sink.add(i, j, .keyword) }
                i = j
                continue
            }
            if u == U.rbracket, i + 1 < lineEnd, s.units[i + 1] == U.lparen {
                i += 2
                guard !noCloseParen else { continue }
                var k = i
                while k < lineEnd, s.units[k] != U.rparen { k += 1 }
                if k < lineEnd {
                    sink.add(i, k, .string)
                    i = k + 1
                } else {
                    noCloseParen = true
                }
                continue
            }
            i += 1
        }
    }

    private static func isWordUnit(_ u: UInt16) -> Bool { U.isLetter(u) || U.isDigit(u) || u >= 0x80 }

    /// The end of the next run of exactly `n` backticks from `p` on the line, or nil.
    private static func closingTicks(_ s: Scanner, _ n: Int, from p: Int, to lineEnd: Int) -> Int? {
        var k = p
        while k < lineEnd {
            guard s.units[k] == U.backtick else { k += 1; continue }
            var m = k
            while m < lineEnd, s.units[m] == U.backtick { m += 1 }
            if m - k == n { return m }
            k = m
        }
        return nil
    }
}

// MARK: - diff

enum DiffLexer {
    private static let headers = ["diff ", "index ", "new file mode", "deleted file mode", "old mode", "new mode",
                                  "similarity index", "dissimilarity index", "rename from", "rename to", "copy from",
                                  "copy to", "Binary files", "Only in "]

    static func lex(_ units: Units, into sink: inout TokenSink) {
        var s = Scanner(units)
        // Lines left in the current hunk by its header's counts (old side, new side); nil outside a counted hunk.
        var remaining: (old: Int, new: Int)?
        while !s.atEnd {
            let start = s.i
            let end = s.lineEnd()
            let c = s.current
            if let r = remaining, r.old > 0 || r.new > 0, c == U.plus || c == U.minus || c == U.space || c == U.backslash
                || U.isLineBreak(c) {
                switch c {
                case U.plus: sink.add(start, end, .inserted); remaining = (r.old, r.new - 1)
                case U.minus: sink.add(start, end, .deleted); remaining = (r.old - 1, r.new)
                case U.backslash: sink.add(start, end, .comment)
                default: remaining = (r.old - 1, r.new - 1)
                }
            } else {
                remaining = nil
                if s.matches("@@") {
                    remaining = counts(s, from: start + 2, to: end)
                    // `@@ -1,3 +1,4 @@ context`: the header to its closing `@@`; the context after it is plain.
                    var k = start + 2
                    while k + 1 < end, !(s.units[k] == U.at && s.units[k + 1] == U.at) { k += 1 }
                    sink.add(start, k + 1 < end ? k + 2 : end, .meta)
                } else if (s.matches("+++") || s.matches("---")), start + 3 == end || U.isBlank(s.peek(3)) {
                    sink.add(start, end, .meta)
                } else if headers.contains(where: { s.matches($0) }) {
                    sink.add(start, end, .meta)
                } else if c == U.plus {
                    sink.add(start, end, .inserted)
                } else if c == U.minus {
                    sink.add(start, end, .deleted)
                } else if c == U.backslash {
                    sink.add(start, end, .comment)  // `\ No newline at end of file`
                }
            }
            s.i = end
            s.skipLineBreak()
        }
    }

    /// The line counts of `@@ -a,b +c,d @@` (a missing count is 1), or nil when the header is not in that form.
    private static func counts(_ s: Scanner, from p: Int, to end: Int) -> (old: Int, new: Int)? {
        var j = s.afterBlanks(p)
        func range(_ sign: UInt16) -> Int? {
            guard j < end, s.units[j] == sign else { return nil }
            j += 1
            let digits = j
            while j < end, U.isDigit(s.units[j]), j - digits < 9 { j += 1 }
            guard j > digits else { return nil }
            guard j < end, s.units[j] == U.comma else { return 1 }
            j += 1
            var n = 0
            let countStart = j
            while j < end, U.isDigit(s.units[j]), j - countStart < 9 { n = n * 10 + Int(s.units[j] - U.zero); j += 1 }
            return j > countStart ? n : nil
        }
        guard let old = range(U.minus) else { return nil }
        j = s.afterBlanks(j)
        guard let new = range(U.plus) else { return nil }
        j = s.afterBlanks(j)
        return s.matches("@@", at: j) ? (old, new) : nil
    }
}
