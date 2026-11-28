# Plan: everyday operations (2026-11-28)

Status: read by the coordinating session 2026-11-28, go (the three decisions below are its own, within the scope the maintainer
gave; the maintainer has been told and may overrule them).

Decided on that reading:

1. An operation that cannot reach 70 ms without giving up contiguous layout or "typing never moves the view" is recorded as not
   reached, with its cause and its measurement.
2. E5b may be tried (two hours). Added kill criteria: the frame that restores contiguous layout at the end of the drag is measured
   and reported, and must not be worse than today's worst frame during the drag; during the drag, cards and grids within the
   placement reach are where contiguous layout puts them (`layoutProblems`), and after it everything equals a fresh editor's. Before
   it is extended to font size, line height or column width, the coordinating session is asked.
3. E2b may be tried (one hour). Added kill criteria: a real edit right after a colour-only edit (typing, paste, undo) leaves the
   layout equal to a fresh editor's; `TypingStabilityTests` and `IncrementalRestyleTests` pass. If it does not hold it is removed,
   not propped up with special cases.

Also required: E1 starts by showing from the source that the analysis takes only the text (no setting, column width, math column or
fold reaches `analyze`/`analyzeParts`), written into this plan, and a settings change with the same text must neither reset
`analysisState` nor restart or rerun the reconcile timer. E3b has a test with two tables of identical content (paired in order,
neither takes the other's focus or selection). E3c's cache is bounded, released when the window closes, and resident memory is
measured again. E4a has tests that the VoiceOver rows and click targets are unchanged. Every item: the mutation is run and seen to
fail first, then the numbers before and after.

Measured in the real app (release build of main at 85cc24f, own bundle ID, 120 Hz, `bench.md` with the view in the middle unless
said). *Longest* is the longest interval between two display ticks after the operation, median of 3, two launches. *Net* is the
main-thread time of the operation in a 1 ms `sample`, an idle second subtracted (a sampled run is 1.3–1.5 times slower: read it for
proportions). Scripts and raw output: the session scratchpad, `ops2/`.

## Measured

| operation | longest (ms) | net | analysis | restyle | tables | other cards | layout elsewhere | draw | rest |
|---|---|---|---|---|---|---|---|---|---|
| appearance light↔dark | 215 / 216 | 281 | 33 | 25 | 106 | 0 | 1 | 70 | 46 |
| undo of delete-all | 208 / 212 | 309 | 27 | 25 | 108 | 31 | 52 | 1 | 65 |
| font size step | 197 / 195 | 266 | 35 | 26 | 128 | 58 | 2 | 5 | 12 |
| paste 200 lines | 184 / 184 | 330 | 4 | 17 | 83 | 61 | 123 | 9 | 33 |
| source view off | 182 / 182 | 243 | 28 | 29 | 105 | 3 | 44 | 5 | 30 |
| line height step | 111 / 112 | 156 | 36 | 36 | 9 | 58 | 3 | 1 | 13 |
| undo of that paste | 107 / 106 | 215 | 0 | 10 | 57 | 46 | 113 (all layout) | 1 | |
| column width step | 99 / 98 | 143 | 36 | 22 | 2 | 27 | 57 (layout, in draw or reposition) | | |
| fold all | 64 / 64 | 103 | under 70: not in this change | | | | | | |
| source view on | 58 / 59 | 103 | under 70 | | | | | | |
| theme within one appearance | 45 / 44 | 69 | under 70 (37 of it is cause 1 below) | | | | | | |
| export as HTML, command to panel | 602 first, 375–392 after | | the save panel's init and sheet animation; our pipeline is off the main thread | | | | | | |

(The earlier list in `../2026-11-28-resident-memory/operations.md` had larger figures for some rows: it was measured on c3cd48f with
another driver. These are the baseline for this change.)

### Four causes shared by the rows

1. **The unchanged text is analysed again in full.** `EditorCoordinator.update(text:settings:)` calls `reanalyze()` whenever the
   settings differ, and with no edit `analyzeText` runs the full analysis: 33–38 ms in appearance, theme, font, line height and column
   width; 28 ms each way for the source view.
2. **Every table is synced again.** `TableOverlay.sync` is 104–112 ms in appearance, font, source view off and undo of delete-all,
   57–67 in paste and its undo: every cell's `restyleCell` (50–60, of which `analyzeTableCell` 21–33: `MathSyntax.parse` and
   `TableTails.parse` on every cell again), storage edits and layout invalidation (about 35), `fit` (10–15). A palette change alters no
   size; a paste alters no other table.
3. **The text above the view is laid out again.** Layout is contiguous (DW-024), so whatever invalidates layout re-lays the text from
   the start to the bottom of the view: 48–65 ms for line height, width and folds, 59–89 for font, appearance and source view off,
   97–168 for the undo and paste rows; about 0.55 µs a character of prefix, nothing at the top of the document. It is charged to
   whoever asks first (`DiagramOverlay.reposition → updateTableViews` 41–59, `drawFoldControls` 59 in appearance, `syncCodeBlocks →
   copyControlRect` 96 in paste, `scrollRangeToVisible` 49 in fold all). In appearance nothing changes size: the layout is thrown away
   by colour-only attribute edits.
4. **Whole-document restyle**, 21–36 ms (`styleAll` 15–20, `StyleDiff.apply` 3–16). Needed when the look changes; listed for
   completeness, not attacked here.

### Standing items

- **Corner resize, view in the middle.** All 10–12 long frames (100–171 ms, sum about 1,140 ms) fall at window widths 757–783, 1.2 s
  of the 6 s drag. Above 780 pt (720 column + two 30 pt insets) the container width does not change and nothing is laid out; below it
  every width step lays out the text from the start to the bottom of the view (half the document here: 23.5–31 ms a step, 43–53 ms at
  the end of the document, 0 at the top) inside one synchronous draw per step, 2–6 steps in one long frame. `drawFoldControls`
  (385–837 ms in samples) is 95 % that layout: it is only the first to ask for glyphs. The other 366 ms of those frames is
  repositioning (`TableOverlay.reposition` 151, `DiagramOverlay.reposition` 86).
- **`[TOC]` card.** 720×1,756 pt on bench.md (62 rows). `draw` measures every row's title (`size(withAttributes:)`) before it looks at
  the dirty rect: 274 calls in a 12.7 s scroll, 0.47 ms each, 128 ms, for one or two visible rows. Its layer's visible part is a 12.9 MB
  Core Animation drawable at 8 bytes a pixel (`../2026-11-28-resident-memory/plan.md`, A2).
- Seen and not ours: about 3.1 s of a 12.7 s synthetic scroll is the main thread waiting in `routeCursorRect →
  SLSCopyWindowRoutingRecordsForScreenLocation`, a WindowServer round trip per scroll event. Whether a real trackpad scroll pays it is
  not known.

## Items, by gain

Each item: what changes, the expected longest block, how it is verified. Every item has a counter seam and a test that fails under
the stated mutation (run and seen to fail before the item is called done), and the longest-block measurement is repeated before and
after in the same hour, 2 launches × 3 repetitions.

### E1. A settings change does not analyse the text (cause 1)

`update(text:settings:)` restyles and repositions without `analyzeText` when the text is the same UTF-16 units as `analyzedText`;
the source-view switch likewise. Expected: −33 to −38 ms on appearance, font, line height, column width and theme; −28 ms on source
view on and off. Verify: `fullAnalyses`/`incrementalAnalyses` unchanged across each settings change and a source-view round trip;
the styled storage equal to a fresh editor's with the new settings (the existing equivalence helpers). Mutation: keep the analysis.
Risk: low. Anything that a setting feeds into the analysis must be found first (none known: the analysis takes only the text).

#### E1 as built

