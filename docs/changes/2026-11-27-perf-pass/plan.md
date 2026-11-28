---
type: plan
id: 2026-11-27-perf-pass
intent: ./intent.md
status: in-progress      # draft | approved | in-progress | done
approved: 2026-11-27
branch: claude/perf-pass-939d5f
---

# Plan: performance pass

## Baseline (commit b343f31, release build, 2026-11-27)

Machine: 18 cores, 64 GB, external display at **120 Hz** (`NSScreen.maximumFramesPerSecond`), frame budget 8.33 ms.
Documents come from `make-bench-doc.py` (this folder): `bench.md` (1,787 lines: 25 tables, 30 code blocks, 15 `$$` blocks,
6 Mermaid, 6 CSV, `[TOC]`, callouts, footnotes), `bench-tables.md`, `bench-cards.md`, `plain.md` (2,002 lines of prose),
`empty.md`.

### Frames (real app, real mouse drag for 6 s, 1100×800 window; a display link on the main run loop records every tick)

A = corner resize, B = right-edge resize, C = title-bar move. "Over" = share of intervals above 1.5× the budget.

| document | drag | view | median | P95 | worst | over | effective fps |
|---|---|---|---|---|---|---|---|
| bench | A | top | 190.5 ms | 266 ms | 506 ms | 90 % | 6.0 |
| bench | B | top | 187.9 ms | 550 ms | 685 ms | 86 % | 5.2 |
| bench | A | middle | 48.0 ms | 222 ms | 278 ms | 77 % | 13.3 |
| bench | B | middle | 41.5 ms | 193 ms | 283 ms | 75 % | 14.7 |
| bench | C | top | 12.1 ms | 26 ms | 464 ms | 20 % | 43 |
| bench | C | middle | 10.1 ms | 69 ms | 277 ms | 34 % | 46 |
| bench-tables | A | top | 157.4 ms | 436 ms | 476 ms | 89 % | 5.6 |
| bench-cards | A | top | 58.1 ms | 101 ms | 125 ms | 68 % | 19.1 |
| plain | A | top | 8.3 ms | 11.5 ms | 13.4 ms | 0 % | 119.9 |
| empty | A | top | 8.3 ms | 10.6 ms | 15.6 ms | 0 % | 119.9 |

### Other numbers

| item | value |
|---|---|
| app bundle / binary / resources | 12,952 KB / 10.27 MB / 2,900 KB |
| cold launch to idle, no document | 0.65 s wall, 0.15 s CPU |
| cold launch to idle, `bench.md` | 1.89 s wall, 1.76 s CPU |
| cold launch to idle, 20 diagrams + 20 `$$` + 40 formulas | 0.62 s wall, 0.56 s CPU |
| footprint idle: no document / plain / bench | 41–47 MB / 86 MB / 142 MB (peak while opening bench: 441 MB) |
| footprint after closing bench (in-process probe) | 276.4 MB open → 276.8 MB closed: nothing returned |
| keystroke CPU, bench (top / middle / end) | 40.7 / 41.5 / 42.8 ms; 9.9 and 19.4 ms at 453 and 911 lines (linear) |
| keystroke inside a code block | 43.4 ms + 29.4 ms of layout |
| caret move | 0.13 ms |
| resize step in-process (bench top / middle / 50 plain lines) | 58 / 60 / 3 ms CPU |

## Findings, ranked (evidence: 1 ms main-thread samples of the real drags, in-process probes)

1. **Resize: the overlays force the whole document's layout on every width step.** A width change invalidates TextKit's
   layout; plain text is then laid out only as far as the screen needs (hence 120 fps). With cards, the reposition scheduled
   from `setFrameSize` asks `ensureLayout(0 ..< each card's last line)`, the last card is near the end, so every frame lays
   out everything: `DiagramOverlay.reposition` is 2,565 ms of 4,527 busy ms, nearly all TextKit. Confirmed.
2. **Resize in the middle: contiguous layout itself.** With the view scrolled down, `setFrameSize` lays out everything above
   the screen (1,181 ms; 27.6 ms per step in-process), and the repositions then pay for the rest. Confirmed.
3. **Resize: every table grid is re-measured on every step** (`TableGridView.relayout`, about 10 %; 5.5 ms per step),
   and CSV cards about 2 %. Confirmed, minor.
4. **Window move: isolated stalls of 95–464 ms with tables or cards, none with plain text, while the main thread is idle**
   (3 % busy, no Downwrite code runs). Not explained yet. Lead: the 25 grids keep about 1,200 cell views with 4,800
   autoresizing constraints and 16 layer surfaces in the window for the whole document, on screen or not.
5. **Keystroke: 22 ms whole-document analysis + 16.5 ms whole-document restyle whose diff then writes nothing**, linear in
   size, the same wherever the caret is. A key inside a code block adds 29 ms of layout.
6. **Open: 66 % of the main thread's time is TextKit layout**, forced early by the same repositions; grids 276 ms; the
   analyzer is 67 ms. Diagram and formula drawing is *not* a problem in a release build (0.56 s CPU for 20 + 60).
7. **Memory: 56 MB more than plain text** (heap 77 MB against 35 MB, layer surfaces 33 MB against 20 MB), a 441 MB peak
   while opening, and nothing given back when the document closes.

Ruled out by the data: cards re-rendered or re-typeset on a width change (0 renders in 80 steps), the restyle from
`mathColumnMayHaveChanged` (0.00 ms), WebKit (0 samples), the 1 s file-watch timer, SwiftUI/toolbar work (present, but the
plain control with the same chrome holds 120 fps), title-bar or background redraws during a move.

## Targets

| measure | baseline | target |
|---|---|---|
| bench, resize A and B, view at top: intervals over 1.5× budget | 86–90 % | **≤ 5 %**, median 8.3 ms |
| bench, resize A and B, view in the middle | 75–77 % | **≤ 10 %** if stage 2 holds; otherwise report the measured floor |
| bench, move C: worst interval / over | 464 ms / 20–34 % | **≤ 25 ms / ≤ 2 %** if a cause is found; otherwise report |
| keystroke CPU, bench | 41 ms | **≤ 25 ms** (restyle gone); analyzer wins on top, reported as measured |
| key inside a code block, extra layout | 29 ms | **≤ 3 ms** |
| launch `bench.md`: window usable | 1.89 s to idle | first screen ≤ 0.8 s; longest main-thread block ≤ 100 ms after it |
| footprint, bench open / peak / after close | 142 MB / 441 MB / not returned | ≤ 115 MB / ≤ 250 MB / within 15 MB of before opening |

Reaching 8.3 ms per keystroke on a 2,000-line document needs an incremental analyzer, which is a redesign and out of scope.
Any target missed is reported with the measured gap and what blocks it; the maintainer decides.

## Order of work

Each stage: implement (Opus subagent), guard test, mutation-check the guard, re-measure with the baseline's tools, commit.

1. **Lazy reposition during live resize.** While `inLiveResize`, the four overlays place (and grids/CSV cards re-measure)
   only cards whose block is within one screen of the visible rect, asking layout only that far; cards further down are
   hidden until placed; one full reposition at `viewDidEndLiveResize`. Outside a live resize nothing changes, so
   `TableLayoutTests` and every `layoutProblems` guard see today's behaviour. Guard: a test that counts the characters
   laid out by a resize step with the view at the top (bounded by the screen, not the document) and that `layoutProblems`
   is empty after the resize ends; a CPU-ratio test of a resize step against the plain control.
