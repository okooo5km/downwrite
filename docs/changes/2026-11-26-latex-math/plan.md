---
type: plan
id: 2026-11-26-latex-math
intent: ./intent.md
spec: ./spec.md
status: in-progress    # draft | approved | in-progress | done
approved: 2026-11-26
branch: claude/latex-math-309020
---

# Plan: Typeset LaTeX math

## Approach

One recogniser in `DownwriteCore`, `MathSyntax.parse(_:options:)`, decides what is math. It parses the text with cmark (through `TableTails`, as today), finds the formulas from the tree plus a line scan, replaces each formula's *content* with the same number of inert UTF-16 units, and parses again, until what it finds no longer changes (two parses for a document with math, one without). The masked text keeps every offset, so the analysis stays in the document's coordinates with no mapping, and cmark never sees Markdown inside a formula (R6). `MarkdownAnalyzer` walks the final tree and records `MathInfo`s. `DocumentHTML.prepare` takes the analyzer's own `analysis.math` records (it already runs the analyzer for heading ids) and swaps each formula for an unforgeable slot of the same block shape before its own parse, so the editor and the export agree by construction (R7) and the export typesets exactly the analyzer's sources (R25).

SwiftMath is vendored as a plain macOS-only target with four small patches: the font comes from Downwrite's resources, the typesetter is public, an outline walker reports every glyph and rule, and everything but Latin Modern Math is removed. `MathRenderer` is the only file that imports it. In the editor an inline formula is the checkbox and callout pattern again: the whole formula is one marker that hides with the 0.1 pt clear font, and its first character carries a `MathMark` plus a `.kern` that reserves its width. `DWLayoutManager` draws the typeset display at that character's baseline, and a layout-manager delegate method grows the line fragment when the formula is taller than the line. A display block is a `PreviewBlock` of a new `.math` kind, so the existing collapse and reserve rules apply, and a new `MathOverlay` draws it natively (no web view). The export is inline SVG that `DownwriteCore` writes from numbers the app hands it (path data and metrics), so the markup and its escaping are tested on Linux.

I chose mask-and-reparse over a pre-parse scanner because only a parse can say what is a code span, an HTML block, a link destination or a lazy continuation (R5), and over parsing math out of the tree afterwards (today's regexes) because cmark has already turned `a_i b_i` into emphasis by then (R6). I chose a separate `MathOverlay` over a new `DiagramView.Mode` because the sibling mermaid-native branch is rewriting `DiagramView`/`DiagramOverlay`, and because a math card renders synchronously while those cards are built around async web views. `TableOverlay` is the precedent for a second overlay.

## Decisions for approval

All four approved as recommended on 2026-11-26 (Latin Modern Math ships; the LPPL text is fetched and committed; the three readings stand; R17 is as deep as the limits and the fuzz). For the record: details are in *Risks and open points* and *Notes on the spec*.

1. **Font licence.** Latin Modern Math ships under the GUST Font License (LPPL 1.3c based), which the FSF lists as free but not GPL-compatible, and CLAUDE.md says "permissive licences only". Recommended: ship it, unmodified, as a separate data file with its licence text (aggregation, the way TeX distributions and GPL apps carry it); it is SwiftMath's default font and the one its math tables are tuned for. The alternative is an OFL font from SwiftMath's set (XITS), which is in the same position towards the GPL and looks less like TeX.
2. **One download.** The GUST licence refers to the LPPL 1.3c text, which SwiftMath does not carry. Recommended: fetch `lppl-1-3c.txt` from latex-project.org at step 1 and commit it under `ThirdParty/` (about 19 KB, plain text). Without a yes, the notices cite its URL instead.
3. **Three readings of the spec** (Notes on the spec): math inside an image's alt text is not math; the export replaces a document's own U+E003/U+E004 with U+FFFD so a formula slot cannot be forged; `\\$x$` is not math (R1 read literally). Recommended: accept all three.
4. **"Never crashes" (R17) is as deep as the limits and the fuzz.** A Swift trap inside SwiftMath cannot be caught in-process; the nesting and length caps (D8) and a 2,000-case fuzz are the guard, and a trap found later becomes a patch with a test. Recommended: accept.

Linux: `scripts/linux-test.sh` cannot run on this Mac (no Docker installed, checked 2026-11-26). Core code is written against the Foundation subset CLAUDE.md names and reviewed for it, the vendored target is declared only inside `#if os(macOS)`, and `review.md` records the Linux run as not done, for CI on the merged branch to cover.

## Probes (2026-11-26)

All under `/private/tmp/claude-501/-Users-5km-Dev-Apple-downwrite--claude-worktrees-latex-math-309020/28225d96-3eae-4b39-bdba-01e7a6504c76/scratchpad/`. Toolchain: Apple Swift 6.4.2, macOS 27.2 SDK, Apple Silicon, release builds. Timings are thread CPU time.

- **`vendor-probe/`**: the trimmed, patched copy (`Vendor/SwiftMath/Sources`, from upstream `master` `dc079d8`) as a plain target in a tools-6.0 package with `swiftLanguageModes: [.v5]`, plus executables `probe` and `patho`. **Builds with 0 warnings and 0 errors.** 22 files, 10,738 lines, 461 KB of source (the outline walker is 108 lines). Stripped, an executable that is nearly all SwiftMath is 622 KB. Font plus math table: 733,736 + 65,067 bytes. Measured: first font load 5 ms; 1,000 distinct mixed formulas take 9 ms to parse and 282 ms to parse and typeset (0.28 ms each); 1,000 `x_{i}^2` take 61 ms; 800 concurrent typeset-and-outline calls at 9 sizes fail 0 times. With `MTLayoutConventions.tex`, `\sum_{i=1}^{n} x_i^2` at 17 pt is 63 × (18.4 + 10.2) pt in text style and 44 × (24.9 + 18.6) in display style. The outline walker, filled back through CoreGraphics, matches `draw(_:)` within 5 % ink at 0 to 1 px offset for 13 of 14 samples (inspected: `out/quad-draw-vs-outline.png`). The 14th, `\xrightarrow`, overdraws because the probe's sink ignores clips (D3). Pathological inputs: `\sqrt{` nested 50 deep takes 13 ms, 200 deep 106 ms, 1,000 deep **9.1 s**; `\frac{1}{` nested 500 deep takes 187 ms; 4,000 characters of `a_i+` take 22 ms; a 100×100 matrix takes 84 ms (D8).
- Coverage, re-tested: `\begin{array}` **still fails** (code 8, "Unknown environment array"). Also failing: `\tag`, `\label`, `\middle`, `\cancel`, `\hspace`, `\href`, `\ce`, `\newcommand` (code 2). These work: `matrix`, `smallmatrix`, `gathered`, `align*`, `split`, `cases`, `aligned`, `\operatorname*`, `\mathscr`, `\iint`, `\overset`, `\underbrace`, `\boxed`, `\xrightarrow`, `\overbrace`, `\sqrt[3]`, `\color`, and `\text{中文}` (fallback font). The parser is lenient with `x^`, `\frac`, `_`, `^^` and `\\`. All 14 error codes and their messages are listed (D7).
- **`tk1-probe/`** (AppKit, TextKit 1, contiguous layout): a hidden 24-character formula with kern = W − w(first char, real font) − w(rest, 0.1 pt font) advances **exactly** W (63.300). Without the second term it drifts 1.19 pt (about 0.05 pt per character). The `shouldSetLineFragmentRect` delegate grew the line from 38 to 44.2 pt and moved the lines below. Typing on another line re-ran it for that line only, and the grown line kept its height. A formula wider than the rest of the line wraps as a unit to the next line.
- **`cmark-probe/`** (swift-markdown 0.9): with content masked, `*$x$*`, `**$a$**b`, `_$x$_` and `foo*$x$*bar` parse exactly as unmasked. `*a $x*y$ b*` becomes emphasis around the formula, and `[a $x]$ b](u)` becomes a link (R6). `# ` lines end a pipe-led and a pipeless table. `para`/`# `/inert/`# `/`para` gives paragraph, heading, paragraph, heading, paragraph, and `---` after it gives a rule. A `$$` line lazily continues a quote or a list item, and an HTML block swallows it. An inert content line that keeps four leading spaces becomes indented code (so whole lines are masked, D1). `$`+slot+`$` stays inside one `Text` node next to `**`, links, `_`, `~~`, code spans, inline HTML and `\`.
- Not probed: Linux (no Docker on this Mac); `CGPath.intersection` for clips (API exists since macOS 13); WebKit printing of the SVG (the earlier Mirror-walker SVGs were checked with `qlmanage`); NSTextView's `.toolTip` attribute.

## Decisions

- **D1 · Recognition (`MathSyntax`, Core, new file).** Input: the text with front matter already blanked (`maskFrontMatter`). The scans read the original text. The structure always comes from the latest parse.
  1. *Display `$$` candidates* (a pure line scan). An opener is a line that starts, after at most three spaces, with `$$` and has no unescaped `$$` later on the line except at its end. If the trimmed line also ends with an unescaped `$$` and the content between is not blank, it is a one-line block. Otherwise its closer is the first later line whose trimmed content ends with `$$` not preceded by `\`, with no blank line in between and content that is not blank. A candidate is **accepted** if its opener line lies in a `Paragraph` or `Heading` whose parent is `Document` in the current parse, and it does not start inside an earlier accepted block. This excludes quotes and lists, lazy continuations, HTML and code blocks (R3, R5).
  2. *Fences*: a top-level `CodeBlock` whose info string's first word is `math` (ASCII, any case) and whose code is not blank (R4). It needs no masking. `MathInfo.source` is cmark's `code` minus one final line break, and the block keeps its `CodeBlockInfo`.
  3. *Inline*: every `Paragraph`, `Heading` and table `Cell`, at any depth, outside accepted blocks. The container's units are read with **protected** ranges masked as `extensions` does today: code spans, inline HTML, autolinks, link and image tails `](…)` and titles, **whole images** (see Notes), and symbol links. The scan applies R1 and R2 literally on UTF-16 units. At a `$`, `$$` is tried first: inline display needs non-blank content, no line break, and the first `$$` not preceded by `\`. Otherwise R1: the scalar before the opener is not `\`, `$`, a letter or a digit (`Unicode.Scalar.Properties`, identical on Linux), and the scalar after is not whitespace or `$`; the first qualifying closer ends the formula. A formula that touches a protected unit is dropped and the scan resumes after its opener.
  4. *Mask*: inline content becomes U+E005 (not whitespace, not punctuation, not special to cmark, outside the export's E000–E004). The delimiters stay `$`, so emphasis flanking is unchanged (probed). A block's opener and closer lines become `# ` plus inert units, and its content lines are inert **entirely**, leading spaces included. The pseudo-headings end the paragraph before and after (no blank lines needed, R3), and a `---` after the block is a rule, not a setext underline.
  5. *Fixpoint*: parse, find (1 to 3), compare with the previous set, mask, parse again. Stop when the set repeats. A document without `$` takes one parse; a typical document with math takes two. After `maxPasses` (4) the result is the last parse, with formulas found in both of the last two sets. This covers a block whose content opened a fence in the first parse and hid the inline formulas after it.

  `MathSyntax.Parsed` carries `tails: TableTails.Parsed` (document, parsed text, inserted lines), `formulas: [MathInfo]` and `passes`. Each pass goes through `TableTails.parse`, and its `original(_:)` mapping moves from `Builder` into `TableTails.Parsed` (a pure move). The Builder's `parsedSrc` must become `SourceText(parsed text)` whenever anything was masked: U+E005 is one UTF-16 unit but three UTF-8 bytes, and cmark reports UTF-8 columns.
