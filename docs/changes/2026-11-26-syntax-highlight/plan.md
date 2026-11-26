---
type: plan
id: 2026-11-26-syntax-highlight
intent: ./intent.md
spec: ./spec.md
status: in-progress    # proposed | approved | in-progress | done
approved: 2026-11-26
branch: claude/syntax-highlight-82c3fe
---

# Plan: Syntax highlighting in fenced code blocks

## Approach

One pure function in `DownwriteCore`, `Highlighter.tokens(_:language:)`, turns a block's code into sorted, non-overlapping `CodeToken`s (a UTF-16 range in the code and one of 13 kinds). It is built from one small scanner over `[UInt16]` and a handful of lexers: a configurable C-family lexer that eleven languages share through a `CLikeSpec` value (keyword sets, comment forms, string forms, a few switches), and separate small lexers for the languages that do not look like C (Python, Ruby, Shell, JSON, YAML, TOML, HTML/XML, CSS, SQL, Markdown, diff). Every lexer is a single forward pass with bounded look-ahead, so it is linear by construction, and every token goes through one `TokenSink` that enforces the R3 invariants, so no lexer can break them.

The analyzer records, per code block, the language word and where each line of cmark's `CodeBlock.code` starts in the document (`CodeBlockInfo.language`, `.lineStarts`). The probe below shows that every code line cmark reports is a suffix of its document line unless a tab was partly expanded, so the placement is a suffix check per line, and a block that fails it gets no tokens (R6).

In the app the styler owns a `CodeHighlighting` object: a token cache keyed by language and code text, and the tokens of the current analysis mapped onto document lines. Both styling paths already pass through `MarkdownStyler.applyLine`; after its run loop it adds `.foregroundColor` from a per-kind table of cached `NSColor`s for the tokens on that line. The table is cleared when the palette changes, so a theme switch repaints without lexing (R14), and since the restyle goes through `StyleDiff`, a keystroke writes only the runs whose colour changed (R9, R11).

Colours live on `Palette` as an optional `customTokens` with a computed `tokens` that falls back to `TokenColors.derived(from:)`, so the 13-field initialisers, `Palette` equality and old stored themes keep working (R15–R18). Export calls the same `Highlighter` and writes `<code class="language-x">` and `<span class="tok-KIND">` (R20–R23); `PrintStyle` colours them from the Downwrite light palette.

The alternatives were weighed in the intent (tree-sitter, TextMate grammars, JavaScript highlighters) and set aside there. Within the hand-written option I chose one configurable C-family lexer over eleven separate ones, because those languages differ mainly in their word lists and string forms, and a shared engine makes the linear-time and invariant arguments once. I also chose tokens applied per line from a precomputed per-line table over a token flag in `StyleFlags`, because the flag word is full and a token is not a Markdown span.

## Probe: how cmark reports code inside containers (R6)