2. **Resize in the middle (spike first, half a day at most).** Try non-contiguous layout only between
   `viewWillStartLiveResize` and `viewDidEndLiveResize`, with the first visible line held in place, contiguous again at
   the end. Keep it only if the frame table improves and the text on screen does not jump at either end (recorded with
   `recordGeometry`); `TypingStabilityTests` must stay untouched and green. If it fails, stop and report the floor.
3. **Window-move stalls.** Reproduce with the frame logger, then bisect by document (tables only, cards only) and by
   removing off-screen views; fix what is found with the smallest change (likely: no views for grids far from the
   screen, or cells without autoresizing constraints). No fix without a confirmed cause.
4. **Keystroke.** (a) After an edit, when the new analysis equals the old one outside the edited lines (compared with
   the edit's offset shift), call `style(lines:)` for the changed lines instead of `styleAll`; fall back to `styleAll`
   otherwise. Guard: equivalence with a fresh style over random edits of the fixture corpora, and a CPU-ratio test
   (key in a long document against a full restyle), both mutation-checked. (b) Find why a key in a code block re-lays
   out 29 ms and write only what changed. (c) Profile `MarkdownAnalyzer.analyze` on `bench.md` and take only cheap,
   local wins (repeated per-line work, avoidable re-parses); no structural change.
5. **Open.** Use stage 1's rule until the first full layout has completed, so the first screen does not wait for the
   whole document; find the 441 MB peak and remove it if it is ours.
6. **Memory.** Attribute the 56 MB (heap by class, surfaces by view), bound the caches (highlight tokens, math, diagram
   renders, CSV parse, card pools), release what off-screen cards hold, and find why a closed document returns nothing.
7. **Close.** After-numbers with the same tools into `review.md`, the shortest manual repro for the maintainer,
   `scripts/ci-local.sh --no-e2e` once, no new failures.

8. **Stage 7 — a keystroke costs work proportional to the edit (added 2026-11-28, maintainer's bar: well ahead of web-based
   editors; no hiding work on another thread).** K0: time every piece of a keystroke besides the analysis (`PerfProbeTests.
   testKeyPathPieces`). K1: remove what scales with the document and is not needed. K2: incremental analysis — re-analyse a window
   of whole blocks around the edit and stitch it into the previous analysis, *equal* to `MarkdownAnalyzer.analyze` of the new text,
   proven by oracle tests over every corpus with chained random edits; full analysis whenever equality is not proven. Behind the
   `incrementalAnalysis` default (one decision point in `reanalyze`); stop rule: below 80 % of prose keystrokes on `bench.md` taking
   the window, or above ~6 ms a key, it stays off. Target ≤ 3 ms main-thread CPU per ordinary key on `bench.md`, flat in size.

## Risks

- Stage 1: a card hidden too long or left stale after the resize ends. The end-of-resize full reposition and the
  `layoutProblems` guards cover it; the sidebar's width animation is not a live resize and keeps today's path.
- Stage 2: content jumping when layout mode switches; that is why it is a spike with a stop rule.
- Stage 4a: a styling input missed by the "unchanged outside the edit" comparison would leave stale attributes. The
  equivalence test over random edits is the guard, and `styleAll` remains the fallback for anything not proven equal.
- DW-024 is not touched by stages 1–3; stage 4 changes what a keystroke writes and must keep `TypingStabilityTests` green.

## Proof

`PerfProbeTests` (env `DW_PERF=1`, skipped otherwise) for the in-process numbers; the frame logger, drag driver and
launch scripts live outside the repo (scratchpad, copied to the sessions' shared notes folder under `perf-pass-tools/`).
`make-bench-doc.py` in this folder regenerates the documents.

## Deviations

- Stage 1. The reach ("one screen") is `EditorTextView.liveResizeReach()`: the last character of the text a screen's height (at
  least 200 pt) below the visible rect, the same reach as the CSV/TSV card views; cards *above* the screen are placed and
  re-measured during the drag as before (contiguous layout lays that text out anyway), so the end of the resize moves nothing
  on screen. Parked cards are out of sight through `alphaValue` 0 (`NSView.isParked`), not `isHidden`, which keeps meaning
  "folded / Markdown showing" and decides the reserved room. The live-resize state is the text view's own flag set in
  `viewWillStartLiveResize`/`viewDidEndLiveResize` (tests call them), with a test seam
  `placesNearCardsOnlyDuringLiveResize`. CSV cards are re-measured per card whose width differs (all of them outside a live
  resize, as before). The guard is `LiveResizeTests` (three tests); its middle-of-document test compares with the seam off,
  because ending a live resize by hand makes `NSTextView` scroll back to its anchor character in both.
- Stage 1, the turnaround freeze (found in the stage-1 frames, fixed after them): two causes, both measured in a test window on
  `bench.md` scrolled to the middle. (1) `reservedHeightsChanged` restyled every card's line in one `style(lines:)` call, one
  begin/endEditing, so one grid whose height changed made the storage report an edited range from the first card to the last
  (82,682 of 86,238 characters) and TextKit regenerated the glyphs of the whole document (0.8 s a step, with or without the
  rule); it now restyles only the lines whose room changed, each in its own edit. (2) An attribute edit made during a live
  resize while the text past the reach is not laid out made the next width step regenerate most of the document's glyphs
  (0.7 s a step, rule on only); after such a restyle the rest is laid out at once (`finishLayoutAfterLiveResizeEdit`, about
  15 ms). Guards in `LiveResizeTests`.
- Item B (not a stage of the original plan; found in stage 1): the text container no longer tracks the view. With
  `widthTracksTextView` every width step set the container's size twice and threw the whole layout away even when the width
  came out the same, and the whole-point side inset made the column 719 pt in every window an odd number of points wide.
  `EditorTextView.updateInsets` now rounds the inset to the backing pixel and sets the container's width itself, only when it
  changes, so a window wider than the column lays out nothing on a width step (sidebar animation included). The view's first
  `updateInsets` runs after it is the scroll view's document view (before that, sizing it to its text left it 330 pt below the
  clip's origin). Guard: `ColumnWidthTests`; `LiveResizeTests`' first test now steps only through widths that change the column,
  and its CPU-ratio limit is 3.0 (the plain control got cheaper: 4–6 ms against 15–17 ms).
- Stage 3 (window-move stalls and the grids' share of a resize): grids further than a screen's height from the visible rect are
  out of the view hierarchy (`TableOverlay.updateAttachment`, on every reposition and on the clip view's bounds change, like the
  CSV card views); a grid given the keyboard is put back first (`TableGridView.focus`), and one that has it stays. Frames, sizes
  and reserved room are still kept for every grid, so `layoutProblems` and `reservedHeights` are unchanged. Evidence before the
  change: an experiment build that took all but two grids out of `bench-tables.md` cut the A-top worst interval from
  133–163 ms to 52–61 ms and the move (C) worst from 129–169 ms to 19–24 ms. Guard: `GridAttachmentTests`.
- Stage 2 (spike, not kept): after items A–C a live resize in the middle of `bench.md` runs at 8.3 ms median with 2 % of
  intervals over 1.5× the budget; every slow interval left is in windows narrower than 780 pt, where each step re-wraps the
  column. In a test window (release, middle, narrow band) turning on non-contiguous layout during the resize cut AppKit's own
  layout for the screen from 31 to 12 ms a step, but the step stayed at 51 ms: the overlays place cards above the screen with
  `ensureLayout` from the start of the text, and a restyle during the drag lays out the rest (item A), so the saving needs a
  lower bound on the placement reach, ranged layout in all four overlays and a new answer to item A's TextKit behaviour under
  non-contiguous layout, with the first visible line held at both switches. Stopped there; the measured floor is above.
- Stage 3, VoiceOver (maintainer's addition): a grid out of the view hierarchy is out of the accessibility tree, so while VoiceOver
  is on (`NSWorkspace.shared.isVoiceOverEnabled`, observed by KVO so turning it on or off takes effect at once) every grid stays
  attached, as before stage 3. With VoiceOver on, resizing and moving a window with many tables costs what it did before, by choice.
  Cards parked during a live resize stay in the tree (alpha 0) and need nothing. Seam `TableOverlay.voiceOverOverride`; guard
  `GridAttachmentTests.testWithVoiceOverOnEveryGridStaysInTheWindow`.
- Item V (scrolling after stage 3, measured, no change): real app, continuous pixel scroll at 2,400 pt/s down 6 s and back up, median
  of 3. At 52b6158 (before stage 3) `bench.md` scrolled at 26.7 ms median, 90 % of intervals over 1.5× the budget, 37 fps, and
  `bench-tables.md` at 22.0 ms, 95 %, 40 fps; at stage 3 both run at 8.3 ms median, 0 % over, 117–120 fps (worst 17.3 / 12.0 ms),
  like `plain.md` (8.3 ms, worst 13.3 ms). The title-bar move of `plain.md` has the same 11.5 ms cadence as `bench-tables.md`'s
  (median 11.5 / 11.6 ms): it is the drag's own pace, not the tables.
- Stage 4a (keystroke restyle). `StyleChange.between` (Core) compares every array of the old and new analysis as two groups,
  the records entirely before the edit (equal) and entirely after it (equal once moved by the edit's change in length and line
  count; a marker's whole-document reveal, which a table's markers have, is the whole new document), in the order the analyzer
  wrote them (spans and markers are not in document order); every other record dirties the lines it covers, and the markers kept
  on both sides whose hidden state differs for the new selection dirty theirs. `foldRegions` are not compared (a heading's region
  runs to the next heading, so nearly every edit changes one): the editor compares the preview state they feed, with reserved
  heights, collapsed blocks and folds moved through the edit. Beyond a quarter of the lines (or more than 8) it styles everything.
  Two things the plan did not foresee: (1) the edit cannot be read from the texts (a smallest replacement of a pasted line in front
  of the same line is an insertion one line later, while the pasted characters carry the typing attributes where they really
  went), so the coordinator records the storage's own character edits since the text was last analysed (`EditTracker`, from
  `didProcessEditingNotification`) and checks literally that the texts agree outside them; (2) an overlay sync inside `reanalyze`
  reported new heights keyed by the new lines while `preview` still held the old ones and restyled lines with that mixed state
  (the full restyle that followed hid it), so `reservedHeightsChanged` now waits for the restyle at the end of `reanalyze`, and any
  attribute edit made during the analysis forces a full restyle. Lines are styled on a copy and written through `StyleDiff`
  restricted to their ranges (DW-024 unchanged). Guards: `IncrementalRestyleTests` (750 random edits over the fixture corpora and a
  mixed document, storage equal to a full restyle after the selection, the edit and a caret move each; a CPU ratio against a full
  restyle), `StyleChangeTests` (Core, including a Mirror check that every stored property of the analysis and of its footnote
  table is decided on).
- Stage 4b (a key in a code block). Not a run rewritten beyond the line: the typed character got the body look (the coordinator set
  `typingAttributes` to the base attributes after every restyle and caret move), so in a code block, heading, quote, list item or
  callout the restyle had to rewrite it in a second edit of the storage, after the text view had laid the line out again, and that
  edit left the layout of everything below it to be redone (`firstUnlaidCharacterIndex` at the edited line; 28–50 ms on `bench.md`).
  The typing attributes now take the line-level look of the character before the caret (or the line's first character at its start):
  font, colour, paragraph, block background, quote and callout bars, never a character's mark or kern and never a hidden look. Guard:
  `IncrementalRestyleTests.testTypingInsideALineKeepsTheLayoutBelowIt` (one edit, the layout below complete, equal to a full restyle).
- Stage 4c (analyzer profile, `bench.md`, release, 1 ms samples of a loop of `analyze`, 22.1 ms an analysis): two cmark parses
  (`MathSyntax.parse` masks the formulas and parses again through `TableTails`; about 34 % together), the formula finder run on each
  parse to see the set repeat (14 %), the walk (34 %: tables 15 %, of which `TableModel.normalize`'s six substring searches per cell
  6 %; paragraphs 13 %), and `SourceText.offset(line:column:)` walking each line from its start for every position (10 % self time).
  Taken: an ASCII line converts a UTF-8 column without walking (`SourceText.asciiLines`), and a cell without a line break or tab skips
  the six searches; both checked against the code they replace (`AnalyzerFastPathTests`). Measured A/B in one session: 22.1 / 22.3 ms
  before, 20.5 / 20.4 ms after (median of about 450 analyses each). Left for the maintainer (structural): the second parse.
- Item G (stage 4a's surviving mutation). Each array `StyleChange.between` compares was dropped in turn (one at a time, against
  `IncrementalRestyleTests` and `StyleChangeTests`): `lines`, `spans`, `footnotes.notes` and `footnotes.references` are caught; the
  other 18 survive, and a search over about 3,000 random local edits of the fixture corpora (dirty lines with and without each
  compare) found none of them deciding a line except `markers`, `tables`, `definitionLists` and `unusedDefinitions` in a few edits
  each, all through the order-based matching (a run of unchanged records between the matched prefix and suffix). Each is covered by a
  span, marker or line field the analyzer writes over the same lines from the same text; the compares stay (they can only add dirty
  lines) with a note on each saying what covers it. `codeBlocks` gets the info-word and placement case
  (`testRenamingAFencesLanguageRecoloursTheWholeBlock`, `testRenamingAFencesLanguageRestylesTheWholeBlock`), which the `.codeBlock`
  span also decides: the record's range is that span's range by construction.
- Stage 5 (opening). Measured at 581c2b5 (release, real app, `bench.md`, 5 runs; "first screen" = the first display-link tick on
  the main run loop at which the window is up and the laid-out text reaches the bottom of the visible rect, logged by an injected
  dylib that also logs the tick gaps and the footprint): two modes. In 4 runs of 5 every table grid was drawn at the first display,
  wherever it was (a grid was added to the text view when it was made, and the first `updateAttachment` came after that display:
  25 grid backing stores, 225 MB of IOSurfaces, peak footprint 444 MB, 2.5 s of CPU); in the other the whole-document layout forced
  by the first reposition (cards placed up to the last one) blocked the main thread for 400 ms right after the first screen. Taken:
  (1) a new grid is not in the view hierarchy until `updateAttachment` puts it there (placed, not parked, non-empty frame near the
  screen), and diagram, image and formula cards and the `[TOC]` card follow the same rule (`EditorCoordinator.updateCardAttachment`,
  run after each overlay places its cards and on scrolling; every card while VoiceOver runs; HTML cards always, their web view
  measures the page); (2) until TextKit reports the end of its first full layout (`didCompleteLayoutFor…atEnd:`), the overlays place
  only what is within `placementReach` (the live-resize reach, renamed from `liveResizeReach`), and TextKit's background layout lays
  the rest out in slices; (3) grids and CSV cards are measured for `EditorTextView.expectedColumnWidth`, the readable width until the
  view is in a window: they were measured at the initial 600 pt view width and all measured again for the real column at the first
  reposition, which also changed the room they reserve under the first screen and re-laid out the document from the first grid down;
  (4) a grid cell sets its accessibility names and selection colour only when they change (a quarter of building the grids).
  Guards: `OpeningTests` (five tests; mutations: the reach ignoring the first layout, grids added when made, every card attached, the
  end of layout not ending the wait, measuring at the view's width, the selection colour set once: each fails; setting the names only
  once survives and is equivalent, since `TableGridView.apply` keeps cell views by index). `TOCCardTests.testCardListsTheHeadings…`
  now waits for the card's placement before checking it is in the text view. Not done: building a grid's cell views only when it is
  first near the screen (needs a measurer without views; the cell views are most of what is left before the first screen).
- Stage 6 (memory). In the real app (release, `bench.md`, the window closed with `performClose:` from an injected dylib: AppleScript's
  `close window 1` does not close a SwiftUI document window, so the earlier "nothing returned" probe never closed it) and in a test
  window: every grid, card and CSV card view still in the window when it closed stayed alive (a notification block that
  `-[NSView _commonAwake]` registers holds such a view strongly; views with accessibility properties set, as ours all have; macOS
  27.2), and the text storage and layout manager of every cell text view that was never in a window outlived the cell (207–211 of
  1,060). Taken: `EditorCoordinator.windowWillClose` (on the window's `willCloseNotification`) takes every grid and card out of the
  text view and stops the file check, nothing is put back after it, and `TableGridView`'s `deinit` takes each cell's text system
  apart; the coordinator's `deinit` also removes its storage, close and activation observers. Guard: `EditorLifetimeTests` (weak
  references to the coordinator, text view, storage, layout manager, container, styler, four overlays, scroll view, window, every
  grid, card and cell text system; mutations: views left in the window at close, cell text systems left: each fails). Measured, not
  kept: `malloc_zone_pressure_relief` after a close returned nothing (the dirty pages are fragmented: 66 MB of small-zone pages hold
  24 MB of live allocations after closing `bench.md`). Caches checked, none unbounded: `DiagramRenderer` (shared, 64 entries / 8 MB),
  `DataTableSyntax` (shared, 1,024 entries / 16 MB of code), `HighlightCache`, `MathCache` and the math overlay's cache (per editor,
  freed with it), `embeddedImages` (per editor, 64), the CSV card view pool (per editor, 6); `Emoji.table`, `DiagramFonts`,
  `InterWidths` are fixed tables.
- Review follow-ups to stages 5 and 6. (1) The opening rule had a hole: while waiting for the first full layout a card past the reach
  was placed only by a reposition, and scrolling ran only the attachment, which skips parked cards, so a scroll (or a contents click,
  a `#fragment` jump, Find) into text laid out before TextKit's end-of-layout callback left the cards there invisible until the end
  came, or for good if it never did (background layout paused). Now, while `placesOnlyNearCards` (the wait or a live resize), the
  clip view's bounds change also schedules a reposition (coalesced); `placementReach` ends the wait itself when it finds
  `firstUnlaidCharacterIndex() >= length`; and the wait ends after `fullLayoutWaitLimit` (5 s) whatever happens. Guards: three
  `OpeningTests` with background layout off (scrolled into laid-out text, both screens placed and the four `layoutProblems`, now
  able to check only the lines in view, empty; the text laid out with the layout manager's delegate removed, so no callback; the
  limit at 0.3 s); each fails under its mutation. (2) Re-showing a closed editor: the app has one `DocumentGroup` scene per
  document, no window controller, never re-shows or re-closes a window and sets no `isReleasedWhenClosed`; AppKit posts
  `willCloseNotification` only from `close()`, which tabbing (merge, move to a new window) and full screen do not call, and state
  restoration makes new scenes and views. So no path is known, but the editor now recovers if its view is put in a window again:
  `viewDidMoveToWindow` → `watchForClosing` reopens it (file check restarted, cards unparked, reposition) and watches the new
  window. A window closed and then shown again *as the same window* is not covered (the view does not move); nothing does that.
  Guard: `EditorLifetimeTests.testAnEditorShownInAWindowAgainAfterItsWindowClosedComesBack`. The close test is now synchronous
  and spins the run loop in a pool of its own each turn: in an async test what the run loop autoreleases while the test waits
  is drained only after the test, and `leaks --traceTree` showed the "leaked" cell storages held by autorelease pool pages only.
- Live resize and window move regressed in stage 5 (e62b02b; final measurement: `bench.md` corner drag at the top 4–10 dropped
  frames at 581c2b5, 271–385 at HEAD; title-bar move 5 → 48–58), with no more of our CPU in the main-thread samples. Cause: AppKit's
  `-[NSTextView _setSuperview:]` registers a text view whose superview is not a clip view for `NSViewFrameDidChangeNotification`
  from *every* view (`_anyViewFrameChangedWithNotification:`, no object), after `viewDidMoveToSuperview` has run. Stage 5 stopped
  putting a new grid into the text view before its cells were added (empirically, cells added to a grid that was in the editor
  were not registered: 23 dropped frames with only that put back), so every cell of every grid (about 1,100 on `bench.md`) was
  called on each frame change anywhere: 90–250 µs per notification in the app, hundreds of notifications per resize step. Not the
  card attachment, the opening wait, `expectedColumnWidth` or the cell-configure change: each was put back behind a switch in one
  experiment build and none changed the count (227–237 dropped). Fix: `TableGridView.apply` calls
  `TableCellView.stopWatchingEveryViewsFrame()` (removes the cell as observer of that notification) right after adding a cell; a
  cell is never in a clip view. Guard: `GridAttachmentTests.testTableCellsDoNotWatchEveryViewsFrame` (thread CPU of 4,000
  frame-change posts for an unrelated view after opening 40 tables, scrolling and a live-resize step, against the same posts before
  the document existed; limit 4×; ratio 126–131 without the call).
- Stage 7 (2026-11-28). **K0** (`PerfProbeTests.testKeyPathPieces`, release, `bench.md`, load 1.9): besides the analysis (19.4 ms)
  every piece of a key is small — `restyle(lines:)` of one line 0.89 ms, `StyleChange.between` 0.20, the `NSTextStorage(string:)` copy
  0.07, `hiddenMarkerIndices` 0.02, the whole-text `sameUnits` 0.01, and each overlay sync, `combinedHeights`, `collapsedBlocks`,
  `setFolds`, `syncCodeBlocks`, the contents rows, the bridge of `tv.string` and the binding's comparison ≤ 0.01 ms. **K1**: nothing
  taken (no piece besides the analysis scales enough to matter; `restyle(lines:)` is the next one, about 0.9 ms). **K2**: the
  incremental analysis (`IncrementalAnalysis.swift`, its file comment is the argument), behind the `incrementalAnalysis` default, which
  is OFF: the oracle tests (7,800 chained random edits over every corpus, 4,700 of them in the window, every one equal to a full
  analysis; prose typing on `bench.md` 119 of 120 in the window; 0.17 ms against 13.6 ms for a full analysis of a 120-section document)
  are green, but a 200,000-edit biased fuzz (`testBigFuzz`, `DW_FUZZ`) still finds 2 documents where the stitch differs (after fixing
  the two causes it found first: an unclosed front-matter opener closed far below the window, and an HTML block whose end cmark reports
  a line early, which made lines inside it look like cuts; cuts now also need cmark to start a top-level block on the line). Until that
  fuzz finds none at 500,000 edits, the switch stays off. Mutations (each seen failing in the oracle): sentinel cut check, candidates'
  fence tracker, the table-tail shortcut, line and offset off-by-ones, stale fold regions, headings not stitched, front matter, both
  reference-definition checks together; not decisive alone in the oracle (each covered by another check): the guard-block compare,
  either reference-definition check alone, the footnote window checks, `-`/`=` excluded from cut lines, the math-convergence check —
  the per-check 200,000-edit runs were not made, because the fuzz with every check on is not yet clean. Keystroke with the switch on
  (`PerfProbeTests.testKeystroke`, `DW_PERF_INCREMENTAL=1`, release, load 1.0–2.0; thread CPU of the insertion, median of 10): `bench.md`
  top / middle / near the end 3.76 / 4.23 / 4.87 ms, in a code block 4.01, a list item 4.22, a heading 4.07 (switch off, same session:
  23.1 / 23.8 / 24.2, 23.6, 23.4, 23.5); middle at 453 / 911 / 1,788 lines 2.17 / 3.46 / 4.23 ms (off: 6.6 / 11.7 / 23.8). 23 of 24 keys
  took the window (the first after the switch is turned on has no state). Not flat yet: the stitch copies and moves every record, and
  `StyleChange` and `restyle(lines:)` read whole arrays; the 3 ms target is missed by about 1.2 ms on `bench.md`.
- Stage 7, K2 soundness (2026-11-28, item 1 of the follow-up). The big fuzz's two open mismatches were one cause, shrunk to
  `"\nx\n\n!\n|<t>\na\n:-"` with an empty edit at 0, and `"\nx\n\n]\n-<e>\na||\n-|-"` with a tab typed before the delimiter row
  (`IncrementalShrinkTests`, `DW_SHRINK`). When a paragraph's last line is a table header, cmark-gfm's table extension moves the
  lines above it into a new paragraph with no position, whose inline nodes it places from the first line of the PARSED TEXT: near
  the document's top in the full analysis, near the window's top in a window. Neither the cut rule nor the stitch was wrong; the
  window did not model a dependency on the parse's origin. First fixed by a fall-back (a document or window with such a paragraph
  analysed in full: `callouts.md` was then never incremental); then, on the maintainer's decision, at its source in the analyzer
  (see *Behaviour changes*: the text is split off with a real position, and a split that cannot be made leaves the text unstyled), so
  the dependency is gone and the fall-back was removed. Proof: the two shrunk repros and ten sibling cases (typing far above, in the
  text, typing the delimiter row that makes one, deleting the blank line above a table, a quote, a list item, a pipeless table, a
  footnote body, a refused lazy header) equal a full analysis through the window with no fall-back
  (`IncrementalAnalysisTests.testTextAboveATableHeaderTakesTheWindow`).
- Stage 7, K2 item 4b (2026-11-28): a document with link reference definitions used to be analysed in full on every key (the
  largest refusal of the gate: 110,136 of 500,000). Now the window is parsed with the document's definitions appended after the
  sentinel, one canonical definition per label (`ReferenceDefinitions`: cmark itself tells which candidate labels are defined and to
  what, through one probe parse at a full analysis, and the written block is checked against the same probes). A window resolves
  `[x]`, `[x][y]`, `[x][]` and images as the document does because cmark's resolution depends only on the set of defined labels
  (case-folded, whitespace collapsed) and the first definition of each, and the analysis records only the destination. Still in
  full: an old or new window holding a `]:`, appended lines that do not read as definitions (a fence or HTML block opened by the
  sentinel), labels that cannot be written back exactly. Pinned: `IncrementalAnalysisTests.testLinkReferenceDefinitionsOutsideTheWindow`
  (the big fuzz's case with the document check off, shrunk to `[ref]:l\n\nm\n\nT[ref]` with `]` typed before the use; uses far above
  and below; shadowed duplicates in another case; labels matching after normalising; a use made and unmade; definitions in a quote
  and a list item; a definition typed in the window and an edit inside one, both full; a continuation line that is no definition;
  destinations with `&amp;`, escapes and `<>` written back exactly; a footnote next to a reference). Mutation: no definitions
  appended fails it. The fuzz found one more case on the way (an unclosed fence opened by the sentinel swallowed the appended
  definitions silently), now refused.
  **Reverted (2026-11-28, not sound yet).** The final gate on it (seeds 11 and 12, 500,000 edits each) found 8 and 9 mismatches,
  all from this change and all reproducible from a fresh state, in three classes: a `^` label with a space (`[^long label]: x`)
  is a link reference definition to cmark, and `candidateLabels` skipped every `^` label; a window that runs to the end of the
  document and ends with an empty line after a list reads that line into the list when the definitions follow; a `[` typed (or
  deleted, or a `\` added) above a `x]:` below the window made or unmade a candidate label, and the state's definitions went
  stale. Fixes for each (no `^` skip; fall back on that blank line; a `]:` within 1,001 units after the edit, from cmark's
  `MAX_LINK_LABEL_LENGTH`, 1,000 bytes, `link_label` in `inlines.c`, means a full analysis) brought more refusals, broke the rate
  guards (footnote definitions are `]:` too) and still left a scanner whose candidate labels cross block boundaries, which cmark's
  labels never do: the state cannot be kept exact from the window alone. Documents with link reference definitions take the full
  analysis again, as before 4b. The shrunk cases are kept, env-gated, in
  `IncrementalAnalysisTests.testLinkReferenceDefinitionsOutsideTheWindowForALaterAttempt` (`DW_REFS_4B=1`), with the longest
  label boundary (1,000 → a label, 1,001 → none).
- Stage 7, K2 item 3 (2026-11-28): the safety net under the incremental analysis (`EditorReconcile.swift`, design in its file
  comment and CLAUDE.md): one full analysis off the main thread once typing pauses after an incremental one, compared off the main
  thread; equal costs the main thread one closure, different is adopted through `reanalyze`, counted and logged. Shared state the
  analyzer touches, checked for a background run: `DataTableSyntax`'s card cache (an `NSLock`), `Emoji.table` (`static let`),
  cmark-gfm's extension registration (`CMARK_RUN_ONCE`), `IncrementalAnalysis.disabledChecks`/`debugReasons` (written by tests
  only); `HighlightCache` and `MathCache` belong to the styler and the math renderer, which the analysis never calls; the export
  already analyses on a detached task. Tests `ReconcileTests` (a corrupted incremental result put right and counted, an equal result
  writes nothing and moves nothing, a key typed during the background analysis discards it, a fast typist is never interrupted,
  switch off: never scheduled); mutations, each seen failing: no generation check, no adoption, adopting when equal, not restarting
  the wait on each key.
- Stage 7, K2 item 4 (2026-11-28): the per-key cost around the incremental analysis (which itself is flat: 0.25 / 0.25 / 0.31 ms
  CPU at 447 / 894 / 1,788 lines, `IncrementalCostProbeTests`). What scaled with the document and is gone: (1) the binding
  comparison in `textDidChange` (Swift `!=` normalises both strings, about 1 ms a key on bench.md; now `sameUnits`, which is also a
  fix, its own commit, see Behaviour changes); (2) `keepLineMetrics` and the list prefix read through `attributedSubstring`, which
  made the storage fix its attributes first; they read `mutableString`; (3) `restyle(lines:)` styled an `NSTextStorage(string:)`
  copy, whose whole text starts out edited, so the first attribute read fixed fonts for the whole document; it styles a
  `LineStylingStorage` (`StyleDiff.swift`: an `NSTextStorage` over an `NSMutableAttributedString`, no initial edit, and the text
  kept as one immutable `NSString`: handing out `backing.string` copied the whole document on every character read through the
  default `mutableString`; only up to `lineStylingLimit`, 16,384 characters: its attribute reads pay Swift dictionary bridging, and fixing a whole 2,800-line document through one in a debug test grew the process past 39 GB, so a larger restyle takes the plain copy). Per key, CPU ms of `insertText` (release `PerfProbeTests.testKeystroke`, switch on, load 1.3 to 1.8),
  bench.md before / after: middle 4.70 / 2.48, top – / 2.25, near the end – / 2.04, code block – / 2.61, list item – / 2.15,
  heading – / 1.78; by size, middle: 453 lines 1.83, 911 lines 2.18, 1,788 lines 2.48, 3,041 lines (bench.md with its first 70 %
  appended, `DW_PERF_BIG`) 2.65. The 3 ms target is met; 3,041 / 453 is 1.45×, so < 1.3× is not. Glyph generation does not scale
  (characters whose glyphs a key generates, through a forwarding delegate in the probe: 172 / 155 / 392 / 188 by size, 16 to 392
  by position). What still scales, 453 → 3,041 lines, ms per edit from a 1 ms sample of a 12 s key loop: ours `StyleChange.between`
  (+0.16), `CodeHighlighting.prepare` rebuilding every block's line highlights when the code blocks shift (about +0.25), the window
  and the stitch (about +0.2); AppKit's display invalidation (`_rectArrayForRange`, about +0.25). Handing the stitcher's dirty
  lines to the restyle was not done: the dirty sets are already small (3 lines for a prose key, 17 in a code block), the time is in
  `StyleChange`'s whole-array comparison and the highlight rebuild, the next two to take. Guards: `IncrementalRestyleTests`
  (random edits now with emoji, CJK, ✓ →, combining marks and a skin-tone emoji in the pieces and the mixed document;
  `testAKeyNextToFallbackFontsWritesOnlyItself`: a key next to them writes only itself, mutation "the copy skips attribute
  fixing" seen failing; `testAKeystrokeInALongDocumentCostsLittleNextToAFullRestyle` 0.140 of a full restyle), `TypingStability`,
  `StyleDiffTests`, `StylerTests`. `typingAttributes(at:)` reads the line's look from the last ASCII character before the caret:
  after an emoji it took the emoji's fallback font, and the key was written a second time.

- Stage 7, K2 final gate (2026-11-28, on 46ab459: item 4b reverted, the switch still off by default): seeds 15 and 16, 500,000 edits
  each, 0 mismatches; 58.1 % / 58.1 % of edits in the window, typing 60.7 % / 60.3 %; bench.md 87.1 % / 87.0 % (typing 89.7 % /
  90.1 %), prose-long typing 93.5 % / 92.9 %. Largest refusals (seed 15): link reference definitions 110,868, a footnote definition
  in the window 35,611, formulas that did not settle 16,547. Survivor runs with one check off (200,000 focused edits, seed 41):
  `mathConvergence` 11 mismatches, necessary, pinned by its chains (`testTheMathConvergenceCheckIsPinnedByItsChains`);
  `footnoteWindow` 0 and `refWindow` 0, but only 0.1 % and 0.2 % of those edits reached the window (the focus documents nearly
  always hold a definition), so neither is shown unnecessary; `guards` and `cutDashEquals` 0 (defence in depth, noted at the checks).
  The CPU-ratio guard `testAKeystrokeCostsLittleNextToAFullAnalysis` fails when every analysis falls back (ratio 1.06, limit 0.25).

- Stage 8, item 1 (2026-11-28): the status pill. A real-app typing run (release, bench.md, 300 keys at 15/s) found the largest
  main-thread cost outside every in-process probe: `StatusPill(text: document.text)` built `DocumentStats` of the whole document in
  its `body` on every key (4,341 of 6,309 busy main-thread samples with the switch on, about 14 ms a key: a grapheme walk for the
  characters, another for the lines, a scalar walk for the words), and SwiftUI compared the old and the new text to see that the pill
  changed. The pill shows words and reading minutes only, and nobody reads them within a keystroke's frame, so the count is derived
  data made off the key path: `DocumentStatsModel` (an `ObservableObject` like `TOCModel`) fed by the coordinator (`EditorStats.swift`)
  200 ms after the last edit, counted on a background queue from an immutable copy, published only when no edit came meanwhile
  (generation counter); opening and a reload count at once. An incremental word count (exact from the edit) was not chosen: the
  debounced full count is exact by construction, costs the main thread one copy per pause, and needs no oracle. Guards
  `StatsTests` (opening counts at once without a key, 37 keys 20 ms apart start no count and one after the pause equal to
  `DocumentStats` of the text, a count overtaken by an edit is never shown, a reload counts at once); mutations, each seen failing:
  no debounce (counts 2…13 during typing), counting on the key path, no generation check (3 words shown for 4), no count at attach,
  no count at reload.

- Stage 8, item 2 (2026-11-28): SwiftUI per key. `DocumentGroup` builds the window's content again whenever the document changes,
  and typing changes it on every key (the editor writes the binding). The scene took `file.$document` as `@Binding` and the editor
  `$document.text`: compared by value (AttributeGraph dispatches to `String ==`, a canonical-equivalence compare of two document-long
  strings up to the caret, about 470 samples, 1.5 ms a key), so `EditorScene.body` ran on every key and with it the editor's
  `updateNSView` (which re-entered `update(text:settings:)`, `sameUnits` of the whole text, and found nothing to do), both window
  readers (`WindowReader` re-assigned the output snapshot each time) and the toolbar. Now the scene's input is a `DocumentHandle`
  compared by `MarkdownDocument.load` (new for every read from disk, kept by edits), and `EditorScene` is `Equatable` on (handle,
  file URL), so a key runs none of it; a revert or a reload is a new load and arrives through `update(text:)` as before. The scene's
  four models became `@State` (a `@StateObject` subscribes the whole scene: each word count ran the body again). What `DocumentGroup`
  itself still does per key (writing the value into its box, marking the document edited, running the content closure and our
  `==`) is not ours to remove. Guard `SceneUpdateTests` (an `NSHostingView` holding `EditorScene.window(for:fileURL:)` over a store
  that stands in for `DocumentGroup`; `RenderCounts`, debug only): 22 keys run no scene body, no `updateNSView` and no pill body, the
  count after the pause runs only the pill; a new load reaches the editor. Mutations, each seen failing: scene `==` always false
  (22 extra bodies, 44 extra updates), the load made per read, the handle compared by text length too, the stats model a
  `@StateObject` (one extra body at the count). Removing `.equatable()` alone fails nothing: SwiftUI already uses an `Equatable`
  view's `==`; it is kept as the explicit statement.

- Stage 8, item 3 (2026-11-28): CI time. `IncrementalAnalysisTests.testRandomEditsOverEveryCorpusEqualAFullAnalysis` took 285.8 s
  in a debug build (8,000 chained edits, each paying two or three full analyses), which alone ran `ci-local --no-e2e` out of its
  10-minute test limit. Now 850 edits, 20.8 s in debug: 60 per corpus (10 corpora), 10 on the mixed document (it holds math.md,
  whose formulas never settle, so every edit is a full analysis, equal by construction, at about 0.5 s a step: 120 edits were
  49 s), 100 on the mixed document without math.md, 40 on the reference-definition document, 100 on prose; 545 of 810 counted edits
  took the window; every edit kind made at least 72 times (type 390, delete 155, paste 87, join 74, cut 72, replace 72, asserted
  ≥ 20 each). `DW_FUZZ` set runs the old 8,000. Mutations on the shrunk test: `isCut` without `!fenceOpen[k]` and without the
  link-reference-document refusal fail it; `isCut` without `blockStarts[k]` passes it but fails `testAdversarialEdits`; a `>` line
  counted as a clean start passes the shrunk test and the large 8,000-edit version (285.9 s); in the incremental suites it fails only
  `testTheMathConvergenceCheckIsPinnedByItsChains`, and only incidentally (see closing item 2). The other Core tests over 5 s in
  debug are not from stage 7 except `IncrementalGateTests.testShortGate` (9.3 s): `HighlightInvariantTests` 15.7 and 13.0 s.
  App bundle (`ci-local --no-e2e` on 8175406: tests 407 s of the 600 s limit for the app bundle, Core 85 s; it finished, failing only
  the known environment tests): the slowest were `IncrementalRestyleTests.testEveryEditLooksLikeAFullRestyle` 60.3 s (45 s of it
  the 150 edits on the mixed document, which holds math.md: every step a full analysis checked by another) and
  `testTheIncrementalAnalysisSwitchChangesNothingButTheWork` 27.6 s (stage 7), then the three `SnapshotTests` (about 26 s each,
  older), `OpeningTests.testTheWaitEndsAfterItsLimitWithoutTheLayoutsEnd` 15.8 s, `StylerTests.testRestylingCostsLittleMoreThanStyling`
  14.6 s, `MathRendererTests.testExportOutcomesAreBoundedDeterministicAndInOrder` 14.3 s. Trimmed: the mixed chain to 25 edits
  (test 25.2 s) and the switch test to 60 edits a side (14.7 s); `DW_FUZZ` set runs the old sizes. Item G's mutations re-run:
  dropping the `lines` or the `spans` compare from `StyleChange.between` still fails `testEveryEditLooksLikeAFullRestyle`; dropping
  `footnotes.notes` or `footnotes.references` passes `IncrementalRestyleTests` (shrunk and at the old sizes) but fails
  `StyleChangeTests.testAFootnoteReferenceThatRenumbersRestylesTheOthers` ("its note" / "the renumbered reference"). (Corrected in
  closing item 2: the first report said they failed nothing; the mutation script kept the first 8 lines of the filtered output, in
  which the app bundle's lines came first and hid the Core failure. The script now prints every failing case and a count. The
  same truncation hid that the `>` mutation in item 3 fails `IncrementalGateTests.testTheMathConvergenceCheckIsPinnedByItsChains`:
  see closing item 2 for what that failure is.)

- Stage 8, closing item 1 (2026-11-28): the window's models. `DocumentGroup` builds the `EditorScene` value on every key (only the
  body is skipped), and a `@State` default is by the language's rules an ordinary argument evaluated at each build, so the four
  `@State` models could have been made and thrown away on every key. Their initialisers are trivial and side-effect free
  (`DocumentOutputController.init` sets three closures; its window observer and registry entry come only with `attach(window:)`),
  and on this toolchain (Swift 6.4.2) the count was 0 per key anyway: 10 scene values built in a test made no model. Still, that is
  the toolchain's choice, not a guarantee, so the models now live in one `WindowModels` holder held as a `@StateObject` (an
  autoclosure: made once per window) that publishes nothing (no subscription: a word count still runs only the pill). Per key
  before/after: 0 / 0 models measured here (4 by the language's rules before). Guards in `SceneUpdateTests` (debug counter
  `RenderCounts.windowModels`): 22 keys make no model, 10 scene values make none. Mutations seen failing: a model as an eager stored
  default of the scene (10 for 10 values; 22 during 22 keys, which also shows the scene value is built on every key), the holder
  forwarding the pill model's publish (one extra scene body at the count).

- Stage 8, closing item 2 (2026-11-28): checks no test seemed to cover. (a) `StyleChange.between`'s `footnotes.notes` and
  `footnotes.references` compares were covered all along, by `StyleChangeTests.testAFootnoteReferenceThatRenumbersRestylesTheOthers`;
  the report that nothing failed came from the mutation script's truncated output (corrected in item 3's note above). Nothing in the
  analyzer changed their cover: a note's or a reference's number is drawn from the record, so no span, marker or line field changes
  on a renumbered line. Added the deciding cases the review asked for (`testANewFirstReferenceRenumbersEveryLaterReferenceAndNote`:
  `[^z]` added above ten references and deleted again, every reference and note line restyled; `testAUsedNoteThatBecomesUnusedIsRestyled`)
  and a comment beside the two compares. Mutations, each seen failing:

  | Compare dropped | Fails |
  |---|---|
  | `footnotes.notes` | `testAFootnoteReferenceThatRenumbersRestylesTheOthers` ("its note"), `testANewFirstReference…` (every note line missing: dirty 0, 1, the reference lines, 112) |
  | `footnotes.references` | `testAFootnoteReferenceThatRenumbersRestylesTheOthers` ("the renumbered reference"), `testANewFirstReference…` (every reference line missing: dirty 0, 1, the note lines) |
  | both | both tests (dirty only 0, 1, 112) |

  `testAUsedNoteThatBecomesUnusedIsRestyled` is covered by the `.footnote | .dim` span as well (it passes under each mutation).
  (b) `IncrementalAnalysis.startsClean` treating `>` as unclean: with it clean, `testTheMathConvergenceCheckIsPinnedByItsChains`
  fails only in its check-off half (the pinned chain's math mismatch moves to another edit, because the cuts move; the check-on
  half, 0 mismatches, passes), so it is not a case the `>` rule decides. A switch `cutQuote` (`disabledChecks`) and a gate focus
  `cutQuote` (documents of quotes: lazy lines, callouts, tables, fences, lists, setext under a quote, nested quotes, `$$`, footnote
  definitions; edits of `>`, `> [!NOTE] `, `===`, `---`, line breaks, pipes, fences, half of them at cuts) were added; release:

  | Run | Edits | In the window | Mismatches |
  |---|---|---|---|
  | `cutQuote` off, seed 51 | 200,000 | 68,803 (34.4 %) | 0 |
  | `cutQuote` off, seed 52 | 300,000 | 102,303 (34.1 %) | 0 |
  | all checks on, seed 51 | 200,000 | 77,950 (39.0 %) | 0 |

  No deciding case exists that the fuzz could find, so the check stays as defence in depth, said so beside it with the number.

- Stage 8, closing item 3 (2026-11-28): reverts, Save As and state restoration with `DocumentHandle`. From the code: File ▸ Revert To
  ▸ Last Saved Version and Browse All Versions both end in `NSDocument.revert(toContentsOf:ofType:)`, which SwiftUI's document
  answers by reading the file into a new `MarkdownDocument` through `init(configuration:)` (a new `load`), so the scene runs and the
  editor takes the text through `update(text:)` as for a reload from disk; the e2e step 4b drives that same method in the real app
  and passed on this branch (the save, append, atomic replace and put-back checks). State restoration opens a new window: a new scene,
  `makeNSView` with the restored text. Save As, a rename or a move keep the document value and change `fileURL`, a scene input.
  Tests added to `SceneUpdateTests`: a new load of the same text runs the scene once and writes nothing (no restyle, no analysis,
  the selection kept); a new file URL reaches the coordinator (whose `didSet` re-syncs the cards). Mutations, each seen failing:
  `DocumentHandle.==` always true (both new-load tests), `update(text:)` reanalysing unconditionally and setting the text when it
  is the same (the same-text test), `updateNSView` not passing the URL (the URL test). A scene `==` that ignores the URL fails nothing,
  and that is correct: SwiftUI also compares the view field by field (through each field's `==`), and either finding a change runs
  the body (measured: one scene body for the URL change under that mutation). Hand checks for the maintainer: Browse All Versions
  (the versions browser), and quitting with a window open then relaunching (state restoration).

### Behaviour changes

- The status pill's word count (2026-11-28, stage 8 item 1). Before: updated with every key. Now: 200 ms after typing pauses (plus the
  count on a utility-QoS background queue: 25 samples of 1 ms for bench.md in the release app's typing sample), and at once when a document opens or reloads;
  while typing goes on the pill keeps the last count.

- A change that only renormalises the text (2026-11-28, `fix(editor)`). Before: typing or pasting `e` + U+0301 over `é` (or U+00C5
  over U+212B, the same length) never reached the document binding, so the document was not marked edited and the new bytes were
  not saved; a file changed on disk only so was not reloaded. Swift's `==` is canonical equivalence. Now `EditorCoordinator.sameUnits`
  (UTF-16 units) decides in `textDidChange`, `update(text:)` and `checkForExternalChange`, with the switch on or off.
- Fallback fonts (2026-11-28, `fix(styler)`). Before: AppKit's font fixing reuses, within one call, the fallback font it last
  picked, so a character's font depended on the text styled before it in the same pass: in `" C\n`m`🟽\n## party emoji 🎉"` the
  heading's 🎉 was drawn at 15.3 pt (the font picked for the lone skin-tone modifier in the code span) after a full restyle and at
  26.35 pt after a restyle of its own line. Now `MarkdownStyler.fixFallbackFonts` fixes the fonts of every paragraph that has a
  non-ASCII character on its own before the storage's pass, in `styleAll` and `style(lines:)`, so the heading's emoji is 26.35 pt
  either way. Open and full restyle cost unchanged within noise (bench.md and plain.md A/B, item 4).
- Text right above a table's header row (2026-11-28, `fix(analyzer)`). Before: in `Title line\n\nSome **bold** intro\nsecond `code`
  line\n| a | b |\n| - | - |\n| 1 | 2 |` the editor styled the word "line" of the title as code (cmark-gfm places the inline nodes of
  the text it splits off above a header from the top of the text, and its first line not at all, so "bold" was plain), and the
  table's lines started on that text: "Some **bold** intro" was the table's header line, "second `code` line" its delimiter row and
  the real header and delimiter rows were table rows, so no grid. Footnote references, emoji, sub/superscripts and `$…$` in that text
  were not found (the export left `:tada:` and `x^2^` as typed there). Now: `TableTails.splitAboveHeaders` gives that text a
  paragraph with real positions (only where that reads the same, see CLAUDE.md *Where a table ends*), so it is styled where it is,
  the table starts at its header row (a top-level one is a grid), and the editor and the export find the references, emoji,
  sub/superscripts and formulas in it. In the export a list item holding such text and its table stays tight, as cmark has it (it
  was decided by ranges, and the split-off paragraph had none: an item with a blank line above such text came out tight, now loose,
  as in GFM). Where the split would change the reading (a lazy header line, a reference definition at the start of the text, `\|`
  in a code span in it) cmark's parse is kept and the text is left unstyled instead of styled elsewhere. Guards:
  `TextAboveTableTests`, `TableTailsTests` (the two text-above-header cases now start the table at the header),
  `StylerTests.testTextRightAboveATableIsStyledWhereItIs`; mutations: no split and no unstyled fall-back (cmark's placement) fails
  the corpus property test and the app test; no split alone fails the records-on-the-right-characters tests.
- `TableTails` (DW-025) no longer skips its rule for a text without any `|` (2026-11-28, found by the incremental analysis' oracle).
  Plainly: `a\n:---\nb` alone used to read `b` as a table row; now it is text, as it already was whenever the document held a `|`
  anywhere.
  cmark-gfm, like GitHub (checked with `gh api markdown`), reads `a` over `:---` as a one-column table without a single pipe, and
  `b` under it as a row. The documented rule (CLAUDE.md, *Where a table ends*) is that under a delimiter row without a leading pipe a
  row has an unescaped pipe, so `b` is text. Before, that held only when the document had a `|` somewhere else: `a\n:---\nb\n` alone
  was a three-line table, the same lines followed by an unrelated `x | y` paragraph a two-line table and the paragraph `b` — the same
  text read differently depending on text elsewhere, in the editor and in the export alike (both parse through `TableTails`). Now both
  read it by the rule (`b` is a paragraph). Only documents with no `|` at all and a pipeless table change; a document without tables
  costs one walk of the top-level blocks more: `analyze` of `bench.md` 19.13 and 19.09 ms with the shortcut, 19.21 and 19.38 ms without; of a 2,002-line pipe-free `plain.md` 7.56 and 7.54 ms with, 7.49 and 7.57 ms without (release, thread CPU, median of 17, load 1.4–2.1: no difference beyond noise). Guards: `TableTailsTests.
  testAPipelessTableEndsAtItsLastRowWithOrWithoutAPipeElsewhere` and `testTheExportReadsAPipelessTableAsTheEditorDoes` (both fail with
  the shortcut back).
