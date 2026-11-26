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