A scratch package outside the repo (swift-markdown 0.9.0 plus this checkout's `DownwriteCore` as a path dependency, 2026-11-26; deleted afterwards, nothing committed) printed `CodeBlock.code`, `language`, the node's range, the analyzer's `CodeBlockInfo` and each line's `LineStyle.kind` for these documents:

| Case | Document | `CodeBlock.code` | Suffix of its document line? |
| --- | --- | --- | --- |
| plain | ` ```swift` / `let a = 1` / `  let b` | `let a = 1\n  let b\n` | yes |
| fence indented 2 | `  ```swift` / `  let a = 1` / `    let b` / ` let c` / `d` | `let a = 1\n  let b\nlet c\nd\n` (up to 2 spaces stripped per line) | yes, every line |
| fence indented 3 | `   ```js` / `   x` / `  y` / `      z` | `x\ny\n   z\n` | yes |
| quote | `> ```swift` / `> let a = 1` / `>   let b` | `let a = 1\n  let b\n` | yes |
| quote, no space | `>```swift` / `>let a = 1` / `>  let b` | `let a = 1\n let b\n` (the optional space eaten) | yes |
| quote, mixed spacing | `> ```` / `>  two` / `>   three` / `>no` | ` two\n  three\nno\n` | yes |
| nested quote | `> > ```c` / `> > int x;` / `> >  y` | `int x;\n y\n` | yes |
| quote, blank lines | `> a` / `>` / `> b`, and `>    ` (spaces) | `a\n\nb\n`, `a\n   \nb\n` | yes (an empty suffix) |
| list item, fence on its own line | `- item` / blank / `  ```swift` / `  let a = 1` / `    let b` | `let a = 1\n  let b\n` | yes |
| fence on the list marker line | `- ```swift` / `  let a` | `let a\n` | yes |
| list with tabs | `-\t```swift` / `\tlet a` / `\t\tb` | `let a\n\tb\n` (whole first tab consumed) | yes |
| quote inside a list | `- > ```js` / `  > a` / `  >  b` | `a\n b\n` | yes |
| ordered list, 4-space body | `1.  ```` / `    \tx` | `\tx\n` | yes |
| tab inside the body | ` ```` / `\tx` / `  \ty` | `\tx\n  \ty\n` | yes |
| **quote then tab** | `>\t```swift` / `>\tlet a = 1` / `>\t\tlet b` | ` let a = 1\n \tlet b\n` (tab partly expanded to a space) | **no** |
| **tab under an indented fence** | `  ```` / `\tx` | `  x\n` | **no** |
| **tab as list continuation** | `- a` / blank / `\t```` / `\tx` | ` x\n` | **no** |
| lazy line | `> ```swift` / `> let a = 1` / `lazy` / `> ```` | `let a = 1\n` (the block ends at `lazy`; the analyzer still spans lines 0–2) | yes for the one code line |
| under-indented line ends a list item | `1. x` / blank / `   ```py` / `   a` / `  b` | `a\n` (block spans lines 2–4 in the analyzer) | yes for the one code line |
| unclosed at the end | ` ```js` / `a` / `b` (with or without a final newline, or with trailing blank lines) | `a\nb\n`, `a\n\n\n` | yes |
| CRLF, tilde fence, front matter above, emoji in a string | | as written, `\n` endings | yes |

Findings:

1. Code line *i* of a fenced block is always on document line `firstLine + 1 + i`: cmark never skips a line inside a fence, and the block's range always starts on the opening fence line.
2. cmark only ever removes a prefix (container markers, the fence's indentation, the list item's content indent) or replaces a partly consumed tab with spaces. When a tab was partly expanded, the code line has spaces where the document has the tab, so it cannot be a suffix of the document line: the last of those spaces faces the tab. So "the code line is a suffix of its document line's content" is exactly "placing it at `contentEnd − length` is right", and the check rejects precisely the tab cases.
3. The analyzer can span more lines than cmark's code has (the lazy line, an under-indented line): trailing lines with no code line simply get no tokens; that is still line-for-line placement of every code line.
4. **A fence that shares its line with `>` or a list marker is not recognised as a fence by the analyzer** (`firstNonSpace` finds `>` or `-`, so every line of the block is `.codeBlock`, the fence lines stay visible; this is the existing bug noted in `BUG-fence-in-quote-or-list-marker-line-not-hidden.md`). It does not affect this change: placement uses cmark's code, not the analyzer's fence detection, and tokens only ever land on code lines, so those visible fence lines keep the plain code colour (R8).

**Rule (R6).** For a block with a language word: split `text` (cmark's code minus one final line break, as `CodeBlockInfo.text` is today) at `\n` into *n* lines. The block is placeable iff `firstLine + n ≤ lastLine` and, for every *i*, the content of document line `firstLine + 1 + i` ends with code line *i* (UTF-16 comparison). Then `lineStarts[i] = lineContentEnds[firstLine + 1 + i] − length(i)`. Otherwise `lineStarts` is nil and the block gets no tokens. The fallback cases, all pinned by tests: a tab partly consumed by a quote marker's optional space (`>\t`), by a fence's indentation, or by a list item's content indent; and, defensively, any block where the count does not fit.

## Decisions

The spec leaves these to the plan.

- **D1 · Engine.** `Scanner` (a struct over `[UInt16]` with `i`, `end`, and helpers: `peek(k)`, `matches(ascii:)`, `skipWhile`, `identifier()` where any unit ≥ 0x80 counts as an identifier character so a surrogate pair is never split by a word, `number()`, `quoted(delimiter:escape:multiline:)`, `until(ascii:)`, `nestedComment(open:close:)` with a depth counter, `lineEnd()`). `TokenSink.add(_ range:, _ kind:)` drops empty ranges and a range that is only line breaks, clips a range that starts before the previous token's end, and moves either edge that falls between a high and a low surrogate outward to the pair's end (start forward, end forward), so the output is sorted and non-overlapping whatever a lexer does. `Highlighter.tokens` returns `[]` for code over `Highlighter.maxLength` (100,000 UTF-16 units, R2) and otherwise dispatches on `CodeLanguage`.
- **D2 · Linear time.** Every lexer loop either consumes at least one unit or exits. Look-ahead is bounded by a constant or by a run that the scan then consumes: a Swift `#"…"#` closer compares the `#`s after each `"` (each `#` is looked at once after its own quote, so the cost is amortised), a C++ raw string delimiter is capped at 16 units as the standard does, a heredoc terminator is compared once per line against the line's own content, and Markdown/diff/YAML decide per line. Nothing scans backwards: the JavaScript regex rule uses a `lastSignificant` state (the kind of the previous non-space token or the punctuation character) kept as the scan goes. Block comments and strings that never close run to the end of the code and stop. The R5 scaling test (see Proof) checks it with thread CPU time.
- **D3 · Language families.**
  - `CLikeSpec` (one value per language, in `Languages.swift`): `keywords`, `types`, `constants` (sets of `String`, looked up after an identifier is scanned), `lineComments` (`//`, plus `#` for PHP), `blockComment` and whether it nests (Swift, Kotlin, Rust), `strings` (a list of forms: double, single (as a string or as a character), backtick (Go raw, JS template, multi-line), triple double (Swift, Kotlin, Java text blocks, multi-line), Swift raw `#"…"#` with any number of `#`, Rust raw `r#"…"#` and byte strings, C++ `R"d(…)d"`, Objective-C `@"…"`), `preprocessor` (a `#` first on a line, to the end of the line with backslash continuation, as `meta`: C, C++, Objective-C), `attributes` (`@name` as `meta`: Swift, Java, Kotlin, TypeScript/JavaScript decorators; Objective-C `@interface`-style words are keywords), `regexLiterals` (JavaScript, TypeScript: a `/` starts a regex only when `lastSignificant` is start, one of `( , = : [ ! & | ? { } ;`, or the keyword `return`; otherwise it is division), `rustLifetimes` (`'a` not followed by a closing `'` is plain), `capitalisedIsType` (Swift, Kotlin, Java, Objective-C, Rust, JavaScript, TypeScript, PHP; not C, C++ or Go, where capitals mean other things), `declarers` (`func`, `fun`, `fn`, `function`: the next identifier is `function`), and `phpMode` (outside `<?php`/`<?=` … `?>` nothing is lexed; the tags are `meta`; `?>` ends PHP mode outside strings and block comments). Identifier classification order: keyword → constant → built-in type → capitalised type → identifier followed by optional spaces and `(` is `function` → plain. Numbers: `0x`, `0b`, `0o`, digits with `_` or `'` separators, a fraction, an exponent (`e`, or `p` after hex), letter suffixes (`u`, `L`, `f`, `i32`…), all one `number` token.
  - Separate lexers: `PythonLexer` (`#`, string prefixes `r b f u` in any case and combination, triple quotes, decorators as `meta`, the identifier after `def`/`class` as `function`/`type`), `RubyLexer` (`#`, `=begin`/`=end` at line start, strings, `:symbol` as `constant`, `<<~ID`/`<<-ID`/`<<ID` heredocs by terminator), `ShellLexer` (`#` only at a word start and not `$#`, `'…'`, `"…"`, `$'…'`, `$VAR`/`${…}`/`$1` as `meta`, `<<EOF`/`<<-'EOF'` heredocs as `string`; `console` uses it too, and a leading `$ ` or `# ` prompt is not special, so `# ` at line start reads as a comment, as the spec says), `JSONLexer` (a string followed by optional space and `:` is `property`; `//` and `/* */` accepted), `YAMLLexer` (per line: `#` at a word start, `key:` as `property`, quoted strings, plain scalars that are numbers or `true/false/null/yes/no/~` as `number`/`constant`, `---`/`...` and `&anchor`/`*alias`/`!tag` as `meta`, a `|` or `>` block scalar makes the more-indented lines after it `string`), `TOMLLexer` (`#`, `[table]`/`[[table]]` as `property`, keys, basic, literal and both multi-line strings, numbers, dates and times as `number`, booleans), `MarkupLexer` (HTML and XML: comments, tag names as `tag`, attribute names as `attribute`, values as `string`, `<!DOCTYPE …>` and `<?…?>` as `meta`, CDATA as `string`, `&name;`/`&#…;` as `constant`; `<script>`/`<style>` bodies plain), `CSSLexer` (comments, `//` for `scss`/`less` only, so the alias table maps those words to a CSS variant flag, element selectors as `tag`, `.class`/`#id` selectors as `attribute`, property names before `:` inside braces as `property`, strings, numbers with units and `#hex` as `number`, `@rules` as `keyword`), `SQLLexer` (`--`, `/* */`, `'…'` with `''`, `"…"` and backtick identifiers plain, numbers, keywords matched case-insensitively through an upper-cased lookup), `MarkdownLexer` (line-based: `#` heading marks as `keyword`, fence lines and the lines between them as `string`, `` `code` `` as `string`, `*`/`_` emphasis runs as `keyword`, `](dest)` destinations as `string`, `>` quote lines as `comment`), `DiffLexer` (`+`/`-` lines as `inserted`/`deleted` except `+++`/`---` headers, `@@ … @@`, `diff `, `index ` lines as `meta`).
- **D4 · Files and size** (rough line counts, to keep reviews sized): `Highlight/Tokens.swift` (`TokenKind`, `CodeToken`, `CodeLanguage` and the alias table, ~130), `Highlight/Scanner.swift` (scanner and `TokenSink`, ~220), `Highlight/Highlighter.swift` (entry point and dispatch, ~60), `Highlight/CLike.swift` (engine, ~380), `Highlight/Languages.swift` (eleven `CLikeSpec`s and their word lists, ~420), `Highlight/ScriptLexers.swift` (Python, Ruby, Shell, ~330), `Highlight/DataLexers.swift` (JSON, YAML, TOML, ~330), `Highlight/MarkupLexers.swift` (HTML/XML, CSS, ~260), `Highlight/LineLexers.swift` (SQL, Markdown, diff, ~230), `Highlight/TokenColors.swift` (`TokenColors`, `derived`, the six built-in sets, ~170), `Highlight/CodePlacement.swift` (R6 placement, `HighlightCache`, `CodeHighlights` per-line table, ~170), `Highlight/HighlightMarkup.swift` (export class rule and span writer, ~70). About 2,800 lines.
- **D5 · Fixtures.** One file per language, `Tests/Fixtures/highlight/<language>.txt` (`swift.txt`, `objc.txt`, … `diff.txt`; 23 files). Each holds cases:

  ```
  ### block comment nests in Swift
  ~~~ code
  /* a /* b */ still */ let x = 1
  ~~~ tokens
  comment   "/* a /* b */ still */"
  keyword   "let"
  number    "1"
  ```

  The expected tokens are the *whole* list in order, one per line, the kind padded to ten columns and the token's exact text as a Swift-style quoted string (`\n`, `\t`, `\"`, `\\`, `\u{…}`). The test lexes the code, renders its result in the same format and compares the two texts, so a failure prints a diff a reviewer can read and a corrected expectation can be pasted back. Anything not listed is asserted to be plain, because extra tokens make the lists differ. The `~~~` separators let the code itself contain backtick fences (the Markdown fixture). Every row of the spec's per-language rules becomes at least one named case, plus one "half-typed" case per language (an unterminated string or comment at the end). `HighlightFixtureTests` reads the folder, and the fuzz test seeds its mutations from each file's code.
- **D6 · R6 placement and the cache.** `CodeBlockInfo` gains `language: String` (the lower-cased first word, `""` for none and for indented blocks) and `lineStarts: [Int]?` (D-probe rule). `recordCopyableText` computes them through `CodePlacement.lineStarts(text:firstLine:lastLine:in:)`; the analyzer change is that call and two initialiser arguments. In the app, `CodeHighlighting` (owned by `MarkdownStyler`) holds a `HighlightCache` (Core: a dictionary from `Key(language, text)` to `[CodeToken]`, with generational eviction: each `prepare` keeps the entries it used and drops the rest, so memory is bounded by the current document and undo of a block edit lexes once more; `lexRuns` counts lexer calls; `lexer` is an injectable closure, the test seam) and the last `CodeHighlights` (Core: `[Int: [CodeToken]]` from document line index to tokens in document coordinates, built by splitting every token at the code's line breaks and shifting each piece by its line's `lineStarts`). `prepare(analysis)` is called at the top of `styleAll(into:)` and `style(lines:)`; it compares `analysis.codeBlocks` with the blocks it last built from (array equality: ranges, lines and text; memcmp-speed, microseconds for the R12 fixture) and rebuilds the table only when they differ, asking the cache for each block's tokens. So an edit outside code rebuilds nothing when block ranges did not move, and when they did move (text typed above a block) it re-maps without lexing; a caret move does neither. Blocks with no `CodeLanguage`, over the cap, or with nil `lineStarts` contribute nothing.
- **D7 · Applying colours.** In `applyLine`, after the run loop and before the checkbox/callout/fold marks: `highlighting.apply(line: index, range: r, storage: storage)` adds `.foregroundColor` for each token piece on that line, intersected with the line range. It is reached only after the early returns for folded lines, hidden fences and collapsed previews, and the source view never calls `applyLine`, which gives R13 by construction. The colours are an array of 13 `NSColor`s built from `palette.tokens`, cleared in `palette`'s `didSet` next to `calloutColors` (R14). Tokens never cover a quote's `> ` or a list indent, because placement starts after them; a hidden marker run never lies inside code content.
- **D8 · Comment italics (R7): colour only.** I measured the system monospaced font (`NSFont.monospacedSystemFont`, what `Typography.font(mono:)` uses) against its italic at 13.2, 14.96 and 15.84 pt: ascender, descender, leading and cap height are identical, and all 95 printable ASCII advances are identical, but 10 of 839 characters checked differ, through font fallback (U+2713 ✓ 9.25 → 11.29 pt, U+2192 → 9.25 → 9.01 pt, combining Cyrillic marks 0 → 8.98 pt). An italic comment containing one of those would wrap differently, so it is not free. Comments get colour only in the editor; the export keeps `font-style: italic` (R22), where wrapping is not ours to keep.
- **D9 · Where `TokenColors` lives (R15, R18).** `Palette` gains `public var customTokens: TokenColors? = nil` and a computed `public var tokens: TokenColors { customTokens ?? .derived(from: self) }`. The memberwise initialiser keeps compiling with 13 arguments (the new property has a default), synthesized `Equatable` includes it (so re-importing a theme with new token colours still counts as a palette change in `refreshPalette`), and `StoredTheme.colors` is untouched. `Palette.palette(for:)` sets `customTokens` to the Downwrite sets, and `ThemeCatalog.builtIn` sets the other four with a `.with(tokens:)` helper on each `Palette(...)`. `StoredTheme` gains `public var tokens: TokenEntries?`, where `TokenEntries` is a tiny `Codable` wrapper whose decoder never throws (a keyed container over any keys, keeping only string values; anything else, or a `tokens` that is not an object, decodes as empty), so a malformed entry can never drop the file (R18). Synthesized `Codable` decodes a missing key as nil and does not write a nil one, so `version` stays 1 and old builds ignore the key. `init(…palette:)` writes `tokens` only when `palette.customTokens` is non-nil; `definition()` reads each kind (a missing or unreadable one falls back to the derived colour for that kind), then passes the set through `legible(on: codeBackground)` (D10), so a hand-edited file stays readable. A file without `tokens` gets `customTokens = nil`, i.e. derived colours.
- **D10 · Floors and derivation.** `TokenColors.legible(on background:)` nudges `comment` to 3.0 and every other kind to 4.5 with `ensuringContrast(…, toward: VSCodeTheme.bestPole(for: background))`; since black or white reaches at least 4.58 on any page and the nudge ends at the pole, the floors hold on every page. `derived(from p:)` is `comment = p.codeText.mixed(with: p.codeBackground, 0.45)` and, for the others, a fixed hue mixed 15 % toward `p.codeText`, then `legible(on: p.codeBackground)`. Hues (Downwrite's own, not from a third-party palette): string `#3FA45B`, number `#E07B30`, keyword `#A35FE0`, type `#2A9BB8`, function `#4C7FE8`, constant `#D9553A`, property `#2A9BB8`, tag `#2A9BB8`, attribute `#C9962A`, meta `#D04F9E`, inserted `#3FA45B`, deleted `#E04848`. Computed by script (a Python port of `mixed`, `ensuringContrast` and `bestPole`) for the six built-in palettes, black, white, `#777777`/white, `#767676`/black, navy `#0000AA`, yellow `#FFFF00`, red `#CC0000`, a low-contrast `#444444`/`#5A5A5A` page and 300 random pages: the floors hold everywhere (lowest 4.50 and 3.00, on the near-mid-grey pages, by construction). Distinctness collapses near luminance 0.18, where every colour converges on black or white (191 of the 300 random pages have some pair under ΔE 15); as for callouts the spec asks distinctness only of the built-in themes, which carry their own sets, so derived colours get no distinctness assertion.
- **D11 · Imported themes (R16).** In `VSCodeTheme.convert`, after `codeBackground` is settled, each kind tries the spec's scopes in order through `TokenRules.foreground(for:)`, flattens the hit over `codeBackground` and runs `legible(on: codeBackground)`; a kind with no hit takes the derived colour. If no kind came from the file, `customTokens` stays nil (stored without `tokens`, shown with derived colours, the same thing). The 300 random themes in `VSCodeThemeTests` get random `tokenColors` for a random subset of the scopes, and the hostile theme gets illegible ones.
- **D12 · Built-in token colours (R15, R19).** Catppuccin assignments are the style guide's "Language Defaults" table (Keyword Mauve, Strings Green, Comments Overlay 2, Constants and Numbers Peach, Methods and Functions Blue, Classes/Types Yellow, Property Blue, Attributes Yellow, Macros Rosewater; tags Blue and diff Green/Red, which the guide leaves to the editor); Radix uses step 11 of its scales (checked against `radix-ui/colors` `src/light.ts` and `src/dark.ts` on 2026-11-26: green, orange, violet, amber, blue, crimson, cyan, teal, plum, red; comment slate 11, which the palette already uses for secondary text); the Downwrite sets are designed for this change (a violet keyword and a blue function that sits next to the existing accent `#4054D6`/link `#3548C9` in light and `#95A4FF` in dark). Where a published value fails the floor I moved it toward black or white in 1 % steps until it reached 4.7 (comment 3.3), keeping its hue; that is most of Catppuccin Latte, whose own palette is not designed to WCAG on its mantle colour (yellow `#DF8E1D` is 2.15 there, so it becomes a brown). The table is the full proposal; each value with its contrast against that theme's `codeBackground`:

  | Kind | Downwrite light (`#F3F3F6`) | Catppuccin Latte (`#E6E9EF`) | Radix light (`#F0F0F3`) | Downwrite dark (`#26262C`) | Catppuccin Mocha (`#181825`) | Radix dark (`#212225`) |
  |---|---|---|---|---|---|---|
  | comment | `#6E7180` 4.37 | `#7B7E92` 3.29 (overlay2 −1 %) | `#60646C` 5.22 (slate 11) | `#8C8C9C` 4.55 | `#9399B2` 6.22 (overlay2) | `#B0B4BA` 7.64 (slate 11) |
  | string | `#197C44` 4.73 | `#2E731F` 4.81 (green −28 %) | `#1E7951` 4.72 (green 11 −8 %) | `#8FD19E` 8.44 | `#A6E3A1` 11.81 (green) | `#3DD68C` 8.48 (green 11) |
  | number | `#B5470B` 4.90 | `#AD4407` 4.79 (peach −32 %) | `#B84600` 4.72 (orange 11 −10 %) | `#F0A46C` 7.33 | `#FAB387` 9.92 (peach) | `#FFA057` 7.89 (orange 11) |
  | keyword | `#9A2FB8` 5.46 | `#8337E5` 4.74 (mauve −4 %) | `#6550B9` 5.43 (violet 11) | `#DD94F0` 6.85 | `#CBA6F7` 8.64 (mauve) | `#BAA7FF` 7.62 (violet 11) |
  | type | `#0E7490` 4.84 | `#8F5B13` 4.70 (yellow −36 %) | `#9C5B00` 4.72 (amber 11 −9 %) | `#6CCFE0` 8.34 | `#F9E2AF` 13.81 (yellow) | `#FFCA16` 10.39 (amber 11) |
  | function | `#3548C9` 6.49 | `#1B5DDF` 4.69 (blue −9 %) | `#0C6CC0` 4.71 (blue 11 −7 %) | `#86AFFF` 6.87 | `#89B4FA` 8.34 (blue) | `#70B8FF` 7.57 (blue 11) |
  | constant | `#B5470B` 4.90 | `#AD4407` 4.79 (peach) | `#CB1D63` 4.74 (crimson 11) | `#F0A46C` 7.33 | `#FAB387` 9.92 (peach) | `#FF92AD` 7.55 (crimson 11) |
  | property | `#0E7490` 4.84 | `#1B5DDF` 4.69 (blue) | `#0F748D` 4.73 (cyan 11 −7 %) | `#6CCFE0` 8.34 | `#89B4FA` 8.34 (blue) | `#4CCCE6` 8.40 (cyan 11) |
  | tag | `#0E7490` 4.84 | `#1B5DDF` 4.69 (blue) | `#007868` 4.75 (teal 11 −10 %) | `#6CCFE0` 8.34 | `#89B4FA` 8.34 (blue) | `#0BD8B6` 8.72 (teal 11) |
  | attribute | `#975F0F` 4.79 | `#8F5B13` 4.70 (yellow) | `#9C5B00` 4.72 (amber 11) | `#E5C07B` 8.71 | `#F9E2AF` 13.81 (yellow) | `#FFCA16` 10.39 (amber 11) |
  | meta | `#B4237A` 5.48 | `#8D584D` 4.75 (rosewater −36 %) | `#953EA3` 5.28 (plum 11) | `#F28FC8` 6.83 | `#F5E0DC` 13.86 (rosewater) | `#E796F3` 7.62 (plum 11) |
  | inserted | `#197C44` 4.73 | `#2E731F` 4.81 (green) | `#1E7951` 4.72 (green 11) | `#8FD19E` 8.44 | `#A6E3A1` 11.81 (green) | `#3DD68C` 8.48 (green 11) |
  | deleted | `#C0262D` 5.33 | `#CA0E37` 4.76 (red −4 %) | `#CA2B30` 4.73 (red 11 −2 %) | `#FF8A8A` 6.63 | `#F38BA8` 7.58 (red) | `#FF9592` 7.55 (red 11) |

  Lowest values: 4.69 for a non-comment kind, 3.29 for a comment, against floors of 4.5 and 3.0. **R19's distinctness metric is CIE76 ΔE\*ab (D65, as `ThemeCatalogTests.deltaE` already computes it) between every two of comment, string, keyword, number, function and codeText, at least 15 in every built-in theme.** Computed minimum: 19.5 (Latte comment against codeText, Catppuccin's overlay2 against its text), then 21.1 (Radix dark comment/codeText) and 22.4 (Mocha comment/codeText); among the five token kinds the closest pair is Mocha keyword/function at 25.5. I first had Downwrite's keyword and function at ΔE 19 to 22 and moved them apart (light keyword `#8A3FC7` → `#9A2FB8`, dark keyword `#C89BFF` → `#DD94F0`, dark function `#95A4FF` → `#86AFFF`). A rendered sample of these values on each theme's code card is in the scratchpad (`token-colours-sample.html`, Swift, JSON, HTML and diff); the build starts only after you have looked at it (spec Flag 1).
- **D13 · Export markup (R20–R23).** `HighlightMarkup.languageClass(_ word:)` returns the lower-cased word when it is 1 to 32 characters of `A–Z a–z 0–9 + # . _ -`, else nil. `DocumentRenderer.codeBlock` writes `"<pre><code" + (class.map { " class=\"language-\($0)\"" } ?? "") + ">" + HighlightMarkup.code(c.code, language:) + "</code></pre>\n"` in its non-Mermaid branch (a two-line change there). `HighlightMarkup.code` lexes the code minus one final line break (the same text the editor lexes, so R23 holds by construction), writes each gap with `DocumentRenderer.escapeText`, each token as `<span class="tok-KIND">` + escaped text + `</span>`, then the final line break; with no `CodeLanguage`, or over the cap, it is `escapeText(code)` exactly as today. Escaping per segment can never split an entity, so stripping the tags gives today's output byte for byte. A failed Mermaid diagram's source keeps its plain `<pre><code>` (that path is in `DocumentAssemble`, untouched). `PrintStyle.css` adds one rule per kind, `.tok-comment{color:#6E7180;font-style:italic}`, `.tok-string{color:#197C44}` …, from `Palette.palette(for: .light).tokens`, for screen and paper alike. The sanitiser keeps `<span class="…">` and `<code class="…">` in its canonical form, which is the form written here; a test asserts the body passes through `HTMLSanitizer.scan` unchanged.
- **D14 · Pinned tests that change.** `DocumentHTMLTests.testTheInfoStringIsNotShown` becomes "the info string is a class, not text": the expected body is `<pre><code class="language-swift"><span class="tok-keyword">let</span> x = <span class="tok-number">1</span>\n</code></pre>\n`, and the text with tags stripped does not contain `swift`. Every other `<pre><code>` in `DocumentHTMLTests`, `DocumentAssembleTests` and `DocumentOutputTests:660` has no language word or is Mermaid, so it stays as it is (checked by reading each one). `CodeBlockTests.exportedCode` (`:217`) changes its pattern to `<pre><code[^>]*>(.*?)</code></pre>` and strips `<span class="tok-[a-z]+">`/`</span>` before unescaping, because its corpus has ` ```swift ` and ` ```sh ` blocks. `ThemeLibraryTests.testStoredThemesStillWriteExactlyThePaletteKeys` is unchanged (it is the guard that `colors` keeps exactly 13 keys) and gets a sibling for `tokens`.
- **D15 · R12 baseline and what it can catch.** The baseline is the same keystroke in a second harness whose document is identical except that every language word is replaced by `zz` (unknown, same length, so the analysis, the cards and the layout are the same and only highlighting differs). That keeps the cost under test out of the baseline. My expectation, not a measurement: lexing about 18 KB of code costs a few milliseconds, while a keystroke in a 180 KB document cost 0.48 s of CPU on a Mac in DW-024, so a cache that never hits would add well under 1.25× and the ratio test would *not* fail under "no cache". The R10 counting tests are what catch "no cache". See Spec questions.

## Files that change

Core (Linux-testable):

- `Sources/DownwriteCore/Highlight/` — new, the twelve files of D4.
- `Sources/DownwriteCore/Analysis.swift` — `CodeBlockInfo.language`, `CodeBlockInfo.lineStarts`.
- `Sources/DownwriteCore/MarkdownAnalyzer.swift` — `recordCopyableText` takes `c.language`, computes the word and calls `CodePlacement.lineStarts`; nothing else in `codeBlock` moves.
- `Sources/DownwriteCore/Palette.swift` — `customTokens`, `tokens`; `palette(for:)` sets the Downwrite sets.
- `Sources/DownwriteCore/Themes.swift` — `.with(tokens:)` on the four other built-in palettes; `StoredTheme.tokens`, `TokenEntries`, `init` and `definition()`.
- `Sources/DownwriteCore/VSCodeTheme.swift` — token colours after the code background (D11); the doc-comment table gets a row.
- `Sources/DownwriteCore/DocumentRenderer.swift` — the non-Mermaid branch of `codeBlock` (D13).
- `Sources/DownwriteCore/PrintStyle.swift` — the 13 `.tok-*` rules.

App (macOS):

- `Sources/Downwrite/CodeHighlighting.swift` — new: the cache and table holder, the `NSColor` table, `prepare`, `apply`, `lexRuns` passthrough.
- `Sources/Downwrite/MarkdownStyler.swift` — one stored property, one line in `palette`'s `didSet`, a `prepare` call in `styleAll(into:)` and in `style(lines:)`, one `apply` call in `applyLine`. About ten lines.
- `Sources/Downwrite/ThemePreview.swift` — one sample code line coloured from `palette.tokens` (keyword, function, string, comment).
- `Sources/Downwrite/SelfTestHighlight.swift` — new, and its call in `SelfTest.swift` (`--selftest-highlight-only` for development, like the others).
- `EditorView.swift` and `ThemeStore.swift` — not changed: `refreshPalette` already restyles after a palette change, and `ThemeStore` builds `StoredTheme` from the converted palette, which now carries `customTokens`.

Tests:

- New Core: `HighlightFixtureTests`, `HighlightInvariantTests` (fuzz, hostile inputs, scaling), `CodeLanguageTests` (alias table), `CodePlacementTests` (the probe's cases), `HighlightCacheTests`, `TokenColorsTests` (built-in values, floors, distinctness, derivation), `HighlightExportTests` (class rule, stripped equivalence, sanitiser pass, agreement with the analyzer's placement).
- Changed Core: `DocumentHTMLTests` (D14), `CodeBlockTests` (D14), `PrintStyleTests` (the rules exist and use the light set), `ThemeLibraryTests` (stored round trip with and without `tokens`, a version 1 file, malformed entries), `ThemeCatalogTests` (token floors and distinctness per built-in theme), `VSCodeThemeTests` (token scopes, fallback, hostile and random themes with token floors).
- New fixtures: `Tests/Fixtures/highlight/*.txt` (23), `Tests/Fixtures/highlight-demo.md` (every language once, plus blocks in a quote, a nested quote, a list item, a `>\t` fallback block, an unknown language and a Mermaid block).
- New app: `HighlightEditorTests` (attributes per kind, quote and list placement, fence lines, source view, folds, Mermaid, selection and copy unchanged, R10, R11, R14). Changed app: `TypingStabilityTests.testRestyleMatchesAFreshStyle` and `testRestylingAnUnchangedDocumentWritesNothing` (add `highlight-demo.md`), `StylerTests` (the code-heavy fixture and the R12 test), `PrintRendererTests` (a PDF with a highlighted block).

Docs: `CLAUDE.md` (an architecture paragraph: one `Highlighter`, placement rule, cache, colours on `Palette`, export classes; and a gotcha: italic monospaced glyphs differ through font fallback), `README.md` (feature line), `docs/ROADMAP.md` (DW-003 status). `THIRD-PARTY-NOTICES.md` needs nothing new: Catppuccin and Radix colour values are already credited with their licences under `ThirdParty/`; the token values come from the same two projects. `FEATURE-LIST.md` is not touched (owed once a tag exists).

## Order of work

Core steps run green under `scripts/linux-test.sh`; app steps need a Mac. After step 1, steps 2–5 (lexers), 6 (colours), 7 (placement) and 8 (export) can go to separate implementers; 9 needs 6 and 7.

- [x] 1. **Core.** `Tokens.swift`, `Scanner.swift`, `Highlighter.swift` with every language returning `[]`; `CodeLanguageTests`; the fixture reader and format (D5) with an empty `swift.txt`; `HighlightInvariantTests` with the fuzz driver, the hostile inputs and the scaling test wired to every language (they pass on empty output). Commit.
- [x] 2. **Core.** `CLike.swift` and the specs for C, C++, Objective-C, Java, Kotlin, Go, Rust, Swift, with their fixtures. Run mutation M1 (below) and record it. Commit.
- [x] 3. **Core.** JavaScript, TypeScript and PHP specs (regex context, template literals, PHP mode), fixtures. Run M2. Commit.
- [ ] 4. **Core.** Python, Ruby, Shell lexers and fixtures (heredocs). Run M3. Commit.
- [ ] 5. **Core.** JSON, YAML, TOML, HTML, XML, CSS, SQL, Markdown, diff lexers and fixtures. Commit (may be split into data, markup and line-based commits).
- [ ] 6. **Core.** First check every Catppuccin base value behind the D12 table against the published palette (`catppuccin/palette`, `palette.json`): the role assignments were checked for this plan, the hex values were written from memory. A base value that differs is corrected, its adjusted value and contrast recomputed with the same script, and the change recorded in Deviations. Then `TokenColors.swift` with the D12 table and D10 derivation, `Palette.customTokens`/`tokens`, the built-in sets attached, `StoredTheme.tokens`, `VSCodeTheme.convert` tokens; `TokenColorsTests`, the `ThemeCatalogTests`, `ThemeLibraryTests` and `VSCodeThemeTests` additions. Commit.
- [ ] 7. **Core.** `CodeBlockInfo.language`/`lineStarts`, `CodePlacement`, `HighlightCache`, `CodeHighlights`; `CodePlacementTests` (every probe row, including the three fallbacks), `HighlightCacheTests`. Run M4. Commit.
- [ ] 8. **Core.** `HighlightMarkup`, `DocumentRenderer.codeBlock`, `PrintStyle`; `HighlightExportTests`; D14 test changes. Run M5. Commit.
- [ ] 9. **App.** `CodeHighlighting.swift`, the `MarkdownStyler` hooks, `ThemePreview`; `HighlightEditorTests`; `highlight-demo.md` in the two `TypingStabilityTests`. Run M6–M9. Commit.
- [ ] 10. **App.** Cost: the code-heavy fixture in `StylerTests`, the existing ratio tests run on it, `testHighlightingCostsLittleOnAKeystroke` (R12). Measure first and record the numbers and the measured ratio in Deviations; run M10 and M1′ ("no cache") against the ratio test and record what each does. Commit.
- [ ] 11. **App.** `SelfTestHighlight.swift`, the `PrintRendererTests` PDF case. `scripts/ci-local.sh` on a desktop session (`caffeinate -d`, a copy with its own bundle ID). Commit.
- [ ] 12. Docs (`CLAUDE.md`, `README.md`, `docs/ROADMAP.md`; `ROADMAP.md` hunk staged on its own if you have edits in it). Commit.
- [ ] 13. Verifier agent (a fresh reviewer that reads the spec, this plan and the diff, re-runs the proof and the mutations it doubts), then `review.md`, written by hand in the format of earlier changes: the `ai-sdlc` skills are not installed in this session.

## Risks

- **Merge conflicts with the five sibling branches.** On 2026-11-26 only `claude/supsub-ids-toc-d868a6` has code commits, and its diffs to `DocumentRenderer.swift` and `MarkdownAnalyzer.swift` do not touch `codeBlock` or `recordCopyableText`. The native-Mermaid and math branches are the likely ones to edit `codeBlock` in both files later (the Mermaid branch around the `mermaid` test, math perhaps a ` ```math ` case). Guard: the edits here are the call in `recordCopyableText`, two initialiser arguments, and the non-Mermaid `else` branch of `DocumentRenderer.codeBlock`; everything else is in new files. A sibling that adds a fenced language of its own (math) must keep it out of `CodeLanguage`, which it will, since `math` is not in the alias table. Pinned `<pre><code>` strings will conflict mechanically.
- **Keystroke cost (R12).** Every keystroke runs `styleAll` over the whole document (into the detached copy), so every token is re-applied on every key even with a perfect cache, and `StyleDiff` compares more runs. With one tenth of 180 KB in code that is a few thousand `addAttribute` calls next to the tens of thousands the body already makes; I expect about 1.1× and have not measured it. Guard: step 10 measures before any bound is written; if it is over 1.25×, applying only the lines `style(lines:)` would restyle is not an option (DW-024 relies on the full restyle for equivalence), so the fallback is to merge adjacent same-kind pieces and skip tokens whose kind is plain in the palette, and to report if that is still not enough.
- **Lexer bugs on real code** (a keyword list missing an entry, a heuristic misfiring). Lexer-level accuracy is the accepted bar; fixtures per language keep each fix visible. A wrong colour never moves text, since tokens change only colour.
- **A hostile input that makes one lexer slow.** D2's argument plus the scaling test on hostile inputs per language (long runs of `"\`, `/*/*/*`, `#"#"#"`, `<<<<`, `R"(` with no end, `$'`, 100,000 units on one line), with mutation checks that show the test can fail.
- **Wrong placement in a container.** The suffix rule rejects everything the probe found; a case it did not cover would show tokens shifted, never text changed. Guard: `CodePlacementTests` assert, for every probe row, that each token's document text equals its code text, and the fuzz test runs random quote/list/tab prefixes through the analyzer and asserts the same.
- **Palette equality.** Adding `customTokens` to synthesized `Equatable` could make two palettes that used to be equal differ. The places that compare palettes (`refreshPalette`, tests) compare a palette with one built the same way, so they still agree. `ThemeSelectionTests` and `ThemeStoreTests` run unchanged as the check.
- **Old stored themes.** A version 1 file has no `tokens` and must load exactly as before. Guard: a literal version 1 file (copied from the current writer's output) in `ThemeLibraryTests`, decoded and compared with today's palette plus derived tokens.
- **Catppuccin Latte looks less like Catppuccin** because the floors darken its yellows and peach by about a third. That is the spec's floor, and the sample shows it.
- **PDF colour readback.** I have not checked that PDFKit's `attributedString` of a WebKit-printed page carries foreground colours. If it does not, the test renders the page to a bitmap and checks that pixels under the keyword are closer to the keyword colour than to `codeText` (the `isCloser` method from `DrawingTests`).
- **A plan's mutation claims must be run** (the DW-016 and DW-024 lessons). None of M1–M10 has been run: there is no code yet. Each is run at the step named in Order of work, the result goes in Deviations, and a mutation that fails no test gets a test or its claim is dropped.

## Proof

Core tests:

- `HighlightFixtureTests` — one test per language file; every case's full token list matches (D5).
- `CodeLanguageTests` — every alias in the spec's table maps to its language in any ASCII case; `mermaid`, `math`, `""`, `swift{`-cut words, non-ASCII look-alikes (`ѕwift` with a Cyrillic s) map to nil.
- `HighlightInvariantTests.testRandomMutationsKeepTheInvariants` — per language, 200 seeded mutations of the fixture code (insert, delete, replace with characters from `"'\`/*#<>{}$@\n\t\\` and astral characters); each result is sorted, non-overlapping, inside the code, has no range starting or ending inside a surrogate pair and none that is only line breaks.
- `…testHostileInputsFinish` — the inputs of the Risks section, each 100,000 units, every language.
- `…testFourTimesTheInputCostsAtMostEightTimes` — per language, the fixture code repeated to 20,000 units and to 80,000 units, plus the hostile inputs at 25,000 and 100,000; median of five thread CPU times (`clock_gettime(CLOCK_THREAD_CPUTIME_ID)`, as `DocumentAssembleTests`); asserts ratio ≤ 8; prints `TIMING:`; no absolute budget unless `CI` is unset.
- `…testOverTheCapThereAreNoTokens` — 100,001 units gives `[]`, 100,000 does not.
- `CodePlacementTests` — every probe row; the three tab rows give nil `lineStarts`; `language` lower-cased and `""` for indented blocks; a table cell analysis has no records.
- `HighlightCacheTests` — same key twice lexes once; a changed text or a changed language lexes again; entries unused by a pass are dropped; `CodeHighlights` splits a multi-line comment into one piece per line and none on the `> ` prefix.
- `TokenColorsTests` — the D12 table exactly; floors for the six built-ins, derived colours on the D10 page set and 300 random pages; ΔE\*ab ≥ 15 for the five kinds and codeText in each built-in theme.
- `ThemeLibraryTests` — round trip with `tokens`; a version 1 literal loads with derived tokens; `tokens` with a number, an unknown kind, `"#zz"`, `null`, or `tokens: "x"` loads the theme with derived colours for the bad entries; `testStoredThemesStillWriteExactlyThePaletteKeys` unchanged; `testStoredThemesWriteTheThirteenTokenKeys`.
- `VSCodeThemeTests` — a theme with `comment`, `string`, `storage.type` and `entity.name.function` rules gets them (flattened, legible); a kind without a rule is derived; hostile and 300 random themes meet the token floors.
- `HighlightExportTests` — the class rule (allowed, too long, a space, `<`, non-ASCII, Mermaid); for every fixture, stripping the tags gives today's escaped code; the body passes `HTMLSanitizer.scan` unchanged; `PrintStyle` has the 13 rules from the light set and italics on comments; R23: for every fixture, the spans read back from the export equal the analyzer-placed tokens' texts and kinds, inside a top-level fence, a quote and a list item.

App tests (`HighlightEditorTests` unless named):

- Each kind's colour on a sample character of `highlight-demo.md`; code in a quote and in a list item coloured, its `> ` and indent not; the `>\t` block plain; unknown language, indented and Mermaid blocks attribute-identical with today (compared with the same document styled with highlighting unavailable); fence lines identical, hidden and revealed; line fragment rectangles of every code line equal to that baseline (R7).
- Source view: one plain run (without emoji in the document, per the gotcha); folded code lines carry only the collapse attributes; selection drawing via `DrawingTests`' existing code-card pixel test with a highlighted block; `copyCodeBlockAtCaret` puts the same text as before.
- R10: open the document (n lexer runs for n supported blocks), type in body text, move the caret through every line, undo: zero further runs; type in one block: exactly one run.
- R11: `recordEdits` while typing a letter inside an identifier in a code block: every edited range is inside that line; typing `/*` mid-block: edits inside the block only.
- R14: switch appearance, switch the light theme, import and remove a theme: zero runs, new colours on the attributes.
- `TypingStabilityTests.testRestyleMatchesAFreshStyle` and `testRestylingAnUnchangedDocumentWritesNothing` with `highlight-demo.md`, after a letter typed in code, a backspace, an undo and a caret move.
- `StylerTests`: `testLargeDocumentStylesQuickly` and `testRestylingCostsLittleMoreThanStyling` also run on the code-heavy fixture (the 180 KB document with every tenth section replaced by a fenced block, a mix of the 23 languages, about 18 KB in all); `testHighlightingCostsLittleOnAKeystroke` (R12): median of nine `h.type("a")` in body text, highlighted document against the `zz` baseline (D15), ratio ≤ 1.25, `TIMING:` line with both numbers.
- `PrintRendererTests`: a PDF of a Swift block shows the keyword in the light keyword colour (D12 or the pixel fallback in Risks).
- Real app, `SelfTestHighlight`: opens `highlight-demo.md` in the packaged app, reads the colours per kind from the attributes, compares every code line's fragment rectangle with the same document with unknown languages, switches theme and checks the new colours; writes them into `selftest-report.txt`.

Mutation checks (none run yet; each at the step named, results in Deviations):

- M1 (step 2): make the C-family string scanner restart from the opening quote after each escape → `testFourTimesTheInputCostsAtMostEightTimes` must fail on the `"\\a…` input.
- M2 (step 3): decide JavaScript regex context by scanning back to the start of the line → the scaling test must fail on a long line of `a/b/c/…`.
- M3 (step 4): compare a heredoc terminator at every position instead of at line starts → the shell scaling test must fail; and drop the terminator check → the Shell fixture must fail.
- M4 (step 7): skip the suffix check in `CodePlacement` (place by order alone) → the `>\t` row of `CodePlacementTests` must fail.
- M5 (step 8): escape the whole code once and insert spans at the unescaped offsets → the stripped-equivalence test must fail on the `&`/`<` fixture cases.
- M6 (step 9): call `prepare` only in `styleAll(into:)`, not in `style(lines:)` → `testRestyleMatchesAFreshStyle` must fail after an edit inside a block followed by a caret move.
- M7 (step 9): don't clear the colour table on a palette change → the R14 test must fail.
- M8 (step 9): leave the language out of the cache key → "changing ` ```js ` to ` ```py ` lexes once" must fail.
- M9 (step 9): rebuild the cache on every `prepare` (no lookup) → the R10 tests must fail. This is "no cache" for R10.
- M10 (step 10): apply token colours one UTF-16 unit at a time → the R12 ratio test is expected to fail; recorded either way.
- M1′ (step 10): "no cache" (M9) against the R12 ratio test, recorded as measured; see Spec question 1.

Must pass before the change is complete:

```
scripts/linux-test.sh
swift test --filter 'Highlight|CodePlacement|CodeLanguage|TokenColors|ThemeLibrary|ThemeCatalog|VSCodeTheme|DocumentHTML|CodeBlock|PrintStyle'
swift test
scripts/ci-local.sh        # build, all tests, package, real-app e2e: "ALL CHECKS PASSED", highlight step included
```

The spec's requirements, item by item:

| Requirement | Proven by |
|---|---|
| R1 aliases | `CodeLanguageTests` |
| R2 blocks without tokens | `CodeLanguageTests`, `CodePlacementTests`, cap test, the "identical with today" editor test |
| R3 tokens and invariants | fixture tests, fuzz test |
| R4 per-language rules | one fixture case per rule row |
| R5 never fails, linear | hostile inputs, scaling test, M1–M3 |
| R6 placement and fallback | `CodePlacementTests` (probe rows), the fuzz over containers, M4 |
| R7 colour, geometry | per-kind attribute test, fragment-rectangle comparison, self-test; D8 (no italics) |
| R8 fence lines | fence-line attribute test |
| R9 path equivalence, no-op | `TypingStabilityTests` with the demo, M6 |
| R10 cache | lexer-run counting, M8, M9 |
| R11 edited ranges | `recordEdits` tests |
| R12 cost | ratio tests on the code-heavy fixture, the 1.25× test, M10, M1′ |
| R13 source view, folds, Mermaid, selection, copy | the corresponding editor tests and the existing suites |
| R14 theme switch | R14 test, M7 |
| R15 built-in colours | `TokenColorsTests` table, the sample |
| R16 imported colours | `VSCodeThemeTests` |
| R17 derived | `TokenColorsTests` |
| R18 stored format | `ThemeLibraryTests` |
| R19 floors and distinctness | `TokenColorsTests`, `ThemeCatalogTests`, `VSCodeThemeTests` |
| R20–R22 export | `HighlightExportTests`, `PrintStyleTests`, `PrintRendererTests`, M5 |
| R23 agreement | `HighlightExportTests` agreement case |
| R24 unchanged | the existing suites (`CodeBlockTests`, `FoldingTests`, `TOCTests`, `TableLayoutTests`, `CalloutTests`, `ExternalChangeTests`…) green, unchanged except D14 |

## Spec questions

Answered at the plan's approval on 2026-11-26:

1. R12's mutation: accepted as proposed. The lexer-run counting of R10 proves the cache (M9); the 1.25× test guards the cost of applying colours (M10); step 10 records what "no cache" does to the ratio. The spec's R12 was amended to say so.
2. Italics: colour only in the editor (D8); the export keeps italic comments (R22).
3. Catppuccin Latte: the darkened values are accepted with the sample.
4. A fence sharing its line with `>` or a list marker: as written, no change.

## Deviations

- Step 1: besides `Highlighter.tokens(_:language:)` there is `Highlighter.tokens(_:infoWord:)`, which resolves the word and carries the one dialect D3 needs (`scss`/`less` get `//` comments), so `CodeLanguage` keeps exactly the 23 cases of R1 and no separate flag type is needed. `CodeLanguage.firstWord(of:)` is the analyzer's cut (space, tab, `{`) plus the ASCII lower-casing; `init?(infoWord:)` folds ASCII only, so the Kelvin sign, a dotted capital I or a Cyrillic look-alike never match. The scaling test counts the smaller input's time as at least 2 ms, because a ratio of two times near the clock's resolution is noise (the languages that still return `[]` take microseconds); a quadratic lexer is far over 8× with or without the floor (see M1, M2).
- Step 2, engine: `CLikeSpec` is a `final class` (built once per language, never changed; `init(copying:)` for C++ and Objective-C, which start from C), not a struct, and the lexers read the code through an `UnsafeBufferPointer` borrowed for the one `Highlighter.tokens` call. With a struct and an array, a debug build copied the spec with all its sets and retained the array on every read; the scaling test took 109 s, now about 30 s (lexing is about 90 ns per unit in a debug build). Output is unchanged.
- Step 2, found by the scaling test before it was committed: a Swift/Kotlin backtick identifier first computed its line's end, so a line of backticks was quadratic (the test hung). It now scans only to the next backtick or line break.
- Step 2, rules the plan did not spell out, each pinned by a fixture case: Objective-C calls a capitalised word before `(` a function (`NSLog(`, `NSMakeRect(`), not a type (`callBeatsCapital`); a word after a single `.` is a member and never a keyword or constant, except `await` in Rust and `self`/`init` in Swift (`memberKeywords`); `0..10` is two numbers (a `.` after `.` does not start a fraction); Rust `r#type` is a plain raw identifier and `name!` a macro (`function`, the `!` included); Rust `#[…]` and Swift `#if`/`#selector` are `meta`; the declarer rule (D3) also has type declarers (`struct`, `class`, `enum`, `type`, `typename`…), which matter in C, C++ and Go, where capitals are not types, and `fun String.ext()` names `ext`, not the receiver. Contextual words that are usually names stay plain (Swift `left`/`none`, Kotlin `value`/`field`/`get`/`set`, Java `module`/`to`/`with`); `Languages.swift` says so.
- Step 2, hostile inputs: the plan's M1 input "`"\\a…`" was first written as the repeated pattern `"\a`, which is many short strings, not one long one. The tests now also have *openings* (a prefix once, then a body repeated: `"` + `\a…`, `` ` `` + `\a${…`, `R"x(` + `)x…`, `/*` + `/*…`, `<<<EOT` + near-terminators, a regex), used by both the hostile and the scaling tests.
- Step 3, **PHP outside the tags (departs from D3, please confirm):** a block with no `<?php` or `<?=` anywhere is read as PHP from its first character, because most ```` ```php ```` snippets in Markdown leave the tag out and would otherwise get no colour at all. A block that has an opening tag keeps D3's rule (nothing lexed outside the tags, the tags `meta`, `?>` ends PHP mode outside strings and block comments). One detail D3 did not spell out: as in PHP itself, a `//` or `#` comment ends at `?>`.
- Step 3, other rules pinned by fixture cases: PHP words are matched case-insensitively (`IF`, `TRUE`, `__LINE__`); a word after `->` is a member in PHP (`$r->list()` is a call, not the keyword); after a function declarer (`function`, `fun`, `fn`, `func`) the next word is the name even when it is a keyword (PHP `function list()`); PHP `#[…]` is an attribute (`meta`), not a comment; PHP double-quoted strings keep `{$…}` and `${…}` interpolations inside the string (their own quotes do not end it), and PHP heredocs and nowdocs are strings to their terminator; JavaScript `#!` on the first line is a comment; TypeScript adds its own keywords and lower-case built-in types (`string`, `number`, `unknown`…) to JavaScript's. The regex rule is exactly the spec's list (`( , = : [ ! & | ? { } ;`, `return`, the start); `=>` and other keywords are not in it, so `x => /re/` reads the `/` as division (accepted, lexer-level).

- M1 (step 2): `quoted` re-walked from the opening quote to the current position after every escape (output unchanged, cost quadratic). `testFourTimesTheInputCostsAtMostEightTimes` **fails**: C, `"` + `\a…`, 0.74 s for 25,000 units and 12.2 s for 100,000, ratio 16.5 against the bound of 8 (and over the 1 s developer-machine budget); the plain `"\` run failed too (ratio 17.3, Swift) in a first run. To keep the mutation run short, the test's loops were limited to that language and input for the run (temporary, reverted with the mutation; the unmutated test runs every language and input). Reverted; the unmutated suite is green.
- M2 (step 3): the JavaScript regex context decided by walking from the start of the line to the `/` (output unchanged, cost quadratic on a long line). `testFourTimesTheInputCostsAtMostEightTimes` **fails**: JavaScript, `a/` repeated on one line, 1.72 s for 25,000 units and 31.0 s for 100,000, ratio 18.0 against 8. The run was limited to that language and input as for M1; reverted.
- Step 2 proof: `swift test --filter 'DownwriteCoreTests\.(Highlight|CodeLanguage)'` green (fixtures for Swift, Objective-C, C, C++, Java, Kotlin, Go, Rust; worst scaling ratio 4.6 on an unmutated run).
- Step 3 proof: the same filter green, 23 tests (fixtures for the eleven C-family languages; worst scaling ratio 4.7, C `#\n`). The scaling test takes about 30 s of CPU in a debug build with eleven lexers written. `swift test --filter DownwriteCoreTests`: 815 tests, 0 failures.

## Verifier findings

## Review
