import XCTest
@testable import DownwriteDiagrams

/// Spec R1, R4, R8 and plan D10: the entry point, its keyword table, the size bounds and the parser fixes.
final class NativeMermaidTests: XCTestCase {
    let theme = DiagramTheme.zincLight

    func render(_ source: String) -> DiagramResult { NativeMermaid.render(source, theme: theme) }

    func testEveryFixtureIsDrawnAndNamesItsKeyword() throws {
        for fixture in try DiagramFixtures.all() {
            guard case .svg(let svg, let kind, _) = render(fixture.source) else {
                XCTFail("\(fixture.name): \(render(fixture.source))"); continue
            }
            XCTAssertTrue(svg.hasPrefix("<svg"), fixture.name)
            XCTAssertEqual(kind, NativeMermaid.kind(of: fixture.source), fixture.name)
        }
    }

    func testDrawnKeywords() {
        let sources: [(String, String)] = [
            ("flowchart LR\n A --> B", "flowchart"), ("graph TD\n A --> B", "graph"),
            ("flowchart-elk TD\n A --> B", "flowchart-elk"),
            ("stateDiagram\n [*] --> A", "stateDiagram"), ("stateDiagram-v2\n [*] --> A", "stateDiagram-v2"),
            ("sequenceDiagram\n A->>B: hi", "sequenceDiagram"),
            ("classDiagram\n A <|-- B", "classDiagram"), ("classDiagram-v2\n A <|-- B", "classDiagram-v2"),
            ("erDiagram\n A ||--o{ B : has", "erDiagram"),
            ("xychart-beta\n x-axis [a, b]\n bar [1, 2]", "xychart-beta"), ("xychart\n x-axis [a, b]\n bar [1, 2]", "xychart"),
            ("GRAPH TD\n A --> B", "GRAPH"),
            ("pie\n \"a\" : 1", "pie"), ("gantt\n A :2024-01-01, 1d", "gantt"), ("mindmap\n root", "mindmap"),
        ]
        for (source, kind) in sources {
            guard case .svg(let svg, let k, _) = render(source) else { XCTFail("\(kind): \(render(source))"); continue }
            XCTAssertEqual(k, kind)
            XCTAssertEqual(SVGScan.problems(svg), [], kind)
        }
    }

    func testUnsupportedKeywords() {
        let later = ["timeline"]  // drawn by the later steps
        let others = ["journey", "gitGraph", "quadrantChart", "sankey-beta", "sankey", "requirementDiagram",
                      "C4Context", "C4Container", "C4Component", "C4Dynamic", "C4Deployment", "block-beta", "packet-beta",
                      "kanban", "architecture-beta", "zenuml", "radar-beta", "treemap-beta", "info"]
        for keyword in later + others {
            XCTAssertEqual(render("\(keyword)\n  title Something\n  a : 1"), .unsupported(kind: keyword))
            XCTAssertEqual(NativeMermaid.kind(of: "%% note\n\(keyword) x"), keyword)
        }
        XCTAssertEqual(render("gitgraph\n commit"), .unsupported(kind: "gitgraph"), "keywords are matched in any case, reported as written")
    }

    func testUnknownKeywordsAndEmptyBlocksAreSyntaxErrors() {
        for source in ["", "   \n\n", "%% only a comment", "%%{init: {}}%%\n%% and a comment\n", "---\ntitle: x\n---\n"] {
            guard case .syntaxError(let message) = render(source) else { XCTFail("\(source.debugDescription): \(render(source))"); continue }
            XCTAssertEqual(message, "The diagram is empty")
            XCTAssertNil(NativeMermaid.kind(of: source))
        }
        guard case .syntaxError(let message) = render("flowchat TD\n A --> B") else { return XCTFail() }
        XCTAssertEqual(message, "Unknown diagram type \"flowchat\"")
        XCTAssertEqual(render("---\ntitle: x\ngraph TD"), .syntaxError("The front matter (---) is not closed"))
    }

    func testPreambleIsSkipped() throws {
        let source = "\u{FEFF}\r\n---\r\ntitle: Release flow\r\n---\r\n%%{init: {\r\n  \"theme\": \"dark\"\r\n}}%%\r\n%% c\r\nflowchart LR\r\n  A --> B\r\n"
        XCTAssertEqual(NativeMermaid.kind(of: source), "flowchart")
        guard case .svg(let svg, "flowchart", let title) = render(source) else { return XCTFail("\(render(source))") }
        XCTAssertEqual(title, "Release flow")
        XCTAssertEqual(SVGScan.decodedTexts(svg).sorted(), ["A", "B"])
    }

