import XCTest
@testable import DownwriteCore

/// `StyleChange` (2026-11-27-perf-pass, stage 4a): which lines an edit can restyle. The editor-level guard is
/// `IncrementalRestyleTests` (the storage equals a full restyle after random edits); these pin the rule itself.
final class StyleChangeTests: XCTestCase {
    private func change(_ old: String, _ new: String, selection: NSRange? = nil) -> (StyleChange?, MarkdownAnalysis) {
        let a = MarkdownAnalyzer.analyze(old), b = MarkdownAnalyzer.analyze(new)
        let edit = TextDiff.replacement(from: old, to: new)!
        let sel = selection ?? NSRange(location: NSMaxRange(edit.range) + edit.replacement.utf16.count - edit.range.length, length: 0)
        let hidden = a.hiddenMarkerIndices(selection: NSRange(location: edit.range.location, length: 0))
        return (StyleChange.between(a, b, edit: edit, oldHidden: hidden, selection: sel), b)
    }

    private static let long: String = (0..<200).map { "Paragraph \($0) with **bold** and `code` and a [link](https://example.com/\($0))." }
        .joined(separator: "\n\n")

    /// Every stored property of the analysis and of its footnote table is decided on: a new one fails here until `between` compares it
    /// (or says why it need not).
    func testEveryStoredPropertyOfTheAnalysisIsCompared() {
        let a = MarkdownAnalyzer.analyze("# x\n\ntext[^1]\n\n[^1]: n\n")
        XCTAssertEqual(Set(Mirror(reflecting: a).children.compactMap(\.label)), StyleChange.comparedProperties)
        XCTAssertEqual(Set(Mirror(reflecting: a.footnotes).children.compactMap(\.label)), StyleChange.comparedFootnoteProperties)
    }

    func testTypingInAParagraphRestylesThatLineAndItsNeighbours() throws {
        let old = Self.long
        let at = (old as NSString).range(of: "Paragraph 100 with").location + 9
        let new = (old as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "x")
        let (c, b) = change(old, new)
        let line = b.lineIndex(at: at)
        XCTAssertEqual(try XCTUnwrap(c).dirtyLines, IndexSet(integersIn: (line - 1)...(line + 1)))
    }

    func testANewLineShiftsEverythingAfterItAndRestylesOnlyTheEdit() throws {
        let old = Self.long
        let at = (old as NSString).range(of: "Paragraph 50 ").location
        let new = (old as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "New words.\n\n")
        let (c, b) = change(old, new)
        let line = b.lineIndex(at: at)
        let dirty = try XCTUnwrap(c).dirtyLines
        XCTAssertTrue(dirty.count <= 6, "\(Array(dirty))")
        XCTAssertTrue(dirty.contains(line))
        XCTAssertEqual(c?.newLine(forOld: line + 10), line + 12, "two lines were added before it")
    }

    /// An underline typed under a line turns the line above into a heading: that line is restyled although the edit is below it.
    func testASetextUnderlineRestylesTheLineAbove() throws {
        let old = "intro\n\nTitle\n\nbody\n"
        let new = "intro\n\nTitle\n===\n\nbody\n"
        let (c, _) = change(old, new)
        XCTAssertTrue(try XCTUnwrap(c).dirtyLines.contains(2), "the heading line")
    }

    /// A reference added before another renumbers it: the later reference's line and the notes are restyled.
    func testAFootnoteReferenceThatRenumbersRestylesTheOthers() throws {
        var lines = ["Start.", ""]
        for i in 0..<40 { lines += ["Filler paragraph \(i).", ""] }
        lines += ["Later[^b] reference.", "", "[^a]: First.", "[^b]: Second.", ""]
        let old = lines.joined(separator: "\n")
        let new = old.replacingOccurrences(of: "Start.", with: "Start[^a].")
        let (c, b) = change(old, new)
        let dirty = try XCTUnwrap(c).dirtyLines
        XCTAssertTrue(dirty.contains(b.lineIndex(at: (new as NSString).range(of: "Later[^b]").location)), "the renumbered reference")
        XCTAssertTrue(dirty.contains(b.lineIndex(at: (new as NSString).range(of: "[^b]: Second").location)), "its note")
    }

    /// Ten references far apart, their notes at the end, and a note `[^z]` nothing refers to yet.
    private static let tenReferences: String = {
        var lines = ["Top line.", ""]
        for i in 0..<10 {
            for f in 0..<4 { lines += ["Filler \(i).\(f) with plain words.", ""] }
            lines += ["Ref \(i)[^n\(i)] here.", ""]
        }
        for i in 0..<10 { lines.append("[^n\(i)]: Note \(i).") }
        lines += ["[^z]: Zed.", ""]
        return lines.joined(separator: "\n")
    }()

    private func assertDirty(_ c: StyleChange?, _ b: MarkdownAnalysis, _ text: String, _ needles: [String], _ label: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let dirty = c?.dirtyLines else { return XCTFail("\(label): not local", file: file, line: line) }
        for n in needles {
            let l = b.lineIndex(at: (text as NSString).range(of: n).location)
            XCTAssertTrue(dirty.contains(l), "\(label): the line of \(n.debugDescription) (\(l)) is restyled; dirty \(Array(dirty))", file: file, line: line)
        }
    }

