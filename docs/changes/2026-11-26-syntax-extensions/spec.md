---
type: spec
id: 2026-11-26-syntax-extensions
intent: ./intent.md
status: approved
approved: 2026-11-26
---

# Spec: extension-syntax pack

## Summary

Five extension syntaxes, each decided by one recogniser in `DownwriteCore` that both the editor (`MarkdownAnalyzer`) and the export (`DocumentRenderer`/`DocumentHTML`) call, so the two agree by construction:

1. `:shortcode:` emoji: GitHub's names. The editor shows the emoji while the caret is away and the shortcode while it touches it. The export emits the emoji character.
2. Definition lists: a term line followed by `: definition` lines. The term is bold, the definition is indented, and the `: ` hides while the caret is off the line. The export emits `<dl>`.
3. TOML front matter: `+++` … `+++` at the top behaves exactly like YAML `---` front matter.
4. More callout types: Obsidian's types and aliases through the same `CalloutSyntax.match`, plus a fold sign (`+`/`-`) after the marker, which is accepted and shown open.
5. CSV/TSV fences: shown as a read-only table card while the caret is outside the block, emitted as a `<table>` in export.

The file on disk is never changed. The source view (⌘/) shows plain text for all of it.

Open questions 2–6 of the intent are answered here with the intent's recommendations (Boss has not ruled on them yet). Approving this spec approves those answers: Q2 fold sign recognised and shown open, Q3 unknown types stay plain quotes, Q4 the full gemoji list, Q5 the PHP Markdown Extra common core, Q6 a read-only card whose first row is the header.

## Requirements

### 1. Emoji shortcodes

- **E1**: A shortcode is `:` + name + `:`, where the name is one of GitHub's gemoji aliases (letters, digits, `_`, `+`, `-`; matched case-sensitively, because gemoji names are lower case). It is recognised only in text, the same text the existing inline extensions scan: never in code spans, code blocks, front matter, raw HTML, link destinations, autolinks or bare URLs. Link text and image alt text count as text.
- **E2**: The character before the opening `:` and the character after the closing `:` must not be an ASCII letter or digit, so `a:b:c`, `10:30:45` and `foo:smile:bar` stay literal (`:smile::smile:` is two shortcodes). A name that is not in the table stays literal. A backslash before the opening colon (`\:smile:`) stays literal.
- **E3**: Editor. While the selection does not touch the shortcode (the inclusive rule every marker uses), the shortcode's characters are hidden (0.1 pt clear font, never deleted) and the emoji is drawn in their place at the surrounding font's size, on its baseline, with the advance of one emoji. While the selection touches it, the literal `:tada:` shows. Copy, find, undo, word count and the saved file all see the shortcode text.
- **E4**: Moving the caret into or out of a shortcode restyles that one shortcode's line and nothing else. Typing the closing `:` of a known name turns it into an emoji once the caret leaves it, and typing never moves the view (DW-024's stillness tests extended with a shortcode).
- **E5**: Export emits the emoji character (escaped like any text). Where the editor shows an emoji, the export has that emoji, and vice versa: one corpus is fed to both.
- **E6**: The contents sidebar and heading titles show the emoji as the editor does. Heading anchors (`HeadingAnchor`) are unchanged by this change: they keep coming from the title text as written, so existing `#fragment` links do not break.
- **E7**: The table is generated from gemoji's `db/emoji.json` (MIT) at a pinned release, kept as a data resource in `DownwriteCore` with a generator script in `scripts/`, and listed in `THIRD-PARTY-NOTICES.md` with its licence under `ThirdParty/` (`LicenseTests` stay green). Lookup is one hash-map hit per `:name:` candidate.

### 2. Definition lists

- **D1**: A paragraph (top level, or inside a quote or list item; never a table cell) is a definition list when:
  - its first line is a term, which is any non-blank line that does not itself start with a marker;
  - it has at least one definition line, which starts with `:` followed by one to four spaces or a tab, after the container's prefix and up to three spaces of indentation;
  - every definition line starts at a line break that is a direct child of the paragraph and is followed by a `Text` node beginning with that marker, so an emphasis or link that spans the line break means "not a definition list".
