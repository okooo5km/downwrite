import AppKit
import CoreText
import XCTest
@testable import Downwrite
@testable import DownwriteDiagrams

/// Plan D7/D8, spec R7: the bundled Inter registers and resolves, the width table fits what CoreText draws, and the
/// committed table is the one the bundled files give. No window is created.
final class DiagramFontTests: XCTestCase {
    private typealias Metrics = original_src_text_metrics

    // MARK: Registration

    func testEveryWeightResolvesToTheBundledInter() throws {
        DiagramFonts.ensureRegistered()
        DiagramFonts.ensureRegistered()  // twice is harmless
        for file in DiagramFonts.files {
            let font = DiagramFonts.font(size: 13, weight: file.weight)
            XCTAssertEqual(font.familyName, "Inter", file.name)
            XCTAssertEqual(CTFontCopyPostScriptName(font) as String, file.name)
            let url = try XCTUnwrap(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL, file.name)
            XCTAssertEqual(url.standardizedFileURL, try XCTUnwrap(AppResources.url(file.name, "woff2")).standardizedFileURL)
            XCTAssertEqual(DiagramFonts.fileURL(weight: file.weight)?.standardizedFileURL, url.standardizedFileURL)
            // Registered for the process: looking the face up by name finds the bundled file too.
            let byName = CTFontCreateWithName(file.name as CFString, 13, nil)
            XCTAssertEqual(CTFontCopyFamilyName(byName) as String, "Inter", "\(file.name) not registered")
        }
        // In-between weights go to the nearest face, ties to the heavier one.
        XCTAssertEqual(CTFontCopyPostScriptName(DiagramFonts.font(size: 12, weight: 450)) as String, "Inter-Medium")
        XCTAssertEqual(CTFontCopyPostScriptName(DiagramFonts.font(size: 12, weight: 900)) as String, "Inter-Bold")
        XCTAssertEqual(CTFontCopyPostScriptName(DiagramFonts.font(size: 12, weight: 100)) as String, "Inter-Regular")
    }

    /// The render thread registers the fonts before its first job, so the first draw of a card does not (about 6 ms on the main thread).
    @MainActor func testTheRenderThreadRegistersTheFontsBeforeItsFirstJob() {
        for renderer in [DiagramRenderer.shared, DiagramRenderer.export] {
            let ran = expectation(description: "a job ran on the render thread")
            renderer.runOnRenderThread { ran.fulfill() }
            wait(for: [ran], timeout: 10)
            let registered = renderer.threadRegisteredFonts
            XCTAssertTrue(registered)
        }
    }

    func testFacesCarryTheFourWoff2Files() {
        let faces = DiagramFonts.faces
        XCTAssertEqual(faces.map(\.weight), [400, 500, 600, 700])
        for face in faces {
            XCTAssertEqual(face.mime, "font/woff2")
            XCTAssertEqual(face.data.prefix(4), Data("wOF2".utf8), "\(face.weight) is not woff2")
        }
        // The export embeds them as base64; the plan's budget for the four is about 150 KB.
        let base64 = faces.reduce(0) { $0 + $1.data.base64EncodedString().utf8.count }
        XCTAssertLessThanOrEqual(base64, 150_000, "the embedded fonts add \(base64) bytes")
    }

    // MARK: R7, the table against CoreText

    static let labels: [String] = [
        "Start", "End", "Yes", "No", "OK", "Login", "Database", "Web Server", "API Gateway", "Cache",
        "Process the incoming request and validate the payload",
        "WMWMWM mmmm wwww", "iiiiil lll 1111", "The quick brown fox jumps over the lazy dog",
        "2026-11-26 12:30:45", "$1,234.56 (USD) / 99% + #42 & [x] {y} <z>", "v1.2.3-beta.4", "user@example.com",
        "x -> y => z", "a_b_c::d", "\"quoted\" 'single' `tick`",
        "Café crème brûlée", "Ünïcödé façade", "Łódź Gdańsk Kraków", "Ærøskøbing Smørrebrød", "naïve résumé",
        "处理用户请求并返回结果", "开始", "Mixed 中文 and English 标签", "ひらがな カタカナ", "日本語のラベル",
        "한국어 라벨", "🚀 Launch", "Done ✅", "👩‍💻 Developer", "🇨🇳 China", "→ ← ↑ ↓ ✓ ✗ • … – —",
        "€ £ ¥ × ÷ ≤ ≥ ≠ ≈ ∞ °", "Ελληνικά", "Кириллица",
    ]

