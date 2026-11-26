import XCTest
import AppKit
import PDFKit
import WebKit
@testable import Downwrite
import DownwriteCore
import DownwriteDiagrams

/// Print and PDF output on real WebKit and real PDFs (R19 to R22, R28). The page is Fixture P, rendered by the same Core code the app
/// uses, with real image files on disk.
@MainActor
final class PrintRendererTests: XCTestCase {
    // MARK: Helpers

    /// A folder with the fixture document, its two small images and an image of 8,000,001 bytes (not committed; made here).
    static func makeFixtureFolder() throws -> URL {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["export-demo.md", "local.png", "local.svg"] {
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
        try Data(count: 8_000_001).write(to: dir.appendingPathComponent("big.png"))
        return dir
    }

    /// The same resolution the app does: files through `ImageLoader`, one stand-in drawing for each diagram.
    static func page(of markdown: String, folder: URL?, target: DocumentHTML.Target) -> (html: String, omissions: [DocumentHTML.Omission]) {
        let p = DocumentHTML.prepare(markdown, options: .init(target: target, documentName: "export-demo.md"))
        let images = DocumentHTML.resolveImages(p.imageSources, documentHasFolder: folder != nil) { source in
            ImageLoader.fileURL(for: source, base: folder).map(ImageLoader.embed(at:)) ?? .notFound
        }
        let drawing = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"260\" height=\"110\" viewBox=\"0 0 260 110\"><rect x=\"2\" y=\"2\" width=\"256\" height=\"106\" fill=\"#eef\" stroke=\"#336\"/><text x=\"20\" y=\"60\" font-size=\"16\">Diagram stand-in</text></svg>"
        return DocumentHTML.assemble(p, images: images, diagrams: p.diagrams.map { _ in .svg(drawing) })
    }

    static func hostWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: -30000, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.orderFrontRegardless()
        return w
    }

    struct Output {
        var url: URL
        var document: PDFDocument
        var pageTexts: [String]
        var omissions: [DocumentHTML.Omission]
    }

    private static var cachedFixtureOutput: Output?

    /// Fixture P as a PDF, made once for the tests that read it.
    static func fixtureOutput() async throws -> Output {
        if let cached = cachedFixtureOutput { return cached }
        let folder = try makeFixtureFolder()
        let markdown = try String(contentsOf: folder.appendingPathComponent("export-demo.md"), encoding: .utf8)
        let (html, omissions) = page(of: markdown, folder: folder, target: .print)
        let renderer = PrintRenderer()
        try await renderer.load(html)
        let window = hostWindow()
        defer { window.close() }
        let url = folder.appendingPathComponent("out.pdf")
        try await renderer.writePDF(to: url, in: window, jobTitle: "export-demo")
        let document = try XCTUnwrap(PDFDocument(url: url))
        let texts = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
        let output = Output(url: url, document: document, pageTexts: texts, omissions: omissions)
        cachedFixtureOutput = output
        return output
    }

    private func pageIndex(of marker: String, in texts: [String]) -> Int? { texts.firstIndex { $0.contains(marker) } }

    // MARK: R22, R19: the PDF

    func testTheFixtureMakesAValidMultiPagePDFWithSelectableText() async throws {
        let out = try await Self.fixtureOutput()
        XCTAssertGreaterThan(out.document.pageCount, 1)
        XCTAssertTrue(try Data(contentsOf: out.url).starts(with: Data("%PDF-".utf8)))
        XCTAssertTrue(out.pageTexts[0].contains("Fixture P with bold"), "the text is text, not a picture")
        XCTAssertTrue(out.pageTexts.joined().contains("Text inside the details."), "a <details> is open on paper (R20)")
    }

    /// Footnotes on paper (spec R13, R14, R16): the references are numbers, the notes come after the last block, the definitions are not
    /// where they were written.
    func testFootnotesPrintAsNumbersAndEndnotes() async throws {
        let markdown = "# Notes\n\nFirst claim[^a] and second claim[^b].\n\n[^b]: Bravo note text.\n\n[^a]: Alpha note text.\n\nClosing paragraph.\n"
        let (html, _) = Self.page(of: markdown, folder: nil, target: .print)
        let renderer = PrintRenderer()
        try await renderer.load(html)
        let window = Self.hostWindow()
        defer { window.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dw-footnotes-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await renderer.writePDF(to: url, in: window, jobTitle: "footnotes")
        let document = try XCTUnwrap(PDFDocument(url: url))
        let text = (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }.joined(separator: "\n")
        XCTAssertFalse(text.contains("[^"), "no footnote syntax on paper: \(text)")
        let closing = try XCTUnwrap(text.range(of: "Closing paragraph."))
        let alpha = try XCTUnwrap(text.range(of: "Alpha note text."), text)
        let bravo = try XCTUnwrap(text.range(of: "Bravo note text."), text)
        XCTAssertLessThan(closing.lowerBound, alpha.lowerBound, "the notes come after the last block")
        XCTAssertLessThan(alpha.lowerBound, bravo.lowerBound, "in number order: a is referenced first")
        // PDFKit reads raised numbers out of line order, so compare without white space and look at the notes' own numbers and back-links.
        let compact = String(text.filter { !$0.isWhitespace })
        XCTAssertTrue(compact.contains("1.Alphanotetext.↩"), "note 1 with its back-link: \(compact)")
        XCTAssertTrue(compact.contains("2.Bravonotetext.↩"), "note 2 with its back-link: \(compact)")
        XCTAssertTrue(compact.contains("Firstclaimandsecondclaim."), "the references leave no label text in the paragraph: \(compact)")
    }

    func testNoPageIsBlank() async throws {
        let out = try await Self.fixtureOutput()
        for (i, text) in out.pageTexts.enumerated() { XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "page \(i + 1) is blank") }
    }

    func testThePageSizeIsTheSystemDefaultPaper() async throws {
        let out = try await Self.fixtureOutput()
        let box = try XCTUnwrap(out.document.page(at: 0)).bounds(for: .mediaBox)
        let paper = NSPrintInfo.shared.paperSize
        XCTAssertEqual(box.width.rounded(), paper.width.rounded())
        XCTAssertEqual(box.height.rounded(), paper.height.rounded())
    }

    func testTextStaysInsideTwentyMillimetreMargins() async throws {
        let out = try await Self.fixtureOutput()
        let margin = 20.0 / 25.4 * 72
        for i in 0..<out.document.pageCount {
            let page = try XCTUnwrap(out.document.page(at: i))
            let box = page.bounds(for: .mediaBox)
            let lines = page.selection(for: box)?.selectionsByLine() ?? []
            let bounds = lines.filter { !($0.string ?? "").trimmingCharacters(in: .whitespaces).isEmpty }.map { $0.bounds(for: page) }
            XCTAssertFalse(bounds.isEmpty, "page \(i + 1)")
            XCTAssertGreaterThanOrEqual(bounds.map(\.minX).min() ?? 0, margin - 4, "left, page \(i + 1)")
            XCTAssertLessThanOrEqual(bounds.map(\.maxX).max() ?? 0, box.width - margin + 4, "right, page \(i + 1): code wraps instead of running off")
            XCTAssertGreaterThanOrEqual(bounds.map(\.minY).min() ?? 0, margin - 6, "bottom, page \(i + 1)")
            XCTAssertLessThanOrEqual(bounds.map(\.maxY).max() ?? 0, box.height - margin + 6, "top, page \(i + 1)")
        }
    }

    func testNoTableRowIsSplitAcrossPages() async throws {
        let out = try await Self.fixtureOutput()
        for i in 1...120 {
            let first = pageIndex(of: String(format: "Row %03d", i), in: out.pageTexts)
            let last = pageIndex(of: String(format: "end of row %03d", i), in: out.pageTexts)
            XCTAssertNotNil(first, "row \(i)")
            XCTAssertEqual(first, last, "row \(i) is cut between two pages")
        }
        let tablePages = Set((1...120).compactMap { pageIndex(of: String(format: "Row %03d", $0), in: out.pageTexts) })
        XCTAssertGreaterThan(tablePages.count, 1, "the 120-row table needs more than a page")
    }

