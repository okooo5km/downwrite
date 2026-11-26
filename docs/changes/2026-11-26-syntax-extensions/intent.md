---
type: intent
id: 2026-11-26-syntax-extensions
title: Extension-syntax pack (emoji shortcodes, definition lists, TOML front matter, more callouts, CSV/TSV tables)
track: feature
status: accepted
raised: 2026-11-26
accepted: 2026-11-26
backlog: "none yet: the Todoist backlog was not reachable from this session; a DW key is owed"
---

# Extension-syntax pack

## Problem

Notes written for GitHub, Obsidian, Hugo/Zola and Pandoc use extension syntax that Downwrite shows as raw text, in the editor and in print/PDF/HTML export alike. A search of `Sources/` on 2026-11-26 finds no handling for any of these:

1. **`:shortcode:` emoji** (`:tada:`, `:+1:`). GitHub renders them; Downwrite shows the literal shortcode.
2. **Definition lists** (PHP Markdown Extra / Pandoc): a `Term` line followed by one or more `: definition` lines. cmark has no such block, so it is one paragraph with a literal colon.
3. **TOML front matter** (`+++` … `+++`, Hugo and Zola). Only YAML `---` is recognised (`FrontMatter.endLine` in `InlineExtensions.swift`); a `+++` block is parsed as body text, so its `key = "value"` lines show as paragraphs and can turn into setext headings or tables.
4. **More callout types.** `CalloutSyntax` (`Callouts.swift`) accepts GitHub's five (NOTE, TIP, IMPORTANT, WARNING, CAUTION). Obsidian's set (abstract/summary/tldr, info, todo, success/check/done, question/help/faq, failure/fail/missing, danger/error, bug, example, quote/cite, and its own note/tip/hint/important/warning/caution/attention) and foldable `[!NOTE]+` / `[!NOTE]-` show as a plain quote with literal text. (DW-006 left these out on purpose; this change reopens them.)
5. **CSV/TSV fences** (```` ```csv ````, ```` ```tsv ````). They show as a plain code block; several editors render them as a table.

## Proposed outcome

- **Emoji:** a known shortcode outside code, links, URLs and HTML shows as its emoji while the caret is outside it and as the literal `:shortcode:` while the caret touches it (the usual reveal rule). Export emits the emoji character. Unknown shortcodes and ones that look like times (`10:30:45`) stay literal. The table is GitHub's (gemoji, MIT) bundled as data, with its licence in `ThirdParty/` and `THIRD-PARTY-NOTICES.md`.
- **Definition lists:** a term line followed by `: definition` lines (and indented continuation lines) is styled as a term (bold) and an indented definition with the `: ` marker hidden while the caret is outside it. Export emits `<dl><dt>…</dt><dd>…</dd></dl>`; inline formatting inside terms and definitions works as in a paragraph.
- **TOML front matter:** `+++` on the first line closed by the next `+++` line is front matter exactly like YAML today: dimmed in the editor, never parsed as Markdown, cut from export.
- **Callouts:** Obsidian's types and aliases are recognised by the same single `CalloutSyntax.match`, each alias mapping to a canonical kind with its own label, icon and colour; `+`/`-` right after `]` is accepted. Every row of `Tests/Fixtures/callouts.md` keeps its expected result, unless the spec changes a row on purpose (for example a row that today asserts an Obsidian name is *not* a callout).
- **CSV/TSV:** a ```` ```csv ```` / ```` ```tsv ```` fence shows as a read-only table card while the caret is outside the block (the source collapses, like Mermaid and image cards) and as source while the caret is inside. Export emits a `<table>` with the first row as header. Quoted fields (RFC 4180) are parsed.
- Editor and export agree by construction for every item: one recogniser in `DownwriteCore` is called from both `MarkdownAnalyzer` and `DocumentRenderer`/`DocumentHTML`, as `CalloutSyntax`, `FrontMatter` and `TableTails` already are.
- The file on disk is never changed. The source view (⌘/) shows plain text for all of it.

## Affected users and systems

