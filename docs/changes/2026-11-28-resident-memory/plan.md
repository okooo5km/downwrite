# Plan: resident memory, sidebar, everyday stutters (2026-11-28)

Measurements below are from the real app (release, own bundle ID, 940×740 pt window on a 2× display, 120 Hz), main at c3cd48f.

## A. Resident memory

### Measured (bench.md minus plain.md: +42.5 MB)

| part | MB | owner |
|---|---|---|
| heap, live bytes | +19.8 | about 15 MB is the table cells: 1,060 `TableCellView` (an `NSTextView` each) with 1,061 text storages, layout managers and containers; math, diagrams and analysis arrays about 0.3 MB each (up to 2 MB each counted inclusively); about 5 MB not attributed |
| heap, fragmentation | +11.4 | cause not measured; the cells are the only large population |
| IOSurface | +11.0 | one extra 1278×1147 px surface, view not identified |

About 14.8 KB of live heap per table cell. CSV cards and web views: none in this document.

### Target

bench.md resident at most plain.md + 25 MB (about 105 MB today's scale), and at most + 15 MB if the extra surface turns out to be
ours. Basis: the cells near the screen are a small part of 1,060; the rest of the difference (diagram pictures, formulas, analysis)
is a few MB.

### A1. Far grids sleep

A grid that is out of the view hierarchy (`TableOverlay.updateAttachment`: not near the screen, VoiceOver off) and does not have the
keyboard gives up its cell views and keeps its model, column widths, row heights and total height. Coming near the screen it makes its
cells again (`apply` + `relayout`, the code a new grid runs today) before it is attached.

- Measuring a sleeping grid (width, style or model changed while far) uses ONE shared `TableCellView` owned by the overlay, configured
  cell by cell: the same `configure` → `naturalWidth` / `height(forColumnWidth:)` path as live cells, so the sizes are equal by
  construction. A new grid made far from the screen is measured this way and never has cells.
- With VoiceOver on every grid stays attached and awake, as today.
- Everything that reaches into a grid's cells from outside (focus, find highlights, `layoutProblems`, pending focus, tests) wakes it
  first; internal code that only needs sizes must not.
- Freed cells go through a small pool (bounded) so scrolling through tables reuses views instead of making text systems per frame.

Risks: a hitch when a grid wakes during a scroll (measure scroll and resize again); heights differing between the shared measurer and
live cells (oracle test over the table fixtures: sleeping size == awake size, at several widths and styles); focus handed to a
sleeping grid (Tab from the text into a far table, find, undo that brings a table back).

Tests (app): sizes equal asleep and awake; far grids have no cells and near ones do after scrolling; typing in the text re-measures no
sleeping grid; an edit that changes a far table re-measures it without waking; focus, Tab/Return/arrows, paste, undo, input method
marked text, context menu on a grid that was asleep; VoiceOver override keeps all awake; live cell count on bench.md bounded; a closed
window leaves no cells. Each guard's mutation is run and seen to fail (full output kept).

### A2. The extra surface

Find which view owns the 1278×1147 px surface (view/layer dump of the running copy). Remove it only if it is ours and not needed;
otherwise record what it is.

## B. Contents sidebar

Measured (three open/close cycles, top and middle, both documents): median 8.33 ms, P95 8.3–14 ms, 2–7 % of intervals over 12.5 ms;
one frame of 16–19 ms at the start and one at the end of each toggle; the first toggle of a session 40 ms. Each toggle is 27–29 width
steps, all inside a live resize, so the placement reach is active; no text layout, glyph generation or restyle in the sample. Main
thread 87 % idle; what is busy is AppKit/SwiftUI's own animation (CA commit, display cycle, hosting view layout), our reposition
31 ms over three toggles.

So the hypothesis "every frame lays out the whole document" is refuted, and the median target is already met on c3cd48f. What is left:
the two long frames per toggle. B1: find what the first and last frame do (sample around them: building the inspector's list at the
start; `viewDidEndLiveResize` → unpark + full reposition at the end) and move what is ours out of those frames. Target: no interval
over 12.5 ms after the first toggle. If the rest is SwiftUI's, say so.

Open question for the maintainer: whether the copy they saw it on was built before the perf pass, where a
toggle did re-place everything.

## C. Everyday operations (list only)

`docs/changes/2026-11-28-resident-memory/operations.md` holds the table. Not fixed in this change except the sidebar.

## Order

A1 (Opus implements, main session reviews every diff) → measure memory, scroll, resize, first screen, typing → B1 → A2 → review.md.
One build at a time.
