---
type: intent
id: 2026-11-26-latex-math
title: Typeset LaTeX math in the editor and in export
track: feature
status: accepted
raised: 2026-11-26
accepted: 2026-11-26
backlog: "DW-004 (docs/ROADMAP.md#dw-004--typeset-math)"
---

# Typeset LaTeX math in the editor and in export

## Problem

Roadmap item DW-004. Downwrite recognises math but never typesets it, and the README lists that as a limitation ("Math (`$…$`, `$$…$$`) is styled, not typeset"). As of 2026-11-26:

- **Editor.** `MarkdownAnalyzer.extensions(in:protected:)` (`MarkdownAnalyzer.swift` 752-786) matches `$…$` and `$$…$$` with two regular expressions and adds a `.math` span; `MarkdownStyler` shows that span monospaced in the accent colour and nothing else. The author of science, engineering or academic notes reads LaTeX source, not equations.
- **Fences.** A ```` ```math ```` fence (GitHub's block form) is an ordinary code block.
- **Recognition is loose.** The block form is matched inside one inline container, so `$$` on its own lines works only while cmark keeps the lines in one paragraph, and the Markdown inside math is still parsed: `a_i b_i` between dollars is emphasis to cmark, and the styler italicises it.
- **Export.** Print, PDF and HTML show the raw LaTeX, and the inline pass damages it: `_` pairs become `<em>`, `\\` loses a backslash. `DocumentHTMLTests.testMathIsShownAsTyped` pins the "shown as typed" behaviour.

## Proposed outcome

- Inline math `$…$` is typeset in place, on the text baseline, while the caret is outside it, and shows its LaTeX source (as today) while the caret is inside or touching it: the same rule as `**bold**`.
- Display math, written as `$$…$$` or as a ```` ```math ```` fence, is typeset as a centred block while the caret is outside it, with its source collapsed, and shows the source while the caret is inside: the same rule as a Mermaid block.
- LaTeX that cannot be typeset shows its source with a short, friendly note saying what is wrong; nothing crashes, nothing disappears, and the note goes away when the source is fixed.
- Math takes its colour from the theme's palette and its size from the surrounding text, and repaints when the theme, appearance or font changes.
- Print, Export as PDF and Export as HTML show the same math, typeset, on the fixed light page, from the document text alone. The LaTeX between the delimiters reaches the typesetter exactly as typed (no emphasis, no eaten backslashes). Math that cannot be typeset is exported as its source.
- Text that is not math stays text: prices (`$5 and $10`), an escaped `\$`, dollars inside code spans and code blocks.
- The file on disk is never changed. The Markdown source view (⌘/) shows plain text as it does for everything else. Folding, find, undo, copy and the other overlays behave as before.
- Typesetting is done by SwiftMath (decided: MIT, pure Swift on CoreText, no web view, no JavaScript), added as the project's second package dependency with its licence and its fonts' licences recorded.
- Not in this change: equation numbering and cross-references (`\label`, `\ref`, `\tag`), user macros (`\newcommand`), chemistry (`mhchem`), `\(…\)` / `\[…\]` delimiters, a formula editor or symbol palette, and copying an equation as an image.

## Affected users and systems

Anyone writing or reading notes with formulas: students, researchers, engineers, and anyone opening a README or a notebook export that uses GitHub's math syntax.

Parts of the system involved (as known now, to be confirmed in the spec and plan):

