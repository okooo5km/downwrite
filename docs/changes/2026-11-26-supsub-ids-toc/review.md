---
type: review
id: 2026-11-26-supsub-ids-toc
plan: ./plan.md
status: draft
reviewed: 2026-11-26
base: 3026918
head: fb4ecba
---

# Review: superscript/subscript shorthand, heading ids and an inline [TOC]

## Summary

Re-review at `fb4ecba` (the P2 fixes). Important: 2 (P2, open: finding 1 on the editor side, new finding 11) · fixed: 2 (findings 2, 10) · Minor: 7 (P3, open) · P1: none

Verdict: **changes requested.** The footnote rule (finding 2) and the window teardown (finding 10) are fixed and verified. Finding 1 is fixed only on the export side. The editor still draws a run that opens outside a link and closes inside its text (`x^a[b^c](u)`), so the two sides still disagree and the editor breaks the owner's rule (a). The new export rule for a footnote definition's first line (finding 11) fixes a rare case and breaks a common one. A definition written as prose, `[^1]: E=mc^2^ holds.`, used to agree on both sides and now disagrees. Both fixes are small: one guard in the analyzer, and a narrower definition rule.

First review at `e136c1d` (kept below): the heading-attribute, anchor and `[TOC]` parts are sound and well tested. The superscript scanner had two P2 problems (findings 1, 2) and `TOCCardTests` left one window open per test (finding 10).

Scope: `git diff 3026918..HEAD` (ae4c429..e136c1d), read in full: Core (`SupSubSyntax`, `InlineExtensions`, `HeadingAttributes`, `HeadingAnchor`, `TOCPlaceholder`/`TOCHTML`, `Analysis`, `MarkdownAnalyzer`, `DocumentRenderer`, `DocumentHTML`, `PrintStyle`), the app (`TOCCard.swift`, the `EditorView`/`EditorFolding` wiring), the new tests and `Tests/Fixtures/supsub.md`. I checked the findings with throwaway probe tests run through `SupSubTests.editorReading`/`exportReading` and `DocumentHTML.prepare`, then deleted the probes.

Checks that held up:
- Typing stability (DW-024): no new attribute types. The card is a subview, not an attribute. The reserved height depends only on the row count, and `apply` redraws only on a change. `testTypingBelowChangesNothingForTheCard` checks the edited ranges.
- TextKit 1: `textLayoutManager` is never touched.
- Linux-safe Core: `NSString(string:)`, no `as NSString`.
- Sanitizer: `<nav class="toc">`, heading `class`/`id` and `<sub>`/`<sup>` round-trip unchanged. Ids and classes go through `escapeAttribute`, and classes are ASCII by R7.
- Heading alignment between the analyzer and the renderer, with front matter, quotes and lists.
- `anchors` reduces to `unique` when there are no explicit ids.
- Reserved classes are dropped (`keep`, `callout-*`).
- `[toc]` with a definition stays a link.
- Theme and font changes reach the card through `reanalyze`.

## Findings

