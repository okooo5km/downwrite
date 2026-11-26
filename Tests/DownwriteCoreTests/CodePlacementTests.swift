import XCTest
@testable import DownwriteCore

/// Spec R6, plan "Probe" and D6: `CodeBlockInfo.language` and `.lineStarts`, and the token pieces placed from them. Every
/// row of the plan's probe table is a case here; the three tab rows are the fallback (nil, no tokens).
final class CodePlacementTests: XCTestCase {
    private func units(_ s: String) -> [UInt16] { Array(s.utf16) }

    private func slice(_ s: String, _ location: Int, _ length: Int) -> String {
        String(decoding: units(s)[location..<(location + length)], as: UTF16.self)
    }

    private func onlyBlock(_ doc: String, file: StaticString = #filePath, line: UInt = #line) -> CodeBlockInfo? {
        let blocks = MarkdownAnalyzer.analyze(doc).codeBlocks
        XCTAssertEqual(blocks.count, 1, "one code block in \(doc.debugDescription)", file: file, line: line)
        return blocks.first
    }

    /// Code line *i* sits at `lineStarts[i]` in the document, on document line `firstLine + 1 + i`.
    private func assertPlaced(_ doc: String, _ block: CodeBlockInfo, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let starts = block.lineStarts else { return XCTFail("\(label): not placed", file: file, line: line) }
        let codeLines = block.text.components(separatedBy: "\n")
        XCTAssertEqual(starts.count, codeLines.count, "\(label): one start per code line", file: file, line: line)
        let src = SourceText(doc)
        for (i, codeLine) in codeLines.enumerated() where i < starts.count {
            let length = codeLine.utf16.count
            XCTAssertEqual(slice(doc, starts[i], length), codeLine, "\(label): line \(i)", file: file, line: line)
            XCTAssertEqual(src.lineIndex(containing: starts[i]), block.firstLine + 1 + i, "\(label): on its own document line", file: file, line: line)
            XCTAssertEqual(starts[i] + length, src.lineContentEnds[block.firstLine + 1 + i], "\(label): ends its line", file: file, line: line)
        }
    }

    /// Every token piece's document text is its code text: the pieces read in document order equal the tokens split at their
    /// line breaks (empty segments dropped), text and kind alike, and none lies outside its placed code line.
    private func assertTokensPlaced(_ doc: String, _ block: CodeBlockInfo, tokens: [CodeToken], _ label: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        var highlights = CodeHighlights()
        highlights.add(tokens, of: block)
        guard let starts = block.lineStarts else {
            XCTAssertTrue(highlights.isEmpty, "\(label): an unplaced block gets nothing", file: file, line: line)
            return
        }
        var expected: [String] = []
        for t in tokens {
            for segment in slice(block.text, t.range.location, t.range.length).components(separatedBy: "\n") where !segment.isEmpty {
                expected.append("\(t.kind.name) \(segment.debugDescription)")
            }
        }
        var actual: [String] = []
        let codeLines = block.text.components(separatedBy: "\n")
        for lineIndex in highlights.lines.keys.sorted() {
            let i = lineIndex - block.firstLine - 1
            XCTAssertTrue(i >= 0 && i < starts.count, "\(label): piece on a code line", file: file, line: line)
            guard i >= 0 && i < starts.count else { continue }
            for piece in highlights[line: lineIndex] {
                XCTAssertGreaterThanOrEqual(piece.range.location, starts[i], "\(label): piece before the code (a prefix)", file: file, line: line)
                XCTAssertLessThanOrEqual(NSMaxRange(piece.range), starts[i] + codeLines[i].utf16.count, "\(label): piece past the line", file: file, line: line)
                XCTAssertGreaterThan(piece.range.length, 0, file: file, line: line)
                actual.append("\(piece.kind.name) \(slice(doc, piece.range.location, piece.range.length).debugDescription)")
            }
        }
        XCTAssertEqual(actual, expected, "\(label)", file: file, line: line)
    }

    // MARK: The probe rows

