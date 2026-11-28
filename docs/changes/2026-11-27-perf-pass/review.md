---
type: review
id: 2026-11-27-perf-pass
plan: ./plan.md
reviewed: 2026-11-28
base: main (b343f31)
head: 96883f2 (stable point; the keystroke work of stage 7 comes after it on claude/perf-pass-939d5f)
branch: claude/perf-pass-stable-939d5f
---

# Review: performance pass (stages 1 to 6)

## Summary

Resizing, moving and scrolling a window with a long mixed document now keep up with a 120 Hz display; opening is three
times faster; a keystroke costs a little over half of what it did; a closed document gives its objects back. One crash
on `main` was found and fixed on the way. Three targets are missed and are listed under *Not reached*.

How it was reviewed: implementation by Opus subagents, measurement by Sonnet subagents, every commit's diff read and
every number checked by the dispatching session, which also sent work back (findings below). No Todoist card: the
tooling was not available in these sessions.

## Before and after

Release builds, 120 Hz display (budget 8.33 ms), 1100×800 window, real synthesised mouse and scroll input, a display
link on the main run loop recording every tick, 3 runs per cell. *Before* is `ec42e1f` (`main` plus the crash fix,
because `main` itself crashes on opening documents with formulas), measured with the same tools, drive points and day
as *after*. `bench.md` is 1,787 lines (25 tables, 30 code blocks, 15 `$$` blocks, 6 Mermaid, 6 CSV, `[TOC]`).

### Frames (frames dropped in a 6 s drive, effective fps)

| document | action | before | after (96883f2) |
|---|---|---|---|
| bench | corner resize, view at top | 919–941 dropped, 6.1 fps | 15–18, 119 fps |
| bench | corner resize, view in the middle | 858–878, 14.1 fps | 129–144, 103 fps |
| bench | right-edge resize, top | 917–939, 6.1 fps | 239–326, 103–109 fps (measured at bfd0bf4, before the last fix; not re-measured) |
| bench | title-bar move, top | 106–117, 44 fps | 22–34, 101–104 fps |
| bench | scroll, 2,400 pt/s down and up | 987–1019, 38.8 fps | 5–8, 119.5 fps |
| bench-tables | corner resize, top | 908–947, 5.7 fps | 58–61, 113 fps |
| bench-tables | scroll | 967–986, 41.3 fps | 17–34, 117.7 fps (bfd0bf4) |
| plain (2,002 lines of prose) | corner resize / move / scroll | 119.9 / 105.7 / 119.7 fps | 120.0 / 106.7 / 119.6 fps (bfd0bf4) |

A title-bar move runs at about 105 fps for plain prose too, before and after: that is the cadence of the drag, not the
document.

### Other numbers

| measure | before | after | target | |
|---|---|---|---|---|
| keystroke, bench.md, thread CPU | 41.7–43.5 ms | 23.3–24.4 ms (load 2.9–3.1) | ≤ 25 ms | met |
| key inside a code block, extra layout | 29 ms | 0.00 ms | ≤ 3 ms | met |
| open bench.md: first screen | 1.85 s | 0.62 s median (0.61, 0.62, 0.96) | ≤ 0.8 s | met |
| open bench.md: CPU to idle | 2.83 s | 0.72–0.80 s | | |
| longest main-thread block after first screen | 44.7 ms (max 854) | 38.8 ms (max 49) | ≤ 100 ms | met |
| footprint, no document / plain / bench | 36.8 / 79.1 / 144.4 MB | 36.5 / 86.7 / 127.0 MB | bench ≤ 115 MB | missed by 12 MB |
| objects alive after closing bench.md | 1,060 cells, 25 grids, 21 cards | none; 0 leaks | | |
| footprint after closing bench.md | 90.3 MB | 74.8 MB | within 15 MB of before opening (36.5) | missed |
| app bundle / binary | 12,948 KB / 10.27 MB | 13,260 KB / 10.58 MB | | |

## What was wrong, and what changed

