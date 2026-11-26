---
type: intent
id: 2026-11-26-footnotes
title: Real footnotes in the editor and the export
track: feature
status: accepted
raised: 2026-11-26
accepted: 2026-11-26
backlog: "not filed yet: the Todoist backlog tools were not available to the session that drafted this; a DW-NNN card is owed"
supersedes: "R11 of docs/changes/2026-10-10-export-and-print/spec.md, for footnotes only"
---

# Real footnotes in the editor and the export

## Problem

Footnotes are written the GitHub way, `[^id]` in the text and `[^id]: …` as a definition, and GitHub, most editors and static-site generators render them as numbered superscripts with a list of notes at the end. Downwrite treats them as decoration only:

- The editor colours every `[^id]` and `[^id]:` token (`MarkdownAnalyzer.extensions`, `footnoteRE`, `StyleFlags.footnote`) and does nothing else. It does not know which reference belongs to which definition, so a reference shows its raw label instead of a number, nothing tells the writer that a reference has no definition, and there is no way to see a note's text without scrolling to it or to get back from it.
- Print, PDF and HTML export show footnotes "as typed". That was an explicit decision, R11 of the export spec (`docs/changes/2026-10-10-export-and-print/spec.md`), made while footnotes were out of scope. `DocumentHTML.protectFootnoteDefinitions` puts a backslash before each definition so cmark does not swallow it as a link reference definition, and `DocumentHTMLTests.testFootnotesAreShownAsTyped` pins the literal output. A reader of the exported page therefore sees `[^1]` and `[^1]: …` lines.

## Proposed outcome

**This change supersedes R11 of the export spec for footnotes.** Front matter (still left out) and math (owned by the LaTeX change running in parallel) keep R11's wording; footnotes stop being shown as typed.

- One footnote resolver in `DownwriteCore`, used by both the analyzer and the export, decides what a reference and a definition are, which reference points at which definition and what number each note gets. The editor and the export agree by construction, as they do for callouts and table tails.
- GFM syntax: `[^label]` references, `[^label]: text` definitions, and multi-paragraph definitions whose continuation lines are indented (four spaces or a tab), as on GitHub. Labels match case-insensitively. A reference with no definition stays literal text, everywhere. Footnotes inside code spans and code blocks are never footnotes.
- **Export** (print, PDF, HTML): a reference becomes a numbered superscript link, notes are numbered in order of first reference, and a footnotes section at the end lists them with a back-link to each reference, in the shape GitHub produces. Definitions never referenced are left out of that list, as on GitHub. All of it stays inside the existing sanitiser and CSP rules.
- **Editor**: while the caret is away, a reference is shown as a small superscript number and its `[^label]` syntax is hidden; when the caret touches it the literal text shows, like any other marker. Definitions are styled distinctly (their label as a marker-like token, the body as a note). Hovering a reference shows a popover with the note's text. Clicking (or ⌘-clicking, matching how links behave in the editor) a reference jumps to its definition, and the same gesture on a definition's label jumps back to the (first) reference. An unresolved reference is styled as plain text, so the writer can see it is not linked.
- The source view (⌘/) shows the plain text, folding and the TOC are unaffected, and the file on disk is never changed.
- Not in this change: inline footnotes (`^[text]`), automatic renumbering or rewriting of labels, a footnote insertion command, and footnotes in other Markdown flavours.

## Affected users and systems

Anyone writing notes, essays, papers or documentation with footnotes. Core: `MarkdownAnalyzer` (the footnote extension pass), `MarkdownAnalysis` (a new list of resolved footnotes), a new resolver file, `DocumentHTML` / `DocumentRenderer` (replacing `protectFootnoteDefinitions`), `PrintStyle` (footnote CSS). App: `MarkdownStyler`, `EditorCoordinator` (hover and click), and a popover view.

## Constraints

- All Markdown logic in `DownwriteCore`, unit-tested on Linux; offsets UTF-16; the text in the editor is never rewritten.
- `StyleFlags` is a full `UInt32`. Prefer reusing `.footnote` plus attributes or analysis data over a new flag; if a flag is unavoidable, widening to `UInt64` is a deliberate part of the plan.
- Typing never moves the view (DW-024): new attribute values compare by value, and the superscript number must not change line height while typing elsewhere.
- Export output depends only on the document text (no settings, theme or editor state) and must stay safe: footnote ids come from the resolver, never raw label text, and pass the sanitiser.
- Several parallel changes touch the same files (LaTeX math also touches the export's inline protection and the analyzer's extension pass; sup/sub and heading ids touch the analyzer and the renderer). Keep the footprint small and self-contained so the coordinating merge is easy.
- No new dependencies. swift-markdown / cmark-gfm in this build does not expose GFM's footnote extension, so the resolver is Downwrite's own; check this before the plan commits to it.

## Open questions

- Exact superscript look in the editor: the note's number (as GitHub prints it) or the label as typed when the label is not numeric? GitHub numbers by order of first reference regardless of the label.
- Is plain click enough for the jump, or should plain click only place the caret (and reveal the syntax) and ⌘-click jump, as for links?
- Where the popover anchors and how long it waits, and whether it renders the note's inline Markdown or shows plain text.
- Duplicate definitions of one label (GitHub uses the first) and several references to one note (GitHub gives each its own back-link, `↩` `↩²`).
- Should a definition block be foldable or collapse when the caret is away? Proposed: no, out of scope.

## Decision

Accepted 2026-11-26 by the product owner. The open questions are settled in the spec.
