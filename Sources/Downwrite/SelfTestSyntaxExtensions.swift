import AppKit
import DownwriteCore

/// The extension-syntax pack, end to end: the real app, a real `NSDocument` on disk reloaded with each of the four shared corpora
/// (`Tests/Fixtures/emoji.md`, `definition-lists.md`, `data-tables.md`, `front-matter.txt`), what the window's own analysis says compared with
/// Core's, what the window really draws (an emoji mark away from the caret and none on it, bold terms and hanging definitions, CSV cards that
/// reserve their room, dimmed front matter), and screenshots in both themes.
extension SelfTest {
    /// `--selftest-extensions=<folder>`: the folder holding the four corpora (`Tests/Fixtures`). Without it the step is skipped.
    static var extensionsFixtures: URL? {
        CommandLine.arguments.first { $0.hasPrefix("--selftest-extensions=") }
            .map { URL(fileURLWithPath: String($0.dropFirst("--selftest-extensions=".count)), isDirectory: true) }
    }

    /// `--selftest-extensions-only`: run only this step (for development; `--selftest-input` is still required and opened).
    static var extensionsOnly: Bool { CommandLine.arguments.contains("--selftest-extensions-only") }

    /// Runs in the run's first editor window, which it reloads the way an external change is, so the document stays real, unedited and on disk.
    static func syntaxExtensionsWalkthrough(outDir: URL, fixtures: URL, reusing tv: EditorTextView) async {
        func fail(_ what: String, _ detail: String = "") { check(false, "extensions: " + what, detail: detail) }
        guard let window = tv.window, let url = window.representedURL, let document = NSDocumentController.shared.document(for: url),
              let coordinator = tv.coordinator else { return fail("the editor window is available") }
        func read(_ name: String) -> String? { try? String(contentsOf: fixtures.appendingPathComponent(name), encoding: .utf8) }
        guard let emojiText = read("emoji.md"), let dlText = read("definition-lists.md"), let csvText = read("data-tables.md"),
              let fmText = read("front-matter.txt") else { return fail("the four fixtures are readable", fixtures.path) }

        func settle(_ seconds: Double = 0.4) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func load(_ text: String) async -> Bool {
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                try document.revert(toContentsOf: url, ofType: document.fileType ?? "")
            } catch { fail("the document reloads", "\(error)"); return false }
            guard await waitUntil(timeout: 10, { tv.string == text && coordinator.analysis.length == text.utf16.count }) else {
                fail("the window shows the fixture", "\(tv.string.count) characters"); return false
            }
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            await settle()
            return true
        }
        func attribute(_ key: NSAttributedString.Key, at i: Int) -> Any? {
            guard let s = tv.textStorage, i < s.length else { return nil }
            return s.attribute(key, at: i, effectiveRange: nil)
        }
        func isHidden(at i: Int) -> Bool { ((attribute(.font, at: i) as? NSFont)?.pointSize ?? 99) < 1 }
        func shots(_ name: String) async {
            for theme in [ThemeChoice.light, .dark] {
                UserDefaults.standard.set(theme.rawValue, forKey: Prefs.theme)
                ThemeChoice.applyCurrent()
                await settle(1.0)
                check(capture(window: window, to: outDir.appendingPathComponent("window-\(theme.rawValue)-\(name).png")),
                      "extensions: the screenshot window-\(theme.rawValue)-\(name).png is not blank")
            }
            UserDefaults.standard.set(ThemeChoice.light.rawValue, forKey: Prefs.theme)
            ThemeChoice.applyCurrent()
            await settle(0.6)
        }

