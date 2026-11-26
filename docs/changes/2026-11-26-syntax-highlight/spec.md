---
type: spec
id: 2026-11-26-syntax-highlight
intent: ./intent.md
status: approved
approved: 2026-11-26
---

# Spec: Syntax highlighting in fenced code blocks

## Summary

A fenced code block whose info string names one of 23 supported languages shows its code coloured by token kind, in the editor and in print, PDF and HTML export. The tokens come from hand-written lexers in `DownwriteCore` (no dependency), the colours from the active theme: built-in themes carry hand-picked token colours, a VS Code theme imported from now on keeps its own `tokenColors`, and everything else gets colours derived from its palette. Only a block whose text changed is tokenised again, and the restyle still writes only changed runs.

## Requirements

Languages and tokens (all in `DownwriteCore`, tested on Linux)

- **R1** — The language of a fenced block is the first word of its info string (cut at a space, tab or `{`, as today), compared in ASCII case-insensitively against the alias table in *Behaviour details*. 23 languages are supported: Swift, Objective-C, C, C++, Java, Kotlin, Go, Rust, JavaScript, TypeScript, Python, Ruby, PHP, Shell, JSON, YAML, TOML, HTML, XML, CSS, SQL, Markdown, diff. `jsx` and `tsx` are read as JavaScript and TypeScript.
- **R2** — A block with no language, an unknown language, `mermaid`, an indented code block, a block over 100,000 UTF-16 units, and a code block in a table cell get no tokens and look exactly as today.
- **R3** — One function takes a language and the block's code and returns tokens: a UTF-16 range in the code and one of 13 kinds: `comment`, `string`, `number`, `keyword`, `type`, `function`, `constant`, `property`, `tag`, `attribute`, `meta`, `inserted`, `deleted`. Tokens are sorted, never overlap, never split a surrogate pair and never cover a line break alone. Text with no token (identifiers, punctuation, operators) keeps the ordinary code colour.
- **R4** — What each language must get right is the per-language table in *Behaviour details* (line and block comments, the string forms including multi-line ones, numbers, the keyword list, and the heuristics for types and functions). It is lexer-level: no parsing, no name resolution.
- **R5** — A lexer never fails. Any input (unterminated strings and comments, half-typed code, binary rubbish, a 100,000-unit single line) returns tokens in time linear in the length; a fuzz test over random mutations of each language's fixture checks the R3 invariants, and a scaling test asserts that 4× the input costs at most 8× the CPU time.
- **R6** — `MarkdownAnalysis.codeBlocks` records each block's language word (as written, lower-cased) and enough to place each code line in the document, so code inside a block quote or a list item is coloured and its `> ` prefix and indentation are not. If a block's code cannot be placed line for line (the plan lists the cases, such as a tab that cmark partly expands), the block gets no tokens.

Editor

- **R7** — Code lines of a supported block show each token in its kind's colour for the active theme; `comment` is colour only (the plan measured that an italic monospaced font changes the width of some fallback characters). Font, size, line height, indents and the card are unchanged, so highlighting never changes a line's geometry.
- **R8** — Fence lines are unchanged, hidden or revealed: the language word gets no treatment.
- **R9** — Every styling path gives the same attributes: a whole-document restyle, a restyle of some lines and a fresh style agree run for run (`TypingStabilityTests.testRestyleMatchesAFreshStyle`, with code blocks in its fixture). Colours are cached objects that compare by value, so a restyle that changes nothing writes nothing.
- **R10** — Tokens are cached per block by language and code text. An edit tokenises only blocks whose code changed; an edit elsewhere in the document tokenises nothing, and moving the caret tokenises nothing. A test counts lexer runs through a seam.
- **R11** — Typing inside a block rewrites only the runs whose colour changed. Typing a character that does not change any later token (a letter inside an identifier) edits only its own line; opening an unterminated block comment or string may recolour the rest of that block and nothing outside it.
- **R12** — Cost: with a fixture of the size `StylerTests` uses and one tenth of it in code blocks, the existing ratio tests stay green, and a keystroke in body text costs at most 1.25× the same keystroke with highlighting unavailable (all blocks unknown-language), measured in the same run in thread CPU time. The build records the measured ratio and runs a mutation that makes applying colours more expensive to see the test fail. The cache itself is proven by R10's counting, not by this ratio (amended 2026-11-26 at the plan's approval: lexing is too cheap next to a keystroke for "no cache" to move the ratio).
- **R13** — The source view (⌘/) stays one plain monospaced run. Folded lines keep exactly their collapse attributes. Hidden fence lines and collapsed Mermaid sources are untouched. Selection drawing, the copy control and the copied text are unchanged.
- **R14** — Switching theme or appearance, importing or removing a theme, repaints code in the new colours without tokenising again.

