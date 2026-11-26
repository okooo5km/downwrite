---
type: review
id: 2026-11-26-supsub-ids-toc
plan: ./plan.md
status: draft
reviewed: 2026-11-26
base: 3026918
head: e136c1d
---

# Review: superscript/subscript shorthand, heading ids and an inline [TOC]

## Summary

Important: 3 (P2, open) · Minor: 7 (P3, open) · P1: none

Verdict: **changes requested.** The heading-attribute, anchor and `[TOC]` parts are sound and well tested. The superscript scanner has two P2 problems. A run that contains a link is read differently in the editor and the export (R3). A footnote reference's `^` can close a superscript, which breaks the footnote; the intent rules that out. Both need a small fix and a corpus row each. `TOCCardTests` also leaves one window open per test (P2, finding 10). The P3s are edge cases and test gaps that can be fixed or accepted.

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
| 4 | P3 | `MarkdownAnalyzer.swift:851` (InlineAttributes is not protected) | swift-markdown parses `^[text](attrs)` as `InlineAttributes`. The export already drops the `^` and `(attrs)` (that predates this change). The editor now also draws a superscript over the whole source. | `text^[1](#ref)^`: editor draws a superscript over `[1](#ref)`, export prints `text1^`. Citation-style `^[1](#ref)^` is a plausible thing to type. | Protect an `InlineAttributes` node's source in `inline` (as code is), or skip runs that start with `^[`. A corpus row either way. |
| 5 | P3 | `MarkdownAnalyzer.swift:720` (only an image's tail is protected) vs renderer (`Image` → U+0001) | A superscript inside an image's alt text is drawn by the editor but not by the export. | `![x^2^](a.png)`: editor `sup:"2"`, export none. | Protect the whole image range in the analyzer (or the alt text) for the superscript pass. |
| 6 | P3 | `DocumentRenderer.swift` (`flatten`: reads the decoded `Text`) | A caret written as an entity is a delimiter to the export but not to the editor. The escaped-caret mapping gives up when the counts differ. | `a&#94;x^ b`: export `sup:"x"`, editor none. `[^1]: E=mc^2^` is in the same family: it is a link reference definition to the editor's cmark, while the export's footnote protection makes it a paragraph (export `sup:"2"`, editor none). It is the known pre-parse divergence that `CLAUDE.md` mentions for callouts. | When the source's caret count differs from the text's, put the offsets of the carets that are not in the source into `noOpen` and also refuse them as closers. Or accept this and record it like the callout pre-parse case. |
| 7 | P3 | `SupSubSyntax.swift:13` vs `InlineExtensions.swift:46` | The two rules mean different things by "whitespace". The subscript rule rejects only space, tab and line breaks; the superscript rule rejects all of `\s` (NBSP, ideographic space …). | `a~b\u{00A0}c~d` is a subscript, `a^b\u{00A0}c^d` is not. Editor and export agree, so this is only an inconsistency. | Use one `isWhitespace` for both (spec R1/R2 wording). |
| 8 | P3 | `Tests/DownwriteTests/TOCCardTests.swift:119` and others | Test gaps. `testRowsHaveAPointingHandCursorRect` checks row geometry, not the cursor rect (R18). R17's rename, re-level and typing-above cases (the card follows the line) are untested. The truncation in R15 is untested. The R4 drawing of the shorthand (baseline offset, smaller size) has no styler test, though the plan listed additions to `StylerTests`, `SourceViewTests`, `FoldTests`, `DocumentHTMLTests` and `AnalyzerTests`. The editor-side R11 link click (`scrollToHeading` through `resolve`) has no app test. M2 is caught by a single export-side corpus row (`sup-adjacent-footnotes`). | A regression in any of these goes unnoticed. | Add the missing cases, or amend the plan's *Proof* to what is covered. |
| 9 | P3 | `docs/changes/2026-11-26-supsub-ids-toc/spec.md` (R13 wording) | The spec allows leading tabs before `[TOC]`. cmark makes a leading tab an indented code block, so that case can never be a placeholder. | None in the code; the spec wording is wrong. | Fix the spec's R13 wording ("up to three spaces"). |
| 10 | P2 | `Tests/DownwriteTests/TOCCardTests.swift:12` (`make`) and `:138` | Each of the 12 tests creates an `EditorHarness`, which owns an `NSWindow` (`Harness.swift:28`). Nothing closes it: no `tearDown`, no `addTeardownBlock`. The harness itself does not close windows either. Boss has ruled that new app tests which create a window must close it in teardown. | Every run of the class leaves 12 more windows on the desktop, adding to the 500+ a full run already leaves. | In `make` and in the two tests that build their own harness, add `addTeardownBlock { h.window.isReleasedWhenClosed = false; h.window.close() }`. Or fix it once in `EditorHarness` for every class, which is the harness fix the coordinator is tracking. |

## Requirement coverage

| Req | Implemented | Tested | Notes |
|---|---|---|---|
| R1 subscript | yes | corpus, `testSubscriptRule` | |
| R2 superscript | partly | corpus, `testSuperscriptRule` | findings 2, 4, 5, 6 |
| R3 one rule, corpus agrees | partly | `testCorpusAgreesInEditorAndExport` | finding 1 (no row for a link inside a run) |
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

- Core, macOS, at `e136c1d`: `swift test --filter DownwriteCoreTests`, 842 tests, 0 failures.
- App tests run by the reviewer at `e136c1d` (under the UI-test lock): `TOCCardTests`, `TypingStabilityTests`, `SourceViewTests`, `TOCTests`: see the line below.
- Result: all four classes passed (50 tests in all, `TOCCardTests` 12 of them, 0 failures). No full app suite was run, by rule (below).
- The coordinating session ran the macOS baseline on `main` (`e4a7f39`) under the lock. These 7 tests fail there too, for machine-environment reasons (Chinese undo/redo titles, scroller style, timing budget, pixel sampling). They are **pre-existing failures on main**:
  - `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`
  - `ImageDropFlowTests.testAnImageFileDroppedOnTheTextIsSavedLinkedAtTheDropPointAndPreviewed`
  - `ImageDropFlowTests.testTwoFilesAreInsertedInDropOrder`
  - `ImagePasteFlowTests.testOneUndoRemovesTheLinkAndLeavesTheFileAndRedoBringsItBack`
  - `ImagePasteFlowTests.testSeveralFilesGiveOneParagraphEachInOrder`
  - `StylerTests.testReachingTheEndOfALongDocumentCostsLittle`
  - `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`

  Pass criterion: no app failures outside these 7. The build's own report listed three `ImagePasteFlowTests` failures and no `StylerTests` one. Check the next full run against the list above.
- I started my own run of these tests at `3026918`, then stopped it once the coordinator's baseline was available. The temporary worktrees are removed and none of my `xctest`/Downwrite processes are left running.
- **Debt:** Linux tests (`scripts/linux-test.sh`) could not run, because Docker is not installed on this machine. The new Core code avoids the known Linux pitfalls, but it has not been run on Linux.
- **Owed, pending the harness fix:** the full `swift test` app suite and `scripts/ci-local.sh --no-e2e`. Under the coordinator's rule (the harness leaves a window open per test), app tests may only be run as targeted classes until the coordinator says the harness is fixed. Both gates still have to pass (no failures outside the 7 above) before merge.

## Mutation results

Run by the reviewer in a scratch worktree at `e136c1d`, `swift test --filter DownwriteCoreTests` each time (the clean run gave 842 tests, 0 failures):

| Mutation | Change | Result |
|---|---|---|
| M1 every single-tilde strike is a subscript | `SupSubSyntax.isSubscript(open:content:)` returns true for `open == 1` | killed: 8 failures (`testCorpusAgreesInEditorAndExport` editor and export rows `strike-middle` and `strike-gfm-space`, `testSubscriptRule`, `testExportWritesSubAndSupWithoutDelimiters`) |
| M2 drop the "not after `[`" rule | `u[i - 1] != 91` removed from the scanner | killed: 1 failure (export row `sup-adjacent-footnotes`); thin, see finding 8 |
| M3 slugs claimed before explicit ids | the two claim loops in `HeadingAnchor.anchors` swapped | killed: 8 failures (`testAnExplicitIdIsClaimedBeforeAnyEarlierSlug`, `testAnIdTheDocumentRepeatsOrCollides…`, `testAnchorsAreTheHeadingsOwn`) |
| M4 placeholder accepted inside a quote | `p.parent is Document` removed from `TOCPlaceholder.isPlaceholder` | killed: 1 failure (`testAPlaceholderInAQuoteOrListStaysText`) |

The implementer's report that all four mutations are killed is confirmed.

## Disputed

None yet.