        NSApp.activate(ignoringOtherApps: true)
        window.setContentSize(NSSize(width: 1000, height: 900))
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tv)
        UserDefaults.standard.set(ThemeChoice.light.rawValue, forKey: Prefs.theme)
        ThemeChoice.applyCurrent()

        // MARK: emoji (E1–E4)
        if await load(emojiText) {
            let core = MarkdownAnalyzer.analyze(emojiText).emoji
            let app = coordinator.analysis.emoji
            check(!app.isEmpty && app == core, "extensions: the window finds the shortcodes Core finds", detail: "\(app.count) vs \(core.count)")
            if let first = app.first {
                let at = first.range.location
                // The first character keeps the line's real font (`keepLineMetrics`, so the emoji has its room) but is clear; the rest are hidden.
                let clear = (attribute(.foregroundColor, at: at) as? NSColor)?.alphaComponent == 0
                check(attribute(.dwEmoji, at: at) is EmojiMark && clear && (at + 1..<NSMaxRange(first.range)).allSatisfy(isHidden),
                      "extensions: away from the caret a shortcode is hidden and its emoji drawn")
                tv.setSelectedRange(NSRange(location: at + 2, length: 0))
                await settle()
                check(attribute(.dwEmoji, at: at) == nil && !isHidden(at: at), "extensions: with the caret on it the shortcode shows as text")
                tv.setSelectedRange(NSRange(location: 0, length: 0))
                await settle()
                check(attribute(.dwEmoji, at: at) is EmojiMark, "extensions: the emoji returns when the caret leaves")
            }
            let marked = app.filter { attribute(.dwEmoji, at: $0.range.location) is EmojiMark }.count
            check(marked > app.count / 2, "extensions: most shortcodes carry an emoji mark (the rest are in tables shown as source)",
                  detail: "\(marked) of \(app.count)")
            await shots("emoji")
        }

        // MARK: definition lists (D1–D3)
        if await load(dlText) {
            let core = MarkdownAnalyzer.analyze(dlText).definitionLists
            let app = coordinator.analysis.definitionLists
            check(!app.isEmpty && app == core, "extensions: the window finds the definition lists Core finds", detail: "\(app.count) vs \(core.count)")
            if let dl = app.first, let term = dl.terms.first, let def = dl.definitions.first, let marker = dl.markers.first {
                let termAt = coordinator.analysis.lines[term.lowerBound].range.location
                let defAt = coordinator.analysis.lines[def.lowerBound].range.location
                let bold = (attribute(.font, at: termAt) as? NSFont).map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } ?? false
                check(bold, "extensions: a term is bold")
                let indent = (attribute(.paragraphStyle, at: defAt) as? NSParagraphStyle)?.headIndent ?? 0
                check(indent > 0, "extensions: a definition hangs one indent in", detail: "\(indent)")
                check(isHidden(at: marker.location), "extensions: the marker hides off its line")
                tv.setSelectedRange(NSRange(location: NSMaxRange(marker), length: 0))
                await settle()
                check(!isHidden(at: marker.location), "extensions: the marker shows with the caret on its line")
                tv.setSelectedRange(NSRange(location: 0, length: 0))
                await settle()
            }
            await shots("definition-lists")
        }

        // MARK: CSV/TSV cards (V1–V4)
        if await load(csvText) {
            let expected = csvText.components(separatedBy: "\n").filter { $0.hasPrefix("## ") && $0.contains(" table ") }.count
            let app = coordinator.analysis.dataTables
            check(app.count == expected && app.count == MarkdownAnalyzer.analyze(csvText).dataTables.count,
                  "extensions: the window finds the data tables Core and the corpus name", detail: "\(app.count) vs \(expected)")
            let reserved = await waitUntil(timeout: 30) { app.allSatisfy { (coordinator.overlay.reservedHeights[$0.firstLine] ?? 0) > 14 } }
            let short = app.filter { (coordinator.overlay.reservedHeights[$0.firstLine] ?? 0) <= 14 }.map(\.firstLine)
            check(reserved, "extensions: every CSV card reserves its room", detail: "short at lines \(short)")
            if let t = app.first {
                let source = coordinator.analysis.lines[t.firstLine + 1].range.location
                check(isHidden(at: source), "extensions: a card's source is collapsed while the caret is outside")
                tv.setSelectedRange(NSRange(location: source, length: 0))
                await settle()
                check(!isHidden(at: source), "extensions: the source shows with the caret in the block")
                tv.setSelectedRange(NSRange(location: 0, length: 0))
                await settle()
            }
            let problems = coordinator.overlay.layoutProblems(analysis: coordinator.analysis)
            check(problems.isEmpty, "extensions: the cards line up with the text", detail: problems.joined(separator: "; "))
            await shots("data-tables")
        }

        // MARK: TOML front matter (T1, T2): every case of the corpus, each a document of its own
        var cases: [(id: String, end: Int?, lines: [String])] = []
        for line in fmText.components(separatedBy: "\n") {
            if line.hasPrefix("%%% ") {
                let parts = line.dropFirst(4).split(separator: " ").map(String.init)
                cases.append((parts.first ?? "?", parts.count == 3 && parts[1] == "end" ? Int(parts[2]) : nil, []))
            } else if !cases.isEmpty {
                cases[cases.count - 1].lines.append(line)
            }
        }
        var wrong: [String] = []
        var shotTaken = false
        for c in cases {
            var lines = c.lines
            while lines.last == "" { lines.removeLast() }
            let text = lines.joined(separator: "\n") + "\n"
            guard await load(text) else { wrong.append("\(c.id): did not load"); continue }
            let kinds = coordinator.analysis.lines.map(\.kind)
            let marked = kinds.enumerated().filter { $0.element == .frontMatter }.map(\.offset)
            let want = c.end.map { Array(0...$0) } ?? []
            if marked != want { wrong.append("\(c.id): front matter on lines \(marked)") }
            if !shotTaken, c.end != nil, text.hasPrefix("+++") {
                shotTaken = true
                await shots("toml-front-matter")
            }
        }
        check(cases.count >= 10 && wrong.isEmpty, "extensions: every front-matter case is what the corpus says (\(cases.count) cases)",
              detail: wrong.joined(separator: "; "))

        // MARK: nothing here edited the document
        check(!document.isDocumentEdited && tv.undoManager?.canUndo == false, "extensions: nothing in this step edited the document")
    }
}
