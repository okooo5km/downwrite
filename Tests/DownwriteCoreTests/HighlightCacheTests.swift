import XCTest
@testable import DownwriteCore

/// Spec R10, plan D6: `HighlightCache` lexes a block only when its (info word, code) is new, keeps exactly what one pass
/// used, and `CodeHighlights` places the tokens per document line.
final class HighlightCacheTests: XCTestCase {
    private func blocks(_ doc: String) -> [CodeBlockInfo] { MarkdownAnalyzer.analyze(doc).codeBlocks }

    /// A cache whose lexer records what it was asked to lex and lexes for real.
    private func recordingCache() -> (HighlightCache, () -> [String]) {
        var asked: [String] = []
        let cache = HighlightCache { code, word in
            asked.append("\(word):\(code)")
            return Highlighter.tokens(code, infoWord: word)
        }
        return (cache, { asked })
    }

    func testTheSameBlockTwiceLexesOnce() {
        let (cache, asked) = recordingCache()
        let doc = blocks("```swift\nlet a = 1\n```\n\ntext\n\n```swift\nlet a = 1\n```\n")
        let first = cache.highlights(for: doc)
        XCTAssertEqual(cache.lexRuns, 1, "two blocks with the same language and code share one run")
        XCTAssertEqual(asked(), ["swift:let a = 1"])
        let second = cache.highlights(for: doc)
        XCTAssertEqual(cache.lexRuns, 1, "a second pass over the same blocks lexes nothing")
        XCTAssertEqual(first, second)
        XCTAssertEqual(first[line: 1].map(\.kind), [.keyword, .number])
        XCTAssertEqual(first[line: 7].map(\.kind), [.keyword, .number], "the second block gets the same tokens at its own place")
        XCTAssertEqual(cache.count, 1)
    }

    func testMovingABlockReplacesItsPiecesWithoutLexing() {
        let (cache, _) = recordingCache()
        let before = cache.highlights(for: blocks("```swift\nlet a = 1\n```\n"))
        let after = cache.highlights(for: blocks("Typed above.\n\n```swift\nlet a = 1\n```\n"))
        XCTAssertEqual(cache.lexRuns, 1, "text typed above a block moves it; its tokens are re-placed, not lexed")
        XCTAssertEqual(before[line: 1].first?.range, NSRange(location: 9, length: 3))
        XCTAssertEqual(after[line: 3].first?.range, NSRange(location: 23, length: 3))
        XCTAssertTrue(after[line: 1].isEmpty)
    }

    func testAChangedTextOrLanguageLexesAgain() {
        let (cache, asked) = recordingCache()
        _ = cache.highlights(for: blocks("```js\nf(1)\n```\n"))
        _ = cache.highlights(for: blocks("```js\nf(12)\n```\n"))
        XCTAssertEqual(cache.lexRuns, 2, "the code changed")
        _ = cache.highlights(for: blocks("```ts\nf(12)\n```\n"))
        XCTAssertEqual(cache.lexRuns, 3, "the language changed")
        _ = cache.highlights(for: blocks("```TS\nf(12)\n```\n"))
        XCTAssertEqual(cache.lexRuns, 3, "the word is lower-cased before it is a key")
        _ = cache.highlights(for: blocks("```scss\na { }\n```\n"))
        _ = cache.highlights(for: blocks("```css\na { }\n```\n"))
        XCTAssertEqual(cache.lexRuns, 5, "the word, not the language, is the key: scss and css lex differently")
        XCTAssertEqual(asked(), ["js:f(1)", "js:f(12)", "ts:f(12)", "scss:a { }", "css:a { }"])
    }

    func testEntriesAPassDidNotUseAreDropped() {
        let (cache, _) = recordingCache()
        let a = blocks("```c\nint a;\n```\n"), b = blocks("```c\nint b;\n```\n")
        _ = cache.highlights(for: a)
        _ = cache.highlights(for: b)
        XCTAssertEqual(cache.count, 1, "only the current document's blocks are kept")
        _ = cache.highlights(for: a)
        XCTAssertEqual(cache.lexRuns, 3, "a block that left the document and came back is lexed once more")
        _ = cache.highlights(for: a + b)
        _ = cache.highlights(for: b + a)
        XCTAssertEqual(cache.lexRuns, 4)
        XCTAssertEqual(cache.count, 2)
    }

