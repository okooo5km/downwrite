import Foundation

// Mindmaps (spec R3, R10b, "The four new types: accepted syntax"; plan D9).
//
// Accepted: an indentation tree (spaces or tabs, each counting one, as Mermaid counts them: a node's parent is the
// nearest line above it that is indented less) with exactly one root, and the node forms `text`, `id[square]`,
// `id(rounded)`, `id((circle))`, `id))bang((`, `id)cloud(` and `id{{hexagon}}` (the id may be left out; a quoted label
// loses its quotes). `::icon(…)` and `:::class` lines are dropped.
//
// Drawn as a horizontal tree: the root in the middle, its children alternating right and left in source order, each
// branch in one series colour (shapes with its 25 % tint and a 1 pt stroke, 1.5 pt curved connectors), labels 13/500
// on the first level and 13/400 below it, the root 13/600 on the group-header fill. A plain `text` node is drawn as
// its label over a 2 pt rule in the branch colour, as Mermaid draws it.

struct Mindmap: Equatable {
    enum Shape: String, Equatable { case plain, square, rounded, circle, bang, cloud, hexagon }
    struct Node: Equatable {
        var id: String
        var label: String
        var shape: Shape
        var parent: Int?
        var line: Int
    }
    /// In source order (a pre-order walk of the tree); node 0 is the root.
    var nodes: [Node] = []
}

struct MindmapLayout {
    struct Placed {
        var index: Int
        var depth: Int
        /// The top-level branch this node belongs to (nil for the root); its colour is that branch's series colour.
        var branch: Int?
        /// +1 right of the root, -1 left of it, 0 for the root.
        var side: Int
        var box: DiagramRect
        var label: TextBlock
    }
    struct Connector {
        var parent: Int
        var child: Int
        var from: (x: Double, y: Double)
        var to: (x: Double, y: Double)
        /// The cubic's control points: horizontal tangents at both ends.
        var c1: (x: Double, y: Double) { ((from.x + to.x) / 2, from.y) }
        var c2: (x: Double, y: Double) { ((from.x + to.x) / 2, to.y) }
    }
    var width: Double
    var height: Double
    var nodes: [Placed]
    var connectors: [Connector]
    var shapes: [Mindmap.Shape]
}

enum MindmapDiagram {
    static let maxNodes = 500

    static let padding = 24.0
    static let labelSize = 13.0, maxLabelWidth = 180.0, maxLines = 4
    static let hGap = 44.0, siblingGap = 10.0, branchGap = 22.0
    static let connectorWidth = 1.5, plainRule = 2.0

    static func render(_ body: Preamble.Body, _ theme: DiagramTheme) throws -> String {
        svg(layout(try parse(body)), ResolvedTheme(theme))
    }

    // MARK: Parsing

    static func parse(_ body: Preamble.Body) throws -> Mindmap {
        let source = SourceLines(body)
        guard let head = source.lines.first else { throw DiagramSyntaxError(message: "The diagram is empty") }
        if head.text.count > 7 {
            throw DiagramSyntaxError.at(head.number, "unexpected \(DiagramSyntaxError.quote(String(head.text.dropFirst(7)))) after mindmap")
        }
        var map = Mindmap()
        var stack: [(indent: Int, index: Int)] = []
        for line in source.lines.dropFirst() {
            let t = line.text
            if t.hasPrefix("::icon(") || t.hasPrefix(":::") { continue }
            let indent = line.raw.prefix { $0 == " " || $0 == "\t" }.count
            var node = try parseNode(t, line: line.number)
            if let root = stack.first {
                guard indent > root.indent else {
                    throw DiagramSyntaxError.at(line.number, "a mindmap has one root; indent this line under it")
                }
                while let top = stack.last, top.indent >= indent { stack.removeLast() }
                node.parent = stack.last?.index
            }
            map.nodes.append(node)
            if map.nodes.count > maxNodes { throw NativeMermaid.Limit.exceeded }
            stack.append((indent, map.nodes.count - 1))
        }
        if map.nodes.isEmpty { throw DiagramSyntaxError(message: "A mindmap needs a root node") }
        return map
    }

    /// The delimiters of each shape, longest first where one starts another.
    static let delimiters: [(open: String, close: String, shape: Mindmap.Shape)] = [
        ("((", "))", .circle), ("))", "((", .bang), ("{{", "}}", .hexagon), ("(", ")", .rounded), (")", "(", .cloud),
        ("[", "]", .square),
    ]

