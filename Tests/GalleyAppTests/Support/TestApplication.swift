import AppKit
import XCTest

/// Starts AppKit for tests. From then on, a test that leaves a window behind fails: one full run once held 700
/// of them and 11 GB.
@MainActor
enum TestApplication {
    private static let leftoverWindowCheck: LeftoverWindowCheck = {
        let check = LeftoverWindowCheck()
        XCTestObservationCenter.shared.addTestObserver(check)
        return check
    }()

    static func start() {
        // While the display sleeps, the animation of an opening window never ends, and each one keeps a thread busy.
        // After some fifty windows nothing else would run in the background.
        // Without a choice of the user, scroll bars turn from overlays into permanent ones as soon as macOS finds a
        // mouse. On a CI machine that comes shortly after a test process starts, and wraps the text anew.
        UserDefaults.standard.register(defaults: [
            "NSAutomaticWindowAnimationsEnabled": false,
            "AppleShowScrollBars": "Always"
        ])
        _ = NSApplication.shared
        _ = leftoverWindowCheck
    }
}

private final class LeftoverWindowCheck: NSObject, XCTestObservation {
    func testCaseWillStart(_ testCase: XCTestCase) {
        let before = MainActor.assumeIsolated { Set(NSApp.windows.map(ObjectIdentifier.init)) }
        // The first teardown block to be added is the last to run.
        testCase.addTeardownBlock { @MainActor in
            let open = NSApp.windows.filter { $0.isVisible && !before.contains(ObjectIdentifier($0)) }
            XCTAssertTrue(open.isEmpty, "close these windows: \(open.map { "\(type(of: $0)) \($0.title)" })")
            // A closed window goes away once nothing holds on to it. AppKit keeps one or two of its own.
            XCTAssertLessThan(before.count, 10, "earlier tests keep their windows in memory")
        }
    }
}

extension XCTestCase {
    /// User defaults in a folder of their own. In `~/Library/Preferences` they would leave a file behind, because
    /// macOS writes it again some seconds after a test deletes it.
    func makeTestDefaults() throws -> UserDefaults {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-defaults-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("defaults").path))
    }
}