| # | Cause (measured) | Change | Commit |
|---|---|---|---|
| 0 | `main` crashed on opening a document with many formulas: SwiftMath's font cache was not safe under the concurrent typesetting we do (20 crash reports in one night of measuring). | One lock around the whole font lookup; three more races of the same kind (patch P6). | ec42e1f |
| 1 | Every width step, each overlay asked for layout up to its last card, so each frame laid out the whole document. | During a live resize only cards within a screen of the visible rect are placed; the rest are parked and placed when it ends. | e2e6ffc, df227e8 |
| 2 | A card whose room changed restyled every card line in ONE edit; TextKit then regenerated nearly all glyphs (a 1–4 s freeze). | One edit per line whose room really changed. | 8ae81f3 |
| 3 | The text container's width was set twice per step, and even an equal width threw the layout away; odd window widths gave a 719 pt column. | The container no longer tracks the view; `updateInsets` sets its width once, only when it changes. | 52b6158 |
| 4 | 1,100 table-cell views in the window: AppKit walks every view on each resize, move and scroll step. | Grids further than a screen from the visible rect leave the view hierarchy and come back on scroll or focus. | 4c32a09 |
| 5 | Every key restyled the whole document to find nothing to write (16 ms). | `StyleChange` (Core) proves which lines an edit can change; only those are styled; anything not proven restyles everything. | 31055e0, 581c2b5 |
| 6 | A typed character got the body look, was restyled in a second edit, and that left the layout below to be redone (29 ms). | Typing attributes take the look of the caret's line. | 38c11a0 |
| 7 | Column conversion walked each line from its start; six substring searches per table cell. | ASCII lines convert directly; one scan per cell. | 10a2f7c |
| 8 | Opening laid out the whole document and drew every grid and card before the first screen (a 440 MB peak). | Until the first full layout only near cards are placed; cards are in the view hierarchy only near the screen; grids are measured for the expected column before there is a window. | e62b02b, b096668 |
| 9 | A closed document kept every grid, cell and card alive (views still in a window at close; cell text systems never in one). | `windowWillClose` strips them; observers and the file timer are cleaned up. | bcb41ed |
| 10 | Regression from #8, found by the final measurement: a text view whose superview is not a clip view observes EVERY view's frame changes (private AppKit), so all 1,100 cells were called on each one (82 fps instead of 119). | Each cell is removed from that observation right after it is added to its grid. | 9ad165f |

Stage 2 of the plan (non-contiguous layout during a live resize) was tried and not kept: see plan.md, Deviations.

## Findings of the review

| # | Severity | Finding | Status |
|---|---|---|---|
| 1 | Important | After a live resize ended, a reposition that returned early (stale analysis) left cards invisible. | fixed, df227e8, guard mutation-checked |
| 2 | Important | Stage 1 introduced a 1–4 s freeze at the turnaround of a resize in the middle of the document. | fixed, 8ae81f3 |
| 3 | Important | Stage 5 regressed live resize and move (119 → 82–99 fps); found only by re-measuring every stage's build. | fixed, 9ad165f |
| 4 | Important | While waiting for the first full layout, a scroll did not place the cards it brought near; the wait had no upper bound. | fixed, b096668 |
| 5 | Important | Far grids out of the view hierarchy are out of the accessibility tree. | fixed: with VoiceOver on every grid and card stays attached, 8e9d524 |
| 6 | Nit | The mutation "drop code blocks from the comparison" survived. | fixed: the deciding case added; every compare says what covers it, 581c2b5 |
| 7 | Nit | The self-test looked for cards among the text view's subviews. | fixed, 96883f2 |
| 8 | Important | The measuring tools ignored exit status, so 20 crashes went unreported for a night. | fixed in the tools; lesson in CLAUDE.md |

## Behaviour changes to know about

- Table grids and diagram, math and TOC cards are in the view hierarchy only near the visible area (HTML cards always).
  Code that walks `subviews` to find them is wrong now: ask the overlays.
- With VoiceOver on, every grid and card stays attached, so resizing a document with many tables costs what it did before.
- During a live resize, and until the first full layout after opening (5 s at most), cards far below the screen are not
  placed yet; scrolling places what comes near.
- While a parked grid is invisible during a drag it is still hit-testable and in the accessibility tree.

## Not reached, and open questions

- **Resize with the view in the middle** still drops 129–144 frames in 6 s (103 fps): single re-wrap hitches of about
  0.2 s when the window is narrower than 780 pt and every step re-wraps the whole document above the screen.
- **Footprint with bench.md open** is 127 MB against a target of 115 MB; after closing it is 74.8 MB, not within 15 MB
  of the 36.5 MB before opening. No editor object is alive and there are no leaks: what stays is dirty allocator pages.
