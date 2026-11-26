---
type: review
id: 2026-11-26-mermaid-native
plan: ./plan.md
reviewed: 2026-11-26
base: main (0cedf34)
head: 2558523504b96c120dd471b240bd68f8f313e16b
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

## After the merge with main (0cedf34)

`main` gained LaTeX math (SwiftMath) after the first review. It was merged in with `git merge main` (one merge commit, `ab7600c`) and one follow-up, `2558523`.

Conflicts and how they were resolved:

- `DocumentAssemble.swift`: `assemble` takes both `math:` and `fonts:`. Formula slots and diagram slots are filled in one pass, as `main` already did. Diagrams use `D<n>`, formulas use `M<n>` … `/`.
- `DocumentOutput.swift`: the formulas are typeset (detached) after the diagrams, then the page is assembled with the math outcomes and the Inter faces.
- `EditorView.swift`: the diagram overlay is synced without the old `dark:` flag, then `syncMath()` runs.
- `CLAUDE.md`, `README.md`: both features' text is kept. The paragraph and the 3.6 MB that described `MermaidService` are gone. The export paragraph names both slot kinds. The size line and the ThirdParty list are updated.
- `THIRD-PARTY-NOTICES.md`: the union of both sides. The Mermaid 11.17.2 row stays deleted.
- The same merge commit also fixed what broke without conflicting. `DiagramOverlay.sync`'s switch now covers `.math`. `MathPrintTests` uses `.svg`. `MathExportTests` calls the CSP function. The legal-file lists in `ci-local.sh` and `ci.yml` and the `AppTests` resource list now take the union, adding SwiftMath, iosMath, Latin Modern Math, the LPPL and the math font files.

Card mechanism. `DiagramOverlay` remains the one mechanism for diagram, image and HTML cards and for the pooled CSV cards. `main`'s display-formula cards live in their own `MathOverlay`. That overlay was `main`'s design before this merge, positioned the same way, and it was not folded into `DiagramOverlay`; doing so would be a refactor of `main`'s feature. The math card draws natively and creates no web view. The coexistence test found one fault in it, and the fault is fixed in `2558523`: when lines were typed above two display blocks, the first block took the card filed under its new line, which was the second block's card. `MathOverlay.sync` now matches by source before line, as `DiagramOverlay` does since `50c19ec`.

Export. Formula SVGs carry no `id`, so only diagrams go through `rewriteSVGIDs` (`dw-d<n>-…`). `unsafeSVG` and the `.unsupported` note apply to diagrams only. The Inter block is still the last element in `<head>`, behind the CSP, which is the first. One small fix in `2558523`: an SVG that `unsafeSVG` refuses no longer brings the font block.

The coexistence test uses one document that holds a Mermaid flowchart, a `math` fence, a `$$` block, an inline `$x^2$`, a CSV card, an image and an HTML block.

- `CoexistenceTests.testEveryBlockHasItsOwnCardAndTypingKeepsThemAll` checks the editor:
  - each block gets a card of its own kind, and the cards are in block order and do not overlap;
  - the diagram card is a canvas with operations;
  - the formulas are typeset and the inline mark is set;
  - there is one web view, the HTML card's;
  - all three overlays report no layout problems, and none of the three fences is highlighted;
  - four keys typed in a paragraph start no render and do not move the scroll position or the height;
  - after four lines are typed above everything, every card instance is still with its block and nothing is rendered.
  
  This test failed on `MathOverlay` before `2558523`.
- `CoexistenceTests.testTheExportCarriesTheDiagramAndTheFormulasEachInItsOwnSlot` exports through `DocumentOutputController` with the real renderers. It checks document order, three `svg.math` elements, one `dw-diagram`, unique ids, no error notes, the CSP first and four `@font-face` rules last. The export gives the same bytes under dark and light `NSApp.appearance`, so R13 holds.
- `CoexistenceExportTests` (Core, two tests) uses stub outcomes, including a diagram whose ids collide with a heading's id. It checks that a failed, unsafe or unsupported diagram leaves the formulas alone and that failed formulas leave the diagram byte-identical.
- All five pass, alone and in the gate.

## Proof after the fixes

Every build and test ran under the machine-wide lock, one at a time. `main` has seven tests that fail on this Mac for reasons of the machine (Chinese system language, scroller style, time budgets, pixel sampling): the pass mark is no failure outside them.

