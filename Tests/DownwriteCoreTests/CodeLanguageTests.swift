import XCTest
@testable import DownwriteCore

/// The info-string alias table (spec R1, R2).
final class CodeLanguageTests: XCTestCase {
    /// The spec's table, written out again so a change to `CodeLanguage.aliases` has to be made twice.
    private let table: [(CodeLanguage, [String])] = [
        (.swift, ["swift"]),
        (.objc, ["objc", "objective-c", "objectivec", "obj-c", "m", "mm"]),
        (.c, ["c", "h"]),
        (.cpp, ["cpp", "c++", "cc", "cxx", "hpp"]),
        (.java, ["java"]),
        (.kotlin, ["kotlin", "kt", "kts"]),
        (.go, ["go", "golang"]),
        (.rust, ["rust", "rs"]),
        (.javascript, ["javascript", "js", "jsx", "mjs", "cjs", "node"]),
        (.typescript, ["typescript", "ts", "tsx"]),
        (.python, ["python", "py", "python3"]),
        (.ruby, ["ruby", "rb"]),
        (.php, ["php"]),
        (.shell, ["bash", "sh", "zsh", "shell", "console"]),
        (.json, ["json", "jsonc", "json5"]),
        (.yaml, ["yaml", "yml"]),
        (.toml, ["toml"]),
        (.html, ["html", "htm", "xhtml", "vue", "svelte"]),
        (.xml, ["xml", "svg", "plist", "xsd", "xsl"]),
        (.css, ["css", "scss", "less"]),
        (.sql, ["sql", "mysql", "postgresql", "postgres", "sqlite", "plsql"]),
        (.markdown, ["markdown", "md"]),
        (.diff, ["diff", "patch"]),
    ]

    func testTwentyThreeLanguages() {
        XCTAssertEqual(CodeLanguage.allCases.count, 23)
        XCTAssertEqual(Set(table.map(\.0)), Set(CodeLanguage.allCases))
    }

    func testEveryAliasMapsInAnyASCIICase() {
        var count = 0
        for (language, words) in table {
            for w in words {
                count += 1
                XCTAssertEqual(CodeLanguage(infoWord: w), language, w)
                XCTAssertEqual(CodeLanguage(infoWord: w.uppercased()), language, w.uppercased())
                let mixed = String(w.enumerated().map { $0.offset % 2 == 0 ? Character($0.element.uppercased()) : $0.element })
                XCTAssertEqual(CodeLanguage(infoWord: mixed), language, mixed)
            }
        }
        XCTAssertEqual(CodeLanguage.aliases.count, count, "the table has exactly the spec's words")
    }

    func testOtherWordsMapToNothing() {
        for w in ["", "mermaid", "Mermaid", "math", "text", "plaintext", "swift{", "swift ", " swift", "js,", "c#", "cs",
                  "\u{0455}wift",          // Cyrillic small dze, a look-alike of `s`
                  "\u{212A}t",             // Kelvin sign, which Unicode lower-cases to `k`
                  "SW\u{0130}FT",          // dotted capital I
                  "ｓｗｉｆｔ"] {          // full-width
            XCTAssertNil(CodeLanguage(infoWord: w), "`\(w)`")
        }
    }

    func testTheFirstWordIsCutLikeTheAnalyzer() {
        XCTAssertEqual(CodeLanguage.firstWord(of: "swift"), "swift")
        XCTAssertEqual(CodeLanguage.firstWord(of: "Swift title=\"x\""), "swift")
        XCTAssertEqual(CodeLanguage.firstWord(of: "js{.line-numbers}"), "js")
        XCTAssertEqual(CodeLanguage.firstWord(of: "c++\tfile"), "c++")
        XCTAssertEqual(CodeLanguage.firstWord(of: ""), "")
        XCTAssertEqual(CodeLanguage.firstWord(of: "{.x}"), ".x}")
        XCTAssertEqual(CodeLanguage(infoWord: CodeLanguage.firstWord(of: "SWIFT{x}")), .swift)
    }

    func testTheInfoWordEntryPoint() {
        XCTAssertEqual(Highlighter.tokens("anything", infoWord: "mermaid"), [])
        XCTAssertEqual(Highlighter.tokens("anything", infoWord: ""), [])
        XCTAssertTrue(CodeLanguage.cssHasLineComments(infoWord: "SCSS"))
        XCTAssertTrue(CodeLanguage.cssHasLineComments(infoWord: "less"))
        XCTAssertFalse(CodeLanguage.cssHasLineComments(infoWord: "css"))
        XCTAssertTrue(CodeLanguage.shellIsConsole(infoWord: "Console"))
        for w in ["bash", "sh", "zsh", "shell"] { XCTAssertFalse(CodeLanguage.shellIsConsole(infoWord: w), w) }
        XCTAssertEqual(Highlighter.tokens("Don't\nx", infoWord: "console").map(\.range), [NSRange(location: 3, length: 2)])
        for w in ["bash", "sh", "zsh", "shell"] {
            XCTAssertEqual(Highlighter.tokens("Don't\nx", infoWord: w).map(\.range), [NSRange(location: 3, length: 4)], w)
        }
    }
}
