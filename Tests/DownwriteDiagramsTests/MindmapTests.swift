import XCTest
@testable import DownwriteDiagrams

/// Mindmaps (spec R3, R8, R10b; plan D9, step 9): the indentation tree and node forms on the model, and the layout
/// rules on every mindmap fixture.
final class MindmapTests: XCTestCase {
    func parse(_ source: String) throws -> Mindmap {
        guard case .body(let b) = Preamble.read(source) else { throw NSError(domain: "MindmapTests", code: 1) }
        return try MindmapDiagram.parse(b)
    }

    static func fixtures() throws -> [DiagramFixtures.Fixture] {
        try DiagramFixtures.all().filter { $0.name.hasPrefix("mindmap-") || $0.name == "hostile-mindmap" }
    }

    // MARK: Parser

    func testTreeAndDroppedLines() throws {
        let map = try parse(try DiagramFixtures.named("mindmap-basic").source)
        XCTAssertEqual(map.nodes[0].label, "mindmap")
        XCTAssertEqual(map.nodes[0].id, "root")
        XCTAssertEqual(map.nodes[0].shape, .circle)
        let labels = map.nodes.map(\.label)
        XCTAssertFalse(labels.contains { $0.contains("icon") }, "::icon lines are dropped")
        func parent(_ label: String) -> String? { map.nodes.first { $0.label == label }?.parent.map { map.nodes[$0].label } }
        XCTAssertEqual(parent("Origins"), "mindmap")
        XCTAssertEqual(parent("Popularisation"), "Origins")
        XCTAssertEqual(parent("British popular psychology author Tony Buzan"), "Popularisation")
        XCTAssertEqual(parent("Uses"), "On Automatic creation")
        XCTAssertEqual(parent("Creative techniques"), "Uses")
        XCTAssertEqual(parent("Mermaid"), "Tools")
        XCTAssertEqual(map.nodes.count, 15)
    }

    func testNodeForms() throws {
        let map = try parse(try DiagramFixtures.named("mindmap-shapes").source)
        XCTAssertEqual(map.nodes.map(\.shape), [.hexagon, .plain, .square, .rounded, .circle, .bang, .cloud, .hexagon, .square])
        XCTAssertEqual(map.nodes.map(\.label), ["Every node form", "plain text", "A square", "A rounded box", "A circle",
                                                "A bang", "A cloud", "A hexagon", "No id, square"])
        XCTAssertEqual(map.nodes.map(\.id), ["Shapes", "plain text", "sq", "rd", "ci", "bg", "cl", "hx", "No id, square"])
    }

    func testTabsMixedIndentationQuotesAndClassLines() throws {
        let map = try parse(try DiagramFixtures.named("mindmap-edge").source)
        XCTAssertEqual(map.nodes[0].label, "Quoted root", "quotes are removed")
        XCTAssertFalse(map.nodes.contains { $0.label.contains(":::") })
        func parent(_ label: String) -> String? { map.nodes.first { $0.label == label }?.parent.map { map.nodes[$0].label } }
        XCTAssertEqual(parent("deepest level reached here"), "great grandchild")
        // Two tabs and two spaces count four: the nearest line above indented less is the grandchild (three tabs).
        XCTAssertEqual(parent("mixed indent sibling"), "grandchild")
        XCTAssertEqual(parent("with a note"), "Quoted root", "text before ( is the id, as Mermaid reads it")
    }

    func testBound() throws {
        func map(_ n: Int) -> String { "mindmap\n root\n" + (1..<n).map { "  n\($0)" }.joined(separator: "\n") }
        if case .svg = NativeMermaid.render(map(500), theme: .zincLight) {} else { XCTFail("500 nodes are drawn") }
        XCTAssertEqual(NativeMermaid.render(map(501), theme: .zincLight), .syntaxError("Diagram is too large to draw"))
    }

    // MARK: Layout

