# Intent: resident memory of table-heavy documents, the contents sidebar, and a list of everyday stutters

Authorised by the maintainer on 2026-11-28, relayed by the coordinating session: "常驻那 50 MB 解决一下" (the resident memory a heavy
document costs over a plain one), then "右边打开目录的侧边栏，打开关闭的时候，我看着还是有些卡顿。我们常规的操作里面，卡顿的地方都应该列为性能优化的点"
and "需要评估测试解决一下". How far to go is the implementer's call (maintainer, 2026-11-28, perf pass).

## Problem

1. `bench.md` (1,787 lines, 25 tables, diagrams, formulas) holds 128 MB once open; 2,000 lines of prose hold 79–85 MB. The difference is
   not the text.
2. Opening and closing the contents sidebar looks jerky to the maintainer.
3. Other everyday operations have never been measured in the real app.

## Out of scope

The transient peak when a window comes on screen (215 MB), unless its cause shows up on the way. Fixing the everyday operations other
than the sidebar: this change only lists them; the maintainer picks.

## Must not regress

Resize, move and scroll frame rates, first screen, main-thread time per key (the numbers in `docs/changes/2026-11-27-perf-pass/review.md`).
With VoiceOver on, every table stays in the view hierarchy.
