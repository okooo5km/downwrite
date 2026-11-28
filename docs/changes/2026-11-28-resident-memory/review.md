---
type: review
id: 2026-11-28-resident-memory
plan: ./plan.md
reviewed: 2026-11-28
base: main (c3cd48f)
head: 72f927a (code); a12ae3d and this file are documents only
branch: claude/resident-memory
---

# Review: resident memory of a document with many tables

## Summary

A document with many tables now costs about 23 MB less while it is open: table grids far from the screen hold no cell
views. Scrolling, resizing, moving, opening and typing measure the same as before or better. The second large item
found, a 12.9 MB surface behind the `[TOC]` card, is identified but not removed. The contents sidebar was measured and
closed without a change; the everyday-operation stalls are measured and listed, and their fixes are the next change.

How it was reviewed: implementation by Opus and Fable subagents, measurement by Sonnet subagents, every commit's source
diff read by the dispatching session, which sent work back twice on its own measurements (below). No Todoist card: the
tooling was not available in these sessions.

## Before and after

Release builds from copies with their own bundle IDs, 120 Hz display, 940×740 pt window, `bench.md` (1,787 lines, 25
tables with 1,060 cells, 6 Mermaid, 6 CSV, 15 `$$` blocks, `[TOC]`), synthesised input, a display link logging every
tick, runs interleaved before/after, load under 4 and nobody at the machine. *Before* is `c3cd48f`, *after* is
`72f927a`, same tools and same hour.

### Memory (12 s after launch, no input; `footprint` / `vmmap` / `heap`)

| | before | after |
|---|---|---|
| bench.md, physical footprint | 126.3, 127.5 MB | 103.1, 103.6 MB |
| bench.md, Malloc Small dirty | 67, 68 MB | 44, 44 MB |
| bench.md, live `TableCellView` (and text systems) | 1,060 | 1 (the measurer) |
| bench.md, IOSurface | 33 MB | 33 MB |
| bench.md after scrolling to the end and back (one run each, at `bfcb5bd`) | 179.9 MB, 1,060 cells | 153.9 MB, 117 cells |
| plain.md, physical footprint (at `cb13e98`) | 84.2–84.4 MB | 83.8–84.1 MB |

The plan's target was bench.md at most plain.md + 25 MB: it is plain + about 19 MB. The stricter target (plain + 15 MB)
depended on removing the extra surface, which was not done.

### Frames

| action | before | after | perf-pass review |
|---|---|---|---|
| scroll 2,400 pt/s, 3 runs: fps | 119.5–119.7 | 118.2–119.5 | 119.5 |
| scroll: worst frame | 17.0–17.9 ms | 17.4–18.1 ms | |
| scroll: share of intervals over 12.5 ms | 0.4–0.6 % | 0.5–0.6 % | |
| corner resize, view in the middle, 3 runs: fps | 102.0–102.5 | 103.0–103.3 | 103 |
| resize, middle: worst frame | 136, 150, 177 ms | 142, 143, 169 ms | |
| resize, middle: sum of intervals over 40 ms | 1,070–1,088 ms | 905–1,059 ms | |
| corner resize, view at top, 2 runs: fps | 118.9–119.0 | 119.0–119.3 | 119 |
| title-bar move, 2 runs: fps over all ticks | 119.9–120.0 | 119.9 | 101–104 (counted differently) |

The move figure in the perf-pass review counted only the ticks on which the app saw the window frame change; counted
that way these runs give 90–94 fps before and 90–96 after (noisy, overlapping). The slow frames of the resize in the
middle are one cluster at the narrowest width, in both builds; it is not part of this change.

### Opening and typing (at `bfcb5bd`, load 1.6–2.2)

| | before | after | perf-pass review |
|---|---|---|---|
| open bench.md to first screen, 3 runs | 0.57–0.58 s | 0.42–0.47 s | 0.62–0.72 s |
| longest gap after the first display tick | 475–502 ms | 467–470 ms | |
| CPU to idle | 0.67–0.68 s | 0.51–0.54 s | |
| typing, main-thread busy per key (`sample`, 300 keys) | 8.9 ms | 8.4 ms | 6.1 ms (another paragraph and method) |
| typing, process CPU per key | 11.15 + 0.92 ms | 11.26 + 0.89 ms | |

Opening and typing were not measured again at `72f927a`: the commit after `bfcb5bd` touches only how a sleeping grid is
measured at a new width and how a cell's accessibility names are produced.

## What changed

1. `cb13e98` Grids far from the screen sleep: no cell views, sizes through one shared measuring cell, a bounded pool of
   reused cell views, a screen's height of hysteresis, everything awake with VoiceOver on or under the keyboard.
2. `bfcb5bd` Waking is paced: only a grid on screen or within 100 pt wakes inside a scroll step; one that is only near
   is prepared 6 cells per 1/120 s and attached when ready; cells given back are reset the same way.
