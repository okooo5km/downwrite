---
type: intent
id: 2026-11-26-mermaid-native
title: Native Mermaid rendering, without WebKit or JavaScript
track: feature
status: accepted
raised: 2026-11-26
accepted: 2026-11-26
backlog: "not filed yet (no Todoist access from the session that drafted this; see Open questions)"
---

# Native Mermaid rendering, without WebKit or JavaScript

## Problem

Downwrite draws Mermaid diagrams by running the bundled `mermaid.min.js` (11.17.2, 3.57 MB) in a hidden `WKWebView` (`MermaidService`, `Sources/Downwrite/Mermaid.swift`), and shows the result in a second web view per card (`DiagramView`'s `.svg` mode). The export asks the same service for each diagram.

- It is the heaviest thing in a "light" app: a JavaScript engine and a web process to draw a flowchart, renders queued one at a time, a 20 s timeout in the export because the renderer can hang, and tests that fail when the display sleeps.
- Diagrams ignore the theme. Mermaid gets only `'default'` or `'dark'`; none of the palette's colours reach it, so a diagram in Catppuccin, Radix or an imported VS Code theme looks like it belongs to another app.
- None of it can be tested on Linux; all diagram behaviour lives in the app target behind WebKit.

The product owner has decided Mermaid becomes fully native, starting from `lukilabs/beautiful-mermaid-swift` (MIT).

## Proposed outcome

- A Mermaid block is parsed, laid out and drawn by Swift code. No web view and no JavaScript take part, in the editor or in Print / PDF / HTML export. `mermaid.min.js`, `mermaid-renderer.html` and `MermaidService` are removed.
- In the editor a diagram takes its colours from the active palette (built-in and imported themes) and is redrawn when the theme changes.
- The export draws diagrams in the fixed light page palette, as inline SVG that carries concrete colours: no CSS variables, no `color-mix()`, no `<style>` the page must interpret, no remote font import.
- Flowchart, state, sequence, class, ER and xychart come from the adopted library. Pie, gantt, mindmap and timeline are also drawn natively in this change.
- Any other diagram type (journey, gitGraph, quadrant, sankey, C4, …) shows a short, friendly note ("Downwrite cannot draw *journey* diagrams yet") above its source, in the editor card and in the export. It is never an error in red and never blank.
- What stays as it is: a card collapses its source while the caret is outside, reserves its height on the block's last line, hides in folds and in the source view; the export's slot mechanism, id renaming and unsafe-SVG check; a syntax error shows a one-line message.
- Parsing, layout and SVG generation live in `DownwriteCore` (or a platform-free package it depends on) and are unit-tested on Linux.
- `THIRD-PARTY-NOTICES.md`, `ThirdParty/`, `LicenseTests`, the bundle checks in `ci-local.sh` / `ci.yml`, `README.md` and `CLAUDE.md` describe what is actually shipped.

Not in this change: interactive diagrams (click, zoom, pan), Mermaid's `%%{init}%%` theming directives beyond being ignored safely, and pixel parity with mermaid.js.

## Affected users and systems

Anyone with a Mermaid block in a document. Diagrams will look different from mermaid.js output, and a document that uses a type outside the supported set loses its drawing until that type is added: this is the cost of the decision and should be visible in the release notes.

Parts involved: `Mermaid.swift`, `Resources/`, `MermaidSupport.swift`, `Previews.swift` (`DiagramView` `.svg` mode, `DiagramOverlay.Entry` identity, which today keys Mermaid on a `dark` flag only), `DocumentOutput.swift` (`renderDiagram` seam, timeout race), `DocumentAssemble.swift`, `Package.swift`, licence files, and the Mermaid tests and self-test steps (`MermaidTests`, `MermaidSupportTests`, `DocumentAssembleTests`, `DocumentOutputTests`, `SelfTest` step 5, `SelfTestExport`).

## Constraints

- Licences: permissive, GPL-3.0-compatible only. `beautiful-mermaid-swift` 1.x hard-depends on `lukilabs/elk-swift`, which is EPL-2.0 with a blank Exhibit A (no Secondary License notice), so it is not GPL-compatible and cannot ship. It must not enter `Package.resolved` at any point.
- `DownwriteCore` stays Foundation-only and builds on Linux.
- "No new dependencies without a strong reason" still holds; this change swaps one large dependency for another and must come out lighter in bundle size.
- The output may depend only on the source text and the palette: deterministic, so export tests and the editor's card identity stay stable.
- The export never reads the window's theme (standing rule).
- Typing never moves the view (DW-024): a redraw of a card must not write the text storage beyond the reserved height it already manages.
- Five sibling branches are being merged by a coordinating session; this branch touches `Package.swift`, `Previews.swift`, notices and `CLAUDE.md`, where conflicts are likely, so changes there stay small.

## Research so far

Full notes: `mermaid-native-research.md` in the sessions' shared notes folder (source read only; nothing was built).

- `beautiful-mermaid-swift` 1.0.4 (MIT, last commit 2026-04-27): about 21k lines, machine-translated from the TypeScript original. Its SVG pipeline is Foundation-only with a heuristic text-width table; the SVG it emits uses `var(--…)`, `color-mix()` and a Google Fonts `@import`, flattened to hex only by an AppKit helper. ELK is reached through one function (`elkLayoutSync`, an elkjs-style dictionary in and out) from the flowchart/state, class and ER layouts; sequence and xychart do not use it.
- `lukilabs/dagre-swift` (MIT, 5.5k lines, one commit, 2026-02-09) was the layout engine of `beautiful-mermaid-swift` 0.1.x, through a 1.1k-line adapter. Dagre gives polyline edge points, not ELK's orthogonal routes.
- `2389-research/MermaidKit` (MIT, v2.10.2 of 2026-10-30, 17 stars, one maintainer): no default dependencies, its own layered layout, a platform-free `MermaidLayout` product with an SVG writer that emits concrete colours, and about 30 diagram types including pie, gantt, mindmap and timeline. Needs swift-tools 6.2 and macOS 14. Its real syntax coverage and Linux behaviour are unverified.

## Open questions

1. **Route (product owner's call).** Three clean ones:
   - **A. Vendor `beautiful-mermaid-swift`'s platform-free pipeline into the repo with ELK replaced by `dagre-swift`** (also vendored), and write pie, gantt, mindmap and timeline ourselves. Keeps the decision as made. Cost: about 20k lines of translated code become ours to maintain, an adapter of unknown quality between its ELK-shaped layout calls and dagre, plainer edge routing than upstream, and four diagram types written from scratch.
   - **B. Depend on `MermaidKit` instead.** Licence-clean as published, already covers every type named above, already writes colour-concrete SVG off-platform. Cost: departs from the named library; young, single-maintainer, fast-moving API (pin an exact version); quality unproven until a spike renders our fixtures.
   - **C. A with the 0.1.1 tag** (the last dagre-based release) as the base instead of 1.0.4: less adapter work, but no xychart and older parsers.

   Recommendation: a one-day spike that renders the same fixture set through A's seam and through B before the spec is written, then choose on output quality. If no spike, A.
2. Vendored source or a fork consumed as a package? Vendoring keeps `Package.resolved` free of anything that could pull ELK back and lets the code live in Core; a fork keeps upstream merges possible. (Upstream has been silent since April.)
3. Which types are drawn natively in this change beyond the six: is pie, gantt, mindmap, timeline the right set, and is any of journey, gitGraph or quadrant wanted now?
4. How does a card draw: SVG string into the existing script-free web view (smallest change, still a `WKWebView` per card), or CoreGraphics directly from a scene (truly no WebKit in the editor, needs a second renderer)? "No WebKit" in the outcome above assumes the second; say if the first is acceptable as a step.
5. Palette mapping: which palette roles feed node fill, border, edge, label and accent, and the contrast floor for imported themes.
6. Text measurement: the library's width table is approximate. Is that good enough in the editor, or does the app measure with CoreText and Core keep the table for Linux and export?
7. Does the export keep its timeout race once rendering is synchronous and local?
8. Backlog card: this session has no Todoist access (`todoist-agent-backlog` and the `ai-sdlc` plugin are not installed here). The card needs filing in `Downwrite` and moving to Intent by someone who has it; the `backlog:` field above is then filled in.

## Decision

Accepted 2026-11-26 by the product owner with route A for open question 1, without a spike ("直接走 A"): vendor `beautiful-mermaid-swift`'s platform-free pipeline with ELK replaced by `dagre-swift`, and write pie, gantt, mindmap and timeline natively. Open questions 2 to 7 go to the spec; question 8 (the backlog card) is still owed.
