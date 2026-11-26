import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Syntax highlighting in the editor (spec R7–R11, R13, R14; plan D6–D8): which characters get which colour, that nothing else
/// about the look or the geometry changes, and when the lexer runs. "Plain" is the same editor with a lexer that returns no
/// tokens (`HighlightCache.lexer`, the seam), so the two differ only by highlighting.
@MainActor
final class HighlightEditorTests: XCTestCase {
    private static let settings = EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720)

    private func fixture(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Fixtures/\(name)"), encoding: .utf8)
    }

    private func demo() throws -> String { try fixture("highlight-demo.md") }

    /// An editor showing `text` with the caret at the end.
    private func highlighted(_ text: String, dark: Bool = false) -> EditorHarness {
        let h = EditorHarness(text: text, dark: dark)
        h.pinColumnWidth()
        h.placeCaret(at: h.storage.length)
        return h
    }

    /// The same editor with highlighting unavailable: its lexer returns nothing, and the text arrives after that is set.
    private func plain(_ text: String, dark: Bool = false) -> EditorHarness {
        let h = EditorHarness(text: "", dark: dark)
        h.coordinator.styler.highlighting.cache.lexer = { _, _ in [] }
        h.pinColumnWidth()
        h.coordinator.update(text: text, settings: Self.settings)
        h.placeCaret(at: h.storage.length)
        return h
    }

    private func highlighting(_ h: EditorHarness) -> CodeHighlighting { h.coordinator.styler.highlighting }

    /// The token kind at document offset `i`, or nil.
    private func kind(at i: Int, in h: EditorHarness) -> TokenKind? {
        let line = h.coordinator.analysis.lineIndex(at: i)
        return highlighting(h).highlights[line: line].first { NSLocationInRange(i, $0.range) }?.kind
    }

    private func tokenColor(_ kind: TokenKind, _ h: EditorHarness) -> NSColor { h.coordinator.styler.palette.tokens[kind].nsColor }

    /// Every character's attributes in `h` equal `p`'s, except that a character inside a token (on a line no fold hides) has its
    /// kind's colour instead. Returns the kinds seen.
    @discardableResult
    private func assertOnlyTokenColoursDiffer(_ h: EditorHarness, _ p: EditorHarness, _ label: String,
                                             file: StaticString = #filePath, line: UInt = #line) -> Set<TokenKind> {
        XCTAssertEqual(h.storage.string, p.storage.string, file: file, line: line)
        var seen = Set<TokenKind>()
        var failures = 0
        for i in 0..<h.storage.length where failures < 5 {
            var a = h.attrs(at: i), b = p.attrs(at: i)
            let index = h.coordinator.analysis.lineIndex(at: i)
            let what = "\(label), offset \(i) \((h.storage.string as NSString).substring(with: NSRange(location: i, length: 1)).debugDescription) on line \(index)"
            if !h.coordinator.preview.folded.contains(index), let k = kind(at: i, in: h) {
                seen.insert(k)
                let colour = a[.foregroundColor] as? NSColor
                if colour?.isEqual(tokenColor(k, h)) != true {
                    failures += 1
                    XCTFail("\(what): \(k) should be \(tokenColor(k, h)), is \(String(describing: colour))", file: file, line: line)
                }
                a[.foregroundColor] = nil
                b[.foregroundColor] = nil
            }
            if !(a as NSDictionary).isEqual(to: b) {
                failures += 1
                XCTFail("\(what): highlighted \(a)\nplain \(b)", file: file, line: line)
            }
        }
        return seen
    }

    // MARK: R7, R8: colours, and nothing else changes

    func testEveryKindIsColouredAndNothingElseChanges() throws {
        let text = try demo()
        let h = highlighted(text), p = plain(text)
        let seen = assertOnlyTokenColoursDiffer(h, p, "caret at the end")
        XCTAssertEqual(seen, Set(TokenKind.allCases), "the demo shows every kind")
        XCTAssertEqual(highlighting(p).highlights, CodeHighlights(), "precondition: the plain editor has no tokens")

        // A sample of each kind, found by its text, not through the token table.
        let samples: [(String, Int, TokenKind)] = [
            ("// A Swift comment", 0, .comment), ("@MainActor", 0, .meta), ("func greet", 0, .keyword), ("func greet", 5, .function),
            ("-> String", 3, .type), ("count = 42", 8, .number), ("\"Hello, ", 0, .string), ("#import", 0, .meta),
            ("\"dark\": true", 8, .constant), ("{ \"name\": \"downwrite\"", 2, .property), ("<p class", 1, .tag), ("<p class", 3, .attribute),
            ("-old line", 0, .deleted), ("+new line", 0, .inserted),
        ]
        for (needle, offset, kind) in samples {
            let at = h.index(of: needle) + offset
            XCTAssertNotEqual(h.index(of: needle), NSNotFound, needle)
            XCTAssertEqual(h.color(at: at), tokenColor(kind, h), "\(needle) +\(offset) is \(kind)")
        }
    }

    func testFenceLinesAreUnchangedWhenRevealed() throws {
        let text = try demo()
        let h = highlighted(text), p = plain(text)
        for needle in ["let count", "const re", "let quoted", "nested = True", "const listed", "let tabbed", "let unknown"] {
            h.placeCaret(at: h.index(of: needle))
            p.placeCaret(at: p.index(of: needle))
            assertOnlyTokenColoursDiffer(h, p, "caret in \(needle)")
        }
    }

    func testCodeInAQuoteAndAListItemIsColouredButNotItsPrefix() throws {
        let h = highlighted(try demo())
        for (needle, offset, kind) in [("let quoted", 0, TokenKind.keyword), ("// comment", 0, .comment), ("nested = True", 9, .constant),
                                       ("# deeper", 0, .comment), ("const listed", 0, .keyword), ("// in a list", 0, .comment)] {
            XCTAssertEqual(h.color(at: h.index(of: needle) + offset), tokenColor(kind, h), "\(needle) +\(offset)")
        }
        // The prefixes before the code carry no token.
        let analysis = h.coordinator.analysis
        for needle in ["> let quoted", "> > nested", "  const listed"] {
            let line = analysis.lines[analysis.lineIndex(at: h.index(of: needle))]
            let codeStart = h.index(of: needle) + (needle.hasPrefix("> >") ? 4 : 2)
            for i in line.range.location..<codeStart { XCTAssertNil(kind(at: i, in: h), "\(needle): the prefix at \(i) is plain") }
            let pieces = highlighting(h).highlights[line: analysis.lineIndex(at: codeStart)]
            XCTAssertFalse(pieces.isEmpty, "\(needle): the line has tokens")
            XCTAssertGreaterThanOrEqual(pieces.first?.range.location ?? 0, codeStart, "\(needle): none on the prefix")
        }
        // A tab the quote marker partly consumes: the block cannot be placed, so it is plain (R6).
        let tabbed = try XCTUnwrap(analysis.codeBlocks.first { $0.text.contains("tabbed") })
        XCTAssertNil(tabbed.lineStarts)
        for needle in ["let tabbed", "let unknown", "let none", "let indented", "graph TD"] {
            XCTAssertNil(kind(at: h.index(of: needle), in: h), "\(needle) is plain")
        }
    }

    func testHighlightingNeverChangesTheGeometry() throws {
        let text = try demo()
        let h = highlighted(text), p = plain(text)
        for e in [h, p] { e.textView.layoutManager!.ensureLayout(for: e.textView.textContainer!) }
        let lh = h.textView.layoutManager!, lp = p.textView.layoutManager!
        XCTAssertEqual(lh.numberOfGlyphs, lp.numberOfGlyphs)
        var g = 0, compared = 0
        while g < lh.numberOfGlyphs {
            var range = NSRange()
            let a = lh.lineFragmentRect(forGlyphAt: g, effectiveRange: &range)
            let b = lp.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            XCTAssertEqual(a, b, "line fragment at glyph \(g)")
            let ua = lh.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil), ub = lp.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
            // (The used width is summed from glyph advances, so it may differ in the last bits when laid out in another order.)
            XCTAssertEqual(ua.minX, ub.minX); XCTAssertEqual(ua.minY, ub.minY); XCTAssertEqual(ua.height, ub.height)
            XCTAssertEqual(ua.width, ub.width, accuracy: 1e-6, "used width at glyph \(g)")
            compared += 1
            g = NSMaxRange(range)
        }
        XCTAssertGreaterThan(compared, 100)
        XCTAssertEqual(h.textView.frame.height, p.textView.frame.height)
    }

    // MARK: Mermaid sources (mermaid-native, reconciled with main)

    /// A Mermaid source keeps the look it had before highlighting: the lexer is never asked for a `mermaid` block, its lines get
    /// no tokens, and with the caret inside the source (shown) or outside it (collapsed under its card) every character's colour
    /// and font equal a lexer-less editor's. The Swift block beside it is coloured, so the comparison is not vacuous.
    func testAMermaidSourceIsNeverHighlighted() throws {
        let text = "```swift\nlet x = 1\n```\n\n```mermaid\nflowchart LR\n  A[\"let x = 1\"] -->|\"// no\"| B\n  %% if 1 then\n```\n\nEnd\n"
        var words: [String] = []
        let h = EditorHarness(text: "", dark: false)
        h.coordinator.styler.highlighting.cache.lexer = { code, word in words.append(word); return Highlighter.tokens(code, infoWord: word) }
        h.pinColumnWidth()
        h.coordinator.update(text: text, settings: Self.settings)
        let p = plain(text)
        XCTAssertEqual(Set(words), ["swift"], "only the Swift block is lexed")
        XCTAssertEqual(kind(at: h.index(of: "let x"), in: h), .keyword, "precondition: highlighting is on")
        let start = h.index(of: "```mermaid"), end = h.index(of: "\n\nEnd")
        XCTAssertGreaterThan(end, start)
        for (caret, label) in [(h.index(of: "flowchart"), "caret in the source"), (h.storage.length, "caret outside, collapsed")] {
            h.placeCaret(at: caret); p.placeCaret(at: caret)
            for i in start..<end {
                let line = h.coordinator.analysis.lineIndex(at: i)
                XCTAssertTrue(highlighting(h).highlights[line: line].isEmpty, "\(label): tokens on line \(line)")
                let a = h.attrs(at: i), b = p.attrs(at: i)
                XCTAssertEqual(a[.foregroundColor] as? NSColor, b[.foregroundColor] as? NSColor, "\(label): colour at \(i)")
                XCTAssertEqual(a[.font] as? NSFont, b[.font] as? NSFont, "\(label): font at \(i)")
            }
        }
    }

    // MARK: R13: the source view, folds, the copy control

    func testTheSourceViewIsOnePlainRun() throws {
        let text = try demo()
        let h = highlighted(text)
        h.coordinator.setSourceMode(true)
        var range = NSRange()
        let attrs = h.storage.attributes(at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: h.storage.length))
        XCTAssertEqual(range, NSRange(location: 0, length: h.storage.length), "one run (the demo has no emoji)")
        XCTAssertTrue((attrs as NSDictionary).isEqual(to: h.coordinator.styler.sourceAttributes()))
        h.coordinator.setSourceMode(false)
        assertOnlyTokenColoursDiffer(h, plain(text), "back from the source view")
    }

    func testFoldedCodeLinesKeepOnlyTheCollapseAttributes() throws {
        let text = try demo()
        let h = highlighted(text), p = plain(text)
        for e in [h, p] {
            let anchor = e.index(of: "## C family")
            let region = try XCTUnwrap(e.coordinator.analysis.foldRegions.first { $0.anchor == anchor })
            e.coordinator.toggleFold(headerLine: region.headerLines.lowerBound)
        }
        let line = h.coordinator.analysis.lineIndex(at: h.index(of: "let count"))
        XCTAssertTrue(h.coordinator.preview.folded.contains(line), "precondition: the code is folded")
        XCTAssertFalse(highlighting(h).highlights[line: line].isEmpty, "precondition: the line has tokens")
        let at = h.index(of: "let count")
        XCTAssertEqual(h.color(at: at), NSColor.clear)
        assertOnlyTokenColoursDiffer(h, p, "C family folded")
    }

    func testCopyingABlockCopiesTheSameText() throws {
        let h = highlighted(try demo())
        let pb = NSPasteboard(name: NSPasteboard.Name("downwrite.test.highlight.\(UUID().uuidString)"))
        addTeardownBlock { pb.releaseGlobally() }
        h.coordinator.codeCopyPasteboard = pb
        h.placeCaret(at: h.index(of: "let count"))
        XCTAssertTrue(h.coordinator.copyCodeBlockAtCaret())
        XCTAssertEqual(pb.string(forType: .string),
                       "// A Swift comment\n@MainActor func greet(_ name: String) -> String {\n    let count = 42\n    return \"Hello, \\(name)\" + String(count)\n}")
    }

    // MARK: R9, M6: a restyle of some lines agrees with a whole style

    /// `style(lines:)` given a newer analysis than the last `styleAll` (an edit inside a block) uses that analysis's tokens.
    func testStylingLinesWithANewAnalysisMatchesAFreshStyle() {
        let styler = MarkdownStyler(typography: Typography(), palette: .palette(for: .light))
        let before = "intro\n\n```swift\nlet a = 1 + b\n```\n", after = "intro\n\n```swift\nlet a = \"1\" + b\n```\n"
        let old = NSTextStorage(string: before)
        styler.styleAll(into: old, analysis: MarkdownAnalyzer.analyze(before), selection: NSRange(location: 0, length: 0), preview: PreviewState())
        let analysis = MarkdownAnalyzer.analyze(after)
        let storage = NSTextStorage(string: after)
        styler.style(lines: Set(analysis.lines.indices), storage: storage, analysis: analysis, selection: NSRange(location: 0, length: 0), preview: PreviewState())
        let fresh = NSTextStorage(string: after)
        MarkdownStyler(typography: Typography(), palette: .palette(for: .light))
            .styleAll(into: fresh, analysis: analysis, selection: NSRange(location: 0, length: 0), preview: PreviewState())
        let code = (after as NSString).range(of: "let a = \"1\" + b")
        for i in code.location..<NSMaxRange(code) {
            XCTAssertEqual(storage.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor,
                           fresh.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor, "offset \(i)")
        }
        XCTAssertEqual(storage.attribute(.foregroundColor, at: code.location + 8, effectiveRange: nil) as? NSColor,
                       Palette.palette(for: .light).tokens[.string].nsColor)
    }

    /// Verifier finding P2: an edit that swaps two canonically equivalent forms of the same length (ẹ́ as e + U+0323 + U+0301
    /// then U+1EB9 + U+0301, and the other way round) leaves blocks that `CodeBlockInfo`'s `==` calls equal; the token table
    /// must still follow the new code units (`0xe` is a hex number, `0x` before U+1EB9 is not).
    func testSwappingEquivalentFormsOfTheSameLengthMatchesAFreshStyle() throws {
        let before = "x = 0xe\u{323}\u{301}\u{1EB9}\u{301}", after = "x = 0x\u{1EB9}\u{301}e\u{323}\u{301}"
        XCTAssertEqual(before, after)
        XCTAssertEqual(before.utf16.count, after.utf16.count)
        let doc = "```js\n\(before)\n```\n\nend\n"
        let h = highlighted(doc)
        let code = NSRange(location: 6, length: before.utf16.count)
        XCTAssertEqual(h.color(at: code.location + 6), tokenColor(.number, h), "precondition: `0xe` is a number")
        XCTAssertTrue(h.textView.shouldChangeText(in: code, replacementString: after))
        h.textView.textStorage!.replaceCharacters(in: code, with: after)
        h.textView.didChangeText()
        _ = h.coordinator.flushPendingAnalysis()
        let text = h.textView.string
        XCTAssertEqual(Array(text.utf16), Array(("```js\n\(after)\n```\n\nend\n").utf16))
        let fresh = highlighted(text)
        for i in code.location..<NSMaxRange(code) {
            XCTAssertEqual(h.color(at: i), fresh.color(at: i), "offset \(i)")
        }
        XCTAssertNotEqual(h.color(at: code.location + 6), tokenColor(.number, h), "the `e` is no longer in the number")
    }

    // MARK: R10: when the lexer runs

    private func highlightableKeys(_ h: EditorHarness) -> Int {
        Set(h.coordinator.analysis.codeBlocks.filter(HighlightCache.isHighlightable).map { $0.language + "\u{0}" + $0.text }).count
    }

    func testTheLexerRunsOnlyForBlocksWhoseCodeChanged() throws {
        let h = highlighted(try demo())
        let n = highlightableKeys(h)
        XCTAssertGreaterThan(n, 25, "precondition: every language and the containers")
        XCTAssertEqual(highlighting(h).lexRuns, n, "opening the document lexes each block once")

        h.type("typed in body text")
        XCTAssertEqual(highlighting(h).lexRuns, n, "typing in body text lexes nothing")
        h.placeCaret(at: 0)
        h.type("Above every block. ")
        XCTAssertEqual(highlighting(h).lexRuns, n, "typing above the blocks moves them without lexing")
        let lines = h.coordinator.analysis.lines
        for line in lines { h.select(line.range.location) }
        XCTAssertEqual(highlighting(h).lexRuns, n, "moving the caret through every line lexes nothing")
        h.textView.breakUndoCoalescing()
        h.textView.undoManager?.undo()
        XCTAssertEqual(highlighting(h).lexRuns, n, "undoing a body edit lexes nothing")

        h.placeCaret(at: h.index(of: "count = 42") + 5)
        h.type("x")
        XCTAssertEqual(highlighting(h).lexRuns, n + 1, "typing in one block lexes that block once")
    }

    /// M8: the language is part of the key.
    func testChangingTheLanguageWordLexesAgain() {
        let h = highlighted("```js\nx = 1 # note\n```\n\nend\n")
        XCTAssertEqual(highlighting(h).lexRuns, 1)
        XCTAssertEqual(h.color(at: h.index(of: "1")), tokenColor(.number, h))
        let word = NSRange(location: 3, length: 2)
        XCTAssertTrue(h.textView.shouldChangeText(in: word, replacementString: "py"))
        h.textView.textStorage!.replaceCharacters(in: word, with: "py")
        h.textView.didChangeText()
        XCTAssertEqual(highlighting(h).lexRuns, 2, "changing ```js to ```py lexes once")
        XCTAssertEqual(h.color(at: h.index(of: "# note")), tokenColor(.comment, h), "and the block is read as Python")
    }

    // MARK: R11: a keystroke rewrites only what changed

    func testTypingInAnIdentifierEditsOnlyItsLine() throws {
        let h = highlighted(try demo())
        h.placeCaret(at: h.index(of: "count = 42") + 3)
        let text = h.textView.string as NSString
        let line = text.lineRange(for: NSRange(location: h.index(of: "count = 42"), length: 0))
        let edits = h.recordEdits { h.type("n") }
        XCTAssertFalse(edits.isEmpty)
        for e in edits {
            XCTAssertTrue(e.location >= line.location && NSMaxRange(e) <= NSMaxRange(line) + 1, "edited \(e) outside the line \(line); all \(edits)")
        }
    }

    func testOpeningABlockCommentEditsOnlyThatBlock() throws {
        let h = highlighted(try demo())
        h.placeCaret(at: h.index(of: "    let count"))
        let block = try XCTUnwrap(h.coordinator.analysis.codeBlocks.first { $0.text.contains("let count") })
        var edits = h.recordEdits { h.type("/") }
        edits += h.recordEdits { h.type("*") }
        let after = try XCTUnwrap(h.coordinator.analysis.codeBlocks.first { $0.text.contains("let count") })
        XCTAssertEqual(h.color(at: h.index(of: "return \"Hello")), tokenColor(.comment, h), "precondition: the rest of the block is a comment")
        XCTAssertNotEqual(h.color(at: h.index(of: "#import")), tokenColor(.comment, h), "the next block is not")
        for e in edits {
            XCTAssertTrue(e.location >= block.range.location && NSMaxRange(e) <= NSMaxRange(after.range) + 1, "edited \(e) outside the block \(after.range); all \(edits)")
        }
    }

    // MARK: R14: theme changes repaint without lexing

    func testThemeChangesRepaintWithoutLexing() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("downwrite-highlight-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let saved = ThemeStore.shared.directory
        defer { ThemeStore.shared.directory = saved; ThemeStore.shared.reload(); try? FileManager.default.removeItem(at: scratch) }
        ThemeStore.shared.directory = scratch.appendingPathComponent("Themes", isDirectory: true)
        ThemeStore.shared.reload()

        let text = try demo()
        let h = highlighted(text)
        let n = highlighting(h).lexRuns
        let keyword = h.index(of: "func greet")
        func check(_ palette: Palette, _ label: String) {
            XCTAssertEqual(h.coordinator.styler.palette, palette, "\(label): precondition")
            XCTAssertEqual(h.color(at: keyword), palette.tokens[.keyword].nsColor, "\(label): new colours")
            XCTAssertEqual(highlighting(h).lexRuns, n, "\(label): no lexing")
        }

        h.window.appearance = NSAppearance(named: .darkAqua)
        h.coordinator.appearanceDidChange()
        check(.palette(for: .dark), "dark appearance")

        h.window.appearance = NSAppearance(named: .aqua)
        h.coordinator.appearanceDidChange()
        var settings = Self.settings
        settings.lightTheme = "catppuccin-latte"
        h.coordinator.update(text: h.textView.string, settings: settings)
        check(ThemeCatalog.builtIn.first { $0.id == "catppuccin-latte" }!.palette, "another light theme")

        let file = scratch.appendingPathComponent("t.json")
        try """
        { "name": "Token Test", "type": "light",
          "colors": { "editor.background": "#fdfdf8", "editor.foreground": "#202020", "textCodeBlock.background": "#f0f0e8" },
          "tokenColors": [ { "scope": "keyword", "settings": { "foreground": "#a01010" } } ] }
        """.write(to: file, atomically: true, encoding: .utf8)
        let imported = try ThemeStore.shared.importTheme(from: file).theme
        settings.lightTheme = imported.id
        settings.themeRevision = ThemeStore.shared.revision
        h.coordinator.update(text: h.textView.string, settings: settings)
        check(imported.palette, "an imported theme")
        XCTAssertNotNil(imported.palette.customTokens, "precondition: the theme brings its own keyword colour")

        ThemeStore.shared.remove(id: imported.id)
        settings.lightTheme = ThemeCatalog.defaultLightID
        settings.themeRevision = ThemeStore.shared.revision
        h.coordinator.update(text: h.textView.string, settings: settings)
        check(.palette(for: .light), "the theme removed")

        assertOnlyTokenColoursDiffer(h, plain(text), "after every switch")
    }
}
