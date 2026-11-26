---
type: intent
id: 2026-11-26-syntax-highlight
title: Syntax highlighting in fenced code blocks
track: feature
status: accepted
raised: 2026-11-26
accepted: 2026-11-26
backlog: "DW-003 (docs/ROADMAP.md#dw-003--syntax-highlighting-in-code-blocks)"
---

# Syntax highlighting in fenced code blocks

## Problem

Roadmap item DW-003. Fenced code is shown in one monospaced colour, so it looks unfinished next to the themed cards around it, and anyone writing READMEs, documentation or tutorials expects ` ```swift ` to colour the code. Checked on 2026-11-26: `MarkdownAnalyzer.codeBlock` (`MarkdownAnalyzer.swift:452`) computes the fence language, uses it only to recognise `mermaid` and drops it; `MarkdownStyler.lineLook` gives every code line `palette.codeText`; `DocumentRenderer.codeBlock` (`DocumentRenderer.swift:182`) writes `<pre><code>` with no language class, and `DocumentHTMLTests.testTheInfoStringIsNotShown` pins that. `Palette` has no token colours, and `StoredTheme` keeps only the 13 converted palette colours of an imported VS Code theme: its `tokenColors` are thrown away at import.

## Proposed outcome

- A fenced code block whose info string names a supported language shows its code coloured by token kind (comments, strings, numbers, keywords, types, function names, constants, tags and attributes, and so on) in the editor.
- The colours come from the active theme. Every built-in theme has token colours that suit it. A VS Code theme imported after this change uses its own `tokenColors`. A theme imported before it still shows highlighted code (colours derived from its palette) and gets its own colours when it is imported again.
- An unknown language, no language, an indented code block and a Mermaid block look exactly as they do today.
- Typing in or near a code block never moves the view and costs about what it costs today: only the block that changed is tokenised again, and the restyle still writes only the runs whose attributes changed (DW-024).
- Print, PDF and HTML export carry the highlighting: `<code class="language-x">` and coloured spans, on the fixed light page, from the document text alone.
- The Markdown source view (⌘/), folded lines, the copy control, selection drawing and the code card are unchanged. The copied text is unchanged.
- Token colours are legible in every built-in theme and every imported theme (the contrast floors of `ThemeCatalogTests` and `VSCodeThemeTests`, including the 300 random themes, extended to the new colours).
- Not in this change: highlighting inline code spans, front matter, raw HTML blocks or math; a language picker or line numbers; a setting to turn highlighting off (see the open questions); semantic accuracy beyond what a lexer can see.

## Approach researched

Research on 2026-11-26 (repository facts from the GitHub API; nothing was built):

| Option | Finding |
| --- | --- |
| Hand-written lexers in `DownwriteCore` | No dependency, runs on Linux, cheap to run per block. Lexer-level accuracy only, and the keyword lists are ours to maintain. No maintained multi-language pure-Swift library exists to reuse: Splash (MIT) is Swift-only and dormant since 2021, Sourceful and SyntaxKit are abandoned. |
| tree-sitter (`swift-tree-sitter`, BSD-3-Clause, plus one grammar per language) | Accurate and incremental, but the generated parsers are large (measured `parser.c`: C++ 25.9 MB, PHP 8.7 MB, Rust 7.6 MB, Swift 6.5 MB), so twenty languages mean tens of megabytes of C source and twenty licences to audit. Against "keep the app light". |
| A TextMate grammar engine | Would match VS Code scopes exactly, but no maintained Swift engine exists and the grammars need Oniguruma (a C dependency of its own); `NSRegularExpression` cannot run them. |
| highlight.js and other JavaScript highlighters | Excluded: no JavaScript or WebKit at highlight time. |

**Recommendation:** hand-written lexers in `DownwriteCore`: one small engine and a compact definition per language family (C-like, hash-comment scripting, markup, data and line-based formats), each token tagged with a TextMate scope so the existing `VSCodeTheme` scope matcher resolves colours for imported themes. It is the only option that meets every constraint at once (light, permissive, Linux-testable, no JavaScript, cheap enough to run per edited block). The spec fixes the language list and the token kinds; the plan fixes the engine.

## Affected users and systems

Anyone who writes or reads code in Markdown: READMEs, documentation, tutorials, notes.

Parts of the system involved (as known now, to be confirmed in the spec and plan):

- `DownwriteCore`: a new highlighter (lexers, token kinds, language aliases); `MarkdownAnalyzer.codeBlock` and `CodeBlockInfo` (the language has to be recorded, and where the code sits on each line inside a quote or list item); `Palette`/`Themes.swift` (token colours per theme); `VSCodeTheme.convert` and `StoredTheme` (keep token colours of an imported theme without making old stored themes unreadable: a missing required key drops the file today); `DocumentRenderer.codeBlock` and `PrintStyle`.
- `Sources/Downwrite`: `MarkdownStyler.applyLine` (the one place both `styleAll` and `style(lines:)` pass through), a per-block token cache, `ThemeStore`.
- Tests that pin today's behaviour and change with it: the `<pre><code>` strings in `DocumentHTMLTests` and others, `testTheInfoStringIsNotShown`, `PrintStyleTests`, `ThemeLibraryTests.testStoredThemesStillWriteExactlyThePaletteKeys`.
- `README.md`, `docs/ROADMAP.md`, and `FEATURE-LIST.md` once it ships.

## Constraints

- The highlighter lives in `DownwriteCore`, pure Swift, unit-tested on Linux. The app target only maps tokens onto attributes. No new dependency.
- Offsets are UTF-16. Hidden markers (fence lines, `> ` inside a quoted block) are never coloured.
- Typing never moves the view (DW-024): every path (`styleAll`, `style(lines:)`) must produce identical attributes (`TypingStabilityTests.testRestyleMatchesAFreshStyle`), colours must compare by value, and a keystroke re-tokenises only the block it changed. The timing ratios in `StylerTests` stay green, with a fixture that has code blocks.
- A lexer must be linear in the block's length and must never hang or crash on hostile or half-typed input (unterminated strings and comments, a 1 MB line).
- Source view stays one plain run, folded lines keep exactly their three attributes, and collapsed Mermaid sources are not tokenised.
- Export depends only on the text: light palette, never the window's theme. Renderer output still passes `HTMLSanitizer`, and its adversarial tests stay green.
- `StyleFlags` is full (`UInt32`), so token kinds must not be new flags.
- Five sibling changes are being built in parallel on other branches (native Mermaid, math, footnotes, sup/sub and heading ids, an extension pack), and all touch `MarkdownAnalyzer`, `MarkdownStyler` or `DocumentRenderer`. Keep the edits to shared files small and local to the code-block paths.

## Open questions

1. **Which languages?** Proposed first set: Swift, Objective-C, C, C++, Java, Kotlin, Go, Rust, JavaScript, TypeScript (and JSX/TSX as their base), Python, Ruby, PHP, Bash/sh/zsh, JSON, YAML, TOML, HTML, XML, CSS, SQL, Markdown, diff. More, fewer, or a different set?
2. **Where do built-in themes get token colours?** Hand-picked per theme (Catppuccin and Radix have published palettes; Downwrite's own needs designing) or derived from existing roles like the callout colours. Hand-picked looks better and is the proposal; derived is the fallback for old stored themes.
3. **How many token kinds?** A short fixed set (about ten) keeps palettes and floors manageable; VS Code themes distinguish many more scopes.
4. **Editing the stored theme format.** Proposed: an optional key for token colours, so version 1 files still load. Should an already imported theme be upgraded silently when its source file is still where it was, or only by importing again?
5. **Export markup.** Classes (`hljs`-style names, styled by `PrintStyle`) or inline `style` colours? Classes keep the HTML small and let a reader restyle it; the sanitiser keeps both.
6. **Fence line.** Does the language name on a revealed fence line get any treatment, and does an exported block show its language? Proposed: no to both.
7. **A setting to turn highlighting off?** Proposed: none in this change.
8. **Unclosed fence while typing.** A block with no closing fence runs to the end of the document, so typing ` ``` ` recolours everything below until it is closed (the auto-closing fence helper makes this rare). Accept, or cap?

## Decision

Accepted on 2026-11-26 as a feature, so the next stage is the spec. The open questions above carry forward to it, and the spec answers them for approval.