    static func parseNode(_ text: String, line: Int) throws -> Mindmap.Node {
        // The earliest opening delimiter; at one place the longer one.
        var best: (index: String.Index, open: String, close: String, shape: Mindmap.Shape)?
        for d in delimiters {
            guard let r = text.range(of: d.open) else { continue }
            if best == nil || r.lowerBound < best!.index { best = (r.lowerBound, d.open, d.close, d.shape) }
        }
        guard let found = best else {
            return Mindmap.Node(id: text, label: text, shape: .plain, parent: nil, line: line)
        }
        let id = text[..<found.index].trimmingCharacters(in: .whitespaces)
        let inner = text[text.index(found.index, offsetBy: found.open.count)...]
        guard inner.hasSuffix(found.close), inner.count >= found.close.count else {
            throw DiagramSyntaxError.at(line, "the shape of \(DiagramSyntaxError.quote(text)) is not closed")
        }
        var label = String(inner.dropLast(found.close.count)).trimmingCharacters(in: .whitespaces)
        if label.count >= 2, label.hasPrefix("\""), label.hasSuffix("\"") { label = String(label.dropFirst().dropLast()) }
        if label.count >= 2, label.hasPrefix("`"), label.hasSuffix("`") { label = String(label.dropFirst().dropLast()) }
        return Mindmap.Node(id: id.isEmpty ? label : id, label: label, shape: found.shape, parent: nil, line: line)
    }

    // MARK: Layout

    static func weight(depth: Int) -> Int { depth == 0 ? 600 : depth == 1 ? 500 : 400 }

    /// A node's size around its label block of `w` × `h`.
    static func size(_ shape: Mindmap.Shape, _ w: Double, _ h: Double) -> (Double, Double) {
        switch shape {
        case .plain: return (w + 8, h + 8)
        case .square, .rounded: return (w + 32, h + 18)
        case .hexagon: return (w + 32 + 2 * hexInset(h + 18), h + 18)
        case .circle:
            let r = ((w / 2) * (w / 2) + (h / 2) * (h / 2)).squareRoot() + 8
            return (2 * r, 2 * r)
        case .bang, .cloud:
            let e = ellipse(w, h)
            let k = shape == .bang ? bangOuter : cloudOuter
            return (2 * e.a * k.0, 2 * e.b * k.1)
        }
    }

    static func hexInset(_ h: Double) -> Double { min(h / 2, 14) }

    /// The ellipse the label block fits in (its corners, grown by 8 × 5, on the ellipse at 45°).
    static func ellipse(_ w: Double, _ h: Double) -> (a: Double, b: Double) {
        ((w / 2 + 8) * 2.0.squareRoot(), (h / 2 + 5) * 2.0.squareRoot())
    }
    /// Where a bang's spikes and a cloud's bumps reach, as multiples of that ellipse.
    static let bangOuter = (1.28, 1.42)
    static let cloudOuter = (1.16, 1.26)