**What the analysis reads (shown from the source before anything was changed).** Every path to an analysis starts at
`EditorCoordinator.analyzeText(_ text:)` (`Sources/Downwrite/EditorIncrementalAnalysis.swift:20`), called from one place, the
pipeline in `EditorView.swift`. It calls one of: `MarkdownAnalyzer.analyze(text)` (`:23`, switch off; `:46`, the tests' check),
`IncrementalAnalysis.analyze(text, after: state, edit:)` (`:41`) and `IncrementalAnalysis.analyzeFully(text)` (`:55`); the safety net
calls `reconcileAnalyze(text)`, which is `analyzeFully` (`EditorView.swift:210`, `EditorReconcile.swift:49`). Their inputs:

- `MarkdownAnalyzer.analyze(_ text: String)` (`Sources/DownwriteCore/MarkdownAnalyzer.swift:11`) is `Builder(text)`, `run()`,
  `finish()`; `analyzeParts(_ text:, window:)` (`:29`) is the same builder with `windowMode`/`recordsBlockStarts`, both set by
  `IncrementalAnalysis` from the text's own cuts. `Builder.init(_ text: String, subMode:)` (`:166`) takes the text and nothing else;
  `subMode` is the builder's own recursion into a footnote body (`:394`).
- `IncrementalAnalysis.analyzeFully(_ text:)` (`IncrementalAnalysis.swift:65`) reads `text`; `analyze(_:after:edit:)` (`:73`) reads
  the text, the previous `AnalysisState` (itself made from the previous text) and the edit, which `analyzeText` builds from
  `editedSinceStyle` (the storage's own character edits) and the text.
- `DownwriteCore` and `DownwriteDiagrams` import only Foundation and Markdown: no AppKit, no `UserDefaults`, no appearance. The
  only process-wide state the analysis touches: `DataTableSyntax`'s card cache (`DataTables.swift:146`, a memo keyed by the fence's
  own code), the emoji table (a constant), cmark's extension registration, and two test-only statics in `IncrementalAnalysis`
  (`disabledChecks`, `debugReasons` from the environment, `:389`–`390`: one switches checks off for the fuzz, the other only prints).

So no setting, column width, math column, fold state, source mode or palette reaches `analyze`/`analyzeParts`/`IncrementalAnalysis`:
those are read after the analysis, by `preview.setFolds`, the overlays' syncs, `syncMathColumn` and the styler. (Seen on the way,
not part of this item: that card cache is keyed by a `String`, so two fences whose code is canonically equivalent but not the same
units share an entry; `carryFolds` compares the texts with `!=`. Both are about text, not settings.)

**What changed.** `reanalyze()` became one pipeline, `refresh(keepingAnalysis:)`, with two entries: `reanalyze()` (as before) and
`refreshLook()`, which skips `analyzeText` and the fold carry when `analysisIsCurrent(for:)`: the storage is the same UTF-16 units
as `analyzedText` (`sameUnits`), no edit is recorded in `editedSinceStyle`, and no adopted or debounced analysis is waiting;
otherwise it analyses, as `reanalyze` does. `update(text:settings:)` calls `reanalyze` when the text changed and `refreshLook` when
only the settings did; `setSourceMode` and `appearanceDidChange` call `refreshLook`. Everything after the analysis is the same code
for both (folds, hidden lines, the four overlays' syncs, heights, collapsed blocks, the restyle, code blocks, callout, footnote
menu). `analyzeText` is the only thing that writes `analysisState`, restarts the reconcile timer or bumps `reconcileGeneration`, so
a kept analysis leaves all three alone: a safety-net run that was due still runs when it was due, and still counts.

Not changed (same text, still analysed): "Edit as Markdown" on a table and leaving it (`showTableSource`, `endTableSource`, the
branch in `selectionChanged`). They are the same kind of change; they were not in this item's list and have no test here.

**Tests** (`Tests/DownwriteTests/SettingsChangeTests.swift`, 11): for font size, line height, column width, font, a theme within
the appearance, light→dark and dark→light, an imported theme's new `themeRevision` (the palette follows) and the source view on, and
on then off, each after an incremental analysis has left a safety-net run owed: `fullAnalyses`, `incrementalAnalyses`, the
analysis's and the state's array buffers (the same storage, not an equal one made again), `reconcileGeneration`,
`reconcilesStarted`, the timer object and its not being cancelled are all unchanged; then the storage (attribute for attribute),
the reserved heights, collapsed blocks, grid sizes, the text view's height and all four `layoutProblems()` equal an editor opened
with the new settings. Also: the safety net runs once and counts after a settings change; a text change with a settings change in
one `update` analyses once; a storage that is not the analysed text (U+212B written over U+00C5: equal as `String`s) is analysed.
`EditorHarness` takes `settings:` and `sourceMode:`.

**Mutation, run and seen to fail:** the analysis restored (`if false, keepingAnalysis, …`): 9 of the 11 tests fail, 21 assertions
(every "analyses nothing" case and the safety-net one, whose owed run the full analysis cancels); the two that should pass under it
pass (text with settings, the storage that is not the analysed text).

**Probe** (`PerfProbeTests.testLookChanges`, which is committed with E2a because it also reads the grids' counters; debug build, `bench.md`, view in the middle, CPU ms of the synchronous call, median of
12; "before" is the mutation, which is the old behaviour):

| change | before | after |
|---|---|---|
| appearance | 275 | 189 |
| theme | 276 | 192 |
| font size | 284 | 198 |
| line height | 151 | 65 |
| column width | 152 | 65 |
| source view on | 128 | 39 |
| source view off | 333 | 253 |

(A debug build's analysis is about 86 ms, against 33–38 in the release app; the real-app numbers are measured separately.)

### E2. A palette change touches no geometry (causes 2 and 3; appearance)

(a) `TableOverlay` on a palette-only change (`StyleStamp` differs in palette only): awake grids recolour their cells' attributes
(no analysis, no `fit`), sleeping grids drop only their kept styled texts' colours (sizes kept), nothing is re-measured. The same
split the CSV cards already have (palette repaints, font measures). (b) Colour-only attribute edits must not throw the layout away.
Spike first (one hour, kept only if it holds): `DWLayoutManager.processEditing(for:edited:range:changeInLength:invalidatedRange:)`,
when the styler has declared the edit colour-only (foreground, background and our own drawn-mark attributes whose geometry is equal;
never font, paragraph style, kern, attachment), invalidates display for the range instead of calling `super`. Kill criteria: any
difference from a fresh layout in line fragment rects or glyph positions over the fixtures and bench.md at three widths, any pixel
difference from a fresh editor in the new palette, any TextKit assertion or exception in the full suite. If killed, appearance keeps
the layout cost and the plan records it.
Expected: appearance 215 → about 60 ms with (a), (b) and E1 (net 281 − 33 analysis − 106 tables − about 60 of the 70 draw, which is
the forced layout); about 120 ms with (a) and E1 only. Verify: counters (cells analysed 0, measurer configures 0, grid `relayout`
calls 0 on a palette change; `firstUnlaidCharacterIndex` unchanged across it for (b)); geometry and pixels as above; both
appearances; imported themes (`themeRevision`). Mutations: re-measure on a palette change; treat a font change as colour-only (the
geometry test must fail).

#### E2a as built

**What a palette change did.** `refreshPalette` called `TableOverlay.setPalette()`, which forgot the style signature and restyled
every awake cell (`restyleAllCells`; a sleeping grid dropped `sleepingCells`); the `sync` that followed then saw a new signature and
ran `apply(model:forceRestyle: true)` and `relayout` on every grid: each awake cell analysed and styled again, each sleeping grid
measured in full by the measuring cell. On `bench.md` (25 grids, 1,060 cells, one grid awake): 1,060 `analyzeTableCell`, 1,084
stylings, 25 grid measurements per change.

**What it does now.** The signature's font part (`FontChoice`, size) decides every size and its palette decides none.
`TableOverlay.recolourIfOnlyThePaletteChanged()` (called by `setPalette()` and at the top of `sync()`, so it does not depend on the
order of the two) acts only when the cells were styled with this font and the palette differs:

- an awake grid: `TableGridView.recolour()` styles each cell from the analysis it has, `restyleCell(reanalyze: false)`: no
  `analyzeTableCell`, no `fit`, no `relayout`; `columnWidths`, `rowHeights`, the cells' frames and the grid's frame are not
  touched. The storage's attributes are written (TextKit lays the cell out again when it is next drawn; same fonts, kerns and
  paragraph, so the same layout). Measured: 24 cells, one styling each;
- a sleeping grid keeps `sleepingCells` whole: naturals, heights and the styled texts it kept. Those texts hold the old colours,
  and that is harmless: their only use is `measurer.textStorage?.setAttributedString(text)` followed by `fit` in `relayout`
  (a layout for a height; the measuring cell is in no window and is never drawn), `styledText()` reads the measurer right after a
  fresh `configure`, and waking drops `sleepingCells` and configures real cells from the model. Checked by a test: after the
  change, sleeping grids measured at three widths from the kept texts have the sizes a fresh editor's have, and one scrolled to
  wakes with the fresh editor's attributes;
- cells made ahead (`warmCells`, real cell views styled with the old colours) are given back to the pool.

A font or size change, alone or together with a palette change, is not a recolour: `sync` styles and measures everything as before.
`restyleAllCells` is gone (its one other caller, a test, calls `recolour`). `TableOverlay.Counts` has `cellAnalyses`, `cellStylings`
and `recolours`.