Anyone opening notes from Obsidian vaults, Hugo/Zola sites, Pandoc documents or GitHub READMEs with emoji.

- `DownwriteCore`: `InlineExtensions.swift` (front matter, inline scan), `Callouts.swift`, `MarkdownAnalyzer`, `Analysis.swift` (new records: definition lists, CSV blocks), `DocumentRenderer`/`DocumentHTML`/`PrintStyle`, new `Emoji` data + lookup, a CSV parser. Linux tests for each.
- `Sources/Downwrite`: `MarkdownStyler` (emoji display, definition-list indent and marker), `DWLayoutManager`/`CalloutIcon` (new icons), `DiagramOverlay`/`DiagramView` or `TableOverlay` (the CSV card), resource bundling for the emoji table.
- `StyleFlags` is a full `UInt32` (bits 30/31 went to callouts). Emoji and definition-list markers need flags, so this change probably widens `StyleFlags` and `runs(in:selection:)` to `UInt64`, or reuses existing flags. To be settled in the plan.

## Constraints

- Project rules: Markdown decisions in Core, tested on Linux; UTF-16 offsets; hiding is the 0.1 pt clear font, never deleting text; reveal is inclusive of both boundaries; output depends only on the text and the files it refers to; sanitiser tests stay green; no new code dependencies (the emoji table is data, not a library); every attribute value compares by value (DW-024's `StyleDiff`).
- **Showing an emoji in place of `:tada:` is not a hide.** The shortcode is longer than the emoji and the editor never changes text, so the emoji has to be drawn (like the checkbox or callout label: a mark on the first character, the rest hidden, `.kern` for the width). That is the riskiest piece for typing stability and caret movement.
- **Parallel sessions.** Five sibling branches touch the same files: footnotes and sup/sub/heading-ids/[TOC] change `MarkdownAnalyzer`, `DocumentRenderer` and `InlineExtensions`; syntax highlighting changes code-fence styling (the CSV fence is a fenced block too); native Mermaid changes the preview-card machinery the CSV card would reuse. Merge conflicts are expected; this branch should keep its changes in new files where it can and touch shared ones minimally.
- Performance: the emoji scan runs on every analysis; a lookup must be a hash map hit per `:word:` candidate, nothing per character beyond the existing inline scan.

## Open questions

1. **Split?** The five items are independent. My recommendation is two changes in sequence on this branch:
   - **A (small, mostly Core):** TOML front matter, more callout types + foldable markers, emoji shortcodes.
   - **B (larger, new blocks):** definition lists and CSV/TSV cards. Both add a block kind to analyzer and export, and the CSV card adds an overlay; they collide most with the Mermaid and syntax-highlight branches, so starting them after those merge is cheaper.
   Or one change with all five, as briefed.
2. **Foldable callouts:** recognise `+`/`-` and ignore it (always shown open, export open), or make `-` start collapsed in the editor (a fold region, display state only) and in export (`<details>`)? Recommendation: recognise and render open in this change; folding is a separate change.
3. **Unknown callout types:** Obsidian shows any `[!word]` as a note-styled callout with that word as label. Keep today's rule (unknown = plain quote) or follow Obsidian? Recommendation: keep today's rule, so GitHub and Downwrite agree.
4. **Emoji set:** GitHub's full gemoji list (~1,800 names, ~60 KB as data) or a smaller common subset? Recommendation: full list, it is what users copy from GitHub.
5. **Definition-list details:** Pandoc allows `~` as a marker, a blank line between term and definition, and multiple paragraphs in a definition. Scope to `:` only, no blank line, continuation lines indented? Recommendation: yes, the PHP Markdown Extra common core.
6. **CSV card:** editable grid like GFM tables (`TableOverlay`) or read-only card? Brief says read-only; confirm. Also: is the first row always a header?

## Decision

Accepted on 2026-11-26 as a feature. On open question 1 Boss chose "All five at once": one change, not the A/B split. Questions 2–6 carry forward to the spec, which answers them with the recommendations above for approval.
