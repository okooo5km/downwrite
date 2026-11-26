import XCTest
@testable import DownwriteCore

/// T1, T2: YAML (`---`) and TOML (`+++`) front matter are one rule, `FrontMatter.endLine`, and the editor (line kinds, span), the export
/// (`prepare` cuts it) and image placement (refused inside) all follow it. The corpus is `Tests/Fixtures/front-matter.txt`.
final class FrontMatterTests: XCTestCase {
    struct Case {
        var id: String
        /// The line that closes the front matter, or nil.
        var end: Int?
        var source: String
    }

    static func cases(file: StaticString = #filePath) throws -> [Case] {
        let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/front-matter.txt")
        var out: [Case] = []
        var current: (id: String, end: Int?, lines: [String])?
        func close() {
            guard let c = current else { return }
            var lines = c.lines
            while lines.last == "" { lines.removeLast() }
            out.append(Case(id: c.id, end: c.end, source: lines.joined(separator: "\n") + "\n"))
        }
        for line in try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n") {
            if line.hasPrefix("%%% ") {
                close()
                let parts = line.dropFirst(4).split(separator: " ").map(String.init)
                switch parts.count {
                case 2 where parts[1] == "none": current = (parts[0], nil, [])
                case 3 where parts[1] == "end": current = (parts[0], Int(parts[2])!, [])
                default: preconditionFailure("bad case line in front-matter.txt: \(line)")
                }
            } else {
                current?.lines.append(line)
            }
        }
        close()
        return out
    }

    func testTheCorpusHasTheCasesThePlanNames() throws {
        let ids = Set(try Self.cases().map(\.id))
        for id in ["toml-basic", "toml-unclosed", "toml-closed-by-yaml", "yaml-closed-by-toml", "yaml-basic"] {
            XCTAssertTrue(ids.contains(id), id)
        }
    }

    func testEveryCaseEndsWhereTheCorpusSays() throws {
        for c in try Self.cases() {
            XCTAssertEqual(FrontMatter.endLine(in: SourceText(c.source)), c.end, c.id)
        }
    }

    func testTheAnalyzerMarksExactlyTheFrontMatterLinesAndOneSpan() throws {
        for c in try Self.cases() {
            let a = MarkdownAnalyzer.analyze(c.source)
            let kinds = a.lines.map { $0.kind == .frontMatter }
            let expected = (0..<kinds.count).map { c.end != nil && $0 <= c.end! }
            XCTAssertEqual(kinds, expected, c.id)
            let spans = a.spans.filter { $0.flags.contains(.frontMatter) }
            if let end = c.end {
                let src = SourceText(c.source)
                XCTAssertEqual(spans.map(\.range), [NSRange(location: 0, length: src.lineContentEnds[end])], c.id)
                XCTAssertTrue(a.markers.allSatisfy { $0.range.location >= src.lineEnds[end] }, "nothing in it is Markdown: \(c.id)")
                XCTAssertTrue(a.headings.allSatisfy { $0.range.location >= src.lineEnds[end] }, c.id)
            } else {
                XCTAssertEqual(spans.count, 0, c.id)
            }
        }
    }

    func testTheExportCutsExactlyTheFrontMatter() throws {
        for c in try Self.cases() {
            let body = DocumentHTML.prepare(c.source, options: .init(target: .screen, documentName: "doc.md")).body
            let src = SourceText(c.source)
            let rest: String
            if let end = c.end {
                rest = String(decoding: src.units[src.lineEnds[end]...], as: UTF16.self)
            } else {
                rest = c.source
            }
            let expected = DocumentHTML.prepare(rest, options: .init(target: .screen, documentName: "doc.md")).body
            XCTAssertEqual(body, expected, c.id)
        }
    }

    func testTOMLFrontMatterIsLeftOutOfTheExport() {
        let md = "+++\ntitle = \"Secret\"\n+++\n\ntext\n"
        let body = DocumentHTML.prepare(md, options: .init(target: .screen, documentName: "doc.md")).body
        XCTAssertEqual(body, "<p>text</p>\n")
    }

    func testAnUnclosedTOMLOpenerIsText() {
        let body = DocumentHTML.prepare("+++\ntitle = \"x\"\n", options: .init(target: .screen, documentName: "doc.md")).body
        XCTAssertEqual(body, "<p>+++\ntitle = \"x\"</p>\n")
        XCTAssertFalse(MarkdownAnalyzer.analyze("+++\ntitle = \"x\"\n").lines.contains { $0.kind == .frontMatter })
    }

    func testImagePlacementRefusesInsideTOMLFrontMatter() {
        let text = "+++\ntitle = \"x\"\n+++\nBody"
        let analysis = MarkdownAnalyzer.analyze(text)
        for caret in [0, 5, 13, 17] {
            XCTAssertNil(ImagePlacement.edit(links: ["![](a.png)"], in: analysis, text: text, selection: NSRange(location: caret, length: 0)),
                         "caret \(caret)")
        }
        XCTAssertNotNil(ImagePlacement.edit(links: ["![](a.png)"], in: analysis, text: text, selection: NSRange(location: 22, length: 0)),
                        "the body is not front matter")
    }
}