- **D2 · Records and analyzer.** `MathInfo` (new, in `MathSyntax.swift`) has `kind` (`.inline`, `.inlineDisplay`, `.block(fenced:)`), `range` (delimiters included; for a block, start of its first line to end of its last line's content), `sourceRange`, `source`, `firstLine` and `lastLine`. `MarkdownAnalysis.math`, with `mathIndex(touching:)` and `mathIndex(containingLine:)` (binary searches like `calloutIndex`), and `math(onLine:)` for the styler. `PreviewBlock.Kind.math(source:)` (reveal is the block's `range`), added to `previewBlocks`. The Builder's walk skips top-level nodes that start on a block's line. Each inline formula gets a `.math` span and **one** `Marker` over the whole range with `reveal` = the whole range and `flags: .math`. No new `StyleFlags` bit: a hidden run with `.math` is the formula. Formulas on table lines get the always-revealed range (as table markers do today), and `cellMode` adds only the span, so grid cells show source (out of scope). `$$` block lines stay `LineKind.body` with a `.math` span: no new `LineKind`, so no exhaustive switch elsewhere changes. `extensions(in:protected:)` loses the two math regexes and adds formula ranges to `protected`. `withPlainTitles` skips `.math` markers, so the TOC and the export title keep the source (out of scope as specified).
- **D3 · Vendoring.** `Vendor/SwiftMath/` holds `LICENSE`, `UPSTREAM` (`https://github.com/mgriebling/SwiftMath.git`, `dc079d84dfdc2f782a124c1506d025ed15967f4e`, 2026-11-25), `PATCHES.md` and `Sources/`. `Package.swift` declares `.target(name: "SwiftMath", path: "Vendor/SwiftMath/Sources")` inside the existing `#if os(macOS)` block, and `Downwrite` depends on it. On Linux the target is never declared, and `Vendor/` is outside `Sources/`, so nothing there is compiled (to verify in step 1). I chose a plain target over a local package so that nothing is resolved on Linux and the language mode is inherited. The patches, in the order of `PATCHES.md`:
  - **P1 · font lookup**: `MTFont.fontFile: (name, ext) -> URL?` replaces `Bundle.module`. `MTFont.init?(fontWithName:size:)` is failable, and `MTFontManager.font(withName:size:)` returns nil instead of force-unwrapping.
  - **P2 · visibility**: `public class MTTypesetter`; `public static createLineForMathList(_:font:style:maxWidth:)`; `MTDisplay.textColor` and its overrides are public; `MTRadicalDisplay._radicalGlyph`/`_radicalShift` change from private to internal.
  - **P3 · outline**: the new file `MTDisplay+Outline.swift` adds `MTOutlineSink` (glyphs with font and transform, line, frame, push/pop clip, unknown) and `MTDisplay.outline(into:transform:)`, mirroring every `draw(_:)` (all 12 display classes, as in the probe).
  - **P4 · trim**: removed `MathBundle/` (the v2 font API with its own `Bundle.module`), `MTMathUILabel`, `MTLabel`, `MTMathImage`, `mathFonts.bundle`, upstream tests and docs, and `MTFontManager`'s accessors for fonts that no longer ship.

  `latinmodern-math.otf` and `.plist` go to `Sources/Downwrite/Resources/` and are found through `AppResources.url`. `build-app.sh` already copies that folder flat into `Contents/Resources`, so **`build-app.sh` needs no change** (the spec listed it as indicative). Licences: `ThirdParty/SwiftMath-LICENSE.txt` (MIT, © 2023 Computer Inspirations), `ThirdParty/iosMath-LICENSE.txt` (MIT, © 2013 MathChat; covers the math-table plist), `ThirdParty/LatinModernMath-GUST-FONT-LICENSE.txt` (and the LPPL 1.3c text it refers to; Risks). Each gets a row in `THIRD-PARTY-NOTICES.md`, and `LicenseTests` asserts all three. A re-vendor is: fresh clone, reapply P1 to P4, run `MathRendererTests`.
