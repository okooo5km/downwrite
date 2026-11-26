---
type: review
id: 2026-11-26-syntax-highlight
plan: ./plan.md
reviewed: 2026-11-26
base: main (9e0e679, after a rebase that brought in the footnotes change)
head: fc7ff56e97313db379a778835446ab3e584a4238
reproven: fc7ff56e97313db379a778835446ab3e584a4238 (`scripts/ci-local.sh --no-e2e` under the machine-wide lock)
pr: none (this branch is merged by the coordinating session; not pushed)
---

# Review: Syntax highlighting in fenced code blocks

## Summary

Important: 2 (fixed 2, disputed 0, open 0) · Nits: 5 (fixed 4, accepted 1)

A finishing pass after the first review measured the change against `main` on a large document, found the second Important finding (7) and fixed it; see *Performance and memory against main*.

The reviewer was a fresh-context agent that took no part in the build. It read `git diff 89dd74d...HEAD` against the spec and the plan, probed the real analyzer, cache and lexers from a scratch package outside the repo (token printer, a scaling harness of 24 targets × 88 patterns at 10k against 40k units, placement probes), and reported one real defect. A second agent fixed it and showed each new test failing without its fix. The `ai-sdlc` skills are not installed in this session, so this file was written by hand in the format of earlier reviews.