    /// (label, document, cmark's code as the probe found it). All of these are placed line for line.
    private let placedRows: [(String, String, String)] = [
        ("plain", "```swift\nlet a = 1\n  let b\n```\n", "let a = 1\n  let b"),
        ("fence indented 2", "  ```swift\n  let a = 1\n    let b\n let c\nd\n  ```\n", "let a = 1\n  let b\nlet c\nd"),
        ("fence indented 3", "   ```js\n   x\n  y\n      z\n   ```\n", "x\ny\n   z"),
        ("quote", "> ```swift\n> let a = 1\n>   let b\n> ```\n", "let a = 1\n  let b"),
        ("quote, no space", ">```swift\n>let a = 1\n>  let b\n>```\n", "let a = 1\n let b"),
        ("quote, mixed spacing", "> ```c\n>  two\n>   three\n>no\n> ```\n", " two\n  three\nno"),
        ("nested quote", "> > ```c\n> > int x;\n> >  y\n> > ```\n", "int x;\n y"),
        ("quote, blank line", "> ```c\n> a\n>\n> b\n> ```\n", "a\n\nb"),
        ("quote, blank line of spaces", "> ```c\n> a\n>    \n> b\n> ```\n", "a\n   \nb"),
        ("list item, fence on its own line", "- item\n\n  ```swift\n  let a = 1\n    let b\n  ```\n", "let a = 1\n  let b"),
        ("fence on the list marker line", "- ```swift\n  let a\n  ```\n", "let a"),
        ("list with tabs", "-\t```swift\n\tlet a\n\t\tb\n\t```\n", "let a\n\tb"),
        ("quote inside a list", "- > ```js\n  > a\n  >  b\n  > ```\n", "a\n b"),
        ("ordered list, 4-space body", "1.  ```c\n    \tx\n    ```\n", "\tx"),
        ("tab inside the body", "```c\n\tx\n  \ty\n```\n", "\tx\n  \ty"),
        ("lazy line", "> ```swift\n> let a = 1\nlazy\n> ```\n", "let a = 1"),
        ("under-indented line ends a list item", "1. x\n\n   ```py\n   a\n  b\n", "a"),
        ("unclosed at the end", "```js\na\nb", "a\nb"),
        ("unclosed, final newline", "```js\na\nb\n", "a\nb"),
        ("unclosed, trailing blank lines", "```js\na\n\n\n", "a\n\n"),
        ("CRLF", "```swift\r\nlet a = 1\r\nlet b = 2\r\n```\r\n", "let a = 1\nlet b = 2"),
        ("tilde fence", "~~~swift\nlet a = 1\n~~~\n", "let a = 1"),
        ("front matter above", "---\ntitle: x\n---\n```swift\nlet a = 1\n```\n", "let a = 1"),
        ("emoji in a string", "```swift\nlet s = \"😀 \u{1F469}\u{200D}\u{1F4BB}\" // 😀\nlet n = 1\n```\n",
         "let s = \"😀 \u{1F469}\u{200D}\u{1F4BB}\" // 😀\nlet n = 1"),
    ]

    func testEveryProbeRowIsPlacedLineForLine() {
        for (label, doc, code) in placedRows {
            guard let block = onlyBlock(doc) else { continue }
            XCTAssertEqual(block.text, code, "\(label): cmark's code as the probe found it")
            XCTAssertFalse(block.language.isEmpty, label)
            assertPlaced(doc, block, label)
        }
    }

    func testEveryProbeRowsTokensLandOnTheirCode() {
        for (label, doc, _) in placedRows {
            guard let block = onlyBlock(doc) else { continue }
            for language in [CodeLanguage.swift, .javascript, .c] {
                let tokens = Highlighter.tokens(block.text, language: language)
                assertTokensPlaced(doc, block, tokens: tokens, "\(label) as \(language)")
            }
            // A token over the whole code (as a block comment would be) is split into one piece per non-empty line.
            assertTokensPlaced(doc, block, tokens: [CodeToken(range: NSRange(location: 0, length: block.text.utf16.count), kind: .comment)],
                               "\(label), one token over everything")
        }
    }

