// SPDX-License-Identifier: MIT
// SwiftDagre - A Swift port of @dagrejs/dagre
// DW: every `public`/`open` modifier in this file was removed (14), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).

/// Uniquely identifies an edge in the graph
/// For multigraphs, includes an optional name to distinguish parallel edges
struct EdgeId: Hashable, CustomStringConvertible {
    /// Source node ID
    let v: String

    /// Target node ID
    let w: String

    /// Optional name for multigraph edges (nil for simple graphs)
    let name: String?

    init(v: String, w: String, name: String? = nil) {
        self.v = v
        self.w = w
        self.name = name
    }

    var description: String {
        if let name = name {
            return "\(v) -> \(w) [\(name)]"
        }
        return "\(v) -> \(w)"
    }

    /// Creates a reversed version of this edge
    func reversed() -> EdgeId {
        EdgeId(v: w, w: v, name: name)
    }
}

/// Represents an edge with source, target, and optional name
/// Used when returning edge lists from the graph
struct Edge: Hashable {
    let v: String
    let w: String
    let name: String?

    init(v: String, w: String, name: String? = nil) {
        self.v = v
        self.w = w
        self.name = name
    }

    init(_ edgeId: EdgeId) {
        self.v = edgeId.v
        self.w = edgeId.w
        self.name = edgeId.name
    }

    var id: EdgeId {
        EdgeId(v: v, w: w, name: name)
    }
}
