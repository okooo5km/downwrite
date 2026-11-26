---
type: review
id: 2026-11-26-footnotes
plan: ./plan.md
reviewed: 2026-11-26
base: main (89dd74d)
head: 34d9742
pr: none (not pushed; the coordinating session merges)
---

# Review: real footnotes

## Summary

Important: 4 (fixed 4, open 0) · Nits: 15 (fixed 10, open 5, all recorded as known limitations)

Two fresh-context reviewers took no part in the build and reviewed by reading only (no build, no run): one over the Core diff (resolver, analyzer, export, tests), one over the app diff (styling, drawing, jumps, menu, popover, tests). Each finding was then fixed by the agent that built that half, with a test run against the unfixed code first and seen to fail (except where noted). Review-round commits: `51b66f3`, `1239f3f`, `e08e881`, `0c37577`, `02727a3`, `b719e72`, `1973cb0` (Core), `ce0b197` (app).

Pass results: **Bugs**, three Important in Core (a fence tracker regression, an empty first line taking the paragraph below, and see Security) and one in the app (responsive scrolling); numbering, ids, UTF-16 mapping, setext handling, callout/table-tail agreement between editor and export held up. **Security**, one Important: numeric character references could forge a footnote reference in the export (digits only, no injection, but duplicate ids); labels never reach an attribute; the sanitiser keeps the footnote markup unchanged. **Conventions**, Core stays pure Swift, offsets UTF-16, no new `StyleFlags`, no new dependency, every value-typed attribute compares by value (DW-024), CLAUDE.md updated, R11 of the export spec marked superseded for footnotes.

## Findings