**The other overlays on a palette-only change** (read from the code, then timed piece by piece in the probe on `bench.md`; each
piece under 1 ms of CPU in a debug build, nothing re-measured: 0 diagram renders, 0 CSV measurements, 0 formulas typeset):

- CSV/TSV cards: `applyPalette` sets the palette and `needsDisplay`; the layout is kept (`DataTableCardStyle` is font and line height).
- Formula cards: `MathOverlay.setPalette` shows the same layout in the new colour; `sync` finds every formula in its cache.
- `[TOC]` card: `apply(rows:palette:font:)` sets `needsDisplay` when the palette differs; rows are not rebuilt.
- Diagram cards: the theme is part of the card's identity, so each diagram is rendered again in the new theme (off the main thread,
  cached by source and theme: the second switch renders none) and its room comes from the rendered picture.
- HTML cards: `HTMLPageStyle` (palette and font) is part of the identity, so the page is loaded again in its web view and its height
  read again. This is the one overlay that re-measures on a palette change; changing it means colouring the page without
  reloading it (CSS variables set from outside a page whose scripts are off), which is not the same kind of split. Left for later.

**Tests** (`Tests/DownwriteTests/PaletteChangeTests.swift`, 6; 20 plain tables and the variety tables, awake and asleep): for
light→dark, dark→light, a theme within the appearance, and an imported theme replaced (`themeRevision` only): `TableOverlay.counts`
is exactly what it was plus one recolour and one styling per awake cell, at once and after settling (no cell analysed, no measure
asleep or awake, no layout, no wake, no cell made); every grid's column widths, row heights, table size, total height, frame and
cell frames are identical before and after; kept styled texts are kept; `layoutProblems()` is empty; a body cell's colour changed to
the new palette's; every awake cell's storage equals, attribute for attribute, the same cell of an editor opened in the new
palette, and every grid's sizes equal that editor's. Then the later checks above (width steps asleep, a wake). A font size change, a
font change, and a font size with a theme in one update: no recolour, every grid measured, every cell analysed, sizes and cells
equal a fresh editor's, and every grid's rows another height than before. `GridWarmTests`' "cells made ahead are dropped when the
style changes" now changes the appearance for real (calling `setPalette()` with the same palette is nothing).

**Mutations, run and seen to fail:**

- (i) re-measure on a palette change (`recolourIfOnlyThePaletteChanged` never acts, so `sync` restyles everything): the three
  "measures no grid" tests fail, 14 assertions (counts, geometry); the font tests pass, as they should.
- (ii) a font change treated as palette-only. As first written (`sameFont` always true) it failed **no** test of this file: a font
  change without a palette change never reaches the recolour, and `sync` still measured (E1's "text with settings" test, which
  changes size and theme together, did fail). The case was missing: a font size with a palette change in one update. With that
  test added the mutation fails it (a recolour, 0 grids measured, sizes not a fresh editor's; 27 assertions). The other form of the
  mutation, `sync` never restyling for a new signature, fails all three font tests (238 assertions).

**Probe** (`PerfProbeTests.testLookChanges`, as for E1; "before" is E1 as committed):

| change | before E1 | E1 | E1 + E2a | grids measured, cells analysed |
|---|---|---|---|---|
| appearance | 275 | 189 | 58 | 25, 1,060 → 0, 0 |
| theme | 276 | 192 | 58 | 25, 1,060 → 0, 0 |
| font size | 284 | 198 | 196 | 25, 1,060 (unchanged: E3c) |
| line height | 151 | 65 | 64 | 0, 0 |
| column width | 152 | 65 | 66 | 25, 24 |
| source view on | 128 | 39 | 38 | |
| source view off | 333 | 253 | 251 | (E3a) |

#### E2b as built (spike, kept)

**The facts first** (a plain `NSTextStorage` / `NSLayoutManager` pair, contiguous layout, 1,500 lines, a scratch program). An
`.editedAttributes` edit throws the layout of its range away whatever attribute was written: after adding `.foregroundColor`,
`.backgroundColor`, `.underlineColor`, a made-up key or `.font` to 2,000 characters in the middle, `firstUnlaidCharacterIndex()` is
the start of that range each time; a foreground colour over the whole text leaves it at 0 and laying out again costs 44 ms of the 57
the first layout did. TextKit does not look at what changed. So the cause is not ours: a palette change really does change the
colour of nearly every run, `StyleDiff` already writes only the runs that differ, and there is nothing less to write (the marks
compare by value, the paragraph styles are equal, `fixFallbackFonts` writes nothing).

**What it does now.** `StyleDiff.apply` classifies each differing piece as it finds it (`ColourOnly.differ`): the two attribute
dictionaries have the same keys, and every value that differs is one of TextKit's four colour attributes (`.foregroundColor`,
`.backgroundColor`, `.underlineColor`, `.strikethroughColor`), one of the editor's own `dw.…` attributes holding an `NSColor` on
both sides, or a drawn mark whose geometry is the same (`ColourBlindComparable.sameGeometry`: `FoldMark`, `CheckboxMark`,
`CalloutMark`, `FootnoteMark`, and `MathMark` with its width, ascent and descent, which the line-growth delegate reads). A font, a
paragraph style, a kern, a baseline offset, an attachment, a key on one side only, an `EmojiMark`: not a colour difference. When
every write of the diff is a colour difference it sets `DWLayoutManager.editChangesColoursOnly` around its one
begin/endEditing, and `processEditing(for:edited:range:changeInLength:invalidatedRange:)`, for an edit that is `.editedAttributes`
alone with no change in length, marks the text view for display and does not call `super`. One difference of any other kind
anywhere in the diff and the whole edit goes to TextKit as before. All three callers of the diff get it (`styleAll`, `styleSource`,
the incremental restyle); `style(lines:)` on a caret move writes the storage directly and is untouched. Seams:
`DWLayoutManager.colourOnlyEdits` (counter), `keepsLayoutOnColourEdits` (static, off = before).

**Criteria.**

1. Layout and pixels equal a fresh editor's: pass. `ColourEditTests`, seven documents (`callouts.md`, `fold-demo.md`,
   `export-demo.md`, `README.md`, `highlight-demo.md`, `math.md`, and a document of tables, fenced code, formulas, callouts, tasks
   and footnotes), window widths 960, 700 and 560 pt, light → dark and back, and Downwrite → Latte: every line fragment rectangle,
   used rectangle, glyph range and glyph location equal the fresh editor's and the ones before the change, the attributes equal,
   the text view's frame equal, and the whole text view drawn into a bitmap is byte for byte the fresh editor's (two renderings
   compared with each other, 0 differing pixels).
2. A real edit right after: pass. With nothing between the colour edit and the edit (no layout asked for, no draw): a character
   typed, seven lines put in at once (a table, code, a formula), two undos, a caret move with a delete; each followed by a
   comparison with a fresh editor of the resulting text, all seven documents at 960 and 560 pt. Two things the comparison had to
   allow, both there with the change switched off too (`DW_E2B_CONTROL=1`): positions equal to 0.001 pt (a line laid out alone sums
   its advances in another order: 83.229609375 against 83.22960937500001), and the extra line fragment's *used* rectangle, which
   starts at the indent of the typing attributes at layout time.