3. `72f927a` A width step on a sleeping grid analyses and styles nothing: each sleeping cell keeps its last layout
   (about 48 bytes; a styled text only for a cell that wrapped). Accessibility identifier and label of a cell are
   computed from its position instead of stored through AppKit's setters.

## Findings during the review (sent back)

- **Scroll regression after 1.** The first A/B showed worst frames of 25–42 ms and 4–13 intervals over 17 ms against 17
  ms and 0–1. An in-process probe put a wake at 0.22–0.26 ms a cell (6–20 ms a table) and a sleep at about as much,
  both inside the scroll step. Fixed by 2.
- **Resize regression after 2.** Worst frame 216/275 ms against 150/176 ms with the view in the middle. Sampling put
  the whole difference in `TableGridView.relayout`: a sleeping grid analysed and styled every cell at every width step
  (399 ms against 170 ms in `TableOverlay.reposition`). Fixed by 3.
- **A false alarm.** A longer stall after the first tick on opening (664–687 ms against 519–525 ms) was measured at
  load 8–10; at load under 2.2 it is not there (table above).
- **Accessibility setters.** A third of a paced step was `NSAccessibilitySetObjectValueForAttribute`; the cost is per
  call whatever the value (0.021 ms), so the names are computed on demand now.
- **A slip an existing test caught.** A cell view waiting to be reset was back on AppKit's every-view frame watch;
  `GridAttachmentTests.testTableCellsDoNotWatchEveryViewsFrame` failed (4.31 against 4) and `recycle` takes it off.
- **A crash in a new test under a mutation** (indexing a grid with no cells after its assertions had failed); the test
  returns before that read. No crash on unmutated code, in tests or in any of the real-app runs.

## Tests

New: `GridSleepTests` (21 tests), `GridWarmTests` (5). Mutations were run and seen to fail for each guard; the lists and
the two that first survived are in `plan.md` (*Mutations run*, A1, A1b, A1c). One still survives: an empty cell taking
the previous cell's styled text for its height, which the minimum line height hides.

Full `swift test` at `72f927a`: Core 1,220 tests, 0 failures; Diagrams green; app 864 tests, 7 skipped, 6 assertion
failures in 5 tests, all known on this machine and unrelated (`DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`,
two `ImageDrop` and two `ImagePaste` tests: the undo menu name is localised here). No crash.

Real app, by hand through synthesised input at `bfcb5bd`: after scrolling a 31-table document to the end and back, a
body cell of the first table took focus, ⌘A selected the cell, typing, Tab and typing wrote the two cells, save wrote
them to the file, twelve undos and a save gave the original file back, and the context menu was the table menu.

## Not reached, not done, not sure

- **The `[TOC]` card's surface (A2).** 12.9 MB of IOSurface while the card is near the screen (removing the `[TOC]` line
  takes it away: 33.5 → 19.9 MB). The card's layer is 720×1,756 pt and Core Animation gives its visible part a drawable
  at 8 bytes a pixel. Setting the layer's contents format changed nothing and was reverted. Shrinking it means a card
  in pieces or drawn by the text view: a design change, not made here. The same card's `draw` is also the largest
  drawing cost of ours while scrolling (60–89 ms of a 12.7 s drive, before and after).
- **Heap fragmentation and the unattributed heap** from the attribution (about 11 MB and 5 MB): not looked into.
- **The 215 MB peak at opening** (about 193 MB now): out of scope, cause unknown.
- A table added or removed above re-measures every later sleeping grid, and a theme change re-measures all of them
  (through the measurer, once).
- A wrapped cell of a sleeping grid is still laid out through the measurer at every width step (about three times an
  awake cell's cost in the probe), so a document whose sleeping tables are mostly wrapped gains less than bench.md.
- Attaching a prepared grid is one step, not split: a table of some hundreds of cells could still cost a frame.
- A deferred wake that changes a grid's height reports once through `attach`; no test can make asleep and awake sizes
  differ to drive it.
- Grids near the screen but not on it now arrive a few frames after opening. The screenshots meant to show the first
  screen 1 s and 3 s after launch were covered by other windows; the second table of a table-only document was drawn
  with all its cells at both times, the first was not seen.
- One scroll frame of 41.9 ms at `bfcb5bd` did not reproduce in eight later runs and is unexplained.
- Memory after a full scroll is one run each.
- Seen and left for the next change: `DWLayoutManager.drawFoldControls` is 385–495 ms of a sampled resize in the
  middle, the same before and after.

## Contents sidebar and everyday operations

`sidebar.md`: toggling the sidebar holds a median of 8.33 ms; the maintainer closed the item on that measurement.
`operations.md`: the longest main-thread block of each everyday operation. Fixing those at or over 70 ms is the next
change, with its own plan after the common cause has been sampled.
