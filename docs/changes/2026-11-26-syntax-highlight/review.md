---
type: review
id: 2026-11-26-syntax-highlight
plan: ./plan.md
reviewed: 2026-11-26
base: main (89dd74d)
head: 55063c96ad61f1eb536520e9fa7cec38bdb2851f
reproven: 55063c96ad61f1eb536520e9fa7cec38bdb2851f (targeted classes; the full suite ran once on 1b408ae, before the review fixes)
pr: none (this branch is merged by the coordinating session; not pushed)
---

# Review: Syntax highlighting in fenced code blocks

## Summary

Important: 1 (fixed 1, disputed 0, open 0) · Nits: 5 (fixed 1, accepted 4)

The reviewer was a fresh-context agent that took no part in the build. It read `git diff 89dd74d...HEAD` against the spec and the plan, probed the real analyzer, cache and lexers from a scratch package outside the repo (token printer, a scaling harness of 24 targets × 88 patterns at 10k against 40k units, placement probes), and reported one real defect. A second agent fixed it and showed each new test failing without its fix. The `ai-sdlc` skills are not installed in this session, so this file was written by hand in the format of earlier reviews.

Pass results: **Bugs** one Important (cache key) and three lexer-level Nits. **Security** no findings: `HighlightMarkup` escapes each piece on its own and `languageClass` admits only class-safe characters, so neither code nor an info string can inject markup; `TokenEntries` never throws, a version 1 stored theme gives the same palette and `colors` keeps its 13 keys; no lexer rescans (nothing over 7× for 4× the input in the reviewer's own harness). **Conventions** no findings: the highlighter is pure Swift in `DownwriteCore`, offsets are UTF-16, no dependency was added, and the edits to shared files are as small as promised (`MarkdownAnalyzer` +8/−4 in one function, `MarkdownStyler` +8, `DocumentRenderer` +3).

## Findings

| # | Category | Severity | Location | Finding | Failure scenario | Status |
|---|---|---|---|---|---|---|
| 1 | Bugs | Important | `Sources/DownwriteCore/Highlight/CodePlacement.swift` (`HighlightCache.Key`), `Sources/Downwrite/CodeHighlighting.swift` (`prepare`) | The cache key and the "did the blocks change" comparison used `String` equality, which is canonical equivalence, while tokens are UTF-16 offsets. | Two `js` blocks ``x = "café" // c``, one with `é` as U+00E9 and one as `e` + U+0301: one lexer run for both, and the second block's string and comment colours are shifted by one unit per such character; the export, which lexes each block itself, disagrees (R23). A same-length edit swapping the two forms left the editor's token table stale. | fixed (`42430db`: `HighlightCache.sameUnits`/`sameBlocks`; `testBlocksThatDifferOnlyInNormalisationAreLexedApart`, `testSwappingEquivalentFormsOfTheSameLengthMatchesAFreshStyle`, both seen failing without the fix) |
| 2 | Bugs | Nit | `Sources/DownwriteCore/Highlight/ScriptLexers.swift` (Shell) | `console` was lexed as plain shell, output lines included. | An apostrophe in command output (`Don't do that`) opened a single-quoted string that swallowed the rest of the block. | fixed (`3d1a4e8`: for `console` only, a quoted string not closed on its line ends there; recorded as a deviation from the spec) |
| 3 | Bugs | Nit | `Sources/DownwriteCore/Highlight/CLike.swift` | Swift regex literals (`/…/`, `#/…/#`) are not lexed. | `let re = /"(.*)/`: the `"` opens a string to the end of that line (never past it). | accepted: not among the spec's rules; a follow-up |
| 4 | Bugs | Nit | `HighlightMarkup` against `CodePlacement` | The export highlights the three tab-fallback blocks (`>\t`, a tab under an indented fence, a tab as list continuation) that the editor leaves plain. | Such a block is plain in the editor and coloured in the PDF. | accepted: by design, R23's agreement holds for placeable blocks; `HighlightExportTests` skips these |
| 5 | Bugs | Nit | `Sources/DownwriteCore/VSCodeTheme.swift` | Scope lookup asks for the generic scope only. | A theme that colours only `support.type.property-name.json` gets the derived property colour. | accepted |
| 6 | Conventions | Nit | `Tests/DownwriteCoreTests` (`testACodeBlockInATableCellGetsNoTokens`) | The new R2 table-cell test pins current behaviour but no mutation makes it fail: `analyzeTableCell` never yields a code block. | None today. | accepted, noted in `plan.md` |

## Proof and manual checks

- Full `swift test` once, under the machine-wide UI-test lock, on `1b408ae` (all twelve build steps, before the review fixes): Core 874 tests, 0 failures; app 608 tests, 8 failing tests.
  - Seven are the failures already present on `main` on this machine (Chinese system locale, scroller style, timing budget, pixel sampling), as measured by the coordinating session at `e4a7f39`: `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`, `ImageDropFlowTests.testAnImageFileDroppedOnTheTextIsSavedLinkedAtTheDropPointAndPreviewed`, `ImageDropFlowTests.testTwoFilesAreInsertedInDropOrder`, `ImagePasteFlowTests.testOneUndoRemovesTheLinkAndLeavesTheFileAndRedoBringsItBack`, `ImagePasteFlowTests.testSeveralFilesGiveOneParagraphEachInOrder`, `StylerTests.testReachingTheEndOfALongDocumentCostsLittle`, `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`.
  - The eighth, `ImageIntakeTests.testWritersRacingForTheSameNameAllGetTheirOwnFile`, is not on that list: one of eight racing writers got `assetsIsNotAFolder`. It tests image intake, which this change does not touch, and passed three times out of three when re-run alone under the lock. Judged an existing intermittent race; **not confirmed against `main`**.
- After the review fixes (head above): `swift test --filter DownwriteCoreTests` 876 tests, 0 failures; `HighlightEditorTests`, `TypingStabilityTests`, `StylerTests` under the lock, 60 tests, 0 failures. The full suite was not run again (one full run per review, by the coordinating session's rule).
- R12, measured: a keystroke in body text costs 1.011 to 1.045 times the same keystroke with unknown languages (bound 1.25); 1.037 in the full run. The test catches a regression of about a quarter of a keystroke and nothing smaller; the cache is proven by lexer-run counts.
- Mutations run during the build and recorded in `plan.md`: M1 to M5 and M7 to M9 fail their tests as claimed. M6 did not fail the test the plan named (every edit goes through `styleAll` first); a direct styler test was added and fails under it. M10 did not fail the ratio test (`NSTextStorage` merges equal runs); a heavier mutation does.
- PDF: PDFKit reads the keyword back as exactly `#9A2FB8`, with a pixel check beside it.

**Owed (not done in this change):**

- `scripts/ci-local.sh --no-e2e` was not run: the task asked for it, the coordinating session then allowed one full run per review and `swift test` was that run.
- The real-app self-test step of the plan (`SelfTestHighlight.swift`, step 11) was neither written nor run: real-app runs were ruled out on this machine. R7's proof is the harness tests only.
- Core on Linux: not run, this machine has no Docker. The new code avoids the known pitfalls (no `as NSString`, no AppKit) but has only been built on macOS.
- Hand check of the six themes in the running app, and of a printed page.
- The Todoist card for DW-003 was not moved or commented: this session has no Todoist tool.
- `FEATURE-LIST.md`: a row is owed once the feature is in a tagged release.

## Departures from the spec, for the maintainer

Recorded in `plan.md` under Deviations; the ones that change what a reader sees:

- A PHP block with no `<?php` or `<?=` tag is lexed as PHP from the start (the spec has PHP outside tags plain; most PHP in Markdown omits the tag). Blocks with a tag follow the spec.
- `console`: finding 2.
- A JavaScript regex may also start after `=>`; a name such as `MAX_VALUE` is plain, not a type.
- The theme preview shows its code sample at the right of the quote row, not on a line of its own (a separate line made the Appearance pane 571 pt tall, over the 560 pt limit).
- R7 and R12 were amended at the plan's approval (comments are colour only in the editor; what the cost test proves).

## Disputed

None.

## Fed back to CLAUDE.md

- Added to *Things Claude gets wrong here* (from finding 1): `String` equality and hashing are canonical equivalence, so a cache or a change check keyed by `String` treats NFC and NFD text as the same while UTF-16 offsets differ; anything that carries offsets compares units.