| # | Area | Severity | Location | Finding | Status |
| --- | --- | --- | --- | --- | --- |
| C1 | Core | Important | `Footnotes.swift` fence tracker | A container-prefixed fence line (`> ````) closed or opened a top-level fence, so a later definition was read by cmark as a link reference definition and the export put a backslash inside a code block (regression from the old protect). | fixed `51b66f3` |
| C2 | Core / security | Important | `DocumentRenderer.textRun`, `Footnotes` sentinels | `[&#xE003;9-9&#xE004;]` rendered a reference; `1-1` next to a real `[^1]` duplicated `id="fnref-1"`. Now a sentinel counts only when the parsed text holds it literally and the per-export `FootnoteLedger` still expects it, once. | fixed `1239f3f` |
| C3 | Core | Important | `Footnotes.swift` definitions | `[^1]:` with an empty first line took the following unindented paragraph (common while typing a new note above text). Now only indented lines join until one opens the note's paragraph, as in cmark-gfm. | fixed `e08e881` |
| C4 | Core | Nit | candidate scan | `[^x]:` indented four or more spaces inside a list item is not a candidate, so cmark reads it as a link reference definition (same rule as the old protect). | open (known limitation) |
| C5 | Core | Nit | definition blanking | Blanking a definition between two lists joins them (`- a\n\n[^1]: x\n\n- b` is one loose list). Editor and export agree; GFM differs. | open (known limitation) |
| C6 | Core | Nit | analyzer `table()` | References in a table's source were hide-unless-touched, shifting monospaced columns. Now never hidden there. The range check that came with it found that cmark-gfm reports ranges after `\|` in a cell one short per escape; references are mapped from the cell's start (other inline styling in such a cell has the same pre-existing shift). | fixed `0c37577` |
| C7 | Core | Nit | unmasking | A document's own U+E00F became `[` after unmasking. The mask is now the first of U+E00F…U+E0FF the text does not contain. | fixed `02727a3` |
| C8 | Core | Nit | `Footnotes.number` | O(used notes × references) per keystroke; references are grouped once (6,000 notes: 4.6 s → 34 ms). | fixed `b719e72` |
| C9 | Core | Nit | export protect | A candidate line inside an HTML block is exported with a visible backslash (as before this change). | open (known limitation) |
| C10 | Core | Nit | fence tracker | An unclosed fence the tracker thinks is open (plain-indented fence in a list item, a quote fence across a blank line, a fence inside `<pre>` or a comment) hides every later definition. Needs malformed input. | open (known limitation) |
| C11 | Core | Nit | `DocumentRenderer` table weights | Print table column weights count the sentinel's length instead of the drawn digit. Cosmetic. | open |
| A1 | App | Important | `EditorTextView.scrollWheel` | The override opted every document out of responsive scrolling. Removed; the popover closes on the clip view's bounds change instead. | fixed `ce0b197` |
| A2 | App | Nit | popover | Key equivalents (⌘G, fold shortcuts, ⌘S), keys in a table cell and programmatic scrolls did not close it. Now `performKeyEquivalent`, a local key monitor while shown, and bounds change close it. The monitor has no unit test (synthesised events bypass the app's event queue). | fixed `ce0b197` |
| A3 | App | Nit | `footnoteHit` | Hovering the left strip of a grid table could pop a note from its last row. No target behind a grid, collapsed source or fold; hit box is the used rect. | fixed `ce0b197` |
| A4 | App | Nit | popover grace | It could stay open after leaving via the arrow strip. | fixed `ce0b197` |
| A5 | App | Nit | `closeFootnotePopover` | A cancelled pending hover left `hoveredFootnote` stale, so hover never restarted. | fixed `ce0b197` |
| A6 | App | Nit (test) | `FootnoteEditorTests` | "Leaving closes" read the real mouse position. Seam `footnotePointerLocation` added. | fixed `ce0b197` |
| A7 | App | Nit (test) | `FootnoteEditorTests` | "Never takes focus" could not fail. Now asserts the popover's window is not key; observers installed before `show`. | fixed `ce0b197` |
| A8 | App | Nit | coordinator `deinit` | Did not remove the popover's observers or close it (no leak today). Now does; no test. | fixed `ce0b197` |
| — | Core | Nit | analyzer | Found while building: `Title\n===\nmore` dimmed `more` as an underline (pre-existing). | fixed (`FootnotesTests.testTheLineAfterASetextUnderlineIsNotTheUnderline`) |

## Proof

- `scripts/ci-local.sh --no-e2e` at `34d9742`, under the machine-wide UI lock, run once for the review gate (`artifacts/summary.txt`): build clean; **Core 839 tests, 0 failures**; app tests: **only the 7 failures already on main** (coordinating session's baseline at e4a7f39, local environment: Chinese menu titles, scroller style, timing, bitmap sampling), none new:
  - `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`
  - `ImageDropFlowTests.testAnImageFileDroppedOnTheTextIsSavedLinkedAtTheDropPointAndPreviewed`
  - `ImageDropFlowTests.testTwoFilesAreInsertedInDropOrder`
  - `ImagePasteFlowTests.testOneUndoRemovesTheLinkAndLeavesTheFileAndRedoBringsItBack`
  - `ImagePasteFlowTests.testSeveralFilesGiveOneParagraphEachInOrder`
  - `StylerTests.testReachingTheEndOfALongDocumentCostsLittle`
  - `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`
- Targeted runs after the app review round (`--filter`, under the lock): `FootnoteEditorTests` 34, `CodeCopyTests` 38, `FoldTests` 71, `CalloutEditorTests` 12, `TypingStabilityTests` 11 — 166 tests, 0 failures.
- Every spec *Behaviour details* row has a Core test; the 300-document oracle and the CPU-time ratio tests (200 vs 0 notes < 6.5×, 400 vs 200 < 3×, linear numbering) pass. No wall-clock budget is asserted under `CI`.
- One unrelated timing flake seen once during a Core run under heavy machine load: `FoldingTests.testMappingScalesWithTheNumberOfFolds` (passed twice alone and in the gate run).

## Owed

- **Linux Core tests**: not run — this Mac has no Docker. CI's Linux job (or `scripts/linux-test.sh` elsewhere) must run them before merge.
- **e2e / `--selftest`**: not run (machine rule: only when essential). No self-test step was added for footnotes.
- **Hand checks in the real app** (not done): popover feel and placement, ⌘-click both ways, Edit menu enablement, VoiceOver actions, a printed/PDF page with notes.
- **Todoist card**: the backlog tools were not available in this session; a `DW-NNN` card is still to be filed and moved through the columns.
- **FEATURE-LIST.md** row: owed once the feature ships in a tagged release.
- **Merge**: `extensions()`, `inline()`, `DocumentHTML.prepare`, `DocumentRenderer` and `HeadingAnchor` are also edited by the LaTeX and supsub/ids changes; touch points are in the shared notes (`footnotes.md`).

## Disputed

None.
