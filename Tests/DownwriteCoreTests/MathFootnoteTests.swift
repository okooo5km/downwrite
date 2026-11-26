import XCTest
@testable import DownwriteCore

/// LaTeX math and footnotes in one document (the merge of the two changes, plan "Review fixes · Merge with footnotes"): a formula's
/// content is never a reference or a definition, a reference may follow a formula, a note's formulas are typeset in the editor and the
/// export alike, a `$$` block next to or inside a definition corrupts neither, and a document with neither costs one parse.
final class MathFootnoteTests: XCTestCase {
    private func ns(_ s: String, _ r: NSRange) -> String { NSString(string: s).substring(with: r) }

    private func prepared(_ markdown: String) -> DocumentHTML.Prepared {
        DocumentHTML.prepare(markdown, options: .init(target: .screen, documentName: "doc.md"))
    }

    private func slot(_ n: Int) -> String { "\u{E000}M\(n)\u{E001}" }

    /// The notes section of an exported body, and the body before it.
    private func split(_ body: String) -> (main: String, notes: String) {
        guard let r = body.range(of: "<section class=\"footnotes\"") else { return (body, "") }
        return (String(body[..<r.lowerBound]), String(body[r.lowerBound...]))
    }

    /// The editor and the export typeset the same formulas, each slot once in the page.
    private func assertAgree(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let a = MarkdownAnalyzer.analyze(text)
        let p = prepared(text)
        XCTAssertEqual(p.math.map(\.source), a.math.map(\.source), file: file, line: line)
        XCTAssertEqual(p.math.map(\.block), a.math.map(\.isBlock), file: file, line: line)
        for i in p.math.indices {
            XCTAssertEqual(p.body.components(separatedBy: slot(i + 1)).count - 1, 1, "slot \(i + 1)", file: file, line: line)
        }
    }

    // (a) A formula's content is never read as a reference.
    func testAReferenceInsideAFormulaIsMath() {
        let s = "Text $a[^1]b$ end.\n\n[^1]: Note.\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.math.map(\.source), ["a[^1]b"])
        XCTAssertTrue(a.footnotes.references.isEmpty)
        XCTAssertTrue(a.footnotes.notes.isEmpty)
        XCTAssertEqual(a.footnotes.unusedDefinitions.count, 1, "the definition is still one, unused")
        XCTAssertFalse(a.markers.contains { $0.flags.contains(.footnote) && ns(s, $0.range) == "[^1]" })
        let p = prepared(s)
        XCTAssertEqual(p.math.map(\.source), ["a[^1]b"])
        XCTAssertTrue(p.body.contains(slot(1)), p.body)
        XCTAssertFalse(p.body.contains("footnote"), p.body)
        assertAgree(s)
    }

    // (b) A reference right after a formula is a reference.
    func testAReferenceRightAfterAFormulaWorks() {
        let s = "See $x^2$[^1] here.\n\n[^1]: Note.\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.math.map(\.source), ["x^2"])
        XCTAssertEqual(a.footnotes.references.map { ns(s, $0.range) }, ["[^1]"])
        XCTAssertTrue(a.markers.contains { $0.flags.contains(.math) && ns(s, $0.range) == "$x^2$" })
        let p = prepared(s)
        XCTAssertTrue(p.body.contains(slot(1)), p.body)
        let ref = "<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">1</a></sup>"
        guard let at = p.body.range(of: slot(1)), let r = p.body.range(of: ref) else { return XCTFail(p.body) }
        XCTAssertLessThan(at.lowerBound, r.lowerBound)
        XCTAssertTrue(split(p.body).notes.contains("Note."), p.body)
        assertAgree(s)
    }

    // (c) A formula in a definition is the note's: typeset in the editor at its place in the document, and inside the note's entry in
    // the export, never in the body.
    func testAFormulaInADefinitionIsTypesetInTheEditorAndInTheNote() {
        let s = "Text[^1].\n\n[^1]: Euler: $e^{i\\pi}+1=0$.\n\n    And $y$ too.\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.math.map(\.source), ["e^{i\\pi}+1=0", "y"])
        XCTAssertEqual(a.math.map { ns(s, $0.range) }, ["$e^{i\\pi}+1=0$", "$y$"])
        XCTAssertEqual(a.math.map(\.firstLine), [2, 4])
        for f in a.math {
            XCTAssertTrue(a.markers.contains { $0.flags.contains(.math) && $0.range == f.range && $0.reveal == f.range })
        }
        XCTAssertEqual(a.footnotes.notes.count, 1)
        XCTAssertTrue(a.markers.contains { $0.flags.contains(.footnote) && ns(s, $0.range) == "[^1]:" })
        let p = prepared(s)
        let parts = split(p.body)
        XCTAssertTrue(parts.notes.contains(slot(1)) && parts.notes.contains(slot(2)), p.body)
        XCTAssertFalse(parts.main.contains("\u{E000}M"), p.body)
        assertAgree(s)
    }