- **D2**: Lines before the first definition are terms (several terms may share definitions). Each definition runs from its marker line up to the next marker line or the paragraph's end. Lines without a marker continue it, whether indented or lazy. A blank line ends the paragraph as cmark already decides, and a second paragraph that is itself a definition list starts a new group. A blank line between a term and its `:` line is not supported: the `:` paragraph is then plain text (Pandoc's loose form is out of scope), and `~` markers are not supported.
- **D3**: Editor. Term lines get the body font in bold. Definition lines get a hanging indent of one indent step (the list indent), wrapped lines included. The `: ` marker hides while the selection does not touch its line, and shows in the marker colour while it does. Inline formatting inside terms and definitions works as in a paragraph.
- **D4**: Export. Consecutive definition-list paragraphs in the same container, separated only by blank lines, form one `<dl>`. Each term becomes a `<dt>` and each definition a `<dd>`, with inline content rendered as a paragraph's is. `PrintStyle` gives `dt` bold and `dd` an indent on the fixed light page.
- **D5**: A paragraph that is not a definition list is unchanged, for example `a: b`, `:smile: hi`, a line starting with `::`, or `: x` with no term above it. Table, setext-heading and list recognition are unchanged.

### 3. TOML front matter

- **T1**: `+++` on the first line (trailing spaces allowed), closed by the first following line that is exactly `+++`, is front matter: the same `FrontMatter` rule that handles YAML today, with the closing delimiter matching the opening one. YAML's `---` / `...` close only YAML, and `+++` closes only TOML.
- **T2**: It behaves exactly as YAML front matter does: `.frontMatter` line kind and span in the editor (dimmed, never parsed as Markdown), cut from export, and refused by image placement. An unclosed `+++` is ordinary text.

### 4. More callout types

