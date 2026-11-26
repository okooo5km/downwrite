---
type: spec
id: 2026-11-26-mermaid-native
intent: ./intent.md
status: approved
approved: 2026-11-26
amended: 2026-11-26   # R10 to R10c and the bundled Inter font: keep beautiful-mermaid's visual design (product owner's instructions after approval)
---

# Spec: Native Mermaid rendering

## Summary

A Mermaid block is parsed, laid out and turned into a picture by Swift code that ships in this repository. The code is the platform-free pipeline of `beautiful-mermaid-swift` 1.0.4 (MIT), vendored, with its ELK layout call replaced by an adapter onto the vendored `dagre-swift` (MIT), plus four diagram types written here: pie, gantt, mindmap and timeline. One function in a Linux-testable module takes a source and a set of colours and returns an SVG with concrete colours; the editor draws that picture without a web view, and the export inlines it. Every other diagram type shows a friendly note above its source. `mermaid.min.js`, `mermaid-renderer.html`, `MermaidService` and the `.svg` web-view mode of the diagram card are removed.

## Requirements

Rendering (platform-free, tested on Linux)

- **R1** — One pure, synchronous entry point takes a Mermaid source and a diagram theme and returns one of: an SVG, *unsupported type* (with the type's name as written), or *syntax error* (with a one-line message). It never throws, traps, blocks on anything outside its inputs, or reads the clock, the locale, the time zone, the screen or a font.
- **R2** — The result depends only on the source and the theme: the same inputs give byte-identical SVG, on macOS and on Linux.
- **R3** — These types are drawn: `flowchart`/`graph`, `stateDiagram`/`stateDiagram-v2`, `sequenceDiagram`, `classDiagram`, `erDiagram`, `xychart-beta`, `pie`, `gantt`, `mindmap`, `timeline`. For the first six the accepted syntax is what the vendored library accepts; for the last four it is the subset in *Behaviour details*.
- **R4** — Any other first keyword that Mermaid 11 knows (`journey`, `gitGraph`, `quadrantChart`, `sankey-beta`, `requirementDiagram`, `C4Context` and its siblings, `block-beta`, `packet-beta`, `kanban`, `architecture-beta`, `zenuml`, `radar-beta`, `treemap-beta`) is *unsupported type*. A first keyword Mermaid does not know, or an empty block, is *syntax error*. Front matter (`---` … `---`), `%%` comments and `%%{init: …}%%` directives before the keyword are skipped; directives are otherwise ignored.
- **R5** — The SVG is self-contained and concrete: every colour is a literal (`#rrggbb` or `rgba(…)`), and it contains no `<style>`, no `var(`, no `color-mix(`, no `@import`, no `<script>`, no `<foreignObject>`, no embedded font, no event-handler attribute, no `href` or `url(` other than a `#fragment` reference to an id in the same SVG, and no external resource of any kind. Its root has a `viewBox` and matching `width`/`height`, so `MermaidSupport.intrinsicSize` keeps working. A test asserts all of this for every fixture.
- **R6** — Text from the source reaches the SVG only as escaped character data or escaped attribute values. `<br>`, `<br/>` and `\n` in a label are line breaks; any other markup in a label is shown as literal text. `DocumentAssemble.unsafeSVG` never matches the output for any fixture, including labels made of `<script>`, `onerror=` and `javascript:` text (the check is case-insensitive on text content too, so such a label is written so that it cannot match: see *Behaviour details*).
- **R7** — Text is measured with a width table, not a font, so layout is the same everywhere. The table covers Latin, digits, punctuation and full-width (CJK, kana, hangul, full-width forms, emoji) characters. For every fixture, with the label drawn in the system font at the size the SVG names, no node label is wider than the box drawn for it (a macOS test measures this with CoreText; Chinese and mixed Chinese/Latin labels are in the fixtures).
- **R8** — Size is bounded. A source longer than 50,000 UTF-16 units, or a graph of more than 500 nodes or 1,000 edges (or the equivalent count for the other types: messages, tasks, slices, mindmap nodes, timeline events), is *syntax error* with the message "Diagram is too large to draw". Every fixture renders in under 1 s, and a graph at the bound in under 5 s (the probe measured 2.4 s for 500 nodes and 1,000 edges in a release build; rendering is off the main thread and the export has its 20 s race), in CPU time on the calling thread, compared in the test as a ratio to a baseline measured in the same run (CLAUDE.md, timing rule), with an absolute budget only when `CI` is unset.
- **R9** — A robustness test feeds at least 2,000 mutated sources (deletions, duplications, swapped lines and random bytes applied to the fixtures, from a fixed seed) through R1 and requires an answer for each within the R8 budget, with R5 holding for every SVG returned.

Colours

- **R10** — The look is `beautiful-mermaid`'s own (product owner, 2026-11-26: that design is why the library was chosen). A diagram theme is that library's theme, unchanged in meaning: the inputs `bg`, `fg` and the optional `line`, `accent`, `muted`, `surface`, `border`, with every derived colour computed by the library's own mixing ratios, and its fonts, weights, stroke widths, corner radii, arrowheads, edge-label style and group headers kept as upstream draws them. The only difference is where the mixing happens: in Swift, to concrete colours (R5), instead of in CSS. A test renders the upstream sample diagrams with an upstream built-in theme and compares every colour in our SVG with the value the upstream CSS formulas give (computed independently in the test), within 1/255 per channel.
- **R10a** — One pure function in `DownwriteCore` maps a `Palette` onto those inputs, adding no stored field to `Palette`, `ThemeDefinition` or `StoredTheme`: `bg` = `background`, `fg` = `text`, `accent` = `accent`, `muted` = `secondaryText`, and `line`, `surface` and `border` left unset so the library derives them (edges 50 %, node fill 3 %, borders 20 % of `fg` over `bg`). That near-page node fill is the library's look; the editor's own `codeBackground`, `rule` and `inlineCodeBackground` are deliberately not used (probe, 2026-11-26). Where a derived colour misses an R11 floor in some theme, it is nudged toward the better of black and white until it meets it, and not otherwise touched; the plan records, per upstream built-in theme, whether any nudge fires (the aim is none).
- **R10b** — Pie, gantt, mindmap and timeline are drawn in the same visual language: the same derived colours, font, weights, stroke width, corner radius and label treatment as the inherited types, so a document with a flowchart and a gantt chart reads as one design. Pie follows the styling of the upstream pie proposal (pull request 4 of `beautiful-mermaid-swift`) where it has one. Series colours (slices, sections, branches, xychart series) are the library's own series scheme if it has one (xychart); otherwise tints derived from `accent` and `fg` by the library's mixing approach, each at least 3.0 against the page. A by-eye check against the upstream gallery is part of verification.
- **R10c** — Edge routing is part of the look. Flowchart, state, class and ER edges are drawn in upstream's style (orthogonal segments with its corner treatment, its arrowheads and label pills) even though the routes come from dagre: the adapter turns dagre's points into routes of that style. If the build's first step shows this cannot be done to an acceptable standard, the build stops and the product owner sees the pictures (see Flags).
- **R11** — For the six built-in themes and the 300 random imported themes `VSCodeThemeTests` generates: label text on node fill, on group fill and on note fill is at least 4.5; edges against the page at least 3.0; each series colour at least 3.0 against the page; text drawn on a series colour is whichever of black or white has the higher contrast with it and reaches at least 4.5.
- **R12** — In the editor a diagram uses the theme of the window's current palette, and is drawn again when the palette changes (built-in or imported theme, light/dark switch, `ThemeStore` reload). The card's identity includes the diagram theme, replacing the `dark` flag.
- **R13** — The export uses the theme of the Downwrite light palette whatever the window shows. The same document exported from a dark window, a light window and an imported theme gives byte-identical HTML.

Editor

- **R14** — No `WKWebView` is created for a Mermaid card or for rendering Mermaid, at any time. (Image and HTML cards are unchanged.) A test opens a document with one diagram of each drawn type and finds no web view under the editor.
- **R15** — The card draws the picture from the R1 result with CoreGraphics, fitted by `MermaidSupport.fittedSize` as today (never upscaled, at most 640 pt tall, 16 pt padding, `codeBackground` card with the 12 pt corner). It is sharp on Retina and when the window moves between screens. What the card draws and what the export shows for the same source and theme have the same geometry (one layout, two back-ends at most): a test compares positions of nodes and labels between the two.
- **R16** — Collapse while the caret is outside, the reserved height on the block's last line, moving an unchanged card with its block, hiding in folds and in the source view, and click-through behave exactly as before; `DiagramOverlay.layoutProblems` stays empty in the existing scenarios. The existing editor tests in `MermaidTests` keep their assertions (adapted only where they named the web service).
- **R17** — Rendering runs off the main thread. Editing a diagram's source shows the new picture without a "Rendering…" flash for diagrams that render in under 100 ms: the old picture stays until the new one is ready. Typing in a diagram's source moves neither the scroll position nor the lines above the block (DW-024); the height reserved below the block changes only when the new picture's fitted height differs.
- **R18** — *Syntax error* shows the card as today: "Diagram error — *message*" in the error colour, 56 pt reserved. *Unsupported type* shows a calm note in `secondaryText`, not the error colour: "Downwrite cannot draw *journey* diagrams yet." with the same reserved height, and the source is one caret move away as for any collapsed block. Neither is announced or logged.
- **R19** — The card has an accessibility label: "Diagram: *type*" plus the diagram's title when the source gives one (`title`, `accTitle`), so VoiceOver does not meet an anonymous image.

Export and print

- **R20** — The export renders each diagram through R1 with the light theme, off the main thread, and passes the outcome through the existing `DiagramOutcome` → slot → `rewriteSVGIDs` → `unsafeSVG` path unchanged. *Syntax error* gives today's note and source. *Unsupported type* gives the note "Downwrite cannot draw *journey* diagrams yet." above the source in a `<pre>`, in the muted note style.
- **R21** — The `renderDiagram` seam and the timeout race in `DocumentOutputController` stay (tests use them, and R8 is a budget, not a proof), with the default now the native renderer. `MermaidService.render`'s "ignores cancellation" caveat goes with the service.
- **R22** — In a real PDF (read with PDFKit, as `PrintRendererTests` do) a diagram of each drawn type is present, has its text selectable, uses no colour outside the light theme's set, and a tall diagram still fits one page in portrait and landscape.

Removal and licences

- **R23** — `Sources/Downwrite/Resources/mermaid.min.js`, `mermaid-renderer.html`, `Mermaid.swift` (`MermaidService`), `MermaidSupport.page(wrapping:)` and `DiagramView`'s `.svg` web-view mode are deleted, with their tests replaced. `dist/Downwrite.app` is smaller than before the change; the number is recorded in `review.md`.
- **R24** — No package with a non-permissive licence is added. `Package.resolved` gains no entry: the vendored code is source in this repository. A test fails if `Package.swift` or `Package.resolved` names `elk`, and if any vendored file imports `ElkSwift`.
- **R25** — `THIRD-PARTY-NOTICES.md` drops the Mermaid 11.17.2 row and the "Libraries inside the Mermaid bundle" section and gains rows for `beautiful-mermaid-swift` (MIT, © its authors, the commit vendored, "modified: ELK layout removed") and `dagre-swift` (MIT, the commit vendored), each with its licence text under `ThirdParty/` and a `VENDORED.md` beside the vendored sources listing origin, commit and every local change. `LicenseTests`, `AppTests`, `scripts/ci-local.sh` and `.github/workflows/ci.yml` check the new files instead of `mermaid-LICENSE.txt`. Mermaid itself is named only as the syntax being read.
- **R26** — `README.md` lists the drawn types and says the rest show their source; `CLAUDE.md`'s Mermaid, export and gotcha paragraphs describe the new pipeline. `FEATURE-LIST.md` gets no row until a tagged release (project rule).

## Out of scope

- journey, gitGraph, quadrant, sankey and the other types in R4. Each is a later change.
- Pixel or layout parity with mermaid.js, and node-for-node layout parity with upstream `beautiful-mermaid` (the layout engine differs). The *style* is upstream's (R10 to R10c); positions may differ.
- Honouring `%%{init}%%` theme variables, `classDef`/`style`/`linkStyle` colours beyond what the vendored library already honours, `click` handlers, links and tooltips (never emitted: R5).
- Icons (`fa:fa-…`, mindmap `::icon()`), images in nodes, Markdown-in-label formatting, KaTeX in labels: shown as plain text or dropped as listed in *Behaviour details*.
- The ASCII renderers and the AppKit image renderer of the vendored library: not vendored.
- Interaction with a diagram (zoom, pan, copy as image).
- Tracking upstream: after vendoring, the code is ours. No sync script.

## Design

### Interfaces

The shapes are the contract; names may differ in the plan if the tests say the same thing.

```swift
// New target `DownwriteDiagrams`: Foundation only, builds and tests on Linux, depends on nothing.
public struct DiagramTheme: Hashable, Sendable {          // beautiful-mermaid's theme inputs, concrete sRGB
    public var bg, fg: DiagramColor
    public var line, accent, muted, surface, border: DiagramColor?
    public var fontFamily: String
}
public enum DiagramResult: Sendable, Equatable {
    case svg(String, kind: String, title: String?)
    case unsupported(kind: String)
    case syntaxError(String)
}
public enum NativeMermaid {
    public static func render(_ source: String, theme: DiagramTheme) -> DiagramResult
    public static func kind(of source: String) -> String?  // first keyword after front matter, comments and directives
}

// DownwriteCore (depends on DownwriteDiagrams)
extension Palette { public func diagramTheme(fontFamily: String) -> DiagramTheme }   // R10a
extension MermaidSupport { public static func unsupportedNote(kind: String) -> String }                  // one wording, editor and export
```

### Files and components involved

- **New** `Sources/DownwriteDiagrams/Vendor/BeautifulMermaid/` (the `Mermaid/` pipeline minus the ASCII files), `Vendor/Dagre/`, `ElkToDagre.swift` (the replacement for `elkLayoutSync`: same dictionary in and out, so the vendored layout files change as little as possible), `Flatten.swift` (the CSS-variable and `color-mix()` resolution now done with plain arithmetic at the point the SVG is written, replacing the AppKit helper), `Pie.swift`, `Gantt.swift`, `Mindmap.swift`, `Timeline.swift`, `TextWidths.swift`, `NativeMermaid.swift`. A separate target, not `DownwriteCore` itself, so about 25k lines of vendored code stay out of Core's build and warnings, and the licence boundary is a directory.
- **New** `Tests/DownwriteDiagramsTests/` and `Tests/Fixtures/diagrams/` (one `.mmd` per case: at least six per drawn type, CJK labels, hostile labels, each unsupported keyword).
- `Sources/DownwriteCore`: `MermaidSupport.swift` (drop `page(wrapping:)`, add the note), `Palette` extension, `Package.swift` target wiring.
- `Sources/Downwrite/Previews.swift`: `DiagramView` gains a drawn mode in place of `.svg`; `DiagramOverlay.Entry` identity takes the `DiagramTheme`; `start` calls the native renderer on a background task.
- `Sources/Downwrite/DocumentOutput.swift`: default of `renderDiagram`.
- **Deleted**: `Mermaid.swift`, the two resources.
- Tests and self-tests named in the intent; licence files; docs.

### Behaviour details

**How the card draws without a web view.** The SVG our writer emits is a small, known subset (`svg g rect circle ellipse line polyline polygon path text tspan defs marker`, presentation attributes, `transform` with translate/rotate/scale). The app reads that subset into a display list and draws it with CoreGraphics and CoreText. A Linux test asserts that every element and attribute in every fixture's SVG is in the subset, so a writer change that the card cannot draw fails in Core, not on screen. The alternative, `NSImage` reading SVG data, is rejected unless the plan's probe shows it draws markers, dashes and text anchors of every fixture correctly: it is a system decoder with undocumented coverage. The plan decides between the display list and vendoring the library's own CoreGraphics renderers (which would need four new ones and a second geometry to keep equal); R15's geometry test holds either way.

**Hostile labels and `unsafeSVG`.** `unsafeSVG` matches `<script`, ` on…=` and `javascript:` anywhere in the string. Escaping turns `<script` into `&lt;script`, which no longer matches; ` onerror=` and `javascript:` inside a label would still match and turn a harmless diagram into "not safe to include". The writer therefore encodes `=` after an `on…` word and the `:` of `javascript:` in character data as numeric references (`&#61;`, `&#58;`), which draw identically.

**The four new types: accepted syntax.**

- `pie`: `pie`, optional `showData`, optional `title …` on the keyword line or its own line; rows `"label" : number` (non-negative, decimals allowed). Slices in source order, clockwise from 12 o'clock, legend to the right with the label and, with `showData`, the value; percentages on slices of at least 4 %. All-zero or no rows is a syntax error. More than eight slices cycle the series colours with alternating lightness.
- `gantt`: `title`, `dateFormat` (tokens `YYYY MM DD HH mm`, default `YYYY-MM-DD`), `axisFormat` (the `%Y %m %d %b %e %H %M` subset; default `%Y-%m-%d`), `excludes weekends` and explicit dates, `section`, and tasks `name : [crit,] [done|active,] [milestone,] [id,] [start|after id[ id…],] end|duration` with durations in `m h d w`. All dates are UTC. Bars per section in a section colour; `done` muted, `active` in the emphasis colour, `crit` with a border in the fourth series hue; milestones are diamonds. No today marker (R1: no clock). `todayMarker`, `tickInterval`, `weekday`, `click`, `includes` and `inclusiveEndDates` are accepted and ignored except `inclusiveEndDates`, which is honoured; a date that does not parse or an `after` naming an unknown id is a syntax error naming the line.
- `mindmap`: indentation tree (spaces or tabs, deeper means child, as Mermaid resolves mixed levels); node forms `id`, `id[square]`, `id(rounded)`, `id((circle))`, `id))bang((`, `id)cloud(`, `id{{hexagon}}`; `::icon(…)` and `:::class` lines are dropped. Layout is a horizontal tree: root centred, top-level branches split left and right in source order, each branch in one series colour. Exactly one root, else a syntax error.
- `timeline`: `title`, `section`, rows `period : event [: event…]` and continuation rows `: event`. Periods left to right on one axis, events stacked under their period, sections as coloured bands over their periods (without sections, each period takes the next series colour).

**Vendored library, known edits.** Remove `import ElkSwift` (51 files) and the ELK instance file; replace `elkLayoutSync`; drop the Google Fonts `@import` and the `<style>` block in favour of presentation attributes with concrete colours; replace the Darwin/Glibc-only bits; fix what Swift 6.3 (language mode 5) and swift-corelibs-foundation reject. Each edit is listed in `VENDORED.md`. Edge routes follow R10c.

**Font.** Inter, as upstream, with upstream's sizes and weights. Upstream fetches it from Google Fonts; here the font files (SIL OFL 1.1, only the weights the renderer uses) ship in the app bundle, because a remote fetch would make the picture depend on the network and R5 forbids remote resources. The SVG names `Inter` first, then `-apple-system, "Helvetica Neue", Arial, sans-serif`. Upstream's second font, JetBrains Mono for class members and ER attributes, is not bundled: those use `ui-monospace, "SF Mono", Menlo, monospace`, the editor's own code font family.

- Editor: the app registers the bundled files for its own process at launch and the card draws with them.
- PDF and print: the print web view's page gets `@font-face` rules with the files as `data:` URIs, so the PDF embeds Inter.
- HTML export: the same `@font-face` rules go in the page's `<head>` (not in the SVG, which stays free of `<style>`), only when the document has at least one drawn diagram. `HTMLSupport.contentSecurityPolicy` gains `font-src data:` and nothing else. The plan measures what this adds to an exported file and, if it is more than about 150 KB, subsets the files to the Latin ranges at build time or proposes dropping the embed for HTML (fallback fonts, R7's margin) for you to decide.
- The width table is generated from Inter's own advance widths for the ranges Inter covers, and uses 1 em for full-width characters (CJK falls back to the system's font) with a 6 % margin, which is what makes R7 hold for fallbacks.
- `ThirdParty/` and `THIRD-PARTY-NOTICES.md` gain Inter (OFL); R25's checks cover it.

