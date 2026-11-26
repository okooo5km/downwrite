---
type: spec
id: 2026-11-26-supsub-ids-toc
intent: ./intent.md
status: approved
approved: 2026-11-26
---

# Spec: superscript/subscript shorthand, heading ids and an inline [TOC]

## Summary

Three Pandoc/Typora-style syntaxes stop showing as literal source. `x^2^` is drawn as a superscript and `H~2~O` as a subscript, with the delimiters hidden like `**`; `~~x~~` stays strikethrough, and a single-tilde run that contains whitespace (`~two words~`) keeps GFM's strikethrough reading. A trailing `{#id .class}` on a heading is hidden, taken out of the heading's title, contents entry and slug, and the id becomes the heading's anchor in the editor and in the export. A paragraph that is exactly `[TOC]` becomes a live, clickable table of contents card in the editor and a nested list of links in print/PDF/HTML. The editor and the export decide each syntax by one shared rule in `DownwriteCore`, and the file on disk is never changed.

Facts this spec rests on (probed against the bundled swift-markdown/cmark-gfm on 2026-11-26): `H~2~O`, `~two words~` and `~~x~~` all parse as `Strikethrough` nodes; `~ a~` and `x~a~~` stay text; `^` has no meaning to cmark (`x^2^ [^1]` is one `Text`); a heading's `{#b .c}` arrives as part of its last `Text` node, after cmark has removed any closing `##`; `[TOC]` is a paragraph with one `Text` node, unless a reference definition named `toc` exists, which makes it a `Link`.

## Requirements

Superscript and subscript (Core)

