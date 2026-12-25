import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class FindBarBannerTests: XCTestCase {
    private func showConflict(in editor: EditorHarness) {
        let details = DiskConflictDetails(
            fileURL: URL(fileURLWithPath: "/tmp/a.md"), diskInode: 1, diskSHA256: Data([1]), diskText: "disk\n"
        )
        editor.controller.conflictBannerView.apply(state: .visible(details))
        editor.controller.scrollView.tile()
        editor.layout()
    }

    func testTheBarAndTheConflictBannerStackAboveTheText() {
        let editor = openEditor("word\n")
        let scrollView = editor.controller.scrollView
        let banner = editor.controller.conflictBannerView
        editor.find.open()
        let alone = editor.bar.frame
        XCTAssertEqual(scrollView.contentView.frame.minY, alone.maxY)

        showConflict(in: editor)
        XCTAssertEqual(editor.bar.frame.origin, alone.origin, "the field being typed in stays put")
        XCTAssertEqual(banner.frame.minY, editor.bar.frame.maxY)
        XCTAssertEqual(scrollView.contentView.frame.minY, banner.frame.maxY)
        XCTAssertEqual(scrollView.contentView.frame.maxY, scrollView.bounds.maxY)
        XCTAssertEqual(banner.frame.height, ConflictBannerView.preferredHeight)

        editor.find.open(showingReplace: true)
        XCTAssertEqual(banner.frame.minY, editor.bar.frame.maxY)
        XCTAssertGreaterThan(editor.bar.frame.height, alone.height)

        let size = scrollView.frame.size
        for height in stride(from: CGFloat(0), through: 200, by: 25) {
            scrollView.setFrameSize(NSSize(width: size.width, height: height))
            scrollView.tile()
            XCTAssertLessThanOrEqual(banner.frame.maxY, height, "nothing sticks out of a window this low")
            XCTAssertGreaterThanOrEqual(scrollView.contentView.frame.height, 0)
        }
        scrollView.setFrameSize(size)
        scrollView.tile()

        editor.press(.escape)
        XCTAssertEqual(banner.frame.minY, 0)
        XCTAssertEqual(scrollView.contentView.frame.minY, banner.frame.maxY)
    }

    private var isTilingAgain = false

    @objc private func tileAgain(_ notification: Notification) {
        guard !isTilingAgain, let view = notification.object as? NSView else {
            return
        }
        isTilingAgain = true
        view.enclosingScrollView?.tile()
        isTilingAgain = false
    }

    func testTheTextStartsRightBelowTheBarsWhenAppKitTilesAgainMeanwhile() throws {
        let editor = openEditor(String(repeating: "word\n\n", count: 200))
        let scrollView = editor.controller.scrollView
        editor.find.open()
        showConflict(in: editor)
        let clipView = scrollView.contentView
        let scroller = try XCTUnwrap(scrollView.verticalScroller)
        for view in [clipView, scroller, editor.bar] {
            view.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(tileAgain), name: NSView.frameDidChangeNotification, object: view)
            defer { center.removeObserver(self) }
            for showsReplaceRow in [true, false] {
                editor.bar.showsReplaceRow = showsReplaceRow
                scrollView.tile()
                let bottom = editor.controller.conflictBannerView.frame.maxY
                XCTAssertGreaterThan(bottom, editor.bar.frame.maxY)
                XCTAssertEqual(clipView.frame.minY, bottom, "\(view.className)")
                XCTAssertEqual(clipView.frame.maxY, scrollView.bounds.maxY, "\(view.className)")
                XCTAssertEqual(scroller.frame.minY, bottom, "\(view.className)")
            }
        }
    }

    func testEveryControlFitsAtEveryWidth() {
        for width in stride(from: CGFloat(320), through: 1_400, by: 60) {
            let editor = openEditor("word word\n", width: width)
            editor.find.open(showingReplace: true)
            editor.typeInField("word")
            checkThatEveryControlFits(in: editor, "\(width)")
            let height = editor.bar.frame.height
            for (inText, all) in [(8, 65), (1_234, 2_345), (206_896, 221_881)] {
                editor.bar.question = ReplaceAllQuestion(inText: inText, all: all)
                editor.layout()
                checkThatEveryControlFits(in: editor, "\(width), asking about \(all)")
                XCTAssertEqual(editor.bar.frame.height, height, "the question moves nothing below the bar")
                for button in [editor.bar.replaceButton, editor.bar.replaceAllButton] {
                    XCTAssertGreaterThanOrEqual(
                        button.frame.width, button.attributedTitle.size().width, "\(button.title) at \(width)"
                    )
                }
            }
        }
    }

    private func checkThatEveryControlFits(in editor: EditorHarness, _ what: String) {
        let bar = editor.bar
        let controls: [NSView] = [
            bar.replaceRowButton, bar.queryField.superview!, bar.caseButton, bar.wholeWordButton,
            bar.regularExpressionButton, bar.previousButton, bar.nextButton, bar.doneButton,
            bar.replacementField.superview!, bar.replaceButton, bar.replaceAllButton
        ]
        let frames = controls.map { $0.convert($0.bounds, to: bar) }
        for (index, frame) in frames.enumerated() {
            XCTAssertTrue(bar.bounds.contains(frame), "control \(index), \(what)")
            for other in frames[(index + 1)...] {
                XCTAssertFalse(frame.intersects(other), "control \(index) overlaps, \(what)")
            }
        }
        XCTAssertGreaterThan(bar.queryField.frame.width, 100, what)
    }

    func testTheFocusedFieldAndTheSwitchesThatAreOnStandOut() {
        let editor = openEditor("word\n")
        func border(_ field: NSView) -> CGColor? { field.superview?.layer?.borderColor }
        editor.find.open(showingReplace: true)
        XCTAssertNotEqual(border(editor.bar.queryField), border(editor.bar.replacementField))
        let focused = border(editor.bar.queryField)
        editor.find.open(showingReplace: true)
        XCTAssertEqual(border(editor.bar.queryField), focused, "still focused after Cmd+F again")
        editor.press(.tab)
        XCTAssertEqual(border(editor.bar.replacementField), focused)
        XCTAssertNotEqual(border(editor.bar.queryField), focused)

        for button in [editor.bar.caseButton, editor.bar.wholeWordButton, editor.bar.regularExpressionButton] {
            let off = button.layer?.backgroundColor
            button.performClick(nil)
            XCTAssertNotEqual(button.layer?.backgroundColor, off)
            button.performClick(nil)
            XCTAssertEqual(button.layer?.backgroundColor, off)
        }
    }

    func testTheOutlineAndTheLineNumbersStayBelowTheBars() {
        let controller = MainWindowController(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
            initialMode: .monospaceWriter,
            autoWatchFiles: false,
            sessionStore: SessionStore(
                fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("find-\(UUID().uuidString).json")
            )
        )
        let window = controller.window!
        addTeardownBlock { @MainActor in
            controller.shutdownWorkspaces()
            controller.close()
        }
        _ = controller.openScratchDocument(text: "# One\n\nText\n\n# Two\n", title: "Notes", chromeMode: .monospaceWriter)
        controller.setOutlineVisible(true)
        let find = controller.editorController.find
        func inWindow(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
        let outline = controller.floatingOutlinePopoverView
        let before = inWindow(outline)
        for showsReplace in [false, true] {
            find.open(showingReplace: showsReplace)
            window.layoutIfNeeded()
            XCTAssertFalse(outline.isHidden)
            XCTAssertFalse(inWindow(outline).intersects(inWindow(find.bar)))
        }
        window.setContentSize(NSSize(width: 480, height: 320))
        window.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(inWindow(outline).minY, 0, "it stays inside a low window")
        window.setContentSize(NSSize(width: 900, height: 700))
        find.close()
        window.layoutIfNeeded()
        XCTAssertEqual(inWindow(outline), before)

        controller.setChromeMode(.technicalIDE)
        find.open()
        window.layoutIfNeeded()
        let gutter = controller.lineNumberGutterView
        XCTAssertTrue(gutter.clipsToBounds)
        XCTAssertFalse(inWindow(gutter).intersects(inWindow(find.bar)))
    }

    func testTheBarIsReachableByAssistiveTechnology() {
        let editor = openEditor("word\n")
        let scrollView = editor.controller.scrollView
        XCTAssertFalse(scrollView.accessibilityChildren()!.contains { $0 is FindBarView })
        editor.find.open()
        XCTAssertTrue(scrollView.accessibilityChildren()!.contains { $0 as? FindBarView === editor.bar })
        let center = editor.window.convertPoint(
            toScreen: editor.bar.nextButton.convert(NSPoint(x: 5, y: 5), to: nil)
        )
        XCTAssertTrue(scrollView.accessibilityHitTest(center) as AnyObject? !== scrollView)
        for button in [
            editor.bar.caseButton, editor.bar.wholeWordButton, editor.bar.regularExpressionButton,
            editor.bar.previousButton, editor.bar.nextButton, editor.bar.replaceRowButton
        ] {
            XCTAssertFalse(button.accessibilityLabel()?.isEmpty ?? true)
        }
    }
}
