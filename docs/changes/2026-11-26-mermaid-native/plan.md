---
type: plan
id: 2026-11-26-mermaid-native
intent: ./intent.md
spec: ./spec.md
status: in-progress     # draft | approved | in-progress | done
approved: 2026-11-26
branch: claude/mermaid-native-c775bc
---

# Plan: Native Mermaid rendering

## Approach

A new Foundation-only SwiftPM target, `DownwriteDiagrams`, holds the vendored `beautiful-mermaid-swift` 1.0.4 pipeline (parsers, layouts, SVG writers for flowchart, state, sequence, class, ER and xychart; no ASCII, no AppKit renderer), the vendored `dagre-swift` 0.1.0, an adapter that answers the library's one layout call (`elkLayoutSync`) with dagre, and four new diagram types written in the library's visual language. Its single entry point returns an SVG with concrete colours. `DownwriteCore` depends on it and maps a `Palette` onto the library's theme inputs. The app reads the SVG subset into a display list and draws it with CoreGraphics and CoreText in the card; the export inlines the same SVG. The WebKit service, the JavaScript bundle and the card's web-view mode are deleted.

I chose one SVG as the single picture, drawn natively through a display list, over vendoring the library's CoreGraphics renderers: those import AppKit, would need four more for the new types, and would be a second geometry to keep equal to the export. `NSImage`'s SVG decoder was probed and rejected (D5).

