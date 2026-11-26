---
type: plan
id: 2026-11-26-footnotes
intent: ./intent.md
spec: ./spec.md
status: done            # draft | approved | in-progress | done
approved: 2026-11-26
branch: claude/footnotes-c26f97
---

# Plan: real footnotes

## Approach

swift-markdown does not expose cmark-gfm's footnote extension (`CMARK_OPT_FOOTNOTES` exists in swift-cmark, but `CommonMarkConverter` never sets it and there are no footnote nodes), so Downwrite resolves footnotes itself. The resolver lives in a new Core file, `Footnotes.swift`, and its result becomes part of `MarkdownAnalysis`. The export already runs the analyzer (for heading ids), so it reads the same result: **the editor and the export agree by construction**, because the export never decides on its own what a footnote is.

The hard part is that, to plain cmark, `[^1]: Note.` is a link reference definition: it vanishes from the tree and turns every `[^1]` into a link, and a definition's indented second paragraph is an indented code block. The plan handles that in three moves.

1. **Mask the definitions for the analyzer's own parse.** Before `TableTails.parse`, the analyzer replaces the `[` of every *candidate* definition line (a line, outside fences and front matter, whose content is at most three spaces and then `[^label]:`; the fence tracking is the one `protectFootnoteDefinitions` has today, moved into `Footnotes`) by a private-use character of the same UTF-16 length, `Footnotes.mask` (U+E00F). Offsets are unchanged, cmark now sees a paragraph that starts with plain text, and `[^1]` elsewhere stays text. The mask exists only in the analyzer's parse input: the analyzer reads text from `src` (the document) for everything it records, and the export never parses masked text.
2. **Find the definitions from the top-level blocks.** `Footnotes.resolve` takes the document's `SourceText`, the candidate lines and the top-level blocks the analyzer saw (kind and line range, in document coordinates, which the analyzer already has through `range(of:)`), and applies R1/R2: a definition starts at a candidate line that begins a top-level paragraph or lies inside one (a definition interrupts a paragraph in GFM: the paragraph is cut at that line); its paragraph runs to the paragraph's end (cmark has already applied lazy continuation and the block starters that interrupt a paragraph); each following top-level *indented code block* separated only by blank lines is a continuation; a setext heading whose first line is a candidate is a definition whose underline is lazy text for `===` and ends the definition for `---` (cmark's tree is wrong there, the resolver reads the lines). The first line's body starts after `]:` and one space or tab; each continuation line loses four columns (a tab counts as reaching the next multiple of four). The result holds, per definition, the label, ranges (whole, label token `[^label]:`, body), the dedented body Markdown and a line map (document offset of each body line's first unit).
3. **Analyse each body as Markdown, as `analyzeTableCell` does.** The main walk skips the top-level blocks that belong to a definition; for each definition a sub-`Builder` analyses its dedented body and its spans, markers and links are mapped back through the line map (a range is mapped by its two ends; a range that would cross a removed indent is clipped to its line). So `*emphasis*`, links, code, math and references in a note's second paragraph are styled as anywhere else, and the note's indented paragraphs are not drawn as code cards.

References are collected where the analyzer finds `[^label]` tokens today, in `extensions(in:protected:)` (inline text minus code spans, autolinks, raw HTML and link text), in the main pass and in every sub-pass, so in document order. After the walk `Footnotes.number` matches labels (`Footnotes.key`: Unicode case folding, `label.lowercased()` after `folding(options: .caseInsensitive)`), keeps the first definition of each key (later ones are duplicates, R4), numbers notes by first reference (a reference inside its own note does not count, R5) and gives each reference its occurrence number. Only then does the analyzer emit styling facts: a resolved reference gets a `Marker(range: ref, reveal: ref, flags: [.footnote, .marker])` (hidden unless the selection touches it, like any marker), a numbered definition's label token gets a marker revealed by its first line, and unused or duplicate tokens get a `.footnote | .dim` span; unresolved `[^x]` gets nothing (R11). **No new `StyleFlags`:** "which note" is looked up in the table, not stored in the flags.

The export (`DocumentHTML.prepare`) gets the table from the analysis it already computes and changes the text it renders: every definition's lines are replaced by blank lines (line count kept, so front matter and everything else is found as before; a blank line also stops a following `---` from becoming an underline, which is why `protectFootnoteDefinitions` added one), then front matter is cut and the remaining candidate lines (definitions the resolver did not accept: inside a list item, an HTML block …) are protected with the backslash exactly as today. `DocumentRenderer` gets the table's label → number map: wherever it emits inline text outside a link it replaces `[^label]` whose key has a number with the R13 markup, counting occurrences as it goes. Because cmark splits `[`, `^1` and `]` into separate text nodes, the replacement works on the same flattened run of a container's text nodes that the `==highlight==` pass already builds (`offsets`/`flat`), not node by node. Each note's body Markdown is rendered with a fresh `DocumentRenderer` (through `TableTails.parse`, no heading ids, the same reference map so references inside notes are links too) and the section of R14 is appended to the body before `HTMLSanitizer.scan`.

The app maps the analysis onto drawing with the patterns already in the codebase: a `FootnoteMark` attribute (number, colour, font, superscript offset; `isEqual`/`hash` by value like `CheckboxMark`) on the first character of a hidden reference or label token, a `.kern` reserving the number's width through `keepLineMetrics`, and `DWLayoutManager` drawing the number at that glyph's x and baseline. The rest is a coordinator extension, `EditorFootnotes.swift`: ⌘-click, the two menu items and accessibility actions, and the hover popover.

## Decisions

- **Mask character U+E00F, analyzer only.** U+E000–E002 are the export's reserved markers; U+E00F is never written to the editor, the file or any output. A document that already contains U+E00F is unaffected: the mask is only placed on candidate lines and the analyzer never reads text back from the parse except through `src`. Places that do read node strings (`CodeBlock.code`, `HTMLBlock.rawHTML`, setext titles) are either never masked (fences are skipped; indented code cannot hold a candidate) or read from `src` already (`htmlBlock`), and tests cover a candidate line inside an HTML block and under a setext underline.
- **Definitions only at top level** (spec R1). The candidate scan is purely textual; the top-level decision is cmark's.
- **Heading ids.** `HeadingAnchor.unique(_:reserved:)` gets a `reserved` set (default empty, so every caller and the supsub change keep compiling); `prepare` passes `fn-1…fn-N`, `fnref-…` for the numbered notes. The editor's own `#fragment` resolution does not pass it (spec R15).
- **Table cells in the grid** (`analyzeTableCell`) have no definitions, so a reference inside a table cell is drawn as plain text in the grid; it is still a reference in the main analysis (numbering) and in the export. Documented limitation; lifting it means passing the table into the cell analysis.
- **`MarkdownAnalysis.footnotes`** is a stored property with a default of `.empty`, so the existing memberwise call sites (`analyzeTableCell`, tests) need no change.
- **Popover:** `NSPopover` (`.applicationDefined` behaviour, never first responder) holding a non-editable `NSTextField`, shown by a 0.5 s timer started in `pointerMoved` when the pointer is over a resolved reference's glyphs (`DWLayoutManager.footnoteRect(forCharacterAt:)` when hidden, the glyph rects when revealed), closed by `pointerMoved` off it, `pointerLeft`, `keyDown`, `scrollWheel`/bounds change and `windowDidResignKey`. Seams: `footnotePopoverDelay` (tests use 0), `onFootnotePopover` (reports shown text / closed).
- **Jumps** select an empty range (caret), open folds that hide it through `FoldState.revealing`, scroll with the existing `scrollRangeToVisible` path and announce through `onAnnouncement`. Menu items follow `Responder.copyCodeBlock`: `Responder.goToFootnote` / `backToFootnoteReference` → `EditorTextView.dwGoToFootnote(_:)` / `dwBackToFootnoteReference(_:)`, enabled through `validateUserInterfaceItem`.

## Files that change

Core
- `Sources/DownwriteCore/Footnotes.swift` (new): `Footnotes.mask`, `key(_:)`, `candidateLines(_:)`, `masked(_:candidates:)`, `TopLevelBlock`, `definitions(in:candidates:blocks:)`, `number(definitions:references:)`, `FootnoteTable` (`notes`, `references`, `unusedDefinitions`, `duplicateDefinitions`, `numberForKey`, `reference(at:)`, `note(touching:)`, `plainText(of:)` for the popover), `protectCandidates(_:)` (today's `protectFootnoteDefinitions`, moved).
- `Sources/DownwriteCore/MarkdownAnalyzer.swift`: masking in `run()`, block list for the resolver, skipping definition blocks in the walk, sub-builders, reference collection in `extensions`, markers after numbering.
- `Sources/DownwriteCore/Analysis.swift`: `footnotes: FootnoteTable = .empty`.
- `Sources/DownwriteCore/DocumentHTML.swift`: definition removal, the table into the renderer, the notes section; `protectFootnoteDefinitions` becomes a call to `Footnotes.protectCandidates`.
- `Sources/DownwriteCore/DocumentRenderer.swift`: reference replacement in the flattened text run; `renderNotes`.
- `Sources/DownwriteCore/HeadingAnchor.swift`: `reserved:`.
- `Sources/DownwriteCore/PrintStyle.swift`: footnote CSS (R16).
- `Sources/DownwriteCore/Callouts.swift`: update the doc comment about the footnote pre-parse exception.

App
- `Sources/Downwrite/MarkdownStyler.swift`: `FootnoteMark`, references and label tokens, definition body colour (R8), unresolved text plain (R11).
- `Sources/Downwrite/DWLayoutManager.swift`: draw the number; `footnoteRect(forCharacterAt:)`.
- `Sources/Downwrite/EditorFootnotes.swift` (new): jumps, popover, announcements, accessibility actions.
- `Sources/Downwrite/EditorTextView.swift`: ⌘-click before the link branch, menu validation, `keyDown`/scroll closing the popover, accessibility actions.
- `Sources/Downwrite/EditorFolding.swift`: `pointerMoved`/`pointerLeft` call the footnote hover.
- `Sources/Downwrite/DownwriteApp.swift`: Edit ▸ Go to Footnote, Back to Footnote Reference.

Tests
- `Tests/DownwriteCoreTests/FootnotesTests.swift` (new): resolver and numbering (every spec *Behaviour details* row, R2 continuation cases, UTF-16 with emoji, Unicode case folding, mask never visible in `analysis` strings, HTML block and setext cases, a 300-document random oracle: analysing a document and analysing it with its definitions blanked out give the same spans outside definitions, apart from references).
- `Tests/DownwriteCoreTests/AnalyzerTests.swift`: `testHighlightFootnoteMath` updated (an unresolved `[^1]` is no longer coloured; a resolved one is a marker).
- `Tests/DownwriteCoreTests/DocumentHTMLTests.swift`: the three R11 footnote tests replaced (shapes of R13/R14 exactly, multiple references, unused and duplicate notes dropped, notes with lists and code, references inside notes, id collision with a `# fn 1` heading, a definition before `---`/`===`, a definition in a list item still protected, sanitiser round trip); `testCalloutsSurviveFrontMatterFootnoteDefinitionsAndCRLF` updated.
- `Tests/DownwriteTests/FootnoteEditorTests.swift` (new): R7/R8 attributes hidden and revealed, `FootnoteMark` equality, line height unchanged by reveal, ⌘-click both ways and into a fold, menu enabled state (after `menuNeedsUpdate`), popover after the delay and closed on a key, source view, a typing check through `EditorHarness.recordEdits` with a reference on the typed line.
- `Tests/DownwriteTests/DrawingTests.swift`: one pixel check that a number is drawn where a hidden reference is (closer-colour rule).
- `Tests/DownwriteTests/PrintRendererTests.swift`: a PDF of a document with two notes contains "Footnotes"-section text and the numbers.

Docs: `CLAUDE.md` architecture paragraph for footnotes; `docs/changes/2026-10-10-export-and-print/spec.md` R11 gets a pointer "superseded for footnotes by 2026-11-26-footnotes".

## Order of work

- [x] 1. `Footnotes.swift` candidate scan, masking, `protectCandidates` (moved code, existing tests green).
- [x] 2. `definitions(in:…)` and `number(…)` with their unit tests, from hand-built block lists.
- [x] 3. Analyzer: masking, block list, walk skip, sub-builders, references, markers; `AnalyzerTests` and `FootnotesTests` green; ~~`scripts/linux-test.sh` (or the per-test Docker loop) green~~ (Boss 2026-11-26 决定：仅 macOS; Core verified with `swift test --filter DownwriteCoreTests` on macOS).
- [x] 4. Export: `HeadingAnchor.reserved`, definition removal, renderer references and notes, `PrintStyle`; `DocumentHTMLTests` replaced and green.
- [x] 5. App styling and drawing (`FootnoteMark`, layout manager), `FootnoteEditorTests` attribute and drawing cases.
- [x] 6. App interaction: ⌘-click, menu, accessibility, popover; remaining app tests.
- [x] 7. Docs (`CLAUDE.md`, export spec pointer); `swift test` and `scripts/ci-local.sh --no-e2e` green; review.

## Risks

- **Mapping sub-analysis ranges back.** A body line loses up to four columns; a span from the sub-pass is mapped end by end, so a span crossing lines is fine and one inside an indent cannot exist (the sub-text has no indent). Covered by tests with emphasis spanning two continuation lines and with tabs.
- **Masking changes cmark's reading in places the analyzer used to rely on:** a top-level `[^1]: x` used to be a link reference definition that made `[^1]` a link (and could be underlined). After the change neither happens. That is the intent, but any test that pinned the old reading changes; the analyzer oracle test guards everything else.
- **Cost per keystroke.** One extra line scan and, per definition, one sub-parse of the note's body only. A document with many long notes parses each note twice (as a top-level block skipped by the walk, and in the sub-pass). The `StylerTests` large-document ratio test stays green, and a `FootnotesTests` case measures a 200-note document against a baseline with the definitions blanked (ratio, thread CPU time, `cpuSeconds`).
- **Parallel changes.** `extensions(in:protected:)`, `DocumentHTML.prepare`, `DocumentRenderer` and `HeadingAnchor` are edited by the LaTeX and supsub/ids changes too. Edits are kept to small, separate blocks; the touch points are in the shared notes (`footnotes.md`).
- **The popover** is the only new UI with timing; its tests use a zero delay and the seam, never wall-clock waits.

## Proof

| Spec | Test |
| --- | --- |
| R1–R6 | `FootnotesTests` (behaviour table rows, continuation cases, numbering, duplicates, unused, case folding, UTF-16, oracle) |
| R7, R8, R11, R12 | `FootnoteEditorTests` attributes / source view / typing; `DrawingTests` number pixel |
| R9 | `FootnoteEditorTests` ⌘-click both ways, fold, menu, accessibility action, announcement |
| R10 | `FootnoteEditorTests` popover with the zero-delay seam |
| R13–R15, R17 | `DocumentHTMLTests` exact HTML, id collision, sanitiser |
| R16 | `PrintRendererTests` PDF text |

## Deviations

Recorded while building steps 1 to 4 (Core). Each was checked by experiment or by the oracle test.

- **References are found in cmark's text nodes and handed to the export, not matched again.** cmark merges a paragraph's adjacent text into one `Text` node, escapes included (`D\[^1]` is one node `D[^1]`), so the plan's "cmark splits `[`, `^1`, `]`" was wrong and matching a flattened run could not agree with the editor on escapes, entities or smart punctuation. The analyzer reads each `Text` node's source (from the masked text) with `Footnotes.referenceTokens` (an escaped `[` is not a reference), in `inline()` rather than `extensions()`, so code spans, raw HTML, autolinks, link text and image alt text are excluded by the tree. The export does not recognise references at all: `Footnotes.exportText` replaces the analyzer's references, by position, with a sentinel `[` U+E003 `N-k` U+E004 `]` (brackets kept, so cmark reads the text around it as before) that `DocumentRenderer.textRun` turns into the R13 markup. The document's own U+E003/U+E004 become U+FFFD before parsing, and the renderer's sentinel range is widened to U+E004, so a document cannot forge a reference.
- **The walk skips definitions by parsing again with their lines blank.** After the masked parse decides the definitions, their lines are blanked (spaces, same length) and the text is parsed a second time (only when a definition exists); the walk reads that tree. This also cuts a paragraph a definition interrupts (`para\n[^1]: x`), exactly as the export's blank lines do, which skipping whole top-level blocks could not. Because cmark runs an indented code block or a list item over blank lines (and can take whitespace-only lines into a code block), `lineSpan` ends any node that starts before a definition at the line before it, and a code block's copy text drops the lines cmark took in.
- **`parsedSrc` is the masked text whenever something was masked or blanked.** cmark's columns count UTF-8 bytes and the mask (U+E00F, three bytes) replaces a one-byte `[`.
- **Candidates are found after a container prefix too** (`>`, list markers, at most three spaces before each; `isPlain` when the prefix is spaces only). Only plain candidates can be definitions, but every candidate is masked (analyzer) or protected (export): otherwise `- [^1]: l` is a link reference definition to cmark, the item is empty and every `[^1]` becomes a link, against the spec's `- [^1]: l` row. Fence tracking follows the same prefix (a fence in a quote or list item also ends where its container does), and a backtick fence's info string may not hold a backtick.
- **Body Markdown details.** A lazy `===` line is written `\===` in the note's Markdown (inside the note it is text, as in GFM, never an underline); `BodyLine.shift` maps around the inserted backslash. A paragraph directly under an indented continuation is lazy only when the body so far ends with a paragraph, which takes one parse of that body (only in that case).
- **Numbering.** A note is used when referenced from outside every definition or from another *used* note (so a chain that starts in an unused definition numbers nothing); references to a note that is not numbered are not references (no styling). Occurrences count in document order among the references that reach the output; a reference inside an unused or duplicate definition has occurrence 0. The editor's numbers and the export's ids therefore come from one table.
- **Found and fixed while building the oracle:** `heading()` marked `ls.upperBound` as a setext underline, but cmark's range runs over the line after it, so `Title\n===\nmore` dimmed `more` as an underline. It now uses `headingLines` (as the folds already did). `FootnotesTests.testTheLineAfterASetextUnderlineIsNotTheUnderline`.
- **Cost.** The 200-note document costs about 4.5× the same document with its definitions blank (two parses of the text plus one per note body against one parse); the test asserts below 6.5× and that 400 notes cost below 3× 200 notes (linear; measured 2.2).
- **Known limitations (editor and export agree; GFM differs).** A candidate line that cmark reads as a lazy continuation of a list item or a quote (`- a\n[^1]: x`) is not a definition. Text indented one to three spaces after a definition that follows a list can join the list in the blanked parse (`- a\n\n[^1]: x\n\n  more`).

Recorded while building step 5 (app styling and drawing).

- **Per-line lookups are app-side.** `FootnoteTable.referenceIndex(touching:)` needs the selection to touch a reference, so the styler finds a line's references with its own binary search (`FootnoteTable.referenceIndices(in:)`, an extension in `MarkdownStyler.swift`); Core is unchanged. Which lines belong to a definition and which note's token sits on a line are built once per styling entry point (`FootnoteLines`).
- **Colours.** A revealed reference or numbered token has `.footnote | .marker`; `runAttributes` now checks `.footnote` (without `.dim`) before `.marker`, so it is the footnote colour (accent), and an unused or duplicate token (`.footnote | .dim`) takes the dim branch (marker colour). Definition lines tint only `.body` lines secondary: a code block inside a note keeps its code look.
- **Tests.** `TypingStabilityTests.everyMark` carries a footnote and `.dwFootnote` is in `everyKey`, so the no-op restyle test covers the mark's value equality. The PDF case reads the notes' numbers and back-links: PDFKit returns raised reference numbers out of line order, so the references themselves are checked as "no label text left in the paragraph".

Recorded while building step 6 (app interaction).

- **Menu enablement through a focused object, not only `validateUserInterfaceItem`.** SwiftUI's `Commands` buttons decide their enabled state from what the body reads, never from the responder chain, so `validateUserInterfaceItem` alone cannot disable Edit ▸ Go to Footnote / Back to Footnote Reference. Each window has a `FootnoteMenuState` (`@StateObject` in `EditorScene`, passed to `EditorView` like `TOCModel`, published with `.focusedSceneObject`); the coordinator updates it one run-loop turn after `selectionChanged` and `reanalyze` (publishing inside `updateNSView` is forbidden), and `FormatCommands` disables the buttons from it. `EditorTextView.validateUserInterfaceItem` answers the same question for AppKit-built items and the tests.
- **The jumps work in the source view too** (as Copy Code Block does: they are commands on the text); only ⌘-click and the popover are off there (R12), and a jump opens folds only in the formatted view.
- **Popover close grace.** The popover is anchored below the reference with a gap the height of its arrow, so leaving the reference (or the text view) closes it after `footnotePopoverGrace` (0.3 s) unless the pointer is then inside the popover or back on the reference; the popover's own tracking area closes it when the pointer leaves it. Tests set the delay and the grace to 0. It also closes on every re-analysis (its reference index belongs to the old text) and on any jump.
- **Hit area.** A reference's (and a numbered token's) hit and anchor rectangle is the drawn number's width (hidden) or the characters' width (revealed), the full height of the line fragment, 2 pt wider on each side.

Core review round (each fix has a test that failed before it):

- **Fences.** A fence opened on a plain line closes only on a plain line: `> ```` inside a top-level fence is code. Before, it closed the fence, so the next `[^1]: x` line was masked and protected (a backslash inside the code block in the export) and a real definition further down was read as a link reference definition. `FootnotesTests.testAPrefixedFenceLineDoesNotEndATopLevelFence`.
- **Forged references.** cmark decodes `&#xE003;` to the sentinel's own character, so `[&#xE003;9-9&#xE004;]` used to render a reference. A sentinel now becomes a reference only when the parsed text holds it literally (the document's own U+E003/U+E004 are U+FFFD) and the per-export `FootnoteLedger` still expects it, once; a callout title (a new text node without a range) uses its marker node's source. `DocumentHTMLTests.testCharacterReferencesCannotForgeAReference`.
- **Empty first line.** `[^1]:` with nothing after it has no paragraph for a lazy line to continue (cmark-gfm), so the definition takes only indented lines until one opens its paragraph; an unindented line, and an `===` under it, stay the document's. The note's Markdown keeps one line per document line, so it starts with an empty line. `testAnEmptyFirstLineTakesOnlyIndentedLines`.
- **Tables.** A reference in a table's source is never hidden, like every other cell marker there (hiding would shift the monospaced columns). Found by the reviewer's range check: cmark-gfm unescapes `\|` in a cell and reports the ranges inside it as if each `\|` were one character, so a reference after one lost its `]` and was not found; text ranges in such a cell are now mapped back from the cell's start. Other inline styling in such a cell has the same shift, which predates this change. `testAReferenceInATableIsNeverHidden`, `testReferenceRangesInsideTripleEmphasisAndAfterAnEscapedPipe`.
- **Mask character.** The mask is the first of U+E00F … U+E0FF that the text does not contain (`Footnotes.mask(for:)`), so putting masks back never turns a document's own U+E00F into `[` (code copy text, alt text, destinations, the popover). `testADocumentsOwnMaskCharacterIsKept`.
- **Numbering cost.** The walk over used notes groups the references by their definition once; it was one pass over all references per used note (6,000 notes: 4.6 s, now 34 ms). `testNumberingScalesLinearly`.

Recorded in the app review round.

- **Closing the popover without a `scrollWheel` override.** Overriding `scrollWheel(with:)` opts a view out of responsive scrolling, so the popover closes on the clip view's `boundsDidChangeNotification` instead (every scroll, programmatic ones too), on `performKeyEquivalent` as well as `keyDown`, and through a local `keyDown` monitor installed only while it shows (keys typed in a table cell, which never reach the editor). The window and scroll observers and the monitor are installed before `show`, so a popover that took key status would close at once; the coordinator's `deinit` removes them. The monitor itself is not unit-tested (synthesised events do not pass through `NSApplication`'s event queue in the harness).
- **No footnote target behind a grid, a collapsed source or a fold**, and the hit box is the line's used rect (not the paragraph spacing a card reserves) and needs a real font for revealed syntax.
- **Hover bookkeeping.** A move off every reference while the popover is open and nothing is pending checks the grace again; closing forgets the hovered reference even when only a timer was pending. `footnotePointerLocation` is a seam for where the pointer is (tests put it inside or outside the popover).

Recorded in the closing round (performance and nits).

- **One parse when blanking changes nothing else.** The plan parsed the text a second time with the definitions' lines blank whenever a definition exists. Measured on a 10,000-line document with about 1,200 references and 600 notes, that second parse put analysis at 1.5× a footnote-free document of the same size (361 ms against 241 ms, debug). Now `blocksOutsideDefinitions` walks the first parse without the definitions' blocks when that provably gives the same blocks. The conditions are: every block lies wholly inside or outside the definitions; each definition has a blank line or the document's edge on both sides; and the block before each run of definitions is a paragraph, heading, quote, rule, table or fenced code. Any other document parses twice as before. The result is 249 ms against 222 ms. `FootnotesTests.testOneParseGivesWhatTheSecondParseGives` compares the two paths on 600 random documents, and its ratio bound (0.76 measured, < 0.85) fails at 1.00 with the fast path off. The equivalence check fails when the "block before" rule is dropped.
- **Print table weights (review C11).** A reference in a cell weighs its drawn number (`Footnotes.drawnLength`), not the sentinel. `DocumentHTMLTests.testAReferenceInACellWeighsWhatIsDrawn`.
