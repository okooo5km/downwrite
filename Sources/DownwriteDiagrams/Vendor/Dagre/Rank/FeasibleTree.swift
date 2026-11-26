// SPDX-License-Identifier: MIT
// SwiftDagre - A Swift port of @dagrejs/dagre
// DW: every `public`/`open` modifier in this file was removed (11), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).

/// Constructs a spanning tree with tight edges
/// Based on Gansner, et al., "A Technique for Drawing Directed Graphs"
enum FeasibleTree {

    /// Tree node label for tracking parent relationships and cut values
    final class TreeNodeLabel {
        /// Parent node in the tree
        var parent: String?

        /// Low value for postorder numbering
        var low: Int = 0

        /// Lim value for postorder numbering (upper bound)
        var lim: Int = 0

        init() {}
    }

    /// Tree edge label for tracking cut values
    final class TreeEdgeLabel {
        /// Cut value for this tree edge
        var cutvalue: Int = 0

        init() {}
    }

    /// Type alias for the tree graph
    typealias Tree = Graph<TreeNodeLabel, TreeEdgeLabel>

    /// Constructs a feasible spanning tree from the graph
    /// The tree will contain only tight edges (slack = 0)
    /// - Throws: `GraphError.namedEdgeOnNonMultigraph` if edge operations fail
    static func build(_ g: DagreGraph) throws -> Tree {
        let t = Tree(options: GraphOptions(directed: false))

        guard let start = g.nodes().first else {
            return t
        }

        let size = g.nodeCount()
        t.setNode(start, label: TreeNodeLabel())

        // Build tight tree, adding edges until all nodes are included
        while try tightTree(t, g) < size {
            guard let edge = findMinSlackEdge(t, g) else { break }

            // Calculate delta to make this edge tight
            let delta = t.hasNode(edge.v) ? RankUtil.slack(g, edge: edge) : -RankUtil.slack(g, edge: edge)
            shiftRanks(t, g, delta: delta)
        }

        return t
    }

    /// Extends the tree by DFS along tight edges
    /// Returns the number of nodes in the tree
    private static func tightTree(_ t: Tree, _ g: DagreGraph) throws -> Int {
        // DW: an explicit stack instead of recursion (plan D11; upstream recursed once per node of the longest path,
        // a stack overflow on a 512 KB thread for R8's 500-node chain in a debug build). Nodes are entered and left in
        // upstream's order, with each neighbour list read and each condition tested when upstream's did.
        var frames: [(v: String, edges: [Edge], next: Int)] = []
        for v in t.nodes() {
            if let nodeEdges = g.nodeEdges(v) { frames.append((v, nodeEdges, 0)) }
            while let top = frames.indices.last {
                guard frames[top].next < frames[top].edges.count else { frames.removeLast(); continue }
                let edge = frames[top].edges[frames[top].next]
                frames[top].next += 1
                let v = frames[top].v
                let w = (v == edge.v) ? edge.w : edge.v

                // Only add nodes not already in tree, and only via tight edges
                if !t.hasNode(w) && RankUtil.slack(g, edge: edge) == 0 {
                    t.setNode(w, label: TreeNodeLabel())
                    try t.setEdge(v, w, label: TreeEdgeLabel())
                    if let wEdges = g.nodeEdges(w) { frames.append((w, wEdges, 0)) }
                }
            }
        }

        return t.nodeCount()
    }

    /// Finds the edge with minimum slack that crosses the tree boundary
    private static func findMinSlackEdge(_ t: Tree, _ g: DagreGraph) -> Edge? {
        var minSlack = Int.max
        var minEdge: Edge?

        for edge in g.edges() {
            let vInTree = t.hasNode(edge.v)
            let wInTree = t.hasNode(edge.w)

            // Edge must cross tree boundary (one end in tree, one out)
            if vInTree != wInTree {
                let slack = RankUtil.slack(g, edge: edge)
                if slack < minSlack {
                    minSlack = slack
                    minEdge = edge
                }
            }
        }

        return minEdge
    }

    /// Shifts ranks of all tree nodes by delta
    private static func shiftRanks(_ t: Tree, _ g: DagreGraph, delta: Int) {
        for v in t.nodes() {
            if let label = g.node(v) {
                label.rank += delta
            }
        }
    }
}
