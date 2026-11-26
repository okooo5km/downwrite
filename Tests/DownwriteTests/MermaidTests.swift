import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore
import DownwriteDiagrams

@MainActor
final class MermaidTests: XCTestCase {
    /// A source drawn natively in a palette's diagram theme, read into draw operations.
    private func render(_ source: String, _ palette: Palette = .palette(for: .light)) -> (DiagramResult, DiagramDrawing?) {
        let result = NativeMermaid.render(source, theme: palette.diagramTheme())
        if case .svg(let svg, _, _) = result { return (result, DiagramSVG.parse(svg)) }
        return (result, nil)
    }

    func testRendersEveryCommonDiagramType() async {
        let diagrams = [
            "flowchart LR\n  A[Start] --> B{Ok?}\n  B -->|yes| C[Done]",
            "sequenceDiagram\n  Alice->>Bob: Hello\n  Bob-->>Alice: Hi",
            "classDiagram\n  Animal <|-- Dog\n  Animal : +int age",
            "stateDiagram-v2\n  [*] --> Idle\n  Idle --> Busy",
            "erDiagram\n  CUSTOMER ||--o{ ORDER : places",
            "gantt\n  title Plan\n  dateFormat YYYY-MM-DD\n  section A\n  Task :a1, 2026-01-01, 3d",
            "pie title Pets\n  \"Dogs\" : 5\n  \"Cats\" : 3",
            "mindmap\n  root((Idea))\n    A\n    B",
            "timeline\n  title History\n  2024 : Started\n  2025 : Shipped",
            "xychart-beta\n  x-axis [a, b, c]\n  bar [1, 3, 2]",
        ]
        for source in diagrams {
            let (result, drawing) = render(source)
            switch result {
            case .svg(let svg, _, _):
                XCTAssertTrue(svg.contains("<svg"), source)
                XCTAssertNotNil(MermaidSupport.intrinsicSize(ofSVG: svg), "no size for: \(source)")
                XCTAssertFalse(drawing?.ops.isEmpty ?? true, "nothing to draw for: \(source)")
            default:
                XCTFail("render failed for \(source.prefix(20)): \(result)")
            }
        }
    }

    func testJourneyAndGitGraphGetTheUnsupportedNote() {
        for (source, kind) in [("journey\n  title Day\n  section Work\n    Code: 5: Me", "journey"),
                               ("gitGraph\n  commit\n  branch dev\n  commit", "gitGraph")] {
            XCTAssertEqual(render(source).0, .unsupported(kind: kind))
            XCTAssertEqual(MermaidSupport.unsupportedNote(kind: kind), "Downwrite cannot draw \(kind) diagrams yet.")
        }
    }

