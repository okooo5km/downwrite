---
type: intent
id: 2026-11-26-supsub-ids-toc
title: Superscript/subscript shorthand, heading ids and an inline [TOC]
track: feature
status: accepted
raised: 2026-11-26
accepted: 2026-11-26
backlog: "pending — no Todoist tool in this session; card to be created (Downwrite, Agent backlogs) and linked here"
---

# Superscript/subscript shorthand, heading ids and an inline [TOC]

## Problem

Three small pieces of syntax that Pandoc, Typora, MultiMarkdown and several static-site generators accept are shown in Downwrite as literal source, in the editor and in print/PDF/HTML export alike. Checked against the code on 2026-11-26:

1. **`^sup^` and `~sub~`.** `H~2~O` and `x^2^` are common in notes and science writing. `^…^` is plain text today (nothing in `MarkdownAnalyzer` or `DocumentRenderer` looks at `^`). `~…~` is worse than literal: the bundled cmark-gfm strikethrough extension accepts a *single* tilde, so `H~2~O` is drawn and exported as a struck-through "2". The editor already knows how to draw sub/superscript: the `<sub>`/`<sup>` HTML pairs set `StyleFlags.sub`/`.sup` (`MarkdownAnalyzer.flags(forTag:)`), so the look exists and only the shorthand is missing.
2. **Heading ids `{#custom-id}`.** `## Install {#setup}` is the Pandoc / Markdown Extra way to give a heading a stable anchor that survives a reworded title. Today the `{#setup}` is part of the heading's visible text, of its entry in the contents sidebar (`TableOfContents`, from `HeadingInfo.plainTitle`), and of its slug (`HeadingAnchor.slug(HeadingInfo.title)`, used by the editor's `#fragment` links and by the export's `id`s in `DocumentHTML.prepare`), so the slug becomes `install-setup` and `[go](#setup)` goes nowhere. The class form `{.class}` (and `{#id .class}`) has the same problem.
3. **`[TOC]`.** A line holding only `[TOC]` (Markdown Extra, Typora, many wikis) asks for a table of contents in the document itself. Downwrite has a contents *sidebar* (`TOCSidebar`, ⌃⌘O) but the text `[TOC]` is shown, printed and exported as the literal word in brackets, so a document written for those tools loses its contents list here and on paper.

## Proposed outcome

- **Sub/superscript.** `x^2^` shows "2" raised and smaller and `H~2~O` shows "2" lowered and smaller, with the `^`/`~` delimiters hidden while the caret is away from them and shown while it touches them, like `**`. `~~struck~~` stays strikethrough. How a single-tilde run that GFM calls strikethrough is read (for example `~two words~`) is decided in the spec, with the rule that a plain subscript like `H~2~O` is never struck through. The export emits `<sup>`/`<sub>` for exactly the runs the editor draws that way.
- **Heading ids.** A trailing `{#id}` on a heading (ATX or setext) is hidden while the caret is off the heading line, and is never part of what the sidebar, the window title, the export's page title or the heading's slug sees. The id itself becomes the heading's anchor: `[go](#setup)` in the editor jumps to it, and the exported heading has `id="setup"`. A `{.class}` (alone or with an id) is hidden and stripped the same way; in export, classes are applied to the heading element (the sanitizer decides what is allowed). Headings without the attribute keep exactly today's slugs.
- **`[TOC]`.** A paragraph that is exactly `[TOC]` (case to be settled in the spec) is shown in the editor as a live table of contents — a card in the same family as the image/diagram/HTML preview cards, collapsing back to source while the caret is on that line — listing the document's headings with their nesting, updating as headings are typed, and jumping to a heading when a row is clicked (as the sidebar does). In print/PDF/HTML export it becomes a nested list of links to the headings' ids.
- All three degrade to their literal text in other Markdown tools; the file on disk is never rewritten.
- The source view (⌘/) shows the plain text, as for everything else.
- Not in this change: `{…}` attributes on anything other than headings (paragraphs, links, images, fenced blocks), key=value attributes, numbering or depth options on `[TOC]`, a `[TOC]` inside quotes or lists, and changing the contents sidebar itself.

## Affected users and systems

Anyone opening notes or documentation written for Pandoc, Typora, Obsidian-like tools or static-site generators, and anyone writing chemistry, maths or footnote-free references with sub/superscripts. Parts involved:

- Core: `MarkdownAnalyzer` (inline pass and `extensions(in:protected:)`, heading collection and `withPlainTitles`), `InlineExtensions` (the shared patterns), `HeadingAnchor`, `TableOfContents`, `MarkdownAnalysis.previewBlocks` / `PreviewBlock.Kind`, `DocumentRenderer` / `DocumentHTML` / `HTMLSanitizer` / `PrintStyle`.
- App: `MarkdownStyler` (already draws `.sub`/`.sup`), the preview-card overlay (`DiagramOverlay`/`DiagramView`) or a sibling overlay for the TOC card, `EditorCoordinator.revealHeading(at:)` and the editor's `#fragment` link handling.

## Constraints

- All Markdown logic in `DownwriteCore` with Linux-runnable tests; the app only maps results onto AppKit.
- One recogniser per syntax, shared by the analyzer and the export, so they agree by construction (as for callouts, highlights and table tails); a corpus test feeds both.
- `StyleFlags` (`UInt32`) is full. Sub/superscript reuse `.sub`/`.sup` and the delimiters and `{…}` attributes are ordinary `Marker`s, so no new flag should be needed; if one is, widening to `UInt64` is part of this change.
- Offsets stay UTF-16; nothing rewrites the text; typing never moves the view (DW-024: any new attribute values compare by value).
- Code spans, code blocks, links' destinations, math (`$…$`), footnote references (`[^1]`, which contains `^`) and raw HTML are never read as sub/superscript.
- Existing documents must not change unless they contain these syntaxes; in particular `~~x~~` strikethrough and every heading without `{…}` keep their current rendering and slugs.
- Parallel work: sibling branches are touching the inline-extension pass (extension pack, footnotes, LaTeX math), the preview-card overlay (native Mermaid) and the renderer. Keep edits narrow and additive so the coordinating merge stays small.
- Light: no new dependencies.

## Open questions

- **Single tilde.** Proposed: `~x~` is subscript when the run contains no whitespace (Pandoc's rule) and stays strikethrough otherwise (`~two words~`, GFM's reading), so GitHub-style single-tilde strikes keep working; `~~x~~` is always strikethrough. Alternative: single tilde is never strikethrough. The spec decides; the editor and export must give the same answer.
- **Superscript with spaces.** Pandoc requires escaped spaces (`^a\ b^`). Proposed: no unescaped whitespace inside `^…^`, and a `^` directly after `[` (footnotes) never opens one.
- **`[TOC]` spelling and scope.** Exactly `[TOC]`, or case-insensitive (`[toc]`)? Also `[[_TOC_]]` (GitLab) or `${toc}`? What if `[toc]: url` is defined (then it is a link to cmark)? Which heading levels does it list (all, like the sidebar)? Does it include headings above it?
- **Duplicate and invalid ids.** What happens when two headings claim the same `{#id}`, when an explicit id collides with another heading's slug, or when the id has characters an HTML id or fragment cannot carry?
- **The TOC card's form.** A native view (clickable rows, theme colours, no WebKit) or the existing HTML card machinery (which blocks all navigation)? The plan chooses; the spec states what the user sees and does.

## Decision

Accepted 2026-11-26. The open questions are settled in the spec.
