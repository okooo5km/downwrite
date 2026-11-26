import Foundation
import XCTest
@testable import DownwriteCore

/// The per-language fixtures in `Tests/Fixtures/highlight/<language>.txt` (plan D5). Each case is
///
///     ### name
///     ~~~ code            (or `~~~ code scss`: the info-string word, for a dialect)
///     <the code, any number of lines>
///     ~~~ tokens
///     keyword   "let"
///     number    "1"
///
/// The expected list is the *whole* token list in order: the kind padded to ten columns and the token's exact text as a
/// Swift-style quoted string. Anything not listed must be plain, because an extra token makes the lists differ.
enum HighlightFixtures {
    struct Case {
        var name: String
        var code: String
        /// The expected list, one `kind "text"` line per token, as written in the file (re-rendered canonically).
        var expected: [String]
        var line: Int
        /// The info-string word the case is lexed with (a dialect: `scss`), or nil for the file's language.
        var infoWord: String? = nil

        func tokens(_ language: CodeLanguage) -> [CodeToken] {
            infoWord.map { Highlighter.tokens(code, infoWord: $0) } ?? Highlighter.tokens(code, language: language)
        }
    }

    /// The languages whose lexer is written (the build adds them step by step); their fixture must have cases.
    static let implemented: [CodeLanguage] = [.swift, .objc, .c, .cpp, .java, .kotlin, .go, .rust, .javascript, .typescript, .php,
                                                .python, .ruby, .shell, .json, .yaml, .toml, .html, .xml, .css,
                                                .sql, .markdown, .diff]

    static func folder(file: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/highlight")
    }

    static func url(for language: CodeLanguage) -> URL {
        folder().appendingPathComponent("\(language.rawValue).txt")
    }

    static func cases(for language: CodeLanguage) throws -> [Case] {
        guard FileManager.default.fileExists(atPath: url(for: language).path) else { return [] }
        return try parse(String(contentsOf: url(for: language), encoding: .utf8))
    }

    /// All the code of a language's fixture, one case after another, for the fuzz and scaling tests.
    static func allCode(for language: CodeLanguage) -> String {
        ((try? cases(for: language)) ?? []).map(\.code).joined(separator: "\n")
    }

    enum ParseError: Error, CustomStringConvertible {
        case malformed(line: Int, String)
        var description: String {
            switch self { case let .malformed(line, why): return "fixture line \(line): \(why)" }
        }
    }

    static func parse(_ text: String) throws -> [Case] {
        let lines = text.components(separatedBy: "\n")
        var cases: [Case] = []
        var n = 0
        while n < lines.count {
            guard lines[n].hasPrefix("### ") else { n += 1; continue }
            let name = String(lines[n].dropFirst(4)).trimmingCharacters(in: .whitespaces)
            let headerLine = n + 1
            n += 1
            guard n < lines.count, lines[n] == "~~~ code" || lines[n].hasPrefix("~~~ code ") else {
                throw ParseError.malformed(line: n + 1, "expected `~~~ code` after `### \(name)`")
            }
            let word = lines[n].dropFirst("~~~ code".count).trimmingCharacters(in: .whitespaces)
            n += 1
            var code: [String] = []
            while n < lines.count, lines[n] != "~~~ tokens" {
                code.append(lines[n])
                n += 1
            }
            guard n < lines.count else { throw ParseError.malformed(line: n, "case `\(name)` has no `~~~ tokens`") }
            n += 1
            var expected: [String] = []
            while n < lines.count, !lines[n].hasPrefix("### ") {
                let line = lines[n].trimmingCharacters(in: .whitespaces)
                if !line.isEmpty {
                    guard let space = line.firstIndex(of: " "),
                          let kind = TokenKind(name: String(line[..<space])) else {
                        throw ParseError.malformed(line: n + 1, "not `kind \"text\"`: \(line)")
                    }
                    let quoted = line[space...].trimmingCharacters(in: .whitespaces)
                    guard let text = unquote(quoted) else { throw ParseError.malformed(line: n + 1, "bad quoted text: \(quoted)") }
                    expected.append(render(kind, text))
                }
                n += 1
            }
            cases.append(Case(name: name, code: code.joined(separator: "\n"), expected: expected, line: headerLine,
                              infoWord: word.isEmpty ? nil : word))
        }
        return cases
    }

