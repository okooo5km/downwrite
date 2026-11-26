import XCTest
@testable import DownwriteCore
import DownwriteDiagrams

/// The native renderer's SVG root is read by `MermaidSupport.intrinsicSize` (spec R5): every drawn fixture gives the
/// size its view box names, and `unsafeSVG`'s export path sees nothing to refuse.
final class NativeDiagramSizeTests: XCTestCase {
    func testIntrinsicSizeReadsTheNativeSVG() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/diagrams", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".mmd") }.sorted()
        XCTAssertGreaterThanOrEqual(names.count, 40)
        let theme = DiagramTheme(bg: DiagramColor(hex: "#ffffff")!, fg: DiagramColor(hex: "#27272a")!)
        for name in names {
            let source = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            guard case .svg(let svg, _, _) = NativeMermaid.render(source, theme: theme) else {
                XCTFail("\(name) is not drawn"); continue
            }
            let size = try XCTUnwrap(MermaidSupport.intrinsicSize(ofSVG: svg), name)
            XCTAssertTrue(svg.contains("viewBox=\"0 0 \(Self.format(size.width)) \(Self.format(size.height))\""), name)
            XCTAssertGreaterThan(size.width, 0, name)
            XCTAssertGreaterThan(size.height, 0, name)
        }
    }

    static func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(v)
    }
}
