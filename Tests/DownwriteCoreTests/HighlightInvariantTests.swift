import Foundation
import XCTest
@testable import DownwriteCore

/// The R3 invariants under fuzzing, hostile inputs, the cap (R2) and linear time (R5), for every language.
final class HighlightInvariantTests: XCTestCase {
    /// Used when a language's fixture has no code yet, so the fuzz always has something C-like, script-like and markup-like to mutate.
    private static let fallbackSeed = """
    // comment /* block */ "string \\" end" 'c' `tick` 0x1F 1_000.5e-3
    # heading or comment, $VAR ${x} @attr <tag a="v">text</tag> <?php echo 1; ?>
    def f(x): return r'''raw''' + f"{x}"  -- sql   key: value  [table]  +added  -removed  @@ -1 +1 @@
    """

    /// Patterns that stress a lexer: runs of openers that never close, escapes, nesting, one 100,000-unit line.
    static let hostilePatterns: [String] = [
        "\"\\",             // a string full of escapes, unterminated
        "\"\\a",            // short strings with an escape each
        "/*",               // nested comment openers
        "/*/",              // alternating comment open and close
        "#\"",              // Swift raw string openers
        "#\"#",
        "r#\"",             // Rust raw string openers
        "\"\"\"",           // triple quotes
        "'",                // single quotes
        "`${",              // template literals inside interpolations
        "<<<",              // heredoc openers
        "<<",
        "R\"(",             // C++ raw string with no end
        "$'",               // ANSI-C quoting
        "a/",               // a long line of divisions (M2)
        "(/",               // regex openers
        "/[",               // unterminated regex classes
        "(/a[",             // Swift bare regex openers whose line never closes them
        "#/",               // Swift extended regex openers
        "<?php ?>",         // PHP mode switches
        "<!--",             // markup comments
        "@",                // attribute markers
        "#",                // preprocessor or comment markers
        "#\n",
        "0x",               // number prefixes
        "1e",
        "a",                // one 100,000-unit identifier
        " ",                // one 100,000-unit line of blanks
        "\n",               // only line breaks
        "😀",               // astral characters
        "\\(",              // escapes outside strings
        "--",
        "=begin\n",
        "---\n",
        "- ",
        "+",
        "{",
        "[",
        "<<<<",             // shift and here-string runs that open no heredoc
        "<<EOF\n",          // heredoc openers, one per line
        "$(\"",             // shell command substitutions inside strings
        "#{\"",             // Ruby interpolations inside strings
        "<![CDATA[",        // CDATA openers
        "<a ",              // tags that never close
        "&#x",              // entities that never end
        "\"a\".",           // TOML dotted keys with no `=`
        "[[",               // TOML table headers
        "k: |\n",           // YAML block scalars
        "- &a *b !c ",      // YAML sequences, anchors, aliases, tags
        "a{",               // CSS blocks opened and never closed
        "a:b ",             // one CSS statement that never ends
        "}",                // CSS blocks closed that were never opened
        "](",               // Markdown link destinations with no `)`
        "*_~",              // Markdown emphasis runs
        "```\n",            // Markdown fences
        "> ",               // Markdown quotes
        "@@ -1 +1 @@\n",    // diff hunk headers
    ]

    /// Inputs that open one construct and then fill it: `prefix` once, then `body` repeated.
    static let hostileOpenings: [(prefix: String, body: String)] = [
        ("\"", "\\a"),          // one string with many escapes (M1)
        ("'", "\\a"),
        ("`", "\\a${"),          // one template literal
        ("\"\"\"", "\\a"),     // one multi-line string
        ("#\"", "\"\\"),        // one raw string full of quotes that do not close it
        ("R\"x(", ")x"),         // one C++ raw string full of near-closers
        ("/*", "/*"),             // ever deeper nesting
        ("<<<EOT\n", "EO\n"),    // a heredoc with near-terminators
        ("x = /", "[\\/"),        // one regex literal
        ("x = ##/\n", "/#"),      // one Swift extended regex full of near-closers
        ("cat <<EOF\n", "line\n"),         // an unterminated shell heredoc
        ("x = <<~EOS\n", "  EO\n"),        // an unterminated Ruby heredoc with near-terminators
        ("\"", "$(\""),                     // ever deeper command substitutions in one string
        ("\"", "#{\""),                     // ever deeper Ruby interpolations
        ("'''", "\\'"),                     // one Python triple-quoted string full of escaped quotes
        ("<!--", "-- -"),                    // one HTML comment full of near-closers
        ("<![CDATA[", "]] >"),               // one CDATA section full of near-closers
        ("<a ", "b=\"c\" "),                 // one tag with ever more attributes
        ("k: |\n", "  block line\n"),       // one long YAML block scalar
        ("k: \"", "\\a"),                    // one YAML double-quoted string spanning everything
        ("t = \"\"\"", "\\\""),               // one TOML multi-line string
        ("a { b: ", "c "),                   // one CSS value that never ends
        ("```\n", "code\n"),                // one unclosed Markdown fence
        ("@@ -1,99999 +1,99999 @@\n", " x\n"),  // one long counted diff hunk
    ]

