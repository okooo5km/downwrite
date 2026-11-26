# beautiful-mermaid-swift (vendored)

| | |
| --- | --- |
| Origin | https://github.com/lukilabs/beautiful-mermaid-swift |
| Tag | `1.0.4` |
| Commit | `6a23a29e91af8f5b3e9fc09945332ca193bd69ec` |
| Licence | MIT, © 2026 Craft Docs (`LICENSE`, identical to `ThirdParty/beautiful-mermaid-swift-LICENSE.txt`) |
| Vendored | 2026-11-26 |

After vendoring, the code is ours: there is no sync script and upstream is not tracked (spec, *Out of scope*). Every
local change is marked with a `// DW:` comment in the file; `grep -rn "// DW:" .` lists them.

## What was copied

- `Sources/BeautifulMermaidSwift/Mermaid/*.swift` into `Mermaid/`, file names unchanged, except the files listed below
  (27 files).
- `Sources/BeautifulMermaidSwift/Types.swift` into `Types.swift` (the `Mermaid/` files use its `MermaidGraph`,
  `PositionedGraph`, `LayoutConfig` and `DiagramType`).
- `LICENSE`, verbatim.

## What was left out

- The ASCII renderers, 27 files: `src_ascii_ansi.swift`, `src_ascii_canvas.swift`, `src_ascii_class_diagram.swift`,
  `src_ascii_converter.swift`, `src_ascii_draw.swift`, `src_ascii_edge_bundling.swift`, `src_ascii_edge_routing.swift`,
  `src_ascii_er_diagram.swift`, `src_ascii_grid.swift`, `src_ascii_index.swift`, `src_ascii_multiline_utils.swift`,
  `src_ascii_pathfinder.swift`, `src_ascii_sequence.swift`, `src_ascii_shapes_circle.swift`,
  `src_ascii_shapes_corners.swift`, `src_ascii_shapes_diamond.swift`, `src_ascii_shapes_hexagon.swift`,
  `src_ascii_shapes_index.swift`, `src_ascii_shapes_rectangle.swift`, `src_ascii_shapes_rounded.swift`,
  `src_ascii_shapes_special.swift`, `src_ascii_shapes_stadium.swift`, `src_ascii_shapes_state.swift`,
  `src_ascii_shapes_types.swift`, `src_ascii_types.swift`, `src_ascii_validate.swift`, `src_ascii_xychart.swift`.
- `Mermaid/src_elk_instance.swift` (the bridge to elk-swift, which is not vendored; replaced by
  `Sources/DownwriteDiagrams/ElkToDagre.swift`, which also declares the `ElkNode` alias that file declared).
- Everything else under `Sources/BeautifulMermaidSwift/`: `BeautifulMermaid.swift`, `CrossPlatform.swift`,
  `ImageRenderer.swift`, `Layout.swift`, `Parser.swift`, `Theme.swift`, `Render/` (13 files, the CoreGraphics
  renderers) and `Views/` (4 files, AppKit/UIKit views).
- `Package.swift`, `README.md`, `Tests/`, `Examples/`, `assets/`, `.github/`, `.gitignore`. None of upstream's
  `Package.swift`, scripts or tests was run.

## Local changes

