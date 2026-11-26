import XCTest
import AppKit
import PDFKit
@testable import Downwrite
import DownwriteCore

// LaTeX math in the export and on paper (spec R23 to R27, plan D8, D9). Extensions of the output test classes, so that
// `--filter PrintRendererTests` and `--filter DocumentOutputControllerTests` run these too.

/// What the seam saw, written from whatever thread the controller calls it on.
private final class MathSeamLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    private var _calls: [[MathSlot]] = []
    private var _onMain: [Bool] = []
    func event(_ e: String) { lock.lock(); _events.append(e); lock.unlock() }
    func call(_ slots: [MathSlot], onMain: Bool) {
        lock.lock(); _calls.append(slots); _onMain.append(onMain); _events.append("math"); lock.unlock()
    }
    var events: [String] { lock.lock(); defer { lock.unlock() }; return _events }
    var calls: [[MathSlot]] { lock.lock(); defer { lock.unlock() }; return _calls }
    var onMain: [Bool] { lock.lock(); defer { lock.unlock() }; return _onMain }
}

extension DocumentOutputControllerTests {
    /// D9: the formulas go through the `typesetMath` seam once, off the main thread, after the diagrams and before the page is
    /// assembled, with exactly the slots `prepare` listed; what it returns is what the page shows.
    func testTheFormulasAreTypesetOnceOffTheMainThreadAfterTheDiagrams() async throws {
        let rig = Rig()
        let log = MathSeamLog()
        rig.text = "Inline $x^2$ here.\n\n```mermaid\ngraph TD\n```\n\n$$\ny\n$$\n"
        rig.controller.renderDiagram = { _ in
            log.event("diagram")
            return .success("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"4\" height=\"4\"/>")
        }
        let drawing = MathDrawing(width: 10, ascent: 8, descent: 2, paths: [.init(d: "M0 0 L10 0 L10 8 Z")])
        rig.controller.typesetMath = { slots in
            log.call(slots, onMain: Thread.isMainThread)
            return [.typeset(drawing), .failed]
        }
        let out = try await rig.controller.makeHTML()
        let html = try XCTUnwrap(out?.html)
        XCTAssertEqual(log.events, ["diagram", "math"])
        XCTAssertEqual(log.onMain, [false], "typesetting runs off the main thread")
        XCTAssertEqual(log.calls, [DocumentHTML.prepare(rig.text, options: .init(target: .screen, documentName: "Untitled")).math])
        XCTAssertEqual(html.components(separatedBy: "<svg class=\"math\"").count - 1, 1)
        XCTAssertTrue(html.contains("aria-label=\"x^2\""), html)
        XCTAssertTrue(html.contains("<pre class=\"math-error\"><code>$$\ny\n$$</code></pre>"), html)
    }

    func testADocumentWithoutMathNeverCallsTheSeam() async throws {
        let rig = Rig()
        let log = MathSeamLog()
        rig.text = "Costs $5 and $10.\n"
        rig.controller.typesetMath = { slots in log.call(slots, onMain: Thread.isMainThread); return [] }
        _ = try await rig.controller.makeHTML()
        XCTAssertEqual(log.calls.count, 0)
    }

    /// The default seam is `MathRenderer.exportOutcomes`: a real formula comes out as glyph outlines with its source as its name.
    func testTheDefaultSeamTypesetsWithTheRenderer() async throws {
        let rig = Rig()
        rig.text = "Euler: $e^{i\\pi}+1=0$ and $\\frac{1}{$.\n"
        let out = try await rig.controller.makeHTML()
        let html = try XCTUnwrap(out?.html)
        XCTAssertTrue(html.contains("<svg class=\"math\" xmlns=\"http://www.w3.org/2000/svg\" role=\"img\" aria-label=\"e^{i\\pi}+1=0\""), html)
        XCTAssertTrue(html.contains("<path d=\"M"), html)
        XCTAssertFalse(html.contains("<text"), "outlines, no text")
        XCTAssertTrue(html.contains("<code class=\"math-error\">$\\frac{1}{$</code>"), html)
    }
}

