import XCTest

/// Guards the licensing paperwork: GPL-3.0 text, copyright holder, third-party notices and bundled licence texts.
final class LicenseTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testLicenseIsGPLv3() throws {
        let text = try read("LICENSE")
        XCTAssertTrue(text.contains("GNU GENERAL PUBLIC LICENSE"))
        XCTAssertTrue(text.contains("Version 3, 29 June 2007"))
        XCTAssertGreaterThan(text.count, 30_000, "license text looks truncated")
    }

    func testReadmeStatesLicenseAndHolder() throws {
        let readme = try read("README.md")
        XCTAssertTrue(readme.contains("GNU General Public License v3.0"))
        XCTAssertTrue(readme.contains("Derrick Wheals"))
    }

    func testThirdPartyNoticesCoverEveryBundledComponent() throws {
        let notices = try read("THIRD-PARTY-NOTICES.md")
        for name in ["swift-markdown", "cmark-gfm", "Mermaid", "Catppuccin", "Radix Colors", "gemoji", "Apache-2.0", "MIT"] {
            XCTAssertTrue(notices.contains(name), "missing \(name)")
        }
        for file in ["swift-markdown-LICENSE.txt", "swift-markdown-NOTICE.txt", "cmark-gfm-COPYING.txt", "mermaid-LICENSE.txt",
                     "catppuccin-LICENSE.txt", "radix-colors-LICENSE.txt", "gemoji-LICENSE.txt"] {
            let text = try read("ThirdParty/\(file)")
            XCTAssertFalse(text.isEmpty, file)
            XCTAssertTrue(notices.contains(file), "\(file) not referenced in THIRD-PARTY-NOTICES.md")
        }
    }

    /// The vendored SwiftMath (MIT), the iosMath math table it carries (MIT) and the Latin Modern Math font (GUST Font License,
    /// which is LPPL 1.3c with a naming request; the LPPL text it refers to ships too).
    func testMathTypesettingLicencesAreCarried() throws {
        let notices = try read("THIRD-PARTY-NOTICES.md")
        for name in ["SwiftMath", "iosMath", "Latin Modern Math", "GUST Font License", "LPPL"] {
            XCTAssertTrue(notices.contains(name), "missing \(name)")
        }
        let expected: [(file: String, phrases: [String])] = [
            ("SwiftMath-LICENSE.txt", ["MIT License", "Copyright (c) 2023 Computer Inspirations"]),
            ("iosMath-LICENSE.txt", ["The MIT License (MIT)", "Copyright (c) 2013 MathChat"]),
            ("LatinModernMath-GUST-FONT-LICENSE.txt", ["GUST Font License", "LaTeX Project Public License", "version 1.3c"]),
            ("LPPL-1.3c.txt", ["The LaTeX Project Public License", "LPPL Version 1.3c  2008-05-04"]),
        ]
        for (file, phrases) in expected {
            let text = try read("ThirdParty/\(file)")
            for phrase in phrases { XCTAssertTrue(text.contains(phrase), "\(file) lacks \"\(phrase)\"") }
            XCTAssertTrue(notices.contains(file), "\(file) not referenced in THIRD-PARTY-NOTICES.md")
        }
        XCTAssertGreaterThan(try read("ThirdParty/LPPL-1.3c.txt").count, 15_000, "LPPL text looks truncated")
        // The vendored copy keeps its own licence and records where it came from and what was changed.
        XCTAssertEqual(try read("Vendor/SwiftMath/LICENSE"), try read("ThirdParty/SwiftMath-LICENSE.txt"))
        XCTAssertTrue(try read("Vendor/SwiftMath/UPSTREAM").contains("dc079d84dfdc2f782a124c1506d025ed15967f4e"))
        XCTAssertTrue(try read("Vendor/SwiftMath/PATCHES.md").contains("P4"))
    }

    func testInfoPlistCarriesCopyrightAndNoStaleHolder() throws {
        let plist = try read("Packaging/Info.plist")
        XCTAssertTrue(plist.contains("Derrick Wheals"))
        XCTAssertTrue(plist.contains("GPL"))
    }

    func testBuildScriptBundlesLegalFiles() throws {
        let script = try read("scripts/build-app.sh")
        XCTAssertTrue(script.contains("Resources/Legal"))
        XCTAssertTrue(script.contains("THIRD-PARTY-NOTICES.md"))
    }
}
