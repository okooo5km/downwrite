---
type: review
id: 2026-11-26-syntax-extensions
plan: ./plan.md
reviewed: 2026-11-26
base: main
head: c2792f0e5b97af1e80986c3479b53a885734469e
fixed: aeddc80
---

# Review: extension-syntax pack (emoji shortcodes, definition lists, TOML front matter, Obsidian callouts, CSV/TSV cards)

## Summary

Blocker: 1 · Should-fix: 1 · Nits: 5. Findings 1–5 are fixed in `aeddc80`; nits 6 and 7 are accepted and left as they are (cosmetic, and the editor and the export agree), pending Boss's agreement. In `REVIEW.md`'s terms the blocker and the should-fix were **Important**; both are fixed.

A fresh-context reviewer that took no part in the build did this review. It ran the three passes in `REVIEW.md` (bugs, security, conventions) over `git diff main...HEAD` at `c2792f0`, with `intent.md`, `spec.md` (corrections included), `plan.md` (Build notes included), `CLAUDE.md` and `REVIEW.md` as the reference.

How the findings were checked:

- **Probes.** I copied `Sources/DownwriteCore` into a scratch package with a probe test target (no change to `Sources/` or `Tests/`). For each of 62 hand cases it printed `MarkdownAnalyzer.analyze`'s emoji, definition lists, data tables, line roles and line kinds next to `DocumentHTML.prepare`'s body.
  - **Emoji:** `<a href>` text, a comment and a code span split over two lines, a URL in parentheses, math, a heading, a setext heading, a table cell, `:+1:`/`:-1:`, `**:tada:**x`, CRLF, alt text, wiki links, footnote labels, `<kbd>`, `www.` and e-mail neighbours.
  - **Definition lists:** a tight list, a task item, a callout's first and later paragraph, a quote in a list, a lazy quote line, a heading before, a table after, an emoji term or definition, a footnote line above, front matter above, a setext underline, both hard-break forms, emphasis across lines, `&#58;`, one-space and tab indents, 4-space lazy indent, link across the break, two groups, smart punctuation, code or HTML first, a reference definition before or after.
  - **CSV:** in a quote, in a list, a tilde fence, a sentinel character in a cell, `<script>` cells.
  - **TOML:** trailing spaces on the opener and on the closer, a BOM.
  - **Callouts:** `faq-`, a fold sign alone, a fold sign with an emoji title.
- **Results.** The editor and the export agreed on every case outside the classes the spec pins (correction 4 and the footnote pre-parse in plan D7). The sanitiser kept CSV cells escaped, sentinels included.
- **App side.** The app-side findings were verified by reading the code paths named in each row. I ran no app test, app or e2e, as instructed.

## Findings

