import XCTest
import AppKit
@testable import Downwrite

/// The vendored SwiftMath behind `MathRenderer`: the font comes from Downwrite's resources (patch P1), TeX's conventions are
/// on, metrics match the planning probe, errors come back as failures with SwiftMath's codes, and typesetting is thread-safe.
final class MathRendererTests: XCTestCase {
    private let quadratic = #"\frac{-b \pm \sqrt{b^2-4ac}}{2a}"#
    private let sum = #"\sum_{i=1}^{n} x_i^2"#

    func testTheMathFontIsFoundThroughAppResources() throws {
        let otf = try XCTUnwrap(AppResources.url(MathRenderer.fontName, "otf"), "latinmodern-math.otf is not in the resources")
        let plist = try XCTUnwrap(AppResources.url(MathRenderer.fontName, "plist"), "latinmodern-math.plist is not in the resources")
        XCTAssertGreaterThan(try otf.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 500_000)
        XCTAssertNotNil(NSDictionary(contentsOf: plist)?["constants"], "the math table has no constants")
        let layout = MathRenderer.typeset("x^2", display: false, size: 20)
        XCTAssertNil(layout.failure, "\(String(describing: layout.failure))")
        XCTAssertTrue(layout.isTypeset)
    }

    /// The planning probe (vendor-probe, `MTLayoutConventions.tex`, 20 pt) measured the quadratic formula at
    /// 84.040 × (20.484 + 7.278) in text style and 140.438 × (33.422 + 13.940) in display style.
    func testQuadraticFormulaMetricsMatchTheProbe() {
        let text = MathRenderer.typeset(quadratic, display: false, size: 20)
        XCTAssertNil(text.failure)
        XCTAssertEqual(text.width, 84.040, accuracy: 0.5)
        XCTAssertEqual(text.ascent, 20.484, accuracy: 0.5)
        XCTAssertEqual(text.descent, 7.278, accuracy: 0.5)
        let display = MathRenderer.typeset(quadratic, display: true, size: 20)
        XCTAssertNil(display.failure)
        XCTAssertEqual(display.width, 140.438, accuracy: 0.5)
        XCTAssertEqual(display.ascent, 33.422, accuracy: 0.5)
        XCTAssertEqual(display.descent, 13.940, accuracy: 0.5)
    }

    /// TeX's conventions put the limits beside `\sum` in text style, so the inline sum is much less tall than the display one.
    func testTextStyleSumIsShorterThanDisplayStyle() {
        let text = MathRenderer.typeset(sum, display: false, size: 20)
        let display = MathRenderer.typeset(sum, display: true, size: 20)
        XCTAssertNil(text.failure)
        XCTAssertNil(display.failure)
        XCTAssertLessThan(text.height, display.height - 10, "text \(text.height), display \(display.height)")
        XCTAssertGreaterThan(text.width, display.width, "limits beside the operator make the text-style sum wider")
    }

