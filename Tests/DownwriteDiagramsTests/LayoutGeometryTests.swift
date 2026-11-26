import XCTest
@testable import DownwriteDiagrams
import DownwriteCore

/// Geometry of the positioned graphs the dagre adapter produces (plan D2, step 3),
/// checked on every fixture in `Tests/Fixtures/diagrams` that the assertion applies to.
/// The pictures are judged by eye as well; these tests guard what can be measured.
final class LayoutGeometryTests: XCTestCase {

    // MARK: - Assertions

    func testTheFixturesCoverEveryLaidOutType() throws {
        let scenes = try LayoutScene.all()
        let kinds = Dictionary(grouping: scenes, by: \.kind).mapValues(\.count)
        XCTAssertGreaterThanOrEqual(scenes.count, 25)
        for kind in LayoutScene.Kind.allCases {
            XCTAssertGreaterThanOrEqual(kinds[kind] ?? 0, 3, "too few \(kind) fixtures")
        }
    }

    func testNoTwoNodeBoxesIntersect() throws {
        try check { scene in
            var problems: [String] = []
            for (i, a) in scene.nodes.enumerated() {
                for b in scene.nodes[(i + 1)...] where a.rect.overlaps(b.rect, inset: 0.5) {
                    problems.append("nodes \(a.id) and \(b.id) overlap")
                }
            }
            return problems
        }
    }

    func testNoEdgeSegmentCrossesANodeItDoesNotStartOrEndAt() throws {
        try check { scene in
            var problems: [String] = []
            for edge in scene.edges {
                let segments = edge.segments
                for node in scene.nodes {
                    for (k, s) in segments.enumerated() {
                        let own = node.id == edge.source && k == 0 || node.id == edge.target && k == segments.count - 1
                        if own { continue }
                        if node.rect.crossedBy(s, inset: 1) {
                            problems.append("\(edge.name) segment \(k) crosses node \(node.id)")
                        }
                    }
                }
            }
            return problems
        }
    }

    func testContainersHoldTheirMembersAndDoNotOverlap() throws {
        try check { scene in
            var problems: [String] = []
            for group in scene.groups {
                for node in scene.nodes {
                    if group.members.contains(node.id) {
                        if !group.body.contains(node.rect, margin: 8) {
                            problems.append("\(node.id) is not inside \(group.id) with padding")
                        }
                    } else if group.rect.overlaps(node.rect, inset: -4) {
                        problems.append("non-member \(node.id) touches \(group.id)")
                    }
                }
                for other in scene.groups where other.id != group.id {
                    if group.descendants.contains(other.id) {
                        if !group.body.contains(other.rect, margin: 4) {
                            problems.append("\(other.id) is not inside its parent \(group.id)")
                        }
                    } else if !other.descendants.contains(group.id), group.id < other.id,
                              group.rect.overlaps(other.rect, inset: -4) {
                        problems.append("sibling containers \(group.id) and \(other.id) overlap or touch")
                    }
                }
            }
            return problems
        }
    }

    func testNoEdgeSegmentRunsInsideAHeaderBand() throws {
        try check { scene in
            var problems: [String] = []
            for edge in scene.edges {
                for (k, s) in edge.segments.enumerated() {
                    for group in scene.groups where group.header.crossedBy(s, inset: 0.5) {
                        if s.isHorizontal {
                            problems.append("\(edge.name) segment \(k) runs along the header of \(group.id)")
                        } else if !scene.edge(edge, hasAnEndInside: group) {
                            problems.append("\(edge.name) segment \(k) crosses the header of \(group.id), which it does not enter")
                        } else if group.title.crossedBy(s, inset: 0) {
                            problems.append("\(edge.name) segment \(k) crosses the title of \(group.id)")
                        }
                    }
                }
            }
            return problems
        }
    }

