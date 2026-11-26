---
type: review
id: 2026-11-26-latex-math
plan: ./plan.md
reviewed: 2026-11-26
base: main (414d7ed, merged in; the build started from 89dd74d)
head: 1ecd9d1
pr: none (not pushed; the coordinating session merges)
---

# Review: typeset LaTeX math

## Summary

Important: 9 (fixed 9, open 0) · Nits: 10 (fixed 9, open 1 with its reason)

Inline `$…$`, display `$$…$$` and ```` ```math ```` fences are typeset with a vendored SwiftMath in the editor (drawn inline on the baseline, cards for blocks, source revealed with the caret) and exported as inline vector SVG. The nine plan steps were built one at a time by implementing agents and checked after each. Two fresh-context reviewers who took no part in the build then read the whole diff (no build, no run): one over Core and the export path, one over the app target and the vendored library. Their findings were reproduced with a failing test first and fixed by one agent; one review round, as agreed.

Pass results. **Bugs:** four Important in Core (a parse loop that never settled left editor and export disagreeing; a reference link lost; a quadratic block scan; nesting limits that did not count brace-less nesting, which turned out to be a real stack overflow) and two in the app (a restyle inside `setFrameSize`; formulas over right-to-left text). **Security:** clean: a document cannot forge a slot, the `aria-label` and fallbacks are escaped at the point of interpolation, path data and fills are validated, nothing bypasses `HTMLSanitizer`, the CSP is unchanged. **Vendoring:** `diff -r` against upstream at the pinned commit shows exactly patches P1 to P5; licence files are byte-identical to upstream. **Performance:** one Important, found by measurement after the reviews (below).

## Findings

| # | Area | Severity | Location | Finding | Status |
| --- | --- | --- | --- | --- | --- |
| C1 | Core | Important | `MathSyntax.parse` fixpoint | `[a]: $x y$` + `See [a].` and `[t](é$x($)` never settle: the formula's own mask turns its line into a link definition, unmasking undoes it. At the cap the tree was a masked parse whose formulas had been dropped, so the editor had a link with U+E005 in its destination and the export did not. Now past the cap only formulas both masked and found are kept and the text is parsed again until nothing drops out; the tree returned is always parsed with exactly the formulas returned; `converged` says whether it settled; `maxPasses` 6. | fixed `9a2b7eb` |
| C2 | Core | Important | inline scan, link protection | A shortcut or collapsed reference link whose label holds a formula (`[$x$]`, `[$x$][]`) stopped being a link, because the masked label no longer matched its definition. Those links are now protected whole. | fixed `9a2b7eb` |
| C3 | Core | Important | `$$` block candidates | N unclosed `$$ a` lines in one paragraph cost O(N²) on every analysis (6,000 lines: 1.50 s). One backward pass now gives each line its next closer and next blank line (0.028 s; doubling N costs 1.79×). | fixed `9a2b7eb` |
| C4 | Core / app | Important | `MathLimits` | Only `{`, `\left` and `\begin` counted, so `\sqrt\sqrt…x` passed. Measured: 48 levels overflow a 512 KB stack (where the export typesets), 800 the main thread's 8 MB: a crash, not a slow formula. Every argument-taking command, scripts, `\over`-style fractions and `[…]` now count, and a stray closer buys no headroom; a test typesets 152 kinds of nesting at the deepest accepted level on a 512 KB stack. | fixed `9a2b7eb` |
| C5 | Core | Nit | `MathExport` validation | `$` in the two regexes also matches before a final line break; anchored with `\A…\z`. | fixed `9a2b7eb` |
| C6 | Core | Nit | inline display | `$$$x$$` gave a formula whose source began with `$`; `$$x$$` over `===` is now a block then a paragraph (named in spec R30). | fixed `9a2b7eb` |
| C7 | Core | Nit | `MathSyntaxTests` | Three assertions on `passes` could not fail; they now assert `converged` and a real pass count. | fixed `9a2b7eb` |
| A1 | App | Important | `EditorTextView.setFrameSize` | The column-width restyle edited the storage at once, possibly in the middle of layout. It now waits one run-loop turn, like `scheduleReposition`. | fixed `2b61d14` |
| A2 | App | Important | inline drawing | In a right-to-left run the reserved space lies to the left of the glyph, so the formula was drawn over its neighbours. A formula on a line with right-to-left text now stays source (a named limit). | fixed `2b61d14` |
| A3 | App | Important | fuzz in `MathRendererTests` | The token set had no `[`, `]`, `\sqrt[`, `\begin{`, non-ASCII, the kind of path the one trap found so far (P5) came from. Added; five more seeds of 10,000 cases found nothing. | fixed `2b61d14` |
| A4 | App | Nit | `MathCache` | One layout shared by a formula drawn in two colours rebuilt its lines on every repaint. Each colour has its own layout; a theme switch typesets nothing. | fixed `2b61d14` |
| A5 | App | Nit | tests | Added: a tall formula starting the second visual line; a font size or family change; a math card next to a Mermaid or image card. | fixed `2b61d14` |
| A6 | App | Nit | `SelfTestMath` | Left the theme preference at light; now restored. | fixed `2b61d14` |
| A7 | App | Nit | `exportOutcomes` | `concurrentPerform` inside a detached task ties up one concurrency thread; bounded, noted in a comment. | fixed `2b61d14` |
| D1 | Docs | Important | CLAUDE.md, Licensing | "Permissive licences only" contradicted the font that ships (GUST Font License, LPPL 1.3c based). The exception approved at the plan gate is now recorded there. | fixed `2b61d14` |
| D2 | Docs | Nit | README | "Under 10 MB" was already untrue before this change; now the measured figure. | fixed `2b61d14` |
| P1 | App | Important | preview-block lookup in the styler | Every line of every restyle rebuilt and sorted the whole preview-block list (all formulas) to ask whether the line was in a block: a keystroke outside any formula cost 3.05× main. The lookup reads the lists directly with a binary search. | fixed `60d4c2e` |
| M1 | Merge | Nit | sup/sub vs math | The sup/sub branch kept math out with two regexes that disagreed with R1, so `a$b x^2^ c$` (not a formula) lost its superscript; both now read text with the real formulas masked. | fixed `bf7350b` |
| O1 | App | Nit | tooltip | No test can make AppKit show a tooltip; the note is on the `.toolTip` attribute and returned by the tooltip delegate, both tested, and the real-app step checks both. Seeing it pop up is a hand check. | open (hand check) |

## Departures from the spec and plan

All recorded in `plan.md` under each step. The ones that change behaviour:

- **R1 refined** (spec updated): a formula holds no unescaped `$` (`costs $5 or $x^2$` is a price and a formula), and only ASCII letters and digits block a delimiter, so `设$x$为实数` is math.
- A formula on a line with right-to-left text stays source (A2).
- A `$$` block directly under a table row is a block; an unclosed `math` fence at the end of a document is a block; `\|` in a table-cell formula becomes `|`.
- The export's slot also carries the formula as typed, so a page assembled without outcomes shows the source.
- SwiftMath's `\color` takes `#rrggbb` only. `array`, `\tag`, `\label`, `\newcommand`, `\middle`, `\cancel`, `\hspace`, `\href`, `\ce` are not supported and show an error note (README lists them).
- The branch was brought up to main by merging (four merges: footnotes, syntax highlighting, sup/sub + ids + `[TOC]`, extension pack), not rebasing; each has its coexistence tests and a note in `plan.md`.

## Tests

Final gate, once, under the machine-wide lock, at `1ecd9d1`: `scripts/ci-local.sh --no-e2e`.

- Build: clean.
- `DownwriteCoreTests`: 1,164 tests, 0 failures.
- `DownwriteTests`: 754 tests, 6 failing, all failing on main on this Mac too (below). No new failure.
- `scripts/build-app.sh`: `dist/Downwrite.app` is 14,012 KB; the font and its table are in `Contents/Resources`.
- Real-app math step, once, from a copy with its own bundle ID (`--selftest-math-only`): exit 0, 38 PASS, 0 FAIL, "ALL CHECKS PASSED" (font inside the bundle, ink in the first formula, reveal and hide, error underline and note, cards and labels, fold, source view, exported HTML with `<svg class="math"`). The light and dark captures show typeset, centred display formulas with nothing clipped or overlapping.

Failing on main as well (environment: Chinese system locale gives "撤销…/重做…" menu titles, scroller style, colour sampling), as the coordinating session's baseline lists:

- `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`
- `ImageDropFlowTests.testAnImageFileDroppedOnTheTextIsSavedLinkedAtTheDropPointAndPreviewed`
- `ImageDropFlowTests.testTwoFilesAreInsertedInDropOrder`
- `ImagePasteFlowTests.testOneUndoRemovesTheLinkAndLeavesTheFileAndRedoBringsItBack`
- `ImagePasteFlowTests.testSeveralFilesGiveOneParagraphEachInOrder`
- `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`
- `StylerTests.testReachingTheEndOfALongDocumentCostsLittle` (the seventh on that list; it passed in this run)

Mutations: M1 to M16 of the plan were each applied, seen to fail the named test, and reverted, at the step the plan names (M6 needed its test fixed first: the cost test had switched the cache back on). So were the review fixes' own (C1's loop removed, C3's old scan, P1's old lookup: ratio 2.40 against a limit of 1.7, P5 reverted: the test traps).

## Performance and resources

One 2,000-line document with 386 inline formulas (about 40 distinct sources) and 60 display blocks; thread CPU time, debug build, one run each.

| | Before the fix (8eb8208) | After (60d4c2e) | main at e621af5 (math shown as source) |
| --- | --- | --- | --- |
| Open (analysis, full style, layout) | 0.334 s | 0.142 s | 0.178 s |
| One keystroke outside any formula | 0.212 s | 0.127 s | 0.069 s |
| Resident memory with the document open | 91.0 MB | not re-measured | 83.8 MB |

- The keystroke is 1.34× the same keystroke in the same text with the dollars replaced (0.095 s on this branch: the sup/sub, ids and `[TOC]` work merged since raised the base above main's 0.069 s). What math adds: 27 ms of analysis (12 ms is the second cmark parse that mask-and-reparse needs; the rest is the formula scan on both passes) and 7 ms styling the formulas' own lines. Typing outside a formula typesets nothing (`typesetCount` test).
- Guard: `MathEditorTests.testAKeystrokeOutsideAFormulaCostsLittleMoreThanInTheSameTextWithoutMath` (ratio 1.33, limit 1.7).
- Typesetting is cached per (source, style, size, colour) and bounded (dropped past 2 × the document's formulas + 512 on a full restyle); the font loads once; a card is a plain view per visible display block, no web view.
- App size: +1.6 MB for this feature (font 0.8 MB, code 0.8 MB), measured at step 1.

## Not done

- **Linux:** not run and not owed (Boss, 2026-11-26: macOS only).
- **Full e2e** (`ci-local.sh` without `--no-e2e`): not run; only the math step was. The coordinating session runs the whole e2e on the merged main.
- **Todoist card DW-004:** never moved; this session has no Todoist tool or `todoist-agent-backlog` skill.
- **`FEATURE-LIST.md` row:** owed once the feature ships in a tagged release.
- **By hand:** the error tooltip popping up on hover (O1); VoiceOver reading an inline formula as its source and a card as "Math …"; `Tests/Fixtures/math.md` in the six built-in themes and one imported theme; the exported HTML in Safari and one other browser at 400 % zoom; a printed page.
- **Follow-up, not in this change:** pasting an image with the caret inside a `$$` block puts it inside the formula (a one-line rule in `ImagePlacement`).