extension PrintRendererTests {
    /// A PDF of `markdown` with its formulas typeset as the app does, and drawn in pure red (the page's text is dark), so their ink
    /// can be told from the text's.
    private func mathPDF(_ markdown: String) async throws -> PDFDocument {
        let p = DocumentHTML.prepare(markdown, options: .init(target: .print, documentName: "math.md"))
        XCTAssertFalse(p.math.isEmpty)
        let outcomes = MathRenderer.exportOutcomes(p.math)
        var html = DocumentHTML.assemble(p, images: [:], diagrams: [], math: outcomes).html
        html = html.replacingOccurrences(of: "<g fill=\"currentColor\"", with: "<g fill=\"#ff0000\"")
        let renderer = PrintRenderer()
        try await renderer.load(html)
        let window = Self.hostWindow()
        defer { window.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dw-math-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await renderer.writePDF(to: url, in: window, jobTitle: "math")
        return try XCTUnwrap(PDFDocument(url: url))
    }

    /// The box around the red ink on `page`, in page points (y up), or nil when there is none.
    private func redInk(on page: PDFPage) -> CGRect? { ink(on: page) { r, g, b in r - g > 60 && r - b > 60 } }

    /// The box around the pixels `isInk` accepts on `page` (inside `area` if given), in page points (y up). Drawn at 4 px per point.
    private func ink(on page: PDFPage, in area: CGRect? = nil, _ isInk: (Int, Int, Int) -> Bool) -> CGRect? {
        let box = page.bounds(for: .mediaBox)
        let k: CGFloat = 4
        let w = Int(box.width * k), h = Int(box.height * k)
        var data = [UInt8](repeating: 255, count: w * h * 4)
        let found: CGRect? = data.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: k, y: k)
            page.draw(with: .mediaBox, to: ctx)
            let px = buf.bindMemory(to: UInt8.self)
            var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
            for row in 0..<h { for x in 0..<w {
                let i = (row * w + x) * 4
                let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
                guard isInk(r, g, b) else { continue }
                let y = h - 1 - row                       // memory is top row first; page y grows upwards
                if let area, !area.contains(CGPoint(x: CGFloat(x) / k, y: CGFloat(y) / k)) { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            } }
            guard maxX >= 0 else { return nil }
            return CGRect(x: CGFloat(minX) / k, y: CGFloat(minY) / k, width: CGFloat(maxX - minX + 1) / k, height: CGFloat(maxY - minY + 1) / k)
        }
        return found
    }

    private var textMargin: CGFloat { 20.0 / 25.4 * 72 }

    /// R23: an inline formula's ink lies on its own text line, after the words before it.
    func testAnInlineFormulasInkLiesOnItsTextLine() async throws {
        let doc = try await mathPDF("Before INLINEMARK yyyy $x^2+y^2$ AFTERMARK words.\n\nA second paragraph.\n")
        let page = try XCTUnwrap(doc.page(at: 0))
        let ink = try XCTUnwrap(redInk(on: page), "no formula ink")
        let before = try XCTUnwrap(doc.findString("INLINEMARK", withOptions: []).first).bounds(for: page)
        let after = try XCTUnwrap(doc.findString("AFTERMARK", withOptions: []).first).bounds(for: page)
        XCTAssertGreaterThan(ink.minX, before.maxX - 1, "the formula comes after the words before it: \(ink) \(before)")
        XCTAssertLessThan(ink.maxX, after.minX + 1, "and before the words after it: \(ink) \(after)")
        XCTAssertEqual(before.midY, after.midY, accuracy: 0.5, "one line")
        // On the line: its ink spans the line's middle, reaches no further than a superscript would, and sits on the baseline (its
        // bottom is not below the line's descent).
        XCTAssertLessThan(ink.minY, before.midY)
        XCTAssertGreaterThan(ink.maxY, before.midY)
        XCTAssertGreaterThan(ink.minY, before.minY - 2, "below the line: \(ink) \(before)")
        XCTAssertLessThan(ink.maxY, before.maxY + 6, "above the line: \(ink) \(before)")
        // On the baseline: the formula's y reaches as far down as the text's y does (the SVG's `vertical-align` is its descent).
        let ys = try XCTUnwrap(doc.findString("yyyy", withOptions: []).first).bounds(for: page)
        let textInk = try XCTUnwrap(self.ink(on: page, in: ys.insetBy(dx: 0, dy: -4)) { r, g, b in r < 120 && g < 120 && b < 120 })
        XCTAssertEqual(ink.minY, textInk.minY, accuracy: 1, "the formula's descender and the text's: \(ink) \(textInk)")
    }

