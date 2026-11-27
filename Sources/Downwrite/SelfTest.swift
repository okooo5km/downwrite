import AppKit
import DownwriteCore

/// End-to-end test mode, used by CI and available to anyone:
///
///     Downwrite.app/Contents/MacOS/Downwrite --selftest-out=<outputDir> --selftest-input=<markdownFile>
///
/// Launches the real app, opens the file through the document system, drives it with real key events through the real
/// menu bar, saves to disk, flips the theme, captures screenshots of the actual window and writes `selftest-report.txt`.
/// Exits 0 when every check passes.
@MainActor
enum SelfTest {
    static var arguments: (outDir: URL, input: URL)? {
        // Single `--key=value` tokens: bare paths on the command line would make Cocoa open them as documents.
        func value(_ key: String) -> String? {
            CommandLine.arguments.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
        }
        guard let out = value("--selftest-out"), let input = value("--selftest-input") else { return nil }
        return (URL(fileURLWithPath: out, isDirectory: true), URL(fileURLWithPath: input))
    }

    /// Optional extra Markdown file (CI passes the project README) used for the "tables vs. sidebar" scenario.
    private static var extraFile: URL? {
        CommandLine.arguments.first { $0.hasPrefix("--selftest-extra=") }.map { URL(fileURLWithPath: String($0.dropFirst("--selftest-extra=".count))) }
    }

    private static var report: [String] = []
    private static var reportURL: URL?