    func testTitles() {
        func title(_ s: String) -> String? { if case .svg(_, _, let t) = render(s) { return t }; return "<not drawn>" }
        XCTAssertEqual(title("sequenceDiagram\n title Login\n A->>B: hi"), "Login")
        XCTAssertEqual(title("xychart-beta\n title \"Sales\"\n x-axis [a]\n bar [1]"), "Sales")
        XCTAssertEqual(title("flowchart LR\n accTitle: Checkout steps\n accDescr: what happens\n A --> B"), "Checkout steps")
        XCTAssertEqual(title("flowchart LR\n accDescr {\n several\n lines\n }\n A --> B"), nil)
        XCTAssertEqual(title("flowchart LR\n A --> B"), nil)
        // accTitle/accDescr lines are not drawn as nodes.
        if case .svg(let svg, _, _) = render("flowchart LR\n accTitle: T\n accDescr {\n d\n }\n A --> B") {
            XCTAssertEqual(SVGScan.decodedTexts(svg).sorted(), ["A", "B"])
        } else { XCTFail() }
    }

    func testSyntaxErrorsAreOneShortLine() {
        let bad = ["flowchart XY\n A --> B", "sequenceDiagramX\n", "classDiagram extra words\n A <|-- B", "erDiagram x\n",
                   "stateDiagram-v2 junk\n", "graph\n" + String(repeating: "word ", count: 100)]
        for source in bad {
            let result = render(source)
            if case .syntaxError(let message) = result {
                XCTAssertFalse(message.contains("\n"), message)
                XCTAssertLessThanOrEqual(message.count, 160, message)
                XCTAssertFalse(message.isEmpty)
            } else if case .svg = result {
                // The vendored parsers accept some of these; that is fine as long as nothing traps.
            } else {
                XCTFail("\(source.prefix(30)): \(result)")
            }
        }
        XCTAssertEqual(NativeMermaid.oneLine(String(repeating: "x", count: 300)).count, 160)
        XCTAssertEqual(NativeMermaid.oneLine("first\nsecond"), "first")
    }

    // MARK: - R8 bounds

    static func chain(_ n: Int) -> String {
        "flowchart TD\n" + (1..<n).map { "    n\($0) --> n\($0 + 1)" }.joined(separator: "\n")
    }

    /// 500 nodes and 1,000 edges: the chain, every second-next node, and three long edges.
    static func boundGraph(nodes: Int = 500, edges: Int = 1_000) -> String {
        var lines = ["flowchart TD"]
        for i in 1..<nodes { lines.append("    n\(i) --> n\(i + 1)") }
        var i = 1
        while lines.count - 1 < edges - 3, i + 2 <= nodes { lines.append("    n\(i) --> n\(i + 2)"); i += 1 }
        for (a, b) in [(1, nodes / 2), (nodes / 5, nodes * 4 / 5), (nodes * 2 / 5, nodes)] where lines.count - 1 < edges {
            lines.append("    n\(a) --> n\(b)")
        }
        return lines.joined(separator: "\n")
    }

    func testTheBoundGraphIsWhatItSays() throws {
        let graph = try parseMermaid(Self.boundGraph())
        let model = try XCTUnwrap(graph.payload as? original_src_types.MermaidGraph)
        XCTAssertEqual(model.nodesInOrder.count, 500)
        XCTAssertEqual(model.edges.count, 1_000)
    }

    func testSizeBounds() {
        let tooLarge = DiagramResult.syntaxError("Diagram is too large to draw")
        XCTAssertEqual(render("flowchart TD\n" + String(repeating: "%", count: 50_000)), tooLarge)
        XCTAssertEqual(render(Self.chain(501)), tooLarge)
        let fewNodesManyEdges = "flowchart LR\n" + (0..<1_001).map { "  a\($0 % 7) --> b\($0 % 11)" }.joined(separator: "\n")
        XCTAssertEqual(render(fewNodesManyEdges), tooLarge)
        XCTAssertEqual(render("classDiagram\n" + (0..<501).map { "  class C\($0)" }.joined(separator: "\n")), tooLarge)
        XCTAssertEqual(render("erDiagram\n" + (0..<1_001).map { "  A\($0 % 9) ||--o{ B\($0 % 13) : r\($0)" }.joined(separator: "\n")), tooLarge)
        XCTAssertEqual(render("sequenceDiagram\n" + (0..<101).map { "  participant P\($0)" }.joined(separator: "\n")), tooLarge)
        XCTAssertEqual(render("sequenceDiagram\n" + (0..<1_001).map { _ in "  A->>B: m" }.joined(separator: "\n")), tooLarge)
        XCTAssertEqual(render("xychart-beta\n  bar [" + Array(repeating: "1", count: 5_001).joined(separator: ",") + "]"), tooLarge)
        // A source just under the length bound is read.
        let long = "flowchart TD\n  A --> B\n%%" + String(repeating: "x", count: 50_000 - 25)
        XCTAssertLessThanOrEqual(long.utf16.count, 50_000)
        if case .svg = render(long) {} else { XCTFail("\(render(long))") }
        // At the bounds: drawn.
        if case .svg = render("sequenceDiagram\n" + (0..<100).map { "  participant P\($0)" }.joined(separator: "\n")) {} else { XCTFail() }
        if case .svg = render("xychart-beta\n  bar [" + Array(repeating: "1", count: 5_000).joined(separator: ",") + "]") {} else { XCTFail() }
    }