    func testAnEdgeToAContainerEndsOnItsBorder() throws {
        var checked = 0
        try check { scene in
            var problems: [String] = []
            for edge in scene.edges {
                guard edge.points.count >= 2 else { continue }
                for (end, id) in [(0, edge.source), (1, edge.target)] {
                    guard let group = scene.groups.first(where: { $0.id == id }) else { continue }
                    checked += 1
                    let tip = end == 0 ? edge.points[0] : edge.points[edge.points.count - 1]
                    let before = end == 0 ? edge.points[1] : edge.points[edge.points.count - 2]
                    if group.rect.distanceToBorder(tip) > 1 {
                        problems.append("\(edge.name) does not end on the border of \(group.id) (\(tip))")
                    } else if group.rect.contains(before, margin: 1) {
                        problems.append("\(edge.name) reaches the border of \(group.id) from inside")
                    }
                }
            }
            return problems
        }
        XCTAssertGreaterThanOrEqual(checked, 6, "too few edges to containers in the fixtures")
    }

    func testEveryEdgeIsOrthogonal() throws {
        try check { scene in
            var problems: [String] = []
            for edge in scene.edges {
                if edge.points.count < 2 { problems.append("\(edge.name) has \(edge.points.count) points") }
                for (k, s) in edge.segments.enumerated() where !s.isHorizontal && !s.isVertical {
                    problems.append("\(edge.name) segment \(k) is diagonal \(s)")
                }
            }
            return problems
        }
    }

    func testEdgeLabelsSitInsideTheCanvasClearOfNodesEdgesAndEachOther() throws {
        try check { scene in
            var problems: [String] = []
            let canvas = GeoRect(x: 0, y: 0, width: scene.width, height: scene.height)
            let labels = scene.edges.flatMap { edge in edge.labels.map { (edge, $0) } }
            for (i, (edge, label)) in labels.enumerated() {
                if !canvas.contains(label, margin: 0) {
                    problems.append("label of \(edge.name) leaves the canvas")
                }
                for node in scene.nodes where node.rect.overlaps(label, inset: 0) {
                    problems.append("label of \(edge.name) overlaps node \(node.id)")
                }
                for group in scene.groups where group.header.overlaps(label, inset: 0) {
                    problems.append("label of \(edge.name) overlaps the header of \(group.id)")
                }
                for other in scene.edges where other.index != edge.index {
                    if other.segments.contains(where: { label.crossedBy($0, inset: 1) }) {
                        problems.append("label of \(edge.name) lies on \(other.name)")
                    }
                }
                for (other, otherLabel) in labels[(i + 1)...] where label.overlaps(otherLabel, inset: 0) {
                    problems.append("labels of \(edge.name) and \(other.name) overlap")
                }
            }
            return problems
        }
    }

    /// Edges may share a trunk only as upstream's bundles do: unlabeled edges
    /// leaving one node or entering one node.
    func testNoTwoEdgesShareASegmentUnlessBundled() throws {
        try check { scene in
            var problems: [String] = []
            for (i, a) in scene.edges.enumerated() {
                for b in scene.edges[(i + 1)...] {
                    let bundled = (a.source == b.source || a.target == b.target) && a.labels.isEmpty && b.labels.isEmpty
                    if bundled { continue }
                    let shared = a.segments.contains { s in b.segments.contains { s.sharesTrack(with: $0, overlap: 2) } }
                    if shared { problems.append("\(a.name) and \(b.name) share a segment") }
                }
            }
            return problems
        }
    }

    func testEdgesTakeNoLongDetours() throws {
        try check { scene in
            scene.edges.compactMap { edge in
                guard edge.points.count >= 2, edge.source != edge.target else { return nil }
                let a = edge.points[0], b = edge.points[edge.points.count - 1]
                let direct = abs(a.x - b.x) + abs(a.y - b.y)
                let length = edge.segments.reduce(0) { $0 + $1.length }
                return length > 1.6 * direct + 150 ? "\(edge.name) takes a detour (\(Int(length)) pt for \(Int(direct)) pt)" : nil
            }
        }
    }