    /// Written after every check, so a crash part-way through still leaves everything that happened before it.
    private static func flush() {
        guard let url = reportURL else { return }
        try? (report + ["(in progress)"]).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    private static var failures = 0

    static func check(_ ok: Bool, _ name: String, detail: String = "") {
        report.append((ok ? "PASS  " : "FAIL  ") + name + (detail.isEmpty ? "" : " — " + detail))
        if !ok { failures += 1 }
        flush()
    }

    static func run() async {
        guard let (outDir, input) = arguments else { return }
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        reportURL = outDir.appendingPathComponent("selftest-report.txt")
        if foldOnly, let fixture = foldFixture {              // (development: just the folding walkthrough)
            await foldWalkthrough(outDir: outDir, fixture: fixture)
            return finish(outDir)
        }
        let work = outDir.appendingPathComponent("work.md")
        try? FileManager.default.removeItem(at: work)
        try? FileManager.default.copyItem(at: input, to: work)
        let original = (try? String(contentsOf: work, encoding: .utf8)) ?? ""

        UserDefaults.standard.set(ThemeChoice.light.rawValue, forKey: Prefs.theme)
        ThemeChoice.applyCurrent()

        // 1. Open through the real document machinery.
        do {
            _ = try await NSDocumentController.shared.openDocument(withContentsOf: work, display: true)
        } catch {
            check(false, "open document", detail: "\(error)")
            return finish(outDir)
        }
        let found = await waitForEditor(file: work.lastPathComponent)
        guard let tv = found else {
            check(false, "editor window appears")
            return finish(outDir)
        }
        check(true, "editor window appears")
        check(tv.string == original, "document text loaded into editor", detail: "\(tv.string.count) vs \(original.count) chars")
        let window = tv.window!
        window.setContentSize(NSSize(width: 1000, height: 780))
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tv)
        NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(nanoseconds: 500_000_000)

        dumpMenus(outDir)
        if exportOnly, let fixture = exportFixture {           // (development: just the print and export walkthrough)
            await exportWalkthrough(outDir: outDir, fixture: fixture, reusing: tv)
            return finish(outDir)
        }
        if codeCopyOnly {                                      // (development: just the copy-control walkthrough)
            await codeCopyWalkthrough(outDir: outDir, reusing: tv)
            return finish(outDir)
        }
        if imagePasteOnly {                                    // (development: just the paste and drop images walkthrough)
            await imagePasteWalkthrough(outDir: outDir, reusing: tv)
            return finish(outDir)
        }
        if typingOnly {                                        // (development: just the typing walkthrough)
            await typingWalkthrough(outDir: outDir, reusing: tv)
            return finish(outDir)
        }
        if calloutsOnly, let fixture = calloutFixture {        // (development: just the callout walkthrough)
            await calloutWalkthrough(outDir: outDir, fixture: fixture, reusing: tv)
            return finish(outDir)
        }
        if mathOnly, let fixture = mathFixture {               // (development: just the math walkthrough)
            await mathWalkthrough(outDir: outDir, fixture: fixture, reusing: tv)
            return finish(outDir)
        }
        if extensionsOnly, let fixtures = extensionsFixtures { // (development: just the extension-syntax walkthrough)
            await syntaxExtensionsWalkthrough(outDir: outDir, fixtures: fixtures, reusing: tv)
            return finish(outDir)
        }
        check(NSApp.mainMenu?.items.contains { $0.title == "Format" } == true, "Format menu is installed")
        let viewMenu = NSApp.mainMenu?.items.first { $0.title == "View" }?.submenu
        check(viewMenu?.items.contains { $0.title.hasSuffix("Table of Contents") } == true, "View menu has the Table of Contents toggle")

        // 2. Hidden syntax + reveal on a live document.
        let coordinator = tv.coordinator!
        let boldRange = (tv.string as NSString).range(of: "**disappears**")
        check(boldRange.location != NSNotFound, "sample contains **disappears**")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        let storage = tv.textStorage!
        let hiddenFont = storage.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
        check((hiddenFont?.pointSize ?? 99) < 1, "markers hidden when caret is elsewhere")
        tv.setSelectedRange(NSRange(location: boldRange.location + 4, length: 0))
        let shownFont = storage.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
        check((shownFont?.pointSize ?? 0) > 8, "markers revealed when caret enters the pair")

        // 3. Real key events through the real menu bar: ⌘B, ⌘I, ⌘K, ⌘E, ⌘2 + undo.
        let probe = "SELFTESTWORD"
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        tv.insertText("\n\n\(probe) tail\n", replacementRange: tv.selectedRange())
        let word = (tv.string as NSString).range(of: probe)
        func press(_ chars: String, keyCode: UInt16, _ flags: NSEvent.ModifierFlags) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                     isARepeat: false, keyCode: keyCode)!
            _ = NSApp.mainMenu?.performKeyEquivalent(with: e)
        }
        press("f", keyCode: 3, .command)
        try? await Task.sleep(nanoseconds: 400_000_000)
        check(tv.enclosingScrollView?.isFindBarVisible == true, "⌘F opens the find bar")
        let hide = NSMenuItem()
        hide.tag = NSTextFinder.Action.hideFindInterface.rawValue
        tv.performTextFinderAction(hide)
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(tv.enclosingScrollView?.isFindBarVisible == false, "find bar closes again")
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(word)
        press("b", keyCode: 11, .command)
        check(tv.string.contains("**\(probe)**"), "⌘B wraps selection in **")
        press("b", keyCode: 11, .command)
        check(tv.string.contains(" \(probe) tail") || tv.string.contains("\n\(probe) tail"), "⌘B again unwraps")
        tv.setSelectedRange((tv.string as NSString).range(of: probe))
        press("i", keyCode: 34, .command)
        check(tv.string.contains("*\(probe)*"), "⌘I wraps selection in *")
        press("i", keyCode: 34, .command)
        tv.setSelectedRange((tv.string as NSString).range(of: probe))
        press("e", keyCode: 14, .command)
        check(tv.string.contains("`\(probe)`"), "⌘E wraps selection in backticks")
        press("e", keyCode: 14, .command)
        tv.setSelectedRange((tv.string as NSString).range(of: probe))
        press("2", keyCode: 19, .command)
        check(tv.string.contains("## \(probe)"), "⌘2 makes a level-2 heading")
        press("2", keyCode: 19, .command)
        check(!tv.string.contains("## \(probe)"), "⌘2 again removes the heading")
        tv.setSelectedRange((tv.string as NSString).range(of: probe))
        press("k", keyCode: 40, .command)
        check(tv.string.contains("[\(probe)](url)"), "⌘K inserts a link")
        tv.undoManager?.undo()
        check(!tv.string.contains("](url)"), "undo reverts the link")

        // 4. Typing + saving writes the file to disk.
        let marker = "Typed by the self-test."
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        tv.insertText(marker, replacementRange: tv.selectedRange())
        try? await Task.sleep(nanoseconds: 300_000_000)
        NSApp.sendAction(#selector(NSDocument.save(_:)), to: nil, from: nil)
        let saved = await waitUntil(timeout: 8) { ((try? String(contentsOf: work, encoding: .utf8)) ?? "").contains(marker) }
        check(saved, "typed text is saved to disk by the document system")

        // 4b. Another process changes the file on disk (a real second process, like an editor or `git checkout`): the open,
        // unedited document reloads by itself, keeps the caret, and is not marked as edited.
        do {
            let document = NSDocumentController.shared.document(for: work)
            let clean = await waitUntil(timeout: 10) { document?.isDocumentEdited == false }
            check(clean, "the saved document is not marked as edited before the outside change")
            let kept = tv.string
            let caret = NSRange(location: 3, length: 0)
            tv.setSelectedRange(caret)
            @discardableResult func otherProcess(_ script: String) -> Bool {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", script]
                do { try p.run(); p.waitUntilExit() } catch { return false }
                return p.terminationStatus == 0
            }
            check(otherProcess("printf '\\n\\nAdded by another process.\\n' >> '\(work.path)'"), "another process appends to the file")
            let seen = await waitUntil(timeout: 15) { tv.string.contains("Added by another process.") }
            check(seen, "a change made by another process appears without any action")
            check(tv.selectedRange() == caret, "…and the caret stays where it was", detail: "\(tv.selectedRange())")
            check(document?.isDocumentEdited == false, "…and the document is not marked as edited")
            // Editors that save atomically write a temporary file and rename it over the original.
            check(otherProcess("printf '# Replaced\\n\\nBy an atomic save.\\n' > '\(work.path).tmp' && mv '\(work.path).tmp' '\(work.path)'"), "another process replaces the file atomically")
            let replaced = await waitUntil(timeout: 15) { tv.string.hasPrefix("# Replaced") }
            check(replaced, "an atomic replace (temporary file + rename) is picked up too")
            // Put the sample back, through the file as well, for the steps below.
            let restore = work.appendingPathExtension("restore")
            try? kept.write(to: restore, atomically: true, encoding: .utf8)
            check(otherProcess("mv '\(restore.path)' '\(work.path)'"), "another process puts the original text back")
            let back = await waitUntil(timeout: 15) { tv.string == kept }
            check(back, "…and the editor follows it back", detail: "\(tv.string.count) vs \(kept.count) characters")
            check(document?.isDocumentEdited == false, "…still not marked as edited")
            tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        }

        // 5. Mermaid is drawn natively into a card (no web view: the card's canvas holds the renderer's drawing) and the source collapses.
        // (Through the overlay, not `tv.subviews`: a card far from the screen is out of the view hierarchy, 2026-11-27-perf-pass stage 5.)
        let diagram = await waitUntil(timeout: 30) { coordinator.overlay.diagramViews.contains { $0.drawing != nil } }
        check(diagram, "mermaid diagram drawn into a card")
        if let card = coordinator.overlay.diagramViews.first(where: { $0.drawing != nil }),
           let block = coordinator.analysis.previewBlocks.first(where: { if case .mermaid = $0.kind { return true } else { return false } }) {
            check(card.frame.height > 80 && card.frame.width > 200, "diagram card has a sensible frame", detail: "\(card.frame)")
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            try? await Task.sleep(nanoseconds: 600_000_000)
            let lm = tv.layoutManager!
            func lineRect(_ l: Int) -> NSRect {
                let loc = coordinator.analysis.lines[l].range.location
                return lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: loc), effectiveRange: nil)
            }
            let staleLast = lineRect(block.lastLine)
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(coordinator.analysis.lines[block.lastLine].range)))
            let first = lineRect(block.firstLine), last = lineRect(block.lastLine)
            let gap = card.frame.minY - (last.maxY + tv.textContainerOrigin.y)
            let tableLast = coordinator.analysis.tables.first(where: \.isGrid).map { $0.lastLine }
            let spacing = tableLast.flatMap { l -> CGFloat? in
                (storage.attribute(.paragraphStyle, at: coordinator.analysis.lines[l].range.location, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing
            }
            report.append("DIAG gap before/after ensureLayout: last.y \(staleLast.minY) → \(last.minY); table spacing \(spacing ?? -1) vs grid \(coordinator.tableOverlay.grids.first?.totalHeight ?? -1) frame \(String(describing: coordinator.tableOverlay.grids.first?.frame))")
            report.append("DIAG mermaid lines \(block.firstLine)…\(block.lastLine): first y=\(first.minY) h=\(first.height), last y=\(last.minY) h=\(last.height), card y=\(card.frame.minY) h=\(card.frame.height), reserved=\(coordinator.overlay.reservedHeights[block.firstLine] ?? 0)")
            check(first.height < 2 && last.height < 2, "collapsed Mermaid source takes no vertical space", detail: "heights \(first.height)/\(last.height)")
            check(gap >= 0 && gap < 12, "diagram card sits directly under its collapsed source", detail: "gap \(gap)")
        }

        // 5b. Tables are an editable grid: real key events, the right-click menu and undo.
        let tables = coordinator.tableOverlay!
        let gridShown = await waitUntil(timeout: 10) { !tables.grids.isEmpty && tables.grids[0].tableSize.width > 0 }
        check(gridShown, "table is shown as an editable grid")
        if gridShown {
            let grid = tables.grids[0]
            func sendKey(_ chars: String, keyCode: UInt16, _ flags: NSEvent.ModifierFlags = []) {
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                         isARepeat: false, keyCode: keyCode)!
                NSApp.sendEvent(e)
            }
            tv.scrollToVisible(grid.frame.insetBy(dx: 0, dy: -120))
            try? await Task.sleep(nanoseconds: 300_000_000)
            let rows = grid.model.rowCount, cols = grid.model.columnCount
            check(rows >= 3 && cols == 2, "grid has the Welcome table's shape", detail: "\(rows)×\(cols)")
            check(grid.frame.height > 100 && grid.frame.width > 300, "grid has a sensible frame", detail: "\(grid.frame)")
            grid.focus(TableCellPosition(row: 1, column: 0), atEnd: true)
            check(window.firstResponder is TableCellView, "clicking into a cell gives it the keyboard")
            sendKey("\t", keyCode: 48)
            check(grid.focusedPosition == TableCellPosition(row: 1, column: 1), "Tab jumps to the next cell", detail: "\(String(describing: grid.focusedPosition))")
            sendKey("\u{19}", keyCode: 48, [.shift])
            check(grid.focusedPosition == TableCellPosition(row: 1, column: 0), "⇧Tab jumps back", detail: "\(String(describing: grid.focusedPosition))")
            grid.focus(TableCellPosition(row: rows - 1, column: cols - 1), atEnd: true)
            sendKey("\t", keyCode: 48)
            check(grid.model.rowCount == rows + 1, "Tab in the last cell adds a row", detail: "\(grid.model.rowCount) rows")
            check(grid.focusedPosition == TableCellPosition(row: rows, column: 0), "focus lands in the new row", detail: "\(String(describing: grid.focusedPosition))")
            sendKey("Q", keyCode: 12, [.shift])
            sendKey("z", keyCode: 6)
            check(tv.string.contains("| Qz"), "typing in the new cell writes Markdown into the document")
            check(grid.model.cell(rows, 0) == "Qz", "model follows what was typed", detail: grid.model.cell(rows, 0))
            let menu = grid.makeMenu(at: TableCellPosition(row: 1, column: 0), includeEditing: true)
            let titles = menu.items.map(\.title).filter { !$0.isEmpty }
            report.append("DIAG table menu: " + titles.joined(separator: " | "))
            check(titles.contains("Insert Row Below") && titles.contains("Delete Column") && titles.contains("Column Alignment"), "right-click menu has the table actions")
            if let item = menu.items.first(where: { $0.title == "Insert Column Right" }), let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
                check(grid.model.columnCount == cols + 1, "menu: Insert Column Right adds a column", detail: "\(grid.model.columnCount) columns")
            } else {
                check(false, "menu has Insert Column Right")
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            for _ in 0..<3 { window.undoManager?.undo(); try? await Task.sleep(nanoseconds: 60_000_000) }
            check(grid.model.rowCount == rows && grid.model.columnCount == cols, "undo walks the table back", detail: "\(grid.model.rowCount)×\(grid.model.columnCount)")
            window.makeFirstResponder(tv)
        }

        // 5c. Table of contents sidebar: toggled from the menu bar, lists the headings, a click scrolls the editor.
        if let scroll = tv.enclosingScrollView, let toc = coordinator.toc {
            let defaults = UserDefaults.standard
            let wide = tv.frame.width
            check(!defaults.bool(forKey: Prefs.showTOC), "table of contents sidebar starts hidden")
            press("o", keyCode: 31, [.command, .control])
            // The sidebar floats over the window (macOS 26): the scroll view keeps its frame and insets its content.
            let shown = await waitUntil(timeout: 10) { tv.frame.width < wide - 150 }
            check(defaults.bool(forKey: Prefs.showTOC), "⌃⌘O turns the sidebar on")
            check(shown, "the editor column narrows to make room for the sidebar", detail: "\(wide) → \(tv.frame.width)")
            let expected = coordinator.analysis.headings.map(\.plainTitle)
            let listed = await waitUntil(timeout: 10) { toc.rows.map(\.title) == expected }
            check(listed && expected.count >= 5, "sidebar lists every heading", detail: toc.rows.map(\.title).joined(separator: " | "))
            check(toc.rows.contains { $0.depth >= 2 }, "headings are nested by level", detail: toc.rows.map { String($0.depth) }.joined())
            if let target = toc.rows.last(where: { $0.depth == 1 }) {
                tv.scrollToBeginningOfDocument(nil)
                try? await Task.sleep(nanoseconds: 400_000_000)
                let before = scroll.contentView.bounds.origin.y
                toc.select(target.id)
                let heading = coordinator.analysis.headings[target.id]
                let lm = tv.layoutManager!
                func headingTop() -> CGFloat {
                    lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: heading.range.location), effectiveRange: nil).minY + tv.textContainerOrigin.y
                }
                let arrived = await waitUntil(timeout: 8) { scroll.contentView.bounds.origin.y > before + 100 }
                try? await Task.sleep(nanoseconds: 700_000_000)
                let visible = tv.visibleRect
                check(arrived, "clicking '\(target.title)' scrolls the editor", detail: "\(before) → \(scroll.contentView.bounds.origin.y)")
                check(headingTop() >= visible.minY && headingTop() <= visible.maxY, "the clicked heading is in view", detail: "y \(headingTop()) in \(visible)")
                check(tv.selectedRange() == NSRange(location: NSMaxRange(heading.range), length: 0), "the caret moves to the heading")
                check(window.firstResponder === tv, "the editor keeps the keyboard after a click in the sidebar")
                let active = await waitUntil(timeout: 5) { toc.activeID == target.id }
                check(active, "the clicked heading is highlighted in the sidebar")
            } else {
                check(false, "sample has a level-2 heading to click")
            }
            press("o", keyCode: 31, [.command, .control])
            let hidden = await waitUntil(timeout: 10) { abs(tv.frame.width - wide) < 2 }
            check(!defaults.bool(forKey: Prefs.showTOC) && hidden, "⌃⌘O turns the sidebar off again", detail: "\(tv.frame.width)")
            tv.scrollToBeginningOfDocument(nil)
        } else {
            check(false, "editor feeds a table-of-contents model")
        }

        // 6. Themes: light/dark follow the preference and palettes change.
        var shots: [String] = []
        for theme in [ThemeChoice.light, .dark] {
            UserDefaults.standard.set(theme.rawValue, forKey: Prefs.theme)
            ThemeChoice.applyCurrent()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            check(isDark == (theme == .dark), "theme \(theme.rawValue) applies to the app")
            check(coordinator.styler.palette == Palette.palette(for: theme == .dark ? .dark : .light), "editor palette follows \(theme.rawValue)")
            tv.setSelectedRange(NSRange(location: caretOffset(in: tv, after: "comes back", plus: 3), length: 0))
            try? await Task.sleep(nanoseconds: 800_000_000)
            tv.scrollToBeginningOfDocument(nil)
            try? await Task.sleep(nanoseconds: 600_000_000)
            let file = outDir.appendingPathComponent("window-\(theme.rawValue).png")
            let ok = capture(window: window, to: file)
            shots.append(file.lastPathComponent)
            check(ok, "screenshot of real window (\(theme.rawValue))", detail: ok ? "" : "screencapture unavailable; see in-process snapshots")
            // The theme change redraws the card from the renderer's cache or its thread; wait for the canvas, not for a web view.
            _ = await waitUntil(timeout: 10) { coordinator.overlay.diagramViews.contains { $0.drawing != nil } }
            if let card = coordinator.overlay.diagramViews.first(where: { $0.drawing != nil }) {
                tv.scrollToVisible(card.frame.insetBy(dx: 0, dy: -150))
                try? await Task.sleep(nanoseconds: 900_000_000)
                _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-diagram.png"))
            }
            if let grid = coordinator.tableOverlay.grids.first {
                tv.scrollToVisible(grid.frame.insetBy(dx: 0, dy: -160))
                grid.focus(TableCellPosition(row: 2, column: 1), atEnd: true)
                grid.simulateHover(row: 2, column: 1)
                try? await Task.sleep(nanoseconds: 700_000_000)
                _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-table.png"))
                grid.simulateHover(row: nil, column: nil)
                window.makeFirstResponder(tv)
            }
            // The sidebar next to the editor, with the section holding the caret highlighted.
            UserDefaults.standard.set(true, forKey: Prefs.showTOC)
            tv.setSelectedRange(NSRange(location: caretOffset(in: tv, after: "Lists that keep up", plus: 3), length: 0))
            tv.scrollToBeginningOfDocument(nil)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let tocShot = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-toc.png"))
            check(tocShot, "screenshot with the table of contents open (\(theme.rawValue))", detail: tocShot ? "" : "screencapture unavailable")
            UserDefaults.standard.set(false, forKey: Prefs.showTOC)
            try? await Task.sleep(nanoseconds: 500_000_000)
        }

        // 6b. Editing helpers: the third backtick at the start of a line closes the fence; undo takes it back in one step.
        do {
            let before = tv.string
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
            tv.insertText("\n\n", replacementRange: NSRange(location: NSNotFound, length: 0))
            for _ in 0..<3 { tv.insertText("`", replacementRange: NSRange(location: NSNotFound, length: 0)) }
            check(tv.string.hasSuffix("```\n\n```"), "typing the third backtick adds the closing fence", detail: String(tv.string.suffix(24)))
            let opening = NSRange(location: tv.string.utf16.count - 8, length: 0)
            check(tv.selectedRange().location == opening.location + 3, "caret waits after the opening fence", detail: "\(tv.selectedRange())")
            tv.undoManager?.undo()
            check(!tv.string.hasSuffix("```\n\n```"), "undo removes the auto-closed fence", detail: String(tv.string.suffix(24)))
            // Put the document back exactly as it was for the screenshots below.
            while tv.string != before, tv.undoManager?.canUndo == true, tv.string.utf16.count > before.utf16.count { tv.undoManager?.undo() }
        }

        // 6c. Selection stays visible on top of code cards and inline code pills.
        for theme in [ThemeChoice.light, .dark] {
            UserDefaults.standard.set(theme.rawValue, forKey: Prefs.theme)
            ThemeChoice.applyCurrent()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let code = (tv.string as NSString).range(of: "Hello")
            let inline = (tv.string as NSString).range(of: "inline code")
            check(code.location != NSNotFound && inline.location != NSNotFound, "sample has a code block and inline code to select")
            guard code.location != NSNotFound, inline.location != NSNotFound else { continue }
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: code.location, length: code.length + 12))
            tv.scrollRangeToVisible(code)
            try? await Task.sleep(nanoseconds: 700_000_000)
            _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-code-selection.png"))
            tv.setSelectedRange(inline)
            tv.scrollRangeToVisible(inline)
            try? await Task.sleep(nanoseconds: 700_000_000)
            _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-inline-selection.png"))
        }
        tv.setSelectedRange(NSRange(location: 0, length: 0))

        // 6d. Task checkboxes: a drawn rounded square instead of `- [ ] `; a real mouse click ticks it and leaves the caret alone.
        for theme in [ThemeChoice.light, .dark] {
            UserDefaults.standard.set(theme.rawValue, forKey: Prefs.theme)
            ThemeChoice.applyCurrent()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let open = (tv.string as NSString).range(of: "- [ ] Try ticking this one")
            check(open.location != NSNotFound, "sample has an unticked task (\(theme.rawValue))")
            guard open.location != NSNotFound, let layout = tv.layoutManager as? DWLayoutManager else { continue }
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            tv.scrollRangeToVisible(open)
            try? await Task.sleep(nanoseconds: 800_000_000)
            check(tv.textStorage?.attribute(.dwCheckbox, at: open.location, effectiveRange: nil) != nil, "task shows a checkbox while the caret is elsewhere (\(theme.rawValue))")
            _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-tasks.png"))
            guard var box = layout.checkboxRect(forCharacterAt: open.location) else { check(false, "checkbox has a rect"); continue }
            box.origin.x += tv.textContainerOrigin.x; box.origin.y += tv.textContainerOrigin.y
            let target = NSPoint(x: box.midX, y: box.midY)
            guard tv.taskBox(at: target) != nil else { check(false, "the checkbox is a click target (\(theme.rawValue))"); continue }
            func click() {
                let p = tv.convert(target, to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(e) }
                }
            }
            click()
            try? await Task.sleep(nanoseconds: 600_000_000)
            check(tv.string.contains("- [x] Try ticking this one"), "clicking the checkbox ticks it (\(theme.rawValue))")
            check(tv.selectedRange() == NSRange(location: 0, length: 0), "…without moving the caret (\(theme.rawValue))", detail: "\(tv.selectedRange())")
            _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-tasks-ticked.png"))
            click()
            try? await Task.sleep(nanoseconds: 500_000_000)
            check(tv.string.contains("- [ ] Try ticking this one"), "a second click unticks it again (\(theme.rawValue))")

            // Return after a task: the fresh, still empty item gets its own checkbox on its own full-height line (it used to
            // collapse to a sliver and draw its box over the one above).
            let lineEnd = NSMaxRange(open)
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: lineEnd, length: 0))
            tv.insertNewline(nil)
            try? await Task.sleep(nanoseconds: 700_000_000)
            let fresh = lineEnd + 1
            check(tv.string.utf16.count > fresh && tv.textStorage?.attribute(.dwCheckbox, at: fresh, effectiveRange: nil) != nil, "Return after a task starts a new checkbox item (\(theme.rawValue))")
            if let newBox = layout.checkboxRect(forCharacterAt: fresh), let oldBox = layout.checkboxRect(forCharacterAt: open.location) {
                let frag = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: fresh), effectiveRange: nil)
                let used = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: fresh), effectiveRange: nil).height
                let oldUsed = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: open.location), effectiveRange: nil).height
                check(abs(used - oldUsed) < 1.5, "the empty item's line is as tall as a normal one (\(theme.rawValue))", detail: "\(used) vs \(oldUsed)")
                check(newBox.minY >= frag.minY - 0.5 && newBox.maxY <= frag.maxY + 0.5, "its checkbox stays inside its own line (\(theme.rawValue))", detail: "box \(newBox) line \(frag)")
                check(newBox.minY >= oldBox.maxY - 0.5, "…and does not overlap the checkbox above (\(theme.rawValue))", detail: "\(newBox) vs \(oldBox)")
            } else {
                check(false, "the new item has a checkbox rect (\(theme.rawValue))")
            }
            _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-task-new.png"))
            tv.insertText("another", replacementRange: NSRange(location: NSNotFound, length: 0))
            try? await Task.sleep(nanoseconds: 500_000_000)
            _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-task-typed.png"))
            // Take the added line out again so later steps see the sample as it was.
            let added = NSRange(location: lineEnd, length: "\n- [ ] another".utf16.count)
            if NSMaxRange(added) <= tv.string.utf16.count, (tv.string as NSString).substring(with: added) == "\n- [ ] another" {
                tv.insertText("", replacementRange: added)
            } else {
                check(false, "the added task line is where expected (\(theme.rawValue))", detail: "\(tv.string.suffix(40))")
            }
            tv.setSelectedRange(NSRange(location: 0, length: 0))
        }
        tv.setSelectedRange(NSRange(location: 0, length: 0))

        // 6e. Source view: ⌘/ (through the real menu bar) shows the raw Markdown — one plain monospaced style, nothing hidden, no
        // table grids, diagram cards or checkboxes — and ⌘/ again brings the formatted editor back.
        check(viewMenu?.items.contains { $0.title.hasSuffix("Markdown Source") } == true, "View menu has the Markdown Source toggle")
        for theme in [ThemeChoice.light, .dark] {
            UserDefaults.standard.set(theme.rawValue, forKey: Prefs.theme)
            ThemeChoice.applyCurrent()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let text = tv.string
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            tv.scrollToBeginningOfDocument(nil)
            check(!coordinator.sourceMode, "the formatted editor is showing before the switch (\(theme.rawValue))")
            press("/", keyCode: 44, .command)
            let switched = await waitUntil(timeout: 3) { coordinator.sourceMode }
            check(switched, "⌘/ switches to the source view (\(theme.rawValue))")
            if !switched { coordinator.setSourceMode(true) }          // carry on checking the rest either way
            try? await Task.sleep(nanoseconds: 900_000_000)
            check(tv.string == text, "the text is unchanged in the source view (\(theme.rawValue))")
            var runs = 0
            var mono = true
            tv.textStorage?.enumerateAttributes(in: NSRange(location: 0, length: tv.string.utf16.count), options: []) { attrs, _, _ in
                runs += 1
                mono = mono && ((attrs[.font] as? NSFont)?.isFixedPitch ?? false)
            }
            check(runs == 1 && mono, "the source view is one plain monospaced style (\(theme.rawValue))", detail: "\(runs) runs, mono \(mono)")
            check(coordinator.tableOverlay.grids.isEmpty && !tv.subviews.contains { $0 is TableGridView }, "no table grids in the source view (\(theme.rawValue))")
            check(coordinator.overlay.diagramViews.isEmpty && !tv.subviews.contains { $0 is DiagramView }, "no diagram or image cards in the source view (\(theme.rawValue))")
            _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-source.png"))
            tv.scrollRangeToVisible((tv.string as NSString).range(of: "| Shortcut"))
            try? await Task.sleep(nanoseconds: 500_000_000)
            _ = capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-source-table.png"))
            press("/", keyCode: 44, .command)
            let back = await waitUntil(timeout: 3) { !coordinator.sourceMode }
            check(back, "⌘/ again returns to the formatted editor (\(theme.rawValue))")
            if !back { coordinator.setSourceMode(false) }
            let regrid = await waitUntil(timeout: 10) { !coordinator.tableOverlay.grids.isEmpty }
            check(regrid && tv.string == text, "the table grid is back and the text is unchanged (\(theme.rawValue))")
        }
        tv.setSelectedRange(NSRange(location: 0, length: 0))

        // 6f. Window ▸ Keep on Top floats the window above others (a real menu action); choosing it again puts it back.
        do {
            func keepOnTopItem() -> (NSMenu, NSMenuItem)? {
                guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == "Window" })?.submenu,
                      let item = menu.items.first(where: { $0.title == "Keep on Top" }) else { return nil }
                return (menu, item)
            }
            check(keepOnTopItem() != nil, "Window menu has Keep on Top")
            tv.window?.makeKeyAndOrderFront(nil)
            tv.window?.makeFirstResponder(tv)
            try? await Task.sleep(nanoseconds: 400_000_000)
            check(window.level == .normal, "the window starts at the normal level")
            if let (menu, item) = keepOnTopItem() {
                check(item.isEnabled, "Keep on Top is enabled while an editor window is frontmost")
                menu.performActionForItem(at: menu.index(of: item))
            }
            let up = await waitUntil(timeout: 3) { window.level == .floating }
            check(up, "Keep on Top floats the window above others")
            if let (menu, item) = keepOnTopItem() { menu.performActionForItem(at: menu.index(of: item)) }
            let down = await waitUntil(timeout: 3) { window.level == .normal }
            check(down, "choosing it again puts the window back")
            window.level = .normal                                   // whatever happened, later steps expect a normal window
        }

        // 6g. Colour themes: every built-in theme is chosen through the preferences (as Settings does), shows in the real window,
        // and is screenshotted; the Settings window with its pickers and previews is captured too.
        do {
            let defaults = UserDefaults.standard
            for definition in ThemeCatalog.builtIn {
                let dark = definition.appearance == .dark
                defaults.set(dark ? ThemeChoice.dark.rawValue : ThemeChoice.light.rawValue, forKey: Prefs.theme)
                defaults.set(definition.id, forKey: dark ? Prefs.darkTheme : Prefs.lightTheme)
                ThemeChoice.applyCurrent()
                let applied = await waitUntil(timeout: 5) { coordinator.styler.palette == definition.palette }
                check(applied, "theme \(definition.id) reaches the editor")
                try? await Task.sleep(nanoseconds: 700_000_000)
                check(tv.backgroundColor == definition.palette.background.nsColor, "theme \(definition.id) colours the page")
                tv.setSelectedRange(NSRange(location: caretOffset(in: tv, after: "comes back", plus: 3), length: 0))
                tv.scrollToBeginningOfDocument(nil)
                try? await Task.sleep(nanoseconds: 700_000_000)
                _ = capture(window: window, to: outDir.appendingPathComponent("window-theme-\(definition.id).png"))
            }
            // The Settings window: opened with ⌘, and every tab captured; each must fit a small screen.
            defaults.set(ThemeCatalog.defaultLightID, forKey: Prefs.lightTheme)
            defaults.set(ThemeCatalog.defaultDarkID, forKey: Prefs.darkTheme)
            defaults.set(ThemeChoice.light.rawValue, forKey: Prefs.theme)
            defaults.set(SettingsTab.appearance.rawValue, forKey: Prefs.settingsTab)
            ThemeChoice.applyCurrent()
            try? await Task.sleep(nanoseconds: 600_000_000)
            press(",", keyCode: 43, .command)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let tabTitles = SettingsTab.allCases.map(\.title)
            let settingsWindow = NSApp.windows.first { $0 !== window && $0.isVisible && (tabTitles.contains($0.title) || $0.title.localizedCaseInsensitiveContains("settings")) }
            check(settingsWindow != nil, "⌘, opens the Settings window", detail: "windows: \(NSApp.windows.map(\.title))")
            if let settingsWindow {
                for tab in SettingsTab.allCases {
                    defaults.set(tab.rawValue, forKey: Prefs.settingsTab)
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    check(settingsWindow.frame.height < 620, "the \(tab.title) settings tab fits a small screen", detail: "\(Int(settingsWindow.frame.height)) pt tall, title “\(settingsWindow.title)”")
                    _ = capture(window: settingsWindow, to: outDir.appendingPathComponent("window-settings-\(tab.rawValue).png"))
                }
                // With imported themes (long names included) the list spans the whole pane and "Remove" sits at its right edge.
                let names = ["Catppuccin Frappé", "Tokyo Night Storm", "Solarized Dark Extended Contrast Edition (Experimental)", "Gruvbox Material Hard Light",
                             "Ayu Mirage Bordered With A Very Long Name Indeed", "Rosé Pine Moon"]
                var imported: [String] = []
                for (i, name) in names.enumerated() {
                    let file = outDir.appendingPathComponent("list-theme-\(i).json")
                    let page = i % 2 == 0 ? "#fbf9f4" : "#141a22"
                    try? "{\"name\": \"\(name)\", \"type\": \"\(i % 2 == 0 ? "light" : "dark")\", \"colors\": {\"editor.background\": \"\(page)\"}}".write(to: file, atomically: true, encoding: .utf8)
                    if let result = try? ThemeStore.shared.importTheme(from: file) { imported.append(result.theme.id) }
                }
                check(imported.count == names.count, "six themes with long names are imported for the list screenshot", detail: "\(imported.count)")
                defaults.set(SettingsTab.appearance.rawValue, forKey: Prefs.settingsTab)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let listShot = outDir.appendingPathComponent("window-settings-appearance-themes.png")
                check(capture(window: settingsWindow, to: listShot), "the Appearance tab with imported themes is captured")
                check(settingsWindow.frame.height < 700, "…and still fits a small screen with imported themes", detail: "\(Int(settingsWindow.frame.height)) pt tall")
                if let rep = pixels(of: listShot) {
                    let right = saturatedPixels(rep, x: 0.78...0.97, y: 0.66...0.99)
                    let middle = saturatedPixels(rep, x: 0.40...0.70, y: 0.66...0.99)
                    check(right >= 20, "the Remove links sit at the right edge of the imported list", detail: "\(right) coloured pixels there")
                    check(middle == 0, "…and nothing sits half way across it", detail: "\(middle) coloured pixels there")
                } else {
                    check(false, "the imported-themes screenshot can be read")
                }
                for id in imported { ThemeStore.shared.remove(id: id) }
                check(ThemeStore.shared.library.imported.isEmpty, "the list-screenshot themes are removed again")
                defaults.set(SettingsTab.appearance.rawValue, forKey: Prefs.settingsTab)
                settingsWindow.close()
            }
            window.makeKeyAndOrderFront(nil)
        }

        // 6h. A VS Code theme file (JSON with comments) is imported, offered for its appearance, used by the real window, and removed.
        do {
            let defaults = UserDefaults.standard
            let file = outDir.appendingPathComponent("Midnight Orchid.json")
            let json = """
            {
              // A made-up VS Code theme with comments and trailing commas, as theme authors write them
              "name": "Midnight Orchid",
              "type": "dark",
              "colors": {
                "editor.background": "#14101f", "editor.foreground": "#e6e0f5", "textLink.foreground": "#9db4ff",
                "editor.selectionBackground": "#5b3f9a80", "textCodeBlock.background": "#1b1630", "textBlockQuote.border": "#6a4fb0",
                "editor.findMatchHighlightBackground": "#d29bff40", "editorGroup.border": "#2a2342",
              },
              "tokenColors": [ { "scope": ["markup.heading"], "settings": { "foreground": "#d29bff", "fontStyle": "bold" } }, ],
            }
            """
            try? json.write(to: file, atomically: true, encoding: .utf8)
            do {
                let imported = try ThemeStore.shared.importTheme(from: file)
                check(imported.theme.appearance == .dark && imported.theme.name == "Midnight Orchid", "a VS Code theme file is converted", detail: "\(imported.theme.id) \(imported.warnings)")
                check(ThemeStore.shared.library.themes(for: .dark).contains { $0.id == imported.theme.id }, "…and offered in the dark theme picker")
                check(!ThemeStore.shared.library.themes(for: .light).contains { $0.id == imported.theme.id }, "…and not in the light one")
                defaults.set(ThemeChoice.dark.rawValue, forKey: Prefs.theme)
                defaults.set(imported.theme.id, forKey: Prefs.darkTheme)
                ThemeChoice.applyCurrent()
                let applied = await waitUntil(timeout: 5) { coordinator.styler.palette == imported.theme.palette }
                check(applied, "the imported theme reaches the editor")
                tv.setSelectedRange(NSRange(location: caretOffset(in: tv, after: "comes back", plus: 3), length: 0))
                tv.scrollToBeginningOfDocument(nil)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                _ = capture(window: window, to: outDir.appendingPathComponent("window-theme-imported.png"))
                ThemeStore.shared.remove(id: imported.theme.id)
                defaults.set(ThemeCatalog.defaultDarkID, forKey: Prefs.darkTheme)
                let back = await waitUntil(timeout: 5) { coordinator.styler.palette == Palette.palette(for: .dark) }
                check(back, "removing it puts the Downwrite theme back")
                check(ThemeStore.shared.library.imported.isEmpty, "…and nothing is left in the library")
            } catch {
                check(false, "importing a VS Code theme file", detail: "\(error)")
            }
            defaults.set(ThemeCatalog.defaultLightID, forKey: Prefs.lightTheme)
            defaults.set(ThemeCatalog.defaultDarkID, forKey: Prefs.darkTheme)
            defaults.set(ThemeChoice.light.rawValue, forKey: Prefs.theme)
            ThemeChoice.applyCurrent()
            try? await Task.sleep(nanoseconds: 600_000_000)
        }

        // 6i. Text scrolled "up" must stop at the toolbar, not show through it: the scroll view starts below the toolbar, and the
        // toolbar strip looks the same whatever the text underneath is doing.
        do {
            let defaults = UserDefaults.standard
            defaults.set(ThemeChoice.light.rawValue, forKey: Prefs.theme)
            ThemeChoice.applyCurrent()
            let scroll = tv.enclosingScrollView
            let content = window.contentLayoutRect
            if let scroll {
                let top = scroll.convert(scroll.bounds, to: nil).maxY
                check(top <= content.maxY + 0.5, "the text view starts below the toolbar", detail: "scroll top \(Int(top)) vs content top \(Int(content.maxY))")
                check(scroll.contentView.contentInsets.top == 0, "…so there is no inset to scroll text under it", detail: "\(scroll.contentView.contentInsets.top)")
            } else {
                check(false, "the text view is in a scroll view")
            }
            // Plenty of text, so something is always behind the toolbar when scrolled.
            let end = NSRange(location: tv.string.utf16.count, length: 0)
            tv.setSelectedRange(end)
            tv.insertText("\n\n" + (1...120).map { "Line \($0) of filler text that is long enough to put dark ink right where the toolbar is." }.joined(separator: "\n\n"), replacementRange: end)
            tv.scrollToBeginningOfDocument(nil)
            try? await Task.sleep(nanoseconds: 900_000_000)
            let before = outDir.appendingPathComponent("window-toolbar-top.png")
            let after = outDir.appendingPathComponent("window-toolbar-scrolled.png")
            _ = capture(window: window, to: before)
            if let scroll {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: 1500))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            try? await Task.sleep(nanoseconds: 900_000_000)
            _ = capture(window: window, to: after)
            let thickness = max(0, (window.contentView?.bounds.maxY ?? 0) - content.maxY)
            if let a = pixels(of: before), let b = pixels(of: after), thickness > 10 {
                let strip = max(4, thickness - 3) / window.frame.height
                let different = differingPixels(a, b, x: 0.30...0.82, y: 0.0...Double(strip))   // between the title and the toolbar buttons
                check(different < 25, "the toolbar strip is the same with the text scrolled up behind it", detail: "\(different) pixels differ in the top \(Int(thickness)) pt")
            } else {
                check(false, "the toolbar screenshots can be compared", detail: "toolbar \(Int(thickness)) pt")
            }
            tv.scrollToBeginningOfDocument(nil)
        }

        // 7. Back to system theme leaves the app following macOS.
        UserDefaults.standard.set(ThemeChoice.system.rawValue, forKey: Prefs.theme)
        ThemeChoice.applyCurrent()
        check(NSApp.appearance == nil, "system theme clears the appearance override")

        // 7b. Print and export, end to end (SelfTestExport.swift). It runs in this run's first window (the one SwiftUI resolves the File menu's
        // focused-object items against) and before step 8, which replaces the document.
        if let fixture = exportFixture { await exportWalkthrough(outDir: outDir, fixture: fixture, reusing: tv) }

        // 8. Regression (runs last because it replaces the document): with a wide table (the README's keyboard shortcuts) the grid must stay lined up with the text
        // and keep the right reserved height while the sidebar opens and closes, however fast.
        if let extra = extraFile, let readme = try? String(contentsOf: extra, encoding: .utf8), let tables = coordinator.tableOverlay {
            // The README's pictures are found relative to the document's folder: put the folders it refers to next to the working copy.
            let readmeFolder = extra.deletingLastPathComponent()
            var links: [URL] = []
            for name in ["docs", "Packaging"] {
                let link = outDir.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: link)
                if (try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: readmeFolder.appendingPathComponent(name))) != nil { links.append(link) }
            }
            defer { links.forEach { try? FileManager.default.removeItem(at: $0) } }
            let whole = NSRange(location: 0, length: tv.string.utf16.count)
            tv.setSelectedRange(whole)
            tv.insertText(readme, replacementRange: whole)
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            let defaults = UserDefaults.standard
            defaults.set(false, forKey: Prefs.showTOC)
            let ready = await waitUntil(timeout: 20) { !tables.grids.isEmpty && tables.grids.allSatisfy { $0.tableSize.width > 0 } }
            check(ready, "README tables become grids", detail: "\(tables.grids.count) grids")
            func settled() async -> [String] {
                var found: [String] = []
                _ = await waitUntil(timeout: 6) { found = tables.layoutProblems(); return found.isEmpty }
                return found
            }
            func geometry(_ label: String) {
                report.append("DIAG README \(label): text view \(Int(tv.frame.width)) pt, inset \(tv.textContainerInset.width), grid frames \(tables.grids.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))×\(Int($0.frame.height))" })")
            }
            let wide = tv.frame.width
            var problems = await settled()
            geometry("start")
            check(problems.isEmpty, "README tables are lined up with the text at the start", detail: problems.joined(separator: "; "))
            // The centred `<p align="center"><img …></p>` rows (consecutive rows with no blank line between them are one HTML block) are HTML cards with their pictures, directly under their (collapsed) source.
            let htmlBlocks = coordinator.analysis.previewBlocks.filter { if case .html = $0.kind { return true } else { return false } }
            check(htmlBlocks.count >= 2, "README HTML blocks become cards", detail: "\(htmlBlocks.count) blocks")
            let htmlReady = await waitUntil(timeout: 40) { htmlBlocks.allSatisfy { (coordinator.overlay.reservedHeights[$0.firstLine] ?? 0) > 100 } }
            check(htmlReady, "README HTML cards render their pictures", detail: "\(htmlBlocks.map { Int(coordinator.overlay.reservedHeights[$0.firstLine] ?? 0) })")
            check(tv.subviews.compactMap { $0 as? DiagramView }.filter(\.isHTML).count == htmlBlocks.count, "one HTML card per README HTML block")
            var htmlProblems: [String] = []
            _ = await waitUntil(timeout: 8) { htmlProblems = coordinator.overlay.layoutProblems(analysis: coordinator.analysis); return htmlProblems.isEmpty }
            check(htmlProblems.isEmpty, "README HTML cards sit directly under their text", detail: htmlProblems.joined(separator: "; "))
            tv.setSelectedRange(NSRange(location: caretOffset(in: tv, after: "A quiet, native Markdown editor", plus: 3), length: 0))   // (clear of the first block, whose source shows while the caret is in it)
            tv.scrollToBeginningOfDocument(nil)
            try? await Task.sleep(nanoseconds: 900_000_000)
            _ = capture(window: window, to: outDir.appendingPathComponent("window-readme-html.png"))
            tv.setSelectedRange(NSRange(location: 0, length: 0))

            if let grid = tables.grids.first { tv.scrollToVisible(grid.frame.insetBy(dx: 0, dy: -60)) }

            press("o", keyCode: 31, [.command, .control])
            _ = await waitUntil(timeout: 10) { tv.frame.width < wide - 150 }
            problems = await settled()
            geometry("sidebar open")
            check(problems.isEmpty, "README tables stay lined up with the sidebar open", detail: problems.joined(separator: "; "))
            if let grid = tables.grids.first { tv.scrollToVisible(grid.frame.insetBy(dx: 0, dy: -60)) }
            try? await Task.sleep(nanoseconds: 700_000_000)
            _ = capture(window: window, to: outDir.appendingPathComponent("window-readme-toc-open.png"))

            press("o", keyCode: 31, [.command, .control])
            _ = await waitUntil(timeout: 10) { abs(tv.frame.width - wide) < 2 }
            problems = await settled()
            geometry("sidebar closed again")
            check(problems.isEmpty, "README tables are lined up again after the sidebar closes", detail: problems.joined(separator: "; "))
            if let grid = tables.grids.first { tv.scrollToVisible(grid.frame.insetBy(dx: 0, dy: -60)) }
            try? await Task.sleep(nanoseconds: 700_000_000)
            _ = capture(window: window, to: outDir.appendingPathComponent("window-readme-toc-closed.png"))

            for _ in 0..<4 {
                press("o", keyCode: 31, [.command, .control]); try? await Task.sleep(nanoseconds: 150_000_000)
                press("o", keyCode: 31, [.command, .control]); try? await Task.sleep(nanoseconds: 150_000_000)
            }
            _ = await waitUntil(timeout: 10) { abs(tv.frame.width - wide) < 2 }
            problems = await settled()
            geometry("after rapid toggling")
            check(problems.isEmpty, "README tables are lined up after rapid sidebar toggling", detail: problems.joined(separator: "; "))

            defaults.set(false, forKey: Prefs.showTOC)
        }

        // 8b. The copy control on code cards, end to end: hover, a real click, the clipboard, the tick, Edit ▸ Copy Code Block (SelfTestCodeCopy.swift).
        // It reloads this run's first window with a document of its own, so it runs before the folding walkthrough, which does the same.
        await codeCopyWalkthrough(outDir: outDir, reusing: tv)

        // 8c. Callouts, end to end: the shared corpus classified and drawn, the caret on a marker line, the announcement, a fold, the source
        // view, screenshots (SelfTestCallout.swift). It reloads this run's first window with the corpus, so it also runs before the folding walkthrough.
        if let fixture = calloutFixture { await calloutWalkthrough(outDir: outDir, fixture: fixture, reusing: tv) }

        // 8c2. LaTeX math, end to end: the font inside the bundle, a formula's ink in the window, reveal and hide, the error underline and
        // tooltip, the cards, a fold, the source view, Export as HTML, screenshots (SelfTestMath.swift). It reloads this run's first window
        // with the corpus, so it also runs before the folding walkthrough.
        if let fixture = mathFixture { await mathWalkthrough(outDir: outDir, fixture: fixture, reusing: tv) }

        // 8d. Pasting and dropping images, end to end: Edit ▸ Paste, undo, a drop onto a folded heading, the untitled sheet, screenshots
        // (SelfTestImagePaste.swift). It reloads this run's first window with a document of its own, so it also runs before the folding walkthrough.
        await imagePasteWalkthrough(outDir: outDir, reusing: tv)

        // 8e. Typing at the end of a long document, in the formatted editor and the source view: the view must not move and a key must edit
        // only its own paragraph (SelfTestTyping.swift, DW-024). It reloads this run's first window too, so it also runs before folding.
        await typingWalkthrough(outDir: outDir, reusing: tv)

        // 8f. The extension-syntax pack: the emoji, definition-list, CSV/TSV and front-matter corpora in the real window, classified as Core
        // says and drawn (SelfTestSyntaxExtensions.swift). It reloads this run's first window too, so it also runs before folding.
        if let fixtures = extensionsFixtures { await syntaxExtensionsWalkthrough(outDir: outDir, fixtures: fixtures, reusing: tv) }

        // 9. Folding, end to end: menu shortcuts, mouse, Find, edit keys, the saved file, screenshots (SelfTestFold.swift). It runs last, in this
        // run's first window (the one SwiftUI resolves ⌘/ and the other focused-value menu items against), which it reloads with Fixture F.
        if let fixture = foldFixture { await foldWalkthrough(outDir: outDir, fixture: fixture, reusing: tv) }

        finish(outDir)
    }

    // MARK: Helpers

    /// Offset `plus` characters into the first occurrence of `text`, or 0 when it is not in the document.
    private static func caretOffset(in tv: EditorTextView, after text: String, plus: Int) -> Int {
        let r = (tv.string as NSString).range(of: text)
        return r.location == NSNotFound ? 0 : min(r.location + plus, tv.string.utf16.count)
    }

    static func editors() -> [EditorTextView] {
        func find(_ v: NSView) -> [EditorTextView] {
            (v as? EditorTextView).map { [$0] } ?? v.subviews.flatMap(find)
        }
        return NSApp.windows.compactMap(\.contentView).flatMap(find)
    }

    static func waitForEditor(file name: String) async -> EditorTextView? {
        var found: EditorTextView?
        _ = await waitUntil(timeout: 25) {
            found = editors().first { $0.window?.representedURL?.lastPathComponent == name }
            return found != nil
        }
        return found
    }

    static func waitUntil(timeout: TimeInterval, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return cond()
    }

    static func pixels(of url: URL) -> NSBitmapImageRep? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return NSBitmapImageRep(data: data)
    }

    /// Pixels in a region (fractions of the image, y from the top) that are clearly coloured rather than black, white or grey.
    private static func saturatedPixels(_ rep: NSBitmapImageRep, x: ClosedRange<Double>, y: ClosedRange<Double>) -> Int {
        var count = 0
        for py in Int(y.lowerBound * Double(rep.pixelsHigh))..<min(rep.pixelsHigh, Int(y.upperBound * Double(rep.pixelsHigh))) {
            for px in Int(x.lowerBound * Double(rep.pixelsWide))..<min(rep.pixelsWide, Int(x.upperBound * Double(rep.pixelsWide))) {
                guard let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB) else { continue }
                if max(c.redComponent, c.greenComponent, c.blueComponent) - min(c.redComponent, c.greenComponent, c.blueComponent) > 0.35 { count += 1 }
            }
        }
        return count
    }

    /// How many pixels in a region differ visibly between two screenshots of the same window (same size assumed).
    private static func differingPixels(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, x: ClosedRange<Double>, y: ClosedRange<Double>) -> Int {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return Int.max }
        var count = 0
        for py in Int(y.lowerBound * Double(a.pixelsHigh))..<min(a.pixelsHigh, Int(y.upperBound * Double(a.pixelsHigh))) {
            for px in Int(x.lowerBound * Double(a.pixelsWide))..<min(a.pixelsWide, Int(x.upperBound * Double(a.pixelsWide))) {
                guard let p = a.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB), let q = b.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB) else { continue }
                if abs(p.redComponent - q.redComponent) + abs(p.greenComponent - q.greenComponent) + abs(p.blueComponent - q.blueComponent) > 0.25 { count += 1 }
            }
        }
        return count
    }

    static func capture(window: NSWindow, to url: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        do { try p.run(); p.waitUntilExit() } catch { return false }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return size > 20_000
    }

    private static func dumpMenus(_ dir: URL) {
        var lines: [String] = []
        for top in NSApp.mainMenu?.items ?? [] {
            lines.append("# \(top.title)")
            for item in top.submenu?.items ?? [] where !item.isSeparatorItem {
                let key = item.keyEquivalent.isEmpty ? "" : "  [\(item.keyEquivalentModifierMask.rawValue):\(item.keyEquivalent)]"
                lines.append("  - \(item.title)\(key)")
                for sub in item.submenu?.items ?? [] where !sub.isSeparatorItem {
                    let k = sub.keyEquivalent.isEmpty ? "" : "  [\(sub.keyEquivalentModifierMask.rawValue):\(sub.keyEquivalent)]"
                    lines.append("      · \(sub.title)\(k)")
                }
            }
        }
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("menus.txt"), atomically: true, encoding: .utf8)
    }

    static func finish(_ outDir: URL) {
        report.append("")
        report.append(failures == 0 ? "ALL CHECKS PASSED" : "\(failures) CHECK(S) FAILED")
        try? report.joined(separator: "\n").write(to: outDir.appendingPathComponent("selftest-report.txt"), atomically: true, encoding: .utf8)
        print(report.joined(separator: "\n"))
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}
