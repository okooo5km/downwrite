// SPDX-License-Identifier: MIT
// SwiftDagre - A Swift port of @dagrejs/dagre
// DW: every `public`/`open` modifier in this file was removed (2), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).

/// Position assignment for nodes in a layered graph
enum Position {

    /// Assigns x and y coordinates to all nodes
    /// - Throws: `GraphError` if graph operations fail
    static func run(_ g: DagreGraph, nodesep: Double, edgesep: Double, ranksep: Double, align: LayoutOptions.Alignment? = nil) throws {
        // Create non-compound version for positioning
        let nonCompound = try GraphUtil.asNonCompoundGraph(g)

        // Assign Y coordinates based on rank
        PositionY.run(nonCompound, ranksep: ranksep)

        // Assign X coordinates using Brandes-Kopf
        let xs = try BrandesKopf.positionX(nonCompound, nodesep: nodesep, edgesep: edgesep, align: align)

        // Apply positions back to original graph
        for (v, x) in xs {  // DW: order-independent because each pass writes only its own node's x
            if let label = g.node(v) {
                label.x = x
            }
        }

        // Copy Y positions
        for v in nonCompound.nodes() {
            if let ncLabel = nonCompound.node(v), let label = g.node(v) {
                label.y = ncLabel.y
            }
        }
    }
}
