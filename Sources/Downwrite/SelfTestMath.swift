import AppKit
import DownwriteCore

/// LaTeX math, end to end (2026-11-26-latex-math, plan step 9): the real app, a real `NSDocument` on disk holding the shared corpus
/// (`Tests/Fixtures/math.md`), the math font found inside the app bundle, a formula's ink in the composited window, the caret
/// revealing and hiding a formula, the error underline and its tooltip, the display cards, a fold, the source view, Export as HTML,
/// and screenshots in both themes.
extension SelfTest {
    /// `--selftest-math=<file>`: the shared math corpus. Without it the step is skipped.
    static var mathFixture: URL? {
        CommandLine.arguments.first { $0.hasPrefix("--selftest-math=") }.map { URL(fileURLWithPath: String($0.dropFirst("--selftest-math=".count))) }
    }

    /// `--selftest-math-only`: run only this step (for development; `--selftest-input` is still required and opened).
    static var mathOnly: Bool { CommandLine.arguments.contains("--selftest-math-only") }

    /// One `## <id> <expected>` row of the corpus: the heading's line, the lines under it up to the next heading (0-based), and the
    /// note an `error "<note>"` at the end of the heading names.
    private struct MathRow {
        var id: String
        var headingLine: Int
        var lines: ClosedRange<Int>
        var error: String?
    }

    private static func mathRows(in text: String) -> [MathRow] {
        let lines = text.components(separatedBy: "\n")
        var rows: [MathRow] = []
        for (i, line) in lines.enumerated() where line.hasPrefix("## ") {
            let rest = line.dropFirst(3)
            guard let id = rest.split(separator: " ", maxSplits: 1).first else { continue }
            var error: String?
            if let r = rest.range(of: " error \""), rest.hasSuffix("\"") {
                error = String(rest[r.upperBound..<rest.index(before: rest.endIndex)])
            }
            rows.append(MathRow(id: String(id), headingLine: i, lines: (i + 1)...(i + 1), error: error))
        }
        for i in rows.indices {
            let end = i + 1 < rows.count ? rows[i + 1].headingLine - 1 : lines.count - 1
            rows[i].lines = (rows[i].headingLine + 1)...max(rows[i].headingLine + 1, end)
        }
        return rows
    }

    /// Runs in the run's first editor window, which it reloads the way an external change is, so the document stays real, unedited and
    /// on disk.
    static func mathWalkthrough(outDir: URL, fixture: URL, reusing tv: EditorTextView) async {
        func ok(_ condition: Bool, _ what: String, _ detail: String = "") { check(condition, "math: " + what, detail: detail) }
        func fail(_ what: String, _ detail: String = "") { ok(false, what, detail) }

        // MARK: the font ships inside the app (R29)
        let bundle = Bundle.main.bundleURL.standardizedFileURL.path + "/"
        for ext in ["otf", "plist"] {
            let url = AppResources.url(MathRenderer.fontName, ext)
            ok(url?.standardizedFileURL.path.hasPrefix(bundle) == true, "the math font's .\(ext) is found inside the app bundle", url?.path ?? "not found")
        }

        guard let window = tv.window, let url = window.representedURL, let document = NSDocumentController.shared.document(for: url),
              let coordinator = tv.coordinator, let layout = tv.layoutManager as? DWLayoutManager, let storage = tv.textStorage,
              let text = try? String(contentsOf: fixture, encoding: .utf8) else { return fail("the editor window and the fixture are available") }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            try document.revert(toContentsOf: url, ofType: document.fileType ?? "")
        } catch { return fail("the document reloads", "\(error)") }
        guard await waitUntil(timeout: 10, { tv.string == text }) else { return fail("the window shows the corpus", "\(tv.string.count) characters") }