    func testLayoutRules() throws {
        for fixture in try Self.fixtures() {
            let map = try parse(fixture.source)
            let layout = MindmapDiagram.layout(map)
            let name = fixture.name
            let nodes = layout.nodes
            // No two nodes overlap; every node is inside the view box.
            problems(LayoutChecks.overlaps(nodes.map { ("node \($0.index)", $0.box) }, inset: 0.5).map { "\(name): \($0)" })
            problems(LayoutChecks.inside(nodes.map { ("node \($0.index)", $0.box) }, width: layout.width, height: layout.height).map { "\(name): \($0)" })
            problems(LayoutChecks.inkInsideViewBox(try DiagramFixtures.svg(fixture.source)).map { "\(name): \($0)" })
            for node in nodes {
                // The label fits its width rule and its shape.
                problems(LayoutChecks.fits("\(name) node \(node.index)", node.label, maxWidth: MindmapDiagram.maxLabelWidth))
                XCTAssertLessThanOrEqual(node.label.lines.count, MindmapDiagram.maxLines)
                XCTAssertTrue(labelFits(node.label.rect, in: node.box, shape: layout.shapes[node.index]),
                              "\(name): node \(node.index)'s label \(node.label.rect) leaves its \(layout.shapes[node.index]) \(node.box)")
            }
            // The root sits between its sides, vertically centred on each side's block of branches.
            let root = nodes[0]
            let right = nodes.filter { $0.side > 0 }, left = nodes.filter { $0.side < 0 }
            for n in right { XCTAssertGreaterThan(n.box.x, root.box.maxX, "\(name) node \(n.index)") }
            for n in left { XCTAssertLessThan(n.box.maxX, root.box.x, "\(name) node \(n.index)") }
            for group in [right, left] where !group.isEmpty {
                // A subtree's nodes fill exactly its band (a node is centred on its children's block), so a side's
                // nodes together are its block of branches.
                let block = group.dropFirst().reduce(group[0].box) { $0.union($1.box) }
                XCTAssertEqual(block.midY, root.box.midY, accuracy: 0.5, "\(name): a side is not centred on the root")
            }
            // Top-level branches alternate right, left in source order; a branch keeps its side and its branch number.
            let level1 = nodes.filter { $0.depth == 1 }
            for (k, n) in level1.enumerated() {
                XCTAssertEqual(n.side, k % 2 == 0 ? 1 : -1, "\(name): branch \(k)")
                XCTAssertEqual(n.branch, k)
            }
            for n in nodes where n.depth > 1 {
                let parent = nodes[map.nodes[n.index].parent!]
                XCTAssertEqual(n.side, parent.side)
                XCTAssertEqual(n.branch, parent.branch)
                // Children are further out than their parent and inside its subtree's order.
                XCTAssertTrue(n.side > 0 ? n.box.x > parent.box.maxX : n.box.maxX < parent.box.x, "\(name) node \(n.index)")
            }
            // Siblings stand top to bottom in source order.
            for p in 0..<map.nodes.count {
                let kids = nodes.filter { map.nodes[$0.index].parent == p }
                for (a, b) in zip(kids, kids.dropFirst()) where a.side == b.side {
                    XCTAssertLessThan(a.box.maxY, b.box.y, "\(name): children of \(p) out of order")
                }
            }
            // A connector never runs through a node it does not join.
            for c in layout.connectors {
                for t in stride(from: 0.05, through: 0.95, by: 0.05) {
                    let u = 1 - t
                    let x = u * u * u * c.from.x + 3 * u * u * t * c.c1.x + 3 * u * t * t * c.c2.x + t * t * t * c.to.x
                    let y = u * u * u * c.from.y + 3 * u * u * t * c.c1.y + 3 * u * t * t * c.c2.y + t * t * t * c.to.y
                    for n in nodes where n.index != c.parent && n.index != c.child {
                        let b = n.box
                        if x > b.x + 1, x < b.maxX - 1, y > b.y + 1, y < b.maxY - 1 {
                            XCTFail("\(name): connector \(c.parent)→\(c.child) runs through node \(n.index)")
                        }
                    }
                }
            }
        }
    }

    /// Whether the label's box lies inside the shape (rectangles with their padding, the circle, the ellipse a bang's
    /// notches or a cloud's dips leave free).
    func labelFits(_ r: DiagramRect, in b: DiagramRect, shape: Mindmap.Shape) -> Bool {
        let corners = [(r.x, r.y), (r.maxX, r.y), (r.x, r.maxY), (r.maxX, r.maxY)]
        switch shape {
        case .plain: return b.contains(r)
        case .square, .rounded: return b.contains(r, margin: 6)
        case .hexagon:
            let k = MindmapDiagram.hexInset(b.height)
            return b.contains(r, margin: 4) && r.x >= b.x + k - 0.01 && r.maxX <= b.maxX - k + 0.01
        case .circle:
            return corners.allSatisfy { let dx = $0.0 - b.midX, dy = $0.1 - b.midY; return (dx * dx + dy * dy).squareRoot() <= b.width / 2 }
        case .bang, .cloud:
            let k = shape == .bang ? MindmapDiagram.bangOuter : MindmapDiagram.cloudOuter
            let a = b.width / 2 / k.0, c = b.height / 2 / k.1
            return corners.allSatisfy { let dx = ($0.0 - b.midX) / a, dy = ($0.1 - b.midY) / c; return dx * dx + dy * dy <= 1.0001 }
        }
    }

    func testEachBranchHasOneColourAndShapesAreDrawn() throws {
        let theme = ResolvedTheme(.zincLight)
        let map = try parse(try DiagramFixtures.named("mindmap-large").source)
        let layout = MindmapDiagram.layout(map)
        let svg = MindmapDiagram.svg(layout, theme)
        let tags = SVGScan.tokens(svg).tags
        func attrs(_ t: SVGScan.Tag) -> [String: String] { Dictionary(t.attributes, uniquingKeysWith: { a, _ in a }) }
        // Connectors (curved paths) are drawn first, one per non-root node, in the colour of the child's branch.
        let curves = tags.filter { $0.name == "path" && (attrs($0)["d"] ?? "").contains("C") }.map(attrs)
        XCTAssertEqual(curves.count, map.nodes.count - 1)
        for (c, connector) in zip(curves, layout.connectors) {
            let branch = layout.nodes[connector.child].branch!
            XCTAssertEqual(c["stroke"], theme.series(branch % 8).hex)
        }
        // Nine branches: the ninth takes the first colour again.
        XCTAssertEqual(layout.nodes.filter { $0.depth == 1 }.count, 9)
        // Shapes: the shapes fixture draws one of each form.
        let shapes = MindmapDiagram.svg(MindmapDiagram.layout(try parse(try DiagramFixtures.named("mindmap-shapes").source)), theme)
        let names = SVGScan.tokens(shapes).tags.filter { !$0.closing }.map(\.name)
        XCTAssertEqual(names.filter { $0 == "polygon" }.count, 3, "two hexagons and a bang")
        XCTAssertEqual(names.filter { $0 == "circle" }.count, 1)
        XCTAssertEqual(names.filter { $0 == "rect" }.count, 3, "two squares and a rounded box")
        XCTAssertEqual(names.filter { $0 == "line" }.count, 1, "the plain node's rule")
        XCTAssertEqual(names.filter { $0 == "path" }.count, 1 + 8, "the cloud and eight connectors")
    }

    func problems(_ list: [String], file: StaticString = #filePath, line: UInt = #line) {
        for p in list.prefix(10) { XCTFail(p, file: file, line: line) }
    }
}