- **C1**: `CalloutKind` gains Obsidian's types. The GitHub five keep their own kinds, colours and icons. These are the new kinds and their aliases, all in any ASCII letter case:

  | Kind | Aliases |
  | --- | --- |
  | abstract | summary, tldr |
  | info | |
  | todo | |
  | success | check, done |
  | question | help, faq |
  | failure | fail, missing |
  | danger | error |
  | bug | |
  | example | |
  | quote | cite |

  In addition, `hint` is an alias of tip and `attention` is an alias of warning. (In Obsidian `important` and `caution` are aliases of tip and warning, but GitHub treats them as types of their own, and Downwrite keeps GitHub's reading.)
- **C2**: The label is the kind's name ("Question" for `[!faq]`), in the editor, in export and in the VoiceOver announcement ("Question callout").
- **C3**: An optional fold sign `+` or `-` directly after `]` is part of the marker, and it hides with it. The callout is shown open in the editor and in export: folding a callout is not in this change. Anything else after `]` still means "not a callout", and every other rule of DW-006's R1–R4 is unchanged.
- **C4**: An unknown name (`[!FOO]`) stays a plain quote.
- **C5**: Colours. Every new kind gets a hue and goes through the same `Palette.calloutColor` (no new stored theme field). Kinds may share a hue as they do in Obsidian (info and todo share note's blue, failure/danger/bug are reds). Each kind keeps the 4.5:1 floor in built-in themes and 3:1 in imported ones. The GitHub five's pairwise-distinctness test is unchanged.
- **C6**: Icons. Every kind has its own SF Symbol, and the 15 symbols are pairwise different (extending `CalloutIcon`'s test), so the type never depends on colour alone.
- **C7**: Fixture. `Tests/Fixtures/callouts.md` changes on purpose in three rows: `unknown` becomes `[!FOO]` (still plain), and `plus` and `minus` become `callout note`. Rows are added for every alias and for a fold sign with a title (`> [!faq]- Why?`). Every other row keeps its expected result.

### 5. CSV/TSV fences

- **V1**: A fenced code block whose info string's first word is `csv` or `tsv` (ASCII, any case) and whose body is not blank is a data table. `csv` is parsed per RFC 4180: comma separator, quoted fields, `""` inside quotes, and line breaks inside quotes. `tsv` splits on tabs, and quotes are literal. A trailing empty line is ignored and ragged rows are padded to the widest row.
- **V2**: The first row is the header. Cells are plain text, not Markdown, and are escaped in export.
- **V3**: Limits: a block of more than 2,000 rows, 64 columns or 256 KB of source is not a data table. It stays a plain code block in both editor and export, so neither side ever truncates.
- **V4**: Editor. While the selection is outside the block, the fence source collapses and a read-only card shows the table, using the preview-card path that Mermaid, image and HTML cards use (reserved height, debounced re-render, hidden in folded lines and in the source view). The card's look follows the theme and font, and a table wider than the column is reduced to fit the column. Moving the caret into the block shows the source. The card has no editing, sorting or selection.
- **V5**: Export. A `<table>` with a `<thead>` row and a `<tbody>`, the same markup a GFM table gets, so `PrintStyle`'s paper layout for tables applies to it unchanged. The table HTML is built by one Core function that the editor card also uses.
- **V6**: A malformed CSV, such as an unterminated quote, is still a table: the unterminated field runs to the end of the block, as most CSV readers do, and no input makes the parser fail or hang (random-input tests).

### Cross-cutting

- **X1**: Each feature has one Core recogniser with Linux unit tests and a shared corpus that is fed to both the analyzer and the renderer, with the same answer required from each (as `CalloutTests` does). The fixtures are new files in `Tests/Fixtures/`, except callouts, which extends `callouts.md`.
- **X2**: Typing stability (DW-024): a restyle after an edit or a caret move writes only the changed runs. Every new attribute value compares by value.
- **X3**: The sanitiser's adversarial tests stay green. No new code dependency: the emoji table is data.
- **X4**: The source view, folding (lines hidden by a fold draw no emoji, card or definition indent), the table/diagram overlays, the contents sidebar and external-change reload all behave as today around the new constructs.
- **X5**: `StyleFlags` is full. If a new flag is needed, the plan widens it to `UInt64` together with `runs(in:selection:)`, behind tests that prove the existing flags are unchanged.

## Behaviour details (reference cases)

| Input | Editor (caret away) | Export |
| --- | --- | --- |
| `Party :tada:` | Party 🎉 | `Party 🎉` |
| `` `:tada:` `` | code `:tada:` | `<code>:tada:</code>` |
| `at 10:30:45` | literal | literal |
| `:not_a_name:` | literal | literal |
| `Apple`<br>`: A fruit` | **Apple** / indented "A fruit" | `<dl><dt>Apple</dt><dd>A fruit</dd></dl>` |
| `Term`<br>`:no space` | plain paragraph | `<p>` |
| `+++`<br>`title = "x"`<br>`+++` | dimmed front matter | nothing |
| `> [!faq]- Why?`<br>`> body` | Question callout, title "Why?" | `callout callout-question` |
| ```` ```csv ```` `a,b` / `1,"x,y"` ```` ``` ```` | card: header a, b; row 1, x,y | `<table>` |

## Out of scope

Foldable callouts that actually collapse, unknown callout types shown as notes, an emoji picker or autocompletion, custom emoji, Pandoc's loose definition lists and `~` markers, editable CSV grids, CSV export to file, and Markdown inside CSV cells.

## Risks

- Drawing an emoji over hidden shortcode text is new: the callout label and checkbox are the precedent. Caret movement across a hidden shortcode and the VoiceOver reading (which hears the shortcode) are covered by hand checks plus `EditorBehaviourTests`.
- Five sibling branches edit `MarkdownAnalyzer`, `DocumentRenderer`, `InlineExtensions` and the card machinery. The plan keeps each feature in its own new Core file and keeps the edits to shared files small.

## Corrections (approved with the plan, 2026-11-26)

Boss approved these with `plan.md` ("Spec corrections proposed"); they override the requirements they name.

1. **E7:** the emoji data ships as a generated Swift source file (`EmojiTable.swift`, one string literal) from the same pinned gemoji file, not as a SwiftPM data resource.
2. **E5:** in a table shown as Markdown source (inside a quote or list, or a grid in "Edit as Markdown") the editor shows the literal `:tada:` while the export has 🎉, as it already does for `**bold**`.
3. **D1:** the first paragraph of a callout is never a definition list; later paragraphs of a callout can be.
4. **E5:** two contrived inputs may differ between editor and export and are pinned by tests, not fixed: a `*`/`_` directly against a shortcode, and a shortcode inside a reference link's label.
5. **V1:** all trailing empty lines of a CSV/TSV block are ignored, not only the last one.
6. **V4:** the editor card shows at most 200 rows × 30 columns: a bigger table shows its header, its first 200 rows and first 30 columns, and a footer line ("Showing 200 of 1,999 rows and 30 of 64 columns"). The export stays complete (`<table>` with every row and column). Coordinator/Boss instruction, 2026-11-26.