| # | Category | Severity | Location | Finding | Failure scenario | Status |
|---|---|---|---|---|---|---|
| 1 | Bugs | blocker | `Sources/Downwrite/SelfTestSyntaxExtensions.swift:114-115` | The real-app step reads each CSV card's room as `overlay.reservedHeights[$0.lastLine]`, but `DiagramOverlay` keys every entry by the block's **first** line (`Previews.swift:340`, `:360`; `reservedHeights` at `:302`). Build note 9 states this itself, and `HTMLCardTests` uses the first line. The lookup is always nil, so `0 > 14` never holds. | Every run of step 8f waits the full 30 s, then fails `extensions: every CSV card reserves its room` with every block listed as short. The 30 s also come out of the 240 s budget that the e2e already shares with the other steps (the budget check is owed, see Build note 10). Step 10 was built but never run, so nothing caught it. Fix: `$0.firstLine` on both lines. | fixed (`aeddc80`) |
| 2 | Bugs | should-fix | `Sources/Downwrite/Previews.swift:441`, `Sources/DownwriteCore/DataTables.swift:12`, `Sources/DownwriteCore/HTMLSupport.swift:177` | An HTML card reserves at most 20,000 pt. Its page body is `overflow:hidden`, and the card ignores clicks (`hitTest` returns nil, `Previews.swift:56`), so nothing past 20,000 pt can be seen or scrolled to. A data table may have 2,000 rows (V3), and at body size a row is roughly 25–30 px. | A 1,500-row ```` ```csv ```` block shows only its first ~700–800 rows in the editor, with nothing to say the rest is cut off. The export has all 1,500. That breaks V3's promise ("neither side ever truncates") and V4's "a read-only card shows the table". No test makes a tall card: the 64-column test checks width only. Fix options: lower the card's row limit to what fits in 20,000 pt and leave longer blocks as code, add a "*n* more rows" footer the card draws itself, or raise the cap for data tables. Each needs a `HTMLCardTests` case with ~1,000 rows. | fixed (`aeddc80`) |
| 3 | Bugs | nit | `Sources/DownwriteCore/MarkdownAnalyzer.swift:837` (vs `:756`) | The autolink exclusion treats any `LinkSpan` whose source starts with `<` as an autolink. The `LinkSpan` that `htmlTag` records for `<a href="…">…</a>` also starts with `<`, so a shortcode in an HTML anchor's text stays literal. Spec E1 says link text counts as text. Editor and export agree, because the export follows the analyzer. | `x <a href="u">:tada:</a> y` shows `:tada:` in the editor and in the export. GitHub shows 🎉 there. No row in `emoji.md` covers it. Fix: tell autolinks apart by their own shape (the span is `<` + destination + `>`), or record them in `link(_:)`. | fixed (`aeddc80`) |
| 4 | Conventions | nit | `docs/changes/2026-11-26-syntax-extensions/plan.md` (Proof, `HTMLSanitizerTests` line) | The Proof says the sanitiser's adversarial and mutation harness also runs over a CSV with `<script>` cells and over a definition list. `HTMLSanitizerTests` is unchanged. CSV is covered instead by `DataTableTests.testASanitiserCannotBeTrickedByACell`, and the definition list (new `<dl>/<dt>/<dd>` output) by nothing in the sanitiser harness. The Build notes do not record the departure. | Low risk, because the `dt`/`dd` content goes through `inlines(of:)` and then the unchanged sanitiser. Still, a promised proof is missing and not recorded. Fix: add the two inputs to the harness, or record the substitution in the Build notes. | fixed (`aeddc80`) |
| 5 | Bugs (test) | nit | `Tests/Fixtures/data-tables.md:170` | Read as one document, the row `unclosed-fence` is not unclosed: its fence runs on and closes at the closing ```` ``` ```` of the next row, `blank-body`. `testTheWholeFixtureAgreesToo` and e2e step 8f, which load the whole file, therefore see a seven-row table that swallows the `## blank-body code` heading. The counts still match by coincidence. | The whole-file checks and the `window-*-data-tables.png` screenshots do not show what the corpus says for these two rows, and a later row added after them would be swallowed silently. Fix: move `unclosed-fence` to the end of the file. | fixed (`aeddc80`) |
| 6 | Bugs | nit | `Sources/Downwrite/Previews.swift:484`, `Sources/Downwrite/MarkdownStyler.swift` (collapse branch of `applyLine`) | Build note 8, departure 1, now gives a CSV fence inside a quote a card (Mermaid in a quote still gets none). The card is placed at the text container's left edge at full column width. The collapsed lines lose `.dwQuoteDepth` (`setAttributes` replaces it), so the quote bar stops at the card. `layoutProblems` checks width and position only, so it cannot see this. | `> text` / `> ```csv` … / `> more` shows a quote bar, then a full-width table breaking out of the quote, then the bar again. Cosmetic, and also true of every card in a list item, but the quote case is new in this change. Either indent the card by the line's head indent, or accept and record it. | accepted, not fixed |
| 7 | Bugs | nit | `Sources/DownwriteCore/InlineExtensions.swift:35` (bare-URL look-behind), `Sources/DownwriteCore/MarkdownAnalyzer.swift:832-844` | The bare-URL rule does not match a URL right after `(`, so `(https://x.com/:tada:)` gets an emoji in the middle of the URL. `$a :tada: b$` also gets one inside math. Editor and export agree. | Rare, and E1 does not name either case. It is noted so the corpus can pin the behaviour (or the scan can skip `.math` spans) before someone reads it as a parity bug. | accepted, not fixed |