1. **ELK removed.** In 22 files the `import ElkSwift` line became a `// DW:` comment; in 22 files the
   `public static let __elkVersion = ElkSwift.version` marker (and the "Marker to keep transpiled outputs linked to
   elk-swift runtime" comment above it, where there was one) became a `// DW:` comment; in `src_index.swift`
   `renderMermaidSVG` lost its `_ = ElkSwift.version` line. The one layout call, `elkLayoutSync`, is answered by
   `ElkToDagre.swift` with the vendored dagre (plan D2).
2. **ASCII bridge removed.** `original_src_class_types.toAsciiDiagram` (`src_class_types.swift`) deleted; it was the
   only reference from the vendored files to the ASCII code.
3. **No Core Graphics.** `Types.swift`: `import CoreGraphics` removed and its 10 `CGFloat` uses (the four
   `LayoutConfig` fields and their initialiser parameters, `EdgeStyle.strokeWidth` and its parameter) are `Double`.
4. **No bridging casts to `NSString`** (they do not compile with swift-corelibs-foundation): `value as NSString` became
   `NSString(string: value)` in `src_class_parser.swift` and `src_er_parser.swift` (`_groups`), and
   `(line as NSString).length` became `NSString(string: line).length` in `src_multiline_utils.swift`.
5. **Fixed output order (R2).** Iterations of a `Dictionary` or `Set` whose order reached the SVG:
   - `src_xychart_renderer.swift`, the dots: `for entries in columns.values` now walks the columns in first-seen order
     (`columnOrder`). It differed between launches (18 variants in 20 in the probe).
   - `src_renderer.swift`, the per-colour arrow markers for `linkStyle` strokes: `customStrokeColors` (a `Set`) is
     iterated `sorted()`.
   - `src_sequence_layout.swift`, the activation boxes: `activationStacks` is walked by actor position, then id,
     instead of `Dictionary` order.
6. **Order-independent iterations, left as they are** with a `// DW: order-independent because …` comment:
   `src_layout.swift` `fanOutGroups` and `fanInGroups` in `_bundleEdgePaths` (disjoint groups, each writes only its
   own edges), the two `allClaimedNodes` sets (membership only), the `_buildSubgraphOwnership` merge and the style
   merges in `_resolveInlineStyle`/`_resolveEdgeStyle`; `src_parser.swift` the five style merges (`mergeNodeStyle`
   and the `classDef`/`style`/`linkStyle` merges). Merging one dictionary into another gives the same result in any
   order because one dictionary's keys are distinct.
7. **Access control.** Every `public` and `open` modifier was removed (each file says so, with the count, in its
   first `// DW:` line), so every vendored declaration is `internal` to `DownwriteDiagrams` and nothing vendored is
   visible to `DownwriteCore` or the app. Upstream names such as `LineStyle` (also a `DownwriteCore` type),
   `DiagramType`, `Edge`, `Graph`, `Block`, `Note`, `Message`, `Actor` and the free functions `renderSvg` and
   `layout` would otherwise collide with or shadow names in the modules that import this one. Nothing was renamed.
   Tests reach the vendored code through `@testable import DownwriteDiagrams`. To compare a file with upstream,
   delete the `public `/`open ` modifiers from the upstream copy first, for example
   `perl -pe 's/\b(?:public|open)\s+(?=(?:static|struct|func|init|enum|typealias|let|var|class|final|mutating|private|override|extension|protocol)\b)//g'`.

8. **Text widths (plan D7, step 2).** `src_text_metrics.swift`: the ICU `EMOJI_REGEX`
   (`[\p{Emoji_Presentation}\p{Extended_Pictographic}]`) is gone; `isEmoji` asks `TextWidths.isEmoji`, a fixed table of
   the two properties' code-point ranges from Unicode 15.1's `emoji-data.txt` (checked equal, 3,568 code points).
   `measureTextWidth` measures the line with `TextWidths.em(of:fontWeight:baseRatio:units:)`
   (`Sources/DownwriteDiagrams/TextWidths.swift`): characters the bundled Inter subset covers get Inter's advance at the
   nearest of 400/500/600/700 plus the kerning between printable ASCII neighbours (`InterWidths.generated.swift`, made by
   `scripts/generate-inter-widths.swift`); full-width characters keep upstream's two units × the weight's ratio; an emoji
   is 1.32 em; any other uncovered character is upstream's one unit at 0.60 em; combining marks 0. The sum is multiplied
   by 1.06 (`TextWidths.margin`); upstream's `fontSize * 0.15` pad is kept. `getCharWidth` and the mono measure
   (`estimateMonoTextWidth`, count × 0.6 × size) are unchanged.

9. **Layout extractor tuned for the dagre adapter (plan D2, step 3)**, `src_layout.swift`:
   - `_extractPositionedGraph` no longer calls `_alignLayerNodes` (the function is kept, unused). It snapped the
     tops of nodes ELK staggers within a layer; dagre puts every node of a rank on one centre line, so the pass only
     moved nodes of different heights off it after the edges had been routed to them.
   - `_bundleEdgePaths` builds each fan-out or fan-in bundle as a proposal and keeps it only when
     `_dwBundleIsClear` finds no trunk through a node, a header band, a container neither end is in, another edge's
     label, along another edge, or ending within 8 pt of another edge's end; otherwise the edges keep the adapter's
     routes. Upstream bundled unconditionally.
   - `_clipToCircle` and `_clipToEllipseApprox` clip along the last segment's own axis when it is horizontal or
     vertical, so an edge that meets a circle off its centre line stays orthogonal (upstream projected towards the
     centre, which bent the last segment).
10. **ER label position**, `src_er_parser.swift` / `src_er_layout.swift` / `src_er_renderer.swift`:
    `PositionedErRelationship` gains `labelPosition` (the centre of the label the layout returned), and the renderer
    draws the pill there, falling back to the path's midpoint as upstream did. Upstream drew it at the path's midpoint,
    which need not be where the layout made room for it.

11. **Concrete colours and a self-contained SVG (plan D4, step 4; spec R5, R6).** The six writers
    (`src_renderer.swift`, `src_sequence_renderer.swift`, `src_class_renderer.swift`, `src_er_renderer.swift`,
    `src_xychart_renderer.swift`) and `src_index.swift`:
    - take a `ResolvedTheme` (`Sources/DownwriteDiagrams/DiagramTheme.swift`) instead of `DiagramColors`, `font`,
      `transparent` and xychart's `interactive`; every `var(--…)` (95 lines, 130 references) is the resolved colour as
      `#rrggbb`. `renderMermaidSVG(_:theme:_:)` is the entry; the old `renderMermaidSVG(_:_:)` builds a `DiagramTheme`
      from `RenderOptions`' hex strings.
    - `src_theme.swift`: `buildStyleBlock` (the `<style>` block, the Google Fonts `@import`, the font rules and the
      `color-mix()` variables), `svgOpenTag` (the root's `style="--bg:…"` and `background:var(--bg)`) and
      `_formatNumber` are deleted; the root is `SVGWriter.openTag` (`viewBox`, `width`, `height`, no background).
    - No `class` or `data-*` attribute is written (45 `class=` and 56 `data-*` sites in the writers); the `<g>` wrappers stay.
    - xychart: its `<style>` (twelve rules, the `--xychart-color-N` variables, hover rules) is written as attributes on
      each element; the interactive output (hit areas, `<title>` tooltips, tooltip writers, `_formatTipValue`'s
      `NumberFormatter`) and the root's `data-xychart-colors` are gone; `_r` writes through `SVGWriter.number`; the
      zero-radius bar path uses absolute `L` instead of relative `h`/`v`; `text-anchor` is one of the three SVG values.
    - ER: an attribute's comment was a `<g><title>` hover tooltip and is no longer drawn; the key badge text is escaped
      (upstream wrote it raw).
    - Every `<text>` carries `font-family` (`SVGWriter.sans`, or `SVGWriter.mono` where upstream had `class="mono"`);
      `original_src_multiline_utils.renderMultilineText` gained a `font:` parameter for it.
    - Every `Double` interpolated into SVG text in these files goes through `SVGWriter.number` (a `fileprivate`
      `DefaultStringInterpolation.appendInterpolation(_: Double)` in each file): at most two decimals, no `-0`, no
      exponent, locale-free.
    - Source text is escaped by `SVGWriter.text` (`escapeXml` and xychart's `_escapeXml` call it): the XML characters
      plus `=` → `&#61;` and `:` → `&#58;`, so `DocumentAssemble.unsafeSVG` cannot match a label; the class member
      separator `: ` is written `&#58; ` too.
    - `style`/`classDef`/`linkStyle` values reach the flowchart writer only through `ResolvedTheme.userColor` (hex or
      a CSS colour name, else dropped) and `userLength` (0…20); other keys are dropped.
12. **Labels are literal text (spec R6).** `normalizeBrTags` keeps only the line breaks (`<br>`, `<br/>`, `\n`):
    upstream's removal of `<sub>`/`<sup>`/`<small>`/`<mark>` and its Markdown-to-tag pass (`**`, `*`, `~~`) are gone,
    and so is the formatting-tag reader in `renderLineContent` (`hasFormatTags`, `parseInlineFormatting`,
    `StyledSegment`); `measureMultilineText` measures the line as written (its `stripFormattingTags` is gone). The
    sequence parser's `_normalizeBrTags` (which turned `<br/>` into a literal `<br>`) and the notes'
    `_brTagsToNewlines` now give line breaks for `<br>` variants and `\n` in every label, and a multi-line message
    label grows upward from where a one-line label sits.

13. **Entry point, bounds and parser fixes (plan D10, step 5).**
    - `src_index.swift`: `renderMermaidSVG(_:theme:_:checkSize:)` hands a `DWModelSize` (nodes and subgraphs or
      classes, entities, actors, data points; edges, relationships, messages) to `checkSize` after parsing and before
      layout, which `NativeMermaid` (Sources/DownwriteDiagrams/NativeMermaid.swift) uses for spec R8's bounds.
    - `src_parser.swift`: a flowchart node's bracketed definition sets its label and shape wherever it appears (the
      last one wins, as in Mermaid; the node keeps its first position). Upstream kept the first mention's, so
      `A --> B` before `B[Label]` drew "B" (`_registerNode(…, isDefinition:)`).
    - `src_er_parser.swift`: `_parseCardinality` accepts `}o` (sorted `o}`), which upstream dropped with its whole
      relationship.
    - `src_sequence_parser.swift` / `src_sequence_layout.swift`: `activate X` / `deactivate X` lines
      (`SequenceDiagram.activationEvents`) work like the `+` / `-` suffixes at the message they follow.
    - `src_xychart_parser.swift`: the category list's `]` is searched after its `[` (a `]` before it trapped: the one
      trap the step-5 mutation run found, `Tests/Fixtures/diagrams/regressions/mutation-1897-xychart.mmd`); data values
      and axis bounds must be finite (`nan`, `inf`, `1e400` are dropped).
    - `src_xychart_renderer.swift`: no dot grid when a gap is not a usable step (two ticks at one place made it 0 and
      the loop never ended) or the grid would have more than 4,000 dots.
    - Kept as upstream behaves, each pinned by a fixture: statements are split on `;` as well as line breaks
      (`flowchart-semicolons.mmd`), and the whole source is XML-entity-decoded before parsing, the decoded text then
      drawn as literal text (`flowchart-entities.mmd`).
    - Reviewed for traps from malformed input: the three force unwraps left in `src_parser.swift` (each after a
      `?.isEmpty == false` test), every `Int(…)` of a computed `Double` (the xychart grid gap above; the colour and tick
      conversions are bounded) and the index lookups the mutation run reaches (no further trap in 2,000 fixed-seed and
      12,000 exploratory sources).
14. **Bundle check without a scan of the whole graph (step 6).** `src_layout.swift` `_dwBundleIsClear` (item 9)
    checked every node and every other edge's segments for every fan-out and fan-in, and measured each labelled
    edge's text once per proposed segment: a graph with many fan-outs was quadratic (a 500-node comb spent half its
    layout there). It now leaves out the nodes and edges whose boxes cannot come within reach of the proposal's
    bounding box (each test needs the segment inside an obstacle's box, within 3 pt of another segment or within
    8 pt of an end; nothing is left out when a proposed segment is not axis-aligned) and measures each label once per
    graph (`labelSizes`, owned by `_bundleEdgePaths`). Same answers: the goldens are byte-identical.