Colours

- **R15** — A `TokenColors` value (13 colours, one per kind) belongs to every palette. The six built-in themes each define one by hand: Catppuccin Latte and Mocha from Catppuccin's published syntax assignments, Radix from Radix scales, Downwrite light and dark designed for this change (values in the plan, shown to the user in a rendered sample before the build).
- **R16** — `VSCodeTheme.convert` fills `TokenColors` from the theme's `tokenColors` through the existing scope matcher, trying the scopes listed per kind in *Behaviour details* in order; a kind the theme does not colour falls back to the derived colour. Colours are flattened over the code background.
- **R17** — `TokenColors.derived(from: Palette)` is a pure function used for any palette without its own: fixed hues mixed toward `codeText`, in the manner of `Palette.calloutColor`.
- **R18** — A stored imported theme keeps its token colours in a new optional `tokens` object beside `colors`. A version 1 file without it loads as today and gets derived colours; `colors` still holds exactly the 13 palette keys. An unknown or malformed entry in `tokens` falls back to the derived colour for that kind and never drops the theme. Nothing is upgraded silently: importing the theme again is how an old one gets its own colours.
- **R19** — Legibility against the palette's `codeBackground`, asserted for all six built-in themes, the hostile theme and the 300 random themes: `comment` at least 3.0, every other kind at least 4.5. Imported and derived colours are nudged with `ensuringContrast` to meet it. In every built-in theme `comment`, `string`, `keyword`, `number` and `function` are pairwise distinct from each other and from `codeText` (metric and floor fixed in the plan from the chosen values).

Export

- **R20** — A fenced block with a language word made only of `A–Z a–z 0–9 + # . _ -`, at most 32 characters, is written `<pre><code class="language-x">` with the word lower-cased, whether or not the language is supported. Any other block is `<pre><code>` as today. Mermaid blocks are unchanged.
- **R21** — For a supported block each token is `<span class="tok-KIND">…</span>` around the escaped text; everything else is escaped text as today. Stripping the tags from the result gives exactly today's output for that block (a test asserts it for every fixture). The language is not shown as text.
- **R22** — `PrintStyle` colours `.tok-*` from the Downwrite light theme's `TokenColors`, whatever theme the window uses; `comment` is italic. Export output depends only on the text. The markup passes `HTMLSanitizer` unchanged, and its adversarial and random-mutation tests stay green.
- **R23** — The editor and the export use the same function (R3), so they agree by construction; a test feeds each language's fixture to both and compares the token lists.

Does not change

- **R24** — The file on disk, word count, the contents sidebar, folding, the copy control, table and diagram overlays, callouts, external-change reload, and every block R2 lists.

## Out of scope

- Inline code spans, front matter, raw HTML blocks, math, and the Mermaid source.
- Nested languages: `<script>` and `<style>` bodies in HTML are plain, code inside Markdown fences in a `markdown` block is plain, PHP outside `<?php … ?>` is plain, template-literal and string interpolations are part of the string.
- A language picker, a language label on the card or in the export, line numbers, a setting to turn highlighting off, user-defined languages.
- Semantic colouring (knowing that a name is a type because it was declared as one).
- Upgrading already imported themes without importing them again.
- A `FEATURE-LIST.md` row, owed once the feature is tagged in a release.

## Design

### Interfaces

`DownwriteCore` (new file group `Highlight/`):

```swift
public enum TokenKind: UInt8, CaseIterable, Sendable { case comment, string, number, keyword, type, function, constant, property, tag, attribute, meta, inserted, deleted }
public struct CodeToken: Equatable, Sendable { public var range: NSRange; public var kind: TokenKind }
public enum CodeLanguage: String, CaseIterable, Sendable { … public init?(infoWord: String) }
public enum Highlighter { public static func tokens(_ code: String, language: CodeLanguage) -> [CodeToken] }
public struct TokenColors: Equatable, Sendable { public subscript(kind: TokenKind) -> RGBA; public static func derived(from: Palette) -> TokenColors }
```

