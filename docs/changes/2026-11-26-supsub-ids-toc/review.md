---
type: review
id: 2026-11-26-supsub-ids-toc
plan: ./plan.md
status: ready-for-owner
reviewed: 2026-11-26
base: 3026918
head: 5fb9d93
---

# Review: superscript/subscript shorthand, heading ids and an inline [TOC]

## Summary

Closing at `5fb9d93` (rebased onto `main` `e621af5`: real footnotes and syntax highlighting): see *Closing* at the end. Gate green outside main's known environment failures, no performance regression over 10 %, no open P1 or P2. Status: ready for the owner.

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
- ~~Linux tests (`scripts/linux-test.sh`). Docker is not installed on this machine. The new Core code avoids the known Linux pitfalls but has not run on Linux.~~ Not owed: Boss 2026-11-26 决定：仅 macOS.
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

## Third pass: one recogniser (`e357ffe`)

Adversarial review of `e357ffe` alone (one `SupSubSyntax` for editor and export, caret-ordinal placement in the export, new `InlinePositions`, and the analyzer's `range(of:)` switched to it for all inline styling). Method: a scratch worktree at `e357ffe~1`, the same temporary probe tests in both trees (deleted afterwards), and a release benchmark of `MarkdownAnalyzer.analyze` built against each tree.

What the probes measured:

- Differential dump of spans, markers, links, images and heading titles over 4,000 seeded random documents without `^` plus the repo's Markdown files: 1,219 documents differ. Spans whose text cannot be what their flag says (an italic that does not start and end with `*`/`_`, an HTML span that is not `<…>`, and so on) drop from 2,949 to 1,404 (2,295 to 578 once paragraphs after a link reference definition, wrong in both, are set aside). The repo's own files do not differ at all.
- Read-back over 20,000 random documents (122,943 text and code nodes): cmark's plain position reads back the node's own text for all but 29,060; `InlinePositions` for all but 5,565. It fixes 23,588 and breaks 93 that were right. Of the first 60 broken ones, 58 are tab-indented list lines or task items (findings 1 and 2).
- No crash and no out-of-range range in any of the 24,000 documents.

So `InlinePositions` is a large net improvement and its claims in the plan are true (`> a` / `*b*`, indented continuation lines, backslash breaks, HTML tags on later lines were all drawn at the wrong characters before). It is not safe to merge as it stands: it moves styling that was right to the wrong characters in two ordinary list shapes, and it costs real time on every keystroke.

### Verdict

**Request changes.** Two P1 regressions in the editor outside sup/sub (1, 2), one P2 performance regression on the typing path (3), and the recogniser's agreement is structural but its correctness is not guarded by the oracle (5, 6). Recommendation on scope in finding 10: split the analyzer-wide switch out, or keep it with 1 to 4 fixed and guarded.

### Findings

**P1**

1. **Tab-indented list continuation lines are styled one character off; they were right before.** `InlinePositions.swift:216-219` (`contentStart`, `.item(column:)`) counts characters of indentation, cmark counts columns with tab stops. A tab is one character and four columns, so a line indented with one tab under `- ` (content column 2) "does not match", is taken for a lazy line and keeps its blank. Probed at both commits:
   - `* item one\n\n\tsecond para with *em*\n\tand **strong** here`: before `**strong**`, now bold on `" **strong*"` with the markers hiding `" *"` and `"g*"`.
   - `- a\n\n\t*b* c\n\t*d*`: before `*d*`, now `"\t*d"`. `1. a\n\n\tpara *x*\n\tline2 *y*`: before `*y*`, now `" *y"`.
   Every second and later line of a tab-indented paragraph inside a list item is affected, for emphasis, code, links and HTML alike. Fix: measure the indentation in columns (tab stop 4, as `S_advance_offset` does) before comparing with the item's content column; add tab rows to `InlinePositionsTests` (`- a\n\n\t*b* c\n\t*d*`, `1. a\n\n\tb\n\t*c*`, `- a\n\t*b*`, `-\ta\n\t*b*`, which is wrong before and after).

2. **Task list items: continuation lines are styled at the wrong characters, and a task item's second paragraph, right before, is now wrong.** `InlinePositions.swift:194-195` takes a list item's content column from its first child's start. For a task item cmark-gfm starts that paragraph after the checkbox (`- [ ] a`: column 7) while the item's real content column is 2, so every continuation line indented by two is read as lazy. Probed:
   - `- [ ] a *x*\n\n  para *y*\n  line *z*`: before `*z*`, now `"e *"`.
   - `- [ ] buy *milk*\n  and **eggs**`: before bold on `"gs**"`, now on `"d **eggs"` (wrong in both).
   - `- [x] a\n  *b*`, ``- [ ] ab\n  `c` x``, `- a\n- [ ] b\n  c *d*`: before no span (the text showed as typed), now a span on `"  *"`, ``"  `"``, `"c *"`, with markers that hide the indentation and a letter.
   - Same cause, sup/sub: `- [ ] task^1^\n  cont^2^` raises `1` only, in the editor and in the export (they agree, R2 does not hold).
   Wrapped task items are everyday content in this app. Fix: take the content column from the list marker (the item's own start, the marker, the blanks after it), not from the first child, when `ListItem.checkbox != nil`; add the rows above to `InlinePositionsTests` and a `sup-task-continuation` row to the corpus.

**P2**

3. **Analysis is slower on every keystroke, and quadratic in the lines of a paragraph.** `EditorView.swift:497` runs `reanalyze()` synchronously per key for documents up to 400,000 UTF-16 units. `InlinePositions.range(of:in:)` builds a `Layout` per inline node (`:27`, walking the ancestors each time), `physicalLine(reported:)` (`:85-92`) walks from the block's first line, `offset(onPhysicalLine:column:)` (`:95-109`) measures the whole line in UTF-8 on each call, twice per node, and `breakCount` recurses per node. Release build, CPU time of `MarkdownAnalyzer.analyze`, best of five, `e357ffe~1` → `e357ffe`:

   | Document | Before | After |
   |---|---|---|
   | README.md (31 k) | 3.8 ms | 4.1 ms |
   | CLAUDE.md × 20 (958 k) | 145 ms | 188 ms |
   | 2,000 one-line paragraphs (240 k) | 50 ms | 72 ms |
   | 700 three-line paragraphs (250 k) | 47 ms | 73 ms |
   | table, 2,000 rows | 37 ms | 67 ms |
   | one paragraph of 2,000 lines (238 k) | 44 ms | 146 ms |
   | 5,000 lines ending in two spaces (100 k) | 27 ms | 141 ms |
   | 2,000 lines ending in `\` (66 k) | 15 ms | 295 ms |

   So +40 to +80 % on prose and tables, and a pasted poem, lyric sheet or log without blank lines costs 100 to 300 ms per key where it cost 15 to 45. Nothing guards it: `StylerTests.testLargeDocumentStylesQuickly` compares a caret move with a restyle, not the analysis (the three `TIMING:` lines are unchanged), and Core has no analysis cost test. Fix: build one `Layout` per block and reuse it for all of the block's inline nodes (the analyzer and the recogniser both walk block by block), precompute per line its logical line, content start and UTF-8 length once, and add a Core ratio test in thread CPU time (one paragraph of N lines against N one-line paragraphs, and 4N against N), run with the mutation first as CLAUDE.md asks.

4. **A line that ends in a backslash inside a code span, an HTML tag or a link title is taken for a hard break.** `InlinePositions.swift:77-82` decides a hard break from the line's last characters alone. Probed: `` `a\`` + newline + `` b` *c* `` + newline + `*d*`: `*c*` was italic, now is not. `` x `a\`` + newline + `` b` `` + newline + `*d*` + newline + `*e*`: `*d*` lost and `*e*` recorded twice. `<a href="x\` + newline + `y">t</a>` + newline + `*d*` + newline + `*e*`: before all right, now one `.html` span over `<a …>t</a>\n*d` and another on `*e*`. Rare, but each was right before. Fix: count a line as a backslash break only when the tree has a `LineBreak` there (walk the block's breaks in order: each `SoftBreak`/`LineBreak` is one physical line end, and a `LineBreak` whose line ends in `\` is a backslash break), not from the text.

5. **An entity before the run can drop the run on both sides.** `SupSubSyntax.swift:181-193` (`textCarets`) aligns each text node with its source by searching forward for every character. A decoded entity's character is not in the source at that point, so the search takes its next literal occurrence later in the node and every caret in between is passed over. Probed: `a &lt; b^2^ and c < d` and `&copy; 2^10^ © x` have no superscript in the editor or the export (`&amp; x^2^ & y^3^` is right because `&` is the entity's own first character). The two sides agree, so the oracle cannot see it; R2 says these are superscripts. Fix: at an `&` in the source, decode the entity (cmark's table is not in Core; a numeric reference and the handful that matter, or simply "skip `&…;` when the text's character is not `&`") before searching, and never search past the next `^` of the source for a character that is not `^`. Corpus rows `sup-after-entity`, `sup-after-entity-and-literal`.

6. **The oracle proves agreement, not correctness, and its alphabet misses the failing shapes.** `SupSubTests.swift:228-250`. Both readings come from the same recogniser, so a run both sides drop (findings 2, 5, 7) is "agreement". The fragments hold no task item, no tab, no entity but `&#94;`, no `\|`. The oracle is not vacuous (145 of 200 documents have runs, 25 skipped for `^[…](…)`, and M6/M7 fail it), and the skip is justified by P3-4. Fix: add those fragments, and for documents made only of plain-text fragments compare both sides with an independent scan of R2 (the text has no syntax, so the rule is four lines).

7. **A superscript after an escaped pipe in a table cell is dropped on both sides.** `| a^1^ | b\|c^2^ |` raises `1` only, in the editor and the export. cmark-gfm unescapes `\|` before inline parsing, so every position after it in the cell is one byte short; `InlinePositions` does not model it and the caret's text node window ends one short (`SupSubSyntax.swift:176-178`). The same shift moves all inline styling after `\|` in a cell (``| p\|q `r` |`` styles ``" `r"``), before and after this commit. Fix: in a table cell add one byte per `\|` before the position; corpus row `sup-table-escaped-pipe`, an `InlinePositionsTests` case.

**P3**

8. **Plan and spec are out of date with the commit.** `plan.md:69` still says the editor "has never drawn any multi-line strikethrough (cmark's inline ranges across a line break are unusable)": with `InlinePositions` it does (`> ~~a\n> b~~ c` is a strike span now, was none), so that Deviation and its "export-only test" no longer describe the code. The `InlinePositions` Deviation lists what it fixes and not what it leaves or breaks (findings 1, 2, 4, 7, 9). `CLAUDE.md`'s architecture rules do not mention that inline ranges now go through `InlinePositions`, which the next person to touch `range(of:)` needs to know. The spec's R22 ("does not change") is silent on emphasis, links and code moving on continuation lines.

9. **Left wrong, before and after (not regressions, but inside what `InlinePositions` claims to model):** a paragraph whose first lines cmark consumed as a link reference definition (`[r]: u\n~~s~~ x` styles `[r]: `; a footnote definition with a continuation line, `[^1]: note\n    more *a* text`, puts an italic on `" no"` of the definition line); in that case the new `InlineHTML` end (`s + rawHTML.utf16.count`, `InlinePositions.swift:36`) can also split a surrogate pair. Mixed tab and space indentation in a plain paragraph is fixed (`a\n\t*b*`), in a list is not (`- a\n  b\n\tc *d*`).

10. **Scope.** `InlinePositions` as the recogniser's position source belongs in this change: the corpus rows `sup-lazy-line`, `sup-after-hard-break` and `sup-indented-continuation` need it. Switching the analyzer's `range(of:)` and `linkDelimiters` to it does not: it changes where emphasis, links, code and HTML are drawn in every document, has no requirement in the spec, no app-level test, no cost guard, and brought the two P1s and the P2 cost with it. Recommendation: split it into its own change ("inline styling on a paragraph's later lines", with its own intent and plan, the differential corpus from this pass as its proof, findings 1 to 4, 7 and 9 as its scope), and here keep `InlinePositions` behind `SupSubSyntax` only. If it stays in this change instead, findings 1, 2 and 3 are merge blockers and 4 should go with them.

11. **Minor.** `SupSubSyntax.swift:186` copies the rest of the window into a new array for every `&` it meets while looking for a caret (`caretEntityLength(Array(u[q..<stop]), at: 0)`): pass the buffer and an index. `InlinePositions.offset(_:of:in:)` (`:42-45`) has no caller.

### Checked and found sound

- Caret-ordinal placement in the export: the recogniser's count (`textCarets`) and the renderer's (`highlightedRuns`, `carets(in:)`) visit the same text nodes in the same order (images skipped by both, a link with a refused destination still rendered, trimmed heading attributes and a callout's cut marker still counted). Probed and equal in editor and export: escaped carets (`\^x^`, `\\^x^`, `x^a\^b^`), `&#94;`/`&Hat;` as either delimiter, code, raw HTML pairs and attributes, link destination and title, reference links, images, autolinks, bare URLs, `www.`, math, highlight, a heading with `{#id}`, setext, table cells, callout title and body with an image between, lazy and hard-break lines, CJK and emoji content.
- `***x***` and `*a **b***` on first, indented, lazy and list lines; `AnalyzerTests.testUnderscoreEmphasisAndTripleNesting` green.
- Front matter, `TableTails` tails (`| a |\n| - |\n| b |\ntext *x*\nmore *y*`, also in a quote), a table under a text line, tables in quotes and lists, callouts with a lazy line: right.
- UTF-16: CJK, combining and ZWJ emoji on continuation lines read back; no range outside the text in 24,000 documents.
- Linux: no `as NSString`, no Darwin-only API in `InlinePositions.swift`, `SupSubSyntax.swift` or the renderer's diff. ~~Not run on Linux (Docker is not installed here), as before.~~ (Boss 2026-11-26 决定：仅 macOS)
- R1 to R3: R1 holds (one `isSubscript(_:in:)` on both sides). R3 holds as written. R2 holds except findings 2, 5 and 7 and the known single-token footnote definition.

### Tests run (third pass)

- `swift test --filter DownwriteCoreTests` at `e357ffe`: 848 tests, 0 failures. `ORACLE: 200 documents, 25 skipped (inline attributes), 145 with sub/sup runs, 0 disagreements`.
- Under the lock, `swift test --filter "StylerTests|EditorBehaviourTests|TypingStabilityTests|CalloutEditorTests"`: 77 tests, 0 failures (`TIMING: styler move … ratio=0.019`, `reach the end … ratio=0.617`, `restyle unchanged … ratio=2.196`). None of these exercises findings 1 to 4.
- Probes (temporary, removed): differential dump, read-back, targeted cases at both commits, release benchmark. The scratch worktree is removed and no `xctest` of this worktree is left running.
- Not run: full `swift test`, `scripts/ci-local.sh`, the app, the e2e, ~~Linux~~ (Boss 2026-11-26 决定：仅 macOS).

## Fourth pass: the narrowing and the third-pass fixes (`23ecd04`)

Re-review of `23ecd04` alone against the third pass's findings 1 to 11. Method: a scratch worktree with its own `.build` (removed afterwards), temporary Core probe tests run at `23ecd04`, `e357ffe` and `e357ffe~1` (deleted afterwards), and a release benchmark of `MarkdownAnalyzer.analyze` at `23ecd04` against `e357ffe~1`.

### Verdict

**Request changes: one P1.** The narrowing itself is right and verified, findings 1, 2, 3, 4, 7, 8 and 11 are fixed, but the fix for finding 5 (`textCarets` never looks for a character past the source's next `^`) broke a case that was right at `e357ffe` and at `e357ffe~1`: after text that cmark-gfm drops, the export raises the wrong characters and the editor loses a run (new finding 1). The oracle did not see it because the one generated document that shows it is among the 644 it now skips (new finding 2). Everything else is P3. The mixed-position overlap is not a blocker (assessment below).

### The third pass's findings

| # | Status | Evidence |
|---|---|---|
| 1 tab-indented list lines | **Fixed** for sub/superscripts (ordinary styling is back on cmark's positions, where these lines were right). | `* item one\n\n\tsecond para with x^1^\n\tand y^2^ here`, `- a\n\n\tb^1^ c\n\td^2^`, `1. a\n\n\tpara x^1^\n\tline2 y^2^`, `-\ta\n\tb^1^\n\tc^2^`, `- a\n  b\n\tc x^2^ d^3^`, `10. a\n\n\tb^1^\n\tc^2^`, ` -  a\n\n\tb^1^\n\tc H~2~O`: every run found, the same on both sides. |
| 2 task items | **Fixed.** | `- [ ] a x^0^\n\n  para y^1^\n  line z^2^`, `- [ ] buy H~2~O\n  and x^2^`, `-   [ ] a\n    b^2^ H~2~O`, `1. [x] a^1^\n   b^2^`, `* [ ]  a\n  b^1^\n  c~2~`, `> - [ ] a\n>   b^1^\n>   c^2^`, `- [ ] a\nlazy^1^ b~2~`: all right on both sides. |
| 3 cost | **Fixed** for documents without runs; guarded. | Release, CPU time, best of five, `e357ffe~1` → `23ecd04`: README 3.9 → 3.7 ms, CLAUDE.md × 20 148 → 150, 2,000 one-line paragraphs 35.5 → 36.0, 700 three-line paragraphs 36.0 → 33.6, table of 2,000 rows 48.0 → 49.1, one paragraph of 2,000 lines 30.9 → 30.1, 5,000 two-space lines 29.4 → 29.0, 2,000 backslash lines 16.1 → 15.7. With runs it is linear but not free, see P3-5. `SupSubCostTests`: ratios 2.07 to 2.63 against a limit of 4, and 4.0 for 4× the lines; its baseline (the same document without `^` and `~`) does exclude the cost under test. |
| 4 backslash inside code, HTML | **Fixed.** | `` `a\ ``⏎`` b` x^1^ ``⏎`y^2^`, ``x `a\``⏎`` b` ``⏎`c^1^`⏎`d^2^`, `<a href="x\`⏎`y">t</a>`⏎`c^1^`⏎`d^2^`, ``a\``⏎`` `b\ ``⏎`` c` d\ ``⏎`e^1^ f~2~`, a link title or `<…>` destination with a backslash line end: all right. A line break in a link title without a backslash still loses the runs after it (`[t](u "a`⏎`b") x^1^`⏎`y^2^` raises `1` only, both sides): listed in the plan as left wrong. |
| 5 entity before the run | **Fixed as reported, but the fix is the cause of new finding 1.** | `a &lt; b^2^ and c < d`, `&copy; 2^10^ © x`, `&amp; x^2^ & y^3^`, `a &nbsp;^2^ b`, `&foo; x^2^ y`, `&amp;lt; x^2^ <`, `a &lt;^2^&gt;^3^`, `&AElig;^2^ Æ^3^`: right on both sides. |
| 6 oracle | **Partly.** Fragments added, 1,000 documents, the 300-document independent reading added; but the new skip removes 644 of them, see new finding 2. | |
| 7 `\|` in a cell | **Fixed** for ASCII cells; one non-ASCII case left, P3-3. | `\| a^1^ \| b\\|c^2^ \|`, ``\| p\\|q `r` x^1^ \|``, `\| a\\\\\| b^2^ \|`, `\| \\|\\|x^1^\\|y^2^ \| H~2~O\\|z~3~ \|`: right. |
| 8 plan, spec, CLAUDE.md | **Fixed.** | Deviations rewritten (multi-line strikethrough entry corrected, `InlinePositions` entry says what it leaves wrong, follow-up entry). `CLAUDE.md` gained one architecture line (sub/superscripts, one recogniser, `InlinePositions` for it only, one `Layout` per block): accurate. Spec R22 was reworded by the implementer to name inline styling as unchanged: accurate, but it is an edit to an approved spec, so the user should see it. |
| 9 left wrong before and after | **Open, as documented** (plan, `InlinePositions` entry and follow-up). | |
| 10 scope | **Done as recommended.** | `MarkdownAnalyzer.swift` diffed against `e357ffe~1`: `range(of:)`, `linkDelimiters` and every ordinary inline path are textually unchanged; the only differences are the `positions` member, `original(_ r: NSRange)`, the superscript loop in `inlines`, the subscript branch (`drawn`), and the removal of the old superscript scan. Dump of spans, markers and links over 4,000 seeded random documents without `^` at both commits: 3,681 identical, 319 differ, every one of them holds a lone `~` and differs only in `.sub`/`.strike` spans and their markers (a subscript now at its real place, or a strike that was misread as one). |
| 11 minor | **Fixed.** | No array copy per `&` (`caretEntityLength(u, at:end:)`); `InlinePositions.offset` is gone. |

Read-back over 20,000 random documents (165,370 text, code, emphasis and strikethrough nodes): cmark's plain positions and `InlinePositions` both right 102,799, only `InlinePositions` right 38,761, only cmark right 42 (was 93), neither 23,768 (mostly escapes and entities, which never read back). The 42 are a trailing blank taken into an empty text node, a text that starts with an escaped backslash (cmark's range is the one that is short there) and finding P3-3. No range outside the text.

### New findings

**P1**

1. **After text cmark-gfm drops, the caret count goes one off: the export raises the wrong characters and the editor loses a run. Regression of this commit.** `Sources/DownwriteCore/SupSubSyntax.swift:232` (`if c != 94, u[q] == 94 { break }`, in `textCarets`, `:223-240`). cmark-gfm drops the second of two adjacent bracket pairs when a `^` stands directly before them: the tree of `x^2^[^1][^2] y^3^` is the one text `x^2^[^1] y^3^`. With the new stop, the characters after the dropped `[^2]` (` `, `y`) are not found before the source's next `^` (the one inside the dropped text) and are passed over, so the text's next `^` is matched to that dropped caret and every later caret of the container is numbered one early. Probed at three commits:

   | Document | `e357ffe~1`, `e357ffe` | `23ecd04` editor | `23ecd04` export |
   |---|---|---|---|
   | `E=mc^2^[^1][^2] and a^2^+b^2^=c^2^` (with both definitions) | four `2` | three `2` | `<p>E=mc<sup>2</sup>[^1] and a^2<sup>+b</sup>2<sup>=c</sup>2^</p>` |
   | `2^10^[^1][^2] = 1024 and 2^11^[^3] = 2048` | `10`, `11` | `10`, `11` | `10`, `[` |
   | `x^2^[^a][^b]. Then y^3^ and z^4^` | `2`, `3`, `4` | `2`, `3` | `2`, `and z` (whitespace inside a `<sup>`) |
   | `x^2^[^1][^2] y^3^`, `area in m^2^[^1][^2], volume in m^3^` | both | first only | first only |

   A superscript followed at once by two footnote references, with another superscript later in the paragraph, is an ordinary sentence in the kind of document this feature is for. It breaks R2 on both sides and the editor/export agreement that the one recogniser exists for, and the wrong output goes into a PDF. Fix: keep the entity handling (it is what finding 5 needed) and make the alignment survive a dropped stretch: when the text's character is not at the cursor, skip the shortest stretch of source after which the next few characters of the text match (entities and escapes read as now), instead of giving up at the next `^`; or, as a minimum, when a text node ends with carets unmatched while the source still has unmapped carets, redo that node with the free search of `e357ffe`. Corpus rows with expected readings: `sup-then-adjacent-footnotes` (`E=mc^2^[^1][^2] and a^2^+b^2^=c^2^` → four `2`), `sup-then-adjacent-footnotes-entity` (the same with `&lt;` before the first run, so both rules meet), and oracle fragments `x^2^[^1][^1]`, `^[^1][^1]`. A direct unit test of the alignment would pin it better than either: for a container, every `^` of the tree's text that the source also has must map to a source `^`, in order, and the count of mapped carets must equal the count of text carets minus the entity ones.

**P2**

2. **The oracle's new skip hides exactly the documents `InlinePositions` exists for, and it hid finding 1.** `Tests/DownwriteCoreTests/SupSubTests.swift:267` (`if Self.cmarkMisplacesInlineNodes(doc) { misplaced += 1; continue }`). 644 of 1,000 documents are skipped, 306 compared. Re-running the generator with the same seed and comparing the skipped documents too: 535 of the 644 have runs; under the oracle's own strict reading 623 of the 644 agree, and the 21 that do not are 20 cases of the mixed-position overlap (a misplaced link's hidden `](u)` drawn over a run's `2`) and **one real disagreement**, the document that reduces to finding 1 (`…| ^[^1][^1]^x^&amp;^ab^…`: editor `x`, export `&`). So the skip costs two thirds of the oracle's documents to avoid 20 false alarms, and the lazy lines, tabs, task items and hard breaks that the third pass's fixes are about are now tested only by the dozen corpus rows. The 300-document independent reading is sound (269 with runs) but its alphabet is plain text: it cannot reach any of this. The corpus rows do carry expected readings, which is what proves correctness for the shapes they name. Fix: do not skip; for a document where cmark misplaces some node, compare the export with the editor's runs read from the `.sub`/`.sup` spans alone (their own delimiters and entities taken out, other markers ignored, raw HTML tags and a link's destination inside a subscript taken out by pattern). That reading agrees on 640 of the 644 skipped documents as it stands (the other three are `<b>x</b>` or `](u)` letters inside a subscript, which the pattern removes), and fails on finding 1.

**P3**

3. **A subscript straight after a non-ASCII character that follows `\|` in a cell is a strikethrough on both sides.** `Sources/DownwriteCore/InlinePositions.swift:256-285` (`unescapingPipes`) adds one UTF-16 unit per escaped pipe after the position has been converted from UTF-8, so a position that falls one byte short inside a multi-byte character is rounded and then moved again. `| p\|水~2~ |`, `| p\|éé~3~ |`, `| p\|😀~3~ |`: `<del>` in the export and a strike span at cmark's range in the editor; `| p\|é ~3~ |`, `| a\|水 H~2~O |` and the superscript forms are right. Not a regression (wrong at `e357ffe~1` too, differently). Fix: add the escaped pipes to the UTF-8 column before `offset(onLine:column:)`, not to the result; rows `sub-table-escaped-pipe-cjk`, and a CJK case in `InlinePositionsTests`.

4. **The mixed-position overlap: acceptable as documented, with the follow-up.** Where cmark misplaces ordinary syntax on a line and a run sits within the shift (two to four characters) of it, the run is drawn at its real place and the neighbour's markers at cmark's: `> a\n[t](u)^2^ x` hides the `2` under the link's destination marker and leaves `](` visible; `> a\n*b*^2^ H~2~O` and ``> a\n`c`^2^`` likewise; `- a\nb [t](u)^2^` too. Why it does not block: (a) the misplaced neighbour is `main`'s behaviour, with or without a run beside it (`> a\n[t](u)xy` hides `xy` on `main`): this change adds a correctly placed run next to a defect that was there, it does not move anything that was right; (b) the alternative inside this change, runs at cmark's positions, would draw the run itself on the wrong letters and make the subscript rule misread (at `e357ffe~1` `H~2~O` on such a line was classified from the wrong characters); (c) it needs a misplaced line and syntax touching the run. How common: in the oracle's deliberately hostile documents 20 of 644 misplaced ones show it (3 %); in this repository's 49 Markdown files, 79 of 19,410 inline nodes are placed differently by cmark and `InlinePositions`, in 7 files, and every one outside the test fixtures and this review is a table cell after `\|` (drawn through the grid, not as text), none a continuation line. A hand-wrapped document with lazy quote lines, list lines indented more or less than the item's content, or backslash line ends would show it, on those lines only. It should be a backlog item (the plan's follow-up entry has the scope and the numbers); that is the user's decision to file.

5. **A paragraph with runs costs more than at `e357ffe~1`, linearly.** Release: one paragraph of 2,000 lines with two runs, a bare URL and math on each line 50.8 → 74.7 ms; the same with backslash line ends 54.4 → 82.7; a 2,000-row table with runs and `\|` 68.7 → 91.7; **one `^` at the end of an otherwise plain 2,000-line paragraph 33.2 → 53.6 ms** (the whole container is walked, laid out and aligned once it holds a caret); a 2,000-line lazy quote 11.9 → 25.0. No quadratic shape found (`exempt.contains` per run and `unjoinLineBreaksInsideNodes` per multi-line node are the two products; neither showed). Acceptable; worth knowing that `SupSubCostTests` guards the ratio with runs on every line, not the single-caret case.

6. **cmark-gfm's dropped bracket is lost from the export, before and after this change.** `E=mc^2^[^1][^2]` exports as `E=mc<sup>2</sup>[^1]`: the second reference is not in the tree at all (any `^` directly before `[a][b]` does it). Not this change's doing, but superscripts make `^[` an ordinary sequence; it belongs with the footnotes work.

### Tests run (fourth pass)

- `swift test --filter DownwriteCoreTests` at `23ecd04` (scratch worktree, same tree): 851 tests, 0 failures. `ORACLE: 1000 documents, 50 skipped (inline attributes), 644 skipped (cmark misplaces inline syntax), 306 compared, 213 with sub/sup runs, 0 disagreements`; `R2 ORACLE: 300 plain documents, 269 with runs, 0 wrong`; `TIMING: supsub` ratios 2.07, 2.53, 2.63, 2.34 and 4.0.
- Probes (temporary, removed): targeted cases for findings 1, 2, 4, 5 and 7 and their variants; the three-commit comparison for new findings 1 and 3; span/marker/link dump at `23ecd04` and `e357ffe~1`; read-back; the oracle's generator re-run over its skipped documents; cmark against `InlinePositions` over the repository's Markdown files; release benchmark at both commits.
- Not run, by instruction (another agent runs the gate): app tests, full `swift test`, `scripts/ci-local.sh`, the app, the e2e. ~~Linux not run (no Docker here).~~ (Boss 2026-11-26 决定：仅 macOS).

## Fifth pass: the caret matcher and the oracle without skips (`45d855b`)

Re-review of `45d855b` alone against the fourth pass's findings 1 to 6. Method: temporary Core probe tests in this tree (deleted afterwards), the same probes in a scratch worktree at `23ecd04` (removed afterwards), the oracle's generator re-run with six seeds and with one extra fragment family at a time, and CPU time of `MarkdownAnalyzer.analyze` on pathological lines at both commits (debug builds, so only the ratios count).

### Verdict

**Request changes: one P2, a regression of this commit with a small fix.** The fourth pass's P1 is fixed for every shape it named and for the variants probed here. But the new matcher confirms each choice by reading the next four characters of the text straight off the source, and a backslash escape inside those four characters refutes it. Two escapes within four characters of each other (`\*\*`, `\_\_`, `\<div\>`, `\_^2^\_`) leave the cursor stuck, and the "running out of source does not refute" rule then matches the character to the last one of the text node. Superscripts that were right at `23ecd04`, `e357ffe` and `e357ffe~1` are lost on both sides, and in one shape the export raises the wrong characters (new finding 1). Both sides lose the run together, so the agreement oracle cannot see it, and the R2 oracle has no escapes. The oracle without skips is sound and its two special cases do not hide disagreements, but it passes only for its own seed (new finding 3). P3-3 is fixed. Nothing else blocks.

### The fourth pass's findings

| # | Status | Evidence |
|---|---|---|
| 1 (P1) caret alignment across dropped text | **Fixed** as reported; the fix brought new finding 1. | Same on both sides and right: `E=mc^2^[^1][^2] and a^2^+b^2^=c^2^` (four `2`), `x^2^[^1][^1] y^3^`, `x^2^[^1][^1]^3^ y^4^`, `x^2^[^1][^2][^3] y^3^`, `x^2^[^1][^2][^3][^4] y^3^ z^4^`, `x^2^[a][b]^3^ y`, `x^2^[a][b^3^] y^4^` (`2`, `4`), `x^2^[a][b] x^2^[a][b] x^2^[a][b] z^9^`, `2^10^[^1][^2]⏎= 1024^2^[^3][^4] and 3^5^`, `x^2^\⏎y^3^[^1][^2] z^4^`. Entities next to the dropped pair: `a &lt; x^2^[^1][^2] y^3^ <`, `x^2^[^1][^2]&amp; y^3^`, `x^2^[^1][^2]&lt;^3^`, `x^2^[^1][&amp;] y^3^`, `x^2^[a][&#94;] y^3^`, `x^2^[a][b]&#94;y^3^`, `&amp;^2^[a][b] &amp;^3^`, `&copy;^2^[^1][^2]&copy;^3^&copy;`, `AT&T^2^ and R&D^3^`, `a &amp;amp; b^2^ &amp; c^3^`: all right. Single escapes are right too (`\[x^2^\] and \(y^3^\)`, `100\% x^2^ \& y^3^`, `a\\^2^ b`, `C:\\dir\\x^2^\\`). |
| 2 (P2) oracle skip | **Fixed.** 951 of 1,000 compared, 0 disagreements; the two special cases judged below; seed fragility is new finding 3. | |
| 3 (P3) `\|` before a non-ASCII character | **Fixed.** | Rows `sub-table-escaped-pipe-cjk`, `-accents`, `-emoji` and the four `InlinePositionsTests` cases pass; M10 is recorded in the plan. |
| 4 (P3) mixed-position overlap | Open, as documented (follow-up). | |
| 5 (P3) cost with runs | Open, acceptable; see new finding 2 for the new worst case. | |
| 6 (P3) dropped bracket lost from the export | Open, left to the footnotes work. | |

### New findings

**P2**

1. **Two backslash escapes within four characters of each other throw the caret alignment off: later superscripts of that text are lost on both sides, and a run that continues into the next node is raised on the wrong characters in the export. Regression of this commit.** `Sources/DownwriteCore/SupSubSyntax.swift:232-246` (`reads` knows the character itself and an entity, not an escape; `aligns` returns true at `q >= stop`, `:242`) and the skip search at `:272-279`. For the text `**x^2^**` of `\*\*x^2^\*\*` the first `*` is not at the cursor (a backslash is), it does not read on at the next source character (the lookahead meets the second backslash), so the skip search looks for a later `*` after which the text reads on, finds none, and takes the last `*` of the node because nothing is left to refute it. The cursor is then at the end of the node and every caret after it goes unmapped. A caret is searched for even when it is the last character, so `\^\^x^2^` maps the closing delimiter to the first escaped caret. Probed at `23ecd04` and at `45d855b` (editor and export agree in every row but the last three):

   | Document | `23ecd04` | `45d855b` |
   |---|---|---|
   | `\*\*x^2^\*\*`, `\_\_x^2^\_\_`, `\~\~x^2^\~\~` | `2` | none |
   | `Use \*\*kwargs for O(n^2^) and \*args\*` | `2` | none |
   | `\_\_init\_\_ has x^2^ and \_\_del\_\_` | `2` | none |
   | `5 \* 3 \* 2^2^ \*`, `\<div\> x^2^ \<`, `\[\[wiki\]\] x^2^ \[` | `2` | none |
   | `\_^2^\_`, `(\^\_\^) x^2^`, `\^\^x^2^`, `a\^\^b x^2^`, `a\^\*b x^2^` | `2` | none |
   | `a\_\_b^2^c\_\_d^3^\_` | `2`, `3` | none |
   | `\_^\_ x^*2*^` | `2` on both sides | editor `2`; export `<sup>_ x^</sup>` and `2` |
   | `\^\^ x^**2**^ y` | `2` on both sides | editor `2`; export `<sup>^ x^</sup>` and `2` |
   | `**[a][b]\^\^x^a[bx^a[b^**&#94;ab^` (from the generator) | `a[bx` on both sides | editor none there; export `<sup>^x^a[bx^a[b^</sup>` |

   Still right: `\*\*bold\*\* x^2^`, `\*\*x^2^\*\* and more text`, `a\*b\*c^2^ d`, `snake\_case\_name^2^ and other\_`, `x^2^ \* y^3^ \* z^4^`. So the loss needs a pair of near escapes before the run and the same character (or, for a caret, any caret) at the end of the text node, which a line break, an emphasis or a link ends. That is narrow, but escaped `\*\*`, `\_\_` and `\<…\>` are what a converter (pandoc) and a careful writer produce, the run was drawn at every earlier commit, and nothing in the suite sees it: the corpus has no row with two escapes, the agreement oracle agrees on a loss, and the R2 oracle's alphabet is plain text. Fix, both parts: (a) in `reads`, read `\` followed by an ASCII punctuation character as that character (length 2, and never a delimiter, which `m.length == 1` already ensures), tried before the bare backslash, so an escape is a reading at the cursor like an entity and the lookahead passes through the next one; (b) in the skip search, let "ran out of source" confirm a match only when the text runs out with it (the legitimate case, `x^2^[a][b]^`, ends both), not when four more characters of text are still unread. Corpus rows with expected readings: `sup-between-double-escapes` (`\*\*x^2^\*\*` → `2`), `sup-between-single-escapes` (`\_^2^\_` → `2`), `sup-after-escaped-carets` (`\^\^x^2^` → `2`), `sup-after-double-escape-line-end` (`Use \*\*kwargs for O(n^2^) and \*args\*` → `2`), `sup-emphasis-after-escaped-caret` (`\_^\_ x^*2*^` → `2`). Add `\^`, `\*` and `\_` to the R2 oracle's fragments (its independent reader then treats `\^` as a caret that neither opens nor closes and ends the scan, as `isLiteral` does), since only an expected reading can see a loss on both sides. A mutation for the plan: remove (a) and the new rows fail.

**P3**

2. **A line of consecutive escapes with one caret costs about 70 to 110 times what it did.** Same cause as finding 1: every character that fails at the cursor runs the skip search to its bound (`maxSkip`, `:190`, `:276`). Debug build, CPU time of `analyze`, `23ecd04` → `45d855b`, for 8,000 repeats on one line: `\^` 3.8 → 265 ms, `\*` with a final `^` 2.8 → 274 ms, `\^^\^` 10.0 → 1,115 ms, `^[a][b^]` 14.5 → 276 ms, `a\\^` 8.2 → 191 ms. It is linear, not quadratic: 2,000 → 8,000 repeats is ×3.9 to ×4.5 in every shape tried, including thousands of `^` and `[]` pairs (`^`, `^[]`, `^[][]`, `x^2^[a][b] `, `x^2^[a][900 b's] `, `&^`, `&lt^;`, `&nbsp;&amp;^`, 600 escaped carets per line), because the search is bounded by 1,024 units and `aligns` by 2⁴ branches. The ordinary dropped-pair shapes cost 1.2 to 1.3 times the earlier commit. Fix (a) of finding 1 removes the escape cases; add one of these lines to `SupSubCostTests` (its baseline, the same line with `x` for `^`, already excludes the cost).

3. **The oracle passes for its seed only: the weak reader and the strict reader raise false alarms on other seeds.** `Tests/DownwriteCoreTests/SupSubTests.swift:226-236` (`spanReading`). Five more seeds of the committed generator: 5,698 documents compared, 6 disagreements, none of them a real one. (i) Two: a subscript inside a subscript (`~[^1][^2]~H~2~O` is one node around another to cmark) is counted once per span by the weak reader and once by the export reader (`sub:"…H2H"` against `"…H2"`). (ii) One: `"<[^>]*>"` removes everything from a lone `<` to the next `>`, here a whole run. (iii) One: the `](u)` removal fires after an escaped `\[`, which is not a link, so the export keeps the `u`. (iv) One: a link whose text holds brackets (`[[a][b]^c](u)`) is not matched by the pattern, so the editor side keeps the `u`. (v) One strict: the editor hides a link's whole text when the text holds a pair cmark dropped or begins with a line break (`linkDelimiters`, `MarkdownAnalyzer.swift:809`, unchanged by this change), so a run inside that link is not "shown". None is caused by the recogniser, but the next fragment added to the generator will meet them. Fix: in the weak reader skip a `.sub` span that lies inside another, strip only `<b>`/`</b>` style tags (a letter after `<` or `</`), do not treat `\[` as a link's opening, and take the link's destination from the analysis' `links` instead of a pattern; then run the oracle over three seeds. The strict reader's entity pattern (`:205`) also lacks the hexadecimal form the weak one has (41 false alarms once `&#x5E;` is a fragment).

4. **A dropped pair whose label repeats the text after it is entered by the matcher.** `SupSubSyntax.swift:257` (the character at the cursor is taken without a check) and `:270` (one character later). `x^[a][n^2^] n^2^ y`: the text ` n^2^` reads on inside the dropped `[n^2^]`, so its carets are mapped there: editor `<sup>` over `[a][n`, export `<sup>[a] n</sup>2^`. The same at `23ecd04`, so not a regression, and it needs four characters of the label to repeat what follows the pair. Leave it; it goes away if the recogniser ever names cmark's dropped pair (P3-6) instead of inferring it.

5. **`x^2^[a](u)`: a superscript straight before an inline link is still lost on both sides, and the export loses the link.** First review, finding 4, re-probed: `E=mc^2^[ref](u) and y^3^` raises `3` only, on both sides (so the oracle's skip of inline attributes hides nothing between them), and exports as `E=mc^2ref and y<sup>3</sup>`: swift-markdown reads `^[ref](u)` as inline attributes and the renderer writes their text alone. The link's loss predates this change, but a superscript followed by a link is an ordinary sentence (`E=mc^2^[source](https://…)`), more so than the footnote pair of P3-6. Not cheap (the renderer must write an `InlineAttributes` node as `^` and a link, and the recogniser must count that caret), so a backlog item, the user's to file; it deserves a line in the plan's follow-up entry.

### The oracle's two special cases

Judged by switching each off over 5,698 documents (six seeds) and reading what then disagrees.

- **`](u)` removed only after a `[` inside the span** (`:231`). Off: 9 more disagreements, every one a subscript that holds a whole link (`~[a^2^](u)~`: the export writes `<sub><a>a…</a></sub>`, the span's source holds `(u)`). A superscript never holds a link (the recogniser blanks a link's syntax), so the pattern only ever acts in subscripts. It cannot hide a lost or shifted run: it removes a destination's letters from a span that already covers them, and where the brackets are not a link the export writes the letters and the oracle reports it (that is false alarm iii above). Sound.
- **The editor's second bracket pair in `^[a][b]` read on neither side** (`droppedByCmark`, `:179`). Off: 80 more disagreements, every one sampled a dropped pair inside a run or a subscript (`^[a][b]^`: editor `ab`, export `a`), which is P3-6. What it could hide is a run the editor draws wholly inside a dropped pair with nothing raised in the export. The recogniser excludes that by construction (both delimiters must be carets of the tree's text), no `.sub`/`.sup` span lies inside or across a dropped pair in the 5,698 documents, and where the matcher does map a caret into a dropped pair (finding 4) the export raises its counterpart and the oracle reports it (1,206 of 1,412 documents once `^[a][n^2^] n^2^` is a fragment). Sound. The pattern is an approximation of cmark's rule, stated as such in its comment.

What the oracle cannot see, by design: a run lost on both sides (finding 1) and letters raised at another place with the same spelling (it compares letters in order, not positions). The corpus rows with expected readings are what cover those; finding 1 adds the rows that were missing.

### P3 triage

| Finding | Decision | Reason |
|---|---|---|
| This pass 2, escape lines cost | **Fix now**, with finding 1 | Same two-line cause; one more shape in `SupSubCostTests`. |
| This pass 3, oracle seed fragility | **Fix now** | Test-only, small, and the generator gains fragments with finding 1's fix. |
| This pass 4, label repeating the following text | Leave | Contrived (four repeated characters straight after a dropped pair), not a regression. |
| This pass 5 / first review 4, `x^2^[a](u)` | Leave, backlog | Both sides agree; the link's loss predates the change; the fix reaches the renderer and the caret count. Name it in the plan's follow-up. |
| Fourth pass 4, mixed-position overlap | Leave, backlog | As judged in the fourth pass; the follow-up entry has the scope. |
| Fourth pass 5, cost with runs | Leave | Linear, guarded by `SupSubCostTests` (ratios 2.3 to 2.8 against 4 in this run). |
| Fourth pass 6, dropped bracket lost from the export | Leave | cmark-gfm's doing, belongs with the footnotes work. |
| Third pass 9, paragraph after a link reference definition, mixed tab and space in a list | Leave | Wrong before and after; `[r]: u⏎~~s~~ x^2^` still strikes `r]:` in the editor and raises nothing on either side; `- a⏎  b⏎⇥c x^2^ d^3^` is right now. Part of the follow-up. |
| Fourth pass, line break in a link title (`[t](u "a⏎b") x^1^⏎y^2^` raises `1` only) | Leave | Listed in the plan as left wrong; both sides agree; rare. |
| First review 3, attribute block's reveal on a multi-line setext heading | **Fix now** | Still open (`a⏎b {#x}⏎---`: reveal `{0,1}`, the block stays hidden with the caret on its own line, R10). One line (`lineReveal` of the block's line, `MarkdownAnalyzer.swift:350`) and one `AnalyzerTests` case. |
| First review 5, superscript in an image's alt text | Done | `![x^2^](a.png)`: none on both sides. |
| First review 6, caret entity as a delimiter | Done | `a&#94;x^ b`: none on both sides; the single-token footnote definition is the pinned known exception. |
| First review 7, two meanings of whitespace | Leave | `a~b c~d` with a no-break space is a subscript, `a^b c^d` is not; both sides agree and spec R1 names "space, tab, line break". A spec wording decision, not a fix. |
| First review 8, app test gaps | Leave to the gate | A baseline-offset styler test exists now (`StylerTests.swift:77`); the cursor-rect, rename and truncation cases need app tests, which this pass does not run. Either add them or amend the plan's *Proof*. |
| First review 9, spec R13 wording | Done | R13 reads "optional leading (up to three) … spaces or tabs". |

### Tests run (fifth pass)

- `swift test --filter DownwriteCoreTests` at `45d855b`, probes removed: 851 tests, 0 failures. `ORACLE: 1000 documents, 49 skipped (inline attributes), 951 compared (328 strict, 623 weak where cmark misplaces inline syntax), 782 with sub/sup runs, 0 disagreements`; `R2 ORACLE: 300 plain documents, 269 with runs, 0 wrong`; `TIMING: supsub` ratios 2.34, 2.59, 2.84, 2.42 and 4.2 for 4× the lines.
- Probes (temporary, removed): about 90 hand-written documents at `45d855b`, the escape and generator cases also at `23ecd04`; the oracle's generator with six seeds, with each special case switched off, and with 18 extra fragment families one at a time (escapes, hexadecimal and named caret entities, bare `&`, non-ASCII, dropped pairs with carets in the label); 17 pathological shapes at 2,000 and 8,000 repeats at both commits.
- Not run, by instruction: app tests, full `swift test`, `scripts/ci-local.sh`, the app, the e2e. ~~Linux not run.~~ (Boss 2026-11-26 决定：仅 macOS). No release benchmark (the debug ratios are what finding 2 rests on).

## Final pass: escape-aware alignment and the setext reveal (`41668dc`)

Review of `41668dc` alone, P1 and P2 only by the product owner's instruction. Method: temporary Core probe tests (deleted), about 130 hand-written documents read on both sides, and thread CPU time of `MarkdownAnalyzer.analyze` and `DocumentHTML.prepare` on 30 one-line shapes at 2,000 and 8,000 repeats (debug build, so only ratios count).

### Verdict

**Request changes: one P2, with a one-line fix.** The fifth pass's P2-1 is fixed: every row of its table reads as it should on both sides, and so do escapes mixed with entities, with dropped bracket pairs and across line breaks. The escape lines cost what their baselines do. But the same weakness the escapes had is still there for a second kind of character the source does not have: the editor parses with smart punctuation on, so its text has `’ “ ” – — …` where the source has `' " -- --- ...`, and two of those within four characters of each other leave the cursor stuck, exactly as two escapes did. The export parses with smart punctuation off and is right, so the two disagree on ordinary prose. Not introduced by `41668dc` (the mechanism is the fourth pass's aligner, `45d855b`; neither that commit nor `23ecd04` was re-probed here), and the fifth pass missed it: its probes and both oracles have no apostrophe, straight quote, `--` or `...`.

### The fifth pass's P2-1

Fixed. All 17 rows of its table raise what they should, the same in the editor and the export (the generator row `**[a][b]\^\^x^a[bx^a[b^**&#94;ab^` now raises `a[bx` and `^ab` on both). Also right on both sides: `\*&amp;\* x^2^ &lt;\_ y^3^`, `&#94;\^x^2^ &Hat; y^3^`, `\&amp; x^2^ \&lt; y^3^`, `\\^2^ x` (`2`), `\\\^2^ x^3^` (`3`), `a\\b^2^ c\\\\d^3^`, `C:\dir\file^2^ and \n^3^`, `x^2^[^1][^2] \*y^3^\*`, `\*\*x^2^[^1][^2]\*\* and a^2^+b^2^`, `x^2^\[a\]\[b\] y^3^`, `\^[a][b] x^2^`, escapes on both lines of a soft break, a hard break (`\` and two spaces), a list continuation, a quote and its lazy line, table cells with `\|` and `\\`, a heading, a trailing `\`, and CJK and emoji beside escapes.

Cost (8,000 repeats on one line, analyze, against the same line with `x` for `^`): `\^` 1.6×, `\*`…`^` 2.1×, `\^^\^` 1.9×, `a\\^` 2.3×, `\*x^2^\* ` 2.4×, `&amp;\^^` 2.7×; 2,000 → 8,000 repeats is ×3.7 to ×4.3 in every shape, so linear. `^[a][b^]` and `^[a][b]^[c][d]` stay at about 27× (322 and 561 ms debug for 8,000 repeats; linear; the fifth pass's P3-2 number, unchanged, and not text anyone writes). No performance finding.

The setext reveal (`MarkdownAnalyzer.swift:350`) is right as committed.

### Findings

**P2**

1. **Smart punctuation near a superscript: the editor shows the carets as typed, the export raises the text.** `Sources/DownwriteCore/MarkdownAnalyzer.swift:105` (`TableTails.parse(masked)`: smart punctuation on, where `DocumentHTML.swift:59` passes `.disableSmartOpts`) and `Sources/DownwriteCore/SupSubSyntax.swift:233-243` (`reads` knows the character itself, an escape and an entity, not a curly quote, a dash or an ellipsis), `:272-275` (the "another form" step takes one source character and needs the next four of the text to read on). A smart character whose next four text characters hold another one never synchronises, the cursor stays before it, and a caret is then found only by the skip search, which needs four clean characters after the caret (or the text's end). Probed, editor against export:

   | Document | Editor | Export |
   |---|---|---|
   | `it's "x^2^"` | none | `2` |
   | `He wrote -- "x^2^" -- and more` | none | `2` |
   | `so... "x^2^" holds` | none | `2` |
   | `the "^2^" suffix`, `"^2^"` | none | `2` |
   | `the 'm^2^' unit isn't 'm^3^'` | `2` | `2`, `3` |
   | `x^2^ -- 'y^3^'`, `x^2^--"y^3^"` | `2` | `2`, `3` |
   | `'"x^2^"' and "'y^3^'"` | none | `2`, `3` |

   Right on both sides, so it needs the cluster: `"E=mc^2^"`, `It's the "n^th^" term`, `don't use "m^2^"`, `Einstein's "E=mc^2^" isn't new`, `"O(n^2^)" isn't "O(n^3^)"`, `the 1^st^'s and 2^nd^'s`, `wait... x^2^... y^3^...`. A short quoted expression after an apostrophe, a dash or an ellipsis is ordinary English, and the editor, the product's main surface, is the side that is wrong. Fix, the first one preferred: (a) pass `.disableSmartOpts` at `MarkdownAnalyzer.swift:105`. The editor never shows the tree's text (the one string it takes from it is an image's alt, `:740`, which then reads as typed), both sides then hand the recogniser the same text, and the export's readings above show the recogniser is right on that text; it also removes the per-character searches below. Or (b) in `reads`, let `“ ”` read `"`, `‘ ’` read `'`, `–` read `--`, `—` read `---` and `…` read `...`, as the escape reading was added. Either way add two corpus rows with expected readings (`it's "x^2^"` → `2`; `the 'm^2^' unit isn't 'm^3^'` → `2`, `3`), since only an expected reading or the agreement oracle with quotes among its fragments sees it.

   The same cause costs time, below the bar for a finding and gone with (a): each unsynchronised smart character runs the skip search to its bound, about 50 µs each in a debug build (`"^` repeated: 70× its baseline; a line of `He said "E=mc^2^" -- and 'a^2^+b^2^' ... "ok"` sentences: 30×), only in a text node that holds a caret, linear.

**P1**: none.

### Tests run (final pass)

- `swift test --filter DownwriteCoreTests` at `41668dc`, probes removed: 853 tests, 0 failures.
- Not run, by instruction: app tests, full `swift test`, `scripts/ci-local.sh`, the app, the e2e. Fix (a) was not tried (no product code was changed in this pass); run the Core suite and the app tests that read image alt text after it.

## Closing (`5fb9d93`, on `main` `e621af5`)

### Integration

- **Footnotes** (`5fb9d93`, `build(...): integrate with footnotes`). The analyzer's masked/blanked parse feeds `SupSubSyntax` and `InlinePositions`; `HeadingAnchor.anchors` takes the footnotes' reserved ids; `[TOC]` is never a placeholder inside a note. One change in the merged `Footnotes.swift` (3 lines, `exportText`): a reference sentinel directly after a `^` gets its `[` escaped. Reason: to cmark-gfm `^[` opens inline attributes, and with a second bracket pair after it (`E=mc^2^[^1][^2]`) it dropped that pair from the export's tree, so the second note lost its reference. The escape lives where the sentinel is written, so neither the renderer nor the recogniser needs to know about cmark-gfm's rule, and it changes nothing for a sentinel not after a `^`. In `SupSubSyntax` the export's sentinel stops a superscript as the editor's `[^` does. The single-token definition exception (`[^note]: E=mc^2^`) is gone: definitions are blanked on both sides, and it is now the agreement row `sup-footnote-definition-single-token`.
  Covered, editor and export: `[^1]` alone (`sup-footnote-only-reference`), `x^2^[^1]` with repeated references and back-links `fnref-1`, `-2`, `-3` (`testRepeatedReferencesKeepTheirBackLinksBesideSuperscripts`), `E=mc^2^[^1][^2]` with both notes numbered and linked both ways (`testTwoReferencesAfterASuperscriptAreBothNotes`, `sup-then-two-footnotes`), the prose and single-token definitions and a definition beside an unused one, a superscript in a note's continuation, `^a[^1]b^` / `a^b[^2]c^` (none), a `{#id}` heading holding a reference (`testAHeadingIdAndAFootnoteReferenceInTheSameHeading`, `sup-heading-id-and-footnote`), `{#fn-1}` / `{#fnref-1}` taking the next free suffix (`testExplicitIdsNeverTakeAFootnotesId`), `[TOC]` beside notes and inside one.
- **Syntax highlighting** (`git rebase main`, 23 commits): no conflicts, no fix-up needed, so no separate commit.

### Gate

`scripts/ci-local.sh --no-e2e` under the UI-test lock at `5fb9d93`: build clean; Core 994 tests, 0 failures; app 657 tests, 7 failed assertions in 6 tests, every one on main's known environment list: `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`, `ImageDropFlowTests` ×2 and `ImagePasteFlowTests` ×2 (the undo title is localised, `撤销…`), `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`. `StylerTests.testReachingTheEndOfALongDocumentCostsLittle` and `TOCTests.testAnimatedRevealArrivesAtTheSamePlace` passed this run. No new failure. Package step not reached (ci-local stops after a test failure); e2e not run (`--no-e2e`).

### Performance

Baseline: **not `main`**. The same document with the new syntax neutralised (`~` → `-`, `^` → `'`, ` {#…}` → ` (#…)`, `[TOC]` → `Contents`), which is what main does with it, measured on this branch. Document: 1,990 lines, 101,579 UTF-16 units, 100 lines with one `H~2~O` and one `r^2^` (200 runs), 50 `## … {#sec-N}` headings, one `[TOC]`, links, emphasis and code on the other lines. Debug build, thread CPU time, a temporary uncommitted XCTest, deleted.

| | features | neutralised | change |
|---|---|---|---|
| Open: `MarkdownAnalyzer.analyze`, median of 5 in one process | 62.4 ms | 59.1 ms | +5.6 % |
| Open: `styleAll` into a fresh storage, median of 5 | 44.8 ms | 42.9 ms | +4.4 % |
| Open: whole `EditorHarness` (attach, analyse, style), one cold run per process | 239 ms | 185 ms | see below |
| One keystroke (insert + reanalyze + restyle), median of 7, same process | 127.6 / 122.8 ms (two runs) | 118.6 ms | +3.5 to +7.6 % |
| Process RSS after open, one run per process | 88.4 MB | 87.2 MB | +1.4 % |

The cold whole-open row is two separate processes, one run each, and its +29 % is process noise, not the feature: those runs' first `analyze` was 81 against 61 ms, but in one process, cold, the first `analyze` of each is 62.8 (features) against 60.2 ms (neutralised), +4 %. Split of the keystroke delta (same process): sub/superscripts are most of it (115.0 ms without them), `[TOC]` and `{#id}` near nothing (123.0 and 125.1 ms). `SupSubCostTests` in the gate run: ratios 2.14 to 2.61 with runs on every line against a limit of 4, 1.54 to 1.71 for the escape lines, 4.1 for 4× the lines against 8.

### Remaining P3s (left, no new work)

- Fifth pass 4, a dropped pair whose label repeats the text after it: contrived (four characters repeating right after a dropped pair), not a regression.
- Fifth pass 5 / first review 4, `x^2^[a](u)` loses the superscript and the export the link: both sides agree, the link's loss predates the change, the fix reaches the renderer; follow-up in the plan.
- Fourth pass 4, mixed-position overlap: documented, follow-up scope in the plan.
- Fourth pass 5, cost with runs: linear and guarded by `SupSubCostTests` (above).
- Fourth pass 6, dropped bracket after `^` in the export: fixed for footnote references by the integration; a plain `^[a][b]` still loses `[b]`, which is cmark-gfm's doing and agrees on both sides.
- Third pass 9, paragraph after a link reference definition, mixed tab and space in a list: wrong before and after, rare.
- Fourth pass, line break in a link title: both sides agree, rare.
- First review 7, two meanings of whitespace: both sides agree; a spec wording decision.
- First review 8, app test gaps (cursor rect, rename and truncation of the card): the gate shows no failure there; amend the plan's *Proof* or add them in a follow-up, the owner's call.

### Not doable here (hand checks)

- The real-app e2e and a look at the card, the raised and lowered text and the heading attribute reveal in a normal desktop session (`--no-e2e` by instruction).
- A printed or exported PDF looked at by eye with superscripts beside footnote numbers.
- ~~Linux tests~~ (Boss 2026-11-26 决定：仅 macOS).

