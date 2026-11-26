import Foundation

/// Why a formula could not be typeset, and the one sentence the reader is shown for it (R17, decision D7). The app maps SwiftMath's
/// error code and its fixed message onto a `Kind` and the offending piece of source (`MathRenderer.swift`); the sentence is written
/// here, in Downwrite's own words, and never shows an internal code or the typesetter's own text.
public enum MathError {
    public enum Kind: Equatable, Sendable, CaseIterable {
        // SwiftMath's `MTParseErrors` (codes 1 to 14), some split by what its message says.
        /// Code 1: a `{` is never closed.
        case mismatchBraces
        /// Code 1: a `}` with no `{` before it.
        case extraClosingBrace
        /// Code 2: `detail` is the command, `\foo`.
        case invalidCommand
        /// Code 2: `\operatorname` with no name after it.
        case missingOperatorName
        /// Code 2: `\not` before a command it cannot negate; `detail` is that command.
        case unsupportedNot
        /// Code 3: `detail` is what is missing (`]`, `{`, `}`, or a description of it).
        case characterNotFound
        /// Code 4: `detail` is `\left` or `\right`.
        case missingDelimiter
        /// Code 5: `detail` is the delimiter given, `context` the command it follows.
        case invalidDelimiter
        /// Code 6.
        case missingRight
        /// Code 7.
        case missingLeft
        /// Code 8: `detail` is the environment's name.
        case invalidEnv
        /// Code 8: `\end{detail}` after `\begin{context}`.
        case mismatchedEnd
        /// Code 8: a column alignment that is not `l`, `c` or `r`; `detail` is what was given.
        case invalidAlignment
        /// Code 9.
        case missingEnv
        /// Code 10.
        case missingBegin
        /// Code 11.
        case missingEnd
        /// Code 12: `detail` is the environment's name.
        case invalidNumColumns
        /// Code 13.
        case internalError
        /// Code 14: `detail` is `\limits` or `\nolimits`.
        case invalidLimits
        // Downwrite's own.
        /// Over `MathLimits.maxLength` UTF-16 units (D8).
        case tooLong
        /// Nested deeper than `MathLimits.maxDepth` (D8).
        case tooDeep
        /// The math font or its table could not be loaded (a broken app bundle).
        case fontMissing

        /// The SwiftMath error code this kind stands for; nil for Downwrite's own.
        public var code: Int? {
            switch self {
            case .mismatchBraces, .extraClosingBrace: return 1
            case .invalidCommand, .missingOperatorName, .unsupportedNot: return 2
            case .characterNotFound: return 3
            case .missingDelimiter: return 4
            case .invalidDelimiter: return 5
            case .missingRight: return 6
            case .missingLeft: return 7
            case .invalidEnv, .mismatchedEnd, .invalidAlignment: return 8
            case .missingEnv: return 9
            case .missingBegin: return 10
            case .missingEnd: return 11
            case .invalidNumColumns: return 12
            case .internalError: return 13
            case .invalidLimits: return 14
            case .tooLong, .tooDeep, .fontMissing: return nil
            }
        }

        /// The kind for a SwiftMath code when its message says nothing more (an unknown code is an internal error).
        public init(code: Int) {
            switch code {
            case 1: self = .mismatchBraces
            case 2: self = .invalidCommand
            case 3: self = .characterNotFound
            case 4: self = .missingDelimiter
            case 5: self = .invalidDelimiter
            case 6: self = .missingRight
            case 7: self = .missingLeft
            case 8: self = .invalidEnv
            case 9: self = .missingEnv
            case 10: self = .missingBegin
            case 11: self = .missingEnd
            case 12: self = .invalidNumColumns
            case 14: self = .invalidLimits
            default: self = .internalError
            }
        }
    }

    /// The sentence shown for a formula that cannot be typeset: one sentence, ending with a full stop. `detail` and `context` are the
    /// pieces of source each kind describes; an empty one gives a sentence that does without it.
    public static func note(kind: Kind, detail: String = "", context: String = "") -> String {
        let d = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let c = context.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .mismatchBraces:
            return "Missing closing brace."
        case .extraClosingBrace:
            return "A closing brace has no opening brace."
        case .invalidCommand:
            return d.isEmpty ? "Unknown command." : "Unknown command \(d)."
        case .missingOperatorName:
            return "\\operatorname needs a name in braces after it."
        case .unsupportedNot:
            return d.isEmpty ? "\\not cannot be used here." : "\\not cannot be put before \(d)."
        case .characterNotFound:
            return d.isEmpty ? "A closing character is missing." : "Missing \(d)."
        case .missingDelimiter:
            return "\(d.isEmpty ? "\\left or \\right" : d) needs a delimiter after it."
        case .invalidDelimiter:
            let command = c.isEmpty ? "\\left or \\right" : c
            return d.isEmpty ? "\(command) needs a delimiter after it." : "\(d) cannot follow \(command)."
        case .missingRight:
            return "\\left has no matching \\right."
        case .missingLeft:
            return "\\right has no matching \\left."
        case .invalidEnv:
            return d.isEmpty ? "Unknown environment." : "Unknown environment \(d)."
        case .mismatchedEnd:
            guard !d.isEmpty, !c.isEmpty else { return "\\end does not match its \\begin." }
            return "\\end{\(d)} does not close \\begin{\(c)}."
        case .invalidAlignment:
            return d.isEmpty ? "A column alignment must be l, c or r." : "Column alignment \(d) must be l, c or r."
        case .missingEnv:
            return "& and \\\\ only work inside an environment such as aligned."
        case .missingBegin:
            return "\\end has no matching \\begin."
        case .missingEnd:
            return "\\begin has no matching \\end."
        case .invalidNumColumns:
            return d.isEmpty ? "This environment has the wrong number of columns." : "The \(d) environment has the wrong number of columns."
        case .internalError:
            return "This formula could not be typeset."
        case .invalidLimits:
            return "\(d.isEmpty ? "\\limits" : d) only works after an operator such as \\sum."
        case .tooLong:
            return "This formula is too long to typeset (over \(grouped(MathLimits.maxLength)) characters)."
        case .tooDeep:
            return "This formula is nested too deeply to typeset (over \(MathLimits.maxDepth) levels)."
        case .fontMissing:
            return "The math font could not be loaded."
        }
    }

    /// `4096` as `4,096`, the same on every platform and locale.
    private static func grouped(_ n: Int) -> String {
        var digits = Array(String(n))
        var out = ""
        while digits.count > 3 {
            out = "," + String(digits.suffix(3)) + out
            digits.removeLast(3)
        }
        return String(digits) + out
    }
}