    /// The three rows where cmark expands a tab that its container only partly consumed: the code has spaces where the
    /// document has the tab, so no line-for-line placement exists, and the block gets no tokens.
    func testPartlyConsumedTabsAreNotPlaced() {
        let rows: [(String, String, String)] = [
            ("quote then tab", ">\t```swift\n>\tlet a = 1\n>\t\tlet b\n>\t```\n", " let a = 1\n \tlet b"),
            ("tab under an indented fence", "  ```c\n\tx\n  ```\n", "  x"),
            ("tab as list continuation", "- a\n\n\t```c\n\tx\n\t```\n", " x"),
        ]
        for (label, doc, code) in rows {
            guard let block = onlyBlock(doc) else { continue }
            XCTAssertEqual(block.text, code, "\(label): cmark expanded the tab")
            XCTAssertFalse(block.language.isEmpty, label)
            XCTAssertNil(block.lineStarts, "\(label): falls back to no tokens")
            let cache = HighlightCache()
            XCTAssertTrue(cache.highlights(for: [block]).isEmpty, label)
            XCTAssertEqual(cache.lexRuns, 0, "\(label): nothing is lexed")
        }
    }

    func testTheFirstLineOfAQuoteThenTabBlockWouldBeMisplacedWithoutTheSuffixCheck() throws {
        // What the suffix check guards against: placed by length alone, line 0 would start on the tab.
        let doc = ">\t```swift\n>\tlet a = 1\n>\t```\n"
        let block = try XCTUnwrap(onlyBlock(doc))
        let src = SourceText(doc)
        let end = src.lineContentEnds[1]
        XCTAssertNotEqual(slice(doc, end - block.text.utf16.count, block.text.utf16.count), block.text)
        XCTAssertNil(block.lineStarts)
    }

    func testABlockWithMoreCodeLinesThanDocumentLinesIsNotPlaced() {
        let src = SourceText("```c\na\n```\n")
        XCTAssertEqual(CodePlacement.lineStarts(text: "a", firstLine: 0, lastLine: 2, in: src), [5])
        XCTAssertNil(CodePlacement.lineStarts(text: "a\nb\nc", firstLine: 0, lastLine: 2, in: src), "more lines than the block has")
        XCTAssertNil(CodePlacement.lineStarts(text: "a\nb", firstLine: 2, lastLine: 9, in: src), "past the end of the document")
        XCTAssertNil(CodePlacement.lineStarts(text: "ab", firstLine: 0, lastLine: 2, in: src), "longer than its line")
        // An unclosed block ending in empty lines: the analyzer's block stops at `a` (line 1), cmark's code goes on.
        let unclosed = SourceText("```c\na\n\n\n")
        XCTAssertEqual(CodePlacement.lineStarts(text: "a\n\n", firstLine: 0, lastLine: 1, in: unclosed), [5, 7, 8])
        XCTAssertNil(CodePlacement.lineStarts(text: "a\nb", firstLine: 0, lastLine: 1, in: SourceText("```c\na\nb\n")),
                     "past the block only an empty line is accepted")
    }

    // MARK: The language word

    func testTheLanguageIsTheFirstWordLowerCased() {
        let cases: [(String, String)] = [
            ("```Swift {.numbered}\nx\n```\n", "swift"), ("```JS\tlinenos\nx\n```\n", "js"), ("```c{x}\nx\n```\n", "c"),
            ("```\nx\n```\n", ""), ("~~~ \nx\n~~~\n", ""), ("```zz\nx\n```\n", "zz"), ("```mermaid\ngraph TD\n```\n", "mermaid"),
        ]
        for (doc, language) in cases {
            let block = onlyBlock(doc)
            XCTAssertEqual(block?.language, language, doc.debugDescription)
            XCTAssertEqual(block?.lineStarts == nil, language.isEmpty, "placed exactly when there is a word: \(doc.debugDescription)")
        }
    }

