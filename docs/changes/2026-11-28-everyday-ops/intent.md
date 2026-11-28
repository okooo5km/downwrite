# Intent: everyday operations that stall the window

Authorised by the maintainer on 2026-11-28, relayed by the coordinating session: "我们常规的操作里面，卡顿的地方都应该列为性能优化的点";
every operation whose longest main-thread block is 70 ms or more is to be fixed, export last. How far to go within that is the
implementer's call (maintainer, 2026-11-28, perf pass); the plan is read by the coordinating session before product code is written.

## Problem

In a document with tables, code and cards (`bench.md`, 1,787 lines), changing the appearance, the font size, the line height or the
column width, leaving the source view, pasting, and undoing a large edit each stop the window for 100 to 215 ms: one to four visibly
missed frames at 60 Hz, 12 to 26 at 120 Hz. Dragging the window's corner with the view in the middle of the document drops to a run of
100 to 180 ms frames below 780 pt of width. The `[TOC]` card holds a 12.9 MB surface while it is near the screen and measures every
row on every draw.

## Wanted

Each of those operations under 70 ms in its longest block on `bench.md` where that is reachable without giving up something already
decided (contiguous layout, "typing never moves the view"), and where it is not, the cost that remains named and measured.

## Out of scope

Operations already under 70 ms on main (theme switch within one appearance, entering the source view, deleting everything, folding and
unfolding). The save panel's own opening (export): it is AppKit's. The 215 MB peak at opening.

## Must not regress

Scroll, resize, move, first screen, main-thread time per key, resident memory (the numbers in
`docs/changes/2026-11-28-resident-memory/review.md`); typing stability (`TypingStabilityTests`); the editor and a freshly styled copy
agree after every operation.