- After the merge, `scripts/ci-local.sh --no-e2e` was run once at `2558523`. The build is clean. Core: 1,181 tests, 0 failures. `DownwriteDiagramsTests`: 104, 0 failures. App: 781 tests, 5 cases failed (6 assertions), and all 5 are on the known list:
  - `DrawingTests.testCopyControlIsDrawnInEveryBuiltInTheme` (the radix-light tick colour);
  - `ImageDropFlowTests.testAnImageFileDroppedOnTheTextIsSavedLinkedAtTheDropPointAndPreviewed`, `ImageDropFlowTests.testTwoFilesAreInsertedInDropOrder`, `ImagePasteFlowTests.testOneUndoRemovesTheLinkAndLeavesTheFileAndRedoBringsItBack` (2 assertions) and `ImagePasteFlowTests.testSeveralFilesGiveOneParagraphEachInOrder` (all four: Chinese undo titles such as "撤销Paste Image").
  
  No failure is new. `StylerTests.testReachingTheEndOfALongDocumentCostsLittle`, `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes` and `TypingStabilityTests` (finding 12) passed. The failed test step stopped the script before packaging, so `scripts/build-app.sh` was run once on its own.
- The earlier gate, kept for the record: at `cf7fd0e`, Core 1,099 and app 708, with the same five known cases plus finding 12.
- After finding 12 was fixed (`cde6cf0`): the seven classes that precede and include it, in one process, 134 of 134; `TypingStabilityTests` 13, `MermaidTests` 8, `DiagramCanvasTests` 12, `FoldTests` 73, all green. The gate after the merge (above) ran the whole suite again, with this commit included.
- `DownwriteDiagramsTests` 104, 0 failures: every fixture's outcome and golden SVG, the scan for a self-contained SVG, hostile labels against `unsafeSVG`, colour parity with upstream's formulas, the contrast floors over the six built-in and 300 random themes, 2,000 mutated sources from a fixed seed (no trap, no hang), the layout geometry tests, the display-list reader, and the scaling guard.
- Package (`scripts/build-app.sh`, after the merge):
  - `Legal/` holds both sides' files, including `beautiful-mermaid-swift`, `dagre-swift`, `Inter-OFL`, `SwiftMath`, `iosMath`, the Latin Modern Math licence and the LPPL. There is no `mermaid-LICENSE.txt`.
  - `Resources/` holds the four `Inter-*.woff2` and `latinmodern-math.otf`/`.plist`. There is no `mermaid.min.js` and no `mermaid-renderer.html`. `grep WKWebView Sources/Downwrite` lists `Previews.swift` (HTML cards) and `PrintRenderer.swift` only.
- Mutations seen to fail their tests during the build: the licence and import guards, the SVG scan (`var(`, `class=`), colour parity, the contrast floors, five layout mutations, the scaling guard (two of four: it sees a slip of about a fifth of layout cost or more, not less), a label drawn 4 pt off, wrong reserved height, a card left visible in a fold and in the source view, the Mermaid fence mapped to a highlighter language, findings 1, 2, 3, 4 and 12.

## The three numbers

Debug build, a 2,000-line document. The first column was measured after the merge, once, on this branch only. The other three columns were measured before the merge: the branch at `cf7fd0e`, and `main` at `414d7ed` with one diagram only, so that the old path did not start many web views.

| | after the merge, 20 diagrams | before, branch, 20 diagrams | before, branch, 1 diagram | before, `main`, 1 diagram |
|---|---|---|---|---|
| Open, until the editor is laid out (wall / main-thread CPU) | 322 / 262 ms | 272 / 217 ms | 260 / 213 ms | 316 / 230 ms |
| Open, until every diagram shows (wall / main-thread CPU) | 1,572 / 1,494 ms | 1,312 / 1,247 ms | 297 / 237 ms | 637 / 303 ms |
| One keystroke outside any diagram (main-thread CPU, median of 10) | 84.2 ms | 92.7 ms | 102.7 ms | 103.9 ms |
| Renders started by those keystrokes | 0 | 0 | 0 | not countable |
| Memory added (`phys_footprint`) | +46.9 MB | +48.1 MB | +45.1 MB | +52.8 MB |
| Web views under the editor | 0 | 0 | 0 | 1 |
| WebKit helper processes started | 0 | 0 | 0 | 4, about 186 MB resident |

In the run after the merge, all 20 diagrams drew, with no error card. That was asserted before anything was recorded. Opening is about 20 % slower than before the merge. One run on a shared machine cannot tell whether that comes from `main`'s new per-document work or from noise, and the probe was not profiled. The keystroke cost is the editor's own restyle.

Release-build render times, from before the merge: 0.1 to 5.3 ms per fixture, and 0.61 s for a graph at the size bound (500 nodes, 1,000 edges). Exporting a 400-edge diagram stalls the main thread for at most 1 ms.

Size of `dist/Downwrite.app`:

