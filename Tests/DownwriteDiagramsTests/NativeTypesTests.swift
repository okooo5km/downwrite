import XCTest
@testable import DownwriteDiagrams

/// What the four types written here share (plan D9): the error fixtures, the label-fitting rule, and the checks the
/// per-type layout tests use.
final class NativeTypesTests: XCTestCase {
    /// Every file in `Tests/Fixtures/diagrams/errors` is a syntax error whose message contains the text after
    /// `%% expect: ` on its first line.
    func testErrorFixtures() throws {
        let fixtures = try ErrorFixtures.all()
        for type in ["pie", "gantt", "mindmap", "timeline"] where NativeMermaid.types[type] ?? nil != nil {
            XCTAssertGreaterThanOrEqual(fixtures.filter { $0.name.hasPrefix(type + "-") }.count, 4, "too few \(type) error fixtures")
        }
        for f in fixtures {
            guard case .syntaxError(let message) = NativeMermaid.render(f.source, theme: .zincLight) else {
                XCTFail("\(f.name): \(NativeMermaid.render(f.source, theme: .zincLight))"); continue
            }
            XCTAssertTrue(message.contains(f.expected), "\(f.name): \(message)")
            XCTAssertFalse(message.contains("\n"), f.name)
            XCTAssertLessThanOrEqual(message.count, 160, f.name)
        }
    }

    func testWrapping() {
        let w = { (s: String) in TextFit.width(s, size: 13, weight: 500) }
        // Short labels are one line; long ones wrap at spaces within the width.
        XCTAssertEqual(TextFit.wrap("Short", maxWidth: 200, size: 13, weight: 500, maxLines: 3), ["Short"])
        let long = "The quick brown fox jumps over the lazy dog and keeps on running"
        let lines = TextFit.wrap(long, maxWidth: 120, size: 13, weight: 500, maxLines: 10)
        XCTAssertGreaterThan(lines.count, 2)
        XCTAssertEqual(lines.joined(separator: " "), long)
        for l in lines { XCTAssertLessThanOrEqual(w(l), 120, l) }
        // Past the line limit the last line ends in an ellipsis and still fits.
        let cut = TextFit.wrap(long, maxWidth: 120, size: 13, weight: 500, maxLines: 2)
        XCTAssertEqual(cut.count, 2)
        XCTAssertTrue(cut[1].hasSuffix("…"), "\(cut)")
        XCTAssertLessThanOrEqual(w(cut[1]), 120)
        // A word wider than the line is broken between characters; CJK breaks anywhere.
        for l in TextFit.wrap(String(repeating: "W", count: 40), maxWidth: 100, size: 13, weight: 500, maxLines: 10) {
            XCTAssertLessThanOrEqual(w(l), 100, l)
        }
        let cjk = TextFit.wrap("这是一个非常长的中文标签需要换行显示", maxWidth: 90, size: 13, weight: 500, maxLines: 10)
        XCTAssertGreaterThan(cjk.count, 1)
        XCTAssertEqual(cjk.joined(), "这是一个非常长的中文标签需要换行显示")
        for l in cjk { XCTAssertLessThanOrEqual(w(l), 90, l) }
        // R6's line breaks.
        XCTAssertEqual(TextFit.wrap("one<br>two<br/>three\\nfour", maxWidth: 300, size: 13, weight: 500, maxLines: 9),
                       ["one", "two", "three", "four"])
        XCTAssertEqual(TextFit.truncate("abc", maxWidth: 1, size: 13, weight: 500), "…")
    }

    func testLineNumbersCountTheWholeBlock() {
        guard case .body(let body) = Preamble.read("---\ntitle: t\n---\n%% c\npie\n  accTitle: x\n\n  \"a\" : 1") else {
            return XCTFail()
        }
        XCTAssertEqual(body.lineNumbers, [5, 7, 8])
        XCTAssertEqual(SourceLines(body).lines.map(\.number), [5, 8])
    }
}

/// The error fixtures: `Tests/Fixtures/diagrams/errors/<type>-*.mmd`, first line `%% expect: <part of the message>`.
enum ErrorFixtures {
    struct Fixture { var name: String; var source: String; var expected: String }

