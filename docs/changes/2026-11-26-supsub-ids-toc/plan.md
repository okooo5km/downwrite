---
type: plan
id: 2026-11-26-supsub-ids-toc
intent: ./intent.md
spec: ./spec.md
status: in-progress     # draft | approved | in-progress | done
approved: 2026-11-26
branch: claude/supsub-ids-toc-d868a6
---

# Plan: superscript/subscript shorthand, heading ids and an inline [TOC]

## Approach

Three independent Core recognisers, each called by both the analyzer and the export renderer, then one small app piece (the TOC card). Nothing new goes into `StyleFlags`, and the preview-card overlay (`DiagramOverlay`, `Previews.swift`, which the native-Mermaid branch rewrites) is not touched: the TOC card is its own overlay beside it, modelled on `TableOverlay`.

1. **Subscript** rides on the `Strikethrough` node cmark already produces. `SupSubSyntax.isSubscript(open:content:)` (open run length 1 and content free of whitespace) is asked by `MarkdownAnalyzer.inline` (which already measures the tilde run in the `Strikethrough` case; it passes `.sub` instead of `.strike` to `delimited`) and by `DocumentRenderer.render` (`<sub>` instead of `<del>`, the content read from `source` through the node's range). Content is read from the source between the delimiters, so `~*a*~` counts its `*` and `~a b~` its space.
2. **Superscript** is a pattern in `InlineExtensions`, like `==highlight==`: `InlineExtensions.superscript` with content `[^\s^\u{1}]+`, opening `^` not after `[`, `\` or `^`. `\u{1}` is the placeholder both sides already use for protected text (the analyzer blanks code/link tails to U+0001 in `extensions(in:protected:)`; the renderer's `flatten` writes U+0001 for code, images, HTML). A shared `InlineExtensions.superscripts(in:)` returns the match ranges minus any that overlap an inline/display math match, so math is excluded by one rule on both sides: the analyzer's two private math patterns move into `InlineExtensions` (`mathInline`, `mathBlock`) and the analyzer uses them from there. In the analyzer each match is a `.sup` span with two markers revealing on the run; matches overlapping a `LinkSpan` whose text range is its whole range (bare URL, autolink) are skipped. In the renderer the highlight machinery (`marked`/`delimiters`, `highlightedRuns`) is generalised from "marked or not" to a set of tags per offset (`mark`, `sup`), written outermost `mark`, then `sup`, so nesting stays balanced; `containsEquals` becomes "contains `==` or `^`".
3. **Heading attributes**: `HeadingAttributes.parse(_ content: String) -> HeadingAttributes?` (id, classes, `strippedLength` = UTF-16 length of the block plus the whitespace before it), applied to the heading's content as it stands after the closing `#` sequence is removed (the analyzer's `heading(_:_:)` already finds that point). The analyzer adds one marker (`.headingMarker`, reveal = `lineReveal(l0)`) over the stripped range, records `id`/`classes` on `HeadingInfo` (new fields, default nil/[]), and cuts the title before it; `withPlainTitles` then needs no change because the block is a marker. Headings inside quotes/lists take the same path (their content end is found the same way). The export does **not** re-parse: `DocumentHTML.prepare` already aligns `analysis.headings` with the renderer's headings by order (for ids), so it passes each heading's attributes too, and the renderer drops `strippedLength` UTF-16 units from the end of the heading's last `Text` child (a rebuilt `Heading` with a shortened `Text`, as `callout` rebuilds paragraphs). If the last child is not a `Text` long enough, nothing is stripped (defensive; a test shows it cannot happen for blocks R7 accepts).
4. **Anchors**: `HeadingAnchor.anchors(for: [HeadingInfo]) -> [String?]` implements R9 (explicit ids claimed first, in order, repeats suffixed; then slugs, avoiding every claimed id and every natural slug as today) and reduces to today's `unique(slugs)` when there are no explicit ids (asserted by a test over the existing `HeadingAnchorTests` inputs). `HeadingAnchor.resolve(_ fragment: String, in anchors: [String?]) -> Int?` implements R11. Users: `DocumentHTML.prepare` (ids), `DocumentRenderer`'s fragment links (write the resolved anchor instead of today's blind lower-casing, so `#Setup` reaches `id="Setup"`; an unresolved fragment is lower-cased as today), `EditorCoordinator.scrollToHeading` (now `resolve`), the TOC export.
5. **[TOC]**: `TOCPlaceholder.isPlaceholder(_ p: Paragraph, in: SourceText)` (one child, a `Text` whose string is `[toc]` case-insensitively, the paragraph one line, parent is `Document`). The analyzer's `paragraph(_:_:)` records `TOCBlock(line:range:)` into a new `MarkdownAnalysis.tocBlocks` (default `[]`) and `collapsibleExtent(containingLine:)` includes them, so the styler collapses the line and reserves the card's height through the same `preview.collapsed` / `preview.heights` it uses for images. The renderer emits `TOCHTML.list(rows:anchors:)` (Core, pure) for a placeholder: `<nav class="toc">` + nested `<ul>` from `TableOfContents(headings:).rows`, given to the renderer by `prepare` with the anchors.
6. **App**: `TOCCardOverlay` (new file) owns one `TOCCardView` per placeholder line: a plain `NSView` that draws its rows itself (row height from the body font, indent 16 pt × depth, card background/corner/rule from the palette roles `DiagramView` uses), takes clicks (`hitTest` returns self over a row), shows a pointing-hand cursor rect per row, and exposes each row as an `NSAccessibilityElement` (role button, label = title, press → select). `reservedHeights` is computed synchronously from the row count, so there is no render step. The coordinator: `reanalyze` calls `tocOverlay.setHiddenLines` and `tocOverlay.sync(blocks: sourceMode ? [] : analysis.tocBlocks, rows:)`; `combinedHeights` merges `tocOverlay.reservedHeights`; `collapsedBlocks` adds unrevealed TOC lines; `reservedHeightsChanged`'s line set adds TOC lines; `scheduleReposition`'s work calls `tocOverlay.reposition`; a row click calls `revealHeading(at:)`. A view whose rows are unchanged is not redrawn and its reserved height is unchanged, so typing outside headings writes nothing (R17).

## Decisions

- No new `StyleFlags` bit: `.sub`/`.sup` exist; the delimiters and the attribute block are plain markers.
- Reserved export classes (R12): every class selector in `PrintStyle`'s stylesheet, plus `toc` and anything starting with `dw-` or `callout`. Kept as `PrintStyle.reservedClassNames` with a test that scans the stylesheet so a new selector is covered automatically.
- `[TOC]` is not a `PreviewBlock` (that would add a case to `DiagramOverlay`'s exhaustive switches in a file another branch rewrites); it joins `collapsibleExtent` instead.
- The math patterns move from `MarkdownAnalyzer` to `InlineExtensions` (one-line moves, flagged for the latex-math merge).

## Files that change

Core: `InlineExtensions.swift` (superscript, math patterns, `superscripts(in:)`), new `SupSubSyntax.swift`, new `HeadingAttributes.swift`, `HeadingAnchor.swift` (`anchors`, `resolve`), new `TOCPlaceholder.swift` (recogniser + `TOCHTML`), `Analysis.swift` (`HeadingInfo.id/classes`, `TOCBlock`, `tocBlocks`, `collapsibleExtent`), `MarkdownAnalyzer.swift` (strike→sub, sup in extensions, heading attributes, TOC placeholder), `DocumentRenderer.swift` (sub, sup tag sets, heading strip/class, fragment resolve, TOC), `DocumentHTML.swift` (anchors + attributes + rows into the renderer), `PrintStyle.swift` (`nav.toc` style, `reservedClassNames`).
App: new `TOCCard.swift` (`TOCCardOverlay`, `TOCCardView`), `EditorView.swift` (wiring above, `scrollToHeading` → `resolve`).
Tests: new `Tests/Fixtures/supsub.md` (the spec's table as one case per heading, as `callouts.md` does), new `SupSubTests`, `HeadingAttributeTests`, `TOCPlaceholderTests` (Core), additions to `HeadingAnchorTests`, `DocumentHTMLTests`, `AnalyzerTests`; app `TOCCardTests` (new) and additions to `StylerTests`/`SourceViewTests`/`FoldTests`.

## Order of work

1. Core sub/sup (recognisers, analyzer, renderer, fixture, tests) — `scripts/linux-test.sh` / `swift test --filter DownwriteCoreTests` green.
2. Core heading attributes + anchors (analyzer, `HeadingAnchor`, renderer, prepare, editor `scrollToHeading`) + tests.
3. Core `[TOC]` (recogniser, `tocBlocks`, `collapsibleExtent`, `TOCHTML`, renderer, PrintStyle) + tests.
4. App TOC card + wiring + app tests.
5. Full `swift test`, `scripts/ci-local.sh --no-e2e`; review.

Each step is its own commit (`build(2026-11-26-supsub-ids-toc): step N — …`).

## Risks

- **Editor/export disagreement on sup across inline boundaries** (`^*a*^`, `^a`code`b^`): both sides match on the same flattened text with U+0001 placeholders, but the analyzer's container text and the renderer's flattened text are built differently (source with markers vs. node text). The corpus test runs every fixture case through both and compares the runs found; cases with emphasis inside and code inside are in the corpus.
- **Single-tilde sub inside nested emphasis** relies on `effective(_:in:)` ranges; `**~2~**` and `~**2**~` are in the corpus.
- **Heading alignment** between analyzer and renderer is an existing assumption (ids); front matter is cut before the renderer's parse but the analyzer masks it, so counts agree as today. A test with front matter + attribute headings guards it.
- **Typing stability**: the TOC card's reserved height changes only when the row count changes; `TypingStabilityTests`-style check (typing in a paragraph under a `[TOC]` writes no edits outside the paragraph) is added.
- **Merge conflicts** with the footnotes, extension-pack and latex branches in `MarkdownAnalyzer.extensions`, `InlineExtensions` and `DocumentRenderer`'s inline machinery. Edits there stay small and are listed in the shared notes.

## Proof

- Core: corpus test (`SupSubTests.testCorpusAgreesInEditorAndExport`): for every fixture case the analyzer's `.sub`/`.sup`/`.strike` spans and the export's `<sub>/<sup>/<del>` contents are the expected ones. Marker reveal tests (caret touching / not touching). `HeadingAttributeTests`: every R7 row of the spec table; title/plainTitle/TOC rows without the block; marker hidden off the line, shown on it; setext; quote/list heading. `HeadingAnchorTests`: R9 collisions, no-attribute equivalence with today, `resolve` exact then lower-case. `DocumentHTMLTests`: `id`/`class`, reserved class dropped, `#Setup` link resolves, `<nav class="toc">` nesting and links, empty list → nothing, `[toc]` with a definition stays a link, sanitizer round trip unchanged.
- Mutations run before the review (each must fail at least one test): M1 treat every single-tilde strike as sub; M2 drop the `(?<!\[)` lookbehind; M3 slugs claimed before explicit ids; M4 TOC placeholder accepted inside a quote.
- App: `TOCCardTests` — card present with N rows under a collapsed `[TOC]` line, caret on the line reveals source and hides the card, adding a heading adds a row, clicking row k moves the caret to heading k's line end, accessibility children carry titles, source view shows no card, folded line hides it; `layoutProblems`-style check that the card sits under its line.
- `swift test` and `scripts/ci-local.sh --no-e2e` green.

## Deviations

- Steps 1-3 (Core): `InlineExtensions.superscripts(in:noOpen:)` is a small scanner, not the regex of Approach 2. The renderer's flattened text has lost a `\` before `^` (the tree decodes the escape), so the renderer passes the offsets of carets that had one in the source (`noOpen`), and one rule decides both sides. A regex with a lookbehind could not take that.
- Superscripts overlapping a bare URL or a `<…>` autolink are skipped on both sides (the analyzer by its `LinkSpan`s, the renderer by the bare-URL matches outside links and by links whose source starts with `<`); the plan only named the analyzer's check.
- The heading attribute marker has no `StyleFlags` (the plan said `.headingMarker`): `withPlainTitles` reads `.headingMarker` as "this heading's `#` markers were found" and would then skip its quote/list prefix clean-up. It still hides and reveals with the heading line.
- Heading ids: explicit ids are claimed before any slug, repeated ones included, so `# Intro` / `# Other {#intro}` / `# Third {#intro}` gives `intro-2` / `intro` / `intro-1` (the plan's R9 example has no repeated id).
- `PrintStyle.reservedClassNames` holds the stylesheet's classes plus `toc`; the `dw-`/`callout` prefixes are `PrintStyle.isReservedClass`.
- A multi-line single-tilde run (`~a\nb~`) is a `<del>` in the export but the editor has never drawn any multi-line strikethrough (cmark's inline ranges across a line break are unusable), so it is an export-only test, not a corpus row.
- Step 4 (App): `TOCCardOverlay` has no `onReservedHeightsChanged`: the height comes from the row count alone and is read in the same `reanalyze` pass that syncs the cards, so nothing reports back. A `[TOC]` line reserves room only while its card shows, so `selectionChanged` recomputes `preview.heights` when the collapsed set changes (the styler would otherwise leave the card's gap under the revealed source). Cards are kept by order (like grids), not by line, so a line shift from typing above does not recreate them. A card draws a 1 pt `Palette.rule` outline on `codeBackground` (radius 12), unlike the diagram card, which has no outline.
- Review fixes (P2 1-3): the superscript rule is stricter in three ways, one rule on both sides. (1) A run never spans a link boundary: the analyzer already stopped at the link's blanked `](dest)` tail; the renderer now drops a run that overlaps a link's flattened text without lying wholly inside it. (2) A `^` directly after `[` neither opens nor closes a run (`InlineExtensions.superscripts`), so `O(2^n)[^1]` has none and `x^2^[^1]` has `2`. (3) The first line of a footnote definition holds no superscript: the editor's cmark reads `[^note]: E=mc^2^` as a link reference definition, so the renderer skips runs on that line (corpus row `sup-footnote-definition-tail`). M2 is now killed by `sup-caret-footnote-closer` (opener-only mutation) and `sup-before-footnote` (closer rule removed), not only `sup-adjacent-footnotes`.