- **A transient of about +116 MB for about 1.1 s when a document window comes on screen** (plain prose too). It is not
  from this pass: 6 of 8 launches at `ec42e1f` show it and 7 of 8 at `96883f2`, same size and timing in every build.
  The app's CPU is nearly idle during it, with CoreAnimation backing-store frames in the sample, so it looks like window
  or layer backing store during the open animation; what exactly allocates it is not determined.
- **Keystroke** is 23–24 ms, almost all of it the whole-document analysis (19–21 ms). Stage 7 (after this stable point)
  makes the analysis incremental.
- **Right-edge resize, bench-tables scroll and the plain controls** were last measured at bfd0bf4, before 9ad165f.

## Tests

- `scripts/ci-local.sh --no-e2e` at the stable point (96883f2 plus this file, 2026-11-28 03:2x, load 0.8–2.2): build
  clean; Core 1,193 tests green; the app target fails 6 tests, so the script reports `FAILED -> tests`. Five are the known
  environment failures on this Mac (`DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`; four ImageDrop/ImagePaste
  flow tests that compare English menu titles on a Chinese system). The sixth is
  `ImageIntakeTests.testWritersRacingForTheSameNameAllGetTheirOwnFile` (two of eight concurrent writers got
  `assetsIsNotAFolder`): a race in creating the `assets` folder, in code and a test this change does not touch
  (`ImageIntake.swift`, `ImageInsertion.swift` and the test are identical to `main`); run alone 8 times afterwards it
  passed 8 times, and it had passed in the run at bfd0bf4. A pre-existing intermittent failure, not a regression of this
  change, and a real (rare) product race worth its own fix.
- Real-app self-test, back to back on an untouched desktop: `ec42e1f` 373 pass / 8 fail; `9ad165f` 369 / 9, the one extra
  being finding 7. The 8 shared failures need SwiftUI's focused scene (⌘/, Keep on Top, fold commands) and include a
  source-view typing check that fails identically at the baseline. Two groups (checkbox click ×2, image paste ×8) failed
  in one of three runs with the same product code; not explained.
- A self-test crash on 2026-11-28 00:09 was read from its report: a signed overflow at `SelfTestFold.swift:119`,
  `offset("Review") + 3` with `offset` returning `NSNotFound`. Self-test code, not product code; why the editor text
  lacked "Review" in that run (23 failures before it, the desktop in use) is not determined. The guard is owed.
- One test had hung once in XCTest's memory checker while the screen was locked; run alone at `ec42e1f` and at HEAD it
  fails the same way in under a second and does not hang.

## Shortest way to see it

Open `bench.md` (from `make-bench-doc.py` in this folder) in a release build, window about 1100×800. Drag the
bottom-right corner in and out for a few seconds; scroll to the middle and do it again; drag the window around by its
title bar; scroll fast through the tables. The same file in the previous release shows the difference.

## Follow-ups proposed (not in this change)

- Draw diagram, math, CSV and TOC cards directly in the text view's drawing pass, as checkboxes and callout icons are:
  no views, no backing stores, no reposition pass. Tables drawn the same way until they are edited.
- Find what allocates the transient on window open.
- Guard `offset(_:)` in the self-test against `NSNotFound`.
- `ImageIntake.prepare`: concurrent writers can race on creating the `assets` folder (`assetsIsNotAFolder`).

---

# Review addendum: stage 7, a keystroke proportional to the edit (2026-11-28)

Branch `claude/perf-pass-939d5f` on top of `main` 3a80d3f. Not merged. The `incrementalAnalysis` switch is OFF by default.

## What it is

A key used to analyse the whole document (two cmark parses, the formula finder twice, the walk: 19–21 ms on 1,788 lines).
`IncrementalAnalysis` (Core) analyses a window around the edit, cut at clean top-level block boundaries with a guard block
on each side and a sentinel line, and stitches it between the records before (kept) and after (moved through the edit,
`Relocatable`). The result must equal `MarkdownAnalyzer.analyze` of the new text, array for array; anything not proven
runs the full analysis. When typing pauses (0.3 s) one full analysis runs off the main thread and is compared with what the
editor shows; a difference is adopted through the ordinary diffed restyle, counted and logged by field name only.

