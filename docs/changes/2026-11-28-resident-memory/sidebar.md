# Table-of-contents sidebar (⌃⌘O): open/close frame behaviour

App: memattr release copy, 1096x798 window, display 120 Hz (8.33 ms). Frame intervals = display link on the main run loop (framelog, injected). 3 cycles per cell (3 opens + 3 closes), 1.5 s waits, key via CGEvent posted to the app pid.

## Frame intervals (animation window = key to the last interval > 9 ms, cap 1 s; spec rule)

| doc | position | toggle | frames (3 reps) | median ms | P95 ms | worst ms | share > 12.5 ms |
|---|---|---|---|---|---|---|---|
| bench | top | open | 28 | 8.33 | 26.6 | 40.2 | 14 % |
| bench | top | close | 120 | 8.33 | 8.4 | 17.7 | 5 % |
| bench | middle | open | 306 | 8.33 | 9.1 | 18.6 | 4 % |
| bench | middle | close | 240 | 8.33 | 8.4 | 17.1 | 2 % |
| plain | top | open | 23 | 8.34 | 26.5 | 40.2 | 17 % |
| plain | top | close | 23 | 8.33 | 16.6 | 16.9 | 13 % |
| plain | middle | open | 213 | 8.33 | 8.5 | 19.3 | 3 % |
| plain | middle | close | 121 | 8.33 | 8.4 | 17.0 | 5 % |

The rule's window length varies (8 to 100 frames per rep) because it ends at the last interval over 9 ms, and a stray 13-17 ms tick late in the 1 s cap stretches it. A fixed 0.4 s window from the key (about 140 frames per cell, `anim400.py`) gives: median 8.33 everywhere, P95 8.3-8.6 (bench middle open 14.0), worst 16.9-19.3 ms, except bench top open and plain top open, whose worst is 40.2 ms (one run each, the first toggle of the session, rep 0; reps 1 and 2 worst 16-17 ms). Share over 12.5 ms 2-7 %.

Long frames per toggle (offsets from the key, `longs.py runs/sb-bench 9.5 toc`): one 16-18 ms frame at ~80 ms (animation start), and on close one 16.7 ms frame at ~345 ms (animation end). Open at middle on bench has a few extra 13-18 ms frames at 96-115 ms and a 13 ms frame at ~865 ms (deferred work after the toggle). Nothing over 20 ms except the first-toggle 40 ms and one 26 ms frame in bench top rep 0.

Verdict: the toggle is smooth (one dropped frame at the start, one at the end), both documents, top and middle. Worst case on a first toggle 40 ms.

## Width steps

`setFrameSize` of EditorTextView was swizzled (framelog2.m, DW_SFLOG). Per toggle: 27-29 calls, all distinct widths, 1095 -> 846 (open) and 847 -> 1096 (close), spanning 231-234 ms (about 8.3 ms apart, one per frame). Every call has `inLiveResize == 1` (the sidebar animation puts the text view in a live resize, `viewWillStartLiveResize` / `viewDidEndLiveResize` run around it; the NSSplitView `viewDidEndLiveResize` shows in the sample). Verified from the swizzle logs runs/sb-bench.sfs and runs/sb-plain.sfs: every call inside a toggle window has live=1 (the calls outside toggles, at launch and window sizing, are not live).

## What the main thread does (sample 1 ms, bench middle, 3 toggles + 1 more, runs/sb-sample.sample)

Main thread: 3538 samples, 3082 idle (87 %) in the run loop wait, 456 ms busy (13 % of the window, about 45 % of the four 250 ms animations). Top inclusive frames (ms, of 3538; of the 456 busy in brackets):

| frame | ms | note |
|---|---|---|
| CA::Transaction::commit / flush | 263 (58 % of busy) | includes layout and display observers below |
| NSDisplayCycleFlush | 170 | |
| NSWindow layoutIfNeeded / _layoutViewTree | 145 | mostly SwiftUI hosting and split view |
| NSAnimationContext runAnimationGroup | 94 | inspector collapse animation |
| AG::Graph::UpdateStack::update (AttributeGraph) | 90 | |
| NSHostingView.layout | 68 | |
| NSSplitViewController _collapse | 24 | |
| _NSViewDrawRect | 24 | EditorTextView.draw 17, TableGridView.draw 5 |
| EditorCoordinator.scheduleReposition closure | 31 | TableOverlay.reposition 20, DiagramOverlay.reposition 7 |
| -[NSView setFrameSize:] (any view) | 9 | |
| NSLayoutManager drawing | 12 | drawGlyphs only |

Absent from the sample: NSLayoutManager layout / glyph generation, NSTypesetter, ensureLayout, EditorTextView.updateInsets, MarkdownStyler, MathOverlay, TableGridView relayout. The only editor-specific work is the overlay reposition (31 ms in 3.5 s, 7 % of busy) and the text view draw (17 ms).

## Hypothesis ("every frame lays out the whole document and re-places every grid and card; the near-cards rule is off")

Refuted, with evidence. The width changes 27-29 times per toggle, as hypothesised, but each step is a live resize (inLiveResize = 1 on every call), so the placement-reach rule applies; the sample has no layout-manager layout, no glyph generation, no styler; the reposition is 31 ms inclusive over four toggles; frames stay at 8.33 ms with a dropped frame at start and end. Inferred, not verified: that `placesOnlyNearCards` itself is the reason the reposition is cheap (it is a Swift property, not visible to the swizzle; the inLiveResize flag is the verified input to it). The cost that remains is AppKit/SwiftUI chrome (commit, hosting layout, AttributeGraph), not the editor.

Validity: framelog numbers come from the frame runs (sb-bench, sb-plain), not from the sampled run (sampling perturbs frames; sb-sample's intervals are not used for frame stats). Details at the end of operations.md.