    /// The library's label sizes and weights: node 13/500, edge 11/400, group header 12/600, a title 18/600 and the
    /// class/entity name 13/700.
    static let styles: [(size: Double, weight: Int)] = [(13, 500), (11, 400), (12, 600), (18, 600), (13, 700)]

    private func coreTextWidth(_ text: String, size: Double, weight: Int) -> Double {
        let font = DiagramFonts.font(size: CGFloat(size), weight: weight)
        let string = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(string)
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    func testTheTableIsNeverNarrowerThanCoreTextAndNotBloatedForASCII() {
        DiagramFonts.ensureRegistered()
        var fits: [(ratio: Double, label: String)] = []
        var worstFit = (ratio: 0.0, label: ""), widestASCII = (ratio: 0.0, label: ""), narrowestASCII = (ratio: 9.0, label: "")
        for style in Self.styles {
            let padding = style.size * 0.15  // upstream's constant pad inside `measureTextWidth`
            for label in Self.labels {
                let drawn = coreTextWidth(label, size: style.size, weight: style.weight)
                let table = Metrics.measureTextWidth(label, fontSize: style.size, fontWeight: style.weight) - padding
                let tag = "\(label) @ \(Int(style.size))/\(style.weight)"
                // The margin alone (upstream's padding left out) must cover what is drawn.
                XCTAssertLessThanOrEqual(drawn, table, "\(tag): drawn \(drawn) > table \(table)")
                fits.append((drawn / table, tag))
                if drawn / table > worstFit.ratio { worstFit = (drawn / table, tag) }
                if label.unicodeScalars.allSatisfy(\.isASCII) {
                    let ratio = table / drawn
                    XCTAssertLessThanOrEqual(ratio, 1.12, "\(tag): table \(table) is \(ratio)× CoreText \(drawn)")
                    if ratio > widestASCII.ratio { widestASCII = (ratio, tag) }
                    if ratio < narrowestASCII.ratio { narrowestASCII = (ratio, tag) }
                }
            }
        }
        print(String(format: "R7: drawn/table worst %.4f (%@); ASCII table/drawn %.4f (%@) to %.4f (%@)",
                     worstFit.ratio, worstFit.label, narrowestASCII.ratio, narrowestASCII.label,
                     widestASCII.ratio, widestASCII.label))
        let tightest = fits.sorted { $0.ratio > $1.ratio }.prefix(6).map { String(format: "%.4f %@", $0.ratio, $0.label) }
        print("R7: tightest drawn/table: " + tightest.joined(separator: "; "))
    }

    // MARK: The committed table is the bundled fonts' table

    /// Reads the fonts as `scripts/generate-inter-widths.swift` does; a font swap without regenerating fails here.
    func testCommittedWidthTableMatchesTheBundledFonts() throws {
        let skipped: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        XCTAssertEqual(InterWidths.weights, DiagramFonts.files.map(\.weight))
        for (index, file) in DiagramFonts.files.enumerated() {
            let url = try XCTUnwrap(AppResources.url(file.name, "woff2"))
            let descriptors = try XCTUnwrap(CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])
            let font = CTFontCreateWithFontDescriptor(try XCTUnwrap(descriptors.first), 1000, nil)
            let set = CTFontCopyCharacterSet(font)
            var codes: [UInt32] = [], advances: [Double] = []
            for plane in 0...16 where CFCharacterSetHasMemberInPlane(set, CFIndex(plane)) {
                for low in 0...0xFFFF {
                    let code = UInt32(plane << 16 | low)
                    guard CFCharacterSetIsLongCharacterMember(set, code), let scalar = Unicode.Scalar(code),
                          !skipped.contains(scalar.properties.generalCategory) else { continue }
                    var units = Array(String(scalar).utf16)
                    var glyphs = [CGGlyph](repeating: 0, count: units.count)
                    guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count), glyphs[0] != 0 else { continue }
                    var advance = CGSize.zero
                    CTFontGetAdvancesForGlyphs(font, .horizontal, [glyphs[0]], &advance, 1)
                    codes.append(code)
                    advances.append(Double(advance.width))
                }
            }
            XCTAssertEqual(codes, InterWidths.codePoints, "\(file.name): covered code points changed; run scripts/generate-inter-widths.swift")
            XCTAssertEqual(advances, InterWidths.advances[index], "\(file.name): advances changed; run scripts/generate-inter-widths.swift")
        }
    }
}
