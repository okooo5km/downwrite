# dagre-swift (vendored)

| | |
| --- | --- |
| Origin | https://github.com/lukilabs/dagre-swift |
| Tag | `0.1.0` |
| Commit | `92efb78b73a8b665ee74bacfb0f1f5b17bbe1b38` |
| Licence | MIT, © 2026 Luki Labs (`LICENSE`, identical to `ThirdParty/dagre-swift-LICENSE.txt`) |
| Vendored | 2026-11-26 |

A Swift port of dagre-js, used by `Sources/DownwriteDiagrams/ElkToDagre.swift` to lay out flowchart, state, class and
ER diagrams. After vendoring, the code is ours: no sync script. Every local change is marked with a `// DW:` comment;
`grep -rn "// DW:" .` lists them.

## What was copied

- `Sources/SwiftDagre/` in full (27 files), keeping its subfolders (`Acyclic/`, `Graph/`, `Layout/`, `Nesting/`,
  `Normalize/`, `Order/`, `Position/`, `Rank/`, `Util/`) and file names.
- `LICENSE`, verbatim.

## What was left out

`Package.swift`, `README.md`, `Tests/SwiftDagreTests/` (7 files), `.github/`, `.gitignore`. None of upstream's
`Package.swift`, scripts or tests was run.

## Local changes

1. **No process-global state, no locks** (`os_unfair_lock` does not exist on Linux; R2). `GraphUtil._nodeIdCounter`
   and `Acyclic.reverseIdCounter` were static counters behind ten `os_unfair_lock` uses, so dummy-node and
   reversed-edge names depended on how many layouts had run before in the process. They are now two stored
   properties of the graph, `Graph.dwNextNodeId` and `Graph.dwNextReverseId`; `GraphUtil.uniqueId(_:in:)` and
   `Acyclic.uniqueReverseId(in:)` take the graph (their five call sites in `GraphUtil.swift`, `Layout.swift` and
   `Acyclic.swift` pass it). `Layout` builds a fresh layout graph per run, so a layout's names are the ones a fresh
   process gave upstream. `GraphUtil.resetIdCounter()` (used only by upstream's tests) was removed.
2. **One code path on every platform.** The `#if canImport(Darwin) import Darwin #elseif canImport(Glibc) import Glibc
   #endif` blocks in `Order.swift`, `Normalize.swift`, `LongestPath.swift`, `NestingGraph.swift` and `Acyclic.swift`
   became `import Foundation`; the one in `GraphUtil.swift`, which already imported Foundation, was removed.
   `Labels.swift`: the `#if canImport(CoreGraphics)` import and the two blocks it guarded
   (`DagreNodeLabel.init(size: CGSize)`, `DagreEdgeLabel.Point.init(_: CGPoint)` and `.cgPoint`) were removed.
3. **`GraphUtil.removeEmptyRanks` ignores compound nodes** instead of returning early for any compound graph.
   Upstream reproduced dagre-js's NaN quirk (a compound node has no rank there, so `Math.min` gives NaN and the pass
   does nothing); with nested subgraphs that left about ten empty ranks per edge (470 pt gaps in the probe).
4. **Fixed output order (R2).**
   - `BrandesKopf.findSmallestWidthAlignment` walks the four alignments as `ul, ur, dl, dr` (dagre-js's order), not
     in `Dictionary` order: on a width tie, which is common, the chosen alignment differed between launches.
   - `SortSubgraph.resolveConflicts` builds its source list from the entries in their own order instead of from
     `mappedEntries.values` (`Dictionary` order), which decided the merge order and so the node order. The entries'
     order is what dagre-js's object iteration gives, except for integer-like ids, which JavaScript visits first.
5. **Order-independent iterations, left as they are** with a `// DW: order-independent because …` comment:
   `Position.run` (`for (v, x) in xs`, one write per node), `BrandesKopf.horizontalCompaction` (`align.keys`,
   copies from a root whose own value is not changed), `findSmallestWidthAlignment` (`for (v, x) in xs`, min/max),
   `alignCoordinates` (`values.min()/max()`), `balance` (`ul.keys`, one write per node; the four values are sorted
   before the median), `SortSubgraph` (`borderLeftDict.keys.max()`), `Layout.removeBorderNodes`
   (`borderLeft.keys.max()`), `NestingGraph.run` (`depths.values.max()`). The graph itself (`Graph.swift`) keeps
   node and edge insertion order, and `children(_:)` returns children in node insertion order.
6. **Access control.** Every `public` and `open` modifier was removed (each file says so, with the count, in its
   first `// DW:` line), so every declaration is `internal` to `DownwriteDiagrams`. Names such as `Graph`, `Edge`,
   `EdgeId`, `GraphOptions`, `LayoutOptions`, `Order`, `Rank`, `Position` and the free function `layout` would
   otherwise be visible to every module that imports this one. Nothing was renamed. To compare a file with upstream,
   delete the `public `/`open ` modifiers from the upstream copy first (see the BeautifulMermaid `VENDORED.md`).

Step 3 (the adapter's routing, plan D2) changed nothing here: dagre places nodes and reserves label room; the
routing, container spacing and direction overrides are in `DagreRouting.swift` and `DagreWorld.swift` beside it.

7. **No recursion along the longest path (plan D11, step 5).** Seven depth-first searches became loops over an
   explicit stack, each entering and leaving nodes, reading neighbour lists and testing conditions when upstream's
   recursion did (the goldens are byte-identical): `InitOrder.run`, `Acyclic.dfsFAS`, `LongestPath.run`,
   `FeasibleTree.tightTree`, and `NetworkSimplex.initLowLimValues`, `postorder`, `preorder`. R8's 500-node chain needed
   about 704 KB of stack in a debug build before and about 64 KB after (release: about 48 KB). Still recursive, not
   reached by a chain: `AddBorderSegments.dfs`, `NestingGraph.dfs`, `ParentDummyChains` (deeply nested subgraphs:
   490 levels need about 3 MB in a debug build, which is why `NativeMermaid.renderThreadStackSize` is 8 MB).
8. **Removal without a scan (step 5).** `Graph.removeEdgeById` and `removeNode` took the id out of `_edgeOrder` /
   `_nodeOrder` with a scan of every edge or node, per removal (the dummy chains' undo removes thousands). Removed ids
   are now tombstones, compacted before the node list is next read, when an id is added again, or (edges) when half
   the list is removed; `edges()` and `nodes()` return what upstream's lists held, in the same order.
9. **Children and re-added edges without a scan (step 6).** `Graph.children(_:)` filtered every node for every call
   (a third of a 500-node chain's layout); a set smaller than a quarter of the graph is now sorted by each node's
   insertion number (`_nodeSeq`, the same order as `_nodeOrder`, a node added again going to the end), and a larger
   one still filters. An edge added again after its removal (Normalize's undo does it for every long edge) scanned
   `_edgeOrder` to take out its old place; each entry now carries the insertion number it was added with and is live
   only while `_edgeSeq` holds that number, so the old place is simply stale (compacted when half the list is), and
   the step-5 edge tombstones are gone. `edges()`, `nodes()` and `children(_:)` return what upstream's did, in the
   same order (the goldens are byte-identical).
10. **Reviewed, unchanged:** the force unwraps in `SortSubgraph` (after nil tests), `Graph.children` (after
   `v == nil`), `GraphUtil` (dictionary entries set just before), `BrandesKopf` (after `w != nil`), `ParentDummyChains`
   (postorder numbers exist for every node) and `Normalize` (the dummy node just added) hold by construction, not by
   the input; the median indices in `BrandesKopf` come from counts.