    /// R23: a display block is centred in the text column, on a line of its own.
    func testADisplayBlockIsCentredOnALineOfItsOwn() async throws {
        let doc = try await mathPDF("Text above the block.\n\n$$\n\\int_0^1 x\\,dx = \\frac{1}{2}\n$$\n\nText below the block.\n")
        let page = try XCTUnwrap(doc.page(at: 0))
        let ink = try XCTUnwrap(redInk(on: page), "no formula ink")
        let width = page.bounds(for: .mediaBox).width
        XCTAssertEqual(ink.midX, width / 2, accuracy: 3, "centred: \(ink) on a page \(width) wide")
        let above = try XCTUnwrap(doc.findString("Text above", withOptions: []).first).bounds(for: page)
        let below = try XCTUnwrap(doc.findString("Text below", withOptions: []).first).bounds(for: page)
        XCTAssertLessThan(ink.maxY, above.minY, "under the text above")
        XCTAssertGreaterThan(ink.minY, below.maxY, "over the text below")
    }

    /// R27: a block wider than the text column is scaled down inside it.
    func testABlockWiderThanThePageIsScaledInsideTheTextWidth() async throws {
        let terms = (1...70).map { "x_{\($0)}" }.joined(separator: "+")
        let layout = MathRenderer.typeset(terms, display: true, size: 11)
        let page0Width = NSPrintInfo.shared.paperSize.width
        XCTAssertGreaterThan(layout.width, page0Width, "the formula is wider than the paper at the text size")
        let doc = try await mathPDF("Wide:\n\n$$\n\(terms)\n$$\n")
        let plain = try await mathPDF("Wide:\n\n$$\nx\n$$\n")
        XCTAssertEqual(doc.pageCount, 1)
        let page = try XCTUnwrap(doc.page(at: 0))
        let ink = try XCTUnwrap(redInk(on: page), "no formula ink")
        let width = page.bounds(for: .mediaBox).width
        XCTAssertGreaterThanOrEqual(ink.minX, textMargin - 2, "inside the left margin: \(ink)")
        XCTAssertLessThanOrEqual(ink.maxX, width - textMargin + 2, "inside the right margin: \(ink)")
        XCTAssertGreaterThan(ink.width, (width - 2 * textMargin) * 0.9, "scaled to the column, not shrunk further: \(ink)")
        // WebKit shrinks the whole page to fit content wider than the paper, so the formula alone must be what was scaled: the text
        // keeps its size.
        let label = try XCTUnwrap(doc.findString("Wide:", withOptions: []).first).bounds(for: page)
        let plainPage = try XCTUnwrap(plain.page(at: 0))
        let plainLabel = try XCTUnwrap(plain.findString("Wide:", withOptions: []).first).bounds(for: plainPage)
        XCTAssertEqual(label.height, plainLabel.height, accuracy: 0.5, "the page was shrunk to fit the formula")
        XCTAssertEqual(label.width, plainLabel.width, accuracy: 0.5, "the page was shrunk to fit the formula")
    }

    /// R27: a block that would straddle a page end moves to the next page whole, wherever the break falls.
    func testABlockAtAPageEndIsNotSplit() async throws {
        let rows = (1...10).map { "\($0)" }.joined(separator: " \\\\ ")
        let block = "$$\n\\begin{matrix} \(rows) \\end{matrix}\n$$\n"
        var straddled = 0
        for filler in [20, 22, 24, 26, 28] {
            let md = (0..<filler).map { "Filler paragraph \($0)." }.joined(separator: "\n\n") + "\n\n" + block + "\nAfter.\n"
            let doc = try await mathPDF(md)
            let pages = (0..<doc.pageCount).filter { doc.page(at: $0).flatMap(redInk(on:)) != nil }
            XCTAssertEqual(pages.count, 1, "the block is split across pages \(pages) after \(filler) paragraphs")
            if let first = pages.first, first > 0 { straddled += 1 }
        }
        XCTAssertGreaterThan(straddled, 0, "no offset pushed the block to a page end: the test proves nothing")
    }
}