    /// A new first reference renumbers every later reference and note: each is restyled (the number is drawn from the record, so no
    /// span, marker or line field changes there; only the `footnotes` compares can see it).
    func testANewFirstReferenceRenumbersEveryLaterReferenceAndNote() {
        let old = Self.tenReferences
        let new = old.replacingOccurrences(of: "Top line.", with: "Top[^z] line.")
        let (c, b) = change(old, new)
        assertDirty(c, b, new, (0..<10).map { "Ref \($0)[^n\($0)]" } + (0..<10).map { "[^n\($0)]: Note" } + ["[^z]: Zed"], "inserted")
        // And deleting it back numbers them as before.
        let (c2, b2) = change(new, old)
        assertDirty(c2, b2, old, (0..<10).map { "Ref \($0)[^n\($0)]" } + (0..<10).map { "[^n\($0)]: Note" } + ["[^z]: Zed"], "deleted")
    }

    /// The only reference to a note removed: the note becomes unused (drawn dim, no number) and is restyled.
    func testAUsedNoteThatBecomesUnusedIsRestyled() {
        let old = Self.tenReferences
        let new = old.replacingOccurrences(of: "Ref 9[^n9] here.", with: "Ref 9 here.")
        let (c, b) = change(old, new)
        assertDirty(c, b, new, ["[^n9]: Note"], "unused")
    }

    /// Renaming a fence's language recolours every line of the block, however long, and nothing far from it.
    func testRenamingAFencesLanguageRestylesTheWholeBlock() throws {
        let block = "```swift\n" + (0..<30).map { "let v\($0) = \($0)" }.joined(separator: "\n") + "\n```"
        let old = Self.long + "\n\n" + block + "\n\n" + Self.long
        let new = old.replacingOccurrences(of: "```swift\n", with: "```python\n")
        let (c, b) = change(old, new)
        let first = b.lineIndex(at: (new as NSString).range(of: "```python").location)
        let dirty = try XCTUnwrap(c).dirtyLines
        XCTAssertTrue(dirty.contains(integersIn: first...(first + 31)), "every line of the block, fences included (\(Array(dirty)))")
        XCTAssertTrue(dirty.allSatisfy { $0 >= first - 1 && $0 <= first + 32 }, "\(Array(dirty))")
    }

    /// Opening a fence turns everything after it into code: far more than a quarter of the lines, so it is not proven local.
    func testAnOpenedFenceIsNotLocal() {
        let old = Self.long
        let new = "```\n" + old
        XCTAssertNil(change(old, new).0)
    }

    /// A marker revealed by the selection now (or hidden again) restyles its line, even far from the edit.
    func testTheSelectionDecidesMarkerLines() throws {
        let old = Self.long
        let at = (old as NSString).range(of: "Paragraph 10 ").location + 9
        let new = (old as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "x")
        let far = (new as NSString).range(of: "Paragraph 150 with **bold**").location + 22
        let (c, b) = change(old, new, selection: NSRange(location: far, length: 0))
        XCTAssertTrue(try XCTUnwrap(c).dirtyLines.contains(b.lineIndex(at: far)), "the line whose `**` the caret now reveals")
    }

    /// Replacing a composed é with its decomposed form changes the length by one unit: only that line is dirty, and the lines after
    /// it are moved, never compared as equal strings.
    func testNFCAndNFDAreDifferentText() throws {
        let old = "Café\n\n" + Self.long
        let new = "Cafe\u{301}\n\n" + Self.long
        XCTAssertEqual(old, new, "precondition: equal as Strings")
        let a = MarkdownAnalyzer.analyze(old), b = MarkdownAnalyzer.analyze(new)
        let edit = TextDiff.replacement(from: old, to: new)!
        let c = try XCTUnwrap(StyleChange.between(a, b, edit: edit, oldHidden: a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)),
                                                  selection: NSRange(location: 0, length: 0)))
        XCTAssertTrue(c.dirtyLines.allSatisfy { $0 <= 1 }, "\(Array(c.dirtyLines))")
    }

    /// The comparison is cheap next to the analysis it follows.
    func testTheComparisonCostsLittleNextToAnAnalysis() {
        let old = Self.long + "\n\n" + Self.long + "\n\n" + Self.long
        let at = (old as NSString).length / 2
        let new = (old as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: " ")
        let a = MarkdownAnalyzer.analyze(old)
        func cpu(_ body: () -> Void) -> Double {
            var t0 = timespec(), t1 = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t0); body(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t1)
            return Double(t1.tv_sec - t0.tv_sec) + Double(t1.tv_nsec - t0.tv_nsec) / 1e9
        }
        var b = a
        let analysis = (0..<3).map { _ in cpu { b = MarkdownAnalyzer.analyze(new) } }.min()!
        let edit = TextDiff.replacement(from: old, to: new)!
        let hidden = a.hiddenMarkerIndices(selection: NSRange(location: at, length: 0))
        let compare = (0..<3).map { _ in cpu { _ = StyleChange.between(a, b, edit: edit, oldHidden: hidden, selection: NSRange(location: at + 1, length: 0)) } }.min()!
        print(String(format: "TIMING: StyleChange %.2f ms against analysis %.2f ms (ratio %.3f, limit 0.15)", compare * 1000, analysis * 1000, compare / analysis))
        XCTAssertLessThan(compare / analysis, 0.15)
    }
}
