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
- Linux: no `as NSString`, no Darwin-only API in `InlinePositions.swift`, `SupSubSyntax.swift` or the renderer's diff. Not run on Linux (Docker is not installed here), as before.
- R1 to R3: R1 holds (one `isSubscript(_:in:)` on both sides). R3 holds as written. R2 holds except findings 2, 5 and 7 and the known single-token footnote definition.

### Tests run (third pass)

- `swift test --filter DownwriteCoreTests` at `e357ffe`: 848 tests, 0 failures. `ORACLE: 200 documents, 25 skipped (inline attributes), 145 with sub/sup runs, 0 disagreements`.
- Under the lock, `swift test --filter "StylerTests|EditorBehaviourTests|TypingStabilityTests|CalloutEditorTests"`: 77 tests, 0 failures (`TIMING: styler move … ratio=0.019`, `reach the end … ratio=0.617`, `restyle unchanged … ratio=2.196`). None of these exercises findings 1 to 4.
- Probes (temporary, removed): differential dump, read-back, targeted cases at both commits, release benchmark. The scratch worktree is removed and no `xctest` of this worktree is left running.
- Not run: full `swift test`, `scripts/ci-local.sh`, the app, the e2e, Linux.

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
- Not run, by instruction (another agent runs the gate): app tests, full `swift test`, `scripts/ci-local.sh`, the app, the e2e. Linux not run (no Docker here).
