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

#### A1 as built (departures and details)

- A grid sleeps a further screen's height past the near rect, not as soon as it is detached: without that band a grid at the near
  edge was made and freed on alternate scroll steps.
- The measuring cell styles each cell of a sleeping grid once for a full measure (the styled text is kept for the height pass) and
  once more only for an empty cell or one ending in a line break, whose extra line fragment reads the view's typing attributes; a
  width change alone styles each cell once (natural widths are kept while asleep). Counted: opening 60 tables of 16 cells styles the
  measuring cell 960 times and makes 32 cell views (two grids near the screen).
- The measuring cell always takes the text it is given. A cell's own view keeps what was typed when the model's text means the
  same, and `String` equality is canonical equivalence, so the measurer would have kept `K` for a cell holding KELVIN SIGN.
- `wake()` returns whether the height changed and the caller tells the overlay after it is done with the grids (`updateAttachment`
  after its loop), instead of calling `heightsChanged()` from inside.
- `sleep()` refuses a grid that is in a view; `sleep(force:)` at window close does not ask about the keyboard.
- Cells a table loses (a row or column removed) go to the pool too.
- `resetForReuse()` drops the grid and sets `isStyling` before anything else, so unmarking input-method text cannot write the
  document.
- Not done: a sleeping grid whose table moves in the document (a table added or removed above) is measured again in full, because
  grids are matched to tables by position; a theme change measures every sleeping grid though sizes cannot change. Both cost one
  styling per cell and neither is on the typing path.
- `GridAttachmentTests.testTableCellsDoNotWatchEveryViewsFrame` changed: it now waits for the editors of earlier tests to be gone
  before it takes its baseline. On e5f83c1 the cells those tests left behind made the baseline 54 µs a post and the ratio 0.08
  whatever the test's own cells did (measured: `before` 53.79 µs, `after` 4.07 µs); with sleeping the baseline is 0.4 µs, and a
  transient of 3 to 6 µs from the previous test's editor, about 0.2 to 0.9 s after it closes, landed inside the measurement. The
  limit (4) is unchanged; mutation M9 below shows the test still fails without `stopWatchingEveryViewsFrame`.

#### Mutations run

Each was applied, run with `--filter "GridSleepTests|EditorLifetimeTests|GridAttachmentTests"`, seen to fail, and restored.

