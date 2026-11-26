import Foundation

// The vendored beautiful-mermaid layouts (flowchart/state, class, ER) describe
// their graph as an elkjs-style dictionary and call `elkLayoutSync` with it.
// Upstream answered with elk-swift, which is not vendored; this file answers the
// same call with the vendored dagre, reading and writing the same dictionary, so
// the three layout files are unchanged.
//
// First cut (plan D2, step 1): one compound graph, the DFS acyclicer, containers
// sized bottom-up with their ELK padding, every edge orthogonalised (leave and
// enter at the centre of the side on the rank axis, diagonals become a Z-bend at
// mid-gap), coordinates written relative to each container. Edges to a container
// go to its first leaf. The quality work (cluster spacing, edges ending on
// container borders, header bands, `direction` inside a subgraph, self-loops) is
// step 3.
//
// Determinism (R2): every collection that is iterated is an array in model
// order; dictionaries are used only for lookups.

/// The elkjs JSON dialect the vendored layout files speak.
typealias ElkNode = [String: Any]

private struct ElkPadding {
    var top = 0.0, left = 0.0, bottom = 0.0, right = 0.0
}

/// Reads ELK's padding syntax, `[top=40,left=40,bottom=40,right=40]`.
private func elkPadding(_ any: Any?) -> ElkPadding {
    guard let text = any as? String else { return ElkPadding() }
    var pad = ElkPadding()
    for part in text.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).split(separator: ",") {
        let pair = part.split(separator: "=")
        guard pair.count == 2, let value = Double(pair[1].trimmingCharacters(in: .whitespaces)) else { continue }
        switch pair[0].trimmingCharacters(in: .whitespaces) {
        case "top": pad.top = value
        case "left": pad.left = value
        case "bottom": pad.bottom = value
        case "right": pad.right = value
        default: break
        }
    }
    return pad
}

private func elkNumber(_ value: Any?) -> Double? {
    if let d = value as? Double { return d }
    if let i = value as? Int { return Double(i) }
    if let s = value as? String { return Double(s) }
    return nil
}

private struct ElkBox {
    var x: Double, y: Double, width: Double, height: Double
}

private struct ElkEdgeInput {
    var id: String
    var source: String
    var target: String
    var labelWidth: Double
    var labelHeight: Double
    /// A stub between a node and a container port (`e<i>_in` / `e<i>_out`),
    /// written by the flowchart layout when a subgraph has its own direction.
    var isPortStub: Bool { id.hasSuffix("_in") || id.hasSuffix("_out") }
}

/// The input graph flattened into arrays, in the order the layout file wrote it.
private final class ElkWalk {
    var leaves: [String] = []
    var compounds: [String] = []
    var parentOf: [String: String] = [:]
    var childrenOf: [String: [String]] = [:]   // "" is the root
    var size: [String: (width: Double, height: Double)] = [:]
    var padding: [String: ElkPadding] = [:]
    var portOwner: [String: String] = [:]
    var edges: [ElkEdgeInput] = []
    /// Child → parent pairs in visit order (a parent always precedes its children).
    var parentLinks: [(child: String, parent: String)] = []

    func visit(_ node: [String: Any], container: String?) {
        for child in (node["children"] as? [[String: Any]]) ?? [] {
            guard let id = child["id"] as? String else { continue }
            if let container {
                parentOf[id] = container
                parentLinks.append((id, container))
            }
            childrenOf[container ?? "", default: []].append(id)
            let grandchildren = (child["children"] as? [[String: Any]]) ?? []
            if grandchildren.isEmpty {
                leaves.append(id)
                size[id] = (elkNumber(child["width"]) ?? 60, elkNumber(child["height"]) ?? 36)
            } else {
                compounds.append(id)
                padding[id] = elkPadding((child["layoutOptions"] as? [String: Any])?["elk.padding"])
                for port in (child["ports"] as? [[String: Any]]) ?? [] {
                    if let portID = port["id"] as? String { portOwner[portID] = id }
                }
                visit(child, container: id)
            }
        }
        for edge in (node["edges"] as? [[String: Any]]) ?? [] {
            guard let id = edge["id"] as? String,
                  let source = (edge["sources"] as? [String])?.first,
                  let target = (edge["targets"] as? [String])?.first else { continue }
            let label = (edge["labels"] as? [[String: Any]])?.first
            edges.append(ElkEdgeInput(id: id, source: source, target: target,
                                      labelWidth: elkNumber(label?["width"]) ?? 0,
                                      labelHeight: elkNumber(label?["height"]) ?? 0))
        }
    }
}

