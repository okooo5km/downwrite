import XCTest

/// Guards the vendoring rules of the native Mermaid change.
///
/// R24: the ELK layout engine (elk-swift) is not a dependency and no vendored
/// file imports it. D12: nothing in the target uses an API that does not exist
/// in swift-corelibs-foundation on Linux, and there is one code path on every
/// platform.
final class VendoringGuardTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func swiftSources() throws -> [(path: String, text: String)] {
        let dir = root.appendingPathComponent("Sources/DownwriteDiagrams")
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
        var files: [(String, String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            files.append((url.path, try String(contentsOf: url, encoding: .utf8)))
        }
        return files.sorted { $0.0 < $1.0 }
    }

    func testThePackageNamesNoELK() throws {
        for name in ["Package.swift", "Package.resolved"] {
            let url = root.appendingPathComponent(name)
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertNil(text.range(of: "elk", options: .caseInsensitive), "\(name) names elk")
        }
    }

    func testNoSourceImportsElkSwift() throws {
        let files = try swiftSources()
        XCTAssertGreaterThan(files.count, 50, "the vendored sources were not found under \(root.path)")
        for file in files {
            XCTAssertFalse(file.text.contains("import ElkSwift"), "\(file.path) imports ElkSwift")
        }
    }

    func testNoSourceUsesAPlatformOnlyAPI() throws {
        let forbidden = ["os_unfair_lock", "as NSString", "import CoreGraphics", "import Darwin", "import AppKit", "CGFloat"]
        for file in try swiftSources() {
            for word in forbidden {
                XCTAssertFalse(file.text.contains(word), "\(file.path) contains \(word)")
            }
        }
    }
}