    func testBrokenSourcesComeBackAsFailuresWithSwiftMathsCodes() {
        let brace = MathRenderer.typeset(#"\frac{1}{"#, display: false, size: 20)
        XCTAssertEqual(brace.failure?.kind, .parse(code: 1))
        XCTAssertFalse(brace.isTypeset)
        XCTAssertEqual(brace.width, 0)

        let command = MathRenderer.typeset(#"\foo"#, display: false, size: 20)
        XCTAssertEqual(command.failure?.kind, .parse(code: 2))
        XCTAssertEqual(command.failure?.detail, #"\foo"#)
    }

    /// D8: a source over `MathLimits` comes back as a failure without reaching SwiftMath (1,000 nested `\sqrt{` took 9 s there, 200 took 0.1 s).
    func testSourcesOverTheLimitsAreNotTypeset() {
        let deep = MathRenderer.typeset(String(repeating: #"\sqrt{"#, count: 500) + "x" + String(repeating: "}", count: 500),
                                        display: false, size: 20)
        XCTAssertEqual(deep.failure?.kind, .tooDeep)
        let long = MathRenderer.typeset(String(repeating: "x+", count: 2_100), display: false, size: 20)
        XCTAssertEqual(long.failure?.kind, .tooLong)
        XCTAssertNil(MathRenderer.typeset(String(repeating: "{", count: 32) + "x" + String(repeating: "}", count: 32),
                                          display: false, size: 20).failure)
    }

    func testConcurrentTypesettingSucceeds() {
        let sources = (0..<100).map { i in [quadratic, sum, #"e^{i\pi}+1=0"#, #"\sqrt[3]{x+\#(i)}"#][i % 4] + "+x_{\(i)}" }
        let sizes: [CGFloat] = [13, 17, 20, 24]
        let serial = sources.indices.map { MathRenderer.typeset(sources[$0], display: $0 % 2 == 0, size: sizes[$0 % 4]) }
        var results = [MathLayout?](repeating: nil, count: sources.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: sources.count) { i in
            let layout = MathRenderer.typeset(sources[i], display: i % 2 == 0, size: sizes[i % 4])
            lock.lock(); results[i] = layout; lock.unlock()
        }
        for i in sources.indices {
            guard let r = results[i] else { return XCTFail("no result for \(i)") }
            XCTAssertNil(r.failure, sources[i])
            XCTAssertEqual(r.width, serial[i].width, accuracy: 0.001, sources[i])
            XCTAssertEqual(r.ascent, serial[i].ascent, accuracy: 0.001, sources[i])
            XCTAssertEqual(r.descent, serial[i].descent, accuracy: 0.001, sources[i])
        }
    }

    /// `draw` puts the formula's ink between `baseline.y - ascent` and `baseline.y + descent` in a flipped context, fraction bar
    /// included (it strokes through NSBezierPath), and nothing outside its box.
    func testDrawInksTheBoxAroundTheBaseline() throws {
        let layout = MathRenderer.typeset(#"\frac{1}{2}"#, display: true, size: 40)
        XCTAssertNil(layout.failure)
        let w = 120, h = 120
        let baseline = CGPoint(x: 20, y: 70)
        let ink = try rasterise(width: w, height: h) { ctx in
            layout.draw(in: ctx, baseline: baseline, color: .black)
        }
        let box = CGRect(x: baseline.x - 1, y: baseline.y - layout.ascent - 1, width: layout.width + 2, height: layout.height + 2)
        var inside = 0, outside = 0, onBar = false
        for y in 0..<h { for x in 0..<w where ink[y * w + x] {
            if box.contains(CGPoint(x: x, y: y)) { inside += 1 } else { outside += 1 }
            // The bar is the only ink at the baseline's height minus the axis, across the middle of the box.
            if abs(CGFloat(y) - (baseline.y - layout.ascent / 2)) < layout.ascent / 2, x == Int(baseline.x + layout.width / 2) { onBar = true }
        } }
        XCTAssertGreaterThan(inside, 50)
        XCTAssertEqual(outside, 0)
        XCTAssertTrue(onBar, "no ink down the middle column (the fraction bar or the digits)")
    }

    @MainActor
    func testCacheTypesetsEachKeyOnce() {
        let cache = MathCache()
        let a = cache.layout("x^2", display: false, size: 17)
        let b = cache.layout("x^2", display: false, size: 17)
        XCTAssertTrue(a === b)
        XCTAssertEqual(cache.typesetCount, 1)
        _ = cache.layout("x^2", display: true, size: 17)
        _ = cache.layout("x^2", display: false, size: 20)
        XCTAssertEqual(cache.typesetCount, 3)
        XCTAssertEqual(cache.count, 3)
    }

    /// Draws into a white, flipped (y down) greyscale bitmap and returns which pixels are dark, row 0 at the top.
    private func rasterise(width w: Int, height h: Int, _ draw: (CGContext) -> Void) throws -> [Bool] {
        var data = [UInt8](repeating: 255, count: w * h)
        try data.withUnsafeMutableBytes { buf in
            let ctx = try XCTUnwrap(CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            draw(ctx)
        }
        // Bitmap memory is top row first; the flip above made user y = 0 the top row too.
        return data.map { $0 < 128 }
    }
}
