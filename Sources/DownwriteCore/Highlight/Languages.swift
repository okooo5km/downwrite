import Foundation

/// The C-family languages' word lists and switches (plan D3). Keyword lists are each language's reserved words in its
/// current version, plus the contextual words that are almost never used as names; contextual words that commonly are
/// (Swift `left`/`none`, Kotlin `value`/`field`/`get`, Java `module`/`to`/`with`) are left plain. Capitalised words are
/// types by the capitalisation rule where the language's convention makes them so, so those lists hold lower-case types.
extension CLikeSpec {
    private static func words(_ s: String) -> Set<String> {
        Set(s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }

    // MARK: C, C++, Objective-C

    private static let cKeywords = words("""
    auto break case const continue default do else enum extern for goto if inline register restrict return sizeof static
    struct switch typedef union volatile while _Alignas _Alignof _Atomic _Complex _Generic _Imaginary _Noreturn
    _Static_assert _Thread_local alignas alignof constexpr static_assert thread_local typeof typeof_unqual
    """)
    private static let cTypes = words("""
    char double float int long short signed unsigned void bool _Bool _BitInt _Decimal32 _Decimal64 _Decimal128
    size_t ssize_t ptrdiff_t intptr_t uintptr_t intmax_t uintmax_t wchar_t char16_t char32_t
    int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t
    """)
    private static let cConstants = words("true false NULL nullptr")
    private static let cDeclarers: [String: Declares] = ["struct": .type, "union": .type, "enum": .type]

    static let c: CLikeSpec = {
        let s = CLikeSpec()
        s.keywords = cKeywords
        s.types = cTypes
        s.constants = cConstants
        s.declarers = cDeclarers
        s.singleQuote = .character
        s.cStringPrefixes = true
        s.digitQuoteSeparators = true
        s.preprocessor = true
        return s
    }()

    static let cpp: CLikeSpec = {
        let s = CLikeSpec(copying: c)
        s.keywords = words("""
        alignas alignof and and_eq asm auto bitand bitor break case catch class compl concept const consteval constexpr
        constinit const_cast continue co_await co_return co_yield decltype default delete do dynamic_cast else enum
        explicit export extern final for friend goto if inline mutable namespace new noexcept not not_eq operator or
        or_eq override private protected public register reinterpret_cast requires return sizeof static static_assert
        static_cast struct switch template this thread_local throw try typedef typeid typename union using virtual
        volatile while xor xor_eq
        """)
        s.types = words("""
        bool char char8_t char16_t char32_t double float int long short signed unsigned void wchar_t
        size_t ssize_t ptrdiff_t intptr_t uintptr_t intmax_t uintmax_t
        int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t
        """)
        s.constants = words("true false nullptr NULL")
        s.declarers = cDeclarers.merging(["class": .type, "typename": .type, "concept": .type]) { a, _ in a }
        s.cppRawStrings = true
        return s
    }()

    static let objc: CLikeSpec = {
        let s = CLikeSpec(copying: c)
        s.keywords = cKeywords.union(words("""
        self super in out inout bycopy byref oneway nonatomic atomic strong weak assign retain readonly readwrite
        unsafe_unretained nullable nonnull null_unspecified null_resettable _Nullable _Nonnull _Null_unspecified
        __weak __strong __block __autoreleasing __unsafe_unretained __kindof __bridge __bridge_transfer
        __bridge_retained __covariant __contravariant
        """))
        s.types = cTypes.union(words("id instancetype Class SEL IMP BOOL"))
        s.constants = words("true false NULL nil Nil YES NO")
        s.objcAt = true
        s.atKeywords = words("""
        interface implementation end protocol class property synthesize dynamic selector encode autoreleasepool try catch
        finally throw optional required private public protected package synchronized import compatibility_alias defs
        available
        """)
        s.capitalisedIsType = true
        s.callBeatsCapital = true
        return s
    }()

    // MARK: Java, Kotlin

    static let java: CLikeSpec = {
        let s = CLikeSpec()
        s.keywords = words("""
        abstract assert break case catch class const continue default do else enum extends final finally for goto if
        implements import instanceof interface native new package private protected public return static strictfp super
        switch synchronized this throw throws transient try volatile while var record sealed permits yield when
        """)
        s.types = words("boolean byte char double float int long short void")
        s.constants = words("true false null")
        s.declarers = ["class": .type, "interface": .type, "enum": .type, "record": .type]
        s.singleQuote = .character
        s.tripleQuotes = true
        s.attributes = true
        s.capitalisedIsType = true
        return s
    }()

    static let kotlin: CLikeSpec = {
        let s = CLikeSpec()
        s.keywords = words("""
        as break class continue do else for fun if in interface is object package return super this throw try typealias
        typeof val var when while by catch constructor finally import init where
        abstract annotation companion const crossinline data enum external final infix inline inner internal lateinit
        noinline open operator out override private protected public reified sealed suspend tailrec vararg
        """)
        s.constants = words("true false null")
        s.declarers = ["fun": .function, "class": .type, "interface": .type, "object": .type, "typealias": .type]
        s.nestedBlockComments = true
        s.interpolation = .dollarBrace
        s.singleQuote = .character
        s.backtick = .identifier
        s.tripleQuotes = true
        s.tripleQuoteEscapes = false
        s.attributes = true
        s.capitalisedIsType = true
        return s
    }()

    // MARK: Go, Rust, Swift

    static let go: CLikeSpec = {
        let s = CLikeSpec()
        s.keywords = words("""
        break case chan const continue default defer else fallthrough for func go goto if import interface map package
        range return select struct switch type var
        """)
        s.types = words("""
        any bool byte comparable complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint
        uint8 uint16 uint32 uint64 uintptr
        """)
        s.constants = words("true false iota nil")
        s.declarers = ["func": .function, "type": .type]
        s.singleQuote = .character
        s.backtick = .rawString
        return s
    }()

    static let rust: CLikeSpec = {
        let s = CLikeSpec()
        s.keywords = words("""
        as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub
        ref return self Self static struct super trait type unsafe use where while
        abstract become box do final gen macro override priv try typeof unsized virtual yield
        """)
        s.memberKeywords = words("await")
        s.types = words("bool char str f32 f64 i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize")
        s.constants = words("true false None")
        s.declarers = ["fn": .function, "struct": .type, "enum": .type, "trait": .type, "type": .type]
        s.nestedBlockComments = true
        s.doubleQuoteMultiline = true
        s.singleQuote = .character
        s.rustStrings = true
        s.rustLifetimes = true
        s.bangMacros = true
        s.hashBracketAttributes = true
        s.capitalisedIsType = true
        return s
    }()

    static let swift: CLikeSpec = {
        let s = CLikeSpec()
        s.keywords = words("""
        associatedtype borrowing class consuming deinit enum extension fileprivate func import init inout internal let
        nonisolated open operator private precedencegroup protocol public rethrows static struct subscript typealias var
        break case catch continue default defer do else fallthrough for guard if in repeat return throw switch where while
        Any as await is self Self super throws try async actor convenience didSet dynamic final get indirect infix lazy
        mutating nonmutating optional override package postfix prefix required set some any unowned weak willSet macro
        isolated sending each
        """)
        s.memberKeywords = words("self init")
        s.constants = words("true false nil")
        s.declarers = ["func": .function, "class": .type, "struct": .type, "enum": .type, "protocol": .type,
                       "actor": .type, "extension": .type, "typealias": .type, "associatedtype": .type]
        s.nestedBlockComments = true
        s.interpolation = .swift
        s.backtick = .identifier
        s.tripleQuotes = true
        s.swiftRawStrings = true
        s.swiftRegexLiterals = true
        s.hashDirectives = true
        s.attributes = true
        s.capitalisedIsType = true
        s.dollarIdentifiers = true
        return s
    }()

    // MARK: JavaScript, TypeScript, PHP

    private static let jsKeywords = words("""
    break case catch class const continue debugger default delete do else export extends finally for function if import
    in instanceof new return super switch this throw try typeof var void while with yield let static implements
    interface package private protected public enum await async of from as
    """)

    static let javascript: CLikeSpec = {
        let s = CLikeSpec()
        s.keywords = jsKeywords
        s.constants = words("true false null undefined NaN Infinity")
        s.declarers = ["function": .function, "class": .type]
        s.singleQuote = .string(multiline: false)
        s.backtick = .template
        s.attributes = true
        s.regexLiterals = true
        s.hashbang = true
        s.capitalisedIsType = true
        s.dollarIdentifiers = true
        return s
    }()

    static let typescript: CLikeSpec = {
        let s = CLikeSpec(copying: javascript)
        s.keywords = jsKeywords.union(words("""
        abstract asserts declare infer is keyof module namespace override readonly satisfies type unique accessor
        """))
        s.types = words("any bigint boolean never number object string symbol unknown")
        s.declarers = ["function": .function, "class": .type, "interface": .type, "type": .type, "enum": .type]
        return s
    }()

    static let php: CLikeSpec = {
        let s = CLikeSpec()
        s.keywords = words("""
        __halt_compiler abstract and as break callable case catch class clone const continue declare default do echo
        else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum eval exit extends final finally fn
        for foreach function global goto if implements include include_once instanceof insteadof interface isset list
        match namespace new or print private protected public readonly require require_once return static switch throw
        trait try unset use var while xor yield self parent die
        """)
        s.types = words("array bool float int iterable mixed never object string void")
        s.constants = words("""
        true false null __class__ __dir__ __file__ __function__ __line__ __method__ __namespace__ __trait__
        __property__
        """)
        s.caseInsensitiveWords = true
        s.declarers = ["function": .function, "fn": .function, "class": .type, "interface": .type, "trait": .type,
                       "enum": .type]
        s.hashLineComments = true
        s.hashBracketAttributes = true
        s.doubleQuoteMultiline = true
        s.interpolation = .php
        s.arrowMembers = true
        s.singleQuote = .string(multiline: true)
        s.backtick = .string
        s.capitalisedIsType = true
        s.dollarIdentifiers = true
        s.phpMode = true
        s.phpHeredocs = true
        return s
    }()
}