    /// Inputs built whole for one length: a heredoc whose label is half the input, over a body line ten units short of it,
    /// so comparing the label anywhere but at a line's start is quadratic (M3).
    static let hostileBuilt: [(name: String, make: (Int) -> String)] = [
        ("shell heredoc with a long label", { n in
            "cat <<" + String(repeating: "E", count: n / 2) + "\n" + String(repeating: "E", count: n / 2 - 10)
        }),
        ("Ruby heredoc with a long label", { n in
            "x = <<~" + String(repeating: "E", count: n / 2) + "\n" + String(repeating: "E", count: n / 2 - 10)
        }),
        ("backtick runs of every length", { n in
            // Runs of 1 to 20 backticks, none closed, on one line: each length's code span is looked for at most once.
            var s = ""
            var k = 1, count = 0
            while count < n - 24 { s += String(repeating: "`", count: k) + " x "; count += k + 3; k = k % 20 + 1 }
            return s
        }),
    ]

    /// `pattern` repeated to about `length` UTF-16 units (whole repetitions only, so nothing is cut mid-character).
    static func hostile(_ pattern: String, length: Int) -> String {
        String(repeating: pattern, count: max(1, length / pattern.utf16.count))
    }

    static func hostile(prefix: String, body: String, length: Int) -> String {
        prefix + hostile(body, length: length - prefix.utf16.count)
    }

    /// Every hostile input at about `length` units, with a name for messages.
    static func hostileInputs(length: Int) -> [(name: String, code: String)] {
        hostilePatterns.map { ($0.debugDescription, hostile($0, length: length)) }
            + hostileOpenings.map { ("\($0.prefix.debugDescription) + \($0.body.debugDescription)…", hostile(prefix: $0.prefix, body: $0.body, length: length)) }
            + hostileBuilt.map { ($0.name, $0.make(length)) }
    }

    /// Binary rubbish: random units, every scalar value class, seeded.
    static func rubbish(length: Int, seed: UInt64) -> String {
        var rng = SeededGenerator(seed: seed)
        var scalars = String.UnicodeScalarView()
        var units = 0
        while units < length {
            let pick = UInt32.random(in: 0..<100, using: &rng)
            let value: UInt32
            switch pick {
            case 0..<70: value = UInt32.random(in: 0..<0x80, using: &rng)
            case 70..<85: value = UInt32.random(in: 0x80..<0xD800, using: &rng)
            case 85..<95: value = UInt32.random(in: 0xE000..<0x10000, using: &rng)
            default: value = UInt32.random(in: 0x10000..<0x110000, using: &rng)
            }
            guard let s = Unicode.Scalar(value) else { continue }
            scalars.append(s)
            units += value >= 0x10000 ? 2 : 1
        }
        return String(scalars)
    }

    /// What the fuzz, hostile and scaling tests lex: every language, and the dialects an info word selects (`scss`, `console`).
    struct Target: CustomStringConvertible {
        var language: CodeLanguage
        var infoWord: String?
        var description: String { infoWord ?? language.rawValue }
        func tokens(_ code: String) -> [CodeToken] {
            infoWord.map { Highlighter.tokens(code, infoWord: $0) } ?? Highlighter.tokens(code, language: language)
        }
    }

    static let targets: [Target] = CodeLanguage.allCases.map { Target(language: $0) } + [Target(language: .css, infoWord: "scss"), Target(language: .shell, infoWord: "console")]

    private func seedCode(_ language: CodeLanguage) -> String {
        let code = HighlightFixtures.allCode(for: language)
        return code.isEmpty ? Self.fallbackSeed : code
    }

    private func assertInvariants(_ code: String, _ target: Target, _ what: @autoclosure () -> String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let tokens = target.tokens(code)
        let problems = highlightInvariantViolations(tokens, in: code)
        if !problems.isEmpty {
            XCTFail("\(target) \(what()): \(problems.prefix(5))", file: file, line: line)
        }
    }

    func testRandomMutationsKeepTheInvariants() {
        let alphabet = Array("\"'`/*#<>{}$@\n\t\\ (){}[]=:;.,-+!?%&|xyz019".map(String.init)) + ["😀", "𝒳", "\u{301}", "字"]
        for target in Self.targets {
            var rng = SeededGenerator(seed: 0x51A7 &+ UInt64(target.description.hashValueStable))
            let seed = Array(seedCode(target.language))
            for round in 0..<200 {
                var chars = seed
                let edits = Int.random(in: 1...8, using: &rng)
                for _ in 0..<edits {
                    let at = chars.isEmpty ? 0 : Int.random(in: 0...chars.count, using: &rng)
                    let piece = Character(alphabet.randomElement(using: &rng)!)
                    switch Int.random(in: 0..<3, using: &rng) {
                    case 0: chars.insert(piece, at: at)
                    case 1: if at < chars.count { chars.remove(at: at) }
                    default: if at < chars.count { chars[at] = piece } else { chars.append(piece) }
                    }
                }
                // Cut at a random point too, as half-typed code is.
                if round % 4 == 0, !chars.isEmpty { chars = Array(chars.prefix(Int.random(in: 0...chars.count, using: &rng))) }
                assertInvariants(String(chars), target, "mutation \(round)")
            }
        }
    }