    func testIndentedBlocksHaveNoLanguageAndNoPlacement() {
        let block = onlyBlock("para\n\n    let a = 1\n    let b\n")
        XCTAssertEqual(block?.language, "")
        XCTAssertNil(block?.lineStarts)
    }

    func testATableCellAnalysisHasNoRecords() {
        XCTAssertEqual(MarkdownAnalyzer.analyzeTableCell("`x`").codeBlocks, [])
        XCTAssertEqual(MarkdownAnalyzer.analyzeTableCell("```swift x```").codeBlocks, [])
    }

    func testBlocksAfterATableAndInADocumentWithManyBlocksArePlaced() {
        let doc = "| a | b |\n| - | - |\n| 1 | 2 |\n```swift\nlet a = 1\n```\n\ntext\n\n> ```js\n> f(1)\n> ```\n\n- x\n\n  ```c\n  int y;\n  ```\n"
        let blocks = MarkdownAnalyzer.analyze(doc).codeBlocks
        XCTAssertEqual(blocks.map(\.language), ["swift", "js", "c"])
        for b in blocks {
            assertPlaced(doc, b, b.language)
            assertTokensPlaced(doc, b, tokens: Highlighter.tokens(b.text, infoWord: b.language), b.language)
        }
    }

    // MARK: Fuzz over containers

    /// Random container prefixes (quotes, list items, tabs, indented fences, under-indented and lazy lines) around a fenced
    /// block of random code: every block the analyzer places has each code line exactly at its start, and its tokens land
    /// on their own text. Some blocks are expected to fall back (tabs); none may be misplaced.
    func testRandomContainersNeverMisplaceCode() {
        var seed: UInt64 = 0xC0DE_B10C_5EED_0001
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(truncatingIfNeeded: (seed >> 33) % UInt64(n))
        }
        // (first line's prefix, the following lines' prefix)
        let containers: [(String, String)] = [
            ("", ""), ("> ", "> "), (">", ">"), (">\t", ">\t"), ("> > ", "> > "), (">  ", "> "), ("- ", "  "), ("-\t", "\t"),
            ("1. ", "   "), ("1.  ", "    "), ("10. ", "    "), ("- > ", "  > "), ("> - ", ">   "), ("  ", "  "), ("   ", " "),
            (" ", "\t"), ("* ", "\t"), ("> ", ""), ("- ", " "),
        ]
        let fragments = ["let x = 1", "f(\"s\")", "/* c */", "// note", "\t", "  ", "\"open", "`t`", "0x1F", "a.b(c)", "😀", "é",
                         "int *p;", "#define X 1", "/*", "*/", "''", "\\", " ", "return /re/g"]
        let languages = ["swift", "js", "c", "Swift", "ts", "rust"]
        var placed = 0, notPlaced = 0
        for _ in 0..<400 {
            let (first, rest) = containers[next(containers.count)]
            let fence = ["```", "~~~", "````"][next(3)]
            let lineCount = 1 + next(5)
            var doc = next(3) == 0 ? "Intro\n\n" : ""
            doc += first + fence + languages[next(languages.count)] + "\n"
            for _ in 0..<lineCount {
                var line = ""
                for _ in 0..<next(4) { line += fragments[next(fragments.count)] }
                doc += (next(8) == 0 ? "" : rest) + line + "\n"
            }
            if next(4) != 0 { doc += rest + fence + "\n" }
            if next(3) == 0 { doc += "\nafter\n" }
            for block in MarkdownAnalyzer.analyze(doc).codeBlocks {
                guard block.lineStarts != nil else { notPlaced += 1; continue }
                placed += 1
                assertPlaced(doc, block, doc.debugDescription)
                for language in [CodeLanguage.swift, .javascript, .c] {
                    assertTokensPlaced(doc, block, tokens: Highlighter.tokens(block.text, language: language), doc.debugDescription)
                }
            }
        }
        XCTAssertGreaterThan(placed, 150, "most blocks are placed")
        XCTAssertGreaterThan(notPlaced, 5, "the tab containers fall back")
    }
}