- **D4 · `MathRenderer` (app, the only `import SwiftMath`).** `configure()` runs once lazily: it sets `MTFont.fontFile = AppResources.url` and `MTLayoutConventions.current = .tex` (R11). `typeset(source, display:, size:) -> MathLayout` is nonisolated and thread-safe (probe). It checks `MathLimits` first (D8), then `MTMathListBuilder.build` and the typesetter. `MathLayout` (final class) holds width, ascent and descent, the display or a `MathFailure` (kind plus detail), `draw(in:baseline:scale:color:)`, which sets `textColor` only when it differs because the CTLine setter rebuilds the line and crashes on nil, and `drawing()`, which builds the export's `DocumentHTML.MathDrawing`. Clips are applied with `CGPath.intersection`, so there are no `clipPath` ids. `@MainActor MathCache` (the editor's) is keyed by `(source, display, size)`. It also caches the two kern widths and exposes `typesetCount` for tests. It is bounded: when it holds over 2 × the document's formulas + 512 entries, it drops those the last full restyle did not touch.
- **D5 · Inline drawing.** In `MarkdownStyler`, a new extension in `MarkdownStyler+Math.swift` does the work. `applyLine` gets two calls: `mathRuns(_:)` at the top, which removes `.hidden`/`.marker` from the runs of a broken formula so it styles as revealed source, and `applyInlineMath(...)` after the checkbox and callout block. The latter puts a `MathMark` (`.dwMath`) on the hidden formula's first character, with source, style, size, colour, scale and the `MathLayout`; `isEqual`/`hash` compare everything but the layout. That character gets the line's real font and `.kern` = W·s − w(first) − w(rest in 0.1 pt). The colour is `runAttributes` of the first character's flags without `.hidden`, `.marker` and `.math`, so a link, a callout title or an H6 colours its formula (R18). The scale is s = min(1, available/W), where available = `PreviewState.mathColumn` (container width − 2 × padding, set by the coordinator) − indents (R12). The coordinator restyles the lines whose formulas are wider than the smaller of the old and new column when `EditorTextView.setFrameSize` changes the **width** (a height change while typing does nothing). `DWLayoutManager+Math.swift` adds `drawMath(in:origin:)`, called from `drawCustomBackgrounds` (glyphs above it are clear), and `mathRect(forCharacterAt:)`. It draws under a flipped CTM (`scaleBy(s, -s)`, identity text matrix). Line growth (R11): `EditorMath.swift` (a coordinator extension) implements `layoutManager(_:shouldSetLineFragmentRect:lineFragmentUsedRect:baselineOffset:in:forGlyphRange:)`. The coordinator is already the delegate and implements only two other methods. It enumerates `.dwMath` in the fragment and grows rect and used rect above (baseline offset too) and below by the shortfall against the used rect, which leaves paragraph spacing alone (probed). I rejected a paragraph-style minimum line height (it applies to the whole paragraph) and a `.baselineOffset` trick (it moves the glyph and covers only one side). Smaller edits: `runAttributes` keeps the accent colour for a revealed `.math` marker; `firstVisibleCharacter` counts a drawn formula as visible, so a heading that starts with one keeps its chevron to the left; `LineLook` and `runAttributes` lose `private`.
- **D6 · Display card.** `MathOverlay.swift` (new) is shaped like `DiagramOverlay`: one `MathCardView` per math `PreviewBlock`, keyed by first line. The card is a plain `NSView` with `hitTest` → nil, accessibility role image and label `"Math " + source` (R22). It is synchronous: `sync` typesets at body size, centres the result at scale min(1, column/W) in `palette.text`, and reserves height × scale + 14 (the other cards' rule). A broken block shows the R17 note in `secondaryText`, with the note's height reserved. It also has `reposition` (the card sits under the last line's used rect, as `DiagramOverlay` places its cards), `setHiddenLines`, `setPalette` and `layoutProblems`. When the width changes, `reposition` recomputes the scale and reports changed reservations through `onReservedHeightsChanged` (R16). Collapse is the existing rule, because math blocks are `previewBlocks`. While the caret is inside, the source shows and the card stays under it, updating on each edit (R15, as Mermaid works today). `collapsedBlocks` drops broken math blocks (`mathBlockStaysOpen`, synchronous through the cache), so their source never collapses (R17). The copy control needs a tall line with `.dwBlockBackground`, so a collapsed `math` fence has none and a revealed one has one (R21, no change). `Previews.swift` gets two lines: `sync` filters out `.math` blocks, and `start()` gets `case .math: return`, because the switch is exhaustive.
- **D7 · Errors (`MathError.swift`, Core).** `MathError.Kind` covers SwiftMath's 14 codes plus three of Downwrite's own. `MathError.note(kind:detail:)` writes the sentence; `detail` is the offending piece, which the app parses from SwiftMath's fixed messages (pinned by the vendoring). The sentences, final wording fixed in step 6 with one test per code:

  | Code | Sentence |
  | --- | --- |
  | 1 `mismatchBraces` | "Missing closing brace." or "A closing brace has no opening brace." |
  | 2 `invalidCommand` | "Unknown command \foo." (also `\operatorname` without a name and `\not\x`) |
  | 3 `characterNotFound` | "Missing ]." / "Missing {." |
  | 4 `missingDelimiter` | "\left needs a delimiter after it." |
  | 5 `invalidDelimiter` | "x cannot follow \left." |
  | 6 `missingRight` | "\left has no matching \right." |
  | 7 `missingLeft` | "\right has no matching \left." |
  | 8 `invalidEnv` | "Unknown environment array." / "\end{b} does not close \begin{a}." |
  | 9 `missingEnv` | "& and \\ only work inside an environment such as aligned." |
  | 10 `missingBegin` | "\end has no matching \begin." |
  | 11 `missingEnd` | "\begin has no matching \end." |
  | 12 `invalidNumColumns` | "This environment has the wrong number of columns." |
  | 13 `internalError` | "This formula could not be typeset." |
  | 14 `invalidLimits` | "\limits only works after an operator such as \sum." |
  | own `tooLong` | over 4,096 units |
  | own `tooDeep` | nesting over 32 |
  | own `fontMissing` | the math font was not found |

  Inline errors: the source shows with `.underlineStyle` = `patternDot | single`, `.underlineColor` = `palette.calloutColor(.warning)` (the theme's warning colour, derived, no `Palette` field) and `.toolTip` = the note. `.toolTip` on a TextKit 1 `NSTextView` is not probed: step 6 tests it through `NSTextViewDelegate.textView(_:willDisplayToolTip:forCharacterAt:)`, and if the attribute alone shows nothing the coordinator returns the note from that delegate method instead (the attribute stays as the carrier).
- **D8 · Bounded work.** `MathLimits.check(source)` (Core, pure) runs before SwiftMath: at most 4,096 UTF-16 units, and at most 32 levels of `{`, `\left` and `\begin` nesting. The probe put `\sqrt` at 32 levels under 10 ms and 1,000 levels at 9.1 s. In the export, typesetting stops after a total of 500,000 source units, and the rest fall back to source (R26). The cap is deterministic, so the output still depends on the text alone. The work runs before `assemble` in a detached task, with `concurrentPerform` across formulas (results are identical in any order). In the editor every formula is typeset synchronously on a cache miss. On open, more than 16 misses go through `concurrentPerform` (thread-safe per the probe), and `MathRenderer.parallelism = 1` is the seam that makes the R20 test count all of the work on the calling thread.
- **D9 · Export.**
  - *`prepare`:* `analysis.math` is mapped back to front onto the text, and the result is then cut and protected as today. This is **before** the front-matter cut, using the same cut offset (every formula lies after it), and before `protectFootnoteDefinitions`, which then never sees formula content.
  - *Slots:* an inline formula becomes `$` + U+E003 + `n` + U+E004 + `$` (kept `$` = the analyzer's flanking). A block's lines become one line `# ` + U+E003 + `n` + U+E004 (the analyzer's pseudo-heading shape). The document's own U+E003/U+E004 become U+FFFD in the export markdown only (Notes). `DocumentRenderer`'s `isSentinel` widens to E000–E004.
  - *`DocumentRenderer`:* `init(headingIDs:source:math:)`. `textRun` splits on slots before escaping and linkifying, and a bare URL that runs into a slot is not linked, as in the editor. Each slot becomes the renderer-written `U+E000 M<n> U+E001`, like diagrams. A level-1 heading whose only text is a slot is the block: it uses no heading id and does not start a keep-with-next run. `plainText(of:)` counts a slot as its source.
  - *`Prepared.math`:* `[MathSlot]` (`source`, `display`, `block`, `typed` = the whole range as written).
  - *`assemble`:* `assemble(_:images:diagrams:math: = [])`; `fillSlots` handles the `M` prefix. `MathDrawing` holds width, ascent and descent in em (typeset at 20 pt) and paths. Every path's `d` must match `^[MLQCZ0-9 .\-]*$`, and an optional fill must be `#rrggbb`; anything else is dropped, so the app cannot inject markup.
  - *Markup:* inline is `<svg class="math" xmlns=… role="img" aria-label="ESCAPED" width="Wem" height="Hem" viewBox="0 0 w h" style="vertical-align:-Dem"><g fill="currentColor" transform="matrix(1 0 0 -1 0 A)">…</g></svg>`. A block is the same inside `<div class="math-block">`. A failure, or a missing outcome, is `<code class="math-error">typed</code>` or `<pre class="math-error"><code>typed</code></pre>` with no note (R26). So the Fixture P assertion `html.contains("$x^2$")` still holds without outcomes (to check in step 7).
  - *Glyph dedupe:* none (4 to 10 KB per formula, so a 1,000-formula page is about 6 MB; dedupe with `<use>` is a possible follow-up).
  - *`PrintStyle`:* `svg.math{max-width:100%;height:auto}`, `.math-block{text-align:center;margin:0 0 .8em;break-inside:avoid;page-break-inside:avoid}`, `.math-error` like code (R27).
  - *App:* `DocumentOutputController` gets a seam, `typesetMath: @Sendable ([MathSlot]) -> [MathOutcome]` (default `MathRenderer.exportOutcomes`), and one detached call between diagrams and assemble. The CSP is unchanged.
- **D10 · One corpus.** `Tests/Fixtures/math.md` has one `## <id> <expect>` heading per row, for example `inline "e^{i\pi}+1=0"`, `text`, `block "x^2"`, `fence "x^2"`, `inline-display "x^2"`, `code` or `error inline "Missing closing brace."`. It holds the spec's whole table plus these rows: `$x$$y$`, `\\$x$`, `$a$b`, CJK and emoji on both sides, a CRLF document built in the test, `foo*$x$*bar`, `==a $x$ b==`, `[^1] $x$`, a URL followed by `/$x$`, a formula inside a callout title and inside a link, `$$`/`x`/`$$` then `---`, a setext underline after a block, a block directly under a table row and under a list item (text), a block whose content line starts with ```` ``` ````, `-` or four spaces followed by `$x$`, `$$x^2$$ text` (inline display), `| $a\|b$ |`, a formula inside image alt (text), a math fence in a quote (code), and `$$ $$` (text). Front matter and an unclosed fence at the end are literals in the tests. `MathSyntaxTests` (Core), `MathFixture.swift` (the app tests' parser, like `CalloutFixture`) and `SelfTestMath.swift` all read the file.

## Files that change

Core (Linux-testable):

- `Sources/DownwriteCore/MathSyntax.swift` (new): `MathSyntax`, `MathInfo`, the `MarkdownAnalysis` lookups and `MathLimits`. `Sources/DownwriteCore/MathError.swift` (new). `Sources/DownwriteCore/MathExport.swift` (new): `MathSlot`, `MathOutcome`, `MathDrawing`, the slot encoder and the SVG writer.
- `Analysis.swift`: one case in `Kind`, one stored property, three lines in `previewBlocks`.
- `MarkdownAnalyzer.swift`: `run()`, the top-level walk loop, `extensions`, `withPlainTitles`, `finish()` and `analyzeTableCell` (about 40 lines in six places).
- `TableTails.swift`: `original(_:)` moves in.
- `DocumentHTML.swift`: about 6 lines in `prepare`.
- `DocumentRenderer.swift`: about 12 lines.
- `DocumentAssemble.swift`: the `math:` parameter and the `M` slot branch.
- `PrintStyle.swift`: three rules.

App (macOS):

- `Vendor/SwiftMath/**` (new; D3). `Package.swift` (+2 lines).
- `Sources/Downwrite/Resources/latinmodern-math.otf` and `.plist` (new).
- `MathRenderer.swift`, `MathMark.swift` (the `.dwMath` key and `MathMark`), `MarkdownStyler+Math.swift`, `DWLayoutManager+Math.swift`, `MathOverlay.swift`, `EditorMath.swift` (delegate, `syncMath`, column change, `mathBlockStaysOpen`), `SelfTestMath.swift` (all new).
- `MarkdownStyler.swift` (about 6 lines plus the `PreviewState.mathColumn` field). `DWLayoutManager.swift` (1 line).
- `EditorView.swift`: about 8 one-line hooks: the overlay property and its creation, `syncMath()` in `reanalyze`, the `combinedHeights` merge, the `collapsedBlocks` filter, `reposition` in `scheduleReposition`, `setPalette` in `refreshPalette`.
- `EditorFolding.swift`, `EditorTextView.swift` (1 line each). `Previews.swift` (2 lines). `DocumentOutput.swift` (3 lines). `SelfTest.swift` (the hook and the `--selftest-math=` argument).

Build, docs, tests:

- `scripts/ci-local.sh` and `.github/workflows/ci.yml` (the self-test argument). `THIRD-PARTY-NOTICES.md` and `ThirdParty/` (three files).
- `README.md` (feature note plus the gaps: `array`, `\tag`/`\label`/`\ref`, `\newcommand`/`\def`, `\middle`, `\cancel`, `\hspace`, `\href`, `\ce`; the "styled, not typeset" limitation removed). `Sources/Downwrite/Resources/Welcome.md` (line 59). `CLAUDE.md` (one Architecture bullet plus the UTF-8-column gotcha of D1).
- `Tests/Fixtures/math.md` (new). `Tests/Fixtures/export-demo.md` (rows appended; existing lines kept).
- New tests: `MathSyntaxTests`, `MathErrorTests`, `MathExportTests` (Core); `MathRendererTests`, `MathEditorTests`, `MathOverlayTests`, `MathFixture.swift` (app).
- Additions to existing tests: `AnalyzerTests` (`testHighlightFootnoteMath` rewritten per R30), `DocumentHTMLTests` (`testMathIsShownAsTyped` replaced per R25), `DocumentAssembleTests`, `PrintStyleTests`, `LicenseTests`, `StylerTests`, `DrawingTests`, `TypingStabilityTests`, `SourceViewTests`, `FoldTests`, `PrintRendererTests`, `DocumentOutputTests`.

Not changed on purpose: `HTMLSanitizer.swift` (its tests stay green, R24), `HTMLSupport.contentSecurityPolicy`, `Palette`/`Themes`, `Callouts.swift`, `FenceEditing`, `TableGrid`/`TableOverlay`, `Mermaid.swift`, `build-app.sh`, `FEATURE-LIST.md` (owed after a tag).

## Order of work

Each step is one commit, tests first, and ends with `swift build` plus the named tests green (macOS test runs under the UI lock; see Proof). Steps 2, 3 and 7 would also end with `scripts/linux-test.sh`; with no Docker here they end with a read-through for Darwin-only Foundation use instead (no `as NSString`, no lossy `String(data:)` reliance). Run `caffeinate -u -t 2; caffeinate -d &` before macOS runs. Each step can be handed to an implementing agent on its own.

- [x] 1. **Vendor and renderer smoke.** Copy upstream `dc079d8`, apply P1 to P4 (the scratchpad copy is a reference), add `PATCHES.md`/`UPSTREAM`, the font, the licences and the notices rows, and the target in `Package.swift`. Add `MathRenderer` with `configure`, `typeset`, `MathLayout` metrics and `draw`. `MathRendererTests`: the font is found through `AppResources`; the quadratic formula's metrics at 20 pt match the probe within 0.5 pt; the `.tex` text-style sum is shorter than the display-style one; `\frac{1}{` gives code 1 and `\foo` gives code 2 with detail `\foo`; 100 concurrent typesets succeed. `LicenseTests` for the three files. Exit: `swift build`; `swift test --filter "MathRendererTests|LicenseTests"`; report the `dist/Downwrite.app` size delta from `scripts/build-app.sh` (R29; expected about 1.4 MB).
  Departures (step 1): upstream's default branch is `main`, not `master` (the commit is the one named; `UPSTREAM` records it). The probe copy had only half of P1 and none of P4's `MTFontManager` trim; both were finished here (`init?(fontWithName:size:)`, `font(withName:size:)` returns nil, the eleven accessors removed), and `PATCHES.md` lists every hunk of `diff -ru` against upstream. Until step 2 and step 6, `MathFailure.Kind` is an app enum (`.parse(code:)`, `.fontMissing`) and `detail` is parsed only for code 2; the `MathLimits` call is a marked hook in `typeset`. `MathCache` has the key, `typesetCount` and `count`; the kern widths and the bound come with step 4, `drawing()` with step 8. Two tests beyond the list: `draw` inks only the layout's box (fraction bar through `NSBezierPath`, which needs the current `NSGraphicsContext`), and the cache typesets each key once.
  Size (R29), measured with `scripts/build-app.sh` on this commit and on its parent (built from `git archive` in the scratchpad): `dist/Downwrite.app` 10,868 KB → 12,484 KB (`du -sk`, +1,616 KB); the release binary 5,515,536 → 6,335,920 bytes (+820 KB); the font files 733,736 + 65,067 bytes; the licence texts about 22 KB.
- [x] 2. **Core recognition.** Write `math.md` and `MathSyntaxTests` first (failing), then `MathSyntax`, `MathInfo` and `MathLimits`, not yet wired. Tests:
  - the corpus;
  - UTF-16 offsets with emoji and CJK;
  - `passes`: 1 without `$`, 2 typical, ≤ 4 always;
  - a 300-document oracle: random lines from a pool (text with `$`, `\$`, digits, letters, spaces, `*`, `_`, backticks, `$$` lines, blank lines and fences, but no lists, quotes or HTML) compared with a naive reference recogniser written in the test from R1 to R5;
  - the invariant that no final formula overlaps a protected range of the final parse;
  - `MathLimits`.
  Exit: `swift test --filter MathSyntaxTests`; Linux.
  Departures (step 2): `TableTails.Parsed.original(_:parsed:source:)` moved in here rather than in step 3, because `MathSyntax` maps cmark positions with it (the analyzer calls the same function). Readings of the corpus, each a row in `math.md`: a letter is Unicode category L and a digit Nd, so `中$x$文` is text and `中文 $x$ 中文` is math (**superseded** by the R1 refinement after step 3: only ASCII letters and digits block a delimiter, so `中$x$文`, `设$x$为实数`, `，$x$。` and `é$x$` are math; `MathSyntax.isASCIILetterOrDigit`, rows `cjk-touching`, `cjk-sentence`, `fullwidth-punctuation`, `accented-letter-touching`); a `$$` block directly under a table row is a **block**, not text as D10 listed, because `TableTails` ends the table at its last row and the `$$` line is then a top-level paragraph; an unclosed `math` fence at the end of a document is a block, as an unclosed Mermaid fence is a diagram; inside a table cell `\|` in a formula's source becomes `|` (GFM's table syntax makes the author escape the pipe, GitHub typesets `a|b`), so for cell formulas `source` and the text of `sourceRange` differ. `MathLimits.check` tests the length before the depth, so `\sqrt{` × 1,000 (6,000 units) is `.tooLong`; step 6's M11 case needs a source under 4,096 units (500 levels is `.tooDeep`). The whole fixture as one document takes 4 parses, not 3: the block whose content opens a fence hides `block-then-indented` in the first parse, whose `    $x$` line is a paragraph line in the second and indented code in the third. The `MathLimits` hook in `MathRenderer.typeset` is wired, with `MathFailure.Kind.tooLong`/`.tooDeep` and one `MathRendererTests` case. Mutations: M1 fails `testMathIsNotMarkdown` (and the oracle and three corpus rows), M2 the `us-dollar` row, M3 the `link-across` row (`[a $x](u) b$`), M4 the `block-in-list`, `block-in-list-lazy` and `block-in-quote-lazy` rows.
- [x] 3. **Analyzer integration.** `run()`, the walk skip, `extensions`, `withPlainTitles`, `analysis.math`, the lookups, `PreviewBlock.Kind.math` and `previewBlocks`, `analyzeTableCell`, and the two `Previews.swift` lines. The marker is **not** added yet, so the app keeps showing math as source while records exist. Tests:
  - `testHighlightFootnoteMath` rewritten to the R1 result (`$5` text, `$x^2$` inline);
  - records, lookups and line spans;
  - `$a_i b_i$` has no `.italic` span (R6);
  - table formulas always revealed;
  - the TOC title keeps the source;
  - the `AnalyzerTests` range-sanity loop extended to `math`;
  - a Core cost ratio: `analyze` of a 1,000-formula document over the same text with each `$` replaced by `¤`, in thread CPU time, the bound fixed from measurement (expected under 3×), with mutation M14 (no fixpoint exit, always `maxPasses`) shown to fail first.
  Exit: all Core tests, `swift test`, Linux.
  Departures (step 3): **R1 refined.** A `$…$` formula holds no `$` that is not preceded by `\`: it ends at the next unescaped `$`, which must qualify as a closer, or there is no formula at that opener. Read literally ("the first closing `$` that qualifies"), `costs $5 or $x^2$` would be one formula `5 or $x^2`, which breaks this step's own expectation for `testHighlightFootnoteMath` (`$5` text, `$x^2$` inline) and R30 (today's regex never let a formula hold `$`). So `$x$$y$` is text (step 2 had `x$$y`); rows `price-before-formula` and `escaped-dollar-inside` were added, and the reference in the oracle follows the same rule. **Collapse:** with `.math` in `previewBlocks`, `EditorCoordinator.collapsedBlocks` would have collapsed a display block's source with no card to show, so it skips `.math` blocks (one line in `EditorView.swift`) until step 5's card and `mathBlockStaysOpen` replace that filter. `MarkdownAnalysis.math` is `public internal(set) var … = []` (last in the memberwise init, so other call sites need not name it). There is no math marker in this step, so "table formulas always revealed" has nothing to test yet: step 4 adds it with the marker. Tests live in `MathSyntaxTests` (an analyzer section) plus the rewritten `testHighlightFootnoteMath` and the extended adversarial loop in `AnalyzerTests`. Cost ratio, debug build: 2.2–2.3× (bound 3); M14 gave 4.15× and failed it, and `testPasses`. `DocumentHTMLTests.testMathIsShownAsTyped` is untouched and green. The full `swift test` is left for the review gate (window rule); the affected app classes were run under the lock.
- [x] 4. **Inline editor.** The marker (Core, 1 line), `MathMark`, the styler extension and hooks, `drawMath`, the line-growth delegate, `mathColumn` and the width hook. Tests:
  - `StylerTests`: hidden and marked; revealed with the selection on either edge and when a selection covers the formula; the restyle touches only the formula's lines; a heading size; the link colour.
  - `MathEditorTests` (real `NSTextView`): the next character's x equals x + W (±0.5 pt, a 40-character formula: M7); a tall formula grows its line and the line shrinks back on reveal (M8); a formula wider than the column has `mathRect.maxX` ≤ the column, and also after the column narrows (M12); a formula in a list item and in a quote; R13 find, copy and undo see the source.
  - `DrawingTests`: ink inside `mathRect` on the baseline, closer to `text` than to `accent`; the link colour in a link; a theme switch.
  - `TypingStabilityTests`: typing outside formulas leaves `typesetCount` unchanged and `recordEdits` outside the formula; a caret move does not typeset; a no-op restyle writes nothing (M5); typing below a tall formula keeps the view still.
  - `SourceViewTests` and `FoldTests`: no `.dwMath`, kern or growth; a heading that starts with a formula keeps its chevron to the left of it.
  - R20 in `StylerTests`: `styleAll(into:)` with a warm cache over the same plain-text document, ratio fixed from measurement after M6 (the cache off) is shown to fail; the cold open measured with `parallelism = 1` and recorded with a `TIMING:` line, its bound fixed the same way; absolute budgets only when `CI` is unset.
  Departures (step 4): `MathCache` is **not** `@MainActor`: the `MarkdownStyler` that owns it is not, and calling a main-actor method from it does not compile; it is main-thread-only by contract, and `prewarm` (more than 16 misses in a full restyle, `concurrentPerform`, results stored on the calling thread) is its one multi-threaded path. The kern widths are keyed by (formula text, font name, size); `isEnabled` is the M6 seam. A formula that typesets to nothing (`${}$`, width 0) stays visible source like a broken one, so a reader never loses it. The width hook is `mathColumnMayHaveChanged()`, called from `EditorTextView.setFrameSize` on the same line as `scheduleReposition()`: it compares the column with `PreviewState.mathColumn` and restyles the lines whose drawn formula is wider than the room the narrower column leaves (`MarkdownStyler.mathRoom`: column less the paragraph's indents, read from the storage); `restyleAll` sets `mathColumn` first (`syncMathColumn`), which covers a width change from Settings. `MathLineGrowth` rounds each shortfall up to a whole point. The math cases of `StylerTests`, `DrawingTests`, `TypingStabilityTests`, `SourceViewTests` and `FoldTests` are extensions of those classes at the end of `MathEditorTests.swift`, so the shared test files are untouched (`--filter ClassName` still runs them). Table-line formulas always revealed: `MathSyntaxTests.testFormulasInTables` and `MathEditorTests.testAFormulaOnATableLineIsAlwaysRevealed`. R20, debug build, thread CPU time, 1,000 formulas: warm 5.35–5.6× the plain text (bound **8**), cold with `parallelism = 1` 13–15× (bound **22**); the same document with every formula revealed already costs 4.2× (a revealed formula is a monospaced run, as before), so most of the warm ratio is not typesetting. M6 (cache hits off): warm 20.8×, fails. Absolute budgets when `CI` is unset: 0.25 s warm, 0.6 s cold (measured 0.05 and 0.12–0.17 s). Mutations: M5 fails `TypingStabilityTests.testARestyleWithNothingChangedWritesNoFormula` (the restyle wrote `{16, 5213}`); M6 fails `MathEditorTests.testEachFormulaIsTypesetOnceAndReused` and the R20 warm ratio; M7 fails `testTheTextAfterAFormulaStartsExactlyItsWidthLater` (561.99 against 559.56 pt); M8 fails `testATallFormulaGrowsItsLineAndTheLineShrinksBackOnReveal` and `DrawingTests.testMathInkLiesInsideItsRectOnTheBaselineInTheTextColour`; M12 (inline half) fails `testAFormulaWiderThanTheColumnIsScaledToItAndFollowsANarrowerColumn`.
- [x] 5. **Display card.** `MathOverlay` and `MathCardView`, the coordinator hooks and the fold hook. `MathOverlayTests`: a card per block; collapsed with the caret outside, source plus card with the caret inside, the card updating while typing (R15); centred, at body size, scaled to the column, and following a sidebar or window width change with `layoutProblems` empty (R16, using `pinColumnWidth`); a folded block has no card or room; the source view has no card; the copy control of a math fence exists only while revealed (R21); the accessibility label (R22); a theme switch repaints.
  Departures (step 5): `MathOverlay` keeps **its own** `MathCache` (display style, body size; one `beginPass`/`endPass` per `sync`), not the styler's, so a full restyle's bound never drops a card's layout; `staysOpen(source)` reads the same cache, so `collapsedBlocks` (through `EditorCoordinator.mathBlockStaysOpen`, `EditorMath.swift`) costs no typesetting. `sync` does not call `onReservedHeightsChanged` (its only caller, `reanalyze`, reads `reservedHeights` straight after); `reposition` does when a width change rescales a card. A card spans the text column (container width less the line-fragment padding on both sides, the width `mathColumnWidth` gives inline formulas), not `DiagramOverlay`'s container width; card height = the formula's height × scale rounded up, reserved = that + 14, placed 4 pt under the last line's used rect. A card whose block moved (lines typed above) is reused by source. `Previews.swift` needed no change in this step (step 3 already added its two lines). Until step 6 a block that cannot be typeset gets no card and never collapses. Tests: `MathOverlayTests` (11), including two beyond the list (typing outside typesets no block; the card moves with its block). M12 (card half, `scale` always 1) fails `testAWideBlockIsScaledToTheColumnAndFollowsItsWidth`. Exit run: the eleven named classes, 254 tests, 1 failure (`DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`, baseline); `StylerTests.testReachingTheEndOfALongDocumentCostsLittle` and `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes` passed in that run.
- [x] 6. **Errors.** `MathError` (Core, tests per code and per own kind) and the app's mapping from code and message. Tests:
  - inline: dotted underline in the warning colour, `.toolTip` = the note, nothing hidden or drawn;
  - block: source not collapsed and the note card (M9); fixing the source shows the formula;
  - a fuzz: 2,000 random mutations of 30 valid formulas (insert, delete or swap `{}`, `\`, `^`, `_`, `&`, `\\`, `\left`, `\begin{x}`) plus an adversarial corpus (`x^\\` in a matrix, `\sqrt{` × 1,000, an unbalanced `\left`, empty environments, 5,000 `{`), each ending as a layout or a failure (R17);
  - limits: `\sqrt{` × 1,000 is `.tooDeep` (M11).
  Departures (step 6): `MathError.Kind` has 20 cases: SwiftMath's 14 codes, three of them split by what the message says (code 1 `mismatchBraces`/`extraClosingBrace`; code 2 `invalidCommand`/`missingOperatorName`/`unsupportedNot`; code 8 `invalidEnv`/`mismatchedEnd`/`invalidAlignment`), plus `tooLong`, `tooDeep`, `fontMissing`; `Kind.code` maps back and `Kind(code:)` gives the default kind of a code. `note(kind:detail:context:)` gains `context`, the second piece two sentences name (the command a bad delimiter follows, the `\begin` an `\end` does not close). Wording as D7's table, refined: `\operatorname needs a name in braces after it.`, `\not cannot be put before \alpha.`, `The split environment has the wrong number of columns.`, `Column alignment x must be l, c or r.`, `This formula is too long to typeset (over 4,096 characters).`, `This formula is nested too deeply to typeset (over 32 levels).`, `The math font could not be loaded.`. Code 9 is never raised by the vendored SwiftMath (`&` and `\\` outside an environment are accepted) and 13 only on an internal inconsistency, so they are tested in Core only; "Begin environment name (none) …" reads as `missingBegin`; a delimiter of more than one character gets its backslash back (`\left\foo` reports `foo`). The app's `MathFailure` now holds a `MathError.Kind`, `detail`, `context` and `note`; `MathFailure.init(code:message:)` is the mapping. Inline: the dotted underline and `.toolTip` are on the whole formula whenever it shows as source and cannot be typeset (with the caret inside it too), except on a table line (always source, never typeset); a formula revealed before it was ever typeset is typeset on its first style, so a caret move into a cached formula still typesets nothing. Tooltip: whether AppKit shows a `.toolTip` attribute in this TextKit 1 view could not be triggered from a test (no API raises a tooltip), so the coordinator also implements `textView(_:willDisplayToolTip:forCharacterAt:)` and returns the note (`mathErrorNote(at:)`); the test calls that method and reads the attribute, and the tooltip on screen stays a check for step 9 / by hand. Block: a broken block gets a note card (centred, body font, `secondaryText`), its room is the note's wrapped height + 14, its accessibility label stays "Math " + source and its value is the note. **P5** (`Vendor/SwiftMath/PATCHES.md`): the fuzz found a trap, `assert(stop == nil)` in `MTMathListBuilder.buildInternal` on a `}` inside `\sqrt[…]`'s optional argument (`\begin{x}\sqrt[3+1}`), a debug-build trap; it is now `characterNotFound` ("Missing ]."), guarded by `MathRendererTests.testAClosingBraceInsideAnOptionalArgumentIsAnErrorNotATrap`, which traps with the patch reverted. The fuzz is 2,000 mutations of 30 formulas plus 80 adversarial sources (seed and count overridable through `DW_MATH_FUZZ_SEED`/`DW_MATH_FUZZ_COUNT` for a longer search by hand); four other seeds at 20,000 cases each found nothing more; the worst case costs about 0.02 s CPU (budget 1 s when `CI` is unset). M11 used the existing `\sqrt{` × 500 case (3,000 units, under the length limit, step 2's departure): with no `MathLimits` it typesets and the test fails; M9 (`mathBlockStaysOpen` false) fails `MathOverlayTests.testABrokenBlockKeepsItsSourceAndShowsItsNoteWhereTheFormulaWouldBe`. Exit run: Core 831 tests green; the eleven named app classes, 259 tests, 1 failure (`DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`, baseline).
- [ ] 7. **Export Core.** `MathExport.swift`, the `prepare` slots, the renderer and `assemble`, and `PrintStyle`. Tests:
  - `testMathIsShownAsTyped` replaced by `testMathIsTypesetFromTheAnalyzersSources` (R25);
  - R7 parity over the corpus and the 300 oracle documents: `analysis.math` sources equal `Prepared.math` sources, and every slot appears exactly once in `Prepared.body`;
  - the exact SVG markup; aria-label escaping (M10); path `d` and colour validation;
  - the fallback markup; a missing outcome;
  - heading ids unchanged after a block (M15) and the keep-with-next runs;
  - a document's own U+E003 becomes U+FFFD; a slot cannot be forged;
  - the footnote protection with a `[^1]:` line in a block;
  - the bare URL next to a formula;
  - `HTMLSanitizerTests` untouched and green;
  - Fixture P's existing assertions unchanged;
  - `DocumentAssembleTests` cost ratio still under its bound.
  Exit: Core and Linux.
- [ ] 8. **Export app and print.** `MathLayout.drawing()` through the outline walker; `MathRenderer.exportOutcomes`; the controller stage and its seam. Tests:
  - `MathRendererTests`: the outline filled back through CoreGraphics matches `draw` within 10 % ink for the 14 probe samples (M16 removes the radical's rule; `\xrightarrow` with clips included);
  - `DocumentOutputTests`: the stage runs off the main thread and the seam is honoured;
  - `PrintRendererTests` (a real PDF via PDFKit): an inline formula's ink lies on its text line, a display block's ink is centred, a block wider than the page is scaled inside the text width, and a block pushed to a page end is not split (R27).
- [ ] 9. **Docs, fixture, real app.** `SelfTestMath.swift` (`--selftest-math=Tests/Fixtures/math.md`) checks:
  - the font URL lies inside `Bundle.main` and the first formula has ink in its `mathRect` (R29, M13);
  - the caret entering a formula reveals it and leaving hides it again;
  - the error underline and the tooltip;
  - the card, its label and `layoutProblems`;
  - fold and unfold;
  - the source view;
  - Export as HTML contains `<svg class="math"` and `role="img"`;
  - screenshots in light and dark.
  Then the CI scripts, README, `Welcome.md`, `export-demo.md` and CLAUDE.md. Run from an isolated bundle-ID copy.

## Risks and open points

- **Font licence.** Latin Modern Math is under the GUST Font License, which is LPPL 1.3c. The FSF lists LPPL as free but not GPL-compatible, and CLAUDE.md asks for "permissive licences only". It ships unmodified as a separate data file, loaded at run time (mere aggregation), with its licence text. The spec chose this font, but the rule is yours to waive or not. The alternatives (XITS, Libertinus) are OFL, which is in the same position. Fetching the LPPL text from CTAN at step 1 needs your OK.
- **SwiftMath traps.** A Swift runtime trap cannot be caught in-process, so R17's "never crash" holds only as far as the limits (D8) and the fuzz reach. A trap found later is fixed as patch P5 with a test. Upstream fixed this class recently (#67, #76).
- **Cost.** A document with math parses twice (D1). This is acceptable if the step 3 ratio holds; otherwise the inline masking could be limited to the containers that changed. Typesetting 1,000 cold formulas costs about 0.3 s serially, so an open with many formulas relies on `concurrentPerform` (D8). The ratios are fixed from measurement with the mutation run first, as CLAUDE.md requires.
- **Lines change height next to a tall formula.** Typing a character right after a tall formula hides it, because the caret no longer touches it, and the line height changes there. This is the same reveal rule `**` follows, and it is below or at the caret, so the scroll origin stays put. Step 4 tests that.
- **The pseudo-heading mask.** It leaks into the export renderer in three guarded places (D9). A sibling branch that changes `Heading` rendering or keep-with-next must keep the slot check.
- **Merge surface with the sibling branches.**
  - *mermaid-native:* `Previews.swift` (2 lines), `DocumentAssemble.fillSlots` (one branch), `Package.swift`, `THIRD-PARTY-NOTICES.md`, `ThirdParty/` and `LicenseTests` (adjacent additions). Both add `Vendor/` subfolders.
  - *Syntax highlighting:* `MarkdownStyler.applyLine` and `runAttributes` (our 6 lines). We do not touch `codeBlock` in the analyzer or the renderer.
  - *Footnotes:* `MarkdownAnalyzer.extensions` and `DocumentHTML.prepare` (our slotting sits before `protectFootnoteDefinitions`; if that function goes away, the order still holds).
  - *sup/sub + ids + `[TOC]`:* `extensions`, `withPlainTitles`, `PreviewBlock.Kind` (adjacent case), and the `DocumentRenderer` heading case.
  - *Extension pack:* `extensions`.
  - Most new code is in new files; the shared edits are listed above with line counts.
- **Follow-up, not in this change.** Pasting an image with the caret inside a `$$` block places it like body text, inside the formula (a `math` fence already refuses it as code). A one-line rule in `ImagePlacement` would refuse it; left for a follow-up.

## Proof

Must pass before review:

Every command that opens a window or launches the app takes the machine-wide lock. That means `swift test` beyond the Core filter, `ci-local.sh`, the e2e and AppKit probes. Each build step's macOS test runs take it too. Afterwards, check that no xctest or app process is left.

```
caffeinate -u -t 2; caffeinate -d &
swift test --filter DownwriteCoreTests                     # no lock needed
scripts/linux-test.sh            # needs Docker, which this Mac lacks: recorded as not run (see Decisions for approval)
L="lockf -t 3600 $HOME/Library/Caches/downwrite-dev/ui-tests.lock"; mkdir -p ~/Library/Caches/downwrite-dev
$L swift test
$L scripts/ci-local.sh --no-e2e
$L scripts/ci-local.sh           # e2e incl. --selftest-math, from an isolated bundle-ID copy
```

Mutations (each named test must fail with the mutation applied; none has been run yet, because there is no implementation; each is to verify at the step shown):

| Mutation | Must fail | Step |
| --- | --- | --- |
| M1 parse without the mask | `MathSyntaxTests.testMathIsNotMarkdown`, the R7 parity test | 2, 7 |
| M2 drop R1's letter/digit rule | corpus row `US$5 and 10$x` | 2 |
| M3 keep formulas that touch a protected range | corpus row `[a $x](u) b$` | 2 |
| M4 accept `$$` openers that are not top-level | corpus rows for a quote, a list and a lazy line | 2 |
| M5 `MathMark.isEqual` always false | `TypingStabilityTests` no-op restyle | 4 |
| M6 cache off | `typesetCount` test; the R20 warm ratio | 4 |
| M7 kern without the hidden-rest term | the next-character x test | 4 |
| M8 delegate returns false | the tall-line test; `DrawingTests` ink inside `mathRect` | 4 |
| M9 broken blocks collapse | the R17 block test | 6 |
| M10 aria-label unescaped | `MathExportTests` escaping | 7 |
| M11 no `MathLimits` | `.tooDeep` test | 6 |
| M12 no scale to column | wide-formula rectangle tests (inline and card) | 4, 5 |
| M13 font removed from Resources | `MathRendererTests` font test; e2e | 1, 9 |
| M14 always `maxPasses` | the Core cost ratio | 3 |
| M15 block slot consumes a heading id | `DocumentHTMLTests` ids | 7 |
| M16 outline skips the radical rule | outline-vs-draw raster | 8 |

Checks that cannot be automated, recorded in `review.md`:

- VoiceOver reads an inline formula as its source and a card as "Math …".
- Look at `math.md` in all six built-in themes and one imported theme.
- Export the fixture as PDF and HTML with the app in dark mode, a fold closed and the source view on: the same light page.
- Open the HTML file in Safari and in another browser, and zoom to 400 %.

Requirement coverage:

| Requirement | Proven by |
| --- | --- |
| R1, R2, R3, R4, R5, R6 | `MathSyntaxTests` (corpus, literals, oracle); `AnalyzerTests` (no emphasis) |
| R7, R25 | parity test over corpus and oracle documents; `testMathIsTypesetFromTheAnalyzersSources` |
| R8 | `MathSyntaxTests` records and lookups; `AnalyzerTests` `previewBlocks` |
| R9, R10 | `StylerTests`, `MathEditorTests`, `DrawingTests` |
| R11, R12 | `MathEditorTests` (line growth and shrink, wide formula, narrowing column) |
| R13 | `MathEditorTests` (find, copy, undo, covering selection) |
| R14, R15, R16 | `MathOverlayTests` |
| R17 | `MathErrorTests`, `MathEditorTests` (inline), `MathOverlayTests` (block), the fuzz in `MathRendererTests` |
| R18 | `StylerTests` (colour by context), `DrawingTests` (theme switch), `MathOverlayTests` (palette) |
| R19 | `TypingStabilityTests` (`typesetCount`, `recordEdits`, no-op restyle) |
| R20 | `StylerTests` and the Core cost ratios (bounds from measurement after M6 and M14) |
| R21 | `SourceViewTests`, `FoldTests`, `MathOverlayTests` copy control; the existing suite for everything else |
| R22 | `MathOverlayTests` label; VoiceOver by hand |
| R23, R24, R26 | `MathExportTests`, `DocumentHTMLTests`, `HTMLSanitizerTests` (unchanged) |
| R27 | `PrintRendererTests`, `PrintStyleTests` |
| R28 | `LicenseTests`; the Linux run |
| R29 | `SelfTestMath` (font inside the bundle, ink); the size delta reported in step 1 |
| R30 | the whole existing suite: only the two named tests change; the Fixture P assertions are unchanged |

## Notes on the spec

These go beyond the spec or read it in one particular way. Each needs your yes or no; none is applied silently.

- **Math inside an image's alt text is not math** (D1). The export writes alt as an attribute, which cannot hold SVG, so the whole image is protected. R5 does not list this case.
- **The export changes the document's own U+E003/U+E004 to U+FFFD** (D9). These two private-use characters were written as numeric references before. Without this, a slot could be forged. It is a sliver of R30.
- **`\\$x$` is not math** under R1 as written ("not preceded by a backslash"), although the backslash before the dollar is itself escaped there. Pandoc would call it math. I followed the spec.
- **`build-app.sh` does not change** (D3), although the spec lists it. `LicenseTests` already guards the Legal copy.
- **Display-block lines keep `LineKind.body`** (D2), so there is no new line kind.