    func testBlocksThatCannotBeHighlightedAreNeverLexed() {
        let (cache, _) = recordingCache()
        let doc = """
        ```
        no language
        ```

        ```zz
        unknown
        ```

        ```mermaid
        graph TD
        ```

            indented code

        >\t```swift
        >\tlet a = 1
        >\t```

        """
        let found = blocks(doc)
        XCTAssertEqual(found.count, 5)
        XCTAssertFalse(found.contains(where: HighlightCache.isHighlightable))
        XCTAssertTrue(cache.highlights(for: found).isEmpty)
        XCTAssertEqual(cache.lexRuns, 0)
        XCTAssertEqual(cache.count, 0)
    }

    func testABlockOverTheCapIsNeverLexed() {
        let (cache, _) = recordingCache()
        let line = String(repeating: "a", count: 99) + "\n"                                  // 100 units
        let big = blocks("```c\n" + String(repeating: line, count: 1_000) + "b\n```\n")   // 100,001 units of code
        XCTAssertEqual(big.first?.text.utf16.count, Highlighter.maxLength + 1)
        XCTAssertNotNil(big.first?.lineStarts)
        XCTAssertTrue(cache.highlights(for: big).isEmpty)
        XCTAssertEqual(cache.lexRuns, 0)
        let atCap = blocks("```c\n" + String(repeating: line, count: 1_000) + "```\n")
        XCTAssertEqual(atCap.first?.text.utf16.count, Highlighter.maxLength - 1)
        _ = cache.highlights(for: atCap)
        XCTAssertEqual(cache.lexRuns, 1)
    }

    func testAMultiLineCommentIsOnePiecePerLineAndNeverOnTheQuotePrefix() throws {
        let doc = "> ```c\n> int a; /* one\n>\n>    two */ int b;\n> ```\n"
        let cache = HighlightCache()
        let h = cache.highlights(for: blocks(doc))
        func texts(_ line: Int) -> [String] {
            h[line: line].map { "\($0.kind.name) " + String(decoding: Array(doc.utf16)[$0.range.location..<NSMaxRange($0.range)], as: UTF16.self) }
        }
        XCTAssertEqual(texts(1), ["type int", "comment /* one"])
        XCTAssertEqual(texts(2), [], "the blank quote line (`>` alone) has no code to colour")
        XCTAssertEqual(texts(3), ["comment    two */", "type int"])
        for (line, pieces) in h.lines {
            let start = SourceText(doc).lineStarts[line]
            for p in pieces { XCTAssertGreaterThanOrEqual(p.range.location, start + 2, "line \(line): nothing on `> `") }
        }
    }

    func testAnInjectedLexerSeesTheBlocksTextAndWord() {
        var calls: [(String, String)] = []
        let cache = HighlightCache { code, word in
            calls.append((code, word))
            return [CodeToken(range: NSRange(location: 0, length: 1), kind: .meta), CodeToken(range: NSRange(location: 2, length: 3), kind: .string)]
        }
        let h = cache.highlights(for: blocks("- ```Swift\n  a\n  bcd\n  ```\n"))
        XCTAssertEqual(calls.map(\.0), ["a\nbcd"])
        XCTAssertEqual(calls.map(\.1), ["swift"])
        XCTAssertEqual(h[line: 1], [CodeToken(range: NSRange(location: 13, length: 1), kind: .meta)])
        XCTAssertEqual(h[line: 2], [CodeToken(range: NSRange(location: 17, length: 3), kind: .string)])
        XCTAssertEqual(h.lines.count, 2)
    }

