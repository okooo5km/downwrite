# Everyday operations: frame intervals in the real app

App: memattr release copy, window 1096x798, 120 Hz (8.33 ms), framelog display-link ticks on the main run loop. 3 reps per cell, keys via CGEvent posted to the app pid (frontmost pid checked before every op). Window for each op = key to the last interval over 9 ms (cap 1 s); "longest block" = the largest interval anywhere in the wait window (1.2-3 s), i.e. the longest main-thread block. Median is 8.33 in nearly every row because the window ends at the stall; the stall is what matters. Sorted worst first. Verdict: smooth = worst under 17 ms; minor = one frame 17-50 ms; stutter = over 50 ms or several long frames.

bench.md measured scrolled to the middle (the document's `scroll_mid`: 120 x 300 px), except fold (top, caret on `## Chapter 1`). plain.md only for the cheap cells (source view, theme, paste, select all/delete/undo).

| op | doc | driven by | frames median / P95 / worst ms | longest main-thread block ms (3 reps) | verdict |
|---|---|---|---|---|---|
| 11 File > Export as HTML… -> save panel | bench | System Events menu click | 8.33 / 11.1 / 602.2 | 602 (602, 375, 375) | stutter |
| 10 undo delete | bench | ⌘Z | 8.33 / 311.2 / 311.7 | 312 (312, 311, 312) | stutter |
| 1 source view off | bench | ⌘/ | 8.33 / 284.2 / 284.2 | 284 (284, 284, 283) | stutter |
| 9 paste 200 lines (middle, prose) | bench | ⌘V | 8.33 / 15.6 / 236.9 | 237 (237, 223, 222) | stutter |
| 3 appearance light->dark | bench | Settings segmented control via AX click | 8.33 / 14.5 / 208.4 | 208 (208, 202, 192) | stutter |
| 3 appearance dark->light | bench | Settings AX click | 8.33 / 9.3 / 208.1 | 208 (197, 208, 192) | stutter |
| 4 font size 17->21 | bench | defaults write fontSize | 8.36 / 189.2 / 195.9 | 196 (196, 189, 189) | stutter |
| 9 undo paste | bench | ⌘Z | 8.33 / 14.0 / 182.9 | 183 (183, 180, 181) | stutter |
| 4 font size 21->17 | bench | defaults write | 11.7 / 176.6 / 176.6 | 177 (167, 177, 176) | stutter |
| 3 light theme Latte->Downwrite | bench | defaults write | 9.38 / 175.5 / 175.5 | 176 (160, 173, 176) | stutter |
| 3 light theme Downwrite->Latte | bench | defaults write lightTheme | 11.47 / 174.3 / 174.3 | 174 (167, 174, 169) | stutter |
| 4 line height 1.45->1.8 | bench | defaults write lineHeight | 11.84 / 132.9 / 132.9 | 133 (121, 122, 133) | stutter |
| 1 source view on | bench | ⌘/ | 8.33 / 16.7 / 128.3 | 128 (128, 125, 125) | stutter |
| 4 line height 1.8->1.45 | bench | defaults write | 13.91 / 123.2 / 123.2 | 123 (120, 123, 119) | stutter |
| 4 column width 900->720 | bench | defaults write | 11.13 / 115.3 / 115.3 | 115 (115, 112, 112) | stutter |
| 4 column width 720->900 | bench | defaults write contentWidth | 12.02 / 115.0 / 115.0 | 115 (115, 114, 112) | stutter |
| 10 delete selection (whole doc) | bench | ⌫ | 8.33 / 11.3 / 114.6 | 115 (101, 90, 115) | stutter |
| 10 undo delete | plain | ⌘Z | 8.33 / 50.0 / 98.7 | 99 (98, 99, 97) | stutter |
| 1 source view off | plain | ⌘/ | 8.33 / 75.0 / 75.3 | 75 (73, 75, 75) | stutter |
| 1 source view on | plain | ⌘/ | 8.33 / 72.6 / 72.7 | 73 (73, 73, 67) | stutter |
| 2 fold all | bench | ⌘⌥⇧← | 8.33 / 67.3 / 69.8 | 70 (70, 67, 66) | stutter |
| 3 light theme Downwrite->Latte | plain | defaults write lightTheme | 34.5 / 64.4 / 64.4 | 64 (63, 64, 62) | stutter |
| 10 select all | plain | ⌘A | 8.34 / 46.6 / 63.9 | 64 (47, 64, 64) | stutter |
| 3 light theme Latte->Downwrite | plain | defaults write | 16.84 / 62.8 / 63.7 | 64 (58, 63, 64) | stutter |
| 2 unfold section | bench | ⌘⌥→ | 8.33 / 47.7 / 59.5 | 60 (48, 60, 56) | stutter |
| 2 fold section at caret (top) | bench | ⌘⌥← | 8.33 / 19.2 / 53.5 | 54 (52, 54, 49) | stutter |
| 10 select all | bench | ⌘A | 8.34 / 42.9 / 48.7 | 49 (43, 49, 48) | minor |
| 2 unfold all | bench | ⌘⌥⇧→ | 8.33 / 27.4 / 44.8 | 45 (44, 45, 45) | minor |
| 9 paste 200 lines (middle, prose) | plain | ⌘V | 8.33 / 10.2 / 30.9 | 31 (31, 30, 29) | minor |
| 6 close Settings (for reference) | bench | ⌘W | 8.33 / 23.0 / 25.5 | 26 (21, 26, 23) | minor |
| 6 open Settings | bench | ⌘, | 8.33 / 17.0 / 24.7 | 25 (17, 25, 24) | minor |
| 5 click heading in sidebar (scroll) | bench | CGEvent click on a row | 8.35 / 14.6 / 22.7 | 23 (17, 20, 23) | minor |
| 8 enter full screen | bench | ⌃⌘F | 8.33 / 12.0 / 17.4 | 17 (17, 12, 17) | minor |
| 10 delete selection (whole doc) | plain | ⌫ | 8.33 / 13.2 / 16.4 | 16 (14, 13, 16) | smooth |
| 9 undo paste | plain | ⌘Z | 8.33 / 10.1 / 13.4 | 13 (13, 12, 12) | smooth |
| 8 leave full screen | bench | ⌃⌘F | 8.33 / 11.9 / 11.9 | 12 (12, 12, 12) | smooth |

## Already measured, quoted as-is (not re-measured)

Window resize 119 fps top / 103 fps middle, title-bar move about 101-104 fps, scroll 119.5 fps, typing 6.1 ms main thread per key, first screen 0.62-0.72 s.

## Notes on how each cell was driven and its caveats

- Source view, folds, select all/delete/undo, settings, full screen, sidebar: key combos (⌘/, ⌘⌥←/→ and with ⇧, ⌘A, ⌫, ⌘Z, ⌘, / ⌘W, ⌃⌘F, ⌃⌘O).
- Theme, font size, line height, column width: `defaults write com.derrickwheals.Downwrite.memattr <key>` while the app runs (AppStorage picks it up; the write spawns `defaults`, so the app sees the change a few tens of ms after t0; the 160-196 ms blocks start at about 160-190 ms after t0, so about 110-150 ms of those are the app). Light/dark: `theme=dark` via defaults does NOT change the appearance (AppDelegate listens to `UserDefaults.didChangeNotification`, which an external write does not post; verified by screenshot), so appearance was driven by clicking the segmented control in Settings through System Events (accessibility). The AX traversal takes about 400 ms before the click, so the 190-208 ms block at about 450 ms after t0 is the app's restyle; the AX query itself might add a little. Not measured for plain.
- Paste: general pasteboard saved before and restored after (`pb_restore: restored items=1`); 200 lines = bench.md lines 5-204 (headings, prose, tables, code, formulas). Final run (ops-bench3): caret in prose by Page Down x20 from the top (screenshot ops-bench3-before-paste.png). Two earlier placements gave similar numbers: inside a Mermaid fence 208 / 133 ms (ops-bench2), in the footnote area at the end 151 ms paste / 102 ms undo (ops-bench).
- Select all then delete then undo: the 312 ms undo (bench) and 99 ms (plain) is restoring the whole document.
- Export: command to save panel. System Events menu click (osascript startup 155-185 ms is inside the timing, so subtract about 0.15 s). Panel found by polling the window list: 0.665 / 0.372 / 0.368 s from the command (first export is cold). Main-thread block in the same window: 602 / 375 / 375 ms, so the app is frozen for most of the wait. Panel cancelled by clicking Cancel; nothing saved. (A first attempt that cancelled with Esc or an AX button click left the sheet open and was discarded.)
- Sidebar heading click: row clicked at three y positions (row picked by position; 17-23 ms worst, 12-14 ms frames for 150-300 ms while it scrolls, 3 reps).
- Full screen enter/leave: 3 s waits; the system animation is not the app's, only the app's main-thread ticks are measured.
- Window tab switch: not measured (needs two documents merged into tabs through the Window menu; not driven within the time box).

## Validity

Each run launched fresh (no restored state, own prefs deleted first), one run at a time under `lockf ~/Library/Caches/downwrite-dev/ui-tests.lock`. Before every run: screen not locked, HID idle 130-324 s, load average 1.3-3.6 (all < 4), checked by the run script. Load at the end 1.8-3.3. No crash reports (count 0 before and after), exit status -15 (SIGTERM from the script after the run; documents never saved; `~/.../mem/*.md` untouched).