## Flags

- **Inter is bundled** (product owner, 2026-11-26), a new asset under SIL OFL 1.1. R23's "the bundle is smaller" still has to hold with it in.
- **Quality risk taken knowingly.** Route A was chosen without a spike. The first step of the build is therefore the proof: the vendored pipeline compiling in the new target and the six inherited types rendering every fixture through the dagre adapter, on macOS and in the Linux image. If that step shows the adapter cannot produce acceptable flowchart, class and ER layouts (overlapping nodes, edges through nodes, subgraphs that do not contain their members), the build stops there and comes back to you with pictures, before any of the four new types or the editor work is started.
- **Regression for some documents.** A document with a journey, gitGraph, quadrant, sankey or C4 diagram draws today and will show a note after this change. `MermaidTests.testRendersEveryCommonDiagramType` covers ten types today; the plan lists which of them stop being drawn.
- **`%%{init}%%` and per-diagram styling are dropped** where the vendored library does not already honour them. Today mermaid.js honours them.
- **Layout determinism across platforms (R2)** depends on dagre-swift and the vendored code using no hash-ordered iteration that reaches the output. If the Linux and macOS SVGs differ and it cannot be fixed cheaply, R2 weakens to "identical per platform" and you are told.
- **Sibling branches.** `Package.swift`, `Previews.swift`, `THIRD-PARTY-NOTICES.md`, `LicenseTests` and `CLAUDE.md` are likely touched by the LaTeX and syntax-highlighting branches too. This change adds a target and rows; it does not reorder what is there.
- **Backlog card still owed** (intent, open question 8).