    func testTheCanvasBoundsAllContent() throws {
        try check { scene in
            var problems: [String] = []
            let canvas = GeoRect(x: 0, y: 0, width: scene.width, height: scene.height)
            for node in scene.nodes where !canvas.contains(node.rect, margin: -0.5) {
                problems.append("node \(node.id) leaves the canvas")
            }
            for group in scene.groups where !canvas.contains(group.rect, margin: -0.5) {
                problems.append("container \(group.id) leaves the canvas")
            }
            for edge in scene.edges {
                for p in edge.points where !canvas.contains(p, margin: -0.5) {
                    problems.append("\(edge.name) leaves the canvas at \(p)")
                }
            }
            return problems
        }
    }

    func testTheSameFixtureGivesTheSameSVGTwice() throws {
        for fixture in try DiagramFixtures.all() {
            let first = try DiagramFixtures.svg(fixture.source)
            let second = try DiagramFixtures.svg(fixture.source)
            XCTAssertEqual(first, second, "\(fixture.name) differs between two renders")
        }
    }

    /// Writes every fixture's SVG into the folder named by `DW_DIAGRAM_DUMP`, for the by-eye check: zinc-light for
    /// all (or for the fixtures whose names start with one of the comma-separated `DW_DIAGRAM_DUMP_ONLY` prefixes),
    /// zinc-dark for the names in `DW_DIAGRAM_DUMP_DARK` and Catppuccin Latte's palette (an accent colour) for those in
    /// `DW_DIAGRAM_DUMP_PALETTE`. Each SVG gets a `.bg` file beside it with the page colour. Does nothing when unset.
    func testDumpFixtureSVGsWhenAsked() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["DW_DIAGRAM_DUMP"], !folder.isEmpty else { return }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func names(_ key: String, _ fallback: [String]) -> Set<String> {
            Set(env[key].map { $0.split(separator: ",").map(String.init) } ?? fallback)
        }
        let only = env["DW_DIAGRAM_DUMP_ONLY"].map { $0.split(separator: ",").map(String.init) }
        let dark = names("DW_DIAGRAM_DUMP_DARK", ["flowchart-readme", "state-composite", "er-readme"])
        let palette = names("DW_DIAGRAM_DUMP_PALETTE", [])
        let latte = ThemeCatalog.builtIn.first { $0.id == "catppuccin-latte" }!.palette.diagramTheme()
        for fixture in try DiagramFixtures.all() where only.map({ $0.contains { fixture.name.hasPrefix($0) } }) ?? true {
            var variants: [(String, DiagramTheme)] = [("light", .zincLight)]
            if dark.contains(fixture.name) { variants.append(("dark", .zincDark)) }
            if palette.contains(fixture.name) { variants.append(("latte", latte)) }
            for (suffix, theme) in variants {
                let base = dir.appendingPathComponent("\(fixture.name)-\(suffix)")
                try DiagramFixtures.svg(fixture.source, theme).write(to: base.appendingPathExtension("svg"), atomically: true, encoding: .utf8)
                try theme.resolvedColors.page.hex.write(to: base.appendingPathExtension("bg"), atomically: true, encoding: .utf8)
            }
        }
    }

    // MARK: - Driver

    private func check(_ rule: (LayoutScene) -> [String], file: StaticString = #filePath, line: UInt = #line) throws {
        for scene in try LayoutScene.all() {
            let problems = rule(scene)
            for problem in problems.prefix(6) {
                XCTFail("\(scene.name): \(problem)", file: file, line: line)
            }
            if problems.count > 6 { XCTFail("\(scene.name): … and \(problems.count - 6) more", file: file, line: line) }
        }
    }
}

// MARK: - Geometry

struct GeoPoint: CustomStringConvertible {
    var x: Double, y: Double
    var description: String { "(\(Int(x.rounded())), \(Int(y.rounded())))" }
}

struct GeoSegment: CustomStringConvertible {
    var a: GeoPoint, b: GeoPoint
    var isHorizontal: Bool { abs(a.y - b.y) < 0.5 }
    var isVertical: Bool { abs(a.x - b.x) < 0.5 }
    var length: Double { ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot() }
    var description: String { "\(a)–\(b)" }