Pass results: **Bugs** one Important (cache key) and three lexer-level Nits. **Security** no findings: `HighlightMarkup` escapes each piece on its own and `languageClass` admits only class-safe characters, so neither code nor an info string can inject markup; `TokenEntries` never throws, a version 1 stored theme gives the same palette and `colors` keeps its 13 keys; no lexer rescans (nothing over 7× for 4× the input in the reviewer's own harness). **Conventions** no findings: the highlighter is pure Swift in `DownwriteCore`, offsets are UTF-16, no dependency was added, and the edits to shared files are as small as promised (`MarkdownAnalyzer` +8/−4 in one function, `MarkdownStyler` +8, `DocumentRenderer` +3).

## Findings

| # | Category | Severity | Location | Finding | Failure scenario | Status |
|---|---|---|---|---|---|---|
| 1 | Bugs | Important | `Sources/DownwriteCore/Highlight/CodePlacement.swift` (`HighlightCache.Key`), `Sources/Downwrite/CodeHighlighting.swift` (`prepare`) | The cache key and the "did the blocks change" comparison used `String` equality, which is canonical equivalence, while tokens are UTF-16 offsets. | Two `js` blocks ``x = "café" // c``, one with `é` as U+00E9 and one as `e` + U+0301: one lexer run for both, and the second block's string and comment colours are shifted by one unit per such character; the export, which lexes each block itself, disagrees (R23). A same-length edit swapping the two forms left the editor's token table stale. | fixed (`42430db`: `HighlightCache.sameUnits`/`sameBlocks`; `testBlocksThatDifferOnlyInNormalisationAreLexedApart`, `testSwappingEquivalentFormsOfTheSameLengthMatchesAFreshStyle`, both seen failing without the fix) |
| 2 | Bugs | Nit | `Sources/DownwriteCore/Highlight/ScriptLexers.swift` (Shell) | `console` was lexed as plain shell, output lines included. | An apostrophe in command output (`Don't do that`) opened a single-quoted string that swallowed the rest of the block. | fixed (`3d1a4e8`: for `console` only, a quoted string not closed on its line ends there; recorded as a deviation from the spec) |
| 3 | Bugs | Nit | `Sources/DownwriteCore/Highlight/CLike.swift` | Swift regex literals (`/…/`, `#/…/#`) are not lexed. | `let re = /"(.*)/`: the `"` opened a string to the end of that line (never past it). | fixed (`/…/` where a value can start and closing on the same line, and `#/…/#`; nine fixture cases) |
| 4 | Bugs | Nit | `HighlightMarkup` against `CodePlacement` | The export highlights the three tab-fallback blocks (`>\t`, a tab under an indented fence, a tab as list continuation) that the editor leaves plain. | Such a block was plain in the editor and coloured in the PDF. | fixed (the export is plain exactly where the editor cannot place the block, through one shared Core rule) |
| 5 | Bugs | Nit | `Sources/DownwriteCore/VSCodeTheme.swift` | Scope lookup asks for the generic scope only. | A theme that colours only `support.type.property-name.json` got the derived property colour. | fixed (each kind also tries its scopes with the language suffixes) |
| 6 | Conventions | Nit | `Tests/DownwriteCoreTests` (`testACodeBlockInATableCellGetsNoTokens`) | The new R2 table-cell test pins current behaviour but no mutation makes it fail: `analyzeTableCell` never yields a code block. | None today. | accepted, noted in `plan.md` |
| 7 | Bugs | Important | `Sources/Downwrite/StyleDiff.swift` | `StyleDiff` turned two attribute dictionaries into Swift dictionaries for every run it compared. Highlighting raises the run count of a code-heavy document thirteenfold, so the compare became the cost of a keystroke. | The 290 KB document below: 60,393 runs against 4,662 on `main`, 0.261 s of every keystroke in the compare, a keystroke 1.55 to 1.77 times `main`'s, in body text too. The R12 test did not see it: its fixture has 23 code blocks. | fixed (runs compared through Core Foundation, 0.0037 s; guard `testRestylingCostsLittleMoreThanStyling` tightened from 3× to 1.7×, measures 1.24 to 1.29, and fails at 2.08 and 2.30 with the old compare put back) |

## Performance and memory against main

Measured in the finishing pass on a generated 290 KB document: 14,386 lines, 300 fenced blocks in the 23 languages, and one Swift block of 5,000 lines (76,691 units). Debug build, thread CPU time, the same benchmark on `main` at 89dd74d. The machine was shared with other sessions, so single figures vary by about ±20 %.

| | Before the fix, × main | After, × main |
|---|---|---|
| One keystroke in body text | 1.65 | 0.94 |
| One keystroke in a small code block | 1.55 | 0.96 |
| One keystroke in the middle of the 5,000-line block | 1.6 to 1.8 | 0.98 |
| Opening the document | about 1.3 | about 1.3 (unchanged) |
| Memory with one editor open | | about +7.5 MB footprint, +5.3 MB heap (34.1 MB against 26.6 MB) |

- A keystroke outside code runs no lexer; a keystroke in a block runs one, over that block only. The 5,000-line block is lexed whole on each key at no measurable cost, so there is no incremental lexing.
- The token cache holds one entry per block: 301 entries after opening, after 100 keys in the big block, after 20 undo and redo steps and after 4 theme switches.
- Left as they are: opening is about 1.3× `main` (the extra is laying out thirteen times the attribute runs; styling itself matches `main`, and the figure is within the noise of a shared machine at its low end), and export `prepare` on this document goes from 0.13 s to 0.30 s (lexing, and one `<span>` per token). Both are the cost of the feature on a document that is one third code; neither is per-keystroke.

## Proof and manual checks

- `scripts/ci-local.sh --no-e2e` under the machine-wide lock, on the head above (rebased on `main` 9e0e679): build clean; Core 928 tests, 0 failures; app 645 tests, 6 failing tests, all among the seven already failing on `main` on this machine (Chinese system locale, scroller style, pixel sampling): `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`, `ImageDropFlowTests.testAnImageFileDroppedOnTheTextIsSavedLinkedAtTheDropPointAndPreviewed`, `ImageDropFlowTests.testTwoFilesAreInsertedInDropOrder`, `ImagePasteFlowTests.testOneUndoRemovesTheLinkAndLeavesTheFileAndRedoBringsItBack`, `ImagePasteFlowTests.testSeveralFilesGiveOneParagraphEachInOrder`, `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`. The seventh, `StylerTests.testReachingTheEndOfALongDocumentCostsLittle`, passed this time. The script stops at failing tests, so its packaging step did not run.
- An earlier full `swift test` (on `1b408ae`, before the review fixes) also failed `ImageIntakeTests.testWritersRacingForTheSameNameAllGetTheirOwnFile`. It is a check-then-create race in `ImageIntake.assetsFolder(in:)` (`Sources/Downwrite/ImageIntake.swift:286-303`): one writer sees no `assets` folder, another creates it, and the first then reads the new folder's attributes and throws `assetsIsNotAFolder`. That file, its test and `ImageInsertion.swift` are byte-identical on `main` and on this branch. Re-runs of the one test: quiet, 12 of 12 passed on the branch and 10 of 10 on `main`; under CPU load, 29 of 30 on the branch and 30 of 30 on `main`. So the failure was not reproduced on `main`; the verdict "already on main" rests on the identical code and a mechanism that has nothing to do with highlighting. It did not occur in the ci-local run. Not fixed here (out of scope); the fix is to call `createDirectory` first and decide from its error.
- R12 in the ci-local run: `TIMING: keystroke highlighted=0.2957s unknown languages=0.2918s ratio=1.013`.
- Mutations run during the build and recorded in `plan.md`: M1 to M5 and M7 to M9 fail their tests as claimed. M6 did not fail the test the plan named (every edit goes through `styleAll` first); a direct styler test was added and fails under it. M10 did not fail the ratio test (`NSTextStorage` merges equal runs); a heavier mutation does. Each fix of findings 1 to 5 and 7 has a test that was seen failing without the fix.
- PDF: PDFKit reads the keyword back as exactly `#9A2FB8`, with a pixel check beside it.

**Not done, for the maintainer:**

- The real-app self-test step of the plan (`SelfTestHighlight.swift`, step 11) was not written, by the maintainer's decision of 2026-11-26 to keep the finishing pass narrow. R7's proof is the harness tests.
- A look at the six themes in the running app and at a printed page (needs a person).
- The Todoist card for DW-003 was not moved or commented: this session has no Todoist tool.
- `FEATURE-LIST.md`: a row is owed once the feature is in a tagged release.
- ~~Core tests on Linux~~: no longer a gate (maintainer's decision, 2026-11-26: macOS only). Core is verified by `swift test --filter DownwriteCoreTests` on macOS.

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
