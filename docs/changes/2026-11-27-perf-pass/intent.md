---
type: intent
id: 2026-11-27-perf-pass
title: Performance pass — resize and drag at the display's refresh rate, faster keys, lighter memory
track: fix
status: accepted
accepted: 2026-11-27
raised: 2026-11-27
backlog: "not filed (no Todoist access from this session)"
---

# Performance pass

## Problem

Six features were merged into `main` (b343f31). On a realistic mixed document the maintainer sees dropped frames while
resizing the window and while dragging it; the measured baseline (release build, 120 Hz display, `plan.md`) agrees:
a live resize of a 1,787-line mixed document runs at 5–6 frames per second, a keystroke costs 41 ms of CPU, and the
document takes 142 MB against 86 MB for plain prose of the same length.

## Proposed outcome

In priority order, each measured the same way before and after:

1. Live resize and window drag keep up with the display (120 Hz here) on the mixed document.
2. A keystroke costs clearly less CPU, without redesigning the analyzer.
3. Opening a document never blocks the main thread for long.
4. Memory is bounded: caches are trimmed and a closed document gives its memory back.

## Constraints

- No new features, no new dependencies, no speculative rewrites; fix only what the measurements show.
- DW-024 holds: typing never moves the view. The overlay layout guards (`TableLayoutTests`, `layoutProblems`) stay green.
- macOS only. No new test failures beyond the seven environment failures already known on this Mac.

## Open questions

- Whether a resize with the view scrolled into the middle of a long document can reach the refresh rate while layout
  stays contiguous (see plan, stage 2). If not, the plan reports the gap and the maintainer decides.

## Decision

Accepted by the maintainer on 2026-11-27 together with `plan.md`.