    static func all() throws -> [Fixture] {
        let folder = DiagramFixtures.folder.appendingPathComponent("errors", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".mmd") }.sorted()
        return try names.map { name in
            let source = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            let first = source.components(separatedBy: "\n").first ?? ""
            let prefix = "%% expect: "
            return Fixture(name: String(name.dropLast(4)), source: source,
                           expected: first.hasPrefix(prefix) ? String(first.dropFirst(prefix.count)) : "<no expectation>")
        }
    }
}

/// Checks the per-type layout tests share. Each returns problems as text; an empty list is a pass.
enum LayoutChecks {
    /// No two boxes of the list overlap (by more than `inset`).
    static func overlaps(_ boxes: [(String, DiagramRect)], inset: Double = 0.5) -> [String] {
        var out: [String] = []
        for i in 0..<boxes.count {
            for j in (i + 1)..<boxes.count where boxes[i].1.intersects(boxes[j].1, inset: inset) {
                out.append("\(boxes[i].0) overlaps \(boxes[j].0)")
                if out.count > 20 { return out }
            }
        }
        return out
    }

    /// Every box is inside the view box.
    static func inside(_ boxes: [(String, DiagramRect)], width: Double, height: Double) -> [String] {
        let canvas = DiagramRect(x: 0, y: 0, width: width, height: height)
        return boxes.filter { !canvas.contains($0.1) }.map { "\($0.0) \($0.1) is outside the view box \(width)×\(height)" }
    }

    /// Every line of the block fits `maxWidth`.
    static func fits(_ name: String, _ block: TextBlock, maxWidth: Double) -> [String] {
        block.lines.filter { TextFit.width($0, size: block.size, weight: block.weight) > maxWidth + 0.01 }
            .map { "\(name): \"\($0)\" is wider than \(maxWidth)" }
    }

    /// The ink of an SVG (every number pair of shapes, and text anchors) lies inside its view box: a cheap whole-picture
    /// check that does not trust the layout structs.
    static func inkInsideViewBox(_ svg: String) -> [String] {
        let (tags, _, _) = SVGScan.tokens(svg)
        guard let root = tags.first, let w = Double(root.attributes.first { $0.0 == "width" }?.1 ?? ""),
              let h = Double(root.attributes.first { $0.0 == "height" }?.1 ?? "") else { return ["no size"] }
        var out: [String] = []
        for tag in tags.dropFirst() where !tag.closing {
            let a = Dictionary(tag.attributes, uniquingKeysWith: { x, _ in x })
            var xs: [Double] = [], ys: [Double] = []
            func d(_ k: String) -> Double? { a[k].flatMap(Double.init) }
            switch tag.name {
            case "rect":
                if let x = d("x"), let y = d("y"), let rw = d("width"), let rh = d("height") { xs += [x, x + rw]; ys += [y, y + rh] }
            case "circle":
                if let x = d("cx"), let y = d("cy"), let r = d("r") { xs += [x - r, x + r]; ys += [y - r, y + r] }
            case "line":
                if let x1 = d("x1"), let y1 = d("y1"), let x2 = d("x2"), let y2 = d("y2") { xs += [x1, x2]; ys += [y1, y2] }
            case "text", "tspan":
                if let x = d("x") { xs.append(x) }
                if let y = d("y") { ys.append(y) }
            case "polygon", "polyline", "path":
                let source = a["points"] ?? a["d"] ?? ""
                let numbers = source.split(whereSeparator: { " ,MLCQZ".contains($0) }).compactMap { Double($0) }
                for (k, v) in numbers.enumerated() { if k % 2 == 0 { xs.append(v) } else { ys.append(v) } }
            default: break
            }
            if xs.contains(where: { $0 < -0.01 || $0 > w + 0.01 }) || ys.contains(where: { $0 < -0.01 || $0 > h + 0.01 }) {
                out.append("<\(tag.name)> outside \(w)×\(h): x \(xs) y \(ys)")
                if out.count > 10 { break }
            }
        }
        return out
    }
}
