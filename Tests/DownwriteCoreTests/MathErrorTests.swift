import XCTest
@testable import DownwriteCore

/// The sentence a formula that cannot be typeset shows (R17, D7): one per SwiftMath error code and per Downwrite reason, in
/// Downwrite's own words, built from the offending piece of source.
final class MathErrorTests: XCTestCase {
    private func note(_ kind: MathError.Kind, _ detail: String = "", _ context: String = "") -> String {
        MathError.note(kind: kind, detail: detail, context: context)
    }

    func testCode1Braces() {
        XCTAssertEqual(MathError.Kind(code: 1), .mismatchBraces)
        XCTAssertEqual(note(.mismatchBraces), "Missing closing brace.")
        XCTAssertEqual(note(.extraClosingBrace), "A closing brace has no opening brace.")
        XCTAssertEqual(MathError.Kind.extraClosingBrace.code, 1)
    }

    func testCode2Commands() {
        XCTAssertEqual(MathError.Kind(code: 2), .invalidCommand)
        XCTAssertEqual(note(.invalidCommand, #"\foo"#), #"Unknown command \foo."#)
        XCTAssertEqual(note(.invalidCommand), "Unknown command.")
        XCTAssertEqual(note(.missingOperatorName), #"\operatorname needs a name in braces after it."#)
        XCTAssertEqual(note(.unsupportedNot, #"\alpha"#), #"\not cannot be put before \alpha."#)
        XCTAssertEqual(MathError.Kind.unsupportedNot.code, 2)
        XCTAssertEqual(MathError.Kind.missingOperatorName.code, 2)
    }

    func testCode3MissingCharacter() {
        XCTAssertEqual(MathError.Kind(code: 3), .characterNotFound)
        XCTAssertEqual(note(.characterNotFound, "]"), "Missing ].")
        XCTAssertEqual(note(.characterNotFound, "{"), "Missing {.")
        XCTAssertEqual(note(.characterNotFound), "A closing character is missing.")
    }

    func testCode4MissingDelimiter() {
        XCTAssertEqual(MathError.Kind(code: 4), .missingDelimiter)
        XCTAssertEqual(note(.missingDelimiter, #"\left"#), #"\left needs a delimiter after it."#)
        XCTAssertEqual(note(.missingDelimiter), #"\left or \right needs a delimiter after it."#)
    }

    func testCode5InvalidDelimiter() {
        XCTAssertEqual(MathError.Kind(code: 5), .invalidDelimiter)
        XCTAssertEqual(note(.invalidDelimiter, "x", #"\left"#), #"x cannot follow \left."#)
        XCTAssertEqual(note(.invalidDelimiter, "x"), #"x cannot follow \left or \right."#)
    }

    func testCode6MissingRight() {
        XCTAssertEqual(MathError.Kind(code: 6), .missingRight)
        XCTAssertEqual(note(.missingRight), #"\left has no matching \right."#)
    }

    func testCode7MissingLeft() {
        XCTAssertEqual(MathError.Kind(code: 7), .missingLeft)
        XCTAssertEqual(note(.missingLeft), #"\right has no matching \left."#)
    }

    func testCode8Environments() {
        XCTAssertEqual(MathError.Kind(code: 8), .invalidEnv)
        XCTAssertEqual(note(.invalidEnv, "array"), "Unknown environment array.")
        XCTAssertEqual(note(.mismatchedEnd, "b", "a"), #"\end{b} does not close \begin{a}."#)
        XCTAssertEqual(note(.mismatchedEnd, "b"), #"\end does not match its \begin."#)
        XCTAssertEqual(note(.invalidAlignment, "x"), "Column alignment x must be l, c or r.")
        XCTAssertEqual(MathError.Kind.mismatchedEnd.code, 8)
        XCTAssertEqual(MathError.Kind.invalidAlignment.code, 8)
    }

    func testCode9MissingEnvironment() {
        XCTAssertEqual(MathError.Kind(code: 9), .missingEnv)
        XCTAssertEqual(note(.missingEnv), #"& and \\ only work inside an environment such as aligned."#)
    }

    func testCode10MissingBegin() {
        XCTAssertEqual(MathError.Kind(code: 10), .missingBegin)
        XCTAssertEqual(note(.missingBegin), #"\end has no matching \begin."#)
    }

    func testCode11MissingEnd() {
        XCTAssertEqual(MathError.Kind(code: 11), .missingEnd)
        XCTAssertEqual(note(.missingEnd), #"\begin has no matching \end."#)
    }

    func testCode12Columns() {
        XCTAssertEqual(MathError.Kind(code: 12), .invalidNumColumns)
        XCTAssertEqual(note(.invalidNumColumns, "split"), "The split environment has the wrong number of columns.")
        XCTAssertEqual(note(.invalidNumColumns), "This environment has the wrong number of columns.")
    }

    func testCode13Internal() {
        XCTAssertEqual(MathError.Kind(code: 13), .internalError)
        XCTAssertEqual(MathError.Kind(code: 99), .internalError, "an unknown code")
        XCTAssertEqual(note(.internalError), "This formula could not be typeset.")
    }

    func testCode14Limits() {
        XCTAssertEqual(MathError.Kind(code: 14), .invalidLimits)
        XCTAssertEqual(note(.invalidLimits, #"\nolimits"#), #"\nolimits only works after an operator such as \sum."#)
        XCTAssertEqual(note(.invalidLimits), #"\limits only works after an operator such as \sum."#)
    }

    func testTooLong() {
        XCTAssertNil(MathError.Kind.tooLong.code)
        XCTAssertEqual(note(.tooLong), "This formula is too long to typeset (over 4,096 characters).")
    }

    func testTooDeep() {
        XCTAssertNil(MathError.Kind.tooDeep.code)
        XCTAssertEqual(note(.tooDeep), "This formula is nested too deeply to typeset (over 32 levels).")
    }

    func testFontMissing() {
        XCTAssertNil(MathError.Kind.fontMissing.code)
        XCTAssertEqual(note(.fontMissing), "The math font could not be loaded.")
    }

    /// Every code from 1 to 14 has a kind that maps back to it, and every note is one sentence with no code or parser wording in it.
    func testEveryCodeAndKindHasOneSentence() {
        for code in 1...14 { XCTAssertEqual(MathError.Kind(code: code).code, code, "code \(code)") }
        for kind in MathError.Kind.allCases {
            for n in [note(kind), note(kind, "x", "y")] {
                XCTAssertTrue(n.hasSuffix("."), "\(kind): \(n)")
                XCTAssertEqual(n.filter { $0 == "\n" }.count, 0, "\(kind)")
                for parserWord in ["Mismatched", "Invalid", "Expected", "error", "code"] {
                    XCTAssertFalse(n.contains(parserWord), "\(kind): \(n)")
                }
            }
        }
        XCTAssertEqual(note(.invalidCommand, "  \\foo \n"), #"Unknown command \foo."#, "the piece is trimmed")
    }
}
