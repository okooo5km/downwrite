---
type: spec
id: 2026-11-26-latex-math
intent: ./intent.md
status: approved
approved: 2026-11-26
---

# Spec: Typeset LaTeX math

## Summary

Inline math `$…$` is typeset in place on the text baseline, and display math (a `$$…$$` block or a ```` ```math ```` fence) is typeset as a centred block, while the caret is outside the formula; the LaTeX source shows while the caret is inside it, the rule `**bold**` and Mermaid blocks already follow. Print, PDF and HTML export carry the same formulas as inline vector SVG on the fixed light page. One recognition rule in `DownwriteCore` decides what is math for the editor and the export, and the text between the delimiters reaches the typesetter exactly as typed. LaTeX that cannot be typeset stays visible as source with a short note. Typesetting is SwiftMath (MIT, CoreText); the file on disk is never changed.

## Decisions for approval

Both approved as recommended on 2026-11-26: SwiftMath is vendored (D1) and the export is inline SVG (D2).

- **D1. How SwiftMath is brought in: vendored copy (recommended) or package dependency.** A probe of SwiftMath on 2026-11-26 (notes in the sessions' shared folder, `latex-math-swiftmath-research.md`) found that its public API can only draw into a view or an `NSImage`: the typesetter is internal, an image carries no ascent or descent (so a formula cannot be put on a text baseline), measuring needs an `NSView` on the main thread, and nothing exposes the glyph positions a vector export needs. The fixes that make off-main-thread use safe exist only on its `master` (125 commits past the last tag, 1.7.3, 2025-08-03). Its font bundle is 7.1 MB for twelve fonts, of which Downwrite needs one (Latin Modern Math, 0.8 MB).
  - **Recommended: vendor it.** A copy of SwiftMath at a pinned `master` commit lives in the repository as a local, macOS-only SwiftPM target with a short patch list (typesetter and display positions made public, an outline walker for the export, fonts trimmed to Latin Modern Math). Cost: about 0.8 MB in the app instead of 7.1 MB, vector export, baseline metrics, no network fetch at build. Price: upstream updates are a manual re-vendor against the patch list.
  - **Alternative: package dependency pinned to a `master` revision.** No copied source, but 7.1 MB of fonts, PNG export only (and the baseline of an inline PNG has to be recovered by a second, main-thread measurement through `MTMathUILabel`), and `build-app.sh` must copy SwiftMath's resource bundle or the app crashes on the first formula.
- **D2. Export format: inline SVG (recommended), which needs D1's vendored copy.** Glyph outlines as `<path>` data, 4 to 7 KB per formula in the probe (the same as a 3× PNG), sharp in print and at any zoom, allowed by the existing Content-Security-Policy with no script, and able to carry the baseline offset. With the package-dependency alternative the export is PNG `data:` URIs at 3×.

## Requirements

Recognition (all in `DownwriteCore`, tested on Linux)

- **R1 — Inline math.** `$…$` is inline math when all of these hold: the opening `$` is not preceded by a backslash, a `$`, or an ASCII letter or digit, and is not followed by whitespace or a `$`; the closing `$` is not preceded by whitespace or a backslash, and is not followed by a `$` or an ASCII letter or digit; there is at least one character between them, no line break, and no `$` that is not escaped as `\$`. The first closing `$` that qualifies ends the formula. `$5 and $10`, `costs $5 or $x^2$` (the price; `$x^2$` is still math), `US$5`, `\$x$`, `$ x$`, `$x $` and `$$` are not inline math. Only ASCII letters and digits block a delimiter, so a formula written against CJK text with no space, `设$x$为实数`, is math. (Refined during the build, 2026-11-26: the no-inner-dollar rule and ASCII-only neighbours.)
- **R2 — Inline display math.** `$$…$$` on one line with text before or after it on that line, or anywhere inside a list item, a quote or a table cell, is math typeset inline in display style (limits above and below, full-size fractions). The content is non-empty and has no line break.
- **R3 — Display block, dollars.** A `$$` block is a display block when it is top-level (not in a quote, a list item or a table), the opening `$$` starts its line (after at most three spaces), the closing `$$` ends its line (before optional spaces), the content is not blank, and there is no blank line between the two. Both forms count: `$$ x^2 $$` on one line of its own, and `$$` / lines / `$$`. It does not need blank lines around it. An opening `$$` with no closing `$$` before the next blank line is text.
- **R4 — Display block, fence.** A top-level fenced code block whose info string's first word is `math` (ASCII, any case) is a display block, and its content is the formula. `latex` and `tex` fences stay code. A `math` fence inside a quote or a list item stays a code block.
- **R5 — Where math is not.** Nothing is math inside a code span, a fenced or indented code block (other than R4's fence itself), an HTML block or inline HTML tag, a link destination or title, an autolink, or front matter. A backslash-escaped `\$` is never a delimiter.
- **R6 — Math is not Markdown.** The text between the delimiters is not parsed as Markdown: `$a_i b_i$`, `$a*b*c$` and `$x \\ y$` produce no emphasis and lose no backslash, and Markdown outside a formula cannot pair with a character inside one (`*a $x*y$ b*` is emphasis around a formula whose source is `x*y`). Math can sit inside emphasis, a heading, a link's text or a list item.
- **R7 — One rule.** The editor's analysis and the export decide what is math through one shared recogniser in `DownwriteCore`, and a test feeds one corpus (`Tests/Fixtures/math.md`) to both and requires the same formulas with the same sources.
- **R8 — Records.** `MarkdownAnalysis` gains a record per formula (kind: inline, inline display, block; the whole range including delimiters; the source range; the LaTeX source; lines) with lookups by line and by selection, as `codeBlocks` and `callouts` have. Display blocks are also `PreviewBlock`s of a new math kind.

Editor: inline (R1 and R2)

- **R9 — Typeset in place.** While the selection does not touch the formula (inclusive of both ends, the rule every marker follows), its source characters are hidden with the 0.1 pt clear font, never deleted, and the typeset formula is drawn in their place: on the baseline of the surrounding text, at the surrounding text's font size (a heading's size in a heading), in text style for `$…$` and display style for inline `$$…$$`, with the width it needs reserved so the text after it starts one normal gap later.
- **R10 — Reveal.** While the selection touches the formula, the source shows as it does today (monospaced, accent colour, delimiters included) and nothing is drawn over it. Moving the caret into or out of a formula restyles that formula's line or lines and nothing else.
- **R11 — Tall formulas.** A line that holds a formula taller than the line's text grows to fit it, the way a line with a larger font does, and shrinks back when the source is revealed. TeX's inline conventions are used (limits beside the operator in text style), so most inline formulas do not change the line height at all.
- **R12 — Wide formulas.** A formula wider than the text column is scaled down uniformly to the column width. It never draws outside the column and never overlaps other text.
- **R13 — Selection, find, copy, undo.** The text storage is unchanged, so find, copy, undo, word count and the contents sidebar see the source exactly as written. A selection that covers a formula reveals it (R10), so selected math is always visible source.

Editor: display blocks (R3 and R4)

- **R14 — Typeset block.** While the selection is outside the block, its source lines are collapsed (the Mermaid mechanism) and the formula is shown centred in the column in display style, at the body text size, with no border or background, in the page's text colour. Multi-line environments (`aligned`, `cases`, matrices) are laid out as SwiftMath lays them out.
- **R15 — Reveal with live preview.** While the selection is inside the block, the source lines show (the `math` fence as a code block, the `$$` lines monospaced in the accent colour) and the typeset formula stays under them, updating as the source changes.
- **R16 — Wide blocks.** A block wider than the column is scaled down uniformly to fit. It follows the column when the window, the sidebar or the scroller changes its width, like every other card.

Editor: both

- **R17 — Errors.** LaTeX that SwiftMath cannot typeset is never hidden.
  - Inline: the source stays visible as today, with a dotted underline in the theme's warning colour, and hovering it shows the note as a tooltip.
  - Block: the source lines stay visible (not collapsed) and the note is shown under them in the secondary text colour, where the formula would be.
  - The note is one sentence in Downwrite's own words, built in `DownwriteCore` from the kind of error and the offending piece of source, for example "Missing closing brace." or "Unknown command \foo.". It never shows an internal code or a stack of parser text. Fixing the source replaces the note with the formula on the next analysis.
  - Nothing a document contains can crash the app or hang it: malformed and adversarial sources (a corpus plus random mutations of valid formulas) all end as a formula or a note.
- **R18 — Colour and font.** A formula is drawn in the colour its source's text would have (body text colour; a link's colour inside a link). Switching theme, appearance, font or font size repaints every formula with the new values. The math font is Latin Modern Math regardless of the body font.
- **R19 — Typing stays still (DW-024).** Typing outside a formula typesets nothing and writes no attribute on any formula's characters. Every attribute value this feature adds compares by value. A formula is typeset once per distinct (source, style, size) and reused: editing one formula does not typeset the others, and a caret move never typesets.
- **R20 — Large documents.** Opening or restyling a document with many formulas costs no more than a fixed multiple of the same document with the formulas' sources as plain text; the plan fixes the ratio from measurement, with the mutation that makes it fail run first.
- **R21 — Source view, folds, overlays.** The Markdown source view (⌘/) shows plain monospaced text with no formula, no reserved width and no card. Lines hidden by a fold draw no formula and show no card, and come back when the fold opens. Table grids, Mermaid, image and HTML cards, the copy control on ordinary code blocks, callouts and external-change reload behave as before. A `math` fence shown as a formula has no copy control while collapsed and has one while its source shows.
- **R22 — VoiceOver.** A formula is read as its LaTeX source. A display block's card has the accessibility label "Math" followed by the source.

Export (Print, Export as PDF, Export as HTML)

- **R23 — Typeset.** Every formula the recogniser finds is exported typeset, in the page's text colour on the fixed light page: inline formulas on the text baseline at the surrounding text size, display blocks centred on a line of their own. The output depends on the document text alone, never on the theme, settings, folds, the source view or the editor.
- **R24 — Vector, self-contained, script-free.** A formula is inline SVG made of glyph outlines and rules (no font file, no `<text>`, no script, no external reference), drawn in `currentColor`, with `role="img"` and the LaTeX source as its accessible name. The page keeps the existing Content-Security-Policy unchanged. The SVG is built by the app from numbers only; the source reaches the page only as escaped text, and `HTMLSanitizer`'s adversarial and random-mutation tests stay green.
- **R25 — Source as typed.** The LaTeX handed to the typesetter in the export is character for character the source the editor's record has (R7). `DocumentHTMLTests.testMathIsShownAsTyped` is replaced by tests of this.
- **R26 — Errors in export.** A formula that cannot be typeset is exported as its source, delimiters included, in the monospaced code style, with no note. A formula never makes the export fail or wait: typesetting is bounded work done before the page is assembled.
- **R27 — Paper.** A display block is not split across printed pages where it fits on one, and a block wider than the page's text width is scaled down to it. `PrintRendererTests` read a real PDF and find the formula's ink where it should be.

Dependency and packaging

- **R28 — SwiftMath only.** No other new dependency. `DownwriteCore` does not import it and still builds and tests on Linux. `THIRD-PARTY-NOTICES.md` and `ThirdParty/` carry SwiftMath's MIT licence and the licence of every font file that ships (with D1 as recommended: Latin Modern Math, GUST Font License), `LicenseTests` asserts them, and `build-app.sh` bundles them into `Contents/Resources/Legal`.
- **R29 — The built app works.** `dist/Downwrite.app` typesets a formula on first use: the math font is found inside the app bundle (a missing font bundle is a crash in SwiftMath, so the real-app self-test covers it). The plan reports the size the feature adds to the app.

Does not change

- **R30** — The file on disk, the document's edited state, every construct that is not math, and prices and other dollar text (R1) behave as before. The two tests that pin today's math behaviour (`AnalyzerTests.testHighlightFootnoteMath`, `DocumentHTMLTests.testMathIsShownAsTyped`) are rewritten on purpose; no other existing test changes its expectation. One construct that is not math changes on purpose: `$$x$$` on a line directly above a `===` (or `---`) underline was a setext heading and is now a display block followed by a paragraph holding the underline (a rule for `---`), so a block is never also a heading (added at review, 2026-11-26).

## Out of scope

- Equation numbering and references (`\tag`, `\label`, `\ref`), user macros (`\newcommand`, `\def`), `mhchem`, and anything else SwiftMath does not typeset (as probed: `\middle`, `\cancel`, `\hspace`, `\href`; `array` to be re-tested in the plan). They show as an error note (R17). The README names the limits.
- `\(…\)` and `\[…\]` delimiters, GitHub's `` $`…`$ `` form, inline math that spans a line break, and `latex` / `tex` fences.
- Typesetting in the editor a formula on a line that holds right-to-left text (Arabic, Hebrew and the like): it stays visible source there, with no note, because a formula drawn in place cannot yet follow a right-to-left run (added at review, 2026-11-26). The export typesets it.
- Display blocks (the card) inside a list item or a quote: a one-line `$$…$$` there is typeset inline in display style (R2); a multi-line `$$` block or a `math` fence there stays source, styled as today.
- Math inside the editable table grid's cells in the editor (the grid has its own cell rendering): it shows as source there. The export typesets it.
- Typeset math in the contents sidebar and in heading ids (they use the source text, as today).
- A setting to turn math off, a choice of math font, a formula editor or symbol palette, copying a formula as an image or as MathML, and MathML in the export.
- A `FEATURE-LIST.md` row, owed once the feature ships in a tagged release.

## Design

Names are indicative; the plan fixes them.

### Interfaces

`DownwriteCore`:

- `MathSyntax` (new file): the one recogniser. Given text and its parsed block structure, it returns the formulas (`MathInfo`: `kind` of `.inline`, `.inlineDisplay` or `.block(fenced: Bool)`, `range`, `sourceRange`, `source`, `firstLine`, `lastLine`). Both `MarkdownAnalyzer` and `DocumentHTML.prepare` parse a text in which each formula's content has been made inert for cmark (the analyzer by a same-length substitution, so every offset stays in the document's coordinates; the export by a slot, as diagrams have), which is what makes R6 hold in both.
- `MarkdownAnalysis.math: [MathInfo]` with `mathIndex(touching:)` and `mathIndex(containingLine:)`; `PreviewBlock.Kind.math(source:)`. The existing `.math` flag stays the span flag; the delimiters and source become `Marker`s whose reveal range is the whole formula, so the existing reveal and "restyle only flipped lines" logic applies. No new `StyleFlags` bit is needed (the word is full).
- `MathError` (new): the kinds of failure and `note(for:source:)`, the sentence of R17. Pure and tested on Linux; the app maps SwiftMath's error codes onto the kinds.
- `DocumentHTML.Prepared.math: [MathSlot]` (source, display or inline) and `assemble(_:images:diagrams:math:)` taking one outcome per slot: SVG markup with width, height and depth below the baseline, or failure. `PrintStyle` gains the rules for `.math`, `.math-block` and `.math-error`.

`Sources/Downwrite`:

- `MathRenderer` (new): the only file that imports SwiftMath. Parse, typeset, measure (width, ascent, descent), draw into a `CGContext`, emit SVG, behind a cache keyed by source, style and size; safe off the main thread for the export.
- `MarkdownStyler`: for a hidden formula, a `MathMark` attribute (`isEqual`/`hash` by source, style, size, colour and scale) and a `.kern` on its first character, as the checkbox and callout label do; a paragraph-style adjustment or line-fragment hook for R11 (the plan decides which, with a `TypingStabilityTests` case).
- `DWLayoutManager`: a `drawMath` pass at the attributed character's x and baseline, with `mathRect(forCharacterAt:)` for tests.
- `Previews.swift` / `DiagramOverlay`: a natively drawn math card (no web view) through the existing collapse, reserve and reposition machinery.
- `DocumentOutputController`: a math stage between prepare and assemble, behind a seam like the image and diagram stages.

### Data

No stored data, no preference, no migration.

### Files and components involved

- New: `Sources/DownwriteCore/MathSyntax.swift`, `MathError.swift`; `Sources/Downwrite/MathRenderer.swift`, `SelfTestMath.swift`; `Tests/DownwriteCoreTests/MathSyntaxTests.swift`; `Tests/DownwriteTests/MathEditorTests.swift`, `MathRendererTests.swift`; `Tests/Fixtures/math.md`; with D1 as recommended, the vendored SwiftMath target and its patch list.
- Edited: `Package.swift`, `scripts/build-app.sh`, `MarkdownAnalyzer.swift`, `Analysis.swift`, `DocumentHTML.swift`, `DocumentRenderer.swift`, `DocumentAssemble.swift`, `PrintStyle.swift`, `MarkdownStyler.swift`, `DWLayoutManager.swift`, `Previews.swift`, `EditorView.swift` (coordinator, small), `DocumentOutput*.swift`, `THIRD-PARTY-NOTICES.md`, `ThirdParty/`, `README.md`, `Welcome.md`, `Tests/Fixtures/export-demo.md`, and the tests named in R27, R28 and R30 plus `StylerTests`, `DrawingTests`, `TypingStabilityTests`, `SourceViewTests`, `FoldTests`, `DocumentHTMLTests`, `HTMLSanitizerTests`.
- Shared with the sibling branches (native Mermaid, syntax highlighting, footnotes, sup/sub + ids + `[TOC]`, extension pack): `MarkdownAnalyzer.extensions`, `PreviewBlock.Kind`, `DocumentHTML.prepare`, `DocumentAssemble`, `Previews.swift`, the code-block path for a `math` fence. Edits there are kept to a few lines that call into the new files.

### Behaviour details

Answers to the intent's open questions: (1) R1, a stricter rule than today's (word boundaries added), no backtick form; (2) R2 and R3, the card for top-level blocks and inline display style elsewhere; (3) `math` only; (4) drawn over hidden source with reserved width, lines grow, wide formulas scale, a covering selection reveals; (5) the preview card with a native view, plain, scaled to fit; (6) inline SVG, given D1; (7) R17 and R26; (8) SwiftMath's coverage is the boundary and the README names the gaps; (9) R22; (10) no setting; (11) the coordinating session decides the merge order, and this change keeps shared edits small.

Recognition corpus (becomes `Tests/Fixtures/math.md` and `MathSyntaxTests`; the plan completes it):

| Input | Result |
| --- | --- |
| `Euler: $e^{i\pi}+1=0$.` | inline, source `e^{i\pi}+1=0` |
| `$a_i b_i$`, `$a*b*c$` | inline, no emphasis |
| `*a $x*y$ b*` | emphasis containing inline `x*y` |
| `$5 and $10`, `costs $5.`, `US$5 and 10$x` | text |
| `\$x$`, `$ x$`, `$x $`, `$$`, `$x` + line break + `y$` | text |
| `` `$x$` ``, a `$x$` line in a fenced or indented code block | code |
| `[$x$](u)` | link whose text is inline math |
| `[a](http://e.com/$x$)`, `<span title="$x$">` | not math |
| `# Heading $x^2$` | heading with inline math at the heading's size |
| `text $$x^2$$ text` | inline display |
| `- $$x^2$$`, `> $$x^2$$` | inline display |
| `$$` / `x^2` / `$$`, `$$ x^2 $$` alone on a line | display block |
| `para` / `$$` / `x` / `$$` / `para` (no blank lines) | paragraph, display block, paragraph |
| `$$` / `x` / blank / `y` / `$$` | text |
| `$$` / `x` (never closed) | text |
| ```` ```math ```` / `x^2` / ```` ``` ```` | display block |
| ```` ```Math ```` , ```` ```math title ```` | display block |
| ```` ```latex ````, ```` ```tex ```` | code block |
| `- ` item containing a `math` fence or a multi-line `$$` | code block / source (out of scope) |
| `$\frac{1}{$` | inline, error "Missing closing brace." |
| `$\foo$` | inline, error "Unknown command \foo." |

Other details.

- An empty formula record never exists: `$$ $$` and a `math` fence with a blank body are text and an ordinary code block.
- The caret can never rest inside hidden source: entering a formula with the arrow keys reveals it first (the existing reveal rule), exactly as for a link.
- Inline formulas use the text colour at the formula's first character, so a formula inside a link, a heading or a callout title takes that colour.
- While a display block's source is revealed and broken, the note sits where the formula would be (R15 and R17 are the same slot).

## Verification

- `DownwriteCore` on Linux: `MathSyntaxTests` (the corpus, offsets in UTF-16 with emoji and CJK around formulas, the editor/export parity of R7, 300 random documents compared against a simple reference recogniser), `MathError` notes, `DocumentHTMLTests` and `DocumentAssembleTests` (slots, outcomes, escaping, errors), `HTMLSanitizerTests` unchanged and green.
- macOS: `MathRendererTests` (metrics, cache, SVG well-formedness and bounds, the fuzz of R17), `MathEditorTests` and `StylerTests` (hide, reveal, reserved width, one-line restyle), `DrawingTests` (ink at the baseline, colour by nearest palette value, theme switch), `TypingStabilityTests` (R19), `SourceViewTests`, `FoldTests`, card layout problems empty, `PrintRendererTests` (R27), `LicenseTests`.
- Real app: `SelfTestMath.swift` in the e2e (formula drawn from the bundled font, reveal, error note, export contains SVG).
- `swift test` and `scripts/ci-local.sh --no-e2e` green before review; `scripts/linux-test.sh` for Core.