        NSApp.activate(ignoringOtherApps: true)
        window.setContentSize(NSSize(width: 1000, height: 900))
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tv)
        // The theme preference is the person's: put back whatever it was (or nothing) however this step ends (review A6).
        let priorTheme = UserDefaults.standard.object(forKey: Prefs.theme)
        func restoreTheme() {
            if let priorTheme { UserDefaults.standard.set(priorTheme, forKey: Prefs.theme) } else { UserDefaults.standard.removeObject(forKey: Prefs.theme) }
            ThemeChoice.applyCurrent()
        }
        defer { restoreTheme() }
        UserDefaults.standard.set(ThemeChoice.light.rawValue, forKey: Prefs.theme)
        ThemeChoice.applyCurrent()
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        try? await Task.sleep(nanoseconds: 800_000_000)

        func settle(_ seconds: Double = 0.4) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func lineRange(_ line: Int) -> NSRange { coordinator.analysis.lines[line].range }
        func mark(at index: Int) -> MathMark? {
            index < storage.length ? storage.attribute(.dwMath, at: index, effectiveRange: nil) as? MathMark : nil
        }
        func pointSize(at index: Int) -> CGFloat {
            index < storage.length ? (storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 : 0
        }
        func shot(_ name: String) { ok(capture(window: window, to: outDir.appendingPathComponent(name)), "the screenshot \(name) is not blank") }

        let rows = mathRows(in: text)
        ok(rows.count >= 40, "the corpus has its rows", "\(rows.count)")
        ok(!document.isDocumentEdited && tv.undoManager?.canUndo == false, "the document starts unedited, with nothing to undo")
        _ = await waitUntil(timeout: 5) { !coordinator.analysis.math.isEmpty }
        let analysis = coordinator.analysis
        ok(!analysis.math.isEmpty, "the corpus has formulas", "\(analysis.math.count)")
        func formula(inRow id: String, block: Bool) -> MathInfo? {
            guard let row = rows.first(where: { $0.id == id }) else { return nil }
            return analysis.math.first { row.lines.contains($0.firstLine) && $0.isBlock == block }
        }

        // MARK: the first formula is drawn: ink in its rectangle in the composited window (R9, R29)
        guard let first = formula(inRow: "euler", block: false) else { return fail("the corpus has the euler row's formula") }
        let start = first.range.location
        tv.scrollToTop(of: lineRange(max(0, first.firstLine - 1)), animated: false)
        await settle(0.7)
        if let m = mark(at: start), let box = layout.mathRect(forCharacterAt: start), box.width > 1, box.height > 1 {
            ok(m.source == first.source, "the drawn formula is the source as typed", m.source)
            let viewBox = box.offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y)
            let file = outDir.appendingPathComponent("math-first.png")
            _ = capture(window: window, to: file)
            if let image = pixels(of: file) {
                let ink = inkPixels(in: viewBox, of: tv, image: image)
                ok(ink > 20, "the window shows ink in the first formula's rectangle", "\(ink) pixels away from the page colour in \(Int(box.width))×\(Int(box.height)) pt")
            } else {
                fail("the screenshot of the first formula can be read")
            }
            try? FileManager.default.removeItem(at: file)
        } else {
            fail("the first formula is drawn with the caret elsewhere", "mark \(mark(at: start) != nil), rect \(String(describing: layout.mathRect(forCharacterAt: start)))")
        }

        // MARK: the caret entering a formula reveals it, leaving hides it again (R10)
        tv.setSelectedRange(NSRange(location: start + 2, length: 0))
        await settle()
        ok(mark(at: start) == nil && layout.mathRect(forCharacterAt: start) == nil, "the caret inside the formula shows its source, with nothing drawn")
        ok(pointSize(at: start + 1) > 8, "the source is visible text", "\(pointSize(at: start + 1)) pt")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        await settle()
        ok(mark(at: start) != nil && pointSize(at: start + 1) < 1, "leaving it hides the source and draws the formula again")

        // MARK: a formula that cannot be typeset: dotted underline, the note as its tooltip, nothing drawn (R17)
        let errorRows = rows.filter { $0.error != nil }
        ok(!errorRows.isEmpty, "the corpus has error rows")
        let dotted = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
        for row in errorRows {
            guard let note = row.error, let f = analysis.math.first(where: { row.lines.contains($0.firstLine) && !$0.isBlock }) else {
                fail("the row \(row.id) has its formula"); continue
            }
            let range = f.range
            var notUnderlined = 0, wrongTip = 0
            for i in range.location..<min(storage.length, NSMaxRange(range)) {
                if storage.attribute(.underlineStyle, at: i, effectiveRange: nil) as? Int != dotted { notUnderlined += 1 }
                if storage.attribute(.toolTip, at: i, effectiveRange: nil) as? String != note { wrongTip += 1 }
            }
            ok(notUnderlined == 0 && wrongTip == 0 && mark(at: range.location) == nil,
               "\(row.id): the source stays shown, dotted-underlined, with the note as its tooltip",
               "\(notUnderlined) characters without the underline, \(wrongTip) without the note, drawn \(mark(at: range.location) != nil)")
            let shown = coordinator.textView(tv, willDisplayToolTip: "", forCharacterAt: range.location + min(2, range.length - 1))
            ok(shown == note, "\(row.id): the tooltip the text view shows is the note", shown ?? "nil")
        }

        // MARK: display cards: one per block, labelled, under their text, collapsed with the caret outside (R14, R16, R22)
        let blocks = analysis.previewBlocks.filter { if case .math = $0.kind { return true } else { return false } }
        ok(!blocks.isEmpty, "the corpus has display blocks", "\(blocks.count)")
        guard let overlay = coordinator.mathOverlay else { return fail("the editor has a math overlay") }
        var unlabelled: [String] = []
        for block in blocks {
            guard case .math(let source) = block.kind else { continue }
            guard let card = overlay.card(forBlockAt: block.firstLine) else { continue }   // (one that typesets to nothing has no card)
            if card.accessibilityLabel() != "Math " + source { unlabelled.append("line \(block.firstLine): \(card.accessibilityLabel() ?? "nil")") }
        }
        ok(!overlay.cards.isEmpty, "display blocks have cards", "\(overlay.cards.count) cards for \(blocks.count) blocks")
        ok(unlabelled.isEmpty, "every card's accessibility label is “Math ” and its source", unlabelled.prefix(4).joined(separator: "; "))
        var problems: [String] = []
        _ = await waitUntil(timeout: 8) { problems = overlay.layoutProblems(analysis: coordinator.analysis); return problems.isEmpty }
        ok(problems.isEmpty, "every card sits directly under its text, inside the column", problems.prefix(4).joined(separator: "; "))
        if let fence = formula(inRow: "fence", block: true), let block = blocks.first(where: { $0.firstLine == fence.firstLine }),
           let card = overlay.card(forBlockAt: block.firstLine) {
            ok(coordinator.preview.collapsed.contains(block.firstLine) && card.layout != nil && card.formulaRect.width > 1,
               "a math fence collapses to its card with the caret outside")
            tv.setSelectedRange(NSRange(location: lineRange(block.firstLine).location + 1, length: 0))
            await settle()
            ok(!coordinator.preview.collapsed.contains(block.firstLine) && overlay.card(forBlockAt: block.firstLine) != nil,
               "with the caret inside, its source shows and the card stays")
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            await settle()
            ok(coordinator.preview.collapsed.contains(block.firstLine), "and it collapses again when the caret leaves")
        } else {
            fail("the fence row has a card")
        }

        // MARK: folding hides formulas and cards; unfolding brings them back exactly (R21)
        func look(of range: NSRange) -> NSAttributedString { NSAttributedString(attributedString: storage.attributedSubstring(from: range)) }
        if let row = rows.first(where: { $0.id == "euler" }),
           let region = analysis.foldRegions.first(where: { $0.headerLines.lowerBound == row.headingLine }) {
            let before = look(of: first.range)
            coordinator.setFoldState(coordinator.foldState.toggled(region))
            await settle()
            ok(mark(at: start) == nil && pointSize(at: start) < 1, "folding the row's heading hides its formula")
            coordinator.setFoldState(FoldState())
            await settle()
            ok(look(of: first.range).isEqual(to: before), "unfolding restores the formula exactly as it was")
        } else {
            fail("the euler row's heading can fold")
        }
        if let row = rows.first(where: { $0.id == "fence" }), let fence = formula(inRow: "fence", block: true),
           let region = analysis.foldRegions.first(where: { $0.headerLines.lowerBound == row.headingLine }) {
            coordinator.setFoldState(coordinator.foldState.toggled(region))
            await settle()
            ok(overlay.card(forBlockAt: fence.firstLine).map(\.isHidden) ?? true, "a folded block's card is hidden")
            coordinator.setFoldState(FoldState())
            await settle()
            ok(overlay.card(forBlockAt: fence.firstLine)?.isHidden == false, "and shows again when the fold opens")
        } else {
            fail("the fence row's heading can fold")
        }

        // MARK: the source view draws no formula and no card (R21)
        coordinator.setSourceMode(true)
        await settle(0.9)
        var drawn = 0
        storage.enumerateAttribute(.dwMath, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            if value != nil { drawn += 1 }
        }
        ok(drawn == 0 && overlay.cards.isEmpty, "the source view draws no formula and no card", "\(drawn) marks, \(overlay.cards.count) cards")
        coordinator.setSourceMode(false)
        await settle(0.9)
        ok(mark(at: start) != nil && !overlay.cards.isEmpty, "leaving the source view draws them again")

        // MARK: Export as HTML writes the formulas as vector images (R23)
        if let controller = DocumentOutputController.controller(for: window) {
            let htmlURL = outDir.appendingPathComponent("math.html")
            try? FileManager.default.removeItem(at: htmlURL)
            do {
                _ = try await controller.writeHTML(to: htmlURL)
                let html = (try? String(contentsOf: htmlURL, encoding: .utf8)) ?? ""
                ok(html.contains("<svg class=\"math\"") && html.contains("role=\"img\""), "Export as HTML… writes formulas as <svg class=\"math\" role=\"img\">",
                   "\(html.components(separatedBy: "<svg class=\"math\"").count - 1) formulas")
                ok(!html.contains("$" + first.source + "$"), "the euler formula is not left as typed")
            } catch {
                fail("Export as HTML… writes the file", "\(error)")
            }
        } else {
            fail("the window has an output controller")
        }

        // MARK: screenshots in both themes
        if let row = rows.first(where: { $0.id == "block-lines" }) { tv.scrollToTop(of: lineRange(row.headingLine), animated: false) }
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        for theme in [ThemeChoice.light, .dark] {
            UserDefaults.standard.set(theme.rawValue, forKey: Prefs.theme)
            ThemeChoice.applyCurrent()
            await settle(1.0)
            shot("window-\(theme.rawValue)-math.png")
            ok(overlay.palette.isDark == (theme == .dark) && mark(at: start)?.color == coordinator.styler.palette.text.nsColor,
               "formulas and cards take the \(theme.rawValue) theme's text colour")
        }
        restoreTheme()
        await settle(0.6)

        // MARK: nothing here edited the document
        ok(!document.isDocumentEdited && tv.undoManager?.canUndo == false && tv.string == text, "nothing in this step edited the document")
    }

    /// Pixels in a text-view rectangle of a window screenshot that are far from the rectangle's most common colour (the page).
    private static func inkPixels(in viewRect: NSRect, of tv: NSTextView, image: NSBitmapImageRep) -> Int {
        guard let window = tv.window else { return 0 }
        let r = tv.convert(viewRect, to: nil)
        let scale = CGFloat(image.pixelsWide) / window.frame.width
        let x0 = max(0, Int(r.minX * scale)), x1 = min(image.pixelsWide, Int(r.maxX * scale))
        let y0 = max(0, Int((window.frame.height - r.maxY) * scale)), y1 = min(image.pixelsHigh, Int((window.frame.height - r.minY) * scale))
        guard x0 < x1, y0 < y1 else { return 0 }
        var colours: [(CGFloat, CGFloat, CGFloat)] = []
        var counts: [String: Int] = [:]
        for y in y0..<y1 {
            for x in x0..<x1 {
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let rgb = (c.redComponent, c.greenComponent, c.blueComponent)
                colours.append(rgb)
                counts[String(format: "%.2f %.2f %.2f", rgb.0, rgb.1, rgb.2), default: 0] += 1
            }
        }
        guard let page = counts.max(by: { $0.value < $1.value })?.key.split(separator: " ").compactMap({ Double($0) }), page.count == 3 else { return 0 }
        return colours.filter { abs($0.0 - page[0]) + abs($0.1 - page[1]) + abs($0.2 - page[2]) > 0.3 }.count
    }
}