    /// Verifier finding P2: a `String` key compares by canonical equivalence, so a block written with `é` (U+00E9) and one
    /// with `e` + U+0301 shared one entry and the second got the first's UTF-16 offsets. The key compares code units.
    func testBlocksThatDifferOnlyInNormalisationAreLexedApart() {
        let nfc = "x = \"caf\u{E9}\" // c", nfd = "x = \"cafe\u{301}\" // c"
        XCTAssertEqual(nfc, nfd, "precondition: Swift calls the two the same string")
        let doc = "```js\n\(nfc)\n```\n\n```js\n\(nfd)\n```\n"
        let (cache, asked) = recordingCache()
        let h = cache.highlights(for: blocks(doc))
        XCTAssertEqual(cache.lexRuns, 2, "the two blocks' code units differ")
        XCTAssertEqual(asked().map { Array($0.utf16) }, ["js:" + nfc, "js:" + nfd].map { Array($0.utf16) })
        let units = Array(doc.utf16)
        func texts(_ line: Int) -> [String] {
            h[line: line].map { "\($0.kind.name) " + String(decoding: units[$0.range.location..<NSMaxRange($0.range)], as: UTF16.self) }
        }
        XCTAssertEqual(texts(1).map { Array($0.utf16) }, ["string \"caf\u{E9}\"", "comment // c"].map { Array($0.utf16) })
        XCTAssertEqual(texts(5).map { Array($0.utf16) }, ["string \"cafe\u{301}\"", "comment // c"].map { Array($0.utf16) })
        XCTAssertEqual(cache.count, 2)
        _ = cache.highlights(for: blocks(doc))
        XCTAssertEqual(cache.lexRuns, 2, "and each is found again")
    }

    /// The same finding for the editor's "did the blocks change" check: two canonically equivalent codes of equal UTF-16 length
    /// (ẹ́ written e + U+0323 + U+0301 then U+1EB9 + U+0301, and the other way round) make blocks `CodeBlockInfo` calls equal,
    /// with different tokens (`0xe` is a hex number, `0x` before U+1EB9 is not).
    func testSameBlocksComparesCodeUnits() {
        let a = blocks("```js\nx = 0xe\u{323}\u{301}\u{1EB9}\u{301}\n```\n")
        let b = blocks("```js\nx = 0x\u{1EB9}\u{301}e\u{323}\u{301}\n```\n")
        XCTAssertEqual(a, b, "precondition: CodeBlockInfo's == is canonical equivalence")
        XCTAssertNotEqual(Highlighter.tokens(a[0].text, infoWord: "js"), Highlighter.tokens(b[0].text, infoWord: "js"))
        XCTAssertFalse(HighlightCache.sameBlocks(a, b))
        XCTAssertTrue(HighlightCache.sameBlocks(a, a))
        XCTAssertFalse(HighlightCache.sameBlocks(a, a + b))
    }

    /// Spec R2 (verifier finding, weak proof): a code block in a table cell gets no tokens. A cell's analysis records no code
    /// blocks, whatever the cell holds (a fence typed with line breaks, or as the grid stores them, with `<br>`), and a fence
    /// written inside a row of the document is inline code in a cell, not a block.
    func testACodeBlockInATableCellGetsNoTokens() {
        for cell in ["```js\nx = 1 // c\n```", "```js<br>x = 1 // c<br>```", "```js x = 1 // c```", "    x = 1"] {
            let analysis = MarkdownAnalyzer.analyzeTableCell(cell)
            XCTAssertEqual(analysis.codeBlocks, [], cell)
            let (cache, _) = recordingCache()
            XCTAssertTrue(cache.highlights(for: analysis.codeBlocks).isEmpty, cell)
            XCTAssertEqual(cache.lexRuns, 0, cell)
        }
        let doc = "| a | b |\n| - | - |\n| ```js x = 1 // c``` | <pre>```js<br>x = 1<br>```</pre> |\n"
        let analysis = MarkdownAnalyzer.analyze(doc)
        XCTAssertEqual(analysis.tables.count, 1, "precondition: the document is a table")
        XCTAssertEqual(analysis.codeBlocks, [])
        let (cache, _) = recordingCache()
        XCTAssertTrue(cache.highlights(for: analysis.codeBlocks).isEmpty)
        XCTAssertEqual(cache.lexRuns, 0)
    }
}