    /// Both axis-aligned on the same line, overlapping by more than `overlap`.
    func sharesTrack(with o: GeoSegment, overlap: Double) -> Bool {
        if isHorizontal && o.isHorizontal && abs(a.y - o.a.y) < 0.5 {
            return min(max(a.x, b.x), max(o.a.x, o.b.x)) - max(min(a.x, b.x), min(o.a.x, o.b.x)) > overlap
        }
        if isVertical && o.isVertical && abs(a.x - o.a.x) < 0.5 {
            return min(max(a.y, b.y), max(o.a.y, o.b.y)) - max(min(a.y, b.y), min(o.a.y, o.b.y)) > overlap
        }
        return false
    }
}

struct GeoRect {
    var x: Double, y: Double, width: Double, height: Double
    var maxX: Double { x + width }
    var maxY: Double { y + height }

    func inset(_ d: Double) -> GeoRect { GeoRect(x: x + d, y: y + d, width: width - 2 * d, height: height - 2 * d) }

    /// The interiors, each shrunk by `inset` (a negative inset grows them), intersect.
    func overlaps(_ o: GeoRect, inset: Double) -> Bool {
        let a = self.inset(inset), b = o.inset(inset)
        return a.x < b.maxX && b.x < a.maxX && a.y < b.maxY && b.y < a.maxY
    }

    /// `o` lies inside this rectangle shrunk by `margin` on every side.
    func contains(_ o: GeoRect, margin: Double) -> Bool {
        o.x >= x + margin - 0.01 && o.maxX <= maxX - margin + 0.01 && o.y >= y + margin - 0.01 && o.maxY <= maxY - margin + 0.01
    }

    func contains(_ p: GeoPoint, margin: Double) -> Bool {
        p.x > x + margin && p.x < maxX - margin && p.y > y + margin && p.y < maxY - margin
    }

