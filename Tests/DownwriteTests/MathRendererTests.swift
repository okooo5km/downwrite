import XCTest
@testable import SwiftMath
import AppKit
@testable import Downwrite
import DownwriteCore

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
        XCTAssertEqual(brace.failure?.kind, .mismatchBraces)
        XCTAssertFalse(brace.isTypeset)
        XCTAssertEqual(brace.width, 0)

        let command = MathRenderer.typeset(#"\foo"#, display: false, size: 20)
        XCTAssertEqual(command.failure?.kind, .invalidCommand)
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

    /// D7: SwiftMath's code and fixed message become a Downwrite sentence naming the offending piece, for every code a source can reach
    /// (9, `missingEnv`, is never raised by the vendored copy, and 13 only on an internal inconsistency: both are covered in Core).
    func testSwiftMathErrorsBecomeDownwritesNotes() {
        let rows: [(source: String, kind: MathError.Kind, note: String)] = [
            (#"\frac{1}{"#, .mismatchBraces, "Missing closing brace."),
            ("x}", .extraClosingBrace, "A closing brace has no opening brace."),
            (#"\foo"#, .invalidCommand, #"Unknown command \foo."#),
            (#"\middle|"#, .invalidCommand, #"Unknown command \middle."#),
            (#"\operatorname{}"#, .missingOperatorName, #"\operatorname needs a name in braces after it."#),
            (#"\not\alpha"#, .unsupportedNot, #"\not cannot be put before \alpha."#),
            (#"\not 3"#, .unsupportedNot, #"\not cannot be used here."#),
            (#"\sqrt[3"#, .characterNotFound, "Missing ]."),
            (#"\color"#, .characterNotFound, "Missing {."),
            (#"\left"#, .missingDelimiter, #"\left needs a delimiter after it."#),
            (#"\bigl"#, .missingDelimiter, #"\bigl needs a delimiter after it."#),
            (#"\left x"#, .invalidDelimiter, #"x cannot follow \left."#),
            (#"\left\foo x \right)"#, .invalidDelimiter, #"\foo cannot follow \left."#),
            (#"\Big x"#, .invalidDelimiter, #"x cannot follow \Big."#),
            (#"\left( x"#, .missingRight, #"\left has no matching \right."#),
            (#"x \right)"#, .missingLeft, #"\right has no matching \left."#),
            (#"\begin{array}{c} x \end{array}"#, .invalidEnv, "Unknown environment array."),
            (#"\begin{matrix} x \end{pmatrix}"#, .mismatchedEnd, #"\end{pmatrix} does not close \begin{matrix}."#),
            (#"\end{matrix}"#, .missingBegin, #"\end has no matching \begin."#),
            (#"\begin{matrix} x"#, .missingEnd, #"\begin has no matching \end."#),
            (#"\begin{split} a & b & c \end{split}"#, .invalidNumColumns, "The split environment has the wrong number of columns."),
            (#"\begin{gather} a & b \end{gather}"#, .invalidNumColumns, "The gather environment has the wrong number of columns."),
            (#"x\limits"#, .invalidLimits, #"\limits only works after an operator such as \sum."#),
            (#"x\nolimits"#, .invalidLimits, #"\nolimits only works after an operator such as \sum."#),
        ]
        for row in rows {
            let failure = MathRenderer.typeset(row.source, display: true, size: 20).failure
            XCTAssertEqual(failure?.kind, row.kind, "\(row.source): \(failure?.message ?? "typeset")")
            XCTAssertEqual(failure?.note, row.note, row.source)
        }
        XCTAssertEqual(MathFailure(code: 8, message: "Invalid alignment specifier: x. Must be l, c, or r").note,
                       "Column alignment x must be l, c or r.", "a message no source reached in the probe")
        XCTAssertEqual(MathFailure(code: 3, message: "Missing alignment specifier after [").note, "Missing l, c or r after [.")
        XCTAssertEqual(MathFailure(code: 13, message: "Internal error").note, "This formula could not be typeset.")
        XCTAssertEqual(MathRenderer.typeset(String(repeating: "x+", count: 2_100), display: false, size: 20).failure?.note,
                       "This formula is too long to typeset (over 4,096 characters).")
    }

    /// Patch P5 (found by the fuzz below): a `}` inside `\sqrt`'s optional argument hit an `assert` in SwiftMath's parser, a trap in a
    /// debug build. It is now the error it is: the `]` is missing.
    func testAClosingBraceInsideAnOptionalArgumentIsAnErrorNotATrap() {
        for source in [#"\sqrt[3+1}"#, #"\begin{x}\sqrt[3+1}"#, #"\sqrt[}{x}"#] {
            let failure = MathRenderer.typeset(source, display: true, size: 20).failure
            XCTAssertEqual(failure?.kind, .characterNotFound, source)
            XCTAssertEqual(failure?.note, "Missing ].", source)
        }
    }

    /// R17: nothing a document holds can crash or hang the typesetter. 2,000 random mutations of 30 valid formulas plus an adversarial
    /// corpus each end as a layout (drawn, to reach the drawing code too) or a failure with a note, and `MathLimits` keeps every case's
    /// cost bounded (the worst case's CPU time is printed; budgeted only when `CI` is unset).
    func testFuzzedAndAdversarialSourcesEndAsALayoutOrANote() throws {
        let env = ProcessInfo.processInfo.environment
        var rng = SplitMix64(seed: env["DW_MATH_FUZZ_SEED"].flatMap { UInt64($0) } ?? 0xD0_57_A7)   // (another seed: a longer search by hand)
        let count = env["DW_MATH_FUZZ_COUNT"].flatMap { Int($0) } ?? 2_000
        // (Review A3: brackets, the openers of optional and named arguments, and characters outside ASCII were missing.)
        let tokens = ["{", "}", "\\", "^", "_", "&", #"\\"#, #"\left"#, #"\begin{x}"#, #"\right"#, #"\end{matrix}"#,
                      "[", "]", #"\sqrt["#, #"\color{"#, #"\begin{"#, #"\end{"#, #"\text{"#, #"\begin{pmatrix}"#, #"\end{cases}"#,
                      "中", "文", "😀", "👩‍👩‍👧", "\u{0301}", "e\u{0301}", "\u{0308}", "\u{200F}", "ب"]
        var cases: [String] = []
        for i in 0..<count {
            var chars = Array(Self.validFormulas[i % Self.validFormulas.count])
            for _ in 0..<(1 + Int(rng.next() % 3)) {
                let at = Int(rng.next() % UInt64(chars.count + 1))
                switch rng.next() % 3 {
                case 0: chars.insert(contentsOf: Array(tokens[Int(rng.next() % UInt64(tokens.count))]), at: at)
                case 1: if at < chars.count { chars.removeSubrange(at..<min(chars.count, at + 1 + Int(rng.next() % 3))) }
                default:
                    if at < chars.count { chars.replaceSubrange(at...at, with: Array(tokens[Int(rng.next() % UInt64(tokens.count))])) }
                }
            }
            cases.append(String(chars))
        }
        XCTAssertGreaterThan(Set(cases).count, count * 3 / 4, "the mutations differ")
        cases += Self.adversarial
        var worst = (seconds: 0.0, source: ""), typeset = 0, failed = 0
        for (i, source) in cases.enumerated() {
            let (layout, seconds) = cpuSeconds { MathRenderer.typeset(source, display: i % 2 == 0, size: 17) }
            if seconds > worst.seconds { worst = (seconds, String(source.prefix(60))) }
            if let failure = layout.failure {
                failed += 1
                XCTAssertFalse(layout.isTypeset, source)
                XCTAssertTrue(failure.note.hasSuffix("."), source)
            } else {
                typeset += 1
                XCTAssertTrue(layout.isTypeset, source)
                XCTAssertTrue(layout.width.isFinite && layout.ascent.isFinite && layout.descent.isFinite, source)
                _ = try rasterise(width: 64, height: 48) { ctx in
                    layout.draw(in: ctx, baseline: CGPoint(x: 2, y: 30), scale: min(1, 60 / max(1, layout.width)), color: .black)
                }
            }
        }
        print(String(format: "TIMING: math fuzz %d cases (%d typeset, %d notes), worst %.3fs CPU for %@", cases.count, typeset, failed,
                     worst.seconds, worst.source))
        XCTAssertGreaterThan(typeset, 200, "the fuzz still reaches the typesetter")
        XCTAssertGreaterThan(failed, 200, "and its errors")
        if ProcessInfo.processInfo.environment["CI"] == nil {
            XCTAssertLessThan(worst.seconds, 1, "the limits bound the work per formula: \(worst.source)")
        }
    }

    /// Runs `body` on a thread with a GCD worker's 512 KB stack (where the export and the editor's prewarm typeset), and waits.
    private func onSmallStack<T>(_ body: @escaping () -> T) -> T {
        let result = Recorded<T?>(nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result.value = body()
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        done.wait()
        return result.value!
    }

    /// Review C4, measured: the typesetter recurses once per level of brace-less nesting too (`\sqrt\sqrt…x`, `\frac` chains, accents),
    /// and 48 levels of `\sqrt ` overflowed a 512 KB stack (a crash, not an error), 800 the main thread's 8 MB, with its cost growing
    /// quadratically (`DW_MATH_NESTING_PROBE=1` prints the raw numbers). `MathLimits` counts every argument-taking command and script
    /// as a level now, so each kind of nesting the limit accepts is typeset in bounded work on a small stack, and one more is refused.
    func testBracelessNestingIsCountedAndEveryAcceptedDepthIsTypesetOnASmallStack() throws {
        let d = MathLimits.maxDepth
        var chains: [(String, (Int) -> String)] = []
        for (name, arity) in MathLimits.argumentCounts.sorted(by: { $0.key < $1.key }) {
            let lead = name.hasPrefix("color") || name == "textcolor" ? "\\\(name){#800000}" : "\\\(name)"
            let filler = arity == 2 && !lead.contains("{") ? " a " : " "
            chains.append(("\\\(name) bare", { String(repeating: lead + filler, count: $0) + "x" }))
            chains.append(("\\\(name) braced", { n in
                String(repeating: lead + (arity == 2 && !lead.contains("{") ? "{a}{" : "{"), count: n) + "x" + String(repeating: "}", count: n)
            }))
        }
        chains += [
            ("group", { String(repeating: "{", count: $0) + "x" + String(repeating: "}", count: $0) }),
            ("left", { String(repeating: "\\left(", count: $0) + "x" + String(repeating: "\\right)", count: $0) }),
            ("matrix", { String(repeating: "\\begin{matrix}", count: $0) + "x" + String(repeating: "\\end{matrix}", count: $0) }),
            ("superscript", { String(repeating: "x^{", count: $0) + "x" + String(repeating: "}", count: $0) }),
            ("subscript", { String(repeating: "x_\\hat{", count: $0 / 2) + "x" + String(repeating: "}", count: $0 / 2) }),
            ("sqrt degree", { String(repeating: "\\sqrt[", count: $0) + "3" + String(repeating: "]{x}", count: $0) }),
            ("over", { String(repeating: "a \\over ", count: $0) + "b" }),
            ("mixed", { String(repeating: "\\left(\\frac{1}{\\sqrt\\hat ", count: $0 / 4) + "x" + String(repeating: "}\\right)", count: $0 / 4) }),
        ]
        var worst = (seconds: 0.0, name: "")
        for (name, make) in chains {
            let accepted = make(d)
            XCTAssertNil(MathLimits.check(accepted), "\(name) at \(d) levels is accepted")
            XCTAssertEqual(MathLimits.check(make(d + 4)), .tooDeep, "\(name) deeper than \(d) levels")
            let seconds = onSmallStack { cpuSeconds { MathRenderer.typeset(accepted, display: false, size: 20) }.seconds }
            if seconds > worst.seconds { worst = (seconds, name) }
        }
        print(String(format: "TIMING: deepest accepted nesting, %d kinds on a 512 KB stack, worst %.4fs CPU (%@)", chains.count,
                     worst.seconds, worst.name))
        if ProcessInfo.processInfo.environment["CI"] == nil {
            XCTAssertLessThan(worst.seconds, 0.25, "bounded work per formula: \(worst.name)")
        }
        // The table of argument-taking commands covers the vendored typesetter's own lists.
        let names = Set(MathLimits.argumentCounts.keys)
        XCTAssertTrue(Set(MTMathAtomFactory.accents.keys).isSubset(of: names), "accents")
        XCTAssertTrue(Set(MTMathAtomFactory.fontStyles.keys).isSubset(of: names), "font styles")
        XCTAssertTrue(Set(MTExtensibleArrow.allCases.map(\.rawValue)).isSubset(of: names), "arrows")
        XCTAssertEqual(Set(MTMathListBuilder.fractionCommands.keys), MathLimits.infixFractions, "infix fractions")
        if ProcessInfo.processInfo.environment["DW_MATH_NESTING_PROBE"] != nil { probeRawNesting() }
    }

    /// The numbers behind review C4: SwiftMath itself (no `MathLimits`), brace-less nesting at growing depths, on an 8 MB stack.
    private func probeRawNesting() {
        MathRenderer.configure()
        let patterns: [(String, (Int) -> String)] = [
            ("sqrt", { String(repeating: "\\sqrt ", count: $0) + "x" }), ("frac", { String(repeating: "\\frac x ", count: $0) + "y" }),
            ("hat", { String(repeating: "\\hat ", count: $0) + "x" }), ("overline", { String(repeating: "\\overline ", count: $0) + "x" }),
            ("x^x^…", { String(repeating: "x^", count: $0) + "x" }),
        ]
        for (name, make) in patterns {
            for n in [50, 100, 200, 400] {
                let source = make(n)
                let result = Recorded<Double>(0)
                let done = DispatchSemaphore(value: 0)
                let thread = Thread {
                    result.value = cpuSeconds { () -> Bool in
                        var error: NSError?
                        guard let list = MTMathListBuilder.build(fromString: source, error: &error), error == nil,
                              let font = MTFontManager.manager.latinModernFont(withSize: 20) else { return false }
                        return MTTypesetter.createLineForMathList(list, font: font, style: .text, maxWidth: 0) != nil
                    }.seconds
                    done.signal()
                }
                thread.stackSize = 8 * 1024 * 1024
                thread.start()
                done.wait()
                print(String(format: "PROBE %@ %d: %.4fs", name, n, result.value))
            }
        }
    }

    static let validFormulas = [
        #"\frac{-b \pm \sqrt{b^2-4ac}}{2a}"#, #"\sum_{i=1}^{n} x_i^2"#, #"e^{i\pi}+1=0"#, #"\int_0^\infty e^{-x^2}\,dx"#,
        #"\sqrt[3]{x+1}"#, #"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#, #"\begin{cases} x & x>0 \\ -x & x\le 0 \end{cases}"#,
        #"\begin{aligned} a &= b+c \\ d &= e \end{aligned}"#, #"\left( \frac{a}{b} \right)^2"#, #"\lim_{x \to 0} \frac{\sin x}{x}"#,
        #"\overbrace{a+b}^{n}"#, #"\underbrace{x+y}_{m}"#, #"\mathbb{R}^n"#, #"\mathscr{L}"#, #"\operatorname{tr}(A)"#,
        #"\binom{n}{k}"#, #"\vec{v}\cdot\hat{n}"#, #"\color{red}{x}"#, #"\text{if } x"#, #"\boxed{E=mc^2}"#,
        #"\xrightarrow{f}"#, #"\iint_D f\,dA"#, #"\prod_{p} \frac{1}{1-p^{-s}}"#, #"\begin{matrix} 1 & 2 \\ 3 & 4 \end{matrix}"#,
        #"\begin{split} a &= b \\ &= c \end{split}"#, #"\left\{ x \middle| x>0 \right\}"#, #"a_{i,j}^{(k)}"#, #"\overset{!}{=}"#,
        #"\begin{gathered} a \\ b \end{gathered}"#, #"\left\lVert x \right\rVert_2"#,
    ]

    static let adversarial: [String] = [
        #"\begin{matrix} x^\\ \end{matrix}"#, #"\begin{pmatrix} x_\\ & ^ \end{pmatrix}"#,
        String(repeating: #"\sqrt{"#, count: 1_000), String(repeating: #"\sqrt{"#, count: 500), String(repeating: #"\sqrt{"#, count: 32) + "x" + String(repeating: "}", count: 32),
        String(repeating: #"\frac{1}{"#, count: 30) + "x" + String(repeating: "}", count: 30),
        String(repeating: #"\left("#, count: 50), String(repeating: #"\right)"#, count: 50), #"\left( x \right"#, #"\left.\right."#,
        String(repeating: #"\left( \left[ "#, count: 15) + "x" + String(repeating: #" \right] \right)"#, count: 15),
        #"\begin{matrix}\end{matrix}"#, #"\begin{aligned}\end{aligned}"#, #"\begin{cases}\end{cases}"#, #"\begin{split}\end{split}"#,
        #"\begin{matrix}&\\&\end{matrix}"#, #"\begin{matrix}\\\\\\\end{matrix}"#, #"\begin{gathered}&&&\end{gathered}"#,
        #"\begin{array}{ccc} 1 \end{array}"#, #"\begin{}"#, #"\end{}"#, #"\begin{matrix}"#,
        String(repeating: "{", count: 5_000), String(repeating: "}", count: 5_000), String(repeating: "{", count: 4_000),
        String(repeating: #"\\"#, count: 1_000), String(repeating: "&", count: 2_000), String(repeating: "^", count: 2_000),
        String(repeating: "_", count: 2_000), String(repeating: "x", count: 4_096), String(repeating: "x", count: 4_097),
        String(repeating: #"\alpha"#, count: 600), String(repeating: "x^{y_{", count: 16) + "z" + String(repeating: "}}", count: 16),
        #"x_{_{_{}}}"#, #"\frac{}{}"#, #"\sqrt[]{}"#, #"\color{}{x}"#, #"\color{#zzzzzz}{x}"#, #"\text{}"#, #"\text{中文 😀}"#,
        #"\operatorname{}"#, #"\operatorname*{}"#, #"\not"#, #"\not\not\not"#, #"\overset{}{}"#, #"\underbrace{}_{}"#, #"\boxed{}"#,
        #"\xrightarrow{}"#, #"\xrightarrow"#, #"\sqrt"#, #"\frac"#, #"\frac{1}"#, "^", "_", "&", #"\"#, #"\\"#, "{}", "}{", "\u{0}",
        "x\u{0}y", "\u{FFFD}", "😀^😀", #"\mathbb{}"#, #"\mathrm{\mathrm{\mathrm{x}}}"#, #"\limits"#, #"\sum\limits\limits_1^2"#,
        #"\big\Big\bigg\Bigg"#, #"\left\middle\right"#, #"\middle"#, #"\left"#, #"\right"#, #"\begin"#, #"\end"#, "$", "%", "#",
        #"\begin{cases} a & b & c & d \end{cases}"#, #"\begin{split} a & b & c \end{split}"#, #"\begin{eqnarray} a \end{eqnarray}"#,
    ]

    /// A small deterministic generator, so a failing case can be reproduced from the seed.
    struct SplitMix64 {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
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

// MARK: - Export (plan D4, D8; M16)

extension MathRendererTests {
    /// The planning probe's samples: fractions, radicals, operators with limits, environments, accents, a box, a stretched arrow (its
    /// pieces are clipped), braces, a colour and text in a fallback font.
    static let exportSamples: [(name: String, source: String)] = [
        ("quad", #"\frac{-b \pm \sqrt{b^2-4ac}}{2a}"#), ("sum", #"\sum_{i=1}^{n} x_i^2"#),
        ("pmatrix", #"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#), ("int", #"\int_0^\infty e^{-x^2}\,dx"#),
        ("euler", #"e^{i\pi}+1=0"#), ("cases", #"f(x)=\begin{cases} x & x>0 \\ -x & x\le 0 \end{cases}"#),
        ("aligned", #"\begin{aligned} a &= b+c \\ d &= e \end{aligned}"#), ("hat", #"\hat{x}+\vec{v}+\overline{AB}"#),
        ("boxed", #"\boxed{E=mc^2}"#), ("xarrow", #"A \xrightarrow{f} B"#), ("brace", #"\overbrace{a+b+c}^{n}"#),
        ("sqrt3", #"\sqrt[3]{x+1}"#), ("color", #"\color{#800000}{x}+y"#), ("text", #"\text{if } x>0 \text{ 中文}"#),
    ]

    /// SVG path data as `MathDrawing.PathBuilder` writes it, back into a `CGPath`.
    private func cgPath(_ d: String) -> CGPath {
        let path = CGMutablePath()
        var command: Character = "M"
        var numbers: [CGFloat] = []
        func flush() {
            switch command {
            case "M" where numbers.count == 2: path.move(to: CGPoint(x: numbers[0], y: numbers[1]))
            case "L" where numbers.count == 2: path.addLine(to: CGPoint(x: numbers[0], y: numbers[1]))
            case "Q" where numbers.count == 4:
                path.addQuadCurve(to: CGPoint(x: numbers[2], y: numbers[3]), control: CGPoint(x: numbers[0], y: numbers[1]))
            case "C" where numbers.count == 6:
                path.addCurve(to: CGPoint(x: numbers[4], y: numbers[5]), control1: CGPoint(x: numbers[0], y: numbers[1]),
                              control2: CGPoint(x: numbers[2], y: numbers[3]))
            case "Z": path.closeSubpath()
            default: break
            }
            numbers = []
        }
        for token in d.split(separator: " ") {
            var t = Substring(token)
            if let c = t.first, c.isLetter {
                flush()
                command = c
                t = t.dropFirst()
            }
            if let n = Double(t) { numbers.append(CGFloat(n)) }
        }
        flush()
        return path
    }

    /// Ink of `draw` and of the export's paths filled back through CoreGraphics, at 8 px per point, and the pixels they disagree on.
    private func compare(_ source: String, display: Bool) throws -> (draw: Int, outline: Int, differ: Int, drawing: MathDrawing) {
        let size = CGFloat(MathDrawing.unitsPerEm), k: CGFloat = 8, pad: CGFloat = 12
        let drawn = MathRenderer.typeset(source, display: display, size: size)
        let outlined = MathRenderer.typeset(source, display: display, size: size)
        let drawing = try XCTUnwrap(outlined.drawing(), source)
        let w = Int(ceil(drawn.width * k + 2 * pad)), h = Int(ceil(drawn.height * k + 2 * pad))
        let baseline = CGPoint(x: pad, y: pad + drawn.ascent * k)
        // 8 px per point. Antialiasing and font smoothing off on both sides (smoothing emboldens drawn text), as in the planning probe.
        func plain(_ ctx: CGContext) {
            ctx.setShouldAntialias(false); ctx.setShouldSmoothFonts(false); ctx.setAllowsFontSmoothing(false)
            ctx.setShouldSubpixelQuantizeFonts(false); ctx.setAllowsFontSubpixelQuantization(false)
        }
        let a = try rasterise(width: w, height: h) { ctx in plain(ctx); drawn.draw(in: ctx, baseline: baseline, scale: k, color: .black) }
        let b = try rasterise(width: w, height: h) { ctx in
            plain(ctx)
            ctx.translateBy(x: baseline.x, y: baseline.y)
            ctx.scaleBy(x: k, y: -k)
            ctx.setFillColor(gray: 0, alpha: 1)
            for p in drawing.paths {
                ctx.addPath(cgPath(p.d))
                ctx.fillPath()
            }
        }
        // A pixel disagrees when the other side has no ink within one pixel of it: edges land a pixel apart where `draw` rounds a
        // glyph's origin, which says nothing about the geometry; a missing rule (at least 5 px thick here) or a piece drawn beyond
        // its clip does.
        func near(_ m: [Bool], _ x: Int, _ y: Int) -> Bool {
            for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) where m[yy * w + xx] { return true } }
            return false
        }
        var differ = 0
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            if a[i] && !near(b, x, y) || b[i] && !near(a, x, y) { differ += 1 }
        } }
        return (a.filter { $0 }.count, b.filter { $0 }.count, differ, drawing)
    }

    /// M16: the export's outline, filled back, inks what `draw` inks (within 10 % of its ink, pixel for pixel) for every sample in both
    /// styles, the clipped pieces of `\xrightarrow` included.
    func testTheExportOutlineMatchesWhatDrawInks() throws {
        for (name, source) in Self.exportSamples {
            for display in [false, true] {
                let r = try compare(source, display: display)
                let share = Double(r.differ) / Double(max(r.draw, 1))
                print(String(format: "OUTLINE: %@ %@ draw=%d outline=%d differ=%.3f", name, display ? "display" : "text", r.draw, r.outline, share))
                XCTAssertGreaterThan(r.draw, 200, "\(name) drew nothing")
                XCTAssertLessThanOrEqual(share, 0.10, "\(name) \(display ? "display" : "text"): \(r)")
                for path in r.drawing.paths {
                    XCTAssertNotNil(path.d.range(of: #"^[MLQCZ0-9 .\-]+$"#, options: .regularExpression), "\(name): \(path)")
                }
            }
        }
    }

    func testAColouredPieceKeepsItsColourAndTheRestIsTheTextColour() throws {
        let drawing = try XCTUnwrap(MathRenderer.typeset(#"\color{#ff0000}{x}+y"#, display: false, size: 20).drawing())
        let fills = drawing.paths.map(\.fill)
        XCTAssertTrue(fills.contains("#ff0000"), "\(fills)")
        XCTAssertTrue(fills.contains(nil), "\(fills)")
        let plain = try XCTUnwrap(MathRenderer.typeset(#"\frac{1}{2}"#, display: true, size: 20).drawing())
        XCTAssertEqual(plain.paths.compactMap(\.fill), [], "the text colour is the page's currentColor")
    }

    func testExportOutcomesAreBoundedDeterministicAndInOrder() {
        let slots = (0..<40).map { MathSlot(source: "x_{\($0)}^2", display: $0 % 2 == 0, block: false, typed: "$x$") }
            + [MathSlot(source: #"\frac{1}{"#, display: false, block: false, typed: "$x$")]
        let a = MathRenderer.exportOutcomes(slots), b = MathRenderer.exportOutcomes(slots)
        XCTAssertEqual(a, b, "the same numbers every time, whatever the threads did")
        XCTAssertEqual(a.count, slots.count)
        XCTAssertEqual(a.last, .failed)
        for (i, outcome) in a.dropLast().enumerated() {
            guard case .typeset(let d) = outcome else { XCTFail("slot \(i) not typeset"); continue }
            let alone = MathRenderer.typeset(slots[i].source, display: slots[i].display, size: 20)
            XCTAssertEqual(d.width, Double(alone.width), accuracy: 1e-9, "slot \(i) is its own formula")
        }
        // D8: past 500,000 source units in total, every later formula is shown as typed.
        let big = String(repeating: "x+", count: 2_000) + "x"                       // 4,001 units, under the per-formula limit
        let many = (0..<126).map { _ in MathSlot(source: big, display: false, block: false, typed: "$x$") }
        let bounded = MathRenderer.exportOutcomes(many)
        let typeset = bounded.filter { if case .typeset = $0 { return true } else { return false } }.count
        XCTAssertEqual(typeset, MathRenderer.exportBudget / big.utf16.count)
        XCTAssertEqual(bounded.suffix(from: typeset).allSatisfy { $0 == .failed }, true)
    }
}