- `DownwriteCore`: `MarkdownAnalyzer` (the math recognition, which becomes one shared rule the export uses too, as `CalloutSyntax` is for callouts), `Analysis.swift` (a record per formula; `PreviewBlock` gains a math kind; `StyleFlags` is a full `UInt32`, and `.math` already has its bit), `DocumentHTML` / `DocumentRenderer` (math protected from cmark's inline parsing the way `protectFootnoteDefinitions` protects footnote definitions, and slots for the typeset result the way diagrams have slots), `HTMLSanitizer` (whatever markup carries the typeset math must pass it), `PrintStyle`. All of it tested on Linux; SwiftMath itself needs CoreText and stays in the app target.
- `Sources/Downwrite`: a small math service around SwiftMath (parse, typeset, measure, draw, cache), `MarkdownStyler` (hide the source of inline math with the 0.1 pt rule and reserve the formula's width), `DWLayoutManager` (draw inline math at the baseline, as it draws checkboxes and callout labels), `Previews.swift` / `DiagramOverlay` (a display-math card), `DocumentOutputController` (typeset for export between prepare and assemble).
- `Package.swift`, `scripts/build-app.sh` (SwiftMath's font bundle has to end up inside `Downwrite.app`), `THIRD-PARTY-NOTICES.md`, `ThirdParty/`, `LicenseTests`.
- `README.md`, `Welcome.md`, `Tests/Fixtures/export-demo.md`; `FEATURE-LIST.md` once it ships in a tagged release.
- Five sibling changes are being built in parallel on other branches (native Mermaid replacing the web-view pipeline, syntax highlighting, footnotes, sup/sub + heading ids + `[TOC]`, an extension pack). They touch the same analyzer, styler, layout manager, preview and export files, so this change should keep its additions in new files where it can and its edits to shared files small.

## Constraints

- Markdown and block-boundary decisions live in `DownwriteCore` and are unit-tested on Linux; the app target only typesets and draws. Core must keep building without AppKit, CoreText or SwiftMath.
- Offsets are UTF-16. Hiding is the 0.1 pt clear font on the hidden characters, never deleting or replacing text, and the reveal rule is inclusive of both boundaries.
- Typing never moves the view (DW-024): the restyle writes only what changed, so every new attribute value compares by value (`isEqual`/`hash`), and typesetting must not run again for formulas that did not change. Moving the caret into or out of a formula restyles only that formula's lines.
- The editor is TextKit 1 with contiguous layout; custom drawing goes through `DWLayoutManager`, with the selection highlight still drawn last.
- Print and export may depend only on the text, the document's name and folder, and the files the text refers to: never the theme, settings, folds or the editor. The exported page stays script-free under the existing Content-Security-Policy, and `HTMLSanitizer`'s adversarial and random-mutation tests stay green.
- Dependencies must be GPL-3.0-compatible and recorded (`THIRD-PARTY-NOTICES.md`, `ThirdParty/`, `LicenseTests`); SwiftMath is MIT and its bundled fonts carry their own licences, each of which has to be checked and listed.
- Keep the app light: SwiftMath only, and the size it adds to the app is measured and reported in the plan.
- Existing behaviour is unchanged for everything that is not math, and the existing tests that pin today's math behaviour (`AnalyzerTests.testHighlightFootnoteMath`, `DocumentHTMLTests.testMathIsShownAsTyped`) are updated deliberately, not worked around.

## Open questions

1. **What exactly is inline math?** Today's rule (no space just inside the dollars, no digit after the closing one, no line break) or GitHub's stricter one; whether `$` inside a link's text, a heading, a table cell or a list item counts; and whether GitHub's `` $`…`$ `` form is recognised.
2. **What exactly is display math?** `$$…$$` only as a paragraph of its own (lines of its own, top level), or also in the middle of a sentence, in a list item, a quote or a table cell, where the card machinery does not reach today (HTML blocks are top-level only). A proposal: a top-level block gets the card; anywhere else `$$…$$` is typeset inline in display style.
3. **Which fence names?** ```` ```math ```` only, or also `latex` / `tex` (which usually mean "show me LaTeX source", so probably not).
4. **Inline mechanism.** A drawn formula over hidden source with reserved width (the checkbox / callout-label pattern) is the proposal. Open are a formula taller than the line (a fraction, a sum with limits: does the line grow, and does that survive the "typing never moves the view" rule), a formula wider than the column (it cannot wrap), and what a selection that covers a formula looks like.
5. **Display mechanism.** Reuse the preview card (`DiagramOverlay`) with a natively drawn view, or draw in the layout manager with reserved height. Open are the card's look (plain centred math, no border?), a formula wider than the column (scale down, scroll, or clip), and multi-line environments.
6. **Export format.** Vector (SVG built from CoreText glyph outlines) if SwiftMath gives enough access to its layout, otherwise PNG `data:` URIs at 2-3×. Vector stays sharp in print and at any zoom and is the proposal if feasible; the plan decides after a probe and justifies it. Either way: what the alternative text is (the LaTeX source), and how inline math lines up with the baseline in HTML.
7. **Errors.** What the note says and where it goes (inline: source stays, marked, with the reason as a tooltip or a small note? display: source stays with a note under it?), and what the export shows.
8. **LaTeX coverage.** Whatever SwiftMath supports is the boundary; which of its gaps (for example `align`, `\tag`, `\newcommand`) matter enough to be named in the README as limits.
9. **Accessibility.** What VoiceOver reads for a typeset formula (the LaTeX source is the simplest honest answer).
10. **A setting?** Is math always on, or is there a switch in Settings ▸ Editor for people whose documents are full of dollar signs. Proposal: always on, no setting, with strict recognition doing the work.
11. **Sequencing with the sibling branches.** This change and the native-Mermaid change both edit the preview-card machinery and the export's diagram stage, and the syntax-highlighting change restyles code blocks (a `math` fence is one today). Who merges first is the coordinating session's call; this change can limit the damage by adding files rather than rewriting shared ones.

## Decision

Accepted on 2026-11-26 as a feature, so the next stage is the spec. The open questions above carry forward to it, and the spec answers them for approval.
