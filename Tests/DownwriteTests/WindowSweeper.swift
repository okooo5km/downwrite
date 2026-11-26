import XCTest
import AppKit

/// Closes every window a test left open once that test finishes.
///
/// `EditorHarness` (and a few tests) put a real window on screen, because layout, drawing and overlay positions need one, and
/// nothing ever closed it. A full run of the app tests left several hundred windows stacked on the desktop until the
/// process exited. With the sweeper installed, at most one test's windows are open at a time.
///
/// `EditorHarness.init` installs it (once; later calls do nothing) and from then on it closes every visible window after each
/// test, whoever built it. `isReleasedWhenClosed` is cleared before `close()`, since ARC still owns the window (see CLAUDE.md).
final class WindowSweeper: NSObject, XCTestObservation {
    nonisolated(unsafe) private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        XCTestObservationCenter.shared.addTestObserver(WindowSweeper())
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
        MainActor.assumeIsolated {
            for window in NSApp?.windows ?? [] where window.isVisible || window.isMiniaturized {
                window.isReleasedWhenClosed = false
                window.orderOut(nil)
                window.close()
            }
        }
    }
}