## Verification

On a Mac with the display awake:

1. `scripts/linux-test.sh` green (one test per process under a timeout if run from macOS, per CLAUDE.md), including `DownwriteDiagramsTests`: every fixture's outcome, R5's concreteness scan, R6's hostile labels through `unsafeSVG`, R8's bounds and cost ratio, R9's 2,000 mutations, the subset scan, R10 (colour parity with the upstream formulas), R10a/R11 over six built-in and 300 random themes, and byte-identical SVG against golden files generated on macOS (R2).
2. `swift test` green: no web view for Mermaid (R14), geometry parity between card and SVG (R15), label fit by CoreText including Chinese (R7), theme switch redraws (R12), stillness while typing in a source (R17, through `recordGeometry`/`recordEdits`), error and unsupported cards (R18), export byte-identity across window themes (R13), the PDF checks (R22), and the licence guards (R24, R25).
3. `scripts/ci-local.sh --no-e2e` green; then with e2e, step 5 and the export step pass with the native renderer, and the bundle contains the two new licence files and no `mermaid.min.js`.
4. By eye, `dist/Downwrite.app` with a fixture document holding one diagram of each drawn type and two unsupported ones, in Downwrite light and dark, Catppuccin Latte and Mocha, Radix light and dark, and one imported VS Code theme: labels inside their boxes, no edge through a node, colours that belong to the theme, and side by side with the upstream gallery pictures of the same sources the same design (R10 to R10c); then Export as HTML and as PDF from a dark window and compare with the light one.
5. `du -sh dist/Downwrite.app` before and after, recorded in `review.md`.