    func distanceToBorder(_ p: GeoPoint) -> Double {
        let inside = p.x >= x && p.x <= maxX && p.y >= y && p.y <= maxY
        if inside { return min(p.x - x, maxX - p.x, p.y - y, maxY - p.y) }
        let dx = max(x - p.x, 0, p.x - maxX), dy = max(y - p.y, 0, p.y - maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// The segment passes through the interior shrunk by `inset` (Liang–Barsky clip).
    func crossedBy(_ s: GeoSegment, inset d: Double) -> Bool {
        let r = inset(d)
        guard r.width > 0, r.height > 0 else { return false }
        var t0 = 0.0, t1 = 1.0
        let dx = s.b.x - s.a.x, dy = s.b.y - s.a.y
        for (p, q) in [(-dx, s.a.x - r.x), (dx, r.maxX - s.a.x), (-dy, s.a.y - r.y), (dy, r.maxY - s.a.y)] {
            if p == 0 {
                if q <= 0 { return false }
            } else {
                let t = q / p
                if p < 0 { t0 = max(t0, t) } else { t1 = min(t1, t) }
            }
        }
        return t1 - t0 > 1e-9 && (t1 - t0) * s.length > 0.5
    }
}

// MARK: - Scenes

/// One fixture laid out, reduced to boxes and polylines.
struct LayoutScene {
    enum Kind: String, CaseIterable { case flowchart, state, `class`, er }

    struct Node { var id: String; var rect: GeoRect }
    struct Group {
        var id: String
        var rect: GeoRect
        var members: Set<String>      // every node inside, at any depth
        var descendants: Set<String>  // every container inside, at any depth
        var header: GeoRect { GeoRect(x: rect.x, y: rect.y, width: rect.width, height: 28) }
        var title: GeoRect
        /// Below the header band.
        var body: GeoRect { GeoRect(x: rect.x, y: rect.y + 28 - 8, width: rect.width, height: rect.height - 28 + 8) }
    }
    struct Edge {
        var index: Int
        var source: String
        var target: String
        var points: [GeoPoint]
        var labels: [GeoRect]
        var name: String { "edge \(index) \(source)→\(target)" }
        var segments: [GeoSegment] {
            points.count < 2 ? [] : (1..<points.count).map { GeoSegment(a: points[$0 - 1], b: points[$0]) }
        }
    }

    var name: String
    var kind: Kind
    var width: Double
    var height: Double
    var nodes: [Node] = []
    var groups: [Group] = []
    var edges: [Edge] = []

    func edge(_ edge: Edge, hasAnEndInside group: Group) -> Bool {
        [edge.source, edge.target].contains { group.members.contains($0) || group.descendants.contains($0) }
    }

    // MARK: Loading

    struct Fixture { var name: String; var source: String }

    static func fixtureFolder() -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/diagrams", isDirectory: true)
    }

    static func fixtures() throws -> [Fixture] {
        let names = try FileManager.default.contentsOfDirectory(atPath: fixtureFolder().path)
            .filter { $0.hasSuffix(".mmd") }.sorted()
        return try names.map { name in
            let raw = try String(contentsOf: fixtureFolder().appendingPathComponent(name), encoding: .utf8)
            // Front matter, comments and directives as `NativeMermaid` drops them before the vendored parsers.
            guard case .body(let body) = Preamble.read(raw) else { return Fixture(name: String(name.dropLast(4)), source: raw) }
            return Fixture(name: String(name.dropLast(4)), source: body.text)
        }
    }

    private static var cache: [LayoutScene]?

    static func all() throws -> [LayoutScene] {
        if let cache { return cache }
        // The laid-out graph types only: sequence, xychart and the hostile-label fixtures have no graph layout.
        let laidOut = Set(Kind.allCases.map(\.rawValue))
        let scenes = try fixtures().filter { laidOut.contains($0.name.split(separator: "-").first.map(String.init) ?? "") }
            .map { try scene($0) }
        cache = scenes
        return scenes
    }

    static func lines(_ source: String) -> [String] {
        source.components(separatedBy: CharacterSet(charactersIn: "\n;"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
    }

    static func measure(_ text: String, size: Double, weight: Int) -> (width: Double, height: Double) {
        let m = original_src_text_metrics.measureMultilineText(text, fontSize: size, fontWeight: weight)
        return (m.width, m.height)
    }

    static func scene(_ fixture: Fixture) throws -> LayoutScene {
        let prefix = fixture.name.split(separator: "-").first.map(String.init) ?? ""
        switch prefix {
        case "class": return try classScene(fixture)
        case "er": return try erScene(fixture)
        default: return try graphScene(fixture, kind: prefix == "state" ? .state : .flowchart)
        }
    }

    private static func graphScene(_ fixture: Fixture, kind: Kind) throws -> LayoutScene {
        let graph = try parseMermaid(fixture.source)
        let positioned = try layoutGraphSync(graph, RenderOptions())
        guard let model = graph.payload as? original_src_types.MermaidGraph else {
            throw NSError(domain: "LayoutScene", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(fixture.name) is not a graph"])
        }
        var scene = LayoutScene(name: fixture.name, kind: kind, width: positioned.width, height: positioned.height)
        scene.nodes = (positioned.flowchartNodes ?? []).map {
            Node(id: $0.id, rect: GeoRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height))
        }
        var subgraphs: [String: original_src_types.MermaidSubgraph] = [:]
        func index(_ subs: [original_src_types.MermaidSubgraph]) {
            for sub in subs { subgraphs[sub.id] = sub; index(sub.children) }
        }
        index(model.subgraphs)
        func members(_ sub: original_src_types.MermaidSubgraph) -> Set<String> {
            sub.children.reduce(Set(sub.nodeIds)) { $0.union(members($1)) }
        }
        func descendants(_ sub: original_src_types.MermaidSubgraph) -> Set<String> {
            sub.children.reduce(Set(sub.children.map(\.id))) { $0.union(descendants($1)) }
        }
        func flatten(_ groups: [PositionedGroup]) {
            for g in groups {
                let title = measure(g.label, size: 12, weight: 600)
                let sub = subgraphs[g.id]
                scene.groups.append(Group(
                    id: g.id,
                    rect: GeoRect(x: g.x, y: g.y, width: g.width, height: g.height),
                    members: sub.map(members) ?? [],
                    descendants: sub.map(descendants) ?? [],
                    title: GeoRect(x: g.x + 12 - 2, y: g.y, width: title.width + 4, height: 28)))
                flatten(g.children)
            }
        }
        flatten(positioned.flowchartGroups ?? [])
        for (i, e) in (positioned.flowchartEdges ?? []).enumerated() {
            var labels: [GeoRect] = []
            if let label = e.label, !label.isEmpty, let mid = e.labelPosition {
                let m = measure(label, size: 11, weight: 400)
                labels.append(GeoRect(x: mid.x - m.width / 2 - 8, y: mid.y - m.height / 2 - 8, width: m.width + 16, height: m.height + 16))
            }
            scene.edges.append(Edge(index: i, source: e.source, target: e.target,
                                    points: e.points.map { GeoPoint(x: $0.x, y: $0.y) }, labels: labels))
        }
        return scene
    }

    private static func classScene(_ fixture: Fixture) throws -> LayoutScene {
        let diagram = try parseClassDiagram(lines(fixture.source))
        let positioned = try layoutClassDiagramSync(diagram, options: RenderOptions())
        var scene = LayoutScene(name: fixture.name, kind: .class, width: positioned.width, height: positioned.height)
        scene.nodes = positioned.classes.map { Node(id: $0.id, rect: GeoRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)) }
        for (i, rel) in positioned.relationships.enumerated() {
            let points = rel.points.map { GeoPoint(x: $0.x, y: $0.y) }
            var labels: [GeoRect] = []
            func text(_ s: String, at x: Double, _ y: Double) {
                let m = measure(s, size: 11, weight: 400)
                labels.append(GeoRect(x: x - m.width / 2, y: y - m.height / 2, width: m.width, height: m.height))
            }
            if let label = rel.label, !label.isEmpty, !rel.points.isEmpty {
                let pos = rel.labelPosition ?? rel.points[rel.points.count / 2]
                text(label, at: pos.x, pos.y - 8)
            }
            // Cardinalities, placed as `_renderRelationshipLabels` places them.
            func offset(_ p: ClassPoint, _ q: ClassPoint) -> (Double, Double) {
                let dx = q.x - p.x, dy = q.y - p.y
                return abs(dx) > abs(dy) ? (dx > 0 ? 14 : -14, -10) : (-14, dy > 0 ? 14 : -14)
            }
            if rel.points.count >= 2 {
                if let c = rel.fromCardinality, !c.isEmpty {
                    let o = offset(rel.points[0], rel.points[1])
                    text(c, at: rel.points[0].x + o.0, rel.points[0].y + o.1)
                }
                if let c = rel.toCardinality, !c.isEmpty {
                    let n = rel.points.count
                    let o = offset(rel.points[n - 1], rel.points[n - 2])
                    text(c, at: rel.points[n - 1].x + o.0, rel.points[n - 1].y + o.1)
                }
            }
            scene.edges.append(Edge(index: i, source: rel.from, target: rel.to, points: points, labels: labels))
        }
        return scene
    }

    private static func erScene(_ fixture: Fixture) throws -> LayoutScene {
        let diagram = try parseErDiagram(lines(fixture.source))
        let positioned = try layoutErDiagramSync(diagram, options: RenderOptions())
        var scene = LayoutScene(name: fixture.name, kind: .er, width: positioned.width, height: positioned.height)
        scene.nodes = positioned.entities.map { Node(id: $0.id, rect: GeoRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)) }
        for (i, rel) in positioned.relationships.enumerated() {
            let points = rel.points.map { GeoPoint(x: $0.x, y: $0.y) }
            var labels: [GeoRect] = []
            if !rel.label.isEmpty, let mid = rel.labelPosition {
                let m = measure(rel.label, size: 11, weight: 400)
                labels.append(GeoRect(x: mid.x - m.width / 2 - 4, y: mid.y - m.height / 2 - 3, width: m.width + 8, height: m.height + 6))
            }
            scene.edges.append(Edge(index: i, source: rel.entity1, target: rel.entity2, points: points, labels: labels))
        }
        return scene
    }
}