    /// A formula in an unused definition is shown in the editor, and has no slot: the export drops the definition.
    func testAFormulaInAnUnusedDefinitionHasNoSlot() {
        let s = "No reference.\n\n[^1]: Unused $z$.\n"
        XCTAssertEqual(MarkdownAnalyzer.analyze(s).math.map(\.source), ["z"])
        let p = prepared(s)
        XCTAssertTrue(p.math.isEmpty)
        XCTAssertFalse(p.body.contains("Unused"), p.body)
    }

    // (d) A `$$` block inside a definition, holding a definition-shaped line, and directly under one.
    func testADisplayBlockInsideANoteIsTheNotes() {
        let s = "Text[^1].\n\n[^1]: Euler:\n\n    $$\n    e^{i\\pi}+1=0\n    $$\n\nAfter.\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.math.map(\.source), ["e^{i\\pi}+1=0"])
        XCTAssertEqual(a.math.first?.isBlock, true)
        XCTAssertEqual(a.math.first.map { [$0.firstLine, $0.lastLine] }, [4, 6])
        XCTAssertEqual(a.footnotes.notes.first?.definition.lastLine, 6)
        XCTAssertTrue(a.codeBlocks.isEmpty, "the note's indented block is not code")
        XCTAssertTrue(a.previewBlocks.contains { if case .math = $0.kind { return true } else { return false } })
        let p = prepared(s)
        let parts = split(p.body)
        XCTAssertTrue(parts.notes.contains(slot(1)), p.body)
        XCTAssertTrue(parts.main.contains("<p>After.</p>"), p.body)
        assertAgree(s)
    }

    func testADisplayBlockNextToADefinitionCorruptsNeither() {
        // A content line that reads like a definition is math; the real definition below still numbers its note.
        let shaped = "Text[^1].\n\n$$\n[^1]: x\n$$\n\n[^1]: Note.\n"
        let a = MarkdownAnalyzer.analyze(shaped)
        XCTAssertEqual(a.math.map(\.source), ["[^1]: x"])
        XCTAssertEqual(a.footnotes.notes.map(\.definition.firstLine), [6])
        XCTAssertTrue(a.footnotes.duplicateDefinitions.isEmpty && a.footnotes.unusedDefinitions.isEmpty)
        let p = prepared(shaped)
        XCTAssertTrue(split(p.body).main.contains(slot(1)), p.body)
        XCTAssertTrue(split(p.body).notes.contains("Note."), p.body)
        XCTAssertFalse(p.body.contains("\\["), "the shaped line is not protected with a backslash: it is a formula")
        assertAgree(shaped)

        // A block straight under a definition (no blank line) ends the note's paragraph, as it ends any paragraph.
        let under = "Text[^1].\n\n[^1]: Note.\n$$\nx^2\n$$\nAfter.\n"
        let b = MarkdownAnalyzer.analyze(under)
        XCTAssertEqual(b.math.map(\.source), ["x^2"])
        XCTAssertEqual(b.math.first?.firstLine, 3)
        XCTAssertEqual(b.footnotes.notes.map(\.definition.lastLine), [2])
        let q = prepared(under)
        XCTAssertTrue(split(q.body).main.contains(slot(1)), q.body)
        XCTAssertTrue(split(q.body).main.contains("<p>After.</p>"), q.body)
        XCTAssertTrue(split(q.body).notes.contains("Note."), q.body)
        assertAgree(under)
    }

    // (e) The parses one analysis costs.
    func testParseCounts() {
        func parses(_ s: String) -> Int { MarkdownAnalyzer.analyzeCountingParses(s).parses }
        XCTAssertEqual(parses("Plain *text* costs $5.\n\n- a list\n"), 1, "neither math nor footnotes")
        XCTAssertEqual(parses("Euler $e^{i\\pi}$.\n\n$$\nx^2\n$$\n"), 2, "math only: the fixpoint's two")
        XCTAssertEqual(parses("Text[^1].\n\n[^1]: Note.\n"), 1, "footnotes set apart by blank lines: one")
        XCTAssertEqual(parses("Text[^1].\n[^1]: Note.\n"), 2, "a definition that cuts a paragraph: the blanked parse")
        XCTAssertEqual(parses("Text $x$[^1].\n\n[^1]: Note $y$.\n"), 2, "both, set apart: the fixpoint's two")
        XCTAssertEqual(parses("Text $x$[^1].\n[^1]: Note $y$.\n"), 3, "both, cut: the fixpoint's two and the blanked one")
    }
}
