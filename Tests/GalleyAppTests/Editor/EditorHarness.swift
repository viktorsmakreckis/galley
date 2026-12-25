import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

final class KeyWindow: NSWindow {
    var isKey = true
    /// The text view needs its controller for as long as it is in the window.
    var editorController: GalleyEditorController?
    override var isKeyWindow: Bool { isKey }
    override var canBecomeKey: Bool { true }
    /// AppKit asks this before it paints a selection in the color of a window with the focus. A test process is never
    /// active, so the answer would always be no.
    @objc func hasKeyAppearance() -> Bool { isKey }

    override func close() {
        editorController?.stopWatching()
        super.close()
        contentView = nil
        editorController = nil
    }
}

extension XCTestCase {
    /// The editor's window closes when the test ends. A test that opens many calls `window.close()` after each.
    @MainActor
    func openEditor(_ text: String, width: CGFloat = 1_000) -> EditorHarness {
        let editor = EditorHarness(text, width: width)
        addTeardownBlock { @MainActor [window = editor.window] in window.close() }
        return editor
    }
}

extension GalleyTextView {
    /// Shows a suggestion the way macOS does while somebody types.
    func predict(_ text: String) {
        setMarkedText(
            NSAttributedString(string: text, attributes: [NSAttributedString.Key("NSTextCompletion"): true]),
            selectedRange: NSRange(location: 0, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }
}

/// An editor in a window that counts as key, driven the way AppKit drives it.
@MainActor
final class EditorHarness {
    let window: KeyWindow
    let controller: GalleyEditorController
    var followed: [ResolvedLinkTarget] = []
    var textView: GalleyTextView { controller.textView }
    var text: String { textView.galleyTextStorage.string }
    var scrollY: CGFloat { controller.scrollView.contentView.bounds.origin.y }
    /// Stands still unless a test moves it, so a slow machine never looks like a pause in typing.
    var typingTime = ContinuousClock.now

    init(_ text: String, width: CGFloat = 1_000) {
        TestApplication.start()
        window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 700),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        controller = GalleyEditorController(frame: window.contentLayoutRect, chromeMode: .technicalIDE)
        window.editorController = controller
        window.contentView = controller.scrollView
        window.orderBack(nil)
        window.makeFirstResponder(controller.textView)
        controller.loadDocument(text: text, stabilize: true)
        textView.onFollowLink = { [unowned self] in followed.append($0.target) }
        textView.typingClock = { [unowned self] in typingTime }
        layout()
    }

    func layout() {
        window.layoutIfNeeded()
        controller.layoutVisibleViewport()
        window.displayIfNeeded()
    }

    /// Fails the test and gives the start of the text when the needle is missing. A trap would end the whole run.
    func range(_ needle: String, file: StaticString = #filePath, line: UInt = #line) -> NSRange {
        let range = (text as NSString).range(of: needle)
        guard range.location != NSNotFound else {
            XCTFail("'\(needle)' is not in the text", file: file, line: line)
            return NSRange(location: 0, length: 0)
        }
        return range
    }

    func frame(at offset: Int) -> CGRect {
        controller.selectionFrames(for: NSRange(location: offset, length: 1)).first ?? .null
    }

    var caretX: CGFloat {
        let caret = NSRange(location: textView.selectedRange().location, length: 0)
        let onScreen = textView.firstRect(forCharacterRange: caret, actualRange: nil)
        return textView.convert(window.convertFromScreen(onScreen), from: nil).minX
    }

    func center(of needle: String) -> NSPoint {
        let range = range(needle)
        let frame = frame(at: range.location + range.length / 2)
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    func fragment(of needle: String) -> GalleyLayoutFragment {
        let storage = textView.galleyContentStorage
        let location = storage.location(storage.documentRange.location, offsetBy: range(needle).location)!
        return textView.galleyTextLayoutManager.textLayoutFragment(for: location) as! GalleyLayoutFragment
    }

    func tableTextPoint(onRowOf needle: String, target: String) -> NSPoint? {
        let y = fragment(of: needle).layoutFragmentFrame.midY + textView.textContainerOrigin.y
        return stride(from: CGFloat(0), to: textView.bounds.width, by: 2)
            .map { NSPoint(x: $0, y: y) }
            .first { textView.link(atViewPoint: $0)?.target == .relativeFile(path: target, anchor: nil) }
    }

    func checkboxCenter(onLineOf needle: String) -> NSPoint? {
        fragment(of: needle).taskCheckboxContainerHitRect().map {
            NSPoint(x: $0.midX + textView.textContainerOrigin.x, y: $0.midY + textView.textContainerOrigin.y)
        }
    }

    func event(_ type: NSEvent.EventType, at viewPoint: NSPoint, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: textView.convert(viewPoint, to: nil),
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    /// Sent to the view under the pointer, because `NSWindow.sendEvent` drops plain clicks while the test
    /// process is inactive. The mouse up waits in the queue first, because NSTextView tracks a plain click
    /// until it sees one.
    func click(
        _ point: NSPoint,
        _ modifiers: NSEvent.ModifierFlags = [],
        releaseAt release: NSPoint? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let down = event(.leftMouseDown, at: point, modifiers)
        guard let view = window.contentView?.superview?.hitTest(down.locationInWindow) else {
            XCTFail("no view at \(point)", file: file, line: line)
            return
        }
        let up = event(.leftMouseUp, at: release ?? point, modifiers)
        guard Self.waitUntilQueueKeepsPlace(of: up) else {
            XCTFail("the mouse up does not come out of the queue where it went in", file: file, line: line)
            return
        }
        NSApp.postEvent(up, atStart: true)
        view.mouseDown(with: down)
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) {
            view.mouseUp(with: up)
        }
        layout()
    }

    /// Until the window server has a new window, some milliseconds after `orderBack`, macOS 26 hands an event back from
    /// the queue as if that window were in the top left corner of the screen. The mouse up would then land somewhere
    /// else than the mouse down. Nobody can click a window that early.
    static func waitUntilQueueKeepsPlace(of event: NSEvent) -> Bool {
        let deadline = Date(timeIntervalSinceNow: 5)
        while Date() < deadline {
            NSApp.postEvent(event, atStart: true)
            let queued = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true)
            if let place = queued?.locationInWindow,
               abs(place.x - event.locationInWindow.x) < 0.01,
               abs(place.y - event.locationInWindow.y) < 0.01
            {
                return true
            }
            usleep(1_000)
        }
        return false
    }

    func pressCommand(_ isDown: Bool) {
        textView.flagsChanged(
            with: NSEvent.keyEvent(
                with: .flagsChanged,
                location: .zero,
                modifierFlags: isDown ? .command : [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: 55
            )!
        )
    }

    /// Ends the event's undo group, which AppKit does between two real events.
    func finishEvent() {
        RunLoop.current.run(until: Date())
    }

    func type(_ text: String) {
        textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        finishEvent()
        layout()
    }

    func undo() {
        textView.undoManager!.undo()
        finishEvent()
        layout()
    }

    func redo() {
        textView.undoManager!.redo()
        finishEvent()
        layout()
    }

    enum Key {
        case enter
        case shiftEnter
        case controlEnter
        case tab
        case backtab
        case escape
    }

    func press(_ key: Key) {
        press(key, isRepeat: false)
    }

    /// Sends a real key press through the window, so it reaches the focused view by way of its input context.
    /// It goes through the queue first, because that is what sets `NSApp.currentEvent`.
    func press(_ key: Key, isRepeat: Bool) {
        let (characters, keyCode): (String, UInt16) = switch key {
        case .enter, .shiftEnter, .controlEnter: ("\r", 36)
        case .tab: ("\t", 48)
        case .backtab: ("\u{19}", 48)
        case .escape: ("\u{1B}", 53)
        }
        let modifiers: NSEvent.ModifierFlags = switch key {
        case .backtab, .shiftEnter: .shift
        case .controlEnter: .control
        case .enter, .tab, .escape: []
        }
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isRepeat,
            keyCode: keyCode
        )!
        NSApp.postEvent(event, atStart: true)
        window.sendEvent(NSApp.nextEvent(matching: .keyDown, until: nil, inMode: .default, dequeue: true)!)
        finishEvent()
        layout()
    }

    func run(_ command: CommandId) {
        textView.doCommand(by: Selector(CommandRegistry.default.descriptor(for: command).selectorName))
        finishEvent()
        layout()
    }

    func select(_ range: NSRange) {
        controller.setSelection(range)
        finishEvent()
        layout()
    }

    func compose(_ text: String) {
        textView.setMarkedText(
            text,
            selectedRange: NSRange(location: text.utf16.count, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
    }

    /// The text with the caret drawn as `¦`, or the selection drawn as `‹›`.
    var marked: String {
        get {
            let marked = NSMutableString(string: text)
            let selection = textView.selectedRange()
            if selection.length == 0 {
                marked.insert("¦", at: selection.location)
            } else {
                marked.insert("›", at: NSMaxRange(selection))
                marked.insert("‹", at: selection.location)
            }
            return marked as String
        }
        set {
            let (text, selection) = Self.parse(newValue)
            controller.loadDocument(text: text, stabilize: true)
            select(selection)
        }
    }

    private static func parse(_ marked: String) -> (text: String, selection: NSRange) {
        let text = NSMutableString(string: marked)
        func remove(_ mark: String) -> Int? {
            let range = text.range(of: mark)
            guard range.location != NSNotFound else {
                return nil
            }
            text.deleteCharacters(in: range)
            return range.location
        }
        if let caret = remove("¦") {
            return (text as String, NSRange(location: caret, length: 0))
        }
        let start = remove("‹")!
        let end = remove("›")!
        return (text as String, NSRange(location: start, length: end - start))
    }
}
