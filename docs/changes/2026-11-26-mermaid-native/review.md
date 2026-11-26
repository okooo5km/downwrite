---
type: review
id: 2026-11-26-mermaid-native
plan: ./plan.md
reviewed: 2026-11-26
base: main (414d7ed)
head: cde6cf074618339f838c2f6919e5acc1b9ae13d8
branch: claude/mermaid-native-c775bc
---

# Review: Native Mermaid rendering

## Summary

Important: 2 (fixed 2, disputed 0, open 0) · Nits: 10 (fixed 10, open 0)

One review round, as the closing standard allows. The reviewer was a fresh-context agent that took no part in the build. It read `git diff main...HEAD` at `38af640` (after the rebase onto `main`) and ran nothing; the machine was under a one-build-at-a-time rule. It read our own code in full and, of the roughly 15,000 vendored lines, only the lines marked `// DW:`. Everything it found is fixed. A twelfth finding came from the gate run, not the reviewer.

What the change does: Mermaid blocks are parsed, laid out and drawn by Swift code in the new Foundation-only target `DownwriteDiagrams` (vendored `beautiful-mermaid-swift` 1.0.4 with its ELK call answered by vendored `dagre-swift` 0.1.0; pie, gantt, mindmap and timeline written here; Inter bundled). The editor draws the picture with CoreGraphics from a display list; the export inlines the same SVG. `mermaid.min.js`, `MermaidService` and the card's web-view mode are gone.

## Findings

| # | Severity | Location | Finding | Status |
|---|---|---|---|---|
| 1 | Important | `DiagramCanvas.swift`, `Previews.swift` | The canvas redrew only on request and nothing asked when its size changed, so after a column-width change (contents sidebar, a narrow window) AppKit stretched the old bitmap: squashed diagrams until the source or theme changed. | fixed `43cef1a`: redraw on every size and backing-scale change; two tests that failed before the fix |
| 2 | Important | `Previews.swift` (`sync`) | A block reused whatever card sat at its first line before looking for the card that moved. With the new debounce, pasting lines above two diagrams showed B's picture and height under A for at least 150 ms, then a second height change. | fixed `50c19ec`: cards are matched by what they show first; test with 12 assertions that fail without the fix |
| 3 | Nit | `DocumentOutput.swift` | Export renders queued behind editor renders on one thread and could time out. | fixed: the export has its own render thread, shared cache |
| 4 | Nit | `DiagramRenderer.swift` | A cancelled request still rendered after waking. | fixed |
| 5 | Nit | `DocumentAssemble.swift` | `rewriteSVGIDs` rewrote `#id` inside label text in the export. | fixed: `#` in labels is written as a numeric reference |
| 6 | Nit | `Pie.swift` | `showData` values were rounded to two decimals. | fixed: printed as written |
| 7 | Nit | `DiagramRenderer.swift` | The cache's byte budget left out the source text and the draw operations' payload. | fixed |
| 8 | Nit | `MermaidTests.swift` | The syntax-error test used only an unknown keyword. | fixed: an error fixture for each inherited type that rejects anything (xychart rejects nothing) |
| 9 | Nit | `DiagramCanvasTests.swift` | The "no text-storage write" check ran only when the height happened not to change. | fixed: asserted unconditionally |
| 10 | Nit | `MermaidSupport.swift` | `friendlyError` had no caller. | fixed: deleted |
| 11 | Nit | `CLAUDE.md`, `docs/ci/package.log` | The layout table still called Core "Foundation + swift-markdown"; the generated package log still lists the old Mermaid files. | `CLAUDE.md` fixed; the log is generated and refreshes on the next `--shots` run, left as the repo's convention has it |
| 12 | Nit (gate) | `TypingStabilityTests`, `WindowSweeper` | `testRestyleMatchesAFreshStyle` failed only in the full suite: earlier tests left light-theme pictures in the shared render cache, so the editor kept that room while the test's fresh copy had the placeholder. Test isolation, not a product fault: the text always agreed with the editor's own card heights. | fixed `cde6cf0`: the helper compares with the editor's heights, the cache is emptied after each test, and a test fills the cache on purpose |

## Proof after the fixes

Every build and test ran under the machine-wide lock, one at a time. `main` has seven tests that fail on this Mac for reasons of the machine (Chinese system language, scroller style, time budgets, pixel sampling): the pass mark is no failure outside them.

- `scripts/ci-local.sh --no-e2e`, once, at `cf7fd0e`: Core 1,099 tests, 0 failures. App tests 708 run, 6 cases failed: five on the known list (`DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme`, two `ImageDropFlowTests`, two `ImagePasteFlowTests`) and finding 12. The other two known ones passed this time.
- After finding 12 was fixed (`cde6cf0`): the seven classes that precede and include it, in one process, 134 of 134; `TypingStabilityTests` 13, `MermaidTests` 8, `DiagramCanvasTests` 12, `FoldTests` 73, all green. **The full suite was not run again after this last, tests-only commit.**
- `DownwriteDiagramsTests` 104, 0 failures: every fixture's outcome and golden SVG, the scan for a self-contained SVG, hostile labels against `unsafeSVG`, colour parity with upstream's formulas, the contrast floors over the six built-in and 300 random themes, 2,000 mutated sources from a fixed seed (no trap, no hang), the layout geometry tests, the display-list reader, and the scaling guard.
- Package (`scripts/build-app.sh`): the three new licence files and the four Inter files are in the bundle; `mermaid.min.js`, `mermaid-renderer.html` and `mermaid-LICENSE.txt` are not. `grep WKWebView Sources/Downwrite` lists `Previews.swift` (HTML cards) and `PrintRenderer.swift` only.
- Mutations seen to fail their tests during the build: the licence and import guards, the SVG scan (`var(`, `class=`), colour parity, the contrast floors, five layout mutations, the scaling guard (two of four: it sees a slip of about a fifth of layout cost or more, not less), a label drawn 4 pt off, wrong reserved height, a card left visible in a fold and in the source view, the Mermaid fence mapped to a highlighter language, findings 1, 2, 3, 4 and 12.