| # | Severity | Location | Finding | Failure scenario | Suggested fix |
|---|---|---|---|---|---|
| 1 | P2 | `Sources/DownwriteCore/DocumentRenderer.swift:421` (`flatten`, `case is Link`) vs `MarkdownAnalyzer.swift:851` | A superscript run that contains a link is accepted by the export and refused by the editor. The analyzer blanks the link's `](dest)` tail to U+0001, which stops the scan. The renderer's flattened text holds only the link's text, so the run matches. This breaks R3. The plan's Risks named this case, but the corpus has no row for it. | `x^a[b](u)c^ y`: editor shows the literal text, export writes `x<sup>a</sup><a href="u"><sup>b</sup></a><sup>c</sup>`. | In the renderer, drop a match that straddles or contains a `linked` range unless the whole match lies inside one link's text. That is what the analyzer's U+0001 does. Add corpus rows `sup-around-link none` and `sup-inside-link-text sup:"2"`. |
| 2 | P2 | `Sources/DownwriteCore/InlineExtensions.swift:46` (`superscripts`) | Only the *opening* `^` is barred after `[`. A footnote reference's `^` can still *close* a run. The intent's constraint says footnote references are never read as sub/superscript. | `Cost is O(2^n)[^1].` (a plain caret exponent followed by a footnote): both sides make `n)[` a superscript, hide the footnote's `^` and print `O(2<sup>n)[</sup>1].` | A `^` directly after `[` neither opens nor closes: stop the inner scan there (`u[j] == 94 && u[j-1] == 91` → no match). Add a corpus row `sup-before-footnote none` (`O(2^n)[^1]`). |
| 3 | P3 | `MarkdownAnalyzer.swift:342` | The attribute block's reveal is `lineReveal(l0)`, the heading's first line. In a multi-line setext heading the block sits on a later line, so it stays hidden while the caret is on that line (R10). | `a\nb {#x}\n---`: caret on `b {#x}` → the block is hidden (probe: marker reveal `{0,1}`, hidden at offset 3). | Use `lineReveal(c.line)`, or the union of the heading's text lines. |
| 4 | P3 | `MarkdownAnalyzer.swift:851` (InlineAttributes is not protected) | swift-markdown parses `^[text](attrs)` as `InlineAttributes`. The export already drops the `^` and `(attrs)` (that predates this change). The editor now also draws a superscript over the whole source. | `text^[1](#ref)^`: editor draws a superscript over `[1](#ref)`, export prints `text1^`. Citation-style `^[1](#ref)^` is a plausible thing to type. Re-review: the same parse also hits a superscript followed *directly* by a link, `x^2^[a](u)` (editor `sup:"2"`, export none), because the closing `^` plus the link is read as `InlineAttributes`. That is a more likely thing to type (`E=mc^2^[ref](u)`). | Protect an `InlineAttributes` node's source in `inline` (as code is), or skip runs that start with `^[`. A corpus row either way. |
| 5 | P3 | `MarkdownAnalyzer.swift:720` (only an image's tail is protected) vs renderer (`Image` → U+0001) | A superscript inside an image's alt text is drawn by the editor but not by the export. | `![x^2^](a.png)`: editor `sup:"2"`, export none. | Protect the whole image range in the analyzer (or the alt text) for the superscript pass. |
| 6 | P3 | `DocumentRenderer.swift` (`flatten`: reads the decoded `Text`) | A caret written as an entity is a delimiter to the export but not to the editor. The escaped-caret mapping gives up when the counts differ. | `a&#94;x^ b`: export `sup:"x"`, editor none. `[^1]: E=mc^2^` is in the same family: it is a link reference definition to the editor's cmark, while the export's footnote protection makes it a paragraph (export `sup:"2"`, editor none). It is the known pre-parse divergence that `CLAUDE.md` mentions for callouts. | When the source's caret count differs from the text's, put the offsets of the carets that are not in the source into `noOpen` and also refuse them as closers. Or accept this and record it like the callout pre-parse case. |
| 7 | P3 | `SupSubSyntax.swift:13` vs `InlineExtensions.swift:46` | The two rules mean different things by "whitespace". The subscript rule rejects only space, tab and line breaks; the superscript rule rejects all of `\s` (NBSP, ideographic space …). | `a~b\u{00A0}c~d` is a subscript, `a^b\u{00A0}c^d` is not. Editor and export agree, so this is only an inconsistency. | Use one `isWhitespace` for both (spec R1/R2 wording). |
| 8 | P3 | `Tests/DownwriteTests/TOCCardTests.swift:119` and others | Test gaps. `testRowsHaveAPointingHandCursorRect` checks row geometry, not the cursor rect (R18). R17's rename, re-level and typing-above cases (the card follows the line) are untested. The truncation in R15 is untested. The R4 drawing of the shorthand (baseline offset, smaller size) has no styler test, though the plan listed additions to `StylerTests`, `SourceViewTests`, `FoldTests`, `DocumentHTMLTests` and `AnalyzerTests`. The editor-side R11 link click (`scrollToHeading` through `resolve`) has no app test. M2 is caught by a single export-side corpus row (`sup-adjacent-footnotes`). | A regression in any of these goes unnoticed. | Add the missing cases, or amend the plan's *Proof* to what is covered. |
| 9 | P3 | `docs/changes/2026-11-26-supsub-ids-toc/spec.md` (R13 wording) | The spec allows leading tabs before `[TOC]`. cmark makes a leading tab an indented code block, so that case can never be a placeholder. | None in the code; the spec wording is wrong. | Fix the spec's R13 wording ("up to three spaces"). |
| 10 | P2 | `Tests/DownwriteTests/TOCCardTests.swift:12` (`make`) and `:138` | Each of the 12 tests creates an `EditorHarness`, which owns an `NSWindow` (`Harness.swift:28`). Nothing closes it: no `tearDown`, no `addTeardownBlock`. The harness itself does not close windows either. Boss has ruled that new app tests which create a window must close it in teardown. | Every run of the class leaves 12 more windows on the desktop, adding to the 500+ a full run already leaves. | In `make` and in the two tests that build their own harness, add `addTeardownBlock { h.window.isReleasedWhenClosed = false; h.window.close() }`. Or fix it once in `EditorHarness` for every class, which is the harness fix the coordinator is tracking. |
| 11 | P2 | `Sources/DownwriteCore/DocumentRenderer.swift:359` (`definitionEnd`, added in `fb4ecba`) | The export now skips every superscript on the first line of a paragraph that starts `[^id]:`. The editor skips it only when cmark reads that line as a link reference definition. That happens only when what follows the colon is a single destination, optionally with a quoted title. A footnote written as prose is not a definition to cmark. It is a paragraph, and the editor draws its superscript. Before `fb4ecba` both sides agreed on the prose case and disagreed on the single-token case (finding 6). Now it is the other way round, and prose is what a footnote normally holds. The rule also fires inside quotes and list items, where the source is never protected. | Probes at `fb4ecba` (editor / export): `[^note]: The formula E=mc^2^ holds.` `sup:"2"` / none. `[^note]: E=mc^2^ holds` `sup:"2"` / none. `- [^note]: E=mc^2^ holds` `sup:"2"` / none. `> [^note]: E=mc^2^ holds` `sup:"2"` / none. `[^a][^b]: x^2^` `sup:"2"` / none. With the rule disabled, the first two agree (`sup:"2"`) and only `[^note]: E=mc^2^` (the corpus row `sup-footnote-definition-tail`) disagrees. Spec R2 and the plan's Deviations say the editor reads "the first line of a footnote definition" as a link reference definition. That is true only for the single-token form. | Skip only the lines cmark actually consumed as link reference definitions. The renderer could get from `prepare`'s analysis the definition lines that no inline container covers. Or test the line against the link-reference-definition grammar (label, `:`, one destination, optional quoted title, nothing else). Or drop the rule and leave the single-token case with finding 6's known pre-parse divergence. Add corpus rows for the prose form, in a list item and in a quote. Fix the R2 and Deviations wording to match. |


### Status of the P2 findings at `fb4ecba`

| # | Status | How verified |
|---|---|---|
| 1 | **still open (editor side)** | The export half is fixed: the renderer drops a run that overlaps a link's flattened text without lying wholly inside it. The new rows `sup-around-link`, `sup-inside-link-text` and `sup-ending-in-link` pass, and disabling that guard fails `sup-around-link`. The analyzer was not changed. It blanks only the link's `](dest)` tail, not its opening `[`. So a run that opens before a link and closes inside the link's text is still drawn. Probes (editor / export): `x^a[b^c](u) y` `sup:"ab"` / none. `x^a[b^](u) y` `sup:"ab"` / none. `x^a[b^c][r]` with `[r]: u` `sup:"ab"` / none. `x^a[b^c]` with `[b^c]: u` `sup:"ab"` / none. This breaks owner decision (a), spec R2 and R3. Suggested fix: in `MarkdownAnalyzer.extensions`, also skip a run that intersects a link's `range` unless it lies wholly inside that link's `textRange`. Add the corpus row `sup-starting-before-link none` (`x^a[b^c](u) y`). Cases that agree: runs inside one link's text (inline, reference, nested-link inner text), runs around or after links, runs ending in or across two links, autolinks and bare URLs inside or next to a run, a link destination with `^`. |
| 2 | **fixed** in `fb4ecba` | `InlineExtensions.superscripts` stops at a closing `^` directly after `[`. All four required rows exist on both sides and pass: `sup-footnote-only` (`[^1]`), `sup-then-footnote` (`x^2^[^1]`), `sup-footnote-definition` (`[^note]:`), `sup-before-footnote` (`O(2^n)[^1]`), plus `sup-caret-footnote-closer`. Probes that agree on both sides: `[^1]^x^` → `sup:"x"`; `^a[^1]^` → none; `a^b[^1]c^ d^e^` → `sup:"e"`; `[^1]x^2^` → `sup:"2"`; a definition whose indented second line holds `x^2^` → `sup:"2"`; `text\n[^1]: x^2^` → `sup:"2"`. M2 re-run: removing only the opener rule fails `sup-caret-footnote-closer`. Removing only the new closer rule fails `sup-before-footnote` and `sup-caret-footnote-closer` (editor and export, 4 failures). The plan's claim holds. The definition-line part of the same commit is finding 11. |
| 10 | **fixed** in `fb4ecba` | Every harness in `TOCCardTests` is built through `harness(_:)`, which registers `addTeardownBlock { isReleasedWhenClosed = false; close() }`. No other `EditorHarness(` call is left in the file, and the shared `EditorHarness` is untouched. Run under the UI-test lock: 12 tests, 0 failures, no crash on close. |

## Requirement coverage

| Req | Implemented | Tested | Notes |
|---|---|---|---|
| R1 subscript | yes | corpus, `testSubscriptRule` | |
| R2 superscript | partly | corpus, `testSuperscriptRule` | finding 2 fixed. Findings 1 (editor side) and 11 are open; 4, 5 and 6 are P3 |
| R3 one rule, corpus agrees | partly | `testCorpusAgreesInEditorAndExport` | the corpus agrees, but probes outside it do not (findings 1 and 11) |
| R4 editor look, markers | yes | reveal tests (Core) | no drawing test (finding 8) |
| R5 export sub/sup/del | yes | `testExportWritesSubAndSupWithoutDelimiters` | |
| R6 titles drop delimiters | yes | `testHeadingTitlesDropTheDelimiters` | |
| R7 recognition | yes | `testRecognisedBlocks`, `testRejectedBlocks`, spec table | |
| R8 title/contents/slug | yes | `testTheBlockIsNotPartOfTheTitle` | |
| R9 anchors | yes | `HeadingAnchorTests` (new cases, equivalence) | deviation for repeated ids recorded |
| R10 editor hiding | yes (single-line) | `testTheBlockIsAMarkerWithTheHeadingLineAsReveal` | finding 3 (multi-line setext) |
| R11 editor links | yes | Core `resolve` tests | no app click test (finding 8) |
| R12 export id/class | yes | `testTheExportCarriesIdAndClasses`, `testTheExportDropsClassesThePageUses`, `testReservedClassNamesFollowTheStylesheet` | |
| R13 [TOC] recognition | yes | `TOCPlaceholderTests` | finding 9 (spec wording) |
| R14 what it lists | yes | `testNestedListMatchesTheSidebar`, `testTheListHoldsHeadingsAboveAndBelow…` | |
| R15 card | yes | `testCardListsTheHeadings…`, `testNoHeadingsShowsOneMutedLine` | truncation untested |
| R16 reveal | yes | `testCaretOnTheLineRevealsTheSourceAndHidesTheCard` | |
| R17 live | yes | `testAddingAHeadingAddsARow`, `testTypingBelowChangesNothingForTheCard` | rename/re-level/typing above untested |
| R18 click | yes | `testClickingARow…`, `testClickingTheCardOutsideRows…` | cursor not asserted |
| R19 accessibility | yes | `testRowsAreAccessibilityButtonsThatPress` | |
| R20 source view, folds | yes | `testSourceViewShowsNoCard`, `testAFoldedPlaceholderLineShowsNoCard` | |
| R21 export list | yes | `TOCPlaceholderTests` (nesting, empty, sanitizer, text alone) | |
| R22 no change elsewhere | yes | `testHeadingsWithoutABlockAreUnchanged`, `testWithoutExplicitIdsAnchorsAreExactlyUnique`, strike rows | |

## Test results

Re-review at `fb4ecba`:
- Core, macOS: `swift test --filter DownwriteCoreTests`, 842 tests, 0 failures.
- App, under the UI-test lock: `TOCCardTests`, 12 tests, 0 failures. Afterwards no `xctest` process of this worktree was left running.
- Probe tests and mutations were throwaway. They ran through `SupSubTests.editorReading`/`exportReading` in a temporary `ZZProbeTests.swift`, which is now deleted. Every product file touched for a mutation was restored with `git checkout`, and the tree was clean before this commit.

First review at `e136c1d`:
- Core: 842 tests, 0 failures. App classes `TOCCardTests`, `TypingStabilityTests`, `SourceViewTests` and `TOCTests`: 50 tests, 0 failures.

Pre-existing failures on `main` (`e4a7f39`, the coordinator's baseline under the lock). These 7 fail there too, for machine-environment reasons (Chinese undo/redo titles, scroller style, timing budget, pixel sampling):
  - `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`
  - `ImageDropFlowTests.testAnImageFileDroppedOnTheTextIsSavedLinkedAtTheDropPointAndPreviewed`
  - `ImageDropFlowTests.testTwoFilesAreInsertedInDropOrder`
  - `ImagePasteFlowTests.testOneUndoRemovesTheLinkAndLeavesTheFileAndRedoBringsItBack`
  - `ImagePasteFlowTests.testSeveralFilesGiveOneParagraphEachInOrder`
  - `StylerTests.testReachingTheEndOfALongDocumentCostsLittle`
  - `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`

  Pass criterion: no app failures outside these 7.

Owed before merge:
- The full `swift test` app suite and `scripts/ci-local.sh --no-e2e`. Both wait on the coordinator's `EditorHarness` fix, because the harness leaves a window open per test. Until then, app tests run only as targeted classes. Both must pass with no failures outside the 7 above.
- Linux tests (`scripts/linux-test.sh`). Docker is not installed on this machine. The new Core code avoids the known Linux pitfalls but has not run on Linux.
- Findings 1 (editor side) and 11: both P2, open.
- The P3 findings (3–9) stay open as follow-ups, unless they are fixed or accepted with a reason.

## Mutation results

Run by the reviewer in a scratch worktree at `e136c1d`, `swift test --filter DownwriteCoreTests` each time (the clean run gave 842 tests, 0 failures):

| Mutation | Change | Result |
|---|---|---|
| M1 every single-tilde strike is a subscript | `SupSubSyntax.isSubscript(open:content:)` returns true for `open == 1` | killed: 8 failures (`testCorpusAgreesInEditorAndExport` editor and export rows `strike-middle` and `strike-gfm-space`, `testSubscriptRule`, `testExportWritesSubAndSupWithoutDelimiters`) |
| M2 drop the "not after `[`" rule | `u[i - 1] != 91` removed from the scanner | killed: 1 failure (export row `sup-adjacent-footnotes`); thin, see finding 8 |
| M3 slugs claimed before explicit ids | the two claim loops in `HeadingAnchor.anchors` swapped | killed: 8 failures (`testAnExplicitIdIsClaimedBeforeAnyEarlierSlug`, `testAnIdTheDocumentRepeatsOrCollides…`, `testAnchorsAreTheHeadingsOwn`) |
| M4 placeholder accepted inside a quote | `p.parent is Document` removed from `TOCPlaceholder.isPlaceholder` | killed: 1 failure (`testAPlaceholderInAQuoteOrListStaysText`) |

The implementer's report that all four mutations are killed is confirmed.

Re-review at `fb4ecba` (`swift test --filter SupSubTests`):

| Mutation | Change | Result |
|---|---|---|
| M2a opener rule only | `u[i - 1] != 91` removed | killed: 1 failure (`sup-caret-footnote-closer`) |
| M2b closer rule removed | `u[j - 1] != 91` removed | killed: 4 failures (`sup-before-footnote` and `sup-caret-footnote-closer`, editor and export) |
| M5 export link-boundary guard off | the `linked.contains` check in `inlines(of:)` disabled | killed: 1 failure (export `sup-around-link`) |
| M6 definition-line rule off | `if a < definitionEnd { continue }` removed | killed: 1 failure (export `sup-footnote-definition-tail`), but the prose probes then agree (finding 11) |

## Disputed

None yet.