3. `TypingStabilityTests` 17, `IncrementalRestyleTests` 7, `StyleDiffTests` 6, `StylerTests` 49, `DrawingTests` 32,
   `SettingsChangeTests` 11, `PaletteChangeTests` 6, `HighlightEditorTests` 15, `MathEditorTests` 18: pass, but for
   `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme` (radix-light's tick; the known failure of this machine).
4. No assertion or exception in those runs; `textLayoutManager` is not touched.
5. Never taken for a colour change: pass, after the first test written for it turned out not to test it. A change of size, line
   height, font or column width through the settings passes whatever is classified (the settings path lays the text out again for
   its own reasons), and so does a caret move into hidden syntax (not through the diff). What only the classification decides is a
   restyle that changes fonts with no setting changed on lines no key touched: the source view on and off, and a fence opened
   above the whole text. `testTheSourceViewAndAFenceOpenedAboveAreNeverTakenForAColourChange` is that; the settings test stays as a
   check of the outcome.
6. The gain: pass. Probe (`PerfProbeTests.testLookChanges`, `bench.md`, view in the middle, debug build, CPU ms; "layout after" is
   `ensureLayout(forBoundingRect: visibleRect)` right after the change, what the next draw paid):

   | change | the change itself | layout after, before | layout after, now | first unlaid character after the change |
   |---|---|---|---|---|
   | appearance | 64.9 → 67.7 (noise) | 29.8 | 0.0 | 0 → 86,258 of 86,258 |
   | theme | 64.7 → 66.5 | 29.9 | 0.0 | 0 → 86,258 |
   | font size | 135.2 → 134.6 | 29.9 | 29.8 | 0 → 0 (not a colour edit, as it should be) |
   | line height | 65.4 → 65.2 | 30.0 | 29.6 | 31 → 31 |

   Not measured in the real app (one probe per spike): the 60–90 ms of an appearance switch there is this layout, and it should
   go, but that figure is owed.

**Mutations, run and seen to fail:**

- everything is a colour difference (`ColourOnly.differ` returns true): the source-view-and-fence test, 32 assertions (line
  fragment 0 already differs), the edit-after test (frames, line fragments), 12 assertions of `testWhatCountsAsAColourDifference`,
  and "a font among the colours". The settings test passes, see 5;
- every edit handed to TextKit (`keepsLayoutOnColourEdits` false): "the edit was one of colour alone" in the edit-after test (and
  the layout-is-kept assertions read the same counter and `firstUnlaidCharacterIndex`);
- no redraw asked for (`needsDisplay` removed from `processEditing`): "the text is drawn again in its new colours". As first
  written this assertion read the view's `needsDisplay`, which is false on a layer-backed view whatever was asked, and then counted
  `draw` calls after `window.displayIfNeeded()`, which draws nothing in the harness: it failed on the unmutated code both times. It
  now asks the layer (`layer.needsDisplay()`);
- a checkbox of another size is "the same" (`CheckboxMark.sameGeometry` returns true): 2 assertions of
  `testWhatCountsAsAColourDifference`.

**Not sure of.** That nothing inside `NSLayoutManager` keeps a colour between an attribute edit and the next draw rests on the
pixel comparison (text, underlines, marks, code cards, selection not included) and on reading no documentation: it is private
behaviour. Temporary attributes are not used by the editor. A colour-only restyle after a keystroke (a `/*` typed above code turns
the lines under it comment-coloured) now also keeps those lines' layout and redraws through the `needsDisplay` above; the tests
cover the mechanism, not that sequence by name.

### E3. Tables are measured only when their own text or the font changed (cause 2; source view off, paste, undo)

(a) Leaving the source view: grids hidden for the source view keep their models and sizes (awake or asleep), and coming back
re-syncs only those whose block changed meanwhile. (b) An edit that adds or removes lines above a table (paste, its undo) keeps that
table's grid and its sizes: match grids to blocks by model equality before position (the rule `DiagramOverlay` has for cards), which
also closes the gap recorded in the last review ("a table added or removed above re-measures every later sleeping grid"). (c) A
bounded cache of `analyzeTableCell` by the cell's UTF-16 units (as `DataTableSyntax.table(for:)` has for fences) for the cases that
must style again: a font change, and undo of delete-all, which brings 1,060 cells back with the texts they had.
Expected: source view off 182 → about 75 (−105 tables, −28 E1; what is left is restyle 29 and layout 44); paste 184 → about 130
and its undo 107 → about 70 (−57 to −83 tables; the layout of the pasted text and of the prefix stays); font 196 → about 130 (−35
E1, −25 to −30 analysis of cells; the measuring and the layout stay); undo of delete-all 210 → about 180.
Verify: counters per case (measures, cell analyses), sizes equal to a fresh editor's after each operation, `layoutProblems()` empty,
the canonical-equivalence case (NFC next to NFD cell text) for the cache. Mutations: drop the model match; key the cache by `String`.

#### E3a as built

**What the source view did to the grids.** `TableOverlay.gridBlocks` is empty in the source view, so the first `sync` there removed
every grid (`grids.removeLast()` until none was left: the views released, their cells' text systems taken apart in `deinit`), and
the `sync` on the way back made 25 new grids and measured each in full with the measuring cell: 1,060 `analyzeTableCell`, 1,060
stylings, 25 grid measurements on `bench.md`, for tables whose text had not changed.

**What it does now.** The first `sync` of the source view puts the grids away (`TableOverlay.shelve` → `shelved`): each gives the
keyboard back if it had it, leaves the text view and is put to sleep by `TableGridView.putAway()`. `grids` is empty as before, so
nothing in the source view finds a grid (no room reserved, no focus, no placement, the self-test's "no table grids in the source
view" holds). A grid that waits keeps its model, column widths, row heights, table size, total height, the width it was measured
for and, if it was asleep, what it kept of its cells (`sleepingCells`). It keeps no cell view: an awake grid's views and the ones
made ahead are taken apart there, not given to the pool, so `liveCellViewCount` in the source view is the pool and the measurer,
what it was (the test compares the two). The first `sync` after the source view takes the same grids back and then runs the loop
every sync runs, so a grid is styled and measured only if its table's model differs (edited in the source view), and laid out for
the width if the column changed. Later syncs in the source view return before the style signature is read, so `lastSignature`
stays the font the waiting grids were measured with: a font or size chosen in the source view measures every grid on the way back
(`restyle`), a palette chosen there measures none (the recolour path of E2a; waiting grids are asleep, so there is nothing to
recolour). Grids are still paired with tables by their order here (E3b changes that): a table added or removed in the source view
measures the ones after it.

The grids near the screen wake on the way back as they do when a document opens (`updateAttachment`: their cells are made and
styled, 24 on `bench.md`), since a waiting grid has no views. Giving them to the pool instead would save making them again but
would hold up to 150 more cell views in the source view than before; not done.

Seam: `TableOverlay.keepsGridsThroughSourceView` (false: forget the grids on the way in, the old behaviour; the probe's "before").

**Tests** (`Tests/DownwriteTests/TableKeepTests.swift`, 5, on 20 plain tables and the variety tables): into the source view and
back, the same grid objects, no sleeping grid measured, styled or laid out, only the grids near the screen woken and only their
cells styled, every size and frame as before, kept styled texts kept, and in the source view no grid, no room, no cell view in a
waiting grid and no more cell views alive than the pool and the measurer; a cell edited in the source view measures that one grid
on the way back (16 stylings), a table removed and one added there end as a fresh editor has them; a font size chosen there
measures every grid, with other row heights; a palette chosen there measures none; a column width chosen there is followed. Each
ends with `assertLikeAFreshEditor`: as many grids, each showing its table, sizes, frames, asleep and attached as in an editor
opened on that text with those settings and scrolled to the same place, every awake cell the same attributed text, the text as
tall, `layoutProblems()` empty. `EditorLifetimeTests.testClosingInTheSourceViewReleasesTheGridsThatWait`: closed in the source
view, the coordinator, overlay, text view, every waiting grid and every cell view, storage and layout manager they had are released.

**Mutation, run and seen to fail:** the grids forgotten on the way in (`keepsGridsThroughSourceView = false`): 4 of the 5 tests
fail, 41 assertions (25 sleeping grids measured again, 404 stylings, new grid objects; the font test fails on identity, the
column-width test passes, as it should: it asserts only that the width is followed). Not run as a mutation: recording the style
signature while the grids wait (the font test is what would catch it).

Found on the way, not changed: with the caret at the very end of a document that ends in an empty line, the text view is 33 pt
taller than a fresh editor's (the extra line fragment takes the typing attributes' height); the same with the old behaviour.

#### E3b as built

**What was there.** `sync` paired grid *k* with table *k*. A table added or removed in the middle therefore handed every later
table another table's grid: each differed from its new model, so each was styled and measured again (asleep: the measuring cell
over every cell), and the last grid was dropped or a new one made at the end. Text without a table pasted above changed no index
and measured nothing; the 57 to 83 ms of the paste rows are a pasted stretch with tables in it.

**What it does now.** `TableMatching.match` (Core, pure, `Sources/DownwriteCore/TableMatching.swift`) says which grid each table of
the new text keeps, and `sync` builds the new list from it; a grid no table kept gives the keyboard back and leaves, a table with
no grid gets a new one. A table takes, in this order:

1. the grid that showed the same table at the place this one comes from: the grid's `sourceRange` (the table's range at the last
   sync), moved through the edit recorded since (`EditorCoordinator.editedSinceStyle`, the storage's own edits, as one
   replacement), is this table's start, and the cells are the same units. This is what tells two tables with the same cells apart;
2. between those pairs, in order: a grid with the same cells (the stretch's first and last tables first, then the first grid left
   that fits, looked up by a hash of the units so many different tables cost one hash each);
3. between those, in order: a grid left over, which is the table edited in place: it keeps its grid, its cells and the keyboard.

Pairs never cross, so the grids stay in document order. Only a grid whose model has the same units as its table keeps its sizes:
`sync` compares again (`TableModel.hasSameUnits(as:)`, not `==`, which is canonical equivalence) and styles and measures the rest.
Back from the source view the places are unknown (rule 1 is skipped), so twins pair in order there. `DiagramOverlay`'s rule
(same line, then nearest with the same source, then the card left at the line) is the same idea; grids are an ordered list, not a
dictionary by line, so this one is written for order.

Departure from the brief: "match by model equality before position" alone cannot keep the right grid when the first of two tables
with the same cells is deleted (both grids fit the survivor), so the place moved through the edit comes first. Without an edit
(rule 1 off) the survivor takes the first grid, in order.

Seam: `TableOverlay.matchesGridsByTable` (false: by order alone, the old behaviour; the probe's "before").

**Tests.** Core `TableMatchingTests` (9): units not canonical equivalence (NFC next to NFD: equal as `String`s, not the same
units, another hash); nothing edited; text and tables added and removed above; twins pair in order with and without places; the
survivor of two twins keeps its own grid, and undo gives the first a new one; a table edited in place keeps its grid, with a twin
above it and when it becomes a twin; pairs never cross (2,000 random lists); an oracle (3,000 random edits that remove and add
whole tables among up to eight, three of five kinds the same: every surviving table keeps exactly its own grid); 400 different
tables in one stretch. App `TableKeepTests` (5 more): a table pasted above with two lines measures only itself (exact `Counts`:
one sleeping measure, four stylings, four analyses), every other grid the same object with every size and kept text, and the
paste undone leaves the same grids unmeasured; a table removed measures nothing (`Counts` equal) and undone measures the one that
came back; two tables with the same cells keep their own grids through a line above, between and below and a table pasted and
removed, the second keeping the first responder cell, its selection `(1, 2)` and marked text, the first never having a selection
or marked text; the first twin deleted while the second has the keyboard: the survivor is the second's grid, cell and selection,
and undone the first has a new grid and no keyboard; typing in one twin's cell keeps its grid and leaves the other's cells
untouched. Each ends like a fresh editor (`assertLikeAFreshEditor`), `layoutProblems()` empty.

**Mutations, run and seen to fail:**

- by order alone (`matchesGridsByTable = false`): 3 app tests, 28 assertions (pasted above: every later grid measured; removed
  above; the first twin deleted takes the keyboard from the second). The Core tests pass, as they should (the function is unused);
- the places ignored (rule 1 off): Core, 588 assertions in the oracle and the survivor test; app, the deleted-twin test (8);
- crosswise (rule 1 off, no first/last shortcut, the *last* grid with the same cells instead of the first): Core, 8,999
  assertions in 6 of 9 tests; app, 3 tests, 26 assertions (twins swap grids; the keyboard's table loses its grid).

Not changed: `TableGridView.cellTextChanged` and `TableCellView.configure` still compare with `String` equality, so a cell retyped
in another normalisation is not written back; that is older than this change.

#### E3c as built

**What it is.** `TableCellAnalysisCache` (Core, `Sources/DownwriteCore/TableCellAnalysisCache.swift`): the result of
`MarkdownAnalyzer.analyzeTableCell` by the cell text's code units. The key hashes the text's UTF-8 bytes and compares them
(`HighlightCache.sameUnits`), never `String ==`/`hash`. One per `TableOverlay` (`cellAnalysisCache`), so per editor and on the main
thread only; the analyzer itself got no state and stays as usable off the main thread as it was. `TableCellView.restyleCell` asks
`TableOverlay.cellAnalysis(of:typing:)`: a cell that has the keyboard is analysed directly and not kept (every key is a text that
does not come again), every other cell (a grid's own, one made ahead, the measurer) goes through the cache. Emptied by
`releaseCells()`, which `windowWillClose` calls, and never filled after the window closed.

**The bound.** Two generations: a text found in the older one moves to the newer, and when the newer holds `generationEntries`
(1,536) texts or `generationUnits` (96,000) units the older is dropped. So a document keeps every cell while it has at most 1,536
different cell texts, and at most 3,072 texts and 192,000 units are ever held; a text over 512 units is not kept (one long cell
must not push hundreds of short ones out). 1,536 because `bench.md` has 1,060 cells (621 different texts) and a generation must
hold a whole document's for a font change to find them all; twice that as the ceiling is the price of dropping without a list of
ages. A cell with nothing to style (most) is kept as its length alone (`MarkdownAnalyzer.plainTableCell(length:)` makes the
analysis again, equal by construction: an entry is plain only if the analysis `==` that); others keep the analysis itself.

**Memory on `bench.md`** (probe, heap in use before and after a cache is filled with the 1,060 cells, the analyses made
beforehand): 621 texts, 6,294 units, **49,296 bytes**. The editor's own cache held the same 621 texts after the probe's edits.

**Tests.** Core `TableCellAnalysisCacheTests` (5): what it returns equals the analyzer's for 17 kinds of cell, three rounds, each
analysed once; an NFC text next to its NFD twin, both orders, each gets an analysis of its own length, and U+212B next to U+00C5
(the same length) are two keys; bounded (20,000 different texts: never over twice a generation in texts or units; by units with
long texts; a text over the longest is analysed every time and never kept; `removeAll`); a document's cells all stay (a full
generation styled four times: one analysis each); what is used stays through the generations and what is not goes. App
`TableKeepTests` (3 more): a font size change analyses no cell (`cellAnalyses` unchanged, a hit per cell, every grid measured,
like a fresh editor, also with the variety tables on screen); everything deleted and undone analyses no cell, every table back
like a fresh editor; the cache is the editor's own (a second editor on the same text analyses as many cells as the first), typing
in a cell analyses every key and keeps none of the texts, and closing the window empties it. `PaletteChangeTests`' font tests now
count analyses and hits together.

**Mutations, run and seen to fail:**

- keyed by `String` (`==` and `hash` of the text): Core, 16 assertions in the canonical-equivalence test and the equality test
  (`café` and `cafe` + U+0301 are in its list). **No app test failed**: the NFC and NFD cells of the variety tables are plain, and a
  plain analysis of the wrong length styles the same. The Core tests are what guards the key;
- unbounded (the older generation never dropped): Core, 28,911 assertions (the bound test, and "what is not used goes").

#### E3: probe

`PerfProbeTests.testEverydayEdits` (debug build, `bench.md`, view in the middle, CPU ms of the synchronous call, median of 5, of
11 for the font; "before" is the same build with the three seams off, which is the behaviour at bbe3f98):

| operation | before | after | grids measured, cells analysed (before → after) |
|---|---|---|---|
| source view off | 259.7 | 129.5 | 25, 1,060 → 0 asleep and the 1 that wakes, 0 (24 hits) |
| paste 200 lines in the middle | 312.3 | 237.0 | 17, 687 → 4 (the pasted tables), 0 (160 hits: the pasted lines are a copy of lines 800 to 1,000) |
| undo of that paste | 165.1 | 95.6 | 13, 537 → 0, 0 |
| font size step | 228.6 | 161.7 | 25, 1,060 → 25, 0 (1,060 hits) |
| delete all | 11.3 | 10.7 | |
| undo of delete all | 393.9 | 327.4 | 25, 1,060 → 25, 0 (1,060 hits) |

The real-app longest blocks are measured separately.

### E4. `[TOC]` card: draw what is visible, and shrink its surface

(a) `draw` works out the rows from the dirty rect (rows are a fixed height) and measures only those. Expected: 0.47 → under 0.1 ms a
call. (b) Spike (one hour): what makes Core Animation back the card with a drawable (the layer is 1,756 pt tall). Try the card as
row-band subviews of at most a few hundred points, only the bands near the screen in the hierarchy; measure IOSurface with vmmap.
Kept only if the surface total drops by at least 6 MB with the card on screen, and the card looks the same pixel for pixel, clicks
and VoiceOver rows unchanged (`TOCCard` tests). If not, record and leave the card as it is.

#### E4a as built

**What it did.** `TOCCardView.draw` ran every row through `size(withAttributes:)` to place its box, and only then asked whether
the box touched the dirty rect: 62 measurements a draw on `bench.md`, for the one or two rows a scroll step uncovers.

**What it does now.** Rows are a fixed height, so `rowsToDraw(in:)` is arithmetic: the rows whose row, grown by `drawSlack` above
and below, touches the dirty rect. Only those are measured, and whether each is drawn is still decided by its measured box, the
test the old drawing made. The slack is there because a box is the measured line centred in its row and sticks out of the row when
the line is taller than it (a fallback font for another script; a font with a very tall line): half a row, or half the font's own
line height if that is more. That covers the font's own line whatever its height (Zapfino's is taller than two rows, and is a
test) and a fallback font's line up to twice the row's height, 3.2 times the font size; a fallback line taller than that would be
missed by a partial redraw of the next row but one (not measured which fallback fonts, if any, are that tall). A measured size is kept per row (`titleSizes`, filled as rows are drawn) and dropped when the rows or the font change; a
palette or a width changes no size. So a scroll down the card measures each row once and a second pass none. Nothing else reads a
title's width: click targets and the VoiceOver frames are the row rectangles, full width, as before.

Seams: `rowsMeasured` (counter), `measuresEveryRowOnDraw` (the old drawing: every row, nothing kept; the tests' reference and the
probe's "before").

**Departure from the brief.** "A full draw against the union of 20 pt strip draws" is not pixel-identical for the *old* drawing
either: CoreText rasterises a line cut by the clip a little differently, 12 of 1.26 million pixels at 20 pt strips (1x), all at
glyph edges on strip boundaries. So the tests compare like with like, the new drawing against the old for the same rects, byte for
byte, and against one full draw only loosely (under 250 pixels; a missing row is more).

**Tests** (`TOCCardTests`, 7 more; a 62-row card on its own, with a blank heading, titles too long for the column, CJK, Thai, an
emoji and combining marks, drawn into a bitmap with the context clipped to each rect as AppKit clips a partial redraw): a full
redraw, light and dark, 1x and 2x, and the "No headings" card are byte for byte the reference's, also drawn a second time from the
kept sizes; strips of 1, 7, 20, 24, 33 and 100 pt at several offsets against the rows, 1x and 2x, are the reference's for the same
strips, and each 20 pt strip alone on a card that has drawn nothing; a Zapfino card (a line taller than the row) in strips; a 20 pt
strip measures at most 3 rows wherever it is, a pass over the card measures each row once, a second pass and a rect off the rows
none; a palette and a width measure nothing, a font and new rows measure again, each equal to a fresh card; which heading a click
selects at the top edge, in the top and bottom padding, at each row's top edge, just above its bottom edge, exactly between two
rows and in the left and right padding, before any draw, after a strip and after a full draw; the VoiceOver rows (count, labels,
role, parent, frame of each of the 62 rows, press) at the same three moments.

**Mutations, run and seen to fail:**

- every row measured (`rowsToDraw` returns all rows): the counter test, 149 assertions; the pixel tests pass, as they should;
- the range one row short at the bottom (`- 2` for `- 1`): 4 tests, 60 assertions (full redraw, strips, Zapfino, kept sizes);
- the range one row short at the top (`first + 1`): the same 4 tests, 62 assertions;
- no slack: the Zapfino test alone (3 assertions); nothing else has a line taller than its row;
- sizes not dropped on a font change: the kept-sizes test (3 assertions).

**Probe** (`PerfProbeTests.testTOCCardStripDraw`; debug build, the 62 rows of `bench.md` at 15 pt, 720×1,508 pt, 75 strips of 20 pt
at 2x, median CPU ms of one strip's `draw`): every row measured **0.743** (62 rows a draw); now, nothing measured yet **0.050**
(0.83 rows a draw); with the sizes kept **0.042** (0 rows). What is left is the card's fill and stroke and drawing the one or two
titles.

#### E4b as built (spike, kept; not as row bands)

**The cause.** It is not the card's height and not a special path for large layers. On this system (macOS 27, a 4K display at
2x) the backing store of *every* view that draws is such a surface: an IOSurface named `CA Whippet Drawable`, shared with the
WindowServer, in the window's pixel format (`RGhA`, half-float, 8 bytes a pixel), the size of the view's visible part. The window's
own 1880×1376 px surface (19.8 MB) is the text view and everything flattened into it; `TOCCardView` overrode `draw(_:)`, so it got
a second one for its visible 729×573 pt. Measured in the real app (release build, own bundle ID, `bench.md`, 12 s after launch, no
events; scratch switches read from the environment, removed again):

| variant | IOSurface | surfaces |
|---|---|---|
| as it was | 32.8–33.5 MB (4 runs) | 1880×1376 (19.8 MB) + 1458×1147 (12.9 MB) |
| card frame capped at 400 pt | 32.7 | the same two: the view does not clip, its rows were drawn past its frame and the surface followed what was drawn (screenshot) |
| `wantsLayer = true`, `.onSetNeedsDisplay` (as `DiagramCanvas`) | 32.7 | the same two |
| `draw(_:)` returns at once (nothing drawn, card invisible) | 19.8 | the window's alone |
| `canDrawSubviewsIntoLayer` on the text view | 20.0 | the window's alone (not pursued: it flattens every subview, the grids' cell text views included) |
| the text view draws the card, the card's `draw(_:)` draws nothing | 19.8–20.0 | the window's alone |

So (a) is answered (no: height is not it, and an earlier run with a 132 pt card, `first60.md`, already had a 1458×283 px surface
of its own), (b) changes nothing but for the flattening switch, and (c), row bands, would only have cut the same kind of surface
into pieces: each band a surface of its own at 8 bytes a pixel, their sum on screen at least the 12.9 MB. What removes the surface
is the card not being a view that draws.

**What it does now.** `TOCCardView` has no `draw(_:)`: its drawing is `drawCard(_:)` (the E4a routine, unchanged), called by
`EditorTextView.draw` after the text, the copy controls and the drop marker (`drawHostedCards`), with the context moved to the
card's frame, for each `TOCCardView` among its subviews that `isDrawn` (not `isHidden`, not parked) and whose frame, grown by
`drawReach` (a title taller than its row), touches the dirty rect. The card is drawn into the text view's own store, which
covers that part of the window anyway. The view itself stays, for clicks, cursor rectangles, the accessibility rows and its frame.
Since the text view cannot know when the card's picture changes, the card says so (`hostNeedsDisplay` →
`EditorTextView.cardNeedsDisplay(in:)`): new rows, palette or font (`apply`), a new origin or size (the old rectangle and the new),
`isHidden`, `alphaValue` (parking is an alpha of 0, which hides nothing the text view draws, so `isDrawn` reads `isParked`), and
going into or out of the text view. Seams: `EditorTextView.hostedCardDraws`, `onCardInvalidated`.

**Criteria.**

1. IOSurface with the card on screen down by at least 6 MB: pass. 32.8–33.5 → 19.9 MB (two runs, 19.9 both; one surface), the
   12.9 MB surface gone whole; `footprint` 104–105 → 91 MB in the same runs.
2. The card's picture: the E4a pixel tests pass unchanged but for the name of the call (`drawCard` for `draw`): the routine is the
   same. In the window: a capture of the whole window before and after (`screencapture -l`, 1880×1480 px, two launches each, the
   two of a kind identical to the pixel) differs in 685 pixels, each by one level of 255 in one channel; 316 of them are in the
   document's title above the card, which this change does not draw, the rest along glyph edges down the window. One surface or
   two is composited a hair differently; nothing the eye can find (looked at both).
3. Click targets and VoiceOver rows: `TOCCardTests` (22, the 20 there before unchanged), `TOCTests` 16, `OpeningTests` 8,
   `EditorLifetimeTests` 3, `FoldTests` 74 pass; `LiveResizeTests` 8 too (parking).
4. Scrolling draw cost: `PerfProbeTests.testTOCCardStripDraw` 0.037 ms a strip with nothing measured yet, 0.031 with the sizes
   kept (E4a recorded 0.050 and 0.042 for the same routine: not worse). The probe times the card's routine; what the text view
   adds around it (a loop over its subviews, a transform) is not in it and was not measured on its own.

**Tests** (`TOCCardTests`, 2 more and one check): the card class has no `draw(_:)` of its own and asks for no layer; in an editor,
the text view's own picture has the card's fill over the whole inside of the card's frame and the first title's ink, the page just
under the frame, and the page in the frame while the card is parked, hidden, or out of the text view; and every change (a heading
renamed, the appearance, a line typed above, the caret on its line and off it, parked and shown, taken out and put back, a new
height) asks the text view for a rectangle that contains the card's frame, the old one too when it moved or hid.

**Mutations, run and seen to fail** (13, each alone): the text view does not draw the cards; `isDrawn` ignores parking; ignores
`isHidden`; the card drawn 6 pt off; `apply` asks for no redraw; nor `isHidden`; nor a new origin; nor the old rectangle on a move;
nor `alphaValue`; nor leaving the text view; nor entering it; nor a new size; a `draw(_:)` on the card.

**Not sure of.** Nothing was typed or scrolled in the real app with this build (the measurement needs no input, and none was
sent): that the card follows an edit, a fold and a scroll on screen rests on the tests above, which see what is asked to be drawn
again and what a full redraw draws, not the window. That a view without `draw(_:)` gets no backing store is observed, not
documented. Other cards that draw (formula cards, CSV cards, diagram canvases, the grids' cells) each have such a surface while
they are near the screen; none was on the first screen of `bench.md`, and they were not looked at here.

### E5. Corner resize below the column width (cause 3)

The cost is contiguous layout of the prefix at every width step: 24–31 ms a step in the middle of bench.md, so about 35 fps in that
1.2 s stretch at best, whatever else is removed. Two parts. (a) Cheap and certain: do not let repositioning ask for more than the
placement reach during the drag (the 366 ms of `TableOverlay.reposition`/`DiagramOverlay.reposition` in the long frames, of which
`reservedHeightsChanged → ensureLayout` 66), and coalesce so that one frame draws one width, not 2–6. Expected: long frames from
100–171 ms to about one layout each (30–50 ms). (b) Spike (two hours, kill criteria written before it starts): non-contiguous layout
only between `viewWillStartLiveResize` and `viewDidEndLiveResize`, with the view anchored to its first visible character, and
contiguous again (one full layout) when the drag ends. DW-024 ruled non-contiguous layout out for *typing*; nobody types during a
drag. Kill: the visible text moves by a pixel against the anchored character during the drag in `LiveResizeTests`' recording; the
height estimate makes the scroller or a card jump; anything about typing changes. If killed, (a) is what this change delivers and
the floor is recorded.

#### E5a as built

**Investigation first (nothing in the product's behaviour was changed by this item; what it leaves is the findings, a probe, two
counters and the tests).** Sources: the real-app sample of the drag (`ops2/out/resize-mid-bench-z1-resize.sample`, 1 ms, main at
85cc24f) read again by call path, and an in-process drag (`PerfProbeTests.testLiveResizeBelowColumn`: `bench.md`, 1096 pt window,
view in the middle, `viewWillStartLiveResize`, background layout off as in event-tracking mode; each step sets the frame, asks for
the layout the draw asks for, runs the four overlays' `reposition` one by one, then the run loop). Debug build, CPU ms.

**(2) Several width steps in one frame: AppKit's and Core Animation's, not ours.** In the sample every width step enters as
`-[NSWindow(NSWindowResizing) _resizeChangedForDirectTouch:…]` (a gesture recogniser's action, one per mouse event) →
`_setFrameCommon:display:fromServer:` → `_layoutViewTree`, which is where our `setFrameSize` runs; that path draws nothing. All of
`EditorTextView.draw` (633 of 633 samples) is under `CA::Transaction::flush_as_runloop_observer` → `CA::Layer::display_if_needed`
→ `-[NSViewBackingLayer display]`: the ordinary commit at the end of a turn of the run loop. Nothing of ours calls `display` or
`displayIfNeeded` on a width step (the one `displayIfNeeded` in the sources is the table grid's own column-drag loop;
`-[NSWindow displayIfNeeded]` is 5 samples). In process the same: `setFrame(display: false)` draws 0 times, the overlays' reposition
0 times, and the next turn of the run loop draws once (`EditorTextView.drawCount`; a test). So "2–6 draws in one long frame" is 2–6
resize events, each handled in its own turn and each followed by its own commit, between two display-link callbacks on a main
thread that is busy 25–30 ms a step. To draw one width per refresh the editor would have to hold back the frame AppKit has already
given its view (the container not following the view), which is the fight the brief rules out. Not changed. Whether those commits
reach the screen as frames of their own is not known from the frame log (it logs display-link callbacks, not presented frames).

**(1) What repositioning asks for.** Steps between 780 and 758 pt (the app's drag turns at 757), where no card's room changes:

| per step (median of 42) | CPU ms |
|---|---|
| layout from the start to the bottom of the view (the standing cost; charged to whoever asks first) | 27.25 |
| `DiagramOverlay.reposition` (the reach's extra screen of layout, 3 CSV cards measured) | 1.80 |
| `TableOverlay.reposition` (12 sleeping grids up to the reach measured from kept sizes, 1 awake) | 0.43 |
| `MathOverlay`, `TOCCardOverlay` | 0.06, 0.02 |
| the run loop after it (the draw's commit, the scheduled reposition finding nothing to do, the math column check) | 7.16 |

After the reposition the first character not laid out is 42,860 of 86,258 (the reach is 42,851): nothing is asked past the reach,
no storage edit, no layout of the rest, no formula typeset, no grid past the reach measured. So where no room changes the
repositioning is 2.3 ms of a 37 ms step and already keeps to the reach.

Steps that change a grid's room (a drag on to 620 pt and back in 8 pt steps: 68 storage edits in 80 steps, 44 steps): `TableOverlay
.reposition` is 42 ms a step (median; max 63). All of it is `reservedHeightsChanged` → `finishLayoutAfterLiveResizeEdit` →
`ensureLayout(for: container)`: the text past the reach laid out at once after the restyle. This is the 66 ms of
`reservedHeightsChanged → ensureLayout` in the app's sample (42 of the 99 samples under `TableOverlay.reposition`), and it is the
one thing in a step that goes past the reach. **It cannot go**, measured again: with the layout after the edit limited to the
reach, or left out, the layout of the text above the view becomes 1,119 ms a step (median; 1,122 with nothing; 25 with the full
layout), the TextKit behaviour CLAUDE.md records. So a step that restyles lays the whole text out once, and that is the cheapest
known. (A pass can restyle twice, CSV rooms from `DiagramOverlay` and then grid rooms from `TableOverlay`, each followed by that
layout; the second should find only its own lines to fill. Not measured apart.)

Left, small, not done: `remeasureTablesIfWidthChanged` measures every cell's unwrapped width again on each width step for the CSV
cards up to the reach (`DataTableCardLayout.init` → `unwrappedWidth`; the 26 ms of the app's drag, part of the 1.8 ms above);
with at most 8 columns the font does not depend on the width, so those widths could be kept from the card's last layout. The
measurements of the sleeping grids up to the reach (the 31 ms of `TableGridView.relayout`) are the grids *above* the view, whose
room decides where the text in view is; they are measured from kept sizes (54 cell layouts in 529 grid measurements).

**That leftover, done after E5b:** `DataTableCardLayout` keeps every shown cell's unwrapped width (`cellWidths`) and a layout made
for another width takes them from the card's last one (`init(…reusing:)`) when the style, the font size and the wrapping are the
same; a table of more than 8 columns, whose font follows the width, is measured again when its font changes. `DiagramOverlay
.reposition` in the probe above: 1.80–1.89 → 0.75 ms a step (3 CSV cards up to the reach). `CSVCardTests
.testAWidthChangeKeepsTheCellsUnwrappedWidthsWhereTheFontStays` (counter `tableCellWidthsMeasured`; a 2-column and a 30-column
card through three widths, each layout equal to one measured from nothing). Mutations, run: never reusing fails it (66 cells
measured for 60, 6 for 0); reusing whatever the font size fails it (0 for 60, and the wide card is not a fresh one's layout).

**So for the worst frame:** the floor of a step below the column width is the layout of the text above the view (E5b's question),
plus one layout of the rest in the steps where a room changes; repositioning adds about 2 ms.

**Code:** `EditorTextView.drawCount` and `liveResizeFullLayouts` (counters), a note at `finishLayoutAfterLiveResizeEdit` with the
measurement; `PerfProbeTests.testLiveResizeBelowColumn`.

**Tests** (`LiveResizeTests`, 2 more, the mixed document of about 1,700 lines, view in the middle, background layout off):
- a drag 776 → 600 → 772 in 20 steps, each step's reposition run by hand with no draw between the width and the check: the width
  step starts the layout again; where nothing is restyled the first character not laid out is at most the reach (+2,000) and no
  layout of the rest ran; where a room changed it did (said so, with the reason); no grid past the reach is measured in the step
  (its `maxTableWidth` is what it was) and it is out of sight; grids within the reach follow the column; grid measurements in the
  step are at most the grids within the reach (plus one per grid woken), CSV measurements at most the CSV blocks within it; the
  cards in view have no `layoutProblems(lines:)`, and every card near the screen is where an editor taken through the same widths
  outside a live resize has it. After `viewDidEndLiveResize`: every card shows, and every card's frame, every grid's width and
  height, the rooms (`preview.heights`) and the text's height equal an editor opened at the final width; `layoutProblems()` empty.
  (The reach moves with the text when a room changes, so a step is held to the further of the reach before it and after it.)
- a width step draws nothing in `setFrame` nor in the reposition, and at most twice in the turns after it.

**Mutations, run:**

- everything placed during the drag (`placesOnlyNearCards` ignores the live resize): fails the new drag test and the existing
  top-of-document test, 6 assertions;
- the end-of-drag reposition left out (`viewDidEndLiveResize` only unparks): fails the existing top-of-document test (85
  assertions) and **not** the new one: in the middle the cards are placed anyway. Most likely (read from the code, not traced)
  a layout after the drag ends reports its completion and `layoutManager(_:didCompleteLayoutFor:atEnd:)` schedules a reposition
  that is no longer held to the reach. The existing test is the one that guards the line. Not strengthened here.

#### E5b (spike, dropped: criteria 1, 2 and 3 fail)

Tried 2026-11-28, about 15 minutes of the two hours: the measurements below settled it before any product code was written. No
code and no test is kept; the probes were temporary (`PerfProbeTests`, reverted). Debug build, CPU ms, `bench.md` (86,258 units,
69,769 pt tall at 720 pt).

**What TextKit 1 does.** A bare text system (the editor's styled text in a plain `NSLayoutManager`, one container, no text view,
no delegate), the container's width stepped 720 → 698 → 720 in 2 pt steps, each step asking for the line of one character and
the 800 pt below it:

| per step (median of 44) | contiguous | non-contiguous |
|---|---|---|
| character in the middle | 17.5 | 1.9 |
| character 600 from the end | 32.4 | 0.29 |
| first character not laid out after the step | the end of what was asked | 0 (the prefix is a hole) |

So yes: with `allowsNonContiguousLayout` a width change does not lay out the prefix; the range asked for is laid out alone. But:

- **The position of that range is an estimate, and a poor one here.** The middle character sits at y 9,436 while the prefix is
  a hole (36,350 laid out), the last screen at 18,732 (69,478), and the used height is 21,866 for a text 69,946 tall: TextKit
  estimates the unlaid text from its length, and this text keeps much of its height in paragraph spacing (the rooms of cards
  and grids) and little in hidden lines. TextKit 1 has no way to be told a height for text that is not laid out.
- **Switching it off throws the whole layout away.** After `allowsNonContiguousLayout = false` the first character not laid out
  is 0 even when everything was laid out a moment before, and the layout that follows is a full one (32.3 ms bare, where a
  step in the middle is 17.5). The end of the drag therefore always costs one layout of the whole document at once.

**What `NSTextView` does on top (the editor in a test window, view in the middle, 780 → 758 → 780 pt, the anchor the first
visible character, non-contiguous from `viewWillStartLiveResize`).** AppKit anchors by itself: every time the used rect is
recalculated (`_recalculateUsageForTextContainerAtIndex:` → `_resizeTextViewForTextContainer:`, that is on every hole filled)
it resizes the text view and calls `_scrollRangeToVisible:` to keep the first visible range where it was; before any anchoring
of ours the anchored character was within 0.6 pt of its place at every step (0.5 after ours; the clip origin lands on half
points). The price is in the same call: each of those scrolls posts the clip view's bounds change, which our observers answer
(`TableOverlay.updateAttachment`: 176 grid wakes in 44 steps, against 1), and the overlays place every card from the start of
the document up to the reach, each one filling a hole above the view, moving the estimate, and starting the round again.

| in the middle, per step (median of 42) | contiguous (today) | non-contiguous |
|---|---|---|
| the window's `setFrame` | 0.5 | 30.4 |
| layout of the prefix (whoever asks first) | 24.3 | none as such |
| `DiagramOverlay.reposition` | 1.9 | 37.0 |
| `TableOverlay.reposition` | 0.5 | 16.1 |
| the run loop after it | 7.3 | 43.0 |
| **step total** | **35.1** | **132.2** |
| at the end of the document, step total | 52.6 | 131.9 |
| text view's height during the drag | 69,769 | 46,271–46,605 |
| scroller knob | 0.5000 throughout | 0.7774–0.7790 |
| restoring contiguous layout at the end (full layout, anchored again) | not needed | 61.3 (end of document: 46.8) |
| `viewDidEndLiveResize` and the turns after it | 16.7 | 10.8 |

The same where rooms change (780 → 620 → 780 in 8 pt steps): 72.9 ms a step contiguous, 144.4 non-contiguous, the height
alternating between about 49,000 and 75,000 from step to step (knob 0.50 ↔ 0.79) as the full layout after a restyle comes and goes.

**Criteria.**

1. Gain: **fails** as the editor stands (132 ms a step against 35.1 in the middle, 131.9 against 52.6 at the end: nearly four
   times worse). The gain TextKit offers (1.9 against 17.5 bare) is reachable only with every overlay placing from a screen
   above the view instead of from the start, the bounds observers held during the drag, and the room restyle's full layout
   rethought: a second placement rule in four overlays for the drag alone, which is the propping-up the spike excludes.
2. Nothing visible moves: the anchored character **holds** (0.35 pt at most in the middle, 0.50 at the end, 24 steps printed).
   The scroller **fails**: on the first step the document's height goes from 69,769 to 46,271 and the knob from 0.500 to 0.777,
   and back on release; with the prefix really left unlaid the height would be nearer 22,000. Inherent in the estimate, not
   fixable from outside TextKit short of freezing the scroller during the drag.
3. The frame that restores contiguous layout: **fails** in the middle, 61.3 ms plus the 10.8 of the end of the drag against a
   worst step of 35.1 today (37.1 in E5a's run); at the end of the document 46.8 against 52.6, which would pass. It cannot be
   made smaller: the switch itself discards the layout. (Laying out only the prefix in that frame and leaving the rest to
   background layout, as at opening, would be about one of today's steps; not tried, since 1 and 2 fail without it.)
4. After the drag: in these runs the anchored character was at its place after the restore (drift 0.0) and no overlay reported
   a problem; not compared with a fresh editor line by line, the spike having failed before that.
5. Cards against a contiguous twin during the drag: not measured.
6. Typing: nothing was changed. 7: no TextKit exception; `textLayoutManager` not touched.

**So:** contiguous layout stays during a live resize, and the floor of a step below the column width stays the layout of the
text above the view (24–27 ms in the middle of `bench.md` and 46 at its end, in a debug build). The same answer holds for
font size, line height and column width (E6): the estimate and the discarded layout do not depend on what changed the geometry.

### E6. What stays, said plainly

- Font size, line height and column width change every line's geometry: the prefix must be laid out again (55–90 ms in the middle
  of bench.md, nothing at the top). After E1 and E3: line height about 75 ms, column width about 65, font about 130. Under 70 only
  near the top of a document. The alternative (a non-contiguous layout whenever the user is not typing) was the E5 spike's question;
  the spike did not hold (E5b: the height estimate moves the scroller, and switching back discards the whole layout), so it is
  not tried for these three.
- Undo of delete-all (about 180 ms after E3): the whole text comes back, so analysis, restyle and layout of everything are due once.
  Not pursued further: it is one stall after a deliberate whole-document edit.
- Paste of 200 lines (about 130 ms): the pasted lines and the prefix are laid out once.
- Export: the 375–600 ms is `NSSavePanel` and its sheet animation. No change.

## Order

E1 → E2a → E3 (a, b, c) → E4a → E5a → the three spikes (E2b, E5b, E4b), each time-boxed and kept or dropped on its criteria → measure
everything again, with the no-regression list of the intent → review.md. One implementer at a time; Core/app tests under the lock;
every commit's diff read by the dispatching session.

## Expected result

| operation | now | after the certain items | if the spikes hold |
|---|---|---|---|
| appearance | 215 | about 120 | about 60 |
| source view off | 182 | about 75 | about 75 |
| font size | 196 | about 130 | under 70 (E5b extended) |
| paste 200 lines | 184 | about 130 | about 130 |
| line height | 111 | about 75 | under 70 |
| undo of the paste | 107 | about 70 | about 70 |
| column width | 99 | about 65 | under 70 |
| undo of delete-all | 210 | about 180 | about 180 |
| resize in the middle, worst frame | 136–177 | 30–50 | under 17 |

(E5b did not hold: the "if the spikes hold" figures for font size, line height, column width and the resize's worst frame are
not reached; those rows stay at the "certain items" column, the resize at one layout of the prefix a step.)

These are estimates from sampled proportions, not promises: each is replaced by a measurement as its item lands, and a row that
stays at or over 70 ms is reported as not reached with its cause.