    func testPageOneIsWhiteWithDarkText() async throws {
        let out = try await Self.fixtureOutput()
        let page = try XCTUnwrap(out.document.page(at: 0))
        let image = page.thumbnail(of: NSSize(width: 400, height: 560), for: .mediaBox)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        func luminance(_ x: Int, _ y: Int) -> Double {
            let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
            return Double(0.2126 * (c?.redComponent ?? 0) + 0.7152 * (c?.greenComponent ?? 0) + 0.0722 * (c?.blueComponent ?? 0))
        }
        XCTAssertGreaterThan(luminance(2, 2), 0.99, "the corner is paper white")
        XCTAssertGreaterThan(luminance(rep.pixelsWide - 3, rep.pixelsHigh - 3), 0.99)
        var darkest = 1.0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) { for x in stride(from: 0, to: rep.pixelsWide, by: 2) { darkest = min(darkest, luminance(x, y)) } }
        XCTAssertLessThan(darkest, 0.35, "the text is dark")
    }

    func testCodeCardsAndTaskBoxesAreDrawnWithTheirColoursOnPaper() async throws {
        let out = try await Self.fixtureOutput()
        // Backgrounds are printed (print-color-adjust): some pixel somewhere is the code card's light grey and some is the task accent.
        var sawCard = false, sawAccent = false
        for i in 0..<out.document.pageCount {
            let page = try XCTUnwrap(out.document.page(at: i))
            let image = page.thumbnail(of: NSSize(width: 300, height: 420), for: .mediaBox)
            guard let rep = NSBitmapImageRep(data: image.tiffRepresentation ?? Data()) else { continue }
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    let (r, g, b) = (Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
                    if abs(r - 0xF3) <= 2, abs(g - 0xF3) <= 2, abs(b - 0xF6) <= 2 { sawCard = true }
                    if abs(r - 0x40) <= 14, abs(g - 0x54) <= 14, abs(b - 0xD6) <= 14 { sawAccent = true }
                }
            }
        }
        XCTAssertTrue(sawCard, "the code card's grey was not printed")
        XCTAssertTrue(sawAccent, "the task box's accent colour was not printed")
    }


    /// Syntax highlighting on paper (spec R20–R22): a Swift block printed to a real PDF shows its keyword in the light theme's
    /// keyword colour and a plain name in the code text colour. Read twice: the fill colour PDFKit reports on the page's text, which
    /// is the CSS colour exactly (within one step of 255), and the page drawn into a bitmap, where every inked pixel inside each word's
    /// selection rectangle is counted by which of the two colours it is closer to (an offscreen bitmap never reproduces a colour
    /// exactly; see `DrawingTests.isCloser`).
    func testAHighlightedKeywordIsPrintedInTheKeywordColour() async throws {
        let md = "Intro.\n\n```swift\nreturn plainIdentifierName\n```\n"
        let (html, _) = Self.page(of: md, folder: nil, target: .print)
        XCTAssertTrue(html.contains("<span class=\"tok-keyword\">return</span>"), "the export marks the keyword")
        let renderer = PrintRenderer()
        try await renderer.load(html)
        let window = Self.hostWindow()
        defer { window.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dw-highlight-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await renderer.writePDF(to: url, in: window, jobTitle: "highlight")
        let doc = try XCTUnwrap(PDFDocument(url: url))
        let page = try XCTUnwrap(doc.page(at: 0))
        let text = page.string ?? ""
        let light = Palette.palette(for: .light)
        let keyword = light.tokens[.keyword], plain = light.codeText

        let box = page.bounds(for: .mediaBox), scale: CGFloat = 4
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box.width * scale), pixelsHigh: Int(box.height * scale),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        context.cgContext.setFillColor(NSColor.white.cgColor)
        context.cgContext.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        context.cgContext.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context.cgContext)

        func distance(_ c: NSColor, _ t: RGBA) -> Double {
            let n = t.nsColor.usingColorSpace(.deviceRGB)!
            return Double(abs(c.redComponent - n.redComponent) + abs(c.greenComponent - n.greenComponent) + abs(c.blueComponent - n.blueComponent))
        }
        /// Inked pixels in the word's rectangle: (closer to the keyword colour, closer to the code text colour).
        func ink(of word: String) throws -> (keyword: Int, plain: Int) {
            let range = (text as NSString).range(of: word)
            XCTAssertNotEqual(range.location, NSNotFound, "\(word) is in the PDF's text")
            let rect = try XCTUnwrap(page.selection(for: range)).bounds(for: page)
            var counts = (keyword: 0, plain: 0)
            for py in Int((rect.minY - box.minY) * scale)..<Int((rect.maxY - box.minY) * scale) {
                for px in Int((rect.minX - box.minX) * scale)..<Int((rect.maxX - box.minX) * scale) {
                    guard let c = rep.colorAt(x: px, y: rep.pixelsHigh - 1 - py)?.usingColorSpace(.deviceRGB) else { continue }
                    let k = distance(c, keyword), t = distance(c, plain)
                    guard min(k, t) < 0.3 else { continue }                           // the card, or an anti-aliased edge
                    if k < t { counts.keyword += 1 } else { counts.plain += 1 }
                }
            }
            return counts
        }
        let ret = try ink(of: "return"), name = try ink(of: "plainIdentifierName")
        let attributed = try XCTUnwrap(page.attributedString)
        func printedColour(of word: String) throws -> NSColor {
            let r = (attributed.string as NSString).range(of: word)
            XCTAssertNotEqual(r.location, NSNotFound, "\(word) is in the PDF's text")
            return try XCTUnwrap((attributed.attribute(.foregroundColor, at: r.location, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB), word)
        }
        func same(_ c: NSColor, _ t: RGBA) -> Bool {
            let n = t.nsColor.usingColorSpace(.sRGB)!
            return [abs(c.redComponent - n.redComponent), abs(c.greenComponent - n.greenComponent), abs(c.blueComponent - n.blueComponent)].allSatisfy { $0 <= 1.0 / 255 }
        }
        let returnColour = try printedColour(of: "return"), nameColour = try printedColour(of: "plainIdentifierName")
        XCTAssertTrue(same(returnColour, keyword), "`return` is printed in \(keyword.nsColor), not \(returnColour)")
        XCTAssertTrue(same(nameColour, plain), "the name is printed in \(plain.nsColor), not \(nameColour)")
        XCTAssertGreaterThan(ret.keyword, 50, "the keyword is inked: \(ret)")
        XCTAssertGreaterThan(ret.keyword, ret.plain * 4, "`return` is printed in the keyword colour: \(ret)")
        XCTAssertGreaterThan(name.plain, 50, "the name is inked: \(name)")
        XCTAssertGreaterThan(name.plain, name.keyword * 4, "a plain name keeps the code text colour: \(name)")
    }

    /// A row with a tall cell must stay whole wherever the page break falls: the same table is printed at four vertical offsets.
    func testNoMultiLineTableRowIsCutWhereverThePageBreakFalls() async throws {
        func row(_ i: Int) -> String { String(format: "| Row %03d | code %d | %d<br>middle %03d<br>end of row %03d |\n", i, i, i * 7 % 101, i, i) }
        var table = "| Row | Code | Value |\n|:--|:--:|--:|\n"
        for i in 1...150 { table += row(i) }
        for filler in [3, 9, 15, 21] {
            let md = (0..<filler).map { "Filler paragraph \($0)." }.joined(separator: "\n\n") + "\n\n" + table
            let (html, _) = Self.page(of: md, folder: nil, target: .print)
            let renderer = PrintRenderer()
            try await renderer.load(html)
            let window = Self.hostWindow()
            defer { window.close() }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("dw-rows-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            try await renderer.writePDF(to: url, in: window, jobTitle: "rows")
            let doc = try XCTUnwrap(PDFDocument(url: url))
            let texts = (0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" }
            XCTAssertGreaterThan(doc.pageCount, 3)
            for i in 1...150 {
                let markers = [String(format: "Row %03d", i), String(format: "middle %03d", i), String(format: "end of row %03d", i)]
                let pages = Set(markers.map { m in texts.firstIndex { $0.contains(m) } ?? -1 })
                XCTAssertEqual(pages.count, 1, "row \(i) is cut across pages (offset \(filler)): \(pages)")
            }
        }
    }

    // MARK: R19: headings (as amended: kept with the next block when both fit a page)

    func testNoPageEndsOnAHeadingWhenEachSectionFitsAPage() async throws {
        var md = ""
        for n in 1...150 {
            md += "## Section \(String(format: "%03d", n)) heading\n\n"
            for k in 0..<(1 + (n * 7) % 4) {
                md += "Section \(n) paragraph \(k). " + String(repeating: "Lorem ipsum dolor sit amet. ", count: 3 + (n + k * 5) % 9) + "\n\n"
            }
        }
        let (html, _) = Self.page(of: md, folder: nil, target: .print)
        let renderer = PrintRenderer()
        try await renderer.load(html)
        let window = Self.hostWindow()
        defer { window.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dw-headings-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await renderer.writePDF(to: url, in: window, jobTitle: "headings")
        let doc = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertGreaterThan(doc.pageCount, 10)
        var endings = 0
        for i in 0..<doc.pageCount {
            let lines = (doc.page(at: i)?.string ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if let last = lines.last, last.range(of: #"^Section \d{3} heading$"#, options: .regularExpression) != nil { endings += 1 }
            XCTAssertFalse(lines.isEmpty, "page \(i + 1) is blank")
        }
        XCTAssertEqual(endings, 0, "a heading is the last thing on \(endings) page(s)")
    }

    // MARK: R21: what the print panel would show

    func testThePrintOperationCarriesThePaperSizeAndMarginsWithoutShowingAPanel() async throws {
        let folder = try Self.makeFixtureFolder()
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let markdown = try String(contentsOf: folder.appendingPathComponent("export-demo.md"), encoding: .utf8)
        let (html, _) = Self.page(of: markdown, folder: folder, target: .print)
        let renderer = PrintRenderer()
        try await renderer.load(html)
        let operation = renderer.webView.printOperation(with: PrintRenderer.makePrintInfo())
        let paper = NSPrintInfo.shared.paperSize
        XCTAssertEqual(operation.printInfo.paperSize.width.rounded(), paper.width.rounded())
        XCTAssertEqual(operation.printInfo.paperSize.height.rounded(), paper.height.rounded())
        let margin = (20.0 / 25.4 * 72).rounded()
        XCTAssertEqual(operation.printInfo.topMargin.rounded(), margin)
        XCTAssertEqual(operation.printInfo.bottomMargin.rounded(), margin)
        XCTAssertEqual(operation.printInfo.leftMargin.rounded(), margin)
        XCTAssertEqual(operation.printInfo.rightMargin.rounded(), margin)
        XCTAssertNotNil(operation.view, "the pages come from a view of their own")
        // The page count is not known until the operation runs (the view answers "unknown"), so it is read from the PDF of the same page.
        var range = NSRange(location: 0, length: 0)
        XCTAssertTrue(operation.view?.knowsPageRange(&range) == true)
    }

    // MARK: R19, R15: a figure taller than a page is scaled to fit one, in either orientation

    func testATallImageAndATallDiagramStayOnOnePageInPortraitAndLandscape() async throws {
        let size = NSSize(width: 400, height: 1400)
        let image = NSImage(size: size)
        image.lockFocus(); NSColor(srgbRed: 0, green: 0.2, blue: 1, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill(); image.unlockFocus()
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        let tallSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100%\" viewBox=\"0 0 300 1500\" style=\"max-width:300px\"><rect width=\"300\" height=\"1500\" fill=\"#dd0000\"/></svg>"
        let p = DocumentHTML.prepare("before\n\n![tall](data:image/png;base64,\(png.base64EncodedString()))\n\n```mermaid\nA\n```\n\nafter\n", options: .init(target: .print, documentName: "tall.md"))
        let html = DocumentHTML.assemble(p, images: [p.imageSources[0]: .keep], diagrams: [.svg(tallSVG)]).html

        func pagesWithInk(_ doc: PDFDocument, _ isInk: (NSColor) -> Bool) -> Int {
            var pages = 0
            for i in 0..<doc.pageCount {
                guard let rep = NSBitmapImageRep(data: doc.page(at: i)?.thumbnail(of: NSSize(width: 200, height: 280), for: .mediaBox).tiffRepresentation ?? Data()) else { continue }
                let found = (0..<rep.pixelsHigh).contains { y in stride(from: 0, to: rep.pixelsWide, by: 2).contains { x in rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB).map(isInk) ?? false } }
                if found { pages += 1 }
            }
            return pages
        }
        defer { NSPrintInfo.shared.orientation = .portrait }
        for orientation in [NSPrintInfo.PaperOrientation.portrait, .landscape] {
            NSPrintInfo.shared.orientation = orientation
            let renderer = PrintRenderer()
            try await renderer.load(html)
            let window = Self.hostWindow()
            defer { window.close() }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("dw-tall-\(UUID().uuidString).pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            try await renderer.writePDF(to: url, in: window, jobTitle: "tall")
            let doc = try XCTUnwrap(PDFDocument(url: url))
            let name = orientation == .portrait ? "portrait" : "landscape"
            XCTAssertEqual(pagesWithInk(doc) { $0.blueComponent - $0.redComponent > 0.4 }, 1, "the tall image is cut across pages in \(name)")
            XCTAssertEqual(pagesWithInk(doc) { $0.redComponent - $0.blueComponent > 0.4 }, 1, "the tall diagram is cut across pages in \(name)")
        }
    }

    // MARK: R19 (review finding 2): an image with a width of its own is scaled to fit, not squashed

    func testATallImageWithAWidthAttributeKeepsItsShapeOnPaper() async throws {
        let size = NSSize(width: 400, height: 1400)
        let image = NSImage(size: size)
        image.lockFocus(); NSColor(srgbRed: 0, green: 0.2, blue: 1, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill(); image.unlockFocus()
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        let p = DocumentHTML.prepare("<img src=\"data:image/png;base64,\(png.base64EncodedString())\" width=\"500\">\n", options: .init(target: .print, documentName: "w.md"))
        let html = DocumentHTML.assemble(p, images: [p.imageSources[0]: .keep], diagrams: []).html
        XCTAssertTrue(html.contains("width=\"500\""), "the sanitiser keeps the width")
        let renderer = PrintRenderer()
        try await renderer.load(html)
        let window = Self.hostWindow()
        defer { window.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dw-width-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try await renderer.writePDF(to: url, in: window, jobTitle: "width")
        let doc = try XCTUnwrap(PDFDocument(url: url))
        // The blue area's shape on the page that has it: 400 by 1400 pixels is a narrow strip; squashed to the 15 cm cap at the 500-pixel
        // width it would be nearly square.
        var box: (minX: Int, maxX: Int, minY: Int, maxY: Int)?
        for i in 0..<doc.pageCount {
            guard let rep = NSBitmapImageRep(data: doc.page(at: i)?.thumbnail(of: NSSize(width: 300, height: 420), for: .mediaBox).tiffRepresentation ?? Data()) else { continue }
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.blueComponent - c.redComponent > 0.4 else { continue }
                    box = (min(box?.minX ?? x, x), max(box?.maxX ?? x, x), min(box?.minY ?? y, y), max(box?.maxY ?? y, y))
                }
            }
        }
        let found = try XCTUnwrap(box, "the image is on no page")
        let ratio = Double(found.maxX - found.minX + 1) / Double(found.maxY - found.minY + 1)
        XCTAssertEqual(ratio, 400.0 / 1400.0, accuracy: 0.06, "the image is squashed (width over height \(ratio))")
    }

    // MARK: R25: an image that cannot be loaded is its alt text

    func testAnImageThatFailsToLoadBecomesItsAltText() async throws {
        let renderer = PrintRenderer()
        try await renderer.load("<!doctype html><p>text</p><img id=\"a\" src=\"https://no-such-host.invalid/logo.png\" alt=\"remote logo\"><img src=\"https://no-such-host.invalid/x/photo.png?w=1\">")
        let reply = try await renderer.webView.evaluateJavaScript("JSON.stringify({images: document.images.length, notes: Array.from(document.querySelectorAll('.dw-missing')).map(e => e.textContent)})") as? String
        let result = try XCTUnwrap(reply).data(using: .utf8).flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        XCTAssertEqual(result?["images"] as? Int, 0, "no broken-image icons")
        XCTAssertEqual(result?["notes"] as? [String], ["remote logo", "photo.png"], "the alt text, or the file name without one")
    }

    func testAnEmbeddedImageIsNeverSwappedForText() async throws {
        let renderer = PrintRenderer()
        // An SVG with no intrinsic size reports a natural width of 0 in some engines; it is still a good image.
        let svg = "data:image/svg+xml;base64," + Data("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\"/></svg>".utf8).base64EncodedString()
        try await renderer.load("<!doctype html><img src=\"\(svg)\" alt=\"icon\">")
        let count = try await renderer.webView.evaluateJavaScript("document.images.length") as? Int
        XCTAssertEqual(count, 1)
    }

    // MARK: R28: the web view is locked down

    func testAScriptInThePageDoesNotRun() async throws {
        let renderer = PrintRenderer()
        try await renderer.load("<!doctype html><title>before</title><script>document.title = 'ran'</script><p id=\"x\">hi</p>")
        let title = try await renderer.webView.evaluateJavaScript("document.title") as? String
        XCTAssertEqual(title, "before")
    }

    func testAMetaRefreshAndALinkClickDoNotNavigate() async throws {
        let renderer = PrintRenderer()
        try await renderer.load("<!doctype html><meta http-equiv=\"refresh\" content=\"0;url=https://example.com/\"><a id=\"a\" href=\"https://example.com/other\">go</a>")
        _ = try? await renderer.webView.evaluateJavaScript("document.getElementById('a').click()")
        try await Task.sleep(nanoseconds: 800_000_000)
        let scheme = renderer.webView.url?.scheme
        XCTAssertTrue(scheme == nil || scheme == "about", "navigated to \(String(describing: renderer.webView.url))")
        let text = try await renderer.webView.evaluateJavaScript("document.getElementById('a') ? document.getElementById('a').textContent : 'gone'") as? String
        XCTAssertEqual(text, "go", "the page was not replaced")
    }

    func testThePageCannotReadLocalFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-secret-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!.write(to: dir.appendingPathComponent("s.png"))
        let renderer = PrintRenderer()
        try await renderer.load("<!doctype html><img src=\"file://\(dir.path)/s.png\" alt=\"secret picture\"><p>x</p>")
        let reply = try await renderer.webView.evaluateJavaScript("JSON.stringify({images: document.images.length, notes: Array.from(document.querySelectorAll('.dw-missing')).map(e => e.textContent)})") as? String
        let result = try XCTUnwrap(reply).data(using: .utf8).flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        XCTAssertEqual(result?["images"] as? Int, 0, "a file: image is not loaded by the print web view")
        XCTAssertEqual(result?["notes"] as? [String], ["secret picture"], "it is its alt text instead")
    }
}


/// The controller: phases, the preparing flag, the text it works from, failure and the left-out sheet (R2 to R5, R15, R16, R24 to R26).
@MainActor
final class DocumentOutputControllerTests: XCTestCase {
    /// A controller wired to recorders instead of panels.
    @MainActor final class Rig {
        let controller = DocumentOutputController()
        var text = "# Title\n\nBody text.\n"
        var fileURL: URL?
        var displayName = "Untitled"
        var events: [String] = []
        var destination: URL?
        var asked: [(kind: DocumentOutputController.Kind, name: String, directory: URL?)] = []
        var errors: [(String, String)] = []
        var sheets: [[String]] = []
        var diagramCalls: [String] = []
        var window: NSWindow?

        // The controller's work can outlive a test that failed or timed out, so the seams hold the rig weakly: a late callback does
        // nothing, where `unowned` would crash the whole test process and hide every test after it.
        init() {
            controller.snapshot = { [weak self] in
                self.map { .init(text: $0.text, fileURL: $0.fileURL, displayName: $0.displayName) } ?? .init(text: "", fileURL: nil, displayName: "Untitled")
            }
            controller.hostWindow = { [weak self] in self?.window }
            controller.chooseDestination = { [weak self] kind, name, directory in
                guard let self else { return nil }
                events.append("panel:\(kind)")
                asked.append((kind, name, directory))
                return destination
            }
            controller.presentError = { [weak self] title, message in
                guard let self else { return }
                events.append("error"); errors.append((title, message))
            }
            controller.presentOmissions = { [weak self] lines in
                guard let self else { return }
                events.append("sheet"); sheets.append(lines)
            }
            controller.renderDiagram = { [weak self] source in
                guard let self else { return .svg("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1\" height=\"1\"/>") }
                diagramCalls.append(source)
                return .svg("<svg xmlns=\"http://www.w3.org/2000/svg\" id=\"dwm\(diagramCalls.count)\" width=\"40\" height=\"20\" viewBox=\"0 0 40 20\"><rect width=\"40\" height=\"20\"/></svg>")
            }
            controller.diagramTimeout = 2
        }

        /// Waits until the command that was started has finished, and fails the test (rather than letting it go on) if it has not.
        func finish(timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) async {
            let done = await waitUntil(timeout: timeout) { !controller.isPreparing }
            if !done { XCTFail("the command was still preparing after \(Int(timeout)) s", file: file, line: line) }
        }
    }

    private func temporaryFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-ctl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: R3: the text the editor holds

    func testTheOutputIsMadeFromTheTextAsItIsAndNotFromTheFileOnDisk() async throws {
        let dir = try temporaryFolder()
        let file = dir.appendingPathComponent("notes.md")
        try "# From disk\n\nDISK TEXT\n".write(to: file, atomically: true, encoding: .utf8)
        let rig = Rig()
        rig.fileURL = file
        rig.displayName = "notes.md"
        rig.text = "# Unsaved edit\n\nUNSAVED TEXT\n"
        let made = try await rig.controller.makeHTML()
        let html = try XCTUnwrap(made)
        XCTAssertTrue(html.html.contains("UNSAVED TEXT"))
        XCTAssertFalse(html.html.contains("DISK TEXT"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# From disk\n\nDISK TEXT\n", "the file on disk is untouched")
    }

    func testAnUntitledDocumentIsOutputAsItStands() async throws {
        let rig = Rig()
        rig.text = "Just typed.\n"
        let made = try await rig.controller.makeHTML()
        let html = try XCTUnwrap(made)
        XCTAssertTrue(html.html.contains("<p>Just typed.</p>"))
        XCTAssertTrue(html.html.contains("<title>Untitled</title>"))
    }

    func testAnEditMadeAfterTheCommandWasChosenIsNotInTheFile() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.destination = dir.appendingPathComponent("out.html")
        rig.text = "BEFORE\n"
        rig.controller.exportHTML()
        rig.text = "AFTER\n"        // typed while it prepares
        await rig.finish()
        let written = try String(contentsOf: dir.appendingPathComponent("out.html"), encoding: .utf8)
        XCTAssertTrue(written.contains("BEFORE"))
        XCTAssertFalse(written.contains("AFTER"))
    }

    // MARK: R25: phases and the preparing flag

    func testThePanelComesOnlyAfterPreparingAndTheFlagIsHeldUntilTheEnd() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.destination = dir.appendingPathComponent("a.html")
        rig.text = "```mermaid\ngraph TD\n```\n"
        var flagWhenAsked: Bool?
        rig.controller.chooseDestination = { [weak rig] kind, name, directory in
            flagWhenAsked = rig?.controller.isPreparing
            rig?.events.append("panel")
            return rig?.destination
        }
        XCTAssertFalse(rig.controller.isPreparing)
        rig.controller.exportHTML()
        XCTAssertTrue(rig.controller.isPreparing, "disabled from the moment it is chosen")
        await rig.finish()
        XCTAssertEqual(rig.diagramCalls.count, 1, "the diagram was rendered before the panel")
        XCTAssertEqual(flagWhenAsked, true)
        XCTAssertFalse(rig.controller.isPreparing)
        XCTAssertEqual(rig.events, ["panel"])
    }

    func testASecondCommandIsRefusedWhilePreparing() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.destination = dir.appendingPathComponent("a.html")
        rig.controller.exportHTML()
        rig.controller.exportHTML()
        rig.controller.exportPDF()
        rig.controller.printDocument()
        await rig.finish()
        XCTAssertEqual(rig.events, ["panel:html"], "one command ran")
        XCTAssertEqual(rig.asked.count, 1)
    }

    func testAnotherCommandCanStartOnceTheFirstHasFinished() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.destination = dir.appendingPathComponent("a.html")
        rig.controller.exportHTML()
        await rig.finish()
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertEqual(rig.asked.count, 2)
    }

    func testControllersAreIndependentPerWindow() async throws {
        let a = Rig(), b = Rig()
        a.controller.exportHTML()
        XCTAssertTrue(a.controller.isPreparing)
        XCTAssertFalse(b.controller.isPreparing, "another window is unaffected")
        await a.finish()
    }

    func testClosingTheWindowWhilePreparingDropsTheWork() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.destination = dir.appendingPathComponent("never.html")
        rig.controller.exportHTML()
        rig.controller.markWindowClosed()
        await rig.finish()
        XCTAssertEqual(rig.events, [], "no panel, no error, no sheet")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("never.html").path))
    }

    // MARK: R24: the save panel

    func testTheSavePanelIsAskedForTheRightNameTypeAndFolder() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.fileURL = dir.appendingPathComponent("My Notes.md")
        rig.displayName = "My Notes.md"
        rig.destination = dir.appendingPathComponent("o.html")
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertEqual(rig.asked.first?.kind, .html)
        XCTAssertEqual(rig.asked.first?.name, "My Notes.html")
        XCTAssertEqual(rig.asked.first?.directory?.standardizedFileURL.path, dir.standardizedFileURL.path)
    }

    func testAnUntitledDocumentIsCalledUntitledAndHasNoFolder() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.destination = dir.appendingPathComponent("o.html")
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertEqual(rig.asked.first?.name, "Untitled.html")
        XCTAssertNil(rig.asked.first?.directory)
    }

    func testCancellingTheSavePanelWritesNothingAndShowsNothing() async throws {
        let rig = Rig()
        rig.destination = nil
        rig.text = "![gone](missing.png)\n"
        rig.fileURL = URL(fileURLWithPath: "/tmp/x/doc.md")
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertEqual(rig.events, ["panel:html"])
        XCTAssertEqual(rig.sheets.count, 0, "no sheet when the person cancelled")
    }

    // MARK: R26: failure

    func testAnUnwritableDestinationGivesAnAlertAndLeavesNoFile() async throws {
        let rig = Rig()
        rig.destination = URL(fileURLWithPath: "/nonexistent-dir-\(UUID().uuidString)/out.html")
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertEqual(rig.errors.count, 1)
        XCTAssertEqual(rig.errors.first?.0, "Couldn't export")
        XCTAssertFalse((rig.errors.first?.1 ?? "").isEmpty, "the system's reason is shown")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.destination!.path))
        XCTAssertEqual(rig.sheets.count, 0)
    }

    func testAFailedWriteLeavesAnExistingFileAlone() async throws {
        let dir = try temporaryFolder()
        let existing = dir.appendingPathComponent("keep.html")
        try "ORIGINAL".write(to: existing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        let rig = Rig()
        rig.destination = existing
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertEqual(rig.errors.first?.0, "Couldn't export")
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "ORIGINAL")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(leftovers, ["keep.html"], "no partial file beside it")
    }

    // MARK: R16: the sheet

    func testTheSheetListsWhatWasLeftOutAfterTheFileIsWritten() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.fileURL = dir.appendingPathComponent("doc.md")
        rig.destination = dir.appendingPathComponent("out.html")
        rig.text = "![a](missing.png) ![b](http://example.com/a.png) ![c](https://example.com/c.png)\n"
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertEqual(rig.events, ["panel:html", "sheet"], "the sheet comes after the panel, once")
        XCTAssertEqual(rig.sheets, [["missing.png (file not found)", "http://example.com/a.png (http images are not allowed)"]])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("out.html").path))
    }

    func testNoSheetWhenNothingWasLeftOut() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.destination = dir.appendingPathComponent("out.html")
        rig.text = "![c](https://example.com/c.png)\n"
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertEqual(rig.events, ["panel:html"])
    }

    // MARK: R15: diagrams and the time limit

    func testADiagramThatFailsIsANoteAndTheExportSucceeds() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.controller.renderDiagram = { _ in .failed(reason: "Parse error on line 2") }
        rig.text = "```mermaid\ngraph TD\n  A --> ((\n```\n"
        rig.destination = dir.appendingPathComponent("o.html")
        rig.controller.exportHTML()
        await rig.finish()
        let html = try String(contentsOf: rig.destination!, encoding: .utf8)
        XCTAssertTrue(html.contains("Diagram could not be rendered: Parse error on line 2"))
        XCTAssertTrue(html.contains("A --&gt; (("))
        XCTAssertEqual(rig.errors.count, 0)
    }

    func testARendererThatNeverAnswersTimesOutAndTheRestAreNotAttempted() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        var calls = 0
        rig.controller.renderDiagram = { _ in
            calls += 1
            try? await Task.sleep(nanoseconds: 3_600_000_000_000)   // an hour: it never returns in this test
            return .svg("<svg/>")
        }
        rig.controller.diagramTimeout = 0.4
        rig.text = "```mermaid\nA\n```\n\n```mermaid\nB\n```\n\n```mermaid\nC\n```\n"
        rig.destination = dir.appendingPathComponent("o.html")
        let started = Date()
        rig.controller.exportHTML()
        await rig.finish()
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "it did not wait for the stuck renderer")
        XCTAssertEqual(calls, 1, "after the first timeout the others are not attempted")
        let html = try String(contentsOf: rig.destination!, encoding: .utf8)
        XCTAssertTrue(html.contains("Diagram could not be rendered: timed out"))
        XCTAssertEqual(html.components(separatedBy: "Diagram could not be rendered: renderer not responding").count - 1, 2)
        XCTAssertTrue(html.contains("<pre><code>B</code></pre>") && html.contains("<pre><code>C</code></pre>"))
    }

    // MARK: R4, R5: the editor is not involved

    func testOutputIsByteIdenticalWhateverTheWindowLooksLikeAndTheDocumentIsNotTouched() async throws {
        let text = "# Title\n\n## Section\n\nBody with **bold** and ==mark==.\n\n- [x] done\n- [ ] todo\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"
        let plain = EditorHarness(text: text, dark: false)
        let styled = EditorHarness(text: text, dark: true)
        let mocha = EditorSettings(font: .avenirNext, size: 21, lineHeight: 1.8, width: 560, spellCheck: true, lightTheme: ThemeCatalog.defaultLightID, darkTheme: "catppuccin-mocha")
        styled.coordinator.update(text: text, settings: mocha)
        styled.coordinator.setSourceMode(true)
        styled.coordinator.foldAll()
        styled.select(3, 4)

        func make(_ h: EditorHarness) async throws -> String {
            let rig = Rig()
            rig.controller.snapshot = { .init(text: h.textView.string, fileURL: nil, displayName: "doc.md") }
            let made = try await rig.controller.makeHTML()
            return try XCTUnwrap(made).html
        }
        let before = (string: styled.textView.string, selection: styled.textView.selectedRange(), canUndo: styled.textView.undoManager?.canUndo,
                      folds: styled.coordinator.foldState, source: styled.coordinator.sourceMode)
        let a = try await make(plain)
        let b = try await make(styled)
        XCTAssertEqual(a, b, "byte for byte")
        XCTAssertEqual(styled.textView.string, before.string)
        XCTAssertEqual(styled.textView.selectedRange(), before.selection)
        XCTAssertEqual(styled.textView.undoManager?.canUndo, before.canUndo)
        XCTAssertEqual(styled.coordinator.foldState, before.folds)
        XCTAssertEqual(styled.coordinator.sourceMode, before.source)
        XCTAssertEqual(styled.box.value, text)
    }

    // MARK: The three real outputs through the controller

    func testExportAsPDFThroughTheControllerWritesAValidFile() async throws {
        let dir = try temporaryFolder()
        let rig = Rig()
        rig.window = PrintRendererTests.hostWindow()
        defer { rig.window?.close() }
        rig.displayName = "doc.md"
        rig.text = "# Title\n\nSome text in a PDF.\n"
        rig.destination = dir.appendingPathComponent("doc.pdf")
        rig.controller.exportPDF()
        await rig.finish()
        XCTAssertEqual(rig.events, ["panel:pdf"])
        XCTAssertEqual(rig.asked.first?.name, "doc.pdf")
        XCTAssertTrue(try Data(contentsOf: rig.destination!).starts(with: Data("%PDF-".utf8)))
        XCTAssertEqual(rig.errors.count, 0)
    }

    func testAnUnwritablePDFDestinationGivesAnAlertAndLeavesNoFile() async throws {
        let rig = Rig()
        rig.window = PrintRendererTests.hostWindow()
        defer { rig.window?.close() }
        rig.destination = URL(fileURLWithPath: "/nonexistent-dir-\(UUID().uuidString)/out.pdf")
        rig.controller.exportPDF()
        await rig.finish()
        XCTAssertEqual(rig.errors.first?.0, "Couldn't export")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.destination!.path))
    }

    func testPrintShowsThePanelOnceAndTheSheetOnlyIfThePrintWentThrough() async throws {
        for succeeds in [true, false] {
            let rig = Rig()
            rig.window = PrintRendererTests.hostWindow()
            defer { rig.window?.close() }
            rig.fileURL = URL(fileURLWithPath: "/tmp/nowhere/doc.md")
            rig.text = "![x](missing.png)\n"
            var panels = 0
            rig.controller.runPrintPanel = { _, _, _ in panels += 1; return succeeds }
            rig.controller.printDocument()
            await rig.finish()
            XCTAssertEqual(panels, 1)
            XCTAssertEqual(rig.sheets.count, succeeds ? 1 : 0, succeeds ? "sent: the sheet shows" : "cancelled: nothing shows")
            XCTAssertEqual(rig.errors.count, 0)
        }
    }

    /// Final review #3: the export has a render thread of its own, so a busy editor (its thread held here by a test job)
    /// cannot make an export's diagrams wait or time out.
    func testTheExportRendersWhileTheEditorsRenderThreadIsBusy() async throws {
        let gate = DispatchSemaphore(value: 0)
        let released = Recorded(false)
        func release() { if !released.value { released.value = true; gate.signal() } }
        addTeardownBlock { MainActor.assumeIsolated { release() } }
        DiagramRenderer.shared.runOnRenderThread { gate.wait() }
        // A safety net: if the export did queue behind the editor, it is let through after 10 s and the test fails on time.
        let net = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            release()
        }
        let started = Date()
        let outcome = await DocumentOutputController.renderNatively("flowchart LR\n  E\(UUID().uuidString.prefix(6)) --> F")
        let elapsed = Date().timeIntervalSince(started)
        let wasHeld = released.value
        net.cancel()
        release()
        guard case .svg(let svg) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(svg.contains("<svg"))
        XCTAssertFalse(wasHeld, "the export waited for the editor's render thread (\(elapsed) s)")
        XCTAssertLessThan(elapsed, 5)
    }

    func testTheHTMLFileLoadsInAFreshWebViewWithEveryImageAndDiagram() async throws {
        let folder = try PrintRendererTests.makeFixtureFolder()
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let rig = Rig()
        rig.controller.renderDiagram = { await DocumentOutputController.renderNatively($0) }
        rig.controller.diagramTimeout = 30
        rig.fileURL = folder.appendingPathComponent("export-demo.md")
        rig.displayName = "export-demo.md"
        rig.text = try String(contentsOf: folder.appendingPathComponent("export-demo.md"), encoding: .utf8)
        let out = folder.appendingPathComponent("export-demo.html")
        let omissions = try await rig.controller.writeHTML(to: out)
        XCTAssertEqual(Set(omissions.map(\.source)), ["missing.png", "big.png", "http://example.com/a.png"], "exactly the three images Fixture P cannot include")
        XCTAssertEqual(omissions.first { $0.source == "big.png" }?.reason, .tooLarge)

        let html = try String(contentsOf: out, encoding: .utf8)
        for forbidden in ["<script", "onerror", "javascript:", "Secret front matter"] { XCTAssertFalse(html.lowercased().contains(forbidden.lowercased()), forbidden) }
        XCTAssertTrue(html.hasPrefix("<!doctype html>\n<html>\n<head>\n<meta http-equiv=\"Content-Security-Policy\""))

        // A new web view with no base URL, the way a browser on another Mac would open it: nothing refers to this Mac.
        let loader = PrintRenderer()
        try await loader.load(html)
        let script = "JSON.stringify({embedded: Array.from(document.images).filter(i => i.src.startsWith('data:')).map(i => i.naturalWidth), diagrams: document.querySelectorAll('.dw-diagram svg').length, notes: document.querySelectorAll('.dw-note').length})"
        let reply = try await loader.webView.evaluateJavaScript(script) as? String
        let result = try XCTUnwrap(reply).data(using: .utf8).flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let embedded = try XCTUnwrap(result?["embedded"] as? [Int])
        XCTAssertEqual(embedded.count, 4, "local.png (three times) and local.svg, all as data URIs")
        XCTAssertTrue(embedded.allSatisfy { $0 > 0 }, "every embedded image decodes: \(embedded)")
        XCTAssertEqual(result?["diagrams"] as? Int, 2, "the two good diagrams are inline SVG")
        XCTAssertEqual(result?["notes"] as? Int, 2, "the broken one and the journey are each a note above their source")
        XCTAssertTrue(html.contains("<p class=\"dw-note\">Downwrite cannot draw journey diagrams yet.</p>\n<pre><code>journey\n"), "R20")
        XCTAssertTrue(html.contains("<p class=\"dw-note\">Diagram could not be rendered: Unknown diagram type"), "the syntax error")
        XCTAssertEqual(html.components(separatedBy: "@font-face").count - 1, 4, "the four Inter faces, once")
        let fonts = try await loader.webView.evaluateJavaScript("Array.from(document.fonts).filter(f => f.family.replace(/\"/g, '') === 'Inter' && f.status === 'loaded').length") as? Int
        XCTAssertGreaterThanOrEqual(fonts ?? 0, 1, "the page's policy lets the embedded Inter load")
    }

    // MARK: Native diagrams (mermaid-native R13, R20 to R22)

    /// The default seam draws natively: a picture, an unsupported type and a syntax error each give their outcome.
    func testTheDefaultRendererDrawsNativelyAndMapsEveryResult() async throws {
        let controller = DocumentOutputController()   // the real default seam
        let drawn = await controller.renderDiagram("flowchart LR\n  A[Start] --> B[End]")
        guard case .svg(let svg) = drawn else { return XCTFail("\(drawn)") }
        XCTAssertTrue(svg.hasPrefix("<svg") && svg.contains("Start"), String(svg.prefix(200)))
        let page = DocumentOutputController.exportDiagramTheme.resolvedColors.page
        XCTAssertEqual(page, Palette.palette(for: .light).diagramTheme().resolvedColors.page, "the light page")
        let journey = await controller.renderDiagram("journey\n  title Day\n  section Work\n    Tea: 5: Me")
        XCTAssertEqual(journey, .unsupported(kind: "journey"))
        let broken = await controller.renderDiagram("flowchat TD\n  A --> B")
        guard case .failed(let reason) = broken else { return XCTFail("\(broken)") }
        XCTAssertTrue(reason.contains("Unknown diagram type"), reason)
    }

    /// The default seam leaves the work to the renderer's thread: the main thread keeps running while a large diagram is drawn.
    func testTheDefaultRendererDoesNotBlockTheMainThread() async throws {
        let controller = DocumentOutputController()
        // A chain the cache has never seen (the comment makes the source new).
        let source = "%% \(UUID().uuidString)\nflowchart TD\n" + (0..<400).map { "  N\($0) --> N\($0 + 1)" }.joined(separator: "\n")
        var running = true
        var longest = 0.0
        var beats = 0
        let heartbeat = Task { @MainActor in
            var last = Date()
            while running {
                try? await Task.sleep(nanoseconds: 5_000_000)
                let now = Date()
                longest = max(longest, now.timeIntervalSince(last) - 0.005)
                last = now
                beats += 1
            }
        }
        let started = Date()
        let outcome = await controller.renderDiagram(source)
        let took = Date().timeIntervalSince(started)
        running = false
        await heartbeat.value
        guard case .svg = outcome else { return XCTFail("\(outcome)") }
        print("TIMING: export diagram render \(String(format: "%.3f", took)) s, longest main-thread stall \(Int(longest * 1000)) ms, \(beats) beats")
        XCTAssertGreaterThan(took, 0.05, "the render is long enough to tell")
        XCTAssertLessThan(longest, max(0.05, took / 2), "the main thread was blocked for \(longest) s of a \(took) s render")
    }

    /// R13: the export draws in the light theme whatever the window shows; the same document from a light window, a dark one and one in
    /// an imported theme (and with the whole app dark) is the same bytes, fonts included.
    func testDiagramsExportTheSameBytesFromALightADarkAndAnImportedThemeWindow() async throws {
        let scratch = try temporaryFolder()
        let saved = ThemeStore.shared.directory
        defer { ThemeStore.shared.directory = saved; ThemeStore.shared.reload() }
        ThemeStore.shared.directory = scratch.appendingPathComponent("Themes", isDirectory: true)
        ThemeStore.shared.reload()
        let file = scratch.appendingPathComponent("orchid.json")
        try "{\"name\": \"Orchid\", \"type\": \"dark\", \"colors\": {\"editor.background\": \"#14101f\", \"editor.foreground\": \"#e0d0ff\"}}"
            .write(to: file, atomically: true, encoding: .utf8)
        let imported = try ThemeStore.shared.importTheme(from: file).theme
        XCTAssertNotEqual(imported.palette.background, Palette.palette(for: .light).background)

        let text = "# Diagrams\n\n```mermaid\nflowchart LR\n  A[Start] --> B{Choice}\n```\n\n```mermaid\npie\n  \"Dogs\" : 3\n  \"Cats\" : 1\n```\n\n"
            + "```mermaid\njourney\n  title Day\n```\n\n```mermaid\nflowchat TD\n```\n"
        let light = EditorHarness(text: text, dark: false)
        let dark = EditorHarness(text: text, dark: true)
        dark.coordinator.update(text: text, settings: EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.5, width: 700, lightTheme: ThemeCatalog.defaultLightID, darkTheme: "catppuccin-mocha"))
        let orchid = EditorHarness(text: text, dark: true)
        orchid.coordinator.update(text: text, settings: EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.5, width: 700, lightTheme: ThemeCatalog.defaultLightID, darkTheme: imported.id))
        // (The harness windows are closed by `WindowSweeper` when the test ends.)

        func make(_ h: EditorHarness, appDark: Bool = false) async throws -> String {
            let saved = NSApp.appearance
            if appDark { NSApp.appearance = NSAppearance(named: .darkAqua) }
            defer { NSApp.appearance = saved }
            DiagramRenderer.shared.clearCache()
            let controller = DocumentOutputController()
            controller.snapshot = { .init(text: h.textView.string, fileURL: nil, displayName: "doc.md") }
            let made = try await controller.makeHTML()
            return try XCTUnwrap(made).html
        }
        let a = try await make(light)
        let b = try await make(dark, appDark: true)
        let c = try await make(orchid, appDark: true)
        XCTAssertEqual(a, b, "a dark window exports the same bytes")
        XCTAssertEqual(a, c, "an imported theme exports the same bytes")
        XCTAssertEqual(a.components(separatedBy: "<div class=\"dw-diagram\"><svg").count - 1, 2)
        XCTAssertTrue(a.contains(Palette.palette(for: .light).diagramTheme().resolvedColors.nodeFill.hex), "drawn in the light theme")
        XCTAssertTrue(a.contains("Downwrite cannot draw journey diagrams yet."))
        XCTAssertEqual(a.components(separatedBy: "@font-face").count - 1, 4)
        print("EXPORT-SIZE: R13 document \(a.utf8.count) bytes")
    }

    /// The fixture's HTML with and without the font block (the plan's record of what the embed costs).
    func testTheFontBlockCostOfFixtureP() async throws {
        let folder = try PrintRendererTests.makeFixtureFolder()
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let text = try String(contentsOf: folder.appendingPathComponent("export-demo.md"), encoding: .utf8)
        func make(fonts: Bool) async throws -> String {
            let controller = DocumentOutputController()
            if !fonts { controller.diagramFonts = { [] } }
            controller.snapshot = { .init(text: text, fileURL: folder.appendingPathComponent("export-demo.md"), displayName: "export-demo.md") }
            let made = try await controller.makeHTML()
            return try XCTUnwrap(made).html
        }
        let with = try await make(fonts: true), without = try await make(fonts: false)
        print("EXPORT-SIZE: Fixture P \(with.utf8.count) bytes with the font block, \(without.utf8.count) without")
        XCTAssertGreaterThan(with.utf8.count - without.utf8.count, 100_000)
        XCTAssertLessThan(with.utf8.count - without.utf8.count, 150_000, "the embed stays under the plan's 150 KB")
    }

    /// R22: on paper, every drawn type is there as selectable text in the embedded Inter, and a tall diagram stays on one page.
    func testEveryDrawnTypeIsSelectableTextInInterOnPaperAndATallDiagramFitsAPage() async throws {
        let sources: [(label: String, source: String)] = [
            ("Flowalpha", "flowchart LR\n  A[Flowalpha] --> B[Flowbeta]"),
            ("Seqalice", "sequenceDiagram\n  Seqalice->>Seqbob: Hello"),
            ("Classanimal", "classDiagram\n  class Classanimal {\n    +name\n  }\n  Classanimal <|-- Classduck"),
            ("Stateidle", "stateDiagram-v2\n  [*] --> Stateidle\n  Stateidle --> Staterun"),
            ("ERCUSTOMER", "erDiagram\n  ERCUSTOMER ||--o{ ERORDER : places"),
            ("Xyrevenue", "xychart-beta\n  title \"Sales\"\n  x-axis [jan, feb, mar]\n  y-axis \"Xyrevenue\" 0 --> 100\n  bar [30, 60, 90]"),
            ("Piedogs", "pie\n  \"Piedogs\" : 3\n  \"Piecats\" : 1"),
            ("Gantttask", "gantt\n  dateFormat YYYY-MM-DD\n  section Work\n    Gantttask :a1, 2026-01-01, 10d"),
            ("Mindroot", "mindmap\n  Mindroot\n    Mindleaf"),
            ("Timeperiod", "timeline\n  Timeperiod : Timeevent"),
        ]
        let tall = "flowchart TD\n" + (0..<30).map { "  T\($0)[Tallnode\($0)] --> T\($0 + 1)[Tallnode\($0 + 1)]" }.joined(separator: "\n")
        let text = "# Every type\n\n" + sources.map { "```mermaid\n\($0.source)\n```\n" }.joined(separator: "\n")
            + "\n## Tall\n\nbefore\n\n```mermaid\n\(tall)\n```\n\nafter\n"

        defer { NSPrintInfo.shared.orientation = .portrait }
        for orientation in [NSPrintInfo.PaperOrientation.portrait, .landscape] {
            NSPrintInfo.shared.orientation = orientation
            let name = orientation == .portrait ? "portrait" : "landscape"
            let controller = DocumentOutputController()
            controller.snapshot = { .init(text: text, fileURL: nil, displayName: "types.md") }
            let window = PrintRendererTests.hostWindow()
            defer { window.close() }
            controller.hostWindow = { window }
            let url = try temporaryFolder().appendingPathComponent("types.pdf")
            try await controller.writePDF(to: url)
            let pdf = try XCTUnwrap(PDFDocument(url: url))
            let pages = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
            let all = pages.joined(separator: "\n")
            for (label, _) in sources { XCTAssertTrue(all.contains(label), "\(label) is not selectable text in \(name)") }
            let first = pages.firstIndex { $0.contains("Tallnode0") }, last = pages.firstIndex { $0.contains("Tallnode30") }
            XCTAssertNotNil(first, name)
            XCTAssertEqual(first, last, "the tall diagram is cut across pages in \(name)")
            let fonts = Self.fontNames(in: try XCTUnwrap(CGPDFDocument(url as CFURL)))
            print("PDF-FONTS (\(name)): \(fonts.sorted().joined(separator: ", "))")
            XCTAssertTrue(fonts.contains { $0.hasSuffix("Inter-Regular") || $0.hasSuffix("Inter-Medium") || $0.hasSuffix("Inter-SemiBold") || $0.hasSuffix("Inter-Bold") },
                          "the bundled Inter is embedded: \(fonts.sorted())")
        }
    }

    /// Every `BaseFont` in a PDF's page resources, form XObjects included.
    static func fontNames(in pdf: CGPDFDocument) -> Set<String> {
        var names = Set<String>()
        func name(_ dict: CGPDFDictionaryRef, _ key: String) -> String? {
            var value: UnsafePointer<CChar>?
            return CGPDFDictionaryGetName(dict, key, &value) ? value.map { String(cString: $0) } : nil
        }
        func visit(resources: CGPDFDictionaryRef, depth: Int) {
            guard depth < 8 else { return }
            var fonts: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts {
                CGPDFDictionaryApplyBlock(fonts, { _, object, _ in
                    var font: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(object, .dictionary, &font), let font, let base = name(font, "BaseFont") { names.insert(base) }
                    return true
                }, nil)
            }
            var xobjects: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects {
                CGPDFDictionaryApplyBlock(xobjects, { _, object, _ in
                    var stream: CGPDFStreamRef?
                    if CGPDFObjectGetValue(object, .stream, &stream), let stream, let dict = CGPDFStreamGetDictionary(stream) {
                        var inner: CGPDFDictionaryRef?
                        if CGPDFDictionaryGetDictionary(dict, "Resources", &inner), let inner { visit(resources: inner, depth: depth + 1) }
                    }
                    return true
                }, nil)
            }
        }
        guard pdf.numberOfPages > 0 else { return names }
        for i in 1...pdf.numberOfPages {
            guard let page = pdf.page(at: i)?.dictionary else { continue }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources { visit(resources: resources, depth: 0) }
        }
        return names
    }

    // MARK: DW-002 R24: a pasted image is in the output

    func testAPastedImageIsEmbeddedInTheHTMLExportAsADataURI() async throws {
        // A real editor on a real folder: the paste writes assets/ and puts the link in the text, exactly as a person's would.
        let folder = try temporaryFolder()
        let doc = folder.appendingPathComponent("notes.md")
        try "Hello\n".write(to: doc, atomically: true, encoding: .utf8)
        let editor = EditorHarness(text: "Hello\n", fileURL: doc)
        editor.window.makeKeyAndOrderFront(nil)
        let board = NSPasteboard(name: NSPasteboard.Name("downwrite.test.export.\(UUID().uuidString)"))
        addTeardownBlock { board.releaseGlobally() }
        board.clearContents()
        board.setData(ImageFixtures.png(width: 64, height: 48), forType: .png)
        editor.coordinator.imagePasteboard = board
        editor.select(editor.textView.string.utf16.count)
        XCTAssertTrue(editor.coordinator.pasteImages())
        await editor.coordinator.waitForImageWork()
        XCTAssertTrue(editor.textView.string.contains("![](assets/image-"), editor.textView.string)

        // The output controller is handed that text and the file it belongs to, and nothing else.
        let rig = Rig()
        rig.fileURL = doc
        rig.displayName = "notes.md"
        rig.text = editor.textView.string
        let out = folder.appendingPathComponent("notes.html")
        let omissions = try await rig.controller.writeHTML(to: out)
        XCTAssertTrue(omissions.isEmpty, "nothing was left out: \(omissions)")
        let html = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(html.contains("<img src=\"data:image/png;base64,"), "the pasted image is embedded as a data URI")
        XCTAssertFalse(html.contains("assets/image-"), "the page refers to nothing on this Mac")

        // And a fresh web view with no base URL, as on another Mac, shows it.
        let loader = PrintRenderer()
        try await loader.load(html)
        let reply = try await loader.webView.evaluateJavaScript("JSON.stringify(Array.from(document.images).map(i => [i.naturalWidth, i.naturalHeight]))") as? String
        XCTAssertEqual(reply, "[[64,48]]")
    }

    // MARK: R27: the window stays responsive while preparing

    func testPreparingALargeDocumentNeverStallsTheMainThreadForLong() async throws {
        let folder = try temporaryFolder()
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
        for n in 0..<20 { try FileManager.default.copyItem(at: fixtures.appendingPathComponent("local.png"), to: folder.appendingPathComponent("pic\(n).png")) }
        var lines: [String] = []
        for i in 0..<930 {
            lines += ["## Section \(i % 50)", "",
                      "A paragraph with **bold**, *italic*, `code`, a [link](https://example.com/\(i)), ==highlight== and https://example.org/page\(i) in it. "
                          + String(repeating: "Some more words to make the line a realistic length. ", count: 10), "",
                      "- item one", "  - nested [ ] text", "- [x] done task", "1. first", "2. second", "",
                      "> quote with ==mark== text", "", "| a | b |", "|---|--:|", "| 1 | `x` |", "",
                      "```swift", "let x = \(i) // </pre><script>", "```", "", i < 20 ? "![img](pic\(i).png)" : "", ""]
        }
        lines += ["```mermaid", "graph TD", "  A --> B", "```", "", "```mermaid", "graph TD", "  B --> C", "```", "", "```mermaid", "graph TD", "  C --> D", "```"]
        XCTAssertGreaterThanOrEqual(lines.count, 20_000)

        let rig = Rig()
        rig.fileURL = folder.appendingPathComponent("big.md")
        rig.displayName = "big.md"
        rig.text = lines.joined(separator: "\n")
        rig.destination = folder.appendingPathComponent("big.html")
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" id=\"dwm\" viewBox=\"0 0 400 300\">" + String(repeating: "<rect x=\"1\" y=\"1\" width=\"30\" height=\"20\"/>", count: 600) + "</svg>"
        rig.controller.renderDiagram = { _ in
            try? await Task.sleep(nanoseconds: 50_000_000)
            return .svg(svg)
        }

        var running = true
        var longestStall = 0.0
        let heartbeat = Task { @MainActor in
            var last = Date()
            while running {
                try? await Task.sleep(nanoseconds: 5_000_000)
                let now = Date()
                longestStall = max(longestStall, now.timeIntervalSince(last) - 0.005)
                last = now
            }
        }
        let started = Date()
        rig.controller.exportHTML()
        await rig.finish(timeout: 120)
        running = false
        await heartbeat.value
        let took = Date().timeIntervalSince(started)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.destination!.path), "the file was written")
        XCTAssertEqual(rig.errors.count, 0)
        print("MAIN-THREAD STALL while preparing \(lines.count) lines: longest \(Int(longestStall * 1000)) ms, whole export \(String(format: "%.2f", took)) s")
        XCTAssertLessThan(longestStall, 0.25, "the main thread was blocked for \(longestStall) s")
    }

    /// The same large document through the paginated path: loading the page into the web view is part of preparing; the printing that
    /// follows is reported but is not what R27 limits.
    func testPreparingALargeDocumentForPDFNeverStallsTheMainThreadForLong() async throws {
        let folder = try temporaryFolder()
        var lines: [String] = []
        for i in 0..<930 {
            lines += ["## Section \(i % 50)", "",
                      "A paragraph with **bold**, *italic*, `code`, a [link](https://example.com/\(i)), ==highlight== and https://example.org/page\(i) in it. "
                          + String(repeating: "Some more words to make the line a realistic length. ", count: 10), "",
                      "- item one", "  - nested [ ] text", "- [x] done task", "1. first", "2. second", "",
                      "> quote with ==mark== text", "", "| a | b |", "|---|--:|", "| 1 | `x` |", "",
                      "```swift", "let x = \(i) // </pre><script>", "```", "", ""]
        }
        let rig = Rig()
        rig.window = PrintRendererTests.hostWindow()
        defer { rig.window?.close() }
        rig.text = lines.joined(separator: "\n")
        rig.destination = folder.appendingPathComponent("big.pdf")
        var running = true
        var longestStall = 0.0
        var stallAtPanel = -1.0
        let heartbeat = Task { @MainActor in
            var last = Date()
            while running {
                try? await Task.sleep(nanoseconds: 5_000_000)
                let now = Date()
                longestStall = max(longestStall, now.timeIntervalSince(last) - 0.005)
                last = now
            }
        }
        let started = Date()
        var timeToPanel = -1.0
        rig.controller.chooseDestination = { [weak rig] _, _, _ in
            stallAtPanel = longestStall
            timeToPanel = Date().timeIntervalSince(started)
            return rig?.destination
        }
        rig.controller.exportPDF()
        // (The printing step is not what this test limits, and it scales with the machine: with the CPU shared among 50 busy loops, about
        // five times slower, the whole export took 123 s, which a wait of 120 s turned into a failure of the wrong thing. Waiting longer costs
        // nothing when the machine is quick, because the wait ends as soon as the export does.)
        await rig.finish(timeout: 300)
        running = false
        await heartbeat.value
        print("MAIN-THREAD STALL (PDF) \(lines.count) lines: while preparing \(Int(stallAtPanel * 1000)) ms of \(Int(timeToPanel * 1000)) ms, while printing \(Int(longestStall * 1000)) ms, whole export \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.destination!.path), "errors: \(rig.errors)")
        XCTAssertGreaterThanOrEqual(stallAtPanel, 0, "the panel was reached")
        // On a quick Mac the stall must stay under a quarter of a second. A shared CI runner is several times slower (its stalls of
        // 0.3 to 0.5 s came before and after the callouts change, against 0.04 s here), so there the limit is half of the time
        // preparing took: work that ran on the main thread would stall it for about all of that time, work that did not stays far under.
        let onCI = ProcessInfo.processInfo.environment["CI"] != nil
        let limit = onCI ? max(0.25, 0.5 * timeToPanel) : 0.25
        XCTAssertLessThan(stallAtPanel, limit, "preparing blocked the main thread for \(stallAtPanel) s of the \(timeToPanel) s it took (limit \(limit) s)")
    }
}