| # | mutation | failing test | assertion |
|---|---|---|---|
| M1 | `updateAttachment` never calls `sleep()` | `GridSleepTests.testFarGridsHaveNoCellsAndNearOnesDo` (and 8 more tests, 400 failures) | "at the end: grid N is far from the screen" ×56; "cell views alive after scrolling through every table" |
| M2a | the measurer styles every cell as a body cell | `testSizesAreTheSameAsleepAndAwake` | "grid N, size N, width N, asleep then awake" ×11; "waking changed the height" ×2 |
| M2b | the measurer's height pass uses the column width less 10 pt | `testSizesAreTheSameAsleepAndAwake` | "asleep then awake" ×38, "awake then asleep" ×38; also `layoutProblems` "overlaps the text below it" in 5 tests |
| M2c | the measurer keeps its text when the new one means the same | `testTheMeasuringCellTakesEveryTextItIsGiven` | "the measuring cell kept the text of the cell before" ×4 (survived the size oracle: the canonically equivalent pairs in the corpus draw at the same width; this test was added for it) |
| M2d | the kept styled text is used for empty cells too | none: **survived** | no size differs: an empty cell's height is the minimum line height whatever the typing attributes are (header and body are the same size). The special case stays for the argument, not for a measured difference |
| M3 | `focus` does not wake | `GridAttachmentTests.testAGridOutOfTheWindowComesBackWhenItIsGivenTheKeyboard` | `XCTAssertTrue(far.superview === h.textView)`, then the test process stops on `far.cells[1][1]` (index out of range), so the `GridSleepTests` focus cases did not get to run |
| M4a | `resetForReuse` keeps header and alignment | `testAReusedCellViewCarriesNothingOver` | `XCTAssertFalse(cell.isHeader)`; `("right") is not equal to ("none")` |
| M4b | `resetForReuse` keeps the text | `testAReusedCellViewCarriesNothingOver` | `(":tada: 🎉 emoji") is not equal to ("")` and 20 more |
| M4c | the first `configure` does not force a restyle | `testAReusedCellViewIsStyledInFullByItsFirstConfigure` | typing font `AvenirNext-Bold` (reused) and `Helvetica` (new) instead of `AvenirNext-Regular`; selection and insertion colours (added for it: the first run survived) |
| M5 | `sync` measures every grid on every analysis | `testTypingInTheTextMeasuresNoGridAndWakesNone` | "typing in a paragraph measured, woke or made nothing in any grid"; "only the changed grid was measured" |
| M6 | with VoiceOver on grids are attached but not woken | `testWithVoiceOverOnEveryGridIsAwake` | "with VoiceOver on every grid has its cells"; "on again, all awake" |
| M7a | `releaseCells` leaves the pool and the measurer | `testAClosedEditorHoldsNoCellViewAndAReopenedOneMakesThemAgain` | "no cell view in a grid, in the pool or measuring" |
| M7b | M7a, and the overlay's `deinit` leaves them too | same test, same assertion | `EditorLifetimeTests` did not fail: nothing but the overlay holds those views, so they go with it either way |
| M7c | `releaseCells` does not put the grids to sleep | same test | "no cell view in a grid, in the pool or measuring"; the grids-all-asleep check |
| M8 | no hysteresis (sleep at the near edge) | `testAGridAtTheNearEdgeKeepsItsCells` | "but it keeps its cells"; "no cell view was made, reused or given back, and nothing was measured" |
| M9 | `stopWatchingEveryViewsFrame` does nothing | `GridAttachmentTests.testTableCellsDoNotWatchEveryViewsFrame` | "table cells are called on every view's frame change" (run to show the changed baseline still catches it) |

### A1b. Waking is paced

Real-app A/B after A1 (bench.md, scroll at 2,400 pt/s on a 120 Hz display): memory 126 → 104 MB, but worst frame 17 → 25–42 ms and
0–1 → 4–13 intervals over 17 ms per 12 s run.

**Measured in process** (a temporary probe, debug build, bench.md, 25 tables, 1,060 cells; thread CPU time):

- `wake()` is 0.22–0.26 ms a cell: 6 to 20 ms for a table of 24 to 50 cells. Of it: `configure` 73 % (per cell: accessibility
  names 0.043 ms, analysing the cell 0.065, `string =` 0.024–0.034, styling 0.008, typing attributes and colours the rest), making a
  cell view 16 % (0.04 ms; a pooled one is free), relayout 6–10 %, adding the cells to the grid 4 %. Adding the grid to the text view
  (0.1–0.2 ms a grid) and its first display (0.3–0.7 ms) do not matter.
- `sleep()` costs about as much as a wake: `resetForReuse` is 0.17 ms a cell. A scroll down the document (20 pt steps, 3,449 steps)
  had 50–51 steps over 2 ms: the 25 wakes and the 25 sleeps, one grid each (never several in one step on this document).

So the inferred cause was right for waking and half the picture: giving the cells back was as slow, in the same handler.

**Design.** `updateAttachment` wakes at once only a grid on the screen or within `wakeNowMargin` (100 pt) of it, one that has the
keyboard, and every grid with VoiceOver on. A sleeping grid that is only near stays out of the view; `warmStep`, a one-shot timer
in the common run-loop modes (`warmInterval`, 1/120 s), does one thing per step for the nearest one: `warm(cells:)` makes and
configures `warmCellsPerStep` (6) cells ahead (`TableGridView.warmCells`: in no view, nothing measured), or, when they are all
there, puts the grid in (`attach`; `wake()` takes the cells made ahead first, so a grid that reaches the screen half made finishes
at once with what it has). Cells given back go to `TableOverlay.retired` un-reset and are reset 6 a step when no grid waits; a cell
the pool has no room for is taken apart without a reset. Cells made ahead are dropped when the table or the style changes, when the
grid goes far again and at close.

