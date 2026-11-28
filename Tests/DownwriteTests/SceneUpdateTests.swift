import XCTest
import SwiftUI
import AppKit
@testable import Downwrite
@testable import DownwriteCore

/// A keystroke runs no SwiftUI body of the window (2026-11-27-perf-pass, stage 8): the document is the scene's input by load, not by
/// text (`DocumentHandle`), so typing, which writes the document on every key, neither runs `EditorScene.body` nor calls the editor's
/// `updateNSView`, and the pill's count arriving after the pause redraws only the pill; a new load of the document (a revert, a reload
/// from disk) still reaches the editor. okooo5km(十里)
@MainActor
final class SceneUpdateTests: XCTestCase {
    /// Stands in for `DocumentGroup`: holds the document and builds the window's content again whenever it changes.
    private final class Store: ObservableObject { @Published var document: MarkdownDocument; init(_ d: MarkdownDocument) { document = d } }
    private struct Host: View {
        @ObservedObject var store: Store
        var body: some View { EditorScene.window(for: $store.document, fileURL: nil) }
    }

    private func spin(for seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    }

    private func spin(timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        return condition()
    }

    private func editor(in view: NSView) -> EditorTextView? {
        if let tv = view as? EditorTextView { return tv }
        for v in view.subviews { if let tv = editor(in: v) { return tv } }
        return nil
    }

    private func make(_ text: String) -> (Store, NSWindow, EditorTextView) {
        _ = NSApplication.shared
        WindowSweeper.install()
        let store = Store(MarkdownDocument(text: text))
        let host = NSHostingView(rootView: Host(store: store))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 760), styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.orderFront(nil)
        addTeardownBlock { MainActor.assumeIsolated { w.close() } }
        XCTAssertTrue(spin { editor(in: host) != nil })
        let tv = editor(in: host)!
        w.makeFirstResponder(tv)
        spin(for: 0.3)                                             // (the first count, the window readers, the first layout)
        return (store, w, tv)
    }

    func testTypingRunsNoBodyOfTheWindow() {
        let (store, _, tv) = make(longPlainDocument(paragraphs: 200))
        let counts = RenderCounts.shared
        let scene = counts.editorScene, updates = counts.editorUpdates, pill = counts.statusPill, models = counts.windowModels
        tv.setSelectedRange(NSRange(location: 40, length: 0))
        for c in "typed into the window " {
            tv.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0))
            spin(for: 0.01)                                        // (SwiftUI handles the document change between keys)
        }
        XCTAssertTrue(EditorCoordinator.sameUnits(store.document.text, tv.string), "every key reached the document")
        XCTAssertEqual(counts.editorScene, scene, "no key ran EditorScene.body")
        XCTAssertEqual(counts.editorUpdates, updates, "no key called the editor's updateNSView")
        XCTAssertEqual(counts.statusPill, pill, "no key ran the pill's body")
        print("WINDOW-MODELS: \(models) made by the time the window opened, \(counts.windowModels - models) during 22 keys")
        XCTAssertEqual(counts.windowModels, models, "no key made a window model (DocumentGroup builds the scene again on every key)")
        // The count after the pause redraws the pill, and only the pill.
        XCTAssertTrue(spin { counts.statusPill > pill })
        spin(for: 0.1)
        XCTAssertEqual(counts.editorScene, scene, "the word count did not run the scene's body")
        XCTAssertEqual(counts.editorUpdates, updates)
    }

    /// `DocumentGroup` builds the scene's value again on every key: building it makes none of the window's models.
    func testBuildingTheSceneMakesNoModel() {
        var doc = MarkdownDocument(text: "x")
        let b = Binding(get: { doc }, set: { doc = $0 })
        let before = RenderCounts.shared.windowModels
        for _ in 0..<10 { _ = EditorScene.window(for: b, fileURL: nil) }
        XCTAssertEqual(RenderCounts.shared.windowModels - before, 0)
    }

    func testANewLoadOfTheDocumentReachesTheEditor() {
        let (store, _, tv) = make("old text here")
        let scene = RenderCounts.shared.editorScene
        store.document = MarkdownDocument(text: "new text from disk")
        XCTAssertTrue(spin { tv.string == "new text from disk" }, "a revert or a reload is shown")
        XCTAssertGreaterThan(RenderCounts.shared.editorScene, scene)
    }
}
