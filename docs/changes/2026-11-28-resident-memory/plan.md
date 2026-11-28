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