Departures from the starting suggestion:

- A timer, not `DispatchQueue.main.async`: run-loop turns can follow each other inside one frame, so "a bound per turn" bounds
  nothing per frame.
- A cell budget inside a grid, not one grid per turn: one grid is already 6 to 20 ms.
- Sleeping is paced too (the measurement found it).
- A waiting grid's pool misses are made new rather than taken from `retired` (0.04 ms against 0.17 ms for a reset); the views held
  outside grids stay bounded by `poolLimit` (pool + retired).
- Not cut: the per-cell cost itself. The accessibility names (a sixth of a wake) could be set only once a grid is in the view; the
  measurer's styled text is not kept for the wake (it would hold an attributed string per cell of every sleeping grid).
- Not tested: a deferred wake that changes the height. It goes through `attach`, which reports to `onReservedHeightsChanged` once,
  but nothing can make asleep and awake sizes differ to drive it; the test asserts no report and equal heights instead.
- The step that puts a grid in (cells adopted, `apply` finding nothing to do, relayout) is not split: 2.5 ms median, 4.4 ms at most
  on bench.md, and it grows with the table.

**After** (same probe, simulated scroll paced at 120 Hz, second pass, debug build; "before" is the same build with
`wakesNearGridsOverTime = false`, which is A1's behaviour):

| per scroll step (CPU) | before | after |
|---|---|---|
| scroll call (bounds change → `updateAttachment`): max | 25.3 ms | 1.7 ms |
| scroll call: P95 | 0.75 ms | 0.74 ms |
| scroll call: steps over 2 ms / 4 ms / 8 ms | 51 / 49 / 35 | 0 / 0 / 0 |
| whole simulated frame (scroll + display + run loop): max | 27.8 ms | 8.7 ms |
| whole frame: over 8 ms | 42 | 2 |
| timer steps (after only): making 6–8 cells | | median 2.8 ms, max 5.4 (at 8 a step; the default is now 6) |
| timer steps: putting a grid in | | median 2.5 ms, max 4.4 |
| timer steps: resetting cells | | median 1.4 ms, max 2.1 |

Not measured: the real app (frame log) with this change. The remaining two frames over 8 ms had no grid work in them. Every run-loop
turn of the simulated scroll costs about 2 ms whatever the grids do (before and after); not looked into here.

`GridSleepTests`' harness sets `wakesNearGridsOverTime = false` (those tests are about which grids have cells); `GridWarmTests` run
the default. `EditorLifetimeTests` also follows the cells in `retired` and `warmCells`. An existing test found a real slip while
building: a cell given back and not reset yet was back on AppKit's every-view frame watch
(`GridAttachmentTests.testTableCellsDoNotWatchEveryViewsFrame`, ratio 4.31 against the limit 4), so `recycle` takes it off at once.

#### Mutations run (A1b)

Each was applied, run with `--filter GridWarmTests`, and restored.

| # | mutation | failing test | assertion |
|---|---|---|---|
| N1 | `updateAttachment` never lets a near grid wait (wakes all at once, as A1) | `testAScrollStepWakesOnlyWhatIsOnScreen…` (and the half-made case; 9 failures) | "only the grids on the screen woke in the scroll step" (`5` is not `2`); "still waiting"; "0 cells made ahead" |
| N2 | a step makes every cell of the grid (`warm(cells: .max)`) | `testAScrollStepWakesOnlyWhatIsOnScreen…` (6 failures) | `("16") is greater than ("6") - step 1`, 3, 5…; "16 cells made ahead" |
| N3 | no wake-at-once for a grid on the screen (every sleeping grid waits) | `testAGridThatComesOntoTheScreenIsAwakeAndInTheViewInTheSameCall` (8 failures) | "a grid on the screen is never without its cells"; `("0") is not equal to ("16")`; "within the margin of the screen". The test process then stopped on the test's own `c.cells[r][col]` (index out of range); the test now returns before reading cells that are not there |
| N4 | `releaseCells` leaves the timer | `testClosingWhileGridsWait…` | "no step is due after closing" (nothing woke: `warmStep`'s own `isClosed` check held) |
| N5 | `releaseCells` keeps the cells made ahead | same test (3 failures) | `("12") is not equal to ("0")` "no cell view in a grid, made ahead, given back, in the pool or measuring" |
| N6 | with VoiceOver on a near grid waits like any other | `testWithVoiceOverOnEveryGridWakesAtOnce` | "with VoiceOver on every grid is in with its cells, in the same call" |
| N7 | a sleeping grid keeps its cells made ahead when its table changes | `testCellsMadeAheadAreDropped…` | "no cell made for the old text is kept" |
| N8 | … and when the style changes | same test | "cells styled for the old look are not kept" |
| N9 | a cell given back is not taken off the every-view frame watch until it is reset (the code as first written) | `GridAttachmentTests.testTableCellsDoNotWatchEveryViewsFrame` | `("4.31") is not less than ("4.0")` |
| N10 | a step resets every cell given back | `testAScrollStepWakesOnlyWhatIsOnScreen…` | `("32") is greater than ("6") - step 13: cells given back are reset a few at a time` |
| N11 | `releaseCells` leaves `retired` | `testClosingWhileGridsWait…` (2 failures) | `("32") is not equal to ("0")` |

### A1c. A width step on a sleeping grid; accessibility names; reused cells under the keyboard

**Sampled in the real app** (release build, bench.md: 25 tables, 1,060 cells) after A1 and A1b:

- Live resize with the document scrolled to the middle: worst frame 216/275 ms against 150/176 ms before grids slept. Main-thread
  time in `TableOverlay.reposition` 399 ms against 170 ms, all of the extra in `TableGridView.relayout` (327 against 31):
  `TableCellView.configure` 276 → `restyleCell` 200 → `analyzeTableCell` 102 (with `MathSyntax.parse`, `TableTails.parse`),
  `height(forColumnWidth:` 35, and 64 ms of `setSelectedRanges` from the measurer's `replaceCharacters`. Cause: a sleeping grid kept
  its natural widths but not its styled texts, so on every pass after the first each cell's height went through `configure`
  (analysis and styling) again, for every cell at every width step. An awake grid only lays its own cells out.
- 34–40 ms of about 100 ms of `warmStep` per 12 s scroll was `NSAccessibilitySetObjectValueForAttribute` formatting a string, from
  `resetForReuse` (`setAccessibilityIdentifier("")`, `setAccessibilityLabel(nil)`); `configure` paid a similar share.

**Measured in process before** (temporary probe, debug build, thread CPU time; 61 sleeping grids, 966 cells, 15 widths from 720
to 280 pt): asleep 1,690 ms, the same tables awake 122 ms, ratio 13.9. `configure` 0.39–0.41 ms a cell (new view, first style),
`resetForReuse` 0.107 ms a cell. The accessibility setters cost 0.021 ms a call **whatever the value** (`""`, `nil`, a name, on a
named or an unnamed view): it is not an error path for nil, every call pays it, so "skip when unchanged" would not help a reset.

**Design, width step.** A sleeping grid keeps per cell (`sleepingCells`, replacing `sleepingNaturals`, same lifetime) its natural
width and its last layout: the column width, the used height, and the line's width when the text was all on one line
(`TableCellView.fit(forColumnWidth:)`, the same container size, `ensureLayout` and `usedRect` as `height(forColumnWidth:minLine:)`).
The height is known without a layout when the column kept its width (the same input) or when the text was on one line and the new
container is at least that line's width, rounded up, plus a point (a line is as tall whatever room is beside it; closer than a
point, it is laid out). `TableLayout.columnWidths` leaves a table that fits untouched by the window's width, so most tables lay
out nothing on a step. A cell that has wrapped, or that had to be styled again for a layout (a one-line cell whose column became
too narrow), keeps its styled text and is laid out from it at later widths; an empty cell is laid out once (width 0 fits
everywhere). The minimum line height is applied when the height is read, not stored.

Departures from the candidates in the task:

- Styled texts are not kept for every cell (candidate a alone). Measured: 966 styled texts held +2.37 MB of malloc memory, about
  2.45 KB a cell (a paragraph style and attribute runs each; the texts are 5 characters on average), which would be 2.6 MB on
  bench.md, over the 2 MB mark. Kept only for cells that wrap: 71 of 363 cells in the test document after a drag down to 300 pt,
  none at the widths a table fits at. A sleeping cell otherwise costs one 48-byte record.
- Consequence: a one-line cell is styled a second time the first time its column gets too narrow for it; after that never. So "at
  most once in total" is "at most twice, and not at all on a second drag" (asserted).
- "A natural width that fits the column is one line" is not used. The rule reads the line's width from the layout itself, not
  from `NSAttributedString.size()`, so it does not depend on the two agreeing.
- A text that ends in a line break (not a `<br>`; a cell cannot normally hold one) is still configured at every layout.
- Not done: the measurer's `setAttributedString` per wrapped cell per step (the `setSelectedRanges` churn in the sample) remains
  for wrapped cells. With the height record removed and only the texts kept, a step costs 3.3 times an awake one (mutation MC), so
  a document whose sleeping tables are mostly squeezed and wrapped pays up to that; with both, the test document is at 0.3.
- Canonically equivalent texts: nothing here is looked up by a `String`. The record belongs to the grid's model, position by
  position, and is dropped whenever `apply` takes a model. (`TableOverlay.sync` compares models with `==`, so a reload that only
  renormalises a cell reaches neither a sleeping grid nor an awake one's cells; both keep showing the units they had. Unchanged.)

**Design, accessibility names.** `TableCellView` overrides `accessibilityIdentifier()` and `accessibilityLabel()` and computes the
same strings from `position` and `isHeader` while `isNamed` (set by `configure`, never on the measurer, cleared by
`resetForReuse`); otherwise `super`. No setter is called. The strings and when a view has them are as before (`OpeningTests`,
`GridSleepTests` read them unchanged).

**After** (same probe, same run conditions):

| | before | after |
|---|---|---|
| 15 width steps over 61 sleeping grids (966 cells), CPU | 1,690 ms | 39–67 ms (the higher figure includes the first wraps) |
| the same tables awake | 122 ms | 131 ms |
| stylings in those 15 steps | 14,490 | 0 once measured (350 first wraps) |
| `resetForReuse`, a cell | 0.107 ms | 0.061–0.065 ms |
| `configure`, a cell (new view, first style) | 0.39–0.41 ms | 0.36–0.37 ms |

Not measured: the real app (frame log, `sample`) with this change.

**Tests** (`GridSleepTests`): `testWidthStepsOnSleepingGridsStyleNoCellAgain` (a drag of 37 widths, 720 → 300 → 730, over the 23
sleeping grids of a document with the variety tables, against a twin editor whose grids are all awake: sizes equal at every step;
stylings between cells + empty cells and 2 × cells for the first drag, 0 for the second; fewer than a quarter of steps × cells laid
out; a table that fits lays out none; then a font size change, a changed far table (only it measured again), a canonically
equivalent reload, and every grid woken at the end); `testAWidthStepOnSleepingGridsCostsAboutWhatItCostsAwakeOnes` (CPU time of the
drag over 43 sleeping grids against the same tables awake in the same run, median of 5, limit 2; measured 0.28–0.30);
`testTypingTabAndUndoInCellViewsThatWereReused` (the top table sleeps at the end of the document and wakes with views that were in
the pool, by identity; focus, type, Tab, type, document checked; two undos back to the original; one redo; with
`wakesNearGridsOverTime` false and true).

#### Mutations run (A1c)

Each was applied, run with `--filter GridSleepTests`, and restored.

| # | mutation | failing test | assertion |
|---|---|---|---|
| MA | `relayout` forgets `sleepingCells` on every call (the cache dropped: the code before) | both new tests (8 failures) | ratio `16.54` is not less than `2.0`; `13764` stylings is greater than `726`; `13764` is not equal to `0` "nothing was analysed or styled when only the width changed" |
| MB | a one-line cell's height is taken as known at any width (no fit check) | `testSizesAreTheSameAsleepAndAwake` | "waking changed the height", "asleep then awake" at 300 and 480 pt, both font sizes |
| MC | `knownUsedHeight` never answers (texts kept, heights not) | both new tests (9 failures) | ratio `3.34`; `13431` layouts is not less than `3357`; `354` kept texts is not less than `181`; "a table that fits lays out no cell on a width step" |
| MD | `resetForReuse` leaves `isNamed` | `testAReusedCellViewCarriesNothingOver` | `("table-cell-0-0") is not equal to ("")`; label `"Table cell, row 0, column 1"` is not nil |
| ME | `apply` on a sleeping grid keeps `sleepingCells` | `testSizesAreTheSameAsleepAndAwake`, `testWidthStepsOnSleepingGridsStyleNoCellAgain` | "asleep then awake" at size 24; `("57") is less than ("372")`; "larger font: grid N at width 720.0, asleep and awake" |

### A2. The extra surface

Find which view owns the 1278×1147 px surface (view/layer dump of the running copy). Remove it only if it is ours and not needed;
otherwise record what it is.

Result (72f927a, bench.md, 12 s after launch, no events). With bench.md open the IOSurface total is 32.8 MB: the window's drawable
(1880×1376 px, 19.8 MB) and a second `CA Whippet Drawable` of 1458×1147 px, 12.9 MB, both RGhA (8 bytes per pixel, half-float,
shared with WindowServer). Removing the `[TOC]` line drops the total 33.5 → 19.9 MB, and moving it to the end of the document does
too, so the second surface belongs to the card. Experiment: `TOCCardView` set `layer.contentsFormat = .RGBA8Uint` once in a window
(`viewDidMoveToWindow`), built with `scripts/build-app.sh` and run twice. Nothing changed: IOSurface 32.8 MB, the card's surface
still 1458×1147 RGhA 12.9 MB, footprint 102–106 MB against 106 MB for the unchanged copy. A debug log from the card's `draw` showed
why: every layer in the chain (the card, the text view, the clip and scroll views, the hosting views, the theme frame) already
reports `RGBA8` by default, so the property was a no-op. The card's own layer is 720×1756 pt (one row per heading) and the surface is
about the size of its visible part (729×573 pt: the card starts at y = 119 in a 688 pt window), so it is Core Animation's drawable
for a layer too large to keep whole, in the render server's pixel format, which `contentsFormat` does not reach. The change was
reverted, and the test for it with it. Not done: the other cards were not changed, and what would shrink the surface (a card made of
row-sized pieces that CA can back at 4 bytes per pixel, or a card whose layer is never taller than the screen) was not tried: it is a
design change, not a one-line property.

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

Closed (2026-11-28): the maintainer did not remember which copy it was and accepted the measurement. B1 was not done; the 40 ms first
toggle is looked at only if something nearby is being changed anyway.

## C. Everyday operations (list only)

`docs/changes/2026-11-28-resident-memory/operations.md` holds the table. Nothing in it is fixed in this change. Decided afterwards: every
operation whose longest main-thread block is 70 ms or more is to be fixed, export last, in a change of its own with its own plan,
after the common cause has been sampled.

## Order

A1 (Opus implements, main session reviews every diff) → measure memory, scroll, resize, first screen, typing → B1 → A2 → review.md.
One build at a time.

As it went: A1 → measure → A1b (scroll) → measure → A1c (resize) → measure → A2 (found, not removed) → review.md. B1 dropped.