## Numbers (release test build, thread CPU per key, switch ON, load 1.3–2.0)

| lines | 453 | 911 | 1,788 | 3,041 |
|---|---|---|---|---|
| per key | 1.83 ms | 2.18 ms | 2.48 ms | 2.65 ms |

With the switch OFF: 23–24 ms at 1,788 lines. Target ≤ 3 ms: met. Target "under 1.3× from 453 to 1,800 lines": not met
(1.45× to 3,041). What still grows is measured: the highlight line table rebuilt per key (+0.25 ms), `StyleChange`
(+0.16 ms), AppKit's display invalidation (+0.25 ms). Glyph generation does not grow.

These are in-process numbers from a test window, which has no SwiftUI around the editor. The real app was measured
afterwards (see *The real app* below) and told a different story.

## The gate

Two runs of 500,000 chained random edits (seeds 15 and 16) over 14 corpora and 7 generated document kinds, uniform,
biased, window-edge and typing edits: 0 mismatches in both; 58 % of edits took the window; typing in `bench.md` 89.7 % and
90.1 %, in long prose 93 %. Largest refusals: a link reference definition anywhere in the document (111,000 of 500,000),
a footnote definition in the window (36,000), formulas that did not settle (17,000).

Checks switched off one at a time, 200,000 focused edits each: `mathConvergence` 11 mismatches (necessary; pinned by two
edit chains, not reproducible from a fresh state); `guards` and `cutDashEquals` 0 (kept as defence in depth, said so in
the code); `footnoteWindow` and `refWindow` reached the window in only 0.1–0.2 % of edits, so those runs prove nothing.

## Found on the way (each its own commit; they change behaviour with the switch off too)

| Commit | What was wrong |
|---|---|
| 4b4b939 | `a\n:---\nb` read `b` as a table row only when the document had no `|` anywhere else; now text in both cases (the DW-025 rule). |
| efd5a53 | Text right above a table's header row was styled near the top of the document (the word "line" of a title drawn as code because of a table two paragraphs down), and its footnote references, emoji, sup/sub and formulas were missed; such a table now starts at its header row. |
| 9023d3b | An emoji's fallback font depended on the text above it (a small 🎉 in a heading). |
| 48bcd5c | A change that only renormalises the text (é as e + U+0301) did not reach the document binding, and a reload differing only so was not applied. |
| 5a4d7b3 | The self-test trapped on `NSNotFound + 3`. |

## Findings of the review

| # | Severity | Finding | Status |
|---|---|---|---|
| 1 | Important | The first version left 2 mismatches in 200,000 edits (a paragraph cmark-gfm splits off above a table header has no position). | fixed at the root, efd5a53 |
| 2 | Important | A behaviour change (table tails) was folded into a performance commit. | split out, 4b4b939, with the before/after document and an export parity test |
| 3 | Important | Windows in documents with link reference definitions (asked for by the reviewer) failed its gate twice: 8 and 9 mismatches, then broken rate guards. | reverted, 79c34ae; cases kept for a later attempt |
| 4 | Important | A copy used for line styling returned a bridged mutable string: a document-sized copy per character read. | fixed, 30dfe4f |
| 5 | Nit | The binding fix was behind the performance switch. | made unconditional, 48bcd5c |
| 6 | Nit | The gate harness itself grew to 8 GB (worker threads never drained autorelease pools). | fixed, 46ab459; every long run now has an RSS watchdog |

## Open, stated plainly

- A document with any link reference definition (`[label]: url`) stays on the full analysis: 20+ ms per key at this size.
  The sound way is to take the definition set from cmark's own tree at the full analysis, not from a text scan.
- Soundness rests on the fuzz (evidence, not proof), the pinned cases, and the idle reconciliation. Two checks are not
  exercised by their focused runs.
- A debug test process reached 39 GB during development (an uncommitted design: whole-document attribute fixing through a
  Swift `NSTextStorage` subclass). Committed code uses that subclass only for restyles of at most 16,384 characters; that
  this bounds memory in every case is argued, not proven.

## The real app (release, bench.md, 300 synthesised keys at 15 per second in a prose paragraph, 120 Hz, load 1.3–2.2)

