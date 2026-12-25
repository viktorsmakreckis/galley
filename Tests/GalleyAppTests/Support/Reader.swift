import AppKit
import QuartzCore
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// Opens a real file in the real window, turns the scroll wheel, and answers one question: which lines are on screen,
/// and where. It never asks for layout, because that would repair the screen it is looking at.
@MainActor
final class Reader {
    /// A line of the file, and where it stands below the top edge of the page.
    struct Line: Equatable {
        let number: Int
        let top: CGFloat
        let bottom: CGFloat
    }

    let controller: MainWindowController
    let window: NSWindow
    var editor: GalleyEditorController { controller.editorController }
    var textView: GalleyTextView { editor.textView }
    var pageHeight: CGFloat { clipView.bounds.height }
    /// A whole point on the screen of a CI machine, and half of one on a Retina screen.
    var pixel: CGFloat { 1 / window.backingScaleFactor }
    /// How far a line can move without the app. On macOS 26, AppKit puts the page on a whole pixel when the text gets taller.
    var rounding: CGFloat { max(0.5, pixel) + 0.01 }
    private var clipView: NSClipView { editor.scrollView.contentView }

    convenience init(_ file: URL, mode: EditorChromeMode, size: NSSize = NSSize(width: 1_280, height: 800)) throws {
        let session = FileManager.default.temporaryDirectory.appendingPathComponent("galley-reader-\(UUID().uuidString).json")
        try self.init(session: session, mode: mode, size: size) { controller in
            try controller.openStandaloneFile(at: file, chromeMode: mode)
        }
    }

    init(
        session: URL,
        mode: EditorChromeMode = .technicalIDE,
        size: NSSize = NSSize(width: 1_280, height: 800),
        open: (MainWindowController) throws -> Void
    ) throws {
        TestApplication.start()
        controller = MainWindowController(
            contentRect: NSRect(origin: .zero, size: size),
            initialMode: mode,
            autoWatchFiles: false,
            sessionStore: SessionStore(fileURL: session)
        )
        window = controller.window!
        window.orderBack(nil)
        // AppKit makes a new window fit the screen, and the screen of a CI machine is 1024 pt wide.
        window.setContentSize(size)
        try open(controller)
        window.layoutIfNeeded()
        finishEvent()
    }

    func close() {
        controller.shutdownWorkspaces()
        controller.close()
    }

    /// Turns the wheel so that the text moves up by `points`, or down when they are negative.
    func turnWheel(by points: Int) {
        let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: Int32(-points),
            wheel2: 0,
            wheel3: 0
        )!
        textView.scrollWheel(with: NSEvent(cgEvent: event)!)
        finishEvent()
    }

    /// As if the scroller was let go at this part of the way.
    func jump(to part: CGFloat) {
        clipView.scroll(to: NSPoint(x: 0, y: (textView.frame.height - pageHeight) * part))
        editor.scrollView.reflectScrolledClipView(clipView)
        finishEvent()
        finishEvent()
    }

    /// NSTextView follows the mouse until it is let go, so the mouse up waits in the queue first.
    func click(_ line: Line) {
        let place = clipView.convert(NSPoint(x: clipView.bounds.midX, y: clipView.bounds.minY + (line.top + line.bottom) / 2), to: nil)
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type,
                location: place,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )!
        }
        NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
        textView.mouseDown(with: mouse(.leftMouseDown))
        finishEvent()
    }

    func type(_ character: String) {
        textView.insertText(character, replacementRange: NSRange(location: NSNotFound, length: 0))
        finishEvent()
    }

    func undo() {
        textView.undoManager!.undo()
        finishEvent()
    }

    func finishEvent() {
        RunLoop.current.run(until: Date())
        window.displayIfNeeded()
        CATransaction.flush()
    }

    /// The outline of a text over 64 KB follows a moment later.
    func finishOutline() {
        let deadline = Date(timeIntervalSinceNow: 5)
        while controller.pendingMetadataWorkItem != nil, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        finishEvent()
    }

    var lineCount: Int {
        let text = textView.galleyTextStorage.string
        return text.components(separatedBy: "\n").count - (text.hasSuffix("\n") ? 1 : 0)
    }

    var lines: [Line] {
        guard let viewport = textView.galleyTextLayoutManager.textViewportLayoutController.viewportRange else {
            return []
        }
        let layoutManager = textView.galleyTextLayoutManager
        let above = textView.textContainerOrigin.y - clipView.bounds.minY
        var lines: [Line] = []
        func add(_ fragment: NSTextLayoutFragment) -> Bool {
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: above)
            let isOnPage = fragment.state == .layoutAvailable && frame.maxY > 0 && frame.minY < pageHeight
            if isOnPage {
                lines.append(Line(number: lineNumber(of: fragment), top: frame.minY, bottom: frame.maxY))
            }
            return isOnPage
        }
        guard !viewport.isEmpty else {
            // After a key TextKit reports only a place, and the lines stand around it.
            layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: [.reverse], using: add)
            lines.reverse()
            layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: [], using: add)
            return lines
        }
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else {
                return false
            }
            _ = add(fragment)
            return true
        }
        return lines
    }

    /// Counts what TextKit holds now. macOS 15 keeps the objects of older layouts in memory for a while.
    var laidOutLineCount: Int {
        let layoutManager = textView.galleyTextLayoutManager
        var count = 0
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: []) { fragment in
            count += fragment.state == .layoutAvailable ? 1 : 0
            return true
        }
        return count
    }

    /// What each finished line of the whole document looks like, as pixels, also far from the screen.
    var pictures: [Int: Data] {
        let layoutManager = textView.galleyTextLayoutManager
        var pictures: [Int: Data] = [:]
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: []) { fragment in
            if fragment.state == .layoutAvailable {
                pictures[lineNumber(of: fragment)] = picture(of: fragment)
            }
            return true
        }
        return pictures
    }

    private func picture(of fragment: NSTextLayoutFragment) -> Data {
        let gutter: CGFloat = 80
        let size = NSSize(width: 1_000, height: max(1, fragment.layoutFragmentFrame.height.rounded(.up)))
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width),
            pixelsHigh: Int(size.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.translateBy(x: gutter, y: size.height)
        context.cgContext.scaleBy(x: 1, y: -1)
        fragment.draw(at: CGPoint(x: fragment.layoutFragmentFrame.minX, y: 0), in: context.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        var picture = Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        withUnsafeBytes(of: fragment.layoutFragmentFrame.height) { picture.append(contentsOf: $0) }
        return picture
    }

    private func lineNumber(of fragment: NSTextLayoutFragment) -> Int {
        let storage = textView.galleyContentStorage
        let offset = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
        let line = UTF16CodeUnitOffset(exact: offset).flatMap { editor.documentState.engine.bridge.lineIndex(for: $0) }
        return line!.rawValue + 1
    }
}

extension GalleyEditorController {
    /// Where a line stands below the top edge of the page. The scroll position alone does not show when text moves.
    func heightOnScreen(ofLineAt offset: Int) throws -> CGFloat {
        let storage = textView.galleyContentStorage
        let location = try XCTUnwrap(storage.location(storage.documentRange.location, offsetBy: offset))
        let fragment = try XCTUnwrap(textView.galleyTextLayoutManager.textLayoutFragment(for: location))
        return fragment.layoutFragmentFrame.minY - scrollView.contentView.bounds.minY
    }
}