- `Palette` gains `tokens: TokenColors` (how it is defaulted so the 13-field initialisers keep compiling is the plan's choice).
- `CodeBlockInfo` gains `language: String` and the per-line placement of R6.
- `StyleFlags` is not touched: token colour is applied from the token list, not from flags.
- App: `MarkdownStyler` holds the token cache (language + code → tokens mapped to document ranges for the current analysis) and applies `.foregroundColor` in `applyLine` after the run loop, which both styling paths share.

### Data

Stored theme JSON gains optional `"tokens": { "comment": "#RRGGBB", … }`. `version` stays 1: old builds ignore the key, new builds accept its absence.

### Files and components involved

- New: `Sources/DownwriteCore/Highlight/*` (engine, language definitions, `TokenColors`), `Tests/DownwriteCoreTests/Highlight*Tests.swift`, `Tests/Fixtures/highlight/<language>.txt` (code plus expected tokens).
- Changed, Core: `MarkdownAnalyzer.codeBlock`, `Analysis.swift` (`CodeBlockInfo`), `Palette.swift`, `Themes.swift`, `VSCodeTheme.swift`, `DocumentRenderer.codeBlock`, `PrintStyle.swift`.
- Changed, app: `MarkdownStyler.swift`, `EditorView.swift` only if the cache needs a hook, `ThemeStore.swift` only if the store writes the new key itself, `ThemePreview` (a coloured sample line).
- Tests changed: the pinned `<pre><code>` strings where a language is present, `testTheInfoStringIsNotShown` (now: not shown as text), `PrintStyleTests`, `ThemeLibraryTests`, `ThemeCatalogTests`, `VSCodeThemeTests`, `StylerTests`, `TypingStabilityTests`, the self-test (a step that opens a document with code and checks colours on the attributes).
- Docs: `README.md`, `docs/ROADMAP.md`, `CLAUDE.md` (an architecture paragraph), `THIRD-PARTY-NOTICES.md` only if Catppuccin or Radix syntax colours need a notice beyond the existing ones.

### Behaviour details

Aliases (info word → language):

| Language | Words |
| --- | --- |
| Swift | `swift` |
| Objective-C | `objc`, `objective-c`, `objectivec`, `obj-c`, `m`, `mm` |
| C / C++ | `c`, `h` / `cpp`, `c++`, `cc`, `cxx`, `hpp` |
| Java / Kotlin | `java` / `kotlin`, `kt`, `kts` |
| Go / Rust | `go`, `golang` / `rust`, `rs` |
| JavaScript / TypeScript | `javascript`, `js`, `jsx`, `mjs`, `cjs`, `node` / `typescript`, `ts`, `tsx` |
| Python / Ruby / PHP | `python`, `py`, `python3` / `ruby`, `rb` / `php` |
| Shell | `bash`, `sh`, `zsh`, `shell`, `console` |
| JSON / YAML / TOML | `json`, `jsonc`, `json5` / `yaml`, `yml` / `toml` |
| HTML / XML | `html`, `htm`, `xhtml`, `vue`, `svelte` / `xml`, `svg`, `plist`, `xsd`, `xsl` |
| CSS / SQL | `css`, `scss`, `less` / `sql`, `mysql`, `postgresql`, `postgres`, `sqlite`, `plsql` |
| Markdown / diff | `markdown`, `md` / `diff`, `patch` |

Kinds, and the VS Code scopes tried in order for R16:

| Kind | Used for | Scopes |
| --- | --- | --- |
| comment | comments, doc comments | `comment` |
| string | strings, characters, heredocs, regex literals, Markdown code | `string` |
| number | numeric literals | `constant.numeric` |
| keyword | reserved words, Markdown heading marks, SQL keywords | `keyword`, `storage.type`, `storage` |
| type | built-in type names, capitalised identifiers where the language's convention makes that a type | `entity.name.type`, `support.type`, `entity.name.class`, `support.class` |
| function | an identifier directly before `(` that is not a keyword, declared function names | `entity.name.function`, `support.function` |
| constant | `true`, `false`, `nil`/`null`/`None`, escapes are not separate | `constant.language`, `constant` |
| property | JSON, YAML and TOML keys, CSS property names, TOML table names | `support.type.property-name`, `variable.other.property`, `meta.object-literal.key`, `variable` |
| tag | HTML/XML tag names, CSS element selectors | `entity.name.tag` |
| attribute | HTML/XML attribute names, CSS class/id selectors | `entity.other.attribute-name` |
| meta | preprocessor lines, `@attributes` and decorators, shell variables, PHP tags, diff hunk headers | `meta.preprocessor`, `entity.name.function.decorator`, `storage.modifier`, `keyword.other` |
| inserted / deleted | diff `+` / `-` lines | `markup.inserted` / `markup.deleted` |

Per-language rules the fixtures must cover (the plan turns each row into fixture cases):

- C family (C, C++, Objective-C, Java, Kotlin, Go, Rust, Swift, JavaScript, TypeScript, PHP): `//` and `/* */` (nested in Swift, Kotlin and Rust); `"…"` with backslash escapes, `'…'`; raw and multi-line forms per language (Swift `"""` and `#"…"#`, Kotlin `"""`, Go and JS backticks, Rust `r#"…"#`, C++ `R"(…)"`, Java text blocks); numbers with `0x`, `0b`, `_` separators, exponents and suffixes; `#` preprocessor lines in C, C++ and Objective-C; `@` attributes and annotations; a JavaScript regex literal only where a value can start (after `(`, `,`, `=`, `:`, `[`, `!`, `&`, `|`, `?`, `{`, `}`, `;`, `return` or at the start), otherwise `/` is division; Rust lifetimes are not characters.
- Python: `#`; single, double and triple quotes with `r`, `b`, `f` prefixes; decorators; `def` and `class` names.
- Ruby: `#`, `=begin`/`=end`; strings, symbols (`:name` as constant), heredocs by terminator.
- Shell: `#` (not inside a word, not `$#`); single, double and `$'…'` strings; `$VAR`, `${…}`; heredocs by terminator; a leading `$ ` or `# ` prompt in `console` is not special.
- JSON: keys as property, strings, numbers, `true`/`false`/`null`; `//` and `/* */` accepted.
- YAML: `#`, keys, quoted strings, numbers and booleans as plain scalars, `---`, anchors and tags as meta, block scalars `|` `>` as string by indentation.
- TOML: `#`, `[table]`, keys, the four string forms, numbers, dates as number, booleans.
- HTML/XML: comments, tags, attributes, attribute values, `<!DOCTYPE>` and `<?…?>` as meta, CDATA as string, entities as constant.
- CSS: comments, selectors, property names, strings, numbers with units, `#hex` as number, at-rules as keyword; `//` comments for `scss` and `less`.
- SQL: `--` and `/* */`, `'…'` strings with `''`, quoted identifiers plain, numbers, a keyword list matched case-insensitively.
- Markdown: headings, fences and their bodies as string, inline code, emphasis marks as keyword, link destinations as string, quotes as comment. Line-based, approximate.
- diff: `+` lines inserted, `-` lines deleted, `@@` hunk headers and `diff`/`index`/`---`/`+++` lines as meta.

Unclosed fence: a block with no closing fence runs to the end of the document and is highlighted like any other (subject to the 100,000-unit cap); the auto-closing fence helper makes this rare, and its cost is one lexer run over that block per key.

## Flags

- **Built-in colours are a design decision the user sees late.** Mitigation: R15's rendered sample before the build.
- **Line placement inside quotes and lists (R6)** depends on how cmark reports code with tabs and lazy continuation; the plan must probe it before fixing the mapping, and the fallback (no tokens) is always safe.
- **Five sibling branches** edit `MarkdownAnalyzer`, `MarkdownStyler`, `DocumentRenderer`, `Palette`-adjacent files and the pinned HTML tests. Edits here stay inside the code-block paths; merge conflicts in pinned test strings are expected and mechanical.
- **Lexer upkeep**: 23 keyword lists are ours. Fixtures per language keep regressions visible.
- **Italic comments** change glyph widths only if the monospaced font's italic has different advances; R7 makes it conditional.

## Verification

- Core (Linux and macOS): fixture tests per language (expected tokens), alias table, the R3 invariants under fuzzing, the linear-time scaling test, `TokenColors` derivation and floors on built-in, hostile and 300 random themes, stored-theme round trip with and without `tokens`, a version 1 file loading, export markup (class rule, tags-stripped equivalence, sanitiser pass), editor/export agreement.
- App (macOS): attributes on code lines per kind; path equivalence and no-op restyle with code in the fixture; lexer-run counting for R10; edited-range checks for R11 (`recordEdits`); the cost ratio of R12 with its failing mutation; source view, folds and Mermaid unchanged; theme switch repaints without lexing; quote and list item placement.
- Real app: a self-test step with a code document (colours read from attributes, geometry equal to the same document with unknown languages), and a PDF read back with PDFKit showing coloured text.
- `swift test` and `scripts/ci-local.sh --no-e2e` green; `scripts/linux-test.sh` green for Core.