    func testSyntaxErrorsAreReportedNotCrashed() async throws {
        // (The native flowchart reader draws a dangling `A -->` as the node `A`, which Mermaid's own parser refused.)
        let (result, _) = render("flowchat TD\n  A -->")
        guard case .syntaxError(let message) = result else { return XCTFail("expected failure, got \(result)") }
        XCTAssertFalse(message.isEmpty)
        // What the inherited readers really reject: a header line with something after the keyword (or, for a flowchart,
        // a direction it does not know), which every one of them hands to the flowchart reader's header check. Their bodies
        // reject nothing (a line they cannot read is skipped), and xychart rejects nothing at all (`parseXYChart` cannot
        // fail), so it has no fixture. One file per type in `Tests/Fixtures/diagrams/errors/`.
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/diagrams/errors", isDirectory: true)
        for type in ["flowchart", "state", "sequence", "class", "er"] {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(type + "-") && $0.hasSuffix(".mmd") }
            XCTAssertFalse(names.isEmpty, "no \(type) error fixture")
            for name in names {
                let source = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
                guard case .syntaxError(let message) = render(source).0 else { XCTFail("\(name): \(render(source).0)"); continue }
                XCTAssertFalse(message.isEmpty, name)
            }
        }
    }

    func testDarkThemeProducesDifferentArtwork() async {
        let src = "flowchart LR\n A --> B"
        guard case (.svg(let l, _, _), let ld?) = render(src, .palette(for: .light)),
              case (.svg(let d, _, _), let dd?) = render(src, .palette(for: .dark)) else { return XCTFail("render failed") }
        XCTAssertNotEqual(l, d)
        XCTAssertNotEqual(ld, dd)
        XCTAssertEqual(ld.ops.count, dd.ops.count, "the same picture in other colours")
    }

    func testScriptInjectionIsNeutralised() async {
        let (result, drawing) = render("flowchart LR\n  A[\"<img src=x onerror=alert(1)>\"] --> B")
        guard case .svg(let svg, _, _) = result else { return XCTFail("expected a picture, got \(result)") }
        XCTAssertFalse(svg.contains("onerror="))
        XCTAssertFalse(svg.contains("<img"))
        XCTAssertNil(svg.range(of: "<script|[\\s\"'/]on[a-z]+\\s*=|javascript:", options: [.regularExpression, .caseInsensitive]))
        // The label is drawn as the text it is.
        let texts = drawing?.ops.compactMap { op -> String? in if case .text(let t) = op { return t.string }; return nil } ?? []
        XCTAssertTrue(texts.contains("<img src=x onerror=alert(1)>"), "\(texts)")
    }

    func testEditorShowsDiagramCardAndReservesSpace() async {
        let text = "# T\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\nafter\n"
        let h = EditorHarness(text: text)
        h.select(0)
        let ok = await waitUntil { (h.coordinator.overlay.reservedHeights[2] ?? 0) > 100 }
        XCTAssertTrue(ok, "diagram never finished rendering")
        XCTAssertEqual(h.textView.subviews.compactMap { $0 as? DiagramView }.count, 1)
        // Source collapses while the caret is outside…
        let fence = h.index(of: "```mermaid")
        XCTAssertTrue(h.isHidden(at: fence))
        let lastFence = h.index(of: "```\n\nafter")
        XCTAssertEqual(h.paragraph(at: lastFence).paragraphSpacing, h.coordinator.overlay.reservedHeights[2]!, accuracy: 0.5)
        // …and returns when the caret enters the block.
        h.select(h.index(of: "flowchart") + 3)
        XCTAssertFalse(h.isHidden(at: fence))
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        h.coordinator.overlay.reposition(analysis: h.coordinator.analysis)
        let card = h.textView.subviews.compactMap { $0 as? DiagramView }.first!
        XCTAssertGreaterThan(card.frame.height, 40)
        XCTAssertGreaterThan(card.frame.minY, 20)
    }

    func testEditingDiagramSourceReRenders() async {
        let h = EditorHarness(text: "```mermaid\ngraph TD\n  A --> B\n```\n")
        _ = await waitUntil { (h.coordinator.overlay.reservedHeights[0] ?? 0) > 100 }
        let first = h.coordinator.overlay.reservedHeights[0]!
        h.select(h.index(of: "B"), 1)
        h.textView.insertText("B\n  B --> C\n  C --> D\n  D --> E", replacementRange: h.textView.selectedRange())
        let grew = await waitUntil { (h.coordinator.overlay.reservedHeights[0] ?? 0) > first + 20 }
        XCTAssertTrue(grew, "taller diagram should reserve more space")
    }

    func testBrokenDiagramShowsErrorCardWithoutBreakingEditor() async {
        let h = EditorHarness(text: "```mermaid\nnot a diagram at all ???\n```\n\ntext\n")
        let ok = await waitUntil { h.coordinator.overlay.reservedHeights[0] == 56 }
        XCTAssertTrue(ok)
        h.select(h.textView.string.utf16.count)
        XCTAssertEqual(h.textView.string.hasSuffix("text\n"), true)
    }
}