    static func layout(_ map: Mindmap) -> MindmapLayout {
        let count = map.nodes.count
        var children = [[Int]](repeating: [], count: count)
        var depth = [Int](repeating: 0, count: count)
        var branch = [Int?](repeating: nil, count: count)
        for (i, node) in map.nodes.enumerated() {
            guard let p = node.parent else { continue }
            children[p].append(i)
            depth[i] = depth[p] + 1
            branch[i] = p == 0 ? children[0].count - 1 : branch[p]
        }
        // Labels and node sizes.
        var labels: [TextBlock] = []
        var sizes: [(w: Double, h: Double)] = []
        for (i, node) in map.nodes.enumerated() {
            let weight = weight(depth: depth[i])
            let lines = TextFit.wrap(node.label, maxWidth: maxLabelWidth, size: labelSize, weight: weight, maxLines: maxLines)
            let block = TextBlock(lines: lines, x: 0, y: 0, size: labelSize, weight: weight)
            labels.append(block)
            let s = size(node.shape, block.width, block.height)
            sizes.append((s.0, s.1))
        }
        // Subtree heights, children first (source order is a pre-order walk, so reverse order visits children first).
        var band = [Double](repeating: 0, count: count)
        var span = [Double](repeating: 0, count: count)
        for i in stride(from: count - 1, through: 1, by: -1) {
            let kids = children[i]
            span[i] = kids.reduce(0) { $0 + band[$1] } + Double(max(0, kids.count - 1)) * siblingGap
            band[i] = max(sizes[i].h, span[i])
        }
        // The two sides: top-level children alternate right (even) and left (odd).
        let top = children[0]
        let sides = [top.enumerated().filter { $0.offset % 2 == 0 }.map(\.element),
                     top.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)]
        func height(_ list: [Int]) -> Double { list.reduce(0) { $0 + band[$1] } + Double(max(0, list.count - 1)) * branchGap }
        let total = max(sizes[0].h, height(sides[0]), height(sides[1]))
        var boxes = [DiagramRect](repeating: DiagramRect(x: 0, y: 0, width: 0, height: 0), count: count)
        var side = [Int](repeating: 0, count: count)
        let rootCentre = (x: 0.0, y: total / 2)
        boxes[0] = DiagramRect(x: -sizes[0].w / 2, y: rootCentre.y - sizes[0].h / 2, width: sizes[0].w, height: sizes[0].h)
        // Children's bands start here, per node (top of its children block).
        var nextTop = [Double](repeating: 0, count: count)
        for (s, list) in sides.enumerated() {
            let direction = s == 0 ? 1 : -1
            var y = rootCentre.y - height(list) / 2
            for c in list {
                place(c, bandTop: y, direction: direction)
                y += band[c] + branchGap
            }
        }
        func place(_ i: Int, bandTop: Double, direction: Int) {
            side[i] = direction
            let parentBox = boxes[map.nodes[i].parent!]
            let midY = bandTop + band[i] / 2
            let x = direction > 0 ? parentBox.maxX + hGap : parentBox.x - hGap - sizes[i].w
            boxes[i] = DiagramRect(x: x, y: midY - sizes[i].h / 2, width: sizes[i].w, height: sizes[i].h)
            nextTop[i] = midY - span[i] / 2
        }
        // Deeper levels in source order: a parent is always placed before its children.
        for i in 1..<max(1, count) where depth[i] >= 1 {
            var y = nextTop[i]
            for c in children[i] {
                place(c, bandTop: y, direction: side[i])
                y += band[c] + siblingGap
            }
        }
        // Shift into the canvas.
        let all = boxes.dropFirst().reduce(boxes[0]) { $0.union($1) }
        let dx = padding - all.x, dy = padding - all.y
        var placed: [MindmapLayout.Placed] = []
        for i in 0..<count {
            var b = boxes[i]
            b.x += dx; b.y += dy
            var label = labels[i]
            label.x = b.midX
            label.y = b.midY - (map.nodes[i].shape == .plain ? plainRule / 2 : 0)
            placed.append(MindmapLayout.Placed(index: i, depth: depth[i], branch: branch[i], side: side[i], box: b, label: label))
        }
        var connectors: [MindmapLayout.Connector] = []
        for i in 1..<max(1, count) {
            guard let p = map.nodes[i].parent else { continue }
            let pb = placed[p].box, cb = placed[i].box
            let right = side[i] > 0
            func anchorY(_ k: Int, _ b: DiagramRect) -> Double { map.nodes[k].shape == .plain ? b.maxY : b.midY }
            // A cloud's outline meets its middle line on the label's ellipse, inside its box.
            func inset(_ k: Int, _ b: DiagramRect) -> Double {
                map.nodes[k].shape == .cloud ? b.width / 2 - b.width / 2 / cloudOuter.0 : 0
            }
            connectors.append(MindmapLayout.Connector(
                parent: p, child: i,
                from: (right ? pb.maxX - inset(p, pb) : pb.x + inset(p, pb), anchorY(p, pb)),
                to: (right ? cb.x + inset(i, cb) : cb.maxX - inset(i, cb), anchorY(i, cb))))
        }
        return MindmapLayout(width: all.width + 2 * padding, height: all.height + 2 * padding, nodes: placed,
                             connectors: connectors, shapes: map.nodes.map(\.shape))
    }

    // MARK: Writing

    static func svg(_ layout: MindmapLayout, _ theme: ResolvedTheme) -> String {
        let n = SVGWriter.number
        var parts = [SVGWriter.openTag(width: layout.width, height: layout.height)]
        func colour(_ node: MindmapLayout.Placed) -> (stroke: DiagramColor, fill: DiagramColor) {
            guard let b = node.branch else { return (theme.nodeStroke, theme.groupHeader) }
            let k = b % DiagramResolvedColors.seriesCount
            return (theme.series(k), theme.seriesFill(k))
        }
        // Connectors under the shapes.
        for c in layout.connectors {
            let stroke = colour(layout.nodes[c.child]).stroke
            parts.append("<path d=\"M\(n(c.from.x)),\(n(c.from.y)) C\(n(c.c1.x)),\(n(c.c1.y)) \(n(c.c2.x)),\(n(c.c2.y)) \(n(c.to.x)),\(n(c.to.y))\" fill=\"none\" stroke=\"\(stroke.svg)\" stroke-width=\"\(n(connectorWidth))\" stroke-linecap=\"round\"/>")
        }
        for node in layout.nodes {
            let (stroke, fill) = colour(node)
            let b = node.box
            let attrs = "fill=\"\(fill.svg)\" stroke=\"\(stroke.svg)\" stroke-width=\"1\""
            switch layout.shapes[node.index] {
            case .plain:
                parts.append("<line x1=\"\(n(b.x))\" y1=\"\(n(b.maxY))\" x2=\"\(n(b.maxX))\" y2=\"\(n(b.maxY))\" stroke=\"\(stroke.svg)\" stroke-width=\"\(n(plainRule))\" stroke-linecap=\"round\"/>")
            case .square, .rounded:
                let rx = layout.shapes[node.index] == .rounded ? " rx=\"6\"" : ""
                parts.append("<rect x=\"\(n(b.x))\" y=\"\(n(b.y))\" width=\"\(n(b.width))\" height=\"\(n(b.height))\"\(rx) \(attrs)/>")
            case .circle:
                parts.append("<circle cx=\"\(n(b.midX))\" cy=\"\(n(b.midY))\" r=\"\(n(b.width / 2))\" \(attrs)/>")
            case .hexagon:
                let k = hexInset(b.height)
                let p = [(b.x, b.midY), (b.x + k, b.y), (b.maxX - k, b.y), (b.maxX, b.midY), (b.maxX - k, b.maxY), (b.x + k, b.maxY)]
                parts.append("<polygon points=\"\(p.map { "\(n($0.0)),\(n($0.1))" }.joined(separator: " "))\" \(attrs) stroke-linejoin=\"round\"/>")
            case .bang:
                parts.append("<polygon points=\"\(bangPoints(b).map { "\(n($0.0)),\(n($0.1))" }.joined(separator: " "))\" \(attrs) stroke-linejoin=\"round\"/>")
            case .cloud:
                parts.append("<path d=\"\(cloudPath(b))\" \(attrs) stroke-linejoin=\"round\"/>")
            }
            let text = node.branch == nil ? theme.text
                : theme.theme.enforcesContrast ? ResolvedTheme.nudged(theme.text, against: [fill], floor: ResolvedTheme.textFloor) : theme.text
            parts.append(node.label.svg(fill: text))
        }
        parts.append("</svg>")
        return parts.joined(separator: "\n")
    }

    /// A burst: spikes on the outer ellipse (the box), notches on the label's ellipse, about one spike per 26 pt.
    static func bangPoints(_ b: DiagramRect) -> [(Double, Double)] {
        let a = b.width / 2, c = b.height / 2
        let ia = a / bangOuter.0 * 1.04, ic = c / bangOuter.1 * 1.04
        let spikes = max(10, min(28, Int((Double.pi * (a + c) / 26).rounded())))
        var out: [(Double, Double)] = []
        for k in 0..<(2 * spikes) {
            let t = Double(k) / Double(2 * spikes) * 2 * .pi
            let (ra, rc) = k % 2 == 0 ? (a, c) : (ia, ic)
            out.append((b.midX + ra * cos(t), b.midY + rc * sin(t)))
        }
        return out
    }

    /// A cloud: quadratic bumps between points on the label's ellipse, their control points on a larger one, so the
    /// outline stays inside the box.
    static func cloudPath(_ b: DiagramRect) -> String {
        let n = SVGWriter.number
        let a = b.width / 2 / cloudOuter.0, c = b.height / 2 / cloudOuter.1
        // A quadratic's furthest point is halfway from its chord to its control point: control at (2k − 1)·r reaches k.
        let ca = a * (2 * cloudOuter.0 - 1) * 0.98, cc = c * (2 * cloudOuter.1 - 1) * 0.98
        let bumps = max(8, min(24, Int((Double.pi * (a + c) / 30).rounded())))
        func p(_ t: Double, _ ra: Double, _ rc: Double) -> (Double, Double) { (b.midX + ra * cos(t), b.midY + rc * sin(t)) }
        let start = p(0, a, c)
        var d = "M\(n(start.0)),\(n(start.1))"
        for k in 0..<bumps {
            let t0 = Double(k) / Double(bumps) * 2 * .pi, t1 = Double(k + 1) / Double(bumps) * 2 * .pi
            let ctrl = p((t0 + t1) / 2, ca, cc), end = p(t1, a, c)
            d += " Q\(n(ctrl.0)),\(n(ctrl.1)) \(n(end.0)),\(n(end.1))"
        }
        return d + " Z"
    }
}