    /// One token in the fixture format.
    static func render(_ kind: TokenKind, _ text: String) -> String {
        let name = kind.name
        return name + String(repeating: " ", count: max(1, 10 - name.count)) + quote(text)
    }

    static func render(_ tokens: [CodeToken], in code: String) -> [String] {
        let units = Array(code.utf16)
        return tokens.map { t in
            let end = min(units.count, t.range.location + t.range.length)
            let text = String(decoding: units[min(t.range.location, end)..<end], as: UTF16.self)
            return render(t.kind, text)
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    static func unquote(_ s: String) -> String? {
        let scalars = Array(s.unicodeScalars)
        guard scalars.count >= 2, scalars.first == "\"", scalars.last == "\"" else { return nil }
        var out = String.UnicodeScalarView()
        var k = 1
        while k < scalars.count - 1 {
            let c = scalars[k]
            if c == "\"" { return nil }
            guard c == "\\" else { out.append(c); k += 1; continue }
            k += 1
            guard k < scalars.count - 1 else { return nil }
            switch scalars[k] {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "r": out.append("\r")
            case "\"": out.append("\"")
            case "\\": out.append("\\")
            case "u":
                guard k + 1 < scalars.count, scalars[k + 1] == "{",
                      let close = scalars[(k + 2)...].firstIndex(of: "}") else { return nil }
                let hex = String(String.UnicodeScalarView(scalars[(k + 2)..<close]))
                guard let v = UInt32(hex, radix: 16), let u = Unicode.Scalar(v) else { return nil }
                out.append(u)
                k = close
            default: return nil
            }
            k += 1
        }
        return String(out)
    }
}

/// The R3 invariants, as one message per violation (empty when the tokens are fine).
func highlightInvariantViolations(_ tokens: [CodeToken], in code: String) -> [String] {
    let units = Array(code.utf16)
    var problems: [String] = []
    var previousEnd = 0
    func insidePair(_ p: Int) -> Bool {
        p > 0 && p < units.count && U.isHighSurrogate(units[p - 1]) && U.isLowSurrogate(units[p])
    }
    for (n, t) in tokens.enumerated() {
        let s = t.range.location, e = t.range.location + t.range.length
        if t.range.length <= 0 { problems.append("token \(n) \(t.range) is empty") }
        if s < 0 || e > units.count { problems.append("token \(n) \(t.range) is outside the code (\(units.count))"); continue }
        if s < previousEnd { problems.append("token \(n) \(t.range) starts before the previous token's end \(previousEnd)") }
        if insidePair(s) || insidePair(e) { problems.append("token \(n) \(t.range) splits a surrogate pair") }
        if t.range.length > 0, units[s..<e].allSatisfy(U.isLineBreak) { problems.append("token \(n) \(t.range) is only line breaks") }
        previousEnd = max(previousEnd, e)
    }
    return problems
}

final class HighlightFixtureTests: XCTestCase {
    private func check(_ language: CodeLanguage, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = HighlightFixtures.url(for: language)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "\(url.path) exists", file: file, line: line)
        let cases = try HighlightFixtures.cases(for: language)
        if HighlightFixtures.implemented.contains(language) {
            XCTAssertFalse(cases.isEmpty, "\(language) has fixture cases", file: file, line: line)
            XCTAssertTrue(cases.contains { $0.name.hasPrefix("half-typed") }, "\(language) has a half-typed case", file: file, line: line)
        }
        var names = Set<String>()
        for c in cases {
            XCTAssertTrue(names.insert(c.name).inserted, "\(language): case name `\(c.name)` is unique", file: file, line: line)
            if let w = c.infoWord {
                XCTAssertEqual(CodeLanguage(infoWord: w), language, "`\(c.name)`: \(w) is a \(language) word", file: file, line: line)
            }
            let tokens = c.tokens(language)
            let got = HighlightFixtures.render(tokens, in: c.code)
            if got != c.expected {
                XCTFail("""
                \(language).txt:\(c.line) `\(c.name)`
                --- expected
                \(c.expected.joined(separator: "\n"))
                --- got
                \(got.joined(separator: "\n"))
                """, file: file, line: line)
            }
            let problems = highlightInvariantViolations(tokens, in: c.code)
            XCTAssertTrue(problems.isEmpty, "\(language) `\(c.name)`: \(problems)", file: file, line: line)
        }
    }

    func testSwift() throws { try check(.swift) }
    func testObjectiveC() throws { try check(.objc) }
    func testC() throws { try check(.c) }
    func testCPlusPlus() throws { try check(.cpp) }
    func testJava() throws { try check(.java) }
    func testKotlin() throws { try check(.kotlin) }
    func testGo() throws { try check(.go) }
    func testRust() throws { try check(.rust) }
    func testJavaScript() throws { try check(.javascript) }
    func testTypeScript() throws { try check(.typescript) }
    func testPHP() throws { try check(.php) }
    func testPython() throws { try check(.python) }
    func testRuby() throws { try check(.ruby) }
    func testShell() throws { try check(.shell) }
    func testJSON() throws { try check(.json) }
    func testYAML() throws { try check(.yaml) }
    func testTOML() throws { try check(.toml) }
    func testHTML() throws { try check(.html) }
    func testXML() throws { try check(.xml) }
    func testCSS() throws { try check(.css) }
    func testSQL() throws { try check(.sql) }
    func testMarkdown() throws { try check(.markdown) }
    func testDiff() throws { try check(.diff) }

    func testTheReaderReadsTheFormat() throws {
        let text = """
        A preamble line, ignored.

        ### first case
        ~~~ code
        let s = "a\\tb"
        ```
        ~~~ tokens
        keyword   "let"
        string "\\"a\\\\tb\\""

        ### second
        ~~~ code scss

        ~~~ tokens
        """
        let cases = try HighlightFixtures.parse(text)
        XCTAssertEqual(cases.map(\.name), ["first case", "second"])
        XCTAssertEqual(cases[0].code, "let s = \"a\\tb\"\n```")
        XCTAssertEqual(cases[0].expected, ["keyword   \"let\"", "string    \"\\\"a\\\\tb\\\"\""])
        XCTAssertNil(cases[0].infoWord)
        XCTAssertEqual(cases[1].infoWord, "scss")
        XCTAssertEqual(cases[1].code, "")
        XCTAssertEqual(cases[1].expected, [])
        XCTAssertThrowsError(try HighlightFixtures.parse("### x\n~~~ code\na\n~~~ tokens\nbogus \"a\"\n"))
        XCTAssertThrowsError(try HighlightFixtures.parse("### x\nno code marker\n"))
    }

    func testQuotingRoundTrips() {
        for s in ["", "plain", "a\"b", "back\\slash", "tab\tnew\nline\r", "\u{1}\u{7F}", "😀 é 字"] {
            XCTAssertEqual(HighlightFixtures.unquote(HighlightFixtures.quote(s)), s, s)
        }
        XCTAssertEqual(HighlightFixtures.quote("\u{1B}"), "\"\\u{1B}\"")
        XCTAssertEqual(HighlightFixtures.render(.attribute, "x"), "attribute \"x\"")
        XCTAssertEqual(HighlightFixtures.render(.string, "x"), "string    \"x\"")
    }

    func testEveryFixtureFileNamesALanguage() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: HighlightFixtures.folder().path)
        for f in files where f.hasSuffix(".txt") {
            XCTAssertNotNil(CodeLanguage(rawValue: String(f.dropLast(4))), "\(f) is named after a CodeLanguage")
        }
    }
}