- 12,956 KB after the merge. That includes `main`'s math font (720 KB) and its larger binary (10,036 KB).
- Before the merge: 10,856 KB on the branch at `cf7fd0e`, and 10,868 KB on the old base.
- `main` itself describes about 13 MB, with the 3.6 MB Mermaid engine.

An exported HTML file with a drawn diagram carries the four Inter faces, about 113 KB.

## Self-test (real app, once, before the merge, from a copy with its own bundle ID)

The self-test exited with status 1: 11 checks failed. It was not run again after the merge. The diagram and export steps passed:

- the card is drawn at the expected frame;
- its collapsed source is 0.1 pt tall;
- the card sits 4 pt under it;
- the source view shows no cards;
- the export produces its 14-page PDF.

The light and dark diagram screenshots were looked at: drawn, sharp, in proportion, in the theme's colours.

Each of the 11 failed checks was traced in the code, from the saved `selftest-report.txt`. This branch changes, in the app, only:

- the card code (`Previews.swift`, the new `DiagramCanvas`, `DiagramRenderer`, `DiagramFonts`);
- `EditorView.swift` (6 lines);
- the export seam;
- self-test step 5.

It does not touch `EditorTextView`, `DWLayoutManager`, `EditorCodeCopy`, `EditorImages`, `ListEditing`, `MarkdownStyler` or any of the failing steps' files (`git diff main...HEAD --stat`). Card views return nil from `hitTest` (`Previews.swift:63`, `DiagramCanvas.swift:37`), as `main`'s card did, so a card cannot take a click.

Verdict for each check:

- **Checkbox: "clicking the checkbox ticks it (light)" and "a second click unticks it again (dark)".** Not ours.
  - The click is a synthesised `window.sendEvent` (`SelfTest.swift:430-436`). `EditorTextView.mouseDown` toggles the box before `super` (`EditorTextView.swift:511-518`).
  - The task is on line 18 of `Welcome.md`. The only diagram is at line 45, and its card lies below that.
  - The same checks passed in the other theme of the same run (dark ticked, light unticked), which is intermittent delivery, not a code path. The likely cause is focus or activation on a shared desktop.
- **Code copy: "a click puts exactly the code on the clipboard (dark)", "the control shows a tick (dark)" and "a block in a quote copies without its quote marks".** Not ours.
  - The step's document has only an `sh` block and a quoted `json` block (`SelfTestCodeCopy.swift:10-20`). No card exists, so none of this branch's code runs there.
  - The same click passed in light. The click is posted as an up event followed by `sendEvent` of the down event (`SelfTestCodeCopy.swift:63-65`).
- **Image paste: "the document starts unedited", "Edit ▸ Undo is "Undo Paste Image"" (reported as "Undo Typing") and "one undo removes the whole insertion".** Not ours.
  - The report shows the document text beginning `a'xi# Images`. That is Chinese pinyin input-method text typed into the window from outside the test before the step began (`SelfTestImagePaste.swift:83`). The latest undo group was therefore typing (`:115`, `:117`).
  - This is not the localisation failure of the unit tests: the title was in English. Paste, undo and the image card's display path are `main`'s code.
- **Emoji: "away from the caret a shortcode is hidden and its emoji drawn", "the emoji returns when the caret leaves" and "most shortcodes carry an emoji mark" (0 of 31).** Not ours, most likely.
  - The step runs right after the typing walkthrough (`SelfTest.swift:809-813`). That walkthrough leaves the source view with a fallback, `coordinator.setSourceMode(false)` (`SelfTestTyping.swift:107-108`), which SwiftUI's own `sourceMode` state undoes at the next update. The code comment just above it (`:102`) describes this.
  - In the source view, `MarkdownStyler.applyEmoji` marks nothing, because it marks only hidden runs.
  - Two things fit: "with the caret on it the shortcode shows as text" passed, and the step passed all 27 checks when it was run alone on its own branch (`syntax-extensions` review).

No check was ours, so nothing was fixed for them.

## Not done, and what needs a person

- The real-app self-test was not run after the merge. The verdicts above come from reading the code against the earlier report, not from a new run. The run was not repeated on `main` either.
- Linux: not a gate. Product owner, 2026-11-26: Downwrite is macOS only.
- `MathOverlay` remains a second overlay beside `DiagramOverlay`, as `main` designed it. Folding the two into one mechanism is not done.
- The numbers after the merge are one run. The roughly 20 % slower opening against the earlier branch run is not explained.
- Needs a person, by eye in the running app:
  - the seven themes of the spec's verification 4, beside upstream's gallery;
  - opening the sidebar with a diagram on screen;
  - VoiceOver reading "Diagram: flowchart";
  - a document with diagrams and formulas together;
  - the dark gantt and pie colours with many slices.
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