    func testHostileInputsFinish() {
        let hostileFull = Self.hostileInputs(length: Highlighter.maxLength)
        for target in Self.targets {
            for (name, code) in hostileFull {
                assertInvariants(code, target, "hostile \(name)")
            }
            assertInvariants(Self.rubbish(length: Highlighter.maxLength - 1, seed: 7), target, "rubbish")
            for n in 0..<20 {
                assertInvariants(Self.rubbish(length: 200, seed: UInt64(n)), target, "short rubbish \(n)")
            }
        }
    }

    func testOverTheCapThereAreNoTokens() {
        for language in CodeLanguage.allCases {
            let code = seedCode(language)
            var sample = String(repeating: code + "\n", count: Highlighter.maxLength / (code.utf16.count + 1) + 1)
            sample = String(decoding: Array(sample.utf16).prefix(Highlighter.maxLength - 1), as: UTF16.self)
            while sample.utf16.count < Highlighter.maxLength { sample += " " }
            XCTAssertEqual(sample.utf16.count, Highlighter.maxLength)
            if HighlightFixtures.implemented.contains(language) {
                XCTAssertFalse(Highlighter.tokens(sample, language: language).isEmpty, "\(language) at the cap has tokens")
            }
            XCTAssertEqual(Highlighter.tokens(sample + " ", language: language), [], "\(language) over the cap has none")
        }
    }

    /// Runs `body` and returns the CPU seconds the calling thread spent in it (waiting for a core does not count).
    private func cpuSeconds(_ body: () -> Void) -> Double {
        func now() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        }
        let start = now()
        body()
        return now() - start
    }

    private func medianCPU(_ code: String, _ target: Target, runs: Int) -> Double {
        var times: [Double] = []
        for _ in 0..<runs {
            times.append(cpuSeconds { _ = target.tokens(code) })
        }
        return times.sorted()[runs / 2]
    }

    /// The scaling test's sizes. Small enough that 25 targets and every hostile input cost about 20 s of CPU in a debug
    /// build, large enough that a quadratic lexer's small run is far above `scalingFloor` (M1 takes about 0.1 s at 10,000
    /// units), so its ratio stays near 16 (see the Deviations of the plan for the mutations run against these sizes).
    static let scalingSizes = (small: 10_000, big: 40_000)
    static let scalingRuns = 3
    /// Too small a time cannot be divided meaningfully, so the smaller input's time counts as at least this much.
    static let scalingFloor = 0.002

    /// R5: four times the input costs at most eight times the CPU time; a quadratic lexer is far over the bound.
    func testFourTimesTheInputCostsAtMostEightTimes() {
        let (smallSize, bigSize) = Self.scalingSizes
        var worst = (ratio: 0.0, what: "")
        var total = 0.0
        let hostile = zip(Self.hostileInputs(length: smallSize), Self.hostileInputs(length: bigSize)).map { ($0.name, $0.code, $1.code) }
        for target in Self.targets {
            let code = seedCode(target.language) + "\n"
            let inputs = [("fixture", Self.hostile(code, length: smallSize), Self.hostile(code, length: bigSize))] + hostile
            for (what, small, big) in inputs {
                let a = medianCPU(small, target, runs: Self.scalingRuns), b = medianCPU(big, target, runs: Self.scalingRuns)
                total += Double(Self.scalingRuns) * (a + b)
                let ratio = b / max(a, Self.scalingFloor)
                if ratio > worst.ratio { worst = (ratio, "\(target) \(what): \(a) s → \(b) s") }
                XCTAssertLessThanOrEqual(ratio, 8, "\(target) \(what): \(a) s for the small input, \(b) s for 4×")
                if ProcessInfo.processInfo.environment["CI"] == nil {
                    XCTAssertLessThan(b, 0.5, "on a developer machine, \(target) \(what) lexes \(bigSize) units in under half a second")
                }
            }
        }
        print("TIMING: highlight scaling worst ratio \(String(format: "%.2f", worst.ratio)) (\(worst.what)); "
              + "about \(String(format: "%.1f", total)) s of lexing")
    }
}

private extension String {
    /// A hash that does not change between runs (`hashValue` is seeded per process).
    var hashValueStable: UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for u in utf8 { h = (h ^ UInt64(u)) &* 0x100_0000_01B3 }
        return h
    }
}