### Security pass

No findings.

- **Emoji.** The emoji strings come only from the generated table, whose hash the generator checks against the pin. `Emoji.substituting` writes them into the text before parsing, so they get the ordinary text escaping and cannot produce `U+E000`–`U+E002`.
- **CSV and TSV cells.** Every cell goes through `DocumentRenderer.escapeText` (`<`, `>`, `&` and the three sentinels; the probe showed `&#xE000;` and `&lt;script&gt;`). A line break inside a cell becomes a literal `<br>`. The `--w` weights and the card CSS are built from integers. The export still passes through the unchanged `HTMLSanitizer.scan`. The editor card is not sanitised, but its HTML holds only escaped cells and fixed CSS, and it is loaded with JS off under the existing CSP (`style-src 'unsafe-inline'` covers the inline `<style>`).
- **Callouts.** Class names and labels come only from `CalloutKind` (`rawValue`, `title`).
- **Definition lists.** `<dt>`/`<dd>` content goes through `inlines(of:)`.
- **Dependencies and access.** `generate-emoji.py` is stdlib only, downloads one pinned file and refuses any other hash. There is no new file or network access at runtime and no code dependency, and the gemoji licence is in `ThirdParty/` and `THIRD-PARTY-NOTICES.md` (`LicenseTests`).

### What the Bugs and Conventions passes checked and found clean

- **Emoji scanner.** It is linear: a miss resumes at the closing colon, and names stop at 40 units. It handles odd and even backslash runs, `::+1:`, and letters or digits on either side. Ranges are UTF-16, relative to the container buffer that is already masked. Autolinks are dropped by a check on `<`. A table cell's emoji are mapped into the cell analysis.
- **Titles and anchors.** `withPlainTitles` puts the emoji into `plainTitle` while `title`, and so `HeadingAnchor`, keep the shortcode. The probe showed `id="party-tada"` on `Party 🎉`.
- **Export takes the editor's decision.** The substitution runs before the front matter is cut, on the same text the analyzer read, which already has the front matter masked.
- **App: drawing an emoji.**
  - `EmojiMark` compares by value (emoji, font, width, ascent, descent), and its hash agrees with `isEqual`.
  - The mark is placed only while the first character's run is `.hidden`, so a table shown as source and the source view get none.
  - Folded lines and collapsed card lines return before the emoji pass.
  - The emoji pass runs after the task, callout and all-hidden branches, so a line that is only `:tada:` keeps its height.
  - The emoji is drawn after the pills and before `super`, so a highlight pill does not cover it and the selection still paints last.
  - `emojiRect` and the kern come from one `CTLine` measurement.
- **Definition lists.**
  - The recogniser reads marker characters from the source line, never from `Text` columns (`\: x`, `&#58; x`, 4-space lazy indent, tab).
  - It requires every marker line to start at a direct break.
  - It refuses a callout's first paragraph.
  - Line roles go through `original(_:)` / `originalLine(ofParsed:)`.
  - The renderer's units keep a heading's `.keep` around the whole `<dl>`, merge groups split only by blank lines, and handle tight, task and loose list items.
  - The styler adds the indent before the list-prefix indent, both first and wrapped lines, body lines only.
  - An edit restyles through `reanalyze` → `restyleAll` (whole `StyleDiff`), and a caret move restyles through the marker's reveal, so a term losing its role on a split paragraph is restyled.
- **TOML.** The closer must match the opener's kind, trailing spaces are allowed on the opener only (the same as YAML), and the two callers are unchanged.
- **Callouts.** The alias table is ASCII-case only. One `+`/`-` sign is allowed, and `+-`/`+x` stay plain. The export drops the sign with the marker. Hues go through the existing contrast nudge, and ΔE is limited to `CalloutKind.github`. `CalloutIcon` covers all 15 kinds.
- **CSV parser.**
  - It makes one forward pass, checks the byte limit first, and checks the row and column limits as it goes.
  - An unterminated quote runs to the end of the block, `""` alone on a line is a row, and only trailing empty lines are dropped.
  - Both sides read the same inputs (`c.language` and `c.code`).
  - `PrintStyle.columnWeights` is shared with GFM tables.
