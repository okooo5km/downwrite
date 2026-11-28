---
type: review
id: 2026-11-28-everyday-ops
plan: ./plan.md
reviewed: 2026-11-29
base: main (85cc24f)
head: 87363f0 (code); this file is a document only
branch: claude/everyday-ops
---

# Review: stalls of everyday operations

## Summary

Changing the appearance, the theme or the source view, pasting and undoing a paste now block the window for a half to a
third of the time they did. Three rows of the list are under 70 ms that were not (appearance, source view off, undo of a
paste); five are faster but still over it, each for the same reason, said below. A document with a `[TOC]` card costs
13 MB less while open. Folding, deleting, opening, typing and moving the window measure the same. The corner resize with
the view in the middle of a long document is NOT improved.

How it was reviewed: implementation by Fable subagents (Opus was at its weekly limit), tests and measurement by Sonnet
subagents, every commit's source diff read by the dispatching session. Per item only the tests guarding the changed
area and one targeted measurement were run (the maintainer's rule of 2026-11-28); the full suite and the full real-app
matrix were run once, at `ce53e7b`, and are the numbers below. No Todoist card: the tooling was not available.

## Before and after

Release builds from copies with their own bundle IDs, 120 Hz display, `bench.md` (1,787 lines, 25 tables with 1,060
cells, 6 Mermaid, 6 CSV, 15 `$$` blocks, `[TOC]`), view in the middle of the document, synthesised input, a display link
logging every tick, load under 4 and nobody at the machine. *Before* is `85cc24f`, *after* is `ce53e7b`, same tools,
same hour; the scroll was measured again at `87363f0`, which changes only where the diagram fonts are registered.

### Operations: longest block of the main thread, ms (median of 3, two launches each)

| operation | before | after | under 70 |
|---|---|---|---|
| appearance to dark / to light | 214–215 / 214 | 66 / 67–68 | yes (was not) |
| theme change / back | 44–48 / 44 | 23–26 / 24–26 | yes |
| source view on | 54–59 | 34–36 | yes |
| source view off | 182–184 | 76 | no, 6 over |
| undo of a 200-line paste | 107–108 | 65 | yes (was not) |
| paste 200 lines | 183–185 | 139 | no |
| font size 17 → 21 / back | 196–197 / 186–188 | 153–155 / 146–147 | no |
| line height 1.45 → 1.8 / back | 112 / 111 | 87–95 / 89–96 | no |
| column width 720 → 900 / back | 97–98 / 101–103 | 76–79 / 77–78 | no |
| undo of select-all + delete | 209–210 | 187–188 | no |
| select-all + delete | 14 | 14 | yes |
| fold all / unfold all | 64 / 45 | 64–65 / 45–46 | yes |
| fold / unfold one section | 42 / 54 | 42–44 / 54–55 | yes |

Why the rows over 70 stay there: Downwrite lays text out contiguously (DW-024, "typing never moves the view"), so any
change of line geometry lays out the text from the start of the document to the bottom of the view once, about
0.55 µs a character of that prefix. Font size, line height, column width, a paste and the return of the whole text
all change geometry; in the middle of bench.md that prefix alone is 55–90 ms, at the top of a document it is nothing.
Source view off is the same layout plus the restyle of every line. The one way round it that was tried (a
non-contiguous layout for the duration of a drag, E5b) made things worse and was dropped; it is not tried for these
rows either (plan, E5b and E6).

### Frames

| action | before | after |
|---|---|---|
| corner resize, view in the middle, 2 runs: fps | 102.0, 102.4 | 102.1, 103.4 |
| resize, middle: worst frame | 177, 175 ms | 159, 116 ms |
| resize, middle: sum of intervals over 40 ms | 1,026, 970 ms | 1,037, 1,055 ms |
| corner resize, view at top: fps / worst | 117.4 / 25.6 ms | 117.1 / 36.0 ms |
| title-bar move: fps over all ticks / worst | 93.6 / 15.0 ms | 93.2 / 15.7 ms |
| open bench.md, 3 runs: wall to idle | 0.69 s | 0.69–0.75 s |
| open: first screen | 0.47–0.48 s | 0.44–0.51 s |
| typing, 300 keys at 15/s: CPU a key | 11.97 ms | 12.05 ms |
| typing: P95 / worst interval | 14.8 / 66.0 ms | 14.9 / 65.3 ms |

The resize in the middle is the plan's largest miss: it expected a worst frame of 30–50 ms and the cluster of slow
frames at the narrowest width is as it was (about 1 s over 40 ms in both builds). E5a found that the several draws a
frame are AppKit's own (one commit per resize event) and that a step costs one layout of the prefix; E5b was the
attempt to avoid that layout and failed its criteria.

### Scroll (2,400 pt/s, 6 s down and 6 s back)

| | before | `ce53e7b` | after (`87363f0`) |
|---|---|---|---|
| fps, 10 + 15 runs | 118.8–119.6 | 118.8–119.6 | 118.4 (15 runs) |
| share of intervals over 12.5 ms | 0.3–0.7 % | 0.3–1.0 % | 0.85 % |
| the interval at clip y 4440, 15 interleaved runs | 16.7–17.6 ms, twice 20 | 16.7–17.4 ms, six times 20–21.4 | 7.9–8.4 ms in all 15 |

Every build up to `ce53e7b`, the base included, missed one frame at the same place of this scroll, and this branch
made that interval 20–21 ms instead of 17 in about half the runs (0 of 15 and 2 of 31 runs on the base, 19 of 31 at
the head, traced). Counting runs per commit did not locate it (the rate of one commit went from 1 of 15 to 5 of 15
between sessions, and a suspected repaint of the `[TOC]` card's area on detaching was removed without effect, then put
back). Timing the frame did: it is the first draw of the first Mermaid card, and 5.3–6.2 ms of it was the lazy
registration of the four Inter faces, on the main thread, in the base as at the head. The extra 3.5 ms was not
main-thread work (the busy stretch is 14.1 ms in the slow runs, 15.2 in the fast ones): the display link's callback
runs 7.5 ms before its vsync instead of 5.1 for a whole run, and the head is in that mode far more often than the
base. Why is not known; the guess is the head's cheaper steady frame (no card drawn into a surface of its own).
`87363f0` registers the fonts on the render thread, which renders a picture before it can be drawn: the frame is no
longer missed, in either mode.

Single long intervals elsewhere, not reproduced and not explained: 33–51 ms at clip y 4940–4980 in the FIRST run of
five different copies (`3ef40ec`, `e0e6ba2`, `18c4cb3`, `ce53e7b`, `87363f0`; never in the base copy, which had been
launched many times before these sessions, so a first launch of a new copy is the guess); 20–22 ms at y 10440 (2 of
15 runs at `87363f0`) and y 13640 (2 of 15, and once at `18c4cb3`).

### Memory (12 s after launch, no input)

| | before | after |
|---|---|---|
| bench.md, physical footprint, 5 launches | 99.8–104.1 MB | 87.3–91.2 MB |
| bench.md, IOSurface | 33 MB | 20 MB |
| bench.md, Malloc Small | 43–44 MB | 44 MB |
| bench.md, live `TableCellView` / `TableGridView` | 1 / 25 | 1 / 25 |
| plain.md, physical footprint | 83.6 MB | 78.7 MB |

The 13 MB is the `[TOC]` card's own surface (E4b): a view that overrides `draw` gets a backing store of 8 bytes a pixel
for its visible part; the card is now drawn by the text view. The table-cell analysis cache (E3c) is 49 KB on bench.md.

A doubt from the per-item runs, closed: the footprint was 8.5 MB higher after one round trip through the source
view. It is in both builds (before 106.8 → 115.1 MB after five round trips, after 93.7 → 112.4), it is one freed
11 MB block that malloc still holds, flat from five round trips to ten and gone after twenty (99.4 MB). Not a leak.

## Tests

Full `swift test` at `ce53e7b` (after it only `87363f0`, for which `DiagramFontTests` and `DiagramCanvasTests` were
run, 17 tests, 0 failures, and its new test against its mutation): DownwriteCoreTests 1,234 run, 0 failures; DownwriteDiagramsTests 104, 0; DownwriteTests
919 run (11 skipped), 5 failing tests (6 failed assertions: one test fails on both its undo and its redo title), the
five this machine's setup causes on main too: undo-menu titles read in the system's language (`撤销Paste Image` for
`Undo Paste Image`; two tests each in `ImagePasteFlowTests` and `ImageDropFlowTests`), and
`DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme` (radix-light tick colour in the offscreen bitmap). No crash, no
new diagnostic report in any of the 53 app runs.

New guards: `SettingsChangeTests` (11), `PaletteChangeTests` (6), `TableKeepTests` (13), Core `TableMatchingTests` (9)
and `TableCellAnalysisCacheTests` (5), `ColourEditTests`, seven cases in `TOCCardTests`, two in `LiveResizeTests`, one
each in `CSVCardTests` and `EditorLifetimeTests`. Each new guard was run against the mutation it is for (plan, the
"as built" part of each item). Two were not: "record the style signature while the source view shows", and keying the
cell cache by `String` is caught only by the Core test, not by an app test.

Looked at in the real app (screenshots): the `[TOC]` card after launch, after scrolling away and back, in both
appearances, with a heading added and the addition undone; a click on a row jumps to its heading; a table, a code card
and a formula after an appearance switch.

## What was sent back or changed on the way

- The first hypothesis (a whole-document restyle and every card placed again) was half wrong: sampling showed the text
  analysed again on a settings change, every grid measured again, and the prefix layout.
- E3b as planned (match a grid by its table's text first) cannot tell two identical tables apart: position through the
  edit comes first, text second.
- E2b's first "a font change is not taken for a colour change" test passed with the check removed; replaced.
- E5a: capping `finishLayoutAfterLiveResizeEdit` made a step about 1,120 ms; kept as it was.
- The scroll regression the wrap-up matrix showed (above) was first blamed on E4b by run counts; a fix of the suspected
  cause changed nothing and was taken back; tracing the frame found the font registration instead.
- E5b dropped (132 ms a step against 35, the scroller's knob jumps from 0.50 to 0.78, 61 ms to go back).
- `contentsFormat` on the card's layer changed nothing; the cause was the view having a surface at all (E4b).

## Not done, or not sure

- Rows over 70 ms above, and the resize in the middle: not reached, cause above.
- Export: the 375–600 ms is `NSSavePanel` and its sheet. Untouched.
- E2b relies on how TextKit 1 treats an attribute edit that it is told changed no layout; the switch
  `DWLayoutManager.keepsLayoutOnColourEdits` turns it off.
- Other card kinds (diagram, image, formula) probably each hold a surface as the `[TOC]` card did; not measured.
- HTML cards reload on a palette change; "Edit as Markdown" on a table still analyses the text again.
- `cellTextChanged`/`configure`, `DataTableSyntax`'s cache and `carryFolds` compare `String`s, not UTF-16 units.
- A fallback font taller than twice the row height in the `[TOC]` card's partial redraw is unchecked.
- Found, not part of this change, in both builds: the `[TOC]` card's accessibility rows report frames mirrored top to
  bottom (the row labelled "Chapter 17" is where "Section 4.2" is drawn). Mouse clicks are right; VoiceOver's cursor and
  anything that trusts those frames are not. Needs its own fix.
- Found, in both builds: a document ending with an empty line and the caret at its end leaves the text view 33 pt taller
  than a fresh editor.
- Why the head runs more often in the display link's earlier-callback mode is not known (scroll, above), and the
  single long intervals listed there are unexplained.
- The real-app self-test (`ci-local`) was not run.