    // MARK: - Parser fixes (plan D10) and pinned upstream behaviour

    func testAFlowchartNodeTakesItsLabelFromItsDefinition() throws {
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("flowchart-label-after-mention").source)
        let texts = SVGScan.decodedTexts(svg)
        for label in ["Start here", "Check input", "Valid?", "Save"] { XCTAssertTrue(texts.contains(label), "\(texts)") }
        for id in ["A", "B", "C", "D"] { XCTAssertFalse(texts.contains(id), "\(id) is drawn as its id: \(texts)") }
        let graph = try parseMermaid("flowchart TD\n A --> B\n B{Decide}\n B[Last wins]")
        let model = try XCTUnwrap(graph.payload as? original_src_types.MermaidGraph)
        XCTAssertEqual(model.nodesInOrder.map(\.id), ["A", "B"], "a definition keeps the first position")
        XCTAssertEqual(model.nodesInOrder[1].node.label, "Last wins")
        XCTAssertEqual(model.nodesInOrder[1].node.shape, .rectangle)
    }

    func testEveryERCardinalityParsesOnBothSides() throws {
        let fixture = try DiagramFixtures.named("er-cardinalities")
        let diagram = try parseErDiagram(LayoutScene.lines(fixture.source))
        XCTAssertEqual(diagram.relationships.count, 8, "a relationship was dropped")
        let pairs = diagram.relationships.map { "\($0.cardinality1)/\($0.cardinality2)" }
        XCTAssertEqual(pairs, ["one/one", "zero-one/zero-one", "many/many", "zero-many/zero-many", "one/zero-many",
                               "zero-many/one", "many/zero-one", "zero-one/many"])
        XCTAssertEqual(diagram.relationships.map(\.identifying), [true, true, true, true, true, true, false, false])
    }

    func testActivateAndDeactivateLinesWorkLikeTheSuffixes() throws {
        let lines = LayoutScene.lines("""
        sequenceDiagram
            A->>B: one
            activate B
            B->>C: two
            activate C
            C-->>B: three
            deactivate C
            B-->>A: four
            deactivate B
        """)
        let suffixes = LayoutScene.lines("""
        sequenceDiagram
            A->>+B: one
            B->>+C: two
            C-->>-B: three
            B-->>-A: four
        """)
        let a = try layoutSequenceDiagram(try parseSequenceDiagram(lines), RenderOptions())
        let b = try layoutSequenceDiagram(try parseSequenceDiagram(suffixes), RenderOptions())
        XCTAssertEqual(a.activations.count, 2)
        XCTAssertEqual(a.activations.map(\.actorId).sorted(), b.activations.map(\.actorId).sorted())
        for (x, y) in zip(a.activations.sorted { $0.actorId < $1.actorId }, b.activations.sorted { $0.actorId < $1.actorId }) {
            XCTAssertEqual(x.topY, y.topY, accuracy: 0.001)
            XCTAssertEqual(x.bottomY, y.bottomY, accuracy: 0.001)
            XCTAssertEqual(x.x, y.x, accuracy: 0.001)
        }
        let fixture = try DiagramFixtures.named("sequence-activate")
        let positioned = try layoutSequenceDiagram(try parseSequenceDiagram(LayoutScene.lines(fixture.source)), RenderOptions())
        XCTAssertEqual(positioned.activations.count, 3)
        // An activation left open runs to the end; a deactivate with nothing open does nothing.
        let open = try layoutSequenceDiagram(try parseSequenceDiagram(LayoutScene.lines("sequenceDiagram\n deactivate A\n A->>B: x\n activate B\n B->>A: y")), RenderOptions())
        XCTAssertEqual(open.activations.count, 1)
    }

    /// Upstream splits statements on `;` as well as line breaks (pinned: Mermaid does the same for flowcharts).
    func testSemicolonsSplitStatements() throws {
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("flowchart-semicolons").source)
        XCTAssertEqual(SVGScan.decodedTexts(svg).sorted(), ["Four", "One", "Three", "Two"])
        XCTAssertEqual(svg.components(separatedBy: "<polyline").count - 1, 4)
    }

    /// Upstream decodes XML entities in the whole source before parsing (pinned): `&lt;b&gt;` is the text `<b>`, drawn
    /// literally, never as markup.
    func testEntitiesAreDecodedThenDrawnAsText() throws {
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("flowchart-entities").source)
        let texts = SVGScan.decodedTexts(svg)
        XCTAssertTrue(texts.contains("<b>not bold</b> & more"), "\(texts)")
        XCTAssertTrue(texts.contains("Tom \"Q\" O'Neil"), "\(texts)")
        XCTAssertTrue(texts.contains("a < b"), "\(texts)")
        XCTAssertTrue(texts.contains("x > y"), "\(texts)")
        XCTAssertEqual(SVGScan.problems(svg), [])
    }

    func testDeterministicAcrossCalls() throws {
        for fixture in try DiagramFixtures.all() {
            XCTAssertEqual(render(fixture.source), render(fixture.source), fixture.name)
        }
    }
}