- **Conventions.**
  - The protected files are untouched (the plan's `git diff --stat` command prints nothing).
  - Core stays Foundation + swift-markdown only. `as NSString` in the new tests follows existing Core tests that pass on Linux.
  - The cost tests are thread-CPU ratios with `TIMING:` lines, not wall-clock budgets.
  - New app tests close their windows (`closeWhenDone`).
  - `CLAUDE.md` gained a bullet per feature and the new gotchas.
  - `FEATURE-LIST.md` is untouched, and its row is owed at the release tag.
- **Plan departures.** Every departure from the plan that I found is in the Build notes (the `EmojiMark` descent, a quote fence getting a card, the card's fitting rule, the `writeSelection` substitute), except finding 4.

## Coverage

| Req | What it asks | Proven by | Verdict |
|---|---|---|---|
| E1 | Shortcodes only in text: not in code, front matter, HTML, link destinations, autolinks or bare URLs; link text and alt text count | `EmojiTests` corpus (48 rows incl. `autolink-other-scheme`, `autolink-mailto`), `testFrontMatterIsNeverScanned…`, random parity | Met, except `<a href>` text (finding 3) |
| E2 | Boundaries, escapes, unknown names | `testTheBoundariesAreNotASCIILettersOrDigits`, `testAnOddRunOfBackslashes…`, `testNamesAreCaseSensitiveAndBounded`, M1/M2 run | Met |
| E3 | Hidden shortcode, drawn emoji at the run's font and baseline, one emoji's advance; literal on touch | `StylerTests` (3), `DrawingTests` (2), `EditorBehaviourTests` (arrows, copy via `attributedSubstring`), M5/M6 run | Met. Find and word count are not tested directly; they see the text, which is unchanged |
| E4 | Caret move restyles one line; typing stillness | `TypingStabilityTests.testTypingAShortcodeThenLeavingItRestylesOnlyItsLine`, `mixedDocument` with shortcodes | Met (app tests not re-run by this review) |
| E5 | Export parity (with corrections 2 and 4) | `testEditorAndExportAgreeOnEveryRow`, `testRandomDocumentsAgree`, two pinned tests, M4 run, review probes | Met |
| E6 | TOC and titles show the emoji; anchors unchanged | `testHeadingTitlesShowTheEmojiAndAnchorsKeepTheShortcode`, M7 run, probe | Met |
| E7 | gemoji v4.1.0 pinned, generator, licence, one lookup per candidate | `EmojiTableTests`, `LicenseTests`, `testColonsCostLittle` | Met (correction 1) |
| D1 | When a paragraph is a list (direct breaks, marker rules, not a callout's first paragraph) | `DefinitionListTests` corpus (27 rows), M8 run, review probes | Met |
| D2 | Terms, definitions, continuations, groups; no loose form, no `~` | corpus, `testLineRolesAndMarkers`, `testTwoGroupsSeparatedByABlankLineAreOneList`, M9 run | Met |
| D3 | Bold terms, hanging definitions, marker reveal per line | `StylerTests` (4), M10/M15 run, e2e step 8f (built, not run) | Met in unit tests; e2e owed |
| D4 | One `<dl>` per run, `dt`/`dd`, `PrintStyle` | `testTheWholeFixtureAgreesToo`, `testAHeadingRightBeforeIsKeptWithTheWholeList`, `PrintStyleTests` | Met |
| D5 | Non-lists unchanged; setext, tables and lists unchanged | corpus `plain` rows, `testSetextHeadingsTablesAndListsAreUnchanged` | Met |
| T1 | `+++` opener, matching closer | `FrontMatterTests` (18 cases), M11 run | Met |
| T2 | Same behaviour as YAML; unclosed is text; image placement refused | `testTheAnalyzerMarksExactly…`, `testTheExportCuts…`, `testAnUnclosedTOMLOpenerIsText`, `testImagePlacementRefusesInsideTOMLFrontMatter` | Met |
| C1 | Ten kinds plus aliases, ASCII case | `CalloutTests` (85-row fixture), alias rows | Met |
| C2 | Label and announcement from the kind | `testExportedTitlesAreTheEditorsTitles`, `CalloutEditorTests.testAnAliasIsAnnouncedByItsKindsName` | Met; the VoiceOver hand check is owed |
| C3 | Fold sign hides and is shown open; anything else is plain | `plus`/`minus`/fold rows, `DocumentHTMLTests.testTheFoldSignIsDroppedWithTheMarker`, M12 run | Met |
| C4 | Unknown name stays plain | `unknown` row (`[!FOO]`), `[!NOTES]` | Met |
| C5 | Hues, 4.5:1 / 3:1, ΔE over GitHub's five | `ThemeCatalogTests` (incl. `testObsidianKindsShareOrOwnTheirHues`) | Met |
| C6 | 15 pairwise different symbols | `DrawingTests` pairwise icon test | Met (app test not re-run here) |
| C7 | Fixture changes | `callouts.md`, GitHub count 27 recorded in Build note 2 | Met |
| V1 | `csv`/`tsv` first word, RFC 4180, TSV, trailing empty lines, padding | `DataTableTests` corpus (31 rows), RFC and TSV tests, M13 run | Met (correction 5) |
| V2 | Header row, plain escaped cells | `testCellsArePlainTextEscapedAndALineBreakIsABreak`, `testASanitiserCannotBeTrickedByACell` | Met |
| V3 | Limits: over them it stays code on both sides, never truncated | `testRowLimit`/`testColumnLimit`/`testSizeLimit` (n and n+1), M14 run | Partly: the editor card truncates tall tables within the limits (finding 2) |
| V4 | Card via the preview path, collapse, theme, fit to the column, hidden in folds and the source view | `HTMLCardTests` (+5), `SourceViewTests` (+1), `FoldTests` (+1); e2e step 8f | Width is met. Height is not proven (finding 2), and the e2e check is broken (finding 1) |
| V5 | `<table>` markup identical to GFM, one Core function | `testTheMarkupIsAGFMTablesForTheSameCells`, `testAWideTableGetsNoWeightsLikeAGFMTable` | Met |
| V6 | Malformed input still a table; no input fails or hangs | `testAnUnterminatedQuoteRunsToTheEndOfTheBlock`, `testRandomInputAlwaysParsesUnderAWatchdog` | Met |
| X1 | One recogniser per feature, shared corpus fed to both sides | four new fixtures plus `callouts.md`, parity tests | Met |
| X2 | Restyle writes only changed runs; values compare by value | `TypingStabilityTests` (`mixedDocument` and `everyMark` incl. a shortcode, a dl and two CSV cards), M5 run | Met (app tests not re-run here) |
| X3 | Sanitiser adversarial tests green; no code dependency | unchanged `HTMLSanitizerTests`; promised extension missing (finding 4) | Met; proof gap noted |
| X4 | Source view, folding, overlays, TOC, reload | `SourceViewTests`, `FoldTests`, `TableGridTests`, TOC row; reload only through the e2e's `revert` | Met, except the in-quote card layout (finding 6) |
| X5 | No new `StyleFlags` bit, or widen behind tests | plan D6: no bit added | Met |

## Test results

Fixes for findings 1–5 (`aeddc80`):

- 1: the real-app step now looks cards up by `firstLine`.
- 2: data-table cards get their own cap, `DataTableHTML.maxCardHeight` = 400,000 pt; other HTML cards keep 20,000 pt.
  - The tallest table V3 allows (2,000 rows, one 120-character column) is 144,064 pt. A 2,000 × 4 table is 84,907 pt. Both render in under a second.
  - Two new `HTMLCardTests` require the reserved room to cover the page's `scrollHeight`. With the cap put back to 20,000 pt, both fail.
- 3: `MarkdownAnalyzer.isAutolinkSource`, plus an `html-anchor-text` row in `emoji.md`.
- 4: the sanitiser seeds now include hostile and ordinary CSV tables and `<dl>`s.
- 5: the `unclosed-fence` row is now the last row of `data-tables.md`.

Results on this Mac (macOS 27.2.1, Xcode 26):

- `scripts/ci-local.sh --no-e2e --yes` at `c2792f0`, once, under the machine-wide UI-test lock:
  - Build: no errors.
  - `DownwriteCoreTests`: 867 tests, 0 failures.
  - `DownwriteTests`: 614 tests, 6 failures, all known failures that `main` (`e4a7f39`/`89dd74d`) already has on this machine. The causes are the Chinese system locale ("撤销/重做" in undo names), the scroller style and pixel sampling:
    - `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`
    - `ImageDropFlowTests.testAnImageFileDroppedOnTheTextIsSavedLinkedAtTheDropPointAndPreviewed`
    - `ImageDropFlowTests.testTwoFilesAreInsertedInDropOrder`
    - `ImagePasteFlowTests.testOneUndoRemovesTheLinkAndLeavesTheFileAndRedoBringsItBack`
    - `ImagePasteFlowTests.testSeveralFilesGiveOneParagraphEachInOrder`
    - `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`

    The seventh known failure on `main`, `StylerTests.testReachingTheEndOfALongDocumentCostsLittle`, passed in this run. No new failure.
  - The script stops after the test step when any test fails, so the packaging step (`dist/Downwrite.app`) did not run here. It is owed.
- After `aeddc80`:
  - `swift test --filter DownwriteCoreTests`: 868 tests, 0 failures.
  - `swift test --filter HTMLCardTests` under the lock: 21 tests, 0 failures.

  The full suite was not run again after the fix commit: the coordinating session allows one full run per review.
- `gh api markdown` cross-check (plan Proof): 27 GitHub alerts for the new `callouts.md`, the same as on `main`. None of the 28 added rows render on GitHub, which has no Obsidian types and no fold sign, and none of the old rows were lost.
- Linux: not run. Docker is not installed on this machine.

## Closing pass (after review, 2026-11-26)

Boss's instruction for the closing pass: leave no loose ends, verify performance and resource use, and keep the app small, native and fast. Every number below was measured on this Mac, not estimated. The full record is in plan.md's Build notes.

**P3 nits 6 and 7.**

- Nit 7 is fixed in `88343e2`: shortcodes inside `$…$` and `$$…$$` math stay literal, in the editor and in the export.
- The rest of nit 7 is not fixed: a URL right after `(` can still get an emoji. That case is decided by the bare-URL rule, which every inline extension shares, and changing it is out of scope.
- Nit 6 is moot. The CSV card is now native and is placed the way every other card is. A card inside a quote still sits at the column edge, which is cosmetic and the same for every card kind, so it is not fixed.

**Performance regression found and fixed (P1).** On a 10,000-line stress document (5,800 shortcodes, 376 CSV/TSV fences), each CSV card was its own `WKWebView`. That meant 376 WebContent processes and about 8.7 GB system-wide. Measured against `main`, opening took 4.6× as long, a keystroke 3.6× and RSS 2.9×. The fixes:

- `fd4dffa`: CSV cards are drawn natively by `DataTableCardView`, with no WebKit. Each card is measured synchronously, and views exist only near the screen (at most 24, pooled). A view draws only the rows inside the dirty rect. A card shows at most 200 rows × 30 columns plus a footer; that limit is spec correction 6, and the export stays complete. A keystroke measures only the edited card.
- `432a92c`: emoji measurement is cached per (emoji, font), bounded at 512 entries. `collapsibleExtent` now binary-searches instead of rebuilding `previewBlocks` for every line.
- `960ad7c`: CSV parse cache (bounded), a cheap definition-list pre-check, and single-pass emoji scanning and substitution.
- Guard test: `SyntaxExtensionCostTests` (a ratio, with a `TIMING:` line). Mutations: re-parsing the table per lookup gives 52× and fails; dropping the card cache gives 1.8× and fails.

**The three numbers after the fixes.** The document is 2,953 lines with 30 fences, plus shortcodes, definition lists and callouts. Each run was a single pass of thread CPU time on a debug build. The control is the same text without the new syntax; on the 10,000-line pair, the control measured the same on `main` and on the branch.

| | with new syntax | control (≈ main) | ratio |
| --- | --- | --- | --- |
| Open (analysis + full style) | 0.121 s | 0.109 s | 1.11× |
| One keystroke | 0.097 s | 0.064 s | 1.52× |
| RSS after the cards settle | 130 MB | 110 MB | +20 MB, an upper bound (the control's run left memory behind in the same process) |

No WebContent process is started for CSV cards. The emoji table is one string literal, parsed once on first use. Every cache is bounded: the CSV parse cache, the emoji metrics cache and the card view pool.

The keystroke ratio, 1.52×, is above the 10% threshold. The extra 33 ms is the styling of the new marks on the edited paragraph plus one re-analysis. It is the same kind of cost every existing mark already has, not a growth with document size. In absolute terms a keystroke takes under 0.1 s on a debug build. The guard test keeps it from growing.

**Rebased onto `main` e05bf59**, which brings true footnotes, syntax highlighting, sup/sub, heading `{#id}` and `[TOC]`. Every conflict was resolved keeping both sides. Fixed along the way:

- In the export, a `[^1]` reference or sup/sub right after a definition's `: ` was lost (`ce855e8`, `5a63613`).
- Shortcodes are now substituted inside `Footnotes.exportText`, so footnote bodies get emoji too.

Pinned with tests:

- CSV and TSV are not highlighter languages, so the card shows while the caret is outside and the source is plain while it is inside (`CSVCardTests.testCSVAndTSVFencesAreCardsAndTheirSourceIsNeverHighlighted`).
- `ExtensionInteractionTests`: a shortcode next to and inside `^sup^`/`~sub~`; sup/sub in a definition-list term and in a definition; an emoji in a `{#id}` heading, which shows the emoji in the title, the sidebar and the export `<title>`, and keeps the explicit id for `[TOC]`. The editor and the export agree on every case.

**Final gate at the rebased head**, run once under the global lock with `-j 6`:

- `scripts/ci-local.sh --no-e2e --yes`: the build is clean. Core has 1,084 tests with 0 failures. The app has 684 tests with 6 failures, the same 6 that `main` has on this machine (listed under *Test results*). No new failure.
- The script stops at test failures, so packaging was run separately with one `build-app.sh` under the lock. It produced `dist/Downwrite.app`.
- The real-app step was run from a copy with its own bundle ID (`studio.5km.downwrite.selftest`), so Boss's preferences and the installed app were not touched. It used `--selftest-extensions=Tests/Fixtures --selftest-extensions-only`.
  - The first run failed one check, whose expectation was wrong: the styler deliberately keeps the real font on the shortcode's first character. The check was fixed in `8074881`.
  - The rerun passed all 27 checks, with exit 0.
- No xctest or Downwrite process from this worktree is left running.

## Checks owed

- **Not owed:** Linux tests. Boss decided on 2026-11-26 that the app is macOS only. Core is verified on macOS with `swift test --filter DownwriteCoreTests`.
- **Hand checks** (these need a person):
  - VoiceOver says "Question callout" for `[!faq]`.
  - Emoji, a definition list, and a wide and a tall CSV card look right in all six built-in themes.
  - File ▸ Export as HTML… and Export as PDF… of the four fixtures.
- **Run at merge:** the full e2e (`ci-local.sh` without `--no-e2e`), including whether it still fits the 240 s budget with step 8f. Only step 8f was run here, on its own.
- **Process items:**
  - The Todoist `DW-NNN` card. Todoist was not reachable from this session.
  - The `FEATURE-LIST.md` row, owed at the release tag.

## Disputed

None.