- **R1 — Subscript.** A `Strikethrough` node whose opening delimiter is exactly one `~` (not `~~`) and whose source between the delimiters contains no whitespace (space, tab, line break) is a subscript. Its content may hold other inline syntax (`~*a*~`). Every other `Strikethrough` node, including every `~~…~~` and every single-tilde run with whitespace inside, stays strikethrough exactly as today.
- **R2 — Superscript.** `^…^` is a superscript when: the content between the two `^` is at least one character and contains no whitespace and no `^`; a `^` directly after `[` neither opens nor closes one (so a footnote reference `[^1]` or definition `[^note]:` is never part of one: `O(2^n)[^1]` has none, `x^2^[^1]` has `2` and the footnote), and the opening `^` is not directly after a backslash (`\^` stays literal); a run never spans a link boundary: it lies wholly inside one link's text or wholly outside every link (`x^a[b](u)c^` has none, `[a^2^](u)` has `2`); the closing `^` is not escaped either; and the whole run lies in ordinary text — not in a code span, code block, math (`$…$`, `$$…$$`), raw HTML, an image, inline attributes (`^[text](attrs)`), an autolink or bare URL, or a link's destination or title — and both its delimiters are characters of the parsed tree's text (cmark-gfm drops source in places, as in `[^1][a^2^](u)`). A footnote definition written as prose (`[^note]: The formula E=mc^2^ holds.`) is a paragraph like any other and holds superscripts. Known exception (P3, left to the footnotes work): a single-token definition, `[^note]: E=mc^2^`, is a link reference definition to the editor's cmark (no paragraph, no superscript) and a paragraph to the export, whose footnote protection rewrites the line, so only the export shows `2` raised.  Runs are matched left to right without overlap (`a^b^c^d^` is two superscripts: `b`, `d`).
- **R3 — One rule.** R1 and R2 are one recogniser in `DownwriteCore` (`SupSubSyntax`), which reads a parsed tree together with the exact text it was parsed from. `MarkdownAnalyzer` runs it on its own tree and text, and the export renderer on its own, so the two read a document alike by construction. They differ only where the two trees differ (R2's known exception). A corpus file of cases (each with its expected reading) is fed to both and they must agree with it, and random documents must read alike in both.
- **R4 — Editor look.** A sub/superscript run uses the same drawing as the existing `<sub>`/`<sup>` pairs (`StyleFlags.sub`/`.sup`). Its two delimiters are markers that are hidden while the selection is outside the run and shown while it touches the run (inclusive of both ends, the rule every marker follows). No new `StyleFlags` bit.
- **R5 — Export.** The export emits `<sub>…</sub>` and `<sup>…</sup>` for exactly the runs R1/R2 accept, with the delimiters removed, and `<del>` for the rest, as today.
- **R6 — Titles.** In a heading, sub/superscript delimiters are markers like any other, so `HeadingInfo.plainTitle` (sidebar, window title, export title) drops them (`H~2~O` → "H2O") and the slug follows from the title as today.

Heading attributes (Core)

- **R7 — Recognition.** A heading (ATX or setext; any level; at the top level or inside a quote or list item) has an attribute block when its content line ends — after cmark removed a closing `#` sequence, and ignoring trailing spaces/tabs — with `{`, one or more items separated by spaces/tabs, `}`, and the `{` is either the first character of the content or preceded by a space or tab. An item is `#id` (at most one per block) or `.class`. An id is one or more Unicode letters, marks, digits, `-`, `_`, `.` or `:`; a class is an ASCII letter or `_` or `-` followed by ASCII letters, digits, `_` or `-`. Anything else — a second `#id`, `key=value`, an empty `{}`, an unclosed brace, a brace inside a code span — means there is no attribute block and the text stays part of the title, as today. Only the last brace group is considered.
- **R8 — Title, contents, slug.** The attribute block and the whitespace before it are not part of `HeadingInfo.title` or `plainTitle`, so the contents sidebar, the window/export title and the heading's slug never contain it. `## Install {#setup}` has the title "Install".
- **R9 — Anchors.** Each heading's anchor is its explicit id if it has one, else its slug (`HeadingAnchor.slug(title)`, unchanged). The ids for a document are made unique by the existing `HeadingAnchor.unique` rule extended so that explicit ids are claimed first: a heading's slug that equals any explicit id in the document takes a `-1`, `-2` … suffix as duplicate slugs do; a repeated explicit id keeps its name on its first heading and takes a suffix on later ones. A heading with neither keeps no anchor, as today. Documents with no attribute blocks get exactly today's ids.
- **R10 — Editor hiding.** The attribute block plus the whitespace before it is one marker with the heading's own reveal range (the heading line, the range the `#` marker already uses): hidden while the selection is off the heading line, shown while it is on it.
- **R11 — Editor links.** A `[text](#fragment)` link in the editor goes to the first heading whose anchor (R9) equals the fragment exactly; failing that, to the first whose anchor equals the fragment lower-cased (today's case-insensitive behaviour for slugs). This also makes suffixed anchors (`#intro-1`) work in the editor, matching the export.
- **R12 — Export.** The exported heading has `id` = its anchor (R9), and `class` = the block's classes in written order, except any class the export page's own stylesheet uses (the plan lists them), which is dropped. The attribute block's text does not appear in the output.

[TOC] (Core)

- **R13 — Recognition.** A paragraph is a TOC placeholder when it is at the top level of the document (not in a quote, list item or table), it is one line, and its only content is the text `[TOC]` in any ASCII letter case (`[toc]`, `[Toc]`), with optional leading (up to three) and trailing spaces or tabs. If cmark reads it as a link (a `[toc]: …` definition exists), it is a link, not a placeholder. `MarkdownAnalysis` lists the placeholders (line and range); the editor and the export use the same recogniser.
- **R14 — What it lists.** Every heading the contents sidebar lists (`analysis.headings`), above and below the placeholder, with the sidebar's nesting (`TableOfContents` rows: depth from the heading hierarchy, skipped levels add no depth) and the sidebar's titles (`plainTitle`). Several placeholders each show the same list. With no headings the list is empty.

Editor

- **R15 — Card.** While the selection is off the placeholder's line, the line collapses and a card in the family of the existing preview cards (image, diagram, HTML: same column, corner radius and spacing, in the theme's colours) shows the list: one row per heading, indented per depth, single line, truncated with an ellipsis when too long. With no headings the card shows one muted line, "No headings". The card's height is its rows' height; it never scrolls by itself.
- **R16 — Reveal.** While the selection touches the placeholder's line (inclusive), the literal `[TOC]` shows and the card is not drawn, as for an image line.
- **R17 — Live.** Adding, removing, renaming or re-levelling a heading updates the card on the same analysis pass that updates the sidebar, without moving the view (DW-024's rule: the text above the card keeps its place, and typing elsewhere never rewrites the card's line attributes when the list did not change).
- **R18 — Click.** Clicking a row does what clicking the same row in the sidebar does (`revealHeading(at:)`: caret to the end of the heading line, editor first responder, heading scrolled to the top). The pointer is a pointing hand over a row. A click on the card outside any row puts the caret on the placeholder's line, which reveals the source.
- **R19 — Accessibility.** Each row is an accessibility element with the heading's title as its label and a press action that does R18. The card as a whole is labelled "Table of contents".
- **R20 — Source view, folds.** In the source view (⌘/) there is no card. A placeholder line hidden by a fold shows no card, and opening the fold brings it back. A fold whose content includes a heading does not remove that heading from the card (the list is of the document, not the visible text).

Export

- **R21 — List.** In print, PDF and HTML, a placeholder becomes `<nav class="toc">` holding a nested `<ul>` matching R14, each item a link `<a href="#anchor">title</a>` to the heading's anchor (R9), the title escaped text. A heading without an anchor is listed as plain text. With no headings the placeholder produces nothing. The list passes `HTMLSanitizer` unchanged in meaning and is styled by `PrintStyle` (no bullets, indented per level). The output depends on the text alone.

Does not change

- **R22** — The file on disk, undo, find, copy, word count, the source view's text, `~~strikethrough~~`, every single-tilde run with whitespace inside, every heading without an attribute block (title, slug, id, sidebar entry), the contents sidebar's behaviour, footnotes, math, the existing `<sub>`/`<sup>` pairs, and where the editor draws emphasis, links, code and raw HTML on every line of a paragraph (cmark's own positions, as before; only the sub/superscript runs are placed by the recogniser's corrected positions).

## Behaviour details

| Input | Reading |
| --- | --- |
| `H~2~O` | H, subscript 2, O |
| `~two words~` | strikethrough (GFM) |
| `~~x~~`, `~~H2O~~` | strikethrough |
| `a~b c~d` | strikethrough "b c" |
| `~*a*~` | subscript, italic a |
| `**~2~**` | bold subscript 2 |
| `x^2^`, `2^10^` | superscript 2 / 10 |
| `x^2 and y^3` | literal (whitespace) |
| `a^^b` | literal (empty) |
| `[^1]`, `[^note]: text` | footnote, never superscript |
| `` `x^2^` ``, `$x^2^$` | code / math, never superscript |
| `\^x^` | literal |
| `## Install {#setup}` | title "Install", anchor `setup` |
| `## Install {#setup .wide}` | as above, export `class="wide"` |
| `## Install{#setup}` | no attribute block (no space before `{`) |
| `## Install {#a #b}` | no attribute block |
| `## Install {setup}` | no attribute block |
| `Setup {#setup}` over `---` | setext, title "Setup", anchor `setup` |
| `## Install {#setup} ##` | title "Install", anchor `setup` (closing `##` removed first) |
| `# Intro` + `# Other {#intro}` | `#intro` → second heading; first becomes `intro-1` |
| `[TOC]`, `[toc]`, `  [Toc]  ` | placeholder |
| `[TOC] here`, `> [TOC]`, `- [TOC]` | not a placeholder |
| `[toc]` with `[toc]: https://x` defined | link |

## Out of scope

- `{…}` attributes anywhere but headings; `key=value` attributes; attributes on setext underlines.
- `[[_TOC_]]` (GitLab), `${toc}`, `[[toc]]`, TOC options (depth, numbering), and a placeholder inside a quote or list.
- Escaped spaces in sub/superscript (`^a\ b^`), Format-menu commands or shortcuts for sub/superscript.
- Changes to the contents sidebar, and a `FEATURE-LIST.md` row (owed when the feature ships in a tagged release).
- Making classes do anything visible in the export (there is no user stylesheet); they are carried for people who post-process the HTML.