Facts below marked *probe* come from a scratch build on 2026-11-26 (outside the repo; report `mermaid-native-probe.md` in the sessions' notes folder, pictures beside it). Nothing in this plan was verified on Linux: Docker is not running on this Mac (D12).

## Decisions

- **D1 · What is vendored** (*probe*: builds green with Swift 6.4, language mode 5). From `beautiful-mermaid-swift` 1.0.4: `Mermaid/*.swift` without the 27 `src_ascii_*` files and `src_elk_instance.swift` (27 files, 9.2k lines) plus the top-level `Types.swift` (0.3k) with `CGFloat` → `Double`. From `dagre-swift` 0.1.0: `Sources/SwiftDagre` (27 files, 5.5k lines). About 15k lines, not the 25k the spec guessed. Edits to compile: delete 22 `import ElkSwift` and 23 `__elkVersion` lines, delete `ClassDiagram.toAsciiDiagram`, add the adapter. Layout under `Sources/DownwriteDiagrams/Vendor/{BeautifulMermaid,Dagre}/`, each with the upstream `LICENSE` and a `VENDORED.md` (origin, tag, commit, every local change). Vendored files keep their upstream names and are changed as little as the requirements allow, each change marked `// DW:`.
- **D2 · The dagre adapter** (`ElkToDagre.swift`). Same elkjs-style dictionary in and out, so the three layout files are untouched. It builds one compound graph, runs dagre with the DFS acyclicer, sizes containers bottom-up, orthogonalises every edge (leave and enter at the side centre on the rank axis, diagonals become a Z-bend at mid-gap) and writes coordinates relative to each container; the library's own extractor then bundles and clips as it does for ELK. *Probe result*: flowchart, class and ER are good and in upstream's style; subgraphs and composite states are not yet. Work the adapter still needs, each with fixtures: (a) sibling-cluster spacing that knows the 44 pt header padding (clusters overlap by about 20 pt today); (b) edges to and from a subgraph or composite state end on its border, not on its first member; (c) edges avoid header bands; (d) `direction` inside a subgraph, by laying such a subgraph out first as a fixed-size box (what 0.1.1 did); (e) a self-loop shape that matches upstream's.
- **D3 · dagre-swift fixes** (*probe*, all needed for acceptable pictures or R2): `removeEmptyRanks` ignores compound nodes instead of returning early (left 470 pt gaps); `BrandesKopf.findSmallestWidthAlignment` iterates `ul, ur, dl, dr` in that order, not a dictionary (output differed between launches); the process-global id counters become per-layout state, which also removes all ten `os_unfair_lock` uses (they do not compile on Linux). Each remaining dictionary or set iteration that can reach the output (6 in dagre, 17 in the library; list in the probe report) is sorted or shown order-independent in a comment.
- **D4 · Concrete colours at the emit sites, not a CSS pass.** A `ResolvedTheme` struct computes the library's twelve derived colours with its own formula (`fg·p + bg·(1−p)` per sRGB channel: text-sec 60, text-muted 40, text-faint 25, line 50, arrow 85, node-fill 3, node-stroke 20, group-hdr 5, inner-stroke 12, key-badge 10, with `line/accent/muted/surface/border` overriding where given) and `getSeriesColor` as upstream. The about 95 `var(--_x)` literals in six files become lookups; `buildStyleBlock` and the root `style=` go; xychart's twelve class rules are written as `fill`/`stroke`/`opacity` attributes; every `<text>` carries `font-family`; all `class` and `data-*` attributes are dropped (they also carry source text that would trip `unsafeSVG`); interactive xychart hover output is removed. R10's parity test computes the expected colours independently from the formulas in the test.
- **D5 · The card draws a display list.** *Probe*: `NSImage(data:)` draws no `<marker>` arrowheads, ignores `dy` and `<tspan x dy>`, draws `text-anchor="end"` as middle and weight 500 as bold, so it is out. `DiagramSVG` (in `DownwriteDiagrams`, Linux-tested) parses the writer's subset into `[DiagramDrawOp]`: elements `svg defs marker g rect circle ellipse line polyline polygon path text tspan`; path commands `M L C Q Z`; attributes `fill stroke stroke-width stroke-dasharray stroke-linejoin stroke-linecap opacity rx ry font-size font-weight font-style font-family text-anchor dy x y transform(translate, scale, rotate) marker-start marker-end` and marker geometry (the probe's census of what the writer emits, rotate and `font-style` included). A scan test fails on anything else in any fixture. The app's `DiagramCanvas` (an `NSView`, `hitTest` nil) replays the list with CoreGraphics and CoreText, vector at any scale. R15 is proven against an independent renderer, not against the list's own input: a macOS test draws each fixture with `DiagramCanvas` and loads the same SVG in a test-only `WKWebView` (the engine the print page uses), both into bitmaps of the same size, and requires the ink bounding box to agree within 1 pt and at least 97 % of pixels to fall on the same side of a mid-grey threshold (numbers fixed from the first run, then a mutation, an op drawn 4 pt off, must fail it).
- **D6 · Theme mapping (R10a, R11).** `Palette.diagramTheme()` gives `bg, fg, accent, muted` and sets `enforcesContrast`; the font family is a constant of `DownwriteDiagrams`, not an input (the spec's `fontFamily:` parameter is dropped). The derived and series colours are computed inside `DownwriteDiagrams`, so the R11 floors have to be applied there too, in `ResolvedTheme`, when `enforcesContrast` is set: each derived colour and each `getSeriesColor` result is nudged toward the better of black and white only if it misses its floor, and text drawn on a series colour is black or white by contrast. With the flag off the output is upstream's exactly, which is what R10's parity test uses. (The spec words this as Core nudging; the effect is the same, the place differs.) Before step 6 a scratch script prints, for the 6 built-in Downwrite themes and the 15 upstream themes, every R11 pair; the nudges that fire are listed in this plan's build record. Expected from arithmetic, to be confirmed there: edges (mix 50) sit near 3.0 on white, so the 3.0 floor may nudge a few themes by one or two levels per channel.
- **D7 · Text widths (R7).** The library's heuristic stays for full-width characters (two units, about 1.08 to 1.2 em, which overestimates CJK by about 15 %, *probe*; the spec says 1 em plus 6 %, and the wider figure is kept because it is upstream's and is safe). Its emoji test, an ICU `\\p{Emoji_Presentation}` regular expression whose answer follows the ICU version, becomes a fixed table of code-point ranges, so widths cannot differ between macOS and Linux. The heuristic and is replaced for the ranges Inter covers by a table of Inter's advance widths per weight (400, 500, 600, 700), generated once by a script in `scripts/` from the bundled files and committed as Swift source, plus the 6 % margin. The table lives in `DownwriteDiagrams`; the generator is macOS-only and not part of the build.
- **D8 · Inter.** Static `Inter-Regular`, `-Medium`, `-SemiBold`, `-Bold` (weights 400, 500, 600, 700 are every weight the library and the new types use) from the Inter release, as `.woff2` for the page embed and `.ttf` for CoreText registration only if CoreText cannot register the woff2 files (checked in step 2). The files live in the app's `Resources` (shipped by `build-app.sh`'s existing flatten, found through `AppResources.url`). Core never reads them: `DocumentHTML.assemble` gains a `fonts: [FontFace]` parameter (family, weight, MIME type, bytes), the app passes the four files, Core tests pass a few fake bytes, and Core writes one `@font-face` block into the page's `<head>` when at least one diagram outcome is an SVG. The block is in the assembled page, which print, PDF and HTML export all load; it is not in `PrintStyle` (`PrintStyleTests` forbid `@font-face` there) and not in `PrintRenderer`. The export page's policy becomes `HTMLSupport.contentSecurityPolicy(allowingEmbeddedFonts: true)`, adding `font-src data:`; the editor's HTML cards keep today's policy. The font bytes are outside the image size budget. Sizes are measured in step 2 and recorded; the spec's 150 KB rule for the HTML embed is decided there with numbers, by subsetting to Basic Latin, Latin-1, Latin Extended-A, general punctuation and arrows with `pyftsubset` at authoring time (the subset files are committed; no build-time tool). Registration is `CTFontManagerRegisterFontsForURL(.process)`, done lazily and once by `DiagramFonts.ensureRegistered()` the first time a canvas or a measurement needs a font, because XCTest never runs the app's launch code.
- **D9 · The four new types.** One file each (`Pie.swift`, `Gantt.swift`, `Mindmap.swift`, `Timeline.swift`): parser → model → layout → SVG through the same `ResolvedTheme` and text measurer, syntax as the spec's *Behaviour details*. Style: pie as upstream's open pie proposal describes (radius 145, 2 pt page-coloured gaps, labels at 0.60 r, legend 13/400 in text-muted, title 18/600); gantt, mindmap and timeline use node-fill/node-stroke boxes, 13/500 labels, 11/400 secondary text, group-hdr bands for sections, `getSeriesColor` hues with 25 % tints for fills, 1 pt `line` connectors and the xychart dot grid for the gantt time axis. Pie is written here from the description, not copied from the unmerged pull request. Gantt dates use a hand-written proleptic Gregorian day count in UTC, not `Calendar` (no locale, no time zone, same on Linux).
- **D10 · Entry point and bounds.** `NativeMermaid.render` strips front matter, comments and directives, reads the keyword, applies R8's source bound, dispatches, and counts model elements after parsing and before layout. The vendored `renderMermaidSVG` splits statements on `;` as well as newlines and decodes XML entities before parsing (*probe*); both stay as upstream behaves, with fixtures that pin them. A label taken from a node's first mention instead of its bracketed definition is an upstream defect; it is fixed in the flowchart parser (`// DW:`) because Mermaid documents the other behaviour and real documents rely on it.
- **D11 · App wiring.**
  - *Card.* `DiagramView` creates its `WKWebView` in a stored-property initialiser for every card today (`Previews.swift:15-19`), image and error cards included; it becomes lazy and is created only when HTML is shown, or R14 cannot hold. The `.svg` mode is renamed `.diagram` and keeps everything else it stands for: the padded `codeBackground` card, `applyPalette`, and the error and loading labels that image cards also use (`SnapshotTests` read `card.padding`). It hosts a `DiagramCanvas`. The note of R18 is a third label style.
  - *Identity.* `DiagramOverlay.Entry`: `kind` + `DiagramTheme` (hashable) in place of `dark`.
  - *Rendering thread.* dagre is recursive (`Acyclic.dfsFAS`, network simplex, feasible tree, border segments) to a depth of the longest chain, up to R8's 500, and Swift concurrency's threads have about 512 KB of stack. All rendering, editor and export, goes through one `DiagramRenderer` actor-like object that owns a single `Thread` with an 8 MB stack and a serial queue. Per card it keeps at most one render in flight and one pending (the latest source wins), so typing in a large diagram cannot pile up renders; a finished result for a source that is no longer current is dropped. The old picture stays until the new one arrives (R17). Step 5 has a 500-node chain rendered through it in a debug build, and the same chain rendered on a 512 KB thread to show the test would catch the regression.
  - *Export.* `DocumentHTML.DiagramOutcome` gains `.unsupported(kind:)`. The seam becomes `renderDiagram: (String) async -> DocumentHTML.DiagramOutcome`, replacing `Result<String, MermaidError>` (`MermaidError` goes with `Mermaid.swift`); its default hops to the render thread, so the main thread is free and the 20 s race can fire (today's seam and both race tasks are main-actor isolated, and a synchronous default would block it). `SelfTestExport.swift:191`'s direct `MermaidService` call moves to the seam in the same step.
  - Reserved heights, placement and `layoutProblems` are untouched.
- **D12 · Linux.** `scripts/linux-test.sh` needs Docker, which is not running here. Step 1 tries to start it under the machine-wide lock rule for apps; if that works, the Core and Diagrams tests run in the image one test per process as CLAUDE.md says. If it does not, Linux is proven only by a grep guard test (no `os_unfair_lock`, `as NSString`, `CoreGraphics`, `Darwin` in the target; dagre's ten guarded `CoreGraphics`/`Darwin` blocks are removed for this, which also leaves one code path on both platforms) and `review.md` says in its first lines that the Linux run, the Swift 6.1 compile (CI's image; the probe used 6.4 only) and the macOS/Linux byte comparison of R2 are owed. CLAUDE.md wants `linux-test.sh` green before pushing; this branch is never pushed by me, so the coordinating session is told the same thing in the hand-over and must not merge on my word for Linux.
- **D13 · Who does what.** This session dispatches and reviews. Implementation steps go to Opus subagents, one at a time (they share files); test runs and measurements to Sonnet subagents; each step's diff is reviewed by a separate Opus subagent that gets the code and the requirement, not the implementer's summary. Every macOS test or app launch runs under `lockf -t 3600 ~/Library/Caches/downwrite-dev/ui-tests.lock` (coordinator's rule, 2026-11-26), one at a time, with the process confirmed gone afterwards.

## Files that change

New target (Foundation only):

- `Sources/DownwriteDiagrams/Vendor/BeautifulMermaid/` (28 files), `Vendor/Dagre/` (27 files), `ElkToDagre.swift`, `ResolvedTheme.swift`, `TextWidths.swift` + `InterWidths.generated.swift`, `Pie.swift`, `Gantt.swift`, `Mindmap.swift`, `Timeline.swift`, `DiagramSVG.swift` (subset reader and draw ops), `NativeMermaid.swift`.
- `Tests/DownwriteDiagramsTests/` and `Tests/Fixtures/diagrams/*.mmd` with golden `*.svg`.
- `Package.swift`: the target (with `exclude:` for the `LICENSE` and `VENDORED.md` files inside it), its test target, `DownwriteCore` depending on it. No `dependencies:` entry and no `Package.resolved` change. `scripts/linux-test.sh` runs `swift test` on the whole package, so the new test target is picked up without a change.

Core: `MermaidSupport.swift` (drop `page(wrapping:)`, add `unsupportedNote`), `DiagramTheme+Palette.swift` (new), `HTMLSupport.swift` (`font-src data:`), `DocumentAssemble.swift`/`DocumentHTML.swift` (the font face block when a diagram was drawn; the unsupported note), `PrintStyle.swift` (note style if needed).

App: `Previews.swift`, `DiagramCanvas.swift` (new), `DocumentOutput.swift`, `DiagramRenderer.swift` and `DiagramFonts.swift` (new), `SelfTest.swift`, `SelfTestExport.swift`. Deleted: `Mermaid.swift`, `Resources/mermaid.min.js`, `Resources/mermaid-renderer.html`. Added: `Resources/Inter-*.woff2`.

Fixture: `Tests/Fixtures/export-demo.md` (Fixture P). Its third diagram, `graph TD` with an unclosed `((`, is today's broken case, and the vendored parser draws it (*probe*). It is replaced by a source that is a syntax error under R4 (an unknown keyword), so `DocumentOutputTests` ("2 diagrams, 1 note"), `SelfTestExport` and the PDF tests keep their meaning; a fourth diagram of an unsupported type is added for R20.

Tests: `MermaidTests.swift` (the six editor assertions kept as they are, only the service calls replaced; `testRendersEveryCommonDiagramType` now lists the ten drawn types, so of today's ten, **journey and gitGraph stop being drawn** and move to an unsupported-note test; `testDarkThemeProducesDifferentArtwork` becomes a two-palette test), `MermaidSupportTests.swift`, `DocumentAssembleTests.swift`, `DocumentHTMLTests.swift`, `DocumentOutputTests.swift`, `AppTests.swift`, `LicenseTests.swift`, `ThemeCatalogTests.swift`, `VSCodeThemeTests.swift`; new `DiagramCanvasTests.swift`.

Licences and docs: `ThirdParty/beautiful-mermaid-swift-LICENSE.txt`, `dagre-swift-LICENSE.txt`, `Inter-OFL.txt` (new), `mermaid-LICENSE.txt` (deleted), `THIRD-PARTY-NOTICES.md`, `scripts/ci-local.sh`, `.github/workflows/ci.yml`, `scripts/generate-inter-widths.swift` (new), `README.md`, `CLAUDE.md`.

Not changed on purpose: `MarkdownAnalyzer`, `Analysis.swift` (`MermaidBlock`, `previewBlocks`), `MarkdownStyler`, `EditorView.swift` beyond passing the theme, `Palette`, `Themes.swift`, `VSCodeTheme.swift`, `DocumentRenderer.swift`'s slot logic, `rewriteSVGIDs`, `unsafeSVG`.

## Order of work

Each step is one commit, tests first where the step is testable. Steps 1 to 3 are the gate the spec's first flag describes.

- [ ] 1. Vendor and compile. The target, D1's edits, D3's fixes, the licence files and `VENDORED.md`; R24's guard test (no `elk` in `Package.swift`/`Package.resolved`, no `ElkSwift` import) and D12's grep guard. `swift build` and `swift test --filter DownwriteDiagramsTests` green. Try Docker (D12). Record `du -sk dist/Downwrite.app` from `main`.
- [ ] 2. Inter and the width table (D7, D8), before any picture is judged, because widths move every layout: files, licence, lazy registration, the generator and its committed output, the fixed emoji ranges, R7's CoreText fit test including Chinese; file sizes recorded and the 150 KB decision made.
- [ ] 3. Adapter to acceptable quality (D2). Fixtures first: the upstream README samples, TD and LR flowcharts, two sibling subgraphs, nested subgraphs, an edge to a subgraph, a direction override, a self-loop, a composite state, class with inheritance, ER with three entities, each also with Chinese labels. Geometry tests on the positioned graph: no two node boxes intersect; no edge segment crosses a node box it does not start or end at; every subgraph contains its members and no two sibling subgraphs intersect; no edge segment runs inside a header band; an edge to a container ends on its border. Then every fixture rendered to PNG in the scratchpad. **Gate: I stop here and show you the pictures beside upstream's before going on**, whatever the tests say.
- [ ] 4. Concrete colours (D4) and R5/R6: the scan test (no `<style`, `var(`, `color-mix(`, `@import`, `class=`, `data-`, external reference), hostile labels through `unsafeSVG`, the colour-parity test for the upstream themes with `enforcesContrast` off, determinism (D3's sorted iterations; one fixed number formatter of our own, two decimals; the same fixtures rendered in 20 process launches by a script, identical bytes), golden SVGs.
- [ ] 5. Entry point, bounds, robustness and the render thread (D10, D11, R1, R4, R8, R9): keyword table, unsupported and error results, the size bound, the 500-chain on the 8 MB thread and its 512 KB counter-test, the 2,000-mutation run from a fixed seed. Fix what the mutations find (the probe's 400 found no trap; about 28 force unwraps and 100 index lookups are the suspects). R8's 1 s and 5 s are release-build figures, measured once by a script and recorded here; the tests, which are debug builds, assert only ratios against a same-run baseline (a graph at the bound costs at most N times a 50-node graph, N fixed after the mutation that makes layout quadratic in a new place is seen to fail it), and each mutation gets ten times the slowest fixture's time.
- [ ] 6. Theme mapping (D6, R10a, R11) over the six built-in and 300 random themes; the record of which nudges fire.
- [ ] 7. Pie. 8. Gantt. 9. Mindmap. 10. Timeline. Each: fixtures and parser tests first, then layout assertions (nothing overlaps, labels inside their shapes, legend inside the view box), then the writer under step 4's scans, goldens, and a picture for the by-eye check.
- [ ] 11. Display list (D5): the reader and the subset scan over every fixture.
- [ ] 12. The card (D11): lazy web view, `DiagramCanvas`, `.diagram` mode, `Entry` identity, coalesced rendering, R14 to R19, the canvas-against-WebKit test of D5. For R16 one mutation per behaviour (reserve the wrong height, skip the hide in a fold, draw in the source view) is run and seen to fail an existing test before the step is marked done; where none fails, a test is added.
- [ ] 13. Export (D8, D11): the seam's new type and default, `.unsupported`, the font block and the export policy, Fixture P, `SelfTestExport`'s call, R13 byte identity across window themes, R20 to R22 with PDFKit (Inter embedded in the PDF is asserted from the PDF's font list).
- [ ] 14. Removal: `Mermaid.swift`, the two resources, `page(wrapping:)` (its only caller is the `.svg` mode, checked again by the compiler here), `AppTests` and `LicenseTests`, the two CI scripts, notices. Bundle size against step 1's figure.
- [ ] 15. Self-tests (`SelfTest` step 5 and screenshots), `README.md`, `CLAUDE.md`, then the full proof below.

## Risks

- The adapter does not reach acceptable subgraph and composite-state pictures — step 2 is the gate, with measurable geometry tests and your eyes; if it fails I come back with the pictures and the options (keep going, drop direction overrides, or route B), not a workaround.
- Geometry tests pass on an ugly picture — the gate is pictures as well as tests, and step 15's by-eye pass is against upstream's gallery.
- A trap in vendored code on odd input crashes the editor (the service used to be a separate process) — R9's 2,000 mutations, plus every `!` and unchecked index in the vendored parsers reviewed in step 4; this is the main reason step 4 comes before the app is wired.
- Output differs between macOS and Linux (floating-point formatting, `NSRegularExpression`, `NumberFormatter`, ICU-dependent emoji classes, and `sin`/`cos`/`pow` in pie, mindmap and the HSL code, where Darwin's and glibc's last bit can differ and tip a rounding) — numbers are written with one fixed two-decimal formatter of our own, the `NumberFormatter` and emoji regex are replaced, and goldens are compared on Linux when Linux can be run (D12); a last-bit tie remains possible and would show there, in which case the spec's fallback (identical per platform) applies and you are told. Until then R2 across platforms is unproven and said so.
- The display list and the SVG drift apart — one source (the SVG string), a subset scan that fails in Core, and the geometry test.
- CoreText cannot register woff2, or Inter's metrics make labels overflow where the heuristic did not — step 2 checks registration first and R7's test measures every fixture label.
- WebKit's print page does not pick up `font-family="Inter"` from an SVG attribute with a `data:` face under the policy — step 13 asserts Inter in the PDF's font list, not by eye.
- A deep graph overflows a small thread stack and takes the editor down — D11's dedicated 8 MB thread and step 5's counter-test.
- Golden SVGs turn brittle — they hold our own writer's output with our own number formatter and no system call in the path, so only a deliberate change moves them; they are regenerated by one script and the diff is reviewed.
- Embedded fonts bloat exported HTML — measured in step 2; subset or come back to you, as the spec says.
- A plan claim that a test catches a regression is wrong (CLAUDE.md) — for the scan tests, the geometry tests and the stillness test, the build runs one mutation each (re-add a `var(` emit, shrink a cluster's padding, write the storage on redraw) and sees the test fail before the step is marked done.
- Timing tests on a slow runner — ratios against a same-run baseline in thread CPU time, per CLAUDE.md.
- Sibling branches touch `Package.swift`, `Previews.swift`, notices, `LicenseTests`, `CLAUDE.md` — additions only, no reordering; the coordinator merges.
- Fifteen thousand lines of machine-translated code become ours — accepted with route A; `VENDORED.md` and the `// DW:` marks keep our changes findable.
- The screen fills with test windows again — D13's lock, one runner at a time.

## Proof

Must pass before the change is complete (macOS runs under the lock of D13, display awake):

```
swift test --filter DownwriteDiagramsTests
swift test --filter DownwriteCoreTests
scripts/linux-test.sh                       # only if Docker can be started (D12); otherwise owed, and said so
swift test
scripts/ci-local.sh --no-e2e
scripts/ci-local.sh                         # e2e, from an isolated bundle-ID copy
grep -rn "ElkSwift\|elk-swift" Package.swift Package.resolved Sources/ ; test $? -eq 1
grep -rln "WKWebView" Sources/Downwrite | sort   # Previews.swift (HTML cards), PrintRenderer.swift only; R14 itself is the test, this is a cross-check
du -sk dist/Downwrite.app                   # smaller than the figure taken on main before step 1
```

By hand, recorded in `review.md` or marked owed: the fixture document in the seven themes of the spec's verification 4 beside upstream's gallery; HTML and PDF export from a dark window; VoiceOver reads "Diagram: flowchart".

Requirement coverage:

| Requirement | Proven by |
|---|---|
| R1, R4 | `NativeMermaidTests` (every fixture's outcome, keyword table, front matter and directives) |
| R2 | goldens; the 20-launch script; Linux comparison if D12 allows, else owed |
| R3 | fixtures per type, at least six each |
| R5, R6 | the scan test and hostile-label test over every fixture and every mutation output |
| R7 | CoreText fit test, Chinese fixtures |
| R15 | canvas against a test-only `WKWebView` (D5), with its mutation |
| R8, R9 | bound tests, cost ratio with `TIMING:` line, 2,000 mutations |
| R10 | colour parity against independently computed formulas, upstream themes |
| R10a, R11 | `ThemeCatalogTests`, `VSCodeThemeTests` (300 random) |
| R10b, R10c | per-type layout assertions; step 2's geometry tests; pictures at the gate and in step 15 |
| R12, R14, R16 to R19 | `MermaidTests`, `DiagramCanvasTests`, stillness test, existing `FoldTests`/`SourceViewTests`/`CodeCopyTests` with step 12's mutations |
| R13, R20 to R22 | `DocumentAssembleTests`, `DocumentOutputTests`, `PrintRendererTests`-style PDF reads |
| R23 to R25 | `AppTests`, `LicenseTests`, the greps and `du` above, CI script checks |
| R26 | the docs diff |

## Deviations

From the spec, decided in this plan before the build: D6 (floors applied in `DownwriteDiagrams`, not Core; no `fontFamily:` parameter), D7 (full-width characters keep upstream's two units, not 1 em), D8 (`assemble` takes the font bytes; a separate export policy so HTML cards do not gain `font-src data:`), the seam's type (D11).

## Verifier findings

An independent review of the draft (2026-11-26) found four must-fix and fourteen should-fix problems, all folded in above: the eager web view (R14), no route for font bytes into Core, Fixture P's broken diagram now drawing, recursion depth on small thread stacks, the main-actor seam, step order (fonts before the gate), the subset missing `rotate`, renders piling up, a geometry test that compared a parse with its own input, launch-only font registration, and the journey/gitGraph regression unstated.

## Build record

Not started.