/// Lays out an elkjs-style graph with dagre and returns it with `x`, `y`,
/// `width`, `height` on every child (relative to its container), `sections` and
/// label positions on every edge (relative to the container the edge is declared
/// in), and the root's `width` and `height`.
func elkLayoutSync(_ graph: ElkNode) throws -> ElkNode {
    let walk = ElkWalk()
    walk.visit(graph, container: nil)
    let rootOptions = (graph["layoutOptions"] as? [String: Any]) ?? [:]
    let rootPadding = elkPadding(rootOptions["elk.padding"])
    let compoundSet = Set(walk.compounds)

    // A port's real node is the other end of the stub edge that touches it.
    var portPeer: [String: String] = [:]
    for edge in walk.edges where edge.isPortStub {
        if walk.portOwner[edge.target] != nil, walk.portOwner[edge.source] == nil { portPeer[edge.target] = edge.source }
        if walk.portOwner[edge.source] != nil, walk.portOwner[edge.target] == nil { portPeer[edge.source] = edge.target }
    }
    func firstLeaf(_ compound: String) -> String? {
        for child in walk.childrenOf[compound] ?? [] {
            if compoundSet.contains(child) {
                if let leaf = firstLeaf(child) { return leaf }
            } else {
                return child
            }
        }
        return nil
    }
    func resolve(_ id: String) -> String? {
        var node = id
        if walk.portOwner[node] != nil {
            guard let peer = portPeer[node] else { return nil }
            node = peer
        }
        if compoundSet.contains(node) { return firstLeaf(node) }
        return walk.size[node] != nil ? node : nil
    }

    let g = DagreGraph(options: GraphOptions(directed: true, multigraph: true, compound: !walk.compounds.isEmpty))
    let options = LayoutOptions()
    switch (rootOptions["elk.direction"] as? String) ?? "DOWN" {
    case "UP": options.rankdir = .bottomTop
    case "RIGHT": options.rankdir = .leftRight
    case "LEFT": options.rankdir = .rightLeft
    default: options.rankdir = .topBottom
    }
    options.nodesep = elkNumber(rootOptions["elk.spacing.nodeNode"]) ?? 28
    options.ranksep = elkNumber(rootOptions["elk.layered.spacing.nodeNodeBetweenLayers"]) ?? 48
    options.edgesep = elkNumber(rootOptions["elk.spacing.edgeEdge"]) ?? 12
    options.acyclicer = .dfs   // dagre-js's default; dagre-swift defaults to greedy
    g.setGraph(options)
    for compound in walk.compounds { g.setNode(compound, label: DagreNodeLabel(width: 0, height: 0)) }
    for leaf in walk.leaves {
        let s = walk.size[leaf] ?? (60, 36)
        g.setNode(leaf, label: DagreNodeLabel(width: s.width, height: s.height))
    }
    for link in walk.parentLinks where g.hasNode(link.child) {
        _ = try? g.setParent(link.child, parent: link.parent)
    }

    // Laid-out edges in input order; the port stubs are folded into their root edge.
    var laidOut: [(id: String, source: String, target: String, label: DagreEdgeLabel)] = []
    var labelByID: [String: DagreEdgeLabel] = [:]
    for edge in walk.edges where !edge.isPortStub {
        guard let source = resolve(edge.source), let target = resolve(edge.target) else { continue }
        let label = DagreEdgeLabel(minlen: 1, weight: 1)
        label.width = edge.labelWidth
        label.height = edge.labelHeight
        try g.setEdge(source, target, label: label, name: edge.id)
        laidOut.append((edge.id, source, target, label))
        labelByID[edge.id] = label
    }
    try SwiftDagreLayout.layout(g, options: options)

    // Absolute boxes (top-left) for leaves, then containers bottom-up with padding.
    var box: [String: ElkBox] = [:]
    for leaf in walk.leaves {
        if let n = g.node(leaf) { box[leaf] = ElkBox(x: n.x - n.width / 2, y: n.y - n.height / 2, width: n.width, height: n.height) }
    }
    func fit(_ compound: String) {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for child in walk.childrenOf[compound] ?? [] {
            if compoundSet.contains(child) { fit(child) }
            guard let b = box[child] else { continue }
            minX = min(minX, b.x); minY = min(minY, b.y)
            maxX = max(maxX, b.x + b.width); maxY = max(maxY, b.y + b.height)
        }
        guard minX.isFinite else { box[compound] = ElkBox(x: 0, y: 0, width: 0, height: 0); return }
        let p = walk.padding[compound] ?? ElkPadding()
        box[compound] = ElkBox(x: minX - p.left, y: minY - p.top,
                               width: maxX - minX + p.left + p.right, height: maxY - minY + p.top + p.bottom)
    }
    for child in walk.childrenOf[""] ?? [] where compoundSet.contains(child) { fit(child) }

    // Orthogonalise dagre's polylines: leave and enter on the rank axis, Z-bends at mid-gap.
    let vertical = options.rankdir == .topBottom || options.rankdir == .bottomTop
    for edge in laidOut {
        guard edge.source != edge.target, let sb = box[edge.source], let tb = box[edge.target],
              let first = edge.label.points.first, let last = edge.label.points.last,
              edge.label.points.count >= 2 else { continue }
        var points = edge.label.points.map { (x: $0.x, y: $0.y) }
        if vertical {
            let down = last.y >= first.y
            points[0] = (sb.x + sb.width / 2, down ? sb.y + sb.height : sb.y)
            points[points.count - 1] = (tb.x + tb.width / 2, down ? tb.y : tb.y + tb.height)
        } else {
            let right = last.x >= first.x
            points[0] = (right ? sb.x + sb.width : sb.x, sb.y + sb.height / 2)
            points[points.count - 1] = (right ? tb.x : tb.x + tb.width, tb.y + tb.height / 2)
        }
        var out = [points[0]]
        for p in points.dropFirst() {
            let q = out[out.count - 1]
            if abs(p.x - q.x) > 0.5 && abs(p.y - q.y) > 0.5 {
                if vertical {
                    let mid = (q.y + p.y) / 2
                    out.append((q.x, mid)); out.append((p.x, mid))
                } else {
                    let mid = (q.x + p.x) / 2
                    out.append((mid, q.y)); out.append((mid, p.y))
                }
            }
            out.append(p)
        }
        edge.label.points = out.map { DagreEdgeLabel.Point(x: $0.x, y: $0.y) }
    }

    // Normalise so the content starts at the root padding.
    var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
    for id in walk.leaves + walk.compounds {
        guard let b = box[id] else { continue }
        minX = min(minX, b.x); minY = min(minY, b.y)
        maxX = max(maxX, b.x + b.width); maxY = max(maxY, b.y + b.height)
    }
    for edge in laidOut {
        for p in edge.label.points {
            minX = min(minX, p.x); minY = min(minY, p.y)
            maxX = max(maxX, p.x); maxY = max(maxY, p.y)
        }
    }
    if !minX.isFinite { minX = 0; minY = 0; maxX = 0; maxY = 0 }
    let dx = rootPadding.left - minX, dy = rootPadding.top - minY

    func origin(_ container: String?) -> (x: Double, y: Double) {
        guard let container, let b = box[container] else { return (-dx, -dy) }
        return (b.x, b.y)
    }

    func rewrite(_ node: [String: Any], container: String?) -> [String: Any] {
        var out = node
        let o = origin(container)
        if let children = node["children"] as? [[String: Any]] {
            out["children"] = children.map { child -> [String: Any] in
                guard let id = child["id"] as? String, let b = box[id] else { return child }
                var c = compoundSet.contains(id) ? rewrite(child, container: id) : child
                c["x"] = b.x - o.x; c["y"] = b.y - o.y; c["width"] = b.width; c["height"] = b.height
                return c
            }
        }
        if let edges = node["edges"] as? [[String: Any]] {
            out["edges"] = edges.map { edge -> [String: Any] in
                var e = edge
                guard let id = edge["id"] as? String, let label = labelByID[id], label.points.count >= 2 else { return e }
                let points = label.points.map { ["x": $0.x - o.x, "y": $0.y - o.y] as [String: Any] }
                e["sections"] = [[
                    "id": id + "_s0",
                    "startPoint": points[0],
                    "endPoint": points[points.count - 1],
                    "bendPoints": Array(points.dropFirst().dropLast()),
                ] as [String: Any]]
                if var labels = edge["labels"] as? [[String: Any]], !labels.isEmpty, label.width > 0 {
                    labels[0]["x"] = label.x - label.width / 2 - o.x
                    labels[0]["y"] = label.y - label.height / 2 - o.y
                    e["labels"] = labels
                }
                return e
            }
        }
        return out
    }
    var result = rewrite(graph, container: nil)
    result["x"] = 0.0
    result["y"] = 0.0
    result["width"] = maxX - minX + rootPadding.left + rootPadding.right
    result["height"] = maxY - minY + rootPadding.top + rootPadding.bottom
    return result
}
