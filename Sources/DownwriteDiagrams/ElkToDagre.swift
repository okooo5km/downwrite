import Foundation

// The vendored beautiful-mermaid layouts (flowchart/state, class, ER) describe
// their graph as an elkjs-style dictionary and call `elkLayoutSync` with it.
// Upstream answered with elk-swift, which is not vendored; this file answers the
// same call, reading and writing the same dictionary, so the three layout files
// are unchanged. The layout itself (dagre plus our own container spacing and
// orthogonal routing, plan D2) is in DagreRouting.swift and DagreWorld.swift.
//
// Each logical edge gets its whole route on its own entry (`e<i>`); the port
// stubs the flowchart writes for subgraphs with their own direction
// (`e<i>_out` / `e<i>_in`) get no section, so the library's extractor takes the
// route as it is.
//
// Determinism (R2): every collection that is iterated is an array in model
// order; dictionaries are used only for lookups.

/// The elkjs JSON dialect the vendored layout files speak.
typealias ElkNode = [String: Any]

/// Reads ELK's padding syntax, `[top=40,left=40,bottom=40,right=40]`.
private func elkPadding(_ any: Any?) -> DLPad {
    guard let text = any as? String else { return DLPad() }
    var pad = DLPad()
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

private func elkFlow(_ value: Any?) -> DLFlow? {
    switch value as? String {
    case "DOWN": return .down
    case "UP": return .up
    case "RIGHT": return .right
    case "LEFT": return .left
    default: return nil
    }
}

private struct ElkEdgeInput {
    var id: String
    var source: String
    var target: String
    var label: [String: Any]?
    var container: String?
    /// A stub between a node and a container port (`e<i>_in` / `e<i>_out`).
    var isPortStub: Bool { id.hasSuffix("_in") || id.hasSuffix("_out") }
}

/// The input graph flattened into arrays, in the order the layout file wrote it.
private final class ElkWalk {
    var leaves: [DLLeafSpec] = []
    var clusters: [DLClusterSpec] = []
    var parentOf: [String: String] = [:]
    var portOwner: [String: String] = [:]
    var edges: [ElkEdgeInput] = []

    func visit(_ node: [String: Any], container: String?) {
        for child in (node["children"] as? [[String: Any]]) ?? [] {
            guard let id = child["id"] as? String else { continue }
            if let container { parentOf[id] = container }
            let grandchildren = (child["children"] as? [[String: Any]]) ?? []
            if grandchildren.isEmpty {
                leaves.append(DLLeafSpec(id: id, w: elkNumber(child["width"]) ?? 60, h: elkNumber(child["height"]) ?? 36))
            } else {
                let options = (child["layoutOptions"] as? [String: Any]) ?? [:]
                let title = ((child["labels"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
                let width = title.isEmpty ? 0 : original_src_text_metrics.measureMultilineText(title, fontSize: 12, fontWeight: 600).width
                clusters.append(DLClusterSpec(id: id, parent: container, pad: elkPadding(options["elk.padding"]),
                                              titleWidth: width, flow: elkFlow(options["elk.direction"])))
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
            edges.append(ElkEdgeInput(id: id, source: source, target: target,
                                      label: (edge["labels"] as? [[String: Any]])?.first, container: container))
        }
    }
}

/// Lays out an elkjs-style graph and returns it with `x`, `y`, `width`, `height`
/// on every child (relative to its container), `sections` and label positions on
/// every edge (relative to the container the edge is declared in), and the root's
/// `width` and `height`.
func elkLayoutSync(_ graph: ElkNode) throws -> ElkNode {
    let walk = ElkWalk()
    walk.visit(graph, container: nil)
    let rootOptions = (graph["layoutOptions"] as? [String: Any]) ?? [:]
    let rootPadding = elkPadding(rootOptions["elk.padding"])
    let besideLabels = rootOptions["elk.layered.edgeLabels.sideSelection"] != nil

    // A port's real node is the other end of the stub edge that touches it.
    var portPeer: [String: String] = [:]
    var stubLabel: [String: [String: Any]] = [:]
    for edge in walk.edges where edge.isPortStub {
        if walk.portOwner[edge.target] != nil, walk.portOwner[edge.source] == nil { portPeer[edge.target] = edge.source }
        if walk.portOwner[edge.source] != nil, walk.portOwner[edge.target] == nil { portPeer[edge.source] = edge.target }
        if let label = edge.label {
            let base = edge.id.hasSuffix("_out") ? String(edge.id.dropLast(4)) : String(edge.id.dropLast(3))
            stubLabel[base] = label
        }
    }
    func resolve(_ id: String) -> String {
        walk.portOwner[id] != nil ? (portPeer[id] ?? walk.portOwner[id]!) : id
    }

    var specs: [DLEdgeSpec] = []
    var labelSize: [String: (Double, Double)] = [:]
    for edge in walk.edges where !edge.isPortStub {
        var spec = DLEdgeSpec(id: edge.id, source: resolve(edge.source), target: resolve(edge.target),
                              labelW: 0, labelH: 0, mode: .none)
        if let label = edge.label ?? stubLabel[edge.id], let w = elkNumber(label["width"]), let h = elkNumber(label["height"]), w > 0 {
            labelSize[edge.id] = (w, h)
            if (label["layoutOptions"] as? [String: Any])?["elk.edgeLabels.inline"] != nil {
                // The flowchart draws its pill 8 pt wider and 10 pt taller than it asks for.
                spec.labelW = w + 8; spec.labelH = h + 10; spec.mode = .onEdge
            } else if besideLabels {
                // Class labels are text beside the edge, drawn 8 pt above the label's centre.
                spec.labelW = w; spec.labelH = h + 16; spec.mode = .beside
            } else {
                spec.labelW = w; spec.labelH = h; spec.mode = .onEdge
            }
        }
        specs.append(spec)
    }

    let problem = DLProblem(
        flow: elkFlow(rootOptions["elk.direction"]) ?? .down,
        nodesep: elkNumber(rootOptions["elk.spacing.nodeNode"]) ?? 28,
        ranksep: elkNumber(rootOptions["elk.layered.spacing.nodeNodeBetweenLayers"]) ?? 48,
        edgesep: elkNumber(rootOptions["elk.spacing.edgeEdge"]) ?? 12,
        leaves: walk.leaves, clusters: walk.clusters, leafParent: walk.parentOf, edges: specs)
    let solved = try dlSolve(problem)

    // Normalise so the content starts at the root padding.
    var bounds: DLRect?
    func add(_ r: DLRect) { bounds = bounds.map { $0.union(r) } ?? r }
    for leaf in walk.leaves { if let b = solved.boxes[leaf.id] { add(b) } }
    for cluster in walk.clusters { if let b = solved.boxes[cluster.id] { add(b) } }
    for spec in specs {
        for q in solved.routes[spec.id] ?? [] { add(DLRect(x: q.x, y: q.y, w: 0, h: 0)) }
        if let c = solved.labels[spec.id], spec.mode != .none {
            let drawn = spec.mode == .beside ? DLRect(center: DLPoint(x: c.x, y: c.y - 8), w: spec.labelW, h: spec.labelH - 16)
                                             : DLRect(center: c, w: spec.labelW, h: spec.labelH)
            add(drawn)
        }
    }
    let content = bounds ?? DLRect(x: 0, y: 0, w: 0, h: 0)
    let dx = rootPadding.left - content.x, dy = rootPadding.top - content.y

    func origin(_ container: String?) -> DLPoint {
        guard let container, let b = solved.boxes[container] else { return DLPoint(x: -dx, y: -dy) }
        return DLPoint(x: b.x, y: b.y)
    }
    let specByID = Dictionary(specs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    func rewrite(_ node: [String: Any], container: String?) -> [String: Any] {
        var out = node
        let o = origin(container)
        if let children = node["children"] as? [[String: Any]] {
            out["children"] = children.map { child -> [String: Any] in
                guard let id = child["id"] as? String, let b = solved.boxes[id] else { return child }
                let isCompound = !((child["children"] as? [[String: Any]]) ?? []).isEmpty
                var c = isCompound ? rewrite(child, container: id) : child
                c["x"] = b.x - o.x; c["y"] = b.y - o.y; c["width"] = b.w; c["height"] = b.h
                return c
            }
        }
        if let edges = node["edges"] as? [[String: Any]] {
            out["edges"] = edges.map { edge -> [String: Any] in
                var e = edge
                guard let id = edge["id"] as? String, let route = solved.routes[id], route.count >= 2 else { return e }
                let points = route.map { ["x": $0.x - o.x, "y": $0.y - o.y] as [String: Any] }
                e["sections"] = [[
                    "id": id + "_s0",
                    "startPoint": points[0],
                    "endPoint": points[points.count - 1],
                    "bendPoints": Array(points.dropFirst().dropLast()),
                ] as [String: Any]]
                if let c = solved.labels[id], let size = labelSize[id], specByID[id]?.mode != DLLabelMode.none {
                    var label = (edge["labels"] as? [[String: Any]])?.first ?? stubLabel[id] ?? [:]
                    label["width"] = size.0
                    label["height"] = size.1
                    label["x"] = c.x - size.0 / 2 - o.x
                    label["y"] = c.y - size.1 / 2 - o.y
                    e["labels"] = [label]
                }
                return e
            }
        }
        return out
    }
    var result = rewrite(graph, container: nil)
    result["x"] = 0.0
    result["y"] = 0.0
    result["width"] = content.w + rootPadding.left + rootPadding.right
    result["height"] = content.h + rootPadding.top + rootPadding.bottom
    return result
}