The first real-app run showed that the in-process probes had missed the largest cost of a keystroke, on `main` and
independent of the switch: the status pill rebuilt `DocumentStats` (word and character counts of the whole document) in its
`body` on every key, about 14 ms on the main thread, and SwiftUI compared two document-long strings and ran the window's
scene body and `updateNSView` per key. Fixed in 90b56ad (the pill observes a model the editor feeds; the count runs 200 ms
after the last edit on a background queue, at once on open and reload) and fe685b7, 3113e06, c49d75e (the scene's input
is a `DocumentHandle` compared by which load of the document it is, never by its text, so a key runs no SwiftUI body of
the window; a revert or reload is a new load).

| | switch ON, before | switch ON, after | switch OFF, before | switch OFF, after |
|---|---|---|---|---|
| main thread busy per key | 21.0 ms | 6.1 ms | 38.9 ms | 23.9 ms |
| process CPU per key | 29.5 ms | 11.4 ms | 44.9 ms | 28.8 ms |
| display-link interval, median | 11.2 ms | 8.33 ms | 20.3 ms | 8.34 ms |
| P95 / worst | 25.8 / 60 ms | 15.3 / 47 ms | 32.1 / 93 ms | 35.4 / 42 ms |
| intervals over 12.5 ms | 35 % | 11.2 % | 85 % | 36.8 % |

"Before" is 9cde14c (incremental analysis in, the pill and scene not yet fixed); for comparison `main` types like
"switch OFF, before". Targets for this step were 4 ms per key and under 5 % of intervals over 12.5 ms: not met (6.1 ms,
11.2 %). What is left per key with the switch on, from a 1 ms sample: Core Animation commit and display 2.1 ms, restyle
1.3 ms, incremental analysis 1.2 ms, insertion 0.9 ms, `DocumentGroup`'s own SwiftUI work 0.6 ms. One run was discarded
(the first launch after a rebuild: the keys never reached the document) and replaced.

User-visible: the word count in the pill now changes about 200 ms after typing stops, not on every key.

## Tests on the head (c49d75e)

- `scripts/ci-local.sh --no-e2e`: inside its limit; Core 1,220 and Diagrams 104 tests green; app 838 tests, 5 failing, all
  known environment failures on this Mac (`DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`, four ImageDrop/ImagePaste
  flow tests that compare English menu titles on a Chinese system). `ImageIntakeTests.testWritersRacing…` passes.
- The always-on oracle test took 285 s in a debug build and made `ci-local` time out; it is now 850 edits in 21 s, the
  8,000-edit version and the 500,000-edit gate are env-gated (`DW_FUZZ`).
- Real-app self-test on the measuring copy: saving and every external-change reload step pass; the 7 failures are the
  focused-scene steps that fail the same way on the base build.
- A correction recorded in plan.md: one agent's mutation script cut its output to 8 lines and reported two checks as
  uncovered that were covered; fixed, both re-checked. The earlier "18 of 22 compares survive alone" table (stage 4,
  another agent, another script) was not re-verified.
- The `>`-is-not-a-cut check: 500,000 biased edits without it found no difference; kept as defence in depth.

## Hand checks owed (automation cannot reach them)

- File ▸ Revert To ▸ Browse All Versions, and quitting with a document window open then relaunching (state restoration):
  both now go through `DocumentHandle`; the method they end in is exercised by the self-test, the UI is not.
- Type in a long document with the switch on (`defaults write com.derrickwheals.Downwrite incrementalAnalysis -bool true`,
  relaunch) and with it off.

## Recommendation

Merge with the switch OFF. The status pill and scene fixes, the four bug fixes above and the incremental restyle are active
either way. Turn the switch ON by default after the maintainer's hand test; with it on, a document that has any link
reference definition still pays the full analysis (about 20 ms per key at this size).

## Addendum, 2026-11-28: the switch is ON by default

The maintainer decided after the merge (main 024324c) to turn `incrementalAnalysis` on by default without a hand test first.
`EditorCoordinator.incrementalAnalysisDefault` now reads a missing key as true;
`defaults write com.derrickwheals.Downwrite incrementalAnalysis -bool false` turns it off. The whole suite was run with the
new default (the first run in which every app test takes the incremental path): 838 app tests, the 5 known environment
failures on this Mac and nothing else, after `ReconcileTests` were made to start from "no state yet" (two of them assumed
the switch was off when the editor was made). Still true with it on: a document with a link reference definition takes the
full analysis on every key. Not done: a real-app e2e run on this head.