## The three numbers

Debug build, one run each, a 2,000-line document. `main` was measured with one diagram only, so that the old path did not start many web views; the branch was measured the same way and with 20 diagrams.

| | branch, 20 diagrams | branch, 1 diagram | `main`, 1 diagram |
|---|---|---|---|
| Open, until the editor is laid out | 272 ms | 260 ms | 316 ms |
| Open, until every diagram shows | 1,312 ms | 297 ms | 637 ms |
| One keystroke outside any diagram (main-thread CPU, median of 10) | 92.7 ms | 102.7 ms | 103.9 ms |
| Renders started by those keystrokes | 0 | 0 | not countable |
| Memory added (`phys_footprint`) | +48.1 MB | +45.1 MB | +52.8 MB |
| Web views | 0 | 0 | 1 |
| WebKit helper processes started | 0 | 0 | 4, about 186 MB resident |

No regression, so nothing was optimised. The keystroke cost is the editor's own restyle in all three. A burst of five keystrokes inside a diagram's source starts one render; the old picture stays until the new one is ready. Release-build render times: 0.1 to 5.3 ms per fixture, 0.61 s for a graph at the size bound (500 nodes, 1,000 edges). Exporting a 400-edge diagram stalls the main thread for at most 1 ms.

Size: `dist/Downwrite.app` was 10,868 KB on the old base and 9,744 KB on this branch before the rebase (like for like). After the rebase it is 10,856 KB, which includes what `main` gained meanwhile. An exported HTML file with a drawn diagram carries the four Inter faces, about 113 KB.

## Self-test (real app, once, from a copy with its own bundle ID)

Exit status 1: 11 checks failed. None is a diagram or export check: they are checkbox clicks, the code-copy control, undo after an image paste and the emoji extension. **They were not compared with `main`, so this review does not claim they are unrelated to this change**; the undo ones match the known Chinese-menu-title failures and the emoji one belongs to another branch's feature. The diagram and export steps pass: the card is drawn at the expected frame, its collapsed source is 0.1 pt tall, the card sits 4 pt under it, the source view shows no cards, and the export produces its 14-page PDF. The light and dark diagram screenshots were looked at: drawn, sharp, in proportion, in the theme's colours.

## Not done, and what needs a person

- Linux: not a gate. Product owner, 2026-11-26: Downwrite is macOS only.
- The full `swift test` after `cde6cf0` (tests-only), and a second self-test: one run each was the limit.
- The 11 self-test failures against `main`.
- By eye in the running app: the seven themes of the spec's verification 4 beside upstream's gallery, opening the sidebar with a diagram on screen (finding 1 is proven by draw counts, not by reading the layer), and VoiceOver reading "Diagram: flowchart". The step-3 pictures and the four new types' pictures were shown to the product owner during the build; the dark gantt (plain bars read mostly as outlines) and pie colours with many slices are the weakest.
- R22's "no colour outside the light theme's set" in a PDF.
- Backlog card: never filed. No Todoist access from this session.
- `FEATURE-LIST.md`: the row is owed once a tagged release ships this.

## Known differences from mermaid.js

- journey, gitGraph, quadrant, sankey, C4 and the other types of R4 show "Downwrite cannot draw *journey* diagrams yet." above their source. journey and gitGraph drew before this change.
- The reader is more lenient: an unfinished flowchart usually draws something instead of reporting an error; the inherited types reject only a malformed first line.
- `%%{init}%%` themes, per-diagram styling beyond what the library honours, and Markdown or markup inside labels are not applied (labels are literal text).
- Layout is dagre's, in upstream's style; positions differ from upstream's ELK pictures.
- The contrast floors move some colours: series colours 2, 4 and 6 in Downwrite's themes, and something in each of upstream's 15 themes when the floors are on.
- Gantt week ticks fall on Mondays; a timeline period needs its colon.
- Greek and Cyrillic labels use the system font (the bundled Inter subset is Latin), measured by an estimate.

## Disputed

None.

## Fed back to CLAUDE.md

Done in step 15 and the fix commits: the Mermaid and export paragraphs, the layout table, the dependency note, and four lessons (CoreText's line drawing ignores a font's slant; `NSImage`'s SVG decoder draws no markers; a two-size ratio guard cannot see a slip under about a fifth; a pixel-overlap ratio measures anti-aliasing, not position). One more from the gate, added with this review: a process-wide cache makes app tests order-dependent unless it is emptied between tests.
