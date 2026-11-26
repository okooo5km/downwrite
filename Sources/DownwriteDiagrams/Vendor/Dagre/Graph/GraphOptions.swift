// SPDX-License-Identifier: MIT
// SwiftDagre - A Swift port of @dagrejs/dagre
// DW: every `public`/`open` modifier in this file was removed (5), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).

/// Configuration options for Graph creation
struct GraphOptions {
    /// If true, creates a directed graph (edges have direction). Default: true
    var directed: Bool

    /// If true, allows multiple edges between the same pair of nodes. Default: false
    var multigraph: Bool

    /// If true, supports hierarchical parent-child node relationships. Default: false
    var compound: Bool

    init(
        directed: Bool = true,
        multigraph: Bool = false,
        compound: Bool = false
    ) {
        self.directed = directed
        self.multigraph = multigraph
        self.compound = compound
    }
}
