// SPDX-License-Identifier: MIT
// SwiftDagre - A Swift port of @dagrejs/dagre
// DW: every `public`/`open` modifier in this file was removed (6), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).

import Foundation  // DW: was a conditional Darwin/Glibc import (#if canImport); one code path on every platform.

/// Longest path ranking algorithm
/// Assigns ranks by finding the longest path to each node from sources
///
/// This algorithm does not normalize layers because it will be used by other
/// algorithms in most cases. If using this algorithm directly, be sure to
/// run normalize at the end.
enum LongestPath {

    /// Assigns ranks using longest path algorithm
    /// Matches TypeScript longestPath in rank/util.js lines 31-59
    static func run(_ g: DagreGraph) {
        var visited = Set<String>()

        // DW: the same depth-first search with an explicit stack instead of recursion (plan D11): upstream recursed
        // once per node of the longest path, a stack overflow on a 512 KB thread for R8's 500-node chain in a debug
        // build. `enter` is upstream's `dfs` up to its loop (a missing node gives 0, a visited one its rank so far);
        // a frame's minimum is updated with each successor's rank as upstream's loop did, and a node's rank is set
        // when its last successor is done, so the ranks are the same.
        var frames: [(label: DagreNodeLabel, edges: [Edge], next: Int, minSuccRank: Int)] = []
        func enter(_ v: String) -> Int? {
            guard let label = g.node(v) else { return 0 }
            if visited.contains(v) { return label.rank }
            visited.insert(v)
            frames.append((label, g.outEdges(v) ?? [], 0, Int.max))
            return nil
        }
        func take(_ succRank: Int, via edge: Edge, into f: Int) {
            let minlen = g.edge(edge.id)?.minlen ?? 1
            frames[f].minSuccRank = min(frames[f].minSuccRank, succRank - minlen)
        }

        // Process only from source nodes (TypeScript line 58: g.sources().forEach(dfs))
        // Sources are nodes with no incoming edges
        for v in g.sources() {
            guard enter(v) == nil else { continue }
            while let top = frames.indices.last {
                if frames[top].next < frames[top].edges.count {
                    let edge = frames[top].edges[frames[top].next]
                    frames[top].next += 1
                    if let rank = enter(edge.w) { take(rank, via: edge, into: top) }
                } else {
                    // If no successors, this is a sink - use rank 0
                    // Otherwise, use minimum successor rank - minlen
                    let done = frames.removeLast()
                    let rank = done.minSuccRank == Int.max ? 0 : done.minSuccRank
                    done.label.rank = rank
                    if let parent = frames.indices.last {
                        take(rank, via: frames[parent].edges[frames[parent].next - 1], into: parent)
                    }
                }
            }
        }

        // NOTE: TypeScript's longestPath does NOT normalize ranks
        // normalization is done elsewhere if needed
    }
}

// MARK: - Rank Utilities

/// Utilities for rank calculations
enum RankUtil {

    /// Calculates the slack for an edge (how much longer it is than its minlen)
    /// slack = rank(w) - rank(v) - minlen
    static func slack(_ g: DagreGraph, edge: Edge) -> Int {
        guard let vLabel = g.node(edge.v),
              let wLabel = g.node(edge.w),
              let edgeLabel = g.edge(edge.id) else {
            return 0
        }

        return wLabel.rank - vLabel.rank - edgeLabel.minlen
    }

    /// Returns true if the edge is tight (slack = 0)
    static func isTight(_ g: DagreGraph, edge: Edge) -> Bool {
        slack(g, edge: edge) == 0
    }

    /// Finds all tight edges in the graph
    static func tightEdges(_ g: DagreGraph) -> [Edge] {
        g.edges().filter { isTight(g, edge: $0) }
    }
}
