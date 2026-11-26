// SPDX-License-Identifier: MIT
// SwiftDagre - A Swift port of @dagrejs/dagre
// DW: every `public`/`open` modifier in this file was removed (2), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).

/// Assigns initial ordering via DFS traversal
enum InitOrder {

    /// Assigns an initial order value for each node by performing a DFS search
    /// starting from nodes in the first rank.
    ///
    /// Nodes are assigned an order in their rank as they are first visited.
    /// From Gansner, et al., "A Technique for Drawing Directed Graphs."
    ///
    /// Returns a layering matrix with an array per layer, each layer sorted by
    /// the order of its nodes.
    static func run(_ g: DagreGraph) -> [[String]] {
        var visited = Set<String>()

        // Get simple nodes (non-compound) sorted by rank
        let simpleNodes = g.nodes().filter { g.isLeaf($0) }

        guard let maxRank = simpleNodes.compactMap({ g.node($0)?.rank }).max() else {
            return []
        }

        // Initialize layers
        var layers: [[String]] = Array(repeating: [], count: maxRank + 1)

        // DW: the same depth-first visit with an explicit stack instead of recursion (plan D11): upstream recursed once
        // per node of the longest path, which overflowed a 512 KB thread stack for R8's 500-node chain in a debug
        // build. Each node is entered (marked, added to its layer, its successors read) exactly when upstream's
        // `dfs(v)` would have entered it, so the layers are the same.
        func dfs(_ start: String) {
            guard !visited.contains(start) else { return }
            var stack: [(successors: [String], next: Int)] = []
            func enter(_ v: String) {
                visited.insert(v)
                if let node = g.node(v) {
                    let rank = node.rank
                    if rank >= 0 && rank < layers.count {
                        layers[rank].append(v)
                    }
                }
                stack.append((g.successors(v) ?? [], 0))
            }
            enter(start)
            while let top = stack.indices.last {
                if stack[top].next < stack[top].successors.count {
                    let w = stack[top].successors[stack[top].next]
                    stack[top].next += 1
                    if !visited.contains(w) { enter(w) }
                } else {
                    stack.removeLast()
                }
            }
        }

        // Sort nodes by rank and process via DFS
        let orderedVs = simpleNodes.sorted { (a, b) in
            (g.node(a)?.rank ?? 0) < (g.node(b)?.rank ?? 0)
        }

        for v in orderedVs {
            dfs(v)
        }

        return layers
    }
}
