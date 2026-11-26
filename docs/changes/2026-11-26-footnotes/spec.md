---
type: spec
id: 2026-11-26-footnotes
intent: ./intent.md
status: approved
approved: 2026-11-26
---

# Spec: real footnotes

## Summary

GFM footnotes, `[^label]` references and `[^label]: …` definitions (with indented continuation paragraphs), become real footnotes. One resolver in `DownwriteCore` decides which text is a reference, which is a definition, which reference points at which note and what number each note has; the analyzer and the export both use it. In the editor a resolved reference is drawn as a small superscript number with its syntax hidden until the caret touches it, a definition's label is drawn as the note's number, hovering a reference shows the note's text, and ⌘-click jumps between a reference and its note. In print, PDF and HTML export a reference is a numbered superscript link and the notes are listed at the end with back-links, in cmark-gfm's HTML shape. A reference with no definition stays literal text everywhere. The file on disk is never changed.

This spec **supersedes R11 of `docs/changes/2026-10-10-export-and-print/spec.md` for footnotes**: footnote markers and definitions are no longer "shown as typed". R11's other clauses (front matter left out; math, now owned by the LaTeX change) are untouched.

## Requirements

### Syntax and resolution (Core)

- **R1 — Definition.** A footnote definition starts on a line that is a direct child of the document (not inside a block quote, list item, table, code block, HTML block or front matter), indented at most three spaces, that begins with `[^label]:`. The label is one or more characters with no whitespace and no `]` (today's token rule). The definition's first line is everything after the colon and one optional space or tab; it may be empty.
- **R2 — Definition body.** After the first line, the definition continues through:
  - lines indented by four or more spaces or a tab (their content is the line minus those four columns), including after blank lines, as long as an indented line follows the blank lines;
  - lazy continuation lines: a non-blank, unindented line directly after a non-blank line of the definition's last paragraph, unless it would start another block (an ATX heading, a thematic break, a fence, a block quote, a list item, an HTML block, a table row under a delimiter row, or another definition).
  The definition ends before the first line that does not continue it; trailing blank lines are not part of it. Its content is Markdown (paragraphs, lists, code, quotes) and is rendered as such in the export.
- **R3 — Reference.** A reference is `[^label]` in inline text, outside code spans, raw inline HTML, autolinks, link destinations and the text of an existing link, that is not the `[^label]:` that starts a definition, and whose label matches a definition's label ignoring ASCII and Unicode letter case. A reference may appear inside another note's definition. `[^label]` with no matching definition is not a reference (R12).
- **R4 — Duplicates.** If several definitions share a label, the first in the document is the note; the others are *duplicate* definitions: shown as definitions in the editor (R8) but never numbered, never a jump target and left out of the export's notes.
- **R5 — Numbering.** Notes are numbered 1, 2, 3 … in the order of their first reference in document (text) order. A definition that is never referenced, or referenced only from inside its own body, is *unused*: it has no number, the editor shows it as an unused definition (R8), and the export leaves it out (as GitHub does).
- **R6 — One resolver.** The resolver is a pure Core function of the document text (plus the analyzer's parse, if the plan needs it) returning: the notes (label, number, definition range, label-token range, body range, the body's Markdown with continuation indentation removed, its plain text for R10), every reference (range, label range, note index, occurrence number 1…n for that note) and the unused and duplicate definitions. `MarkdownAnalysis` exposes this result; `DocumentHTML.prepare` uses the same function, so a document's footnotes are the same in the editor and the export by construction. All ranges are UTF-16 in the document's coordinates.

### Editor (app)

- **R7 — Reference display.** While the selection does not touch a resolved reference (the usual inclusive reveal rule), its whole `[^label]` text is hidden (the 0.1 pt clear font) and the note's number is drawn in its place, superscript (raised, about 70 % of the font size, in the link colour), with room reserved so it does not overlap the next character. The line's height does not change when the reference is hidden or revealed. When the selection touches it, the literal `[^label]` is shown in today's footnote colour.
- **R8 — Definition display.** For a numbered note, while the selection is not on the definition's first line, its `[^label]:` token is hidden and the number followed by a period (`1.`) is drawn in its place in the footnote colour; on that line the literal token shows. Every line of a numbered definition (first, continuation and blank lines between) is in the secondary text colour, so notes read as notes. Unused and duplicate definitions keep their literal token, dimmed, and their body is styled the same way. Inline Markdown inside a definition body (emphasis, links, code, math, other references) keeps its usual styling.
- **R9 — Jumping.** ⌘-click on a resolved reference (drawn number or revealed text) moves the caret to the start of that note's body and scrolls it into view; ⌘-click on a numbered definition's label token moves the caret to just after the note's first reference and scrolls it into view. A plain click only places the caret, as on links. A jump into folded text first opens the folds that hide the target. The same two moves are available with the caret inside a reference or a numbered definition's first line as Edit ▸ Go to Footnote / Edit ▸ Back to Footnote Reference (no default shortcut; disabled elsewhere) and as VoiceOver custom actions; each jump is announced ("Footnote 2", "Reference to footnote 2").
- **R10 — Hover popover.** Resting the pointer on a resolved reference for 0.5 s shows a popover anchored below the reference with the note's number and its text as plain text (Markdown markers removed, paragraphs separated by a blank line), at most 500 characters, then "…". It closes when the pointer leaves the reference and the popover, on any key press, on scroll and when the window loses key status. It never takes focus and never moves the caret.
- **R11 — Unresolved text.** `[^label]` with no definition (and the token of a definition that is not at the document's top level, R1) is shown as plain body text: no footnote colour, no hiding, no number.
- **R12 — Unchanged paths.** The source view (⌘/) shows plain text: no numbers, no hiding, no popover, ⌘-click does nothing special. Folded lines hide footnote drawing through the existing fold path. The table of contents, word count, undo, the Format commands and typing behave as today; restyling after a keystroke still writes only changed runs (DW-024), so every new attribute value compares by value.

### Export (Core, used by print, PDF and HTML)

- **R13 — References in the output.** Each reference becomes `<sup class="footnote-ref"><a href="#fn-N" id="fnref-N">N</a></sup>`, where N is the note's number; the k-th reference (k ≥ 2) to the same note has `id="fnref-N-k"`. A string that is not a reference (R3, R11) is output as text, as today.
- **R14 — Notes section.** If any note is numbered, the body ends with:

  ```html
  <section class="footnotes" data-footnotes>
  <ol>
  <li id="fn-1">
  <p>Note text. <a href="#fnref-1" class="footnote-backref" aria-label="Back to reference 1">↩</a></p>
  </li>
  </ol>
  </section>
  ```

  Notes are in number order and each body is rendered from its Markdown like the rest of the document (same sanitiser, same heading-free rendering of nested blocks). The back-links go at the end of the note's last paragraph, or in a paragraph of their own if the note does not end with a paragraph; a note with k references has k back-links, the i-th (i ≥ 2) `href="#fnref-N-i"`, text `↩<sup>i</sup>` and `aria-label="Back to reference N-i"`. Definitions (numbered, unused and duplicate) no longer appear in the body where they were written.
- **R15 — Ids.** Footnote ids are `fn-N`, `fnref-N` and `fnref-N-k`, built from numbers only, never from label text. A heading whose slug would be one of these ids takes the next free suffix through `HeadingAnchor.unique` (so ids stay unique), and the editor's `#fragment` resolution for headings is unchanged for every document without such a heading.
- **R16 — Page style.** `PrintStyle` styles footnotes on the fixed light page: references small and raised without changing line height, the section after a thin rule in a smaller font, back-links undecorated. On paper the notes are endnotes (after the last block), not page-bottom notes; WebKit's print engine has no footnote area.
- **R17 — Safety.** The output still passes `HTMLSanitizer` and keeps `HTMLSupport.contentSecurityPolicy` first in `<head>`; no label text reaches an attribute; the document cannot produce the private-use markers the pipeline reserves.

## Behaviour details

| Text | Result |
| --- | --- |
| `A[^1].\n\n[^1]: Note.` | Note 1; editor shows `A¹.` and `1. Note.`; export `<sup>`…`1`…, section with one `<li>`. |
| `A[^x] B[^y] C[^x]\n\n[^y]: Y\n[^x]: X` | x is 1, y is 2 (order of first reference); x has two references, two back-links `↩` `↩²`. |
| `A[^nope]` | Literal text everywhere, plain styling. |
| `A[^N].\n\n[^n]: lower` | Resolved (case-insensitive). |
| `` `[^1]` `` / inside a fence | Never a reference or definition. |
| `[^1]: First para\n\n    Second para\n\n    - item` | One note with two paragraphs and a list. |
| `[^1]: a\nlazy line` | One paragraph `a lazy line`. |
| `[^1]: a\n# H` | The heading is not part of the note. |
| `> [^1]: q` / `- [^1]: l` | Not a definition (R1): shown as typed, plain styling; references to `1` stay literal unless a top-level definition exists. |
| `[^1]: a\n[^1]: b` | First is the note; second is a duplicate (editor: dimmed literal token; export: dropped). |
| `[^u]: never used` | Unused: editor dimmed literal token; export: dropped from body and section. |
| `[^1](https://x)` | A link (cmark's reading), not a reference. |
| `# fn 1` with one footnote | Heading id `fn-1-1`, note id `fn-1`. |

## Decisions on the intent's open questions

- **Number, not label.** References show the note's number (GitHub's rule), in the editor and the export alike.
- **⌘-click jumps, plain click edits**, as for links; keyboard and VoiceOver get menu items and custom actions (R9).
- **Popover:** plain text, 0.5 s delay, 500 characters (R10). Rendering Markdown in the popover is left out to keep it light.
- **Duplicates and multiple references:** first definition wins; one back-link per reference (R4, R14).
- **No folding or collapsing** of definitions in this change.
- **Definitions only at top level** (R1). GitHub also accepts them inside quotes and list items; that is a deliberate, documented limitation that keeps the resolver simple, and it can be lifted later without changing anything above.

## Out of scope

Inline footnotes (`^[text]`), renumbering or rewriting labels, a footnote insertion command, page-bottom footnotes in print, Markdown rendering in the popover, footnotes in other flavours.

## Acceptance

- Core tests (Linux): every row of *Behaviour details*; R2's continuation cases (indented, blank-then-indented, blank-then-unindented ends it, lazy lines, each block starter ending it); case folding, Unicode labels and UTF-16 ranges with emoji before a reference; numbering order; the export HTML exactly for the R13/R14 shapes, the id collision of R15, and the sanitiser passing it; `testFootnotesAreShownAsTyped` and the two other R11 footnote tests replaced by tests of the new behaviour; the callout tests stay green.
- App tests (macOS): hidden/revealed reference and definition attributes, the number's mark compares by value, no line-height change on reveal, ⌘-click both ways (including into a fold), the menu items' enabled state, the popover appearing after the delay and closing on a key press, source view showing none of it, and a typing-stability check with a reference on the line being typed.
- `swift test` and `scripts/ci-local.sh --no-e2e` green.
