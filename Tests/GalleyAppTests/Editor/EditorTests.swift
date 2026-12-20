import AppKit
import Foundation
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class EditorTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @MainActor
    private struct HostedEditor {
        let window: NSWindow
        let controller: GalleyEditorController

        init(
            size: NSSize = NSSize(width: 1080, height: 720),
            chromeMode: EditorChromeMode = .monospaceWriter
        ) {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            let controller = GalleyEditorController(
                frame: window.contentLayoutRect,
                chromeMode: chromeMode
            )
            window.contentView = controller.scrollView
            window.makeFirstResponder(controller.textView)
            window.layoutIfNeeded()
            self.window = window
            self.controller = controller
        }

        func refreshLayout() {
            window.layoutIfNeeded()
            controller.layoutVisibleViewport()
            window.displayIfNeeded()
        }

        func tearDown() {
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
    }

    private func loadCorpusMarkdown(_ filename: String) throws -> String {
        let url = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            XCTFail("Missing \(url.path); run python3 scripts/generate-corpus.py")
            throw NSError(domain: "EditorTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing corpus file \(filename)"])
        }
        let data = try Data(contentsOf: url)
        return FileCodec.decode(data).text
    }

    private func nsRange(of needle: String, in haystack: String, file: StaticString = #filePath, line: UInt = #line) throws -> NSRange {
        let range = (haystack as NSString).range(of: needle)
        XCTAssertNotEqual(range.location, NSNotFound, "Expected to find '\(needle)'", file: file, line: line)
        return range
    }

    private func assertZeroTextKit1Fallbacks(
        _ controller: GalleyEditorController,
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let textView = controller.textView
        let diagnostics = controller.diagnosticsSnapshot()
        XCTAssertTrue(
            textView.textLayoutManager === textView.galleyTextLayoutManager,
            "\(context): expected strict TextKit 2 layout manager",
            file: file,
            line: line
        )
        XCTAssertTrue(
            textView.textContentStorage === textView.galleyContentStorage,
            "\(context): expected strict TextKit 2 content storage",
            file: file,
            line: line
        )
        XCTAssertEqual(textView.willSwitchToNSLayoutManagerCount, 0, "\(context): unexpected TK1 fallback", file: file, line: line)
        XCTAssertEqual(textView.unsupportedAttributeAddedCount, 0, "\(context): unexpected unsupported attribute", file: file, line: line)
        XCTAssertEqual(diagnostics.willSwitchToNSLayoutManagerCount, 0, "\(context): diagnostics TK1 fallback", file: file, line: line)
        XCTAssertEqual(diagnostics.unsupportedAttributeAddedCount, 0, "\(context): diagnostics unsupported attribute", file: file, line: line)
        var nonEmptyRenderingAttrs: [String] = []
        if !textView.hasEmptyRenderingAttributes() {
            textView.galleyTextLayoutManager.enumerateRenderingAttributes(
                from: textView.galleyContentStorage.documentRange.location,
                reverse: false
            ) { _, attrs, range in
                if !attrs.isEmpty {
                    let s = textView.galleyContentStorage.offset(from: textView.galleyContentStorage.documentRange.location, to: range.location)
                    let e = textView.galleyContentStorage.offset(from: textView.galleyContentStorage.documentRange.location, to: range.endLocation)
                    nonEmptyRenderingAttrs.append("[\(s)..<\(e)]: \(attrs)")
                }
                return true
            }
        }
        XCTAssertTrue(
            textView.hasEmptyRenderingAttributes(),
            "\(context): rendering attributes must stay empty, found: \(nonEmptyRenderingAttrs)",
            file: file,
            line: line
        )
    }

    private func layoutFragment(
        atUTF16Offset offset: Int,
        in controller: GalleyEditorController
    ) -> GalleyLayoutFragment? {
        let contentStorage = controller.textView.galleyContentStorage
        let layoutManager = controller.textView.galleyTextLayoutManager
        let docStart = contentStorage.documentRange.location
        guard let location = contentStorage.location(docStart, offsetBy: offset) else {
            return nil
        }
        let endLocation = contentStorage.location(location, offsetBy: 1) ?? contentStorage.documentRange.endLocation
        if let textRange = NSTextRange(location: location, end: endLocation) {
            layoutManager.ensureLayout(for: textRange)
        }
        return layoutManager.textLayoutFragment(for: location) as? GalleyLayoutFragment
    }

    private func concealedRanges(in controller: GalleyEditorController) -> [NSRange] {
        controller.documentState.currentPlan.concealedSpans.map(\.range.nsRange)
    }

    private func isStrictlyInsideAnyRange(_ offset: Int, ranges: [NSRange]) -> Bool {
        for range in ranges {
            if offset > range.location && offset < NSMaxRange(range) {
                return true
            }
        }
        return false
    }

    func testStrictTextKit2StackAndZeroFallbackGuards() throws {
        let hosted = HostedEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let textView = controller.textView
        let source = try loadCorpusMarkdown("showcase_sample.md")

        controller.loadDocument(text: source, stabilize: true)
        hosted.refreshLayout()
        assertZeroTextKit1Fallbacks(controller, context: "after load")

        let boldRange = try nsRange(of: "formatted span", in: source)
        let codeRange = try nsRange(of: "NSTextLayoutManager", in: source)
        let linkRange = try nsRange(of: "TextKit 2 architecture notes", in: source)

        for target in [boldRange, codeRange, linkRange] {
            controller.setSelection(NSRange(location: target.location + 2, length: 0))
            hosted.refreshLayout()
            assertZeroTextKit1Fallbacks(controller, context: "after reveal")

            controller.setSelection(NSRange(location: 0, length: 0))
            hosted.refreshLayout()
            assertZeroTextKit1Fallbacks(controller, context: "after collapse")
        }

        controller.setChromeMode(.technicalIDE)
        hosted.refreshLayout()
        assertZeroTextKit1Fallbacks(controller, context: "after switch to technicalIDE")

        controller.setChromeMode(.monospaceWriter)
        hosted.refreshLayout()
        assertZeroTextKit1Fallbacks(controller, context: "after switch to monospaceWriter")

        let insertAt = try nsRange(of: "Galley keeps", in: source).location
        controller.setSelection(NSRange(location: insertAt, length: 0))
        textView.insertText("**Edited** ", replacementRange: NSRange(location: insertAt, length: 0))
        hosted.refreshLayout()
        assertZeroTextKit1Fallbacks(controller, context: "after insertText")

        let undoManager = try XCTUnwrap(textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        hosted.refreshLayout()
        assertZeroTextKit1Fallbacks(controller, context: "after undo")

        XCTAssertTrue(undoManager.canRedo)
        undoManager.redo()
        hosted.refreshLayout()
        assertZeroTextKit1Fallbacks(controller, context: "after redo")
    }

    func testDisabledAutomaticSubstitutions() throws {
        let hosted = HostedEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let textView = hosted.controller.textView
        XCTAssertFalse(textView.isAutomaticQuoteSubstitutionEnabled)
        XCTAssertFalse(textView.isAutomaticDashSubstitutionEnabled)
        XCTAssertFalse(textView.isAutomaticTextReplacementEnabled)
        XCTAssertFalse(textView.isAutomaticSpellingCorrectionEnabled)
        XCTAssertFalse(textView.isContinuousSpellCheckingEnabled)
        XCTAssertFalse(textView.isGrammarCheckingEnabled)
        XCTAssertFalse(textView.isAutomaticLinkDetectionEnabled)
        XCTAssertFalse(textView.isAutomaticDataDetectionEnabled)
        XCTAssertFalse(textView.isAutomaticTextCompletionEnabled)
        XCTAssertFalse(textView.smartInsertDeleteEnabled)
        XCTAssertEqual(textView.enabledTextCheckingTypes, 0)
        XCTAssertFalse(textView.isRichText)

        hosted.controller.loadDocument(text: "", stabilize: true)
        hosted.refreshLayout()
        let literal = "\"quotes\" 'single' -- --- ..."
        textView.insertText(literal, replacementRange: NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        XCTAssertEqual(textView.galleyTextStorage.string, literal)
    }

    func testSameLengthBackingConcealmentCollapseAndActiveReveal() throws {
        let hosted = HostedEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let source = try loadCorpusMarkdown("showcase_sample.md")
        let expectedUTF8 = Array(source.utf8)

        controller.loadDocument(text: source, stabilize: true)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()

        XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)

        let baselinePlan = controller.documentState.currentPlan
        let nsSource = source as NSString
        var checkedTokens: Set<String> = []
        for span in baselinePlan.concealedSpans where span.range.length <= 2 {
            let token = nsSource.substring(with: span.range.nsRange)
            let width = controller.concealedWidth(for: span.range.nsRange)
            XCTAssertLessThanOrEqual(
                width,
                0.05,
                "Expected concealed short delimiter '\(token)' width <= 0.05pt, got \(width)"
            )
            checkedTokens.insert(token)
        }
        XCTAssertTrue(checkedTokens.contains("**"))
        XCTAssertTrue(checkedTokens.contains("*"))
        XCTAssertTrue(checkedTokens.contains("`"))
        XCTAssertTrue(checkedTokens.contains("["))

        let boldFull = try nsRange(of: "**formatted span**", in: source)
        let boldOpen = NSRange(location: boldFull.location, length: 2)
        let boldClose = NSRange(location: NSMaxRange(boldFull) - 2, length: 2)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: boldOpen), 0.05)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: boldClose), 0.05)

        controller.setSelection(NSRange(location: boldFull.location + 5, length: 0))
        hosted.refreshLayout()
        XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)
        XCTAssertGreaterThan(controller.concealedWidth(for: boldOpen), 4.0)
        XCTAssertGreaterThan(controller.concealedWidth(for: boldClose), 4.0)
        XCTAssertTrue(controller.documentState.currentPlan.revealedDelimiterSpans.contains { $0.range.nsRange == boldOpen })
        XCTAssertTrue(controller.documentState.currentPlan.revealedDelimiterSpans.contains { $0.range.nsRange == boldClose })

        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: boldOpen), 0.05)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: boldClose), 0.05)

        let codeFull = try nsRange(of: "`NSTextLayoutManager`", in: source)
        let codeOpen = NSRange(location: codeFull.location, length: 1)
        let codeClose = NSRange(location: NSMaxRange(codeFull) - 1, length: 1)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: codeOpen), 0.05)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: codeClose), 0.05)

        controller.setSelection(NSRange(location: codeFull.location + 6, length: 0))
        hosted.refreshLayout()
        XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)
        XCTAssertGreaterThan(controller.concealedWidth(for: codeOpen), 1.0)
        XCTAssertGreaterThan(controller.concealedWidth(for: codeClose), 1.0)

        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: codeOpen), 0.05)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: codeClose), 0.05)

        let linkFull = try nsRange(
            of: "[TextKit 2 architecture notes](https://developer.apple.com/documentation/appkit/textkit)",
            in: source
        )
        let linkOpen = NSRange(location: linkFull.location, length: 1)
        let linkClose = try nsRange(
            of: "](https://developer.apple.com/documentation/appkit/textkit)",
            in: source
        )
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: linkOpen), 0.05)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: linkClose), 0.01 * CGFloat(linkClose.length))

        controller.setSelection(NSRange(location: linkFull.location + 8, length: 0))
        hosted.refreshLayout()
        XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)
        XCTAssertGreaterThan(controller.concealedWidth(for: linkOpen), 1.0)
        XCTAssertGreaterThan(controller.concealedWidth(for: linkClose), 4.0)

        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: linkOpen), 0.05)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: linkClose), 0.01 * CGFloat(linkClose.length))

        controller.setChromeMode(.technicalIDE)
        hosted.refreshLayout()
        XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: boldOpen), 0.05)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: codeOpen), 0.05)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: linkOpen), 0.05)
    }

    func testHangingLeftMarginMarkersWithoutShiftingProse() throws {
        let hosted = HostedEditor(chromeMode: .technicalIDE)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let source = try loadCorpusMarkdown("showcase_sample.md")
        controller.loadDocument(text: source, stabilize: true)
        hosted.refreshLayout()

        let h1Line = try nsRange(of: "# Galley Live Preview", in: source)
        let h2Line = try nsRange(of: "## Typography & Inline Syntax", in: source)
        let h3Line = try nsRange(of: "### Code, Lists, and Unicode", in: source)
        let quoteLine = try nsRange(of: "> A native macOS editor", in: source)
        let bodyLine1 = try nsRange(of: "Galley keeps", in: source)
        let bodyLine2 = try nsRange(of: "When the caret moves", in: source)
        let h1Prose = try nsRange(of: "Galley Live Preview", in: source)
        let h2Prose = try nsRange(of: "Typography & Inline Syntax", in: source)
        let h3Prose = try nsRange(of: "Code, Lists, and Unicode", in: source)
        let fenceOpen = try nsRange(of: "```swift", in: source)
        let fenceContent = try nsRange(of: "func concealRange", in: source)
        let fenceClose = (source as NSString).range(of: "```", options: .backwards)
        XCTAssertNotEqual(fenceClose.location, NSNotFound)

        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            controller.setChromeMode(mode)
            hosted.refreshLayout()

            let h1Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: h1Line.location, in: controller))
            let h2Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: h2Line.location, in: controller))
            let h3Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: h3Line.location, in: controller))
            let quoteFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: quoteLine.location, in: controller))

            XCTAssertEqual(h1Frag.decoration.hangingMarker?.kind, .heading(level: 1))
            XCTAssertEqual(h1Frag.decoration.hangingMarker?.displayText, "#")
            XCTAssertEqual(h2Frag.decoration.hangingMarker?.kind, .heading(level: 2))
            XCTAssertEqual(h2Frag.decoration.hangingMarker?.displayText, "##")
            XCTAssertEqual(h3Frag.decoration.hangingMarker?.kind, .heading(level: 3))
            XCTAssertEqual(h3Frag.decoration.hangingMarker?.displayText, "###")
            XCTAssertEqual(quoteFrag.decoration.hangingMarker?.kind, .blockquote(depth: 1))
            XCTAssertEqual(quoteFrag.decoration.hangingMarker?.displayText, ">")
            XCTAssertEqual(quoteFrag.decoration.blockquoteDepth, 1)

            let bodyX1 = try XCTUnwrap(controller.selectionFrames(for: NSRange(location: bodyLine1.location, length: 1)).first).minX
            let bodyX2 = try XCTUnwrap(controller.selectionFrames(for: NSRange(location: bodyLine2.location, length: 1)).first).minX
            XCTAssertLessThanOrEqual(abs(bodyX1 - bodyX2), 0.1)

            for headingRange in [h1Prose, h2Prose, h3Prose] {
                let headingX = try XCTUnwrap(
                    controller.selectionFrames(for: NSRange(location: headingRange.location, length: 1)).first
                ).minX
                XCTAssertLessThanOrEqual(
                    abs(headingX - bodyX1),
                    0.1,
                    "mode=\(mode): heading prose shifted horizontally (\(headingX) vs body \(bodyX1))"
                )
            }

            let openFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: fenceOpen.location, in: controller))
            let contentFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: fenceContent.location, in: controller))
            let lastContentOffset = try nsRange(of: "}\n```", in: source).location
            let lastContentFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: lastContentOffset, in: controller))
            let closeFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: fenceClose.location, in: controller))
            let theme = GalleyEditorTheme.theme(for: mode)

            switch mode {
            case .technicalIDE:
                XCTAssertNil(openFrag.decoration.hangingMarker)
                XCTAssertNil(closeFrag.decoration.hangingMarker)
                if case .styledCard(let pos, let lang) = openFrag.decoration.fencedCodeChrome {
                    XCTAssertEqual(pos, .first)
                    XCTAssertEqual(lang, "swift")
                } else {
                    XCTFail("Expected .styledCard on opening fence in technicalIDE")
                }
                if case .styledCard(let pos, _) = contentFrag.decoration.fencedCodeChrome {
                    XCTAssertEqual(pos, .middle)
                } else {
                    XCTFail("Expected .styledCard on content line in technicalIDE")
                }
                if case .styledCard(let pos, _) = closeFrag.decoration.fencedCodeChrome {
                    XCTAssertEqual(pos, .last)
                } else {
                    XCTFail("Expected .styledCard on closing fence in technicalIDE")
                }
                XCTAssertEqual(openFrag.topMargin, theme.fencedCodeVerticalPadding)
                XCTAssertEqual(openFrag.bottomMargin, 0)
                XCTAssertEqual(contentFrag.topMargin, 0)
                XCTAssertEqual(contentFrag.bottomMargin, 0)
                XCTAssertEqual(closeFrag.topMargin, 0)
                XCTAssertEqual(closeFrag.bottomMargin, theme.fencedCodeVerticalPadding)

            case .monospaceWriter:
                XCTAssertEqual(openFrag.decoration.hangingMarker?.kind, .fencedCodeOpening(infoString: "swift"))
                XCTAssertEqual(openFrag.decoration.hangingMarker?.displayText, "```swift")
                XCTAssertEqual(closeFrag.decoration.hangingMarker?.kind, .fencedCodeClosing)
                XCTAssertEqual(closeFrag.decoration.hangingMarker?.displayText, "```")
                XCTAssertNil(openFrag.decoration.fencedCodeChrome)
                XCTAssertNil(closeFrag.decoration.fencedCodeChrome)
                if case .hangingContent(let pos, let lang) = contentFrag.decoration.fencedCodeChrome {
                    XCTAssertEqual(pos, .first)
                    XCTAssertEqual(lang, "swift")
                } else {
                    XCTFail("Expected .hangingContent(.first) on first code line in monospaceWriter")
                }
                if case .hangingContent(let pos, _) = lastContentFrag.decoration.fencedCodeChrome {
                    XCTAssertEqual(pos, .last)
                } else {
                    XCTFail("Expected .hangingContent(.last) on closing code line in monospaceWriter")
                }
                XCTAssertEqual(contentFrag.topMargin, theme.fencedCodeVerticalPadding)
                XCTAssertEqual(contentFrag.bottomMargin, 0)
                XCTAssertEqual(lastContentFrag.topMargin, 0)
                XCTAssertEqual(lastContentFrag.bottomMargin, theme.fencedCodeVerticalPadding)
                let codeX = try XCTUnwrap(
                    controller.selectionFrames(for: NSRange(location: fenceContent.location, length: 1)).first
                ).minX
                XCTAssertEqual(codeX - bodyX1, theme.fencedCodeHorizontalInset, accuracy: 0.5)
            }
        }
    }

    func testSymmetricArrowSteppingInAtomicNavigatorAndTextView() throws {
        let hosted = HostedEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let textView = controller.textView
        let navigator = controller.atomicNavigator

        let inlineSamples = [
            "ab **bold** cd",
            "a *italic* b",
            "x ~~del~~ y",
            "a `code` b",
            "see [link](https://example.com) now",
            "x ***both*** y",
        ]

        for sample in inlineSamples {
            controller.loadDocument(text: sample, stabilize: false)
            controller.setSelection(NSRange(location: 0, length: 0))
            hosted.refreshLayout()

            let total = (sample as NSString).length
            let hidden = concealedRanges(in: controller)

            var atomicForward = [0]
            var cursor = 0
            while cursor < total {
                let next = navigator.resolveDestination(
                    from: NSRange(location: cursor, length: 0),
                    direction: .forward,
                    extending: false,
                    in: textView.galleyTextLayoutManager,
                    documentState: controller.documentState
                )
                XCTAssertEqual(next.length, 0)
                XCTAssertGreaterThan(next.location, cursor, "Atomic forward stalled at \(cursor) in '\(sample)'")
                XCTAssertFalse(
                    isStrictlyInsideAnyRange(next.location, ranges: hidden),
                    "Atomic forward landed inside concealed delimiter at \(next.location) in '\(sample)'"
                )
                cursor = next.location
                atomicForward.append(cursor)
            }

            var atomicBackward = [total]
            cursor = total
            while cursor > 0 {
                let prev = navigator.resolveDestination(
                    from: NSRange(location: cursor, length: 0),
                    direction: .backward,
                    extending: false,
                    in: textView.galleyTextLayoutManager,
                    documentState: controller.documentState
                )
                XCTAssertEqual(prev.length, 0)
                XCTAssertLessThan(prev.location, cursor, "Atomic backward stalled at \(cursor) in '\(sample)'")
                XCTAssertFalse(
                    isStrictlyInsideAnyRange(prev.location, ranges: hidden),
                    "Atomic backward landed inside concealed delimiter at \(prev.location) in '\(sample)'"
                )
                cursor = prev.location
                atomicBackward.append(cursor)
            }

            XCTAssertEqual(
                atomicForward,
                atomicBackward.reversed(),
                "Atomic navigator stepping asymmetric on '\(sample)'"
            )

            controller.setSelection(NSRange(location: 0, length: 0))
            hosted.refreshLayout()
            var liveForward = [0]
            while textView.selectedRange().location < total {
                let before = textView.selectedRange().location
                textView.moveRight(nil)
                let after = textView.selectedRange().location
                XCTAssertEqual(textView.selectedRange().length, 0)
                XCTAssertGreaterThan(after, before, "moveRight stalled at \(before) in '\(sample)'")
                liveForward.append(after)
            }

            var liveBackward = [total]
            while textView.selectedRange().location > 0 {
                let before = textView.selectedRange().location
                textView.moveLeft(nil)
                let after = textView.selectedRange().location
                XCTAssertEqual(textView.selectedRange().length, 0)
                XCTAssertLessThan(after, before, "moveLeft stalled at \(before) in '\(sample)'")
                liveBackward.append(after)
            }

            XCTAssertEqual(
                liveForward,
                liveBackward.reversed(),
                "Live moveRight/moveLeft asymmetric on '\(sample)'"
            )
        }

        let hangingDoc = "# Heading\n\n> Quote"
        controller.loadDocument(text: hangingDoc, stabilize: false)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()

        let headingH = try nsRange(of: "Heading", in: hangingDoc).location
        let quoteStart = try nsRange(of: "> Quote", in: hangingDoc).location
        let quoteQ = try nsRange(of: "Quote", in: hangingDoc).location

        textView.moveRight(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: headingH, length: 0))
        textView.moveLeft(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 0))

        controller.setSelection(NSRange(location: quoteStart, length: 0))
        textView.moveRight(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: quoteQ, length: 0))
        textView.moveLeft(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: quoteStart, length: 0))

        let hangingTotal = (hangingDoc as NSString).length
        controller.setSelection(NSRange(location: 0, length: 0))
        var hangingForward = [0]
        while textView.selectedRange().location < hangingTotal {
            let before = textView.selectedRange().location
            textView.moveRight(nil)
            XCTAssertGreaterThan(textView.selectedRange().location, before)
            hangingForward.append(textView.selectedRange().location)
        }
        var hangingBackward = [hangingTotal]
        while textView.selectedRange().location > 0 {
            let before = textView.selectedRange().location
            textView.moveLeft(nil)
            XCTAssertLessThan(textView.selectedRange().location, before)
            hangingBackward.append(textView.selectedRange().location)
        }
        XCTAssertEqual(hangingForward, hangingBackward.reversed())
        XCTAssertFalse(hangingForward.contains(1))
        XCTAssertFalse(hangingForward.contains(quoteStart + 1))

        let zwjDoc = "Family **👩‍👩‍👧‍👦 bold**"
        controller.loadDocument(text: zwjDoc, stabilize: false)
        hosted.refreshLayout()
        let zwjRange = try nsRange(of: "👩‍👩‍👧‍👦", in: zwjDoc)
        XCTAssertEqual(zwjRange.length, 11)

        controller.setSelection(NSRange(location: zwjRange.location, length: 0))
        textView.moveRight(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: NSMaxRange(zwjRange), length: 0))
        textView.moveLeft(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: zwjRange.location, length: 0))

        let zwjTotal = (zwjDoc as NSString).length
        controller.setSelection(NSRange(location: 0, length: 0))
        var zwjForward = [0]
        while textView.selectedRange().location < zwjTotal {
            let before = textView.selectedRange().location
            textView.moveRight(nil)
            XCTAssertGreaterThan(textView.selectedRange().location, before)
            zwjForward.append(textView.selectedRange().location)
        }
        var zwjBackward = [zwjTotal]
        while textView.selectedRange().location > 0 {
            let before = textView.selectedRange().location
            textView.moveLeft(nil)
            XCTAssertLessThan(textView.selectedRange().location, before)
            zwjBackward.append(textView.selectedRange().location)
        }
        XCTAssertEqual(zwjForward, zwjBackward.reversed())
        for stop in zwjForward {
            XCTAssertFalse(
                stop > zwjRange.location && stop < NSMaxRange(zwjRange),
                "Cursor split ZWJ cluster at offset \(stop)"
            )
        }

        controller.setSelection(NSRange(location: zwjRange.location, length: 0))
        textView.moveRightAndModifySelection(nil)
        XCTAssertEqual(textView.selectedRange(), zwjRange)
        textView.moveLeftAndModifySelection(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: zwjRange.location, length: 0))

        controller.setSelection(NSRange(location: NSMaxRange(zwjRange), length: 0))
        textView.moveLeftAndModifySelection(nil)
        XCTAssertEqual(textView.selectedRange(), zwjRange)
        textView.moveRightAndModifySelection(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: NSMaxRange(zwjRange), length: 0))

        controller.loadDocument(text: hangingDoc, stabilize: false)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        textView.moveRightAndModifySelection(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: headingH))
        textView.moveLeftAndModifySelection(nil)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 0))
    }

    func testHitTestAccuracyOnShowcaseSample() throws {
        let hosted = HostedEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let source = try loadCorpusMarkdown("showcase_sample.md")
        controller.loadDocument(text: source, stabilize: true)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()

        let targets: [(label: String, needle: String, graphemeLength: Int)] = [
            ("plain_prose", "keeps", 1),
            ("bold", "Markdown", 1),
            ("italic", "readable", 1),
            ("inline_code", "LayoutManager", 1),
            ("concealed_span", "formatted", 1),
            ("link_label", "architecture", 1),
            ("blockquote", "macOS", 1),
            ("zwj_emoji", "👩‍👩‍👧‍👦", 11),
        ]
        XCTAssertEqual(targets.count, 8)

        var matched = 0
        for target in targets {
            let matchRange = try nsRange(of: target.needle, in: source)
            let probeRange = NSRange(location: matchRange.location, length: target.graphemeLength)
            let rect = try XCTUnwrap(controller.selectionFrames(for: probeRange).first, "Missing frame for \(target.label)")
            let probePoint = NSPoint(x: rect.minX + min(2.0, rect.width * 0.25), y: rect.midY)
            let hit = controller.hitTestUTF16Offset(atViewPoint: probePoint)
            XCTAssertEqual(
                hit,
                probeRange.location,
                "Showcase hit-test mismatch for \(target.label): expected \(probeRange.location), got \(String(describing: hit))"
            )
            if hit == probeRange.location {
                matched += 1
            }
        }
        XCTAssertEqual(matched, 8)

        let cjkRange = try nsRange(of: "太字", in: source)
        let cjkRect = try XCTUnwrap(controller.selectionFrames(for: NSRange(location: cjkRange.location, length: 1)).first)
        XCTAssertEqual(
            controller.hitTestUTF16Offset(atViewPoint: NSPoint(x: cjkRect.minX + min(2.0, cjkRect.width * 0.25), y: cjkRect.midY)),
            cjkRange.location
        )

        let formattedFull = try nsRange(of: "**formatted span**", in: source)
        let formattedWord = try nsRange(of: "formatted", in: source)
        controller.setSelection(NSRange(location: formattedFull.location + 4, length: 0))
        hosted.refreshLayout()
        let revealedRect = try XCTUnwrap(controller.selectionFrames(for: NSRange(location: formattedWord.location, length: 1)).first)
        XCTAssertEqual(
            controller.hitTestUTF16Offset(atViewPoint: NSPoint(x: revealedRect.minX + min(2.0, revealedRect.width * 0.25), y: revealedRect.midY)),
            formattedWord.location
        )
        let revealedSecondStar = NSRange(location: formattedFull.location + 1, length: 1)
        let secondStarRect = try XCTUnwrap(controller.selectionFrames(for: revealedSecondStar).first)
        XCTAssertEqual(
            controller.hitTestUTF16Offset(atViewPoint: NSPoint(x: secondStarRect.minX + min(2.0, secondStarRect.width * 0.25), y: secondStarRect.midY)),
            revealedSecondStar.location
        )

        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        let hiddenSpans = concealedRanges(in: controller)
        var trappedClicks = 0
        var totalSweepProbes = 0
        var trappedDetails: [String] = []
        for span in hiddenSpans {
            guard let frame = controller.selectionFrames(for: span).first else {
                continue
            }
            for step in -4...4 {
                let x = max(0, frame.midX + CGFloat(step) * 1.5)
                totalSweepProbes += 1
                if let hit = controller.hitTestUTF16Offset(atViewPoint: NSPoint(x: x, y: frame.midY)),
                   isStrictlyInsideAnyRange(hit, ranges: hiddenSpans)
                {
                    trappedClicks += 1
                    let token = (source as NSString).substring(with: span)
                    trappedDetails.append("span=\(span)('\(token)') frame=\(frame) x=\(x) -> hit=\(hit)")
                }
            }
        }
        XCTAssertGreaterThan(totalSweepProbes, 40)
        XCTAssertEqual(trappedClicks, 0, "Trapped clicks: \(trappedDetails)")
    }

    func testHitTestAccuracyOnHostileUnicode() throws {
        let hosted = HostedEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let source = try loadCorpusMarkdown("hostile_unicode.md")
        controller.loadDocument(text: source, stabilize: true)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()

        let zwjRange = try nsRange(of: "👩‍👩‍👧‍👦", in: source)
        let boldAfterZWJ = try nsRange(of: "bold emoji", in: source)
        let nfdRange = try nsRange(of: "cafe\u{0301}", in: source)
        let nfdCluster = NSRange(location: nfdRange.location + 3, length: 2)
        let zalgoRange = try nsRange(of: "a\u{0300}\u{0301}\u{0302}\u{0303}\u{0304}", in: source)
        let cjkRange = try nsRange(of: "太字テキスト", in: source)
        let arabicRange = try nsRange(of: "بالعالم", in: source)
        let hebrewRange = try nsRange(of: "עולם", in: source)

        let ltrTargets: [(label: String, range: NSRange)] = [
            ("ZWJ", zwjRange),
            ("bold_after_ZWJ", NSRange(location: boldAfterZWJ.location, length: 1)),
            ("NFD", nfdCluster),
            ("Zalgo", zalgoRange),
            ("CJK", NSRange(location: cjkRange.location, length: 1)),
        ]

        var matched = 0
        for target in ltrTargets {
            let rect = try XCTUnwrap(controller.selectionFrames(for: target.range).first, "Missing frame for \(target.label)")
            let point = NSPoint(x: rect.minX + min(2.0, rect.width * 0.25), y: rect.midY)
            let hit = controller.hitTestUTF16Offset(atViewPoint: point)
            XCTAssertEqual(
                hit,
                target.range.location,
                "Hostile Unicode hit-test mismatch for \(target.label): expected \(target.range.location), got \(String(describing: hit))"
            )
            if hit == target.range.location {
                matched += 1
            }
        }

        let rtlTargets: [(label: String, range: NSRange)] = [
            ("Arabic_RTL", NSRange(location: arabicRange.location, length: 1)),
            ("Hebrew_RTL", NSRange(location: hebrewRange.location, length: 1)),
        ]
        var rtlMatched = 0
        for target in rtlTargets {
            let rect = try XCTUnwrap(controller.selectionFrames(for: target.range).first, "Missing frame for \(target.label)")
            let point = NSPoint(x: rect.maxX - min(2.0, rect.width * 0.25), y: rect.midY)
            let hit = controller.hitTestUTF16Offset(atViewPoint: point)
            XCTAssertEqual(
                hit,
                target.range.location,
                "Hostile Unicode RTL hit-test mismatch for \(target.label): expected \(target.range.location), got \(String(describing: hit))"
            )
            if hit == target.range.location {
                rtlMatched += 1
            }
        }
        XCTAssertEqual(matched, 5)
        XCTAssertEqual(rtlMatched, 2)

        let hiddenSpans = concealedRanges(in: controller)
        let sweepSpans = hiddenSpans.filter { $0.location < NSMaxRange(hebrewRange) + 40 }
        XCTAssertGreaterThanOrEqual(sweepSpans.count, 8)

        var trappedClicks = 0
        var totalProbes = 0
        var trappedDetails: [String] = []
        for span in sweepSpans {
            guard let frame = controller.selectionFrames(for: span).first else {
                continue
            }
            for step in -3...3 {
                let x = max(0, frame.midX + CGFloat(step) * 1.5)
                totalProbes += 1
                if let hit = controller.hitTestUTF16Offset(atViewPoint: NSPoint(x: x, y: frame.midY)),
                   isStrictlyInsideAnyRange(hit, ranges: hiddenSpans)
                {
                    trappedClicks += 1
                    let token = (source as NSString).substring(with: span)
                    trappedDetails.append("span=\(span)('\(token)') frame=\(frame) x=\(x) -> hit=\(hit)")
                }
            }
            let baseX = floor(frame.minX)
            for delta in -2...2 {
                let x = max(0, baseX + CGFloat(delta))
                totalProbes += 1
                if let hit = controller.hitTestUTF16Offset(atViewPoint: NSPoint(x: x, y: frame.midY)),
                   isStrictlyInsideAnyRange(hit, ranges: hiddenSpans)
                {
                    trappedClicks += 1
                    let token = (source as NSString).substring(with: span)
                    trappedDetails.append("intSweep span=\(span)('\(token)') x=\(x) -> hit=\(hit)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(totalProbes, 48)
        XCTAssertEqual(trappedClicks, 0, "Trapped clicks: \(trappedDetails)")
    }

    func testZeroVerticalScrollJumpOnSameWrapToggle() throws {
        let hosted = HostedEditor(size: NSSize(width: 1080, height: 720), chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let lines = (0..<120).map { index -> String in
            if index == 45 {
                return "Line 45 keeps **bold** text on one line."
            }
            return "Line \(index) carries steady prose with *emphasis* for scroll testing."
        }
        let document = lines.joined(separator: "\n") + "\n"
        controller.loadDocument(text: document, stabilize: true)
        hosted.refreshLayout()

        let targetLineRange = try nsRange(of: "Line 45 keeps **bold** text on one line.", in: document)
        let boldRange = try nsRange(of: "**bold**", in: document)
        let outsideOffset = targetLineRange.location + 2
        let insideOffset = boldRange.location + 3

        let targetFrames = controller.selectionFrames(for: targetLineRange)
        let targetY = try XCTUnwrap(targetFrames.first).minY
        let scrollY = max(250, floor(targetY - 180))
        controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: scrollY))
        controller.scrollView.reflectScrolledClipView(controller.scrollView.contentView)
        hosted.refreshLayout()

        let baselineScrollY = controller.scrollView.contentView.bounds.origin.y
        XCTAssertGreaterThan(baselineScrollY, 200.0)

        controller.setSelection(NSRange(location: outsideOffset, length: 0))
        hosted.refreshLayout()
        let settledScrollY = controller.scrollView.contentView.bounds.origin.y
        XCTAssertGreaterThan(settledScrollY, 200.0)

        let fragmentBefore = try XCTUnwrap(layoutFragment(atUTF16Offset: targetLineRange.location, in: controller))
        let wrapBefore = fragmentBefore.textLineFragments.count

        for iteration in 0..<10 {
            let beforeRevealY = controller.scrollView.contentView.bounds.origin.y
            controller.setSelection(NSRange(location: insideOffset, length: 0))
            hosted.refreshLayout()
            let afterRevealY = controller.scrollView.contentView.bounds.origin.y
            let fragmentRevealed = try XCTUnwrap(layoutFragment(atUTF16Offset: targetLineRange.location, in: controller))
            XCTAssertEqual(fragmentRevealed.textLineFragments.count, wrapBefore)
            XCTAssertFalse(controller.documentState.currentPlan.revealedDelimiterSpans.isEmpty)
            XCTAssertEqual(
                abs(afterRevealY - beforeRevealY),
                0.0,
                "Reveal iteration \(iteration) jumped vertically by \(afterRevealY - beforeRevealY)pt"
            )

            let beforeCollapseY = controller.scrollView.contentView.bounds.origin.y
            controller.setSelection(NSRange(location: outsideOffset, length: 0))
            hosted.refreshLayout()
            let afterCollapseY = controller.scrollView.contentView.bounds.origin.y
            let fragmentCollapsed = try XCTUnwrap(layoutFragment(atUTF16Offset: targetLineRange.location, in: controller))
            XCTAssertEqual(fragmentCollapsed.textLineFragments.count, wrapBefore)
            XCTAssertTrue(controller.documentState.currentPlan.revealedDelimiterSpans.isEmpty)
            XCTAssertEqual(
                abs(afterCollapseY - beforeCollapseY),
                0.0,
                "Collapse iteration \(iteration) jumped vertically by \(afterCollapseY - beforeCollapseY)pt"
            )
        }
    }

    func testAccessibilityOverridesExposeCleanStrippedProse() throws {
        let hosted = HostedEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let textView = controller.textView

        let showcaseSource = try loadCorpusMarkdown("showcase_sample.md")
        let showcaseUTF8 = Array(showcaseSource.utf8)
        controller.loadDocument(text: showcaseSource, stabilize: true)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()

        let showcaseAX = try XCTUnwrap(textView.accessibilityValue())
        XCTAssertEqual(textView.accessibilityNumberOfCharacters(), showcaseAX.utf16.count)
        XCTAssertLessThan(showcaseAX.utf16.count, (showcaseSource as NSString).length)
        XCTAssertTrue(showcaseAX.contains("Galley keeps plain-text Markdown on disk while rendering quiet, readable prose on screen."))
        XCTAssertTrue(showcaseAX.contains("Edit NSTextLayoutManager tokens directly without leaving your document."))
        XCTAssertTrue(showcaseAX.contains("See the TextKit 2 architecture notes for layout fragment behavior."))
        XCTAssertFalse(showcaseAX.contains("**"))
        XCTAssertFalse(showcaseAX.contains("*quiet"))
        XCTAssertFalse(showcaseAX.contains("`NSTextLayoutManager`"))
        XCTAssertFalse(showcaseAX.contains("](https://"))

        let proseSliceRange = try nsRange(of: "plain-text Markdown on disk while rendering quiet, readable prose", in: showcaseAX)
        XCTAssertEqual(
            textView.accessibilityString(for: proseSliceRange),
            "plain-text Markdown on disk while rendering quiet, readable prose"
        )
        let attrSlice = try XCTUnwrap(textView.accessibilityAttributedString(for: proseSliceRange))
        XCTAssertEqual(attrSlice.string, "plain-text Markdown on disk while rendering quiet, readable prose")
        XCTAssertNotNil(attrSlice.attribute(.accessibilityFont, at: 0, effectiveRange: nil))
        XCTAssertNotNil(attrSlice.attribute(.accessibilityForegroundColor, at: 0, effectiveRange: nil))
        XCTAssertNil(attrSlice.attribute(.font, at: 0, effectiveRange: nil))
        XCTAssertNil(attrSlice.attribute(.foregroundColor, at: 0, effectiveRange: nil))

        let sourceParagraphRange = try nsRange(
            of: "Galley keeps **plain-text Markdown** on disk",
            in: showcaseSource
        )
        controller.setSelection(sourceParagraphRange)
        hosted.refreshLayout()
        let selectedAXRange = textView.accessibilitySelectedTextRange()
        let selectedAXText = textView.accessibilitySelectedText()
        XCTAssertEqual(selectedAXText, textView.accessibilityString(for: selectedAXRange))
        XCTAssertEqual(selectedAXText, "Galley keeps **plain-text Markdown** on disk")

        let plainSelection = try nsRange(of: "Galley keeps", in: showcaseSource)
        controller.setSelection(plainSelection)
        hosted.refreshLayout()
        XCTAssertEqual(textView.accessibilitySelectedText(), "Galley keeps")
        XCTAssertEqual(
            textView.accessibilityString(for: textView.accessibilitySelectedTextRange()),
            "Galley keeps"
        )

        let targetProseRange = try nsRange(of: "quiet, readable prose", in: showcaseAX)
        textView.setAccessibilitySelectedTextRange(targetProseRange)
        hosted.refreshLayout()
        XCTAssertEqual(textView.accessibilitySelectedText(), "quiet, readable prose")
        XCTAssertEqual(Array(textView.galleyTextStorage.string.utf8), showcaseUTF8)

        let unicodeSource = try loadCorpusMarkdown("hostile_unicode.md")
        let unicodeUTF8 = Array(unicodeSource.utf8)
        controller.loadDocument(text: unicodeSource, stabilize: true)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()

        let unicodeAX = try XCTUnwrap(textView.accessibilityValue())
        XCTAssertEqual(textView.accessibilityNumberOfCharacters(), unicodeAX.utf16.count)
        XCTAssertLessThan(unicodeAX.utf16.count, (unicodeSource as NSString).length)
        XCTAssertTrue(unicodeAX.contains("Family 👩‍👩‍👧‍👦 bold emoji and flag 🇺🇸 italic and skin-tone 🧑🏽‍💻 code and link 🏳️‍🌈."))
        XCTAssertTrue(unicodeAX.contains("Decomposed: cafe\u{0301} and re\u{0301}sume\u{0301} and Zalgo a\u{0300}\u{0301}\u{0302}\u{0303}\u{0304}."))
        XCTAssertTrue(unicodeAX.contains("日本語の太字テキストと斜体とコードが混在しています。"))
        XCTAssertTrue(unicodeAX.contains("Mixed RTL: مرحبا بالعالم and שלום עולם with [رابط](https://example.org) inside Latin prose."))
        XCTAssertFalse(unicodeAX.contains("**"))
        XCTAssertFalse(unicodeAX.contains("](https://example.com)"))
        XCTAssertFalse(unicodeAX.contains("`コード`"))
        XCTAssertFalse(unicodeAX.contains("`token`"))

        let cjkProseRange = try nsRange(of: "日本語の太字テキストと斜体とコードが混在しています。", in: unicodeAX)
        XCTAssertEqual(
            textView.accessibilityString(for: cjkProseRange),
            "日本語の太字テキストと斜体とコードが混在しています。"
        )
        XCTAssertEqual(
            textView.accessibilityAttributedString(for: cjkProseRange)?.string,
            "日本語の太字テキストと斜体とコードが混在しています。"
        )
        XCTAssertEqual(Array(textView.galleyTextStorage.string.utf8), unicodeUTF8)
    }

    func testLiveIncrementalEditingUndoRedoAndChromeModeSwitching() throws {
        let hosted = HostedEditor(size: NSSize(width: 1080, height: 720), chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let textView = controller.textView
        let initialLines = (0..<90).map { "Paragraph \($0) contains **bold_\($0)** and `code_\($0)` tokens." }
        let initialDocument = initialLines.joined(separator: "\n") + "\n"

        controller.loadDocument(text: initialDocument, stabilize: true)
        hosted.refreshLayout()
        XCTAssertEqual(controller.documentState.engine.buffer.fullString(), textView.galleyTextStorage.string)

        let editPoint = try nsRange(of: "Paragraph 30", in: initialDocument).location
        controller.setSelection(NSRange(location: editPoint, length: 0))
        textView.insertText("**Inserted** ", replacementRange: NSRange(location: editPoint, length: 0))
        hosted.refreshLayout()

        let afterInsertText = textView.galleyTextStorage.string
        XCTAssertTrue(afterInsertText.contains("**Inserted** Paragraph 30"))
        XCTAssertEqual(controller.documentState.engine.buffer.fullString(), afterInsertText)

        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        let insertedOpen = NSRange(location: editPoint, length: 2)
        XCTAssertLessThanOrEqual(controller.concealedWidth(for: insertedOpen), 0.05)

        let undoManager = try XCTUnwrap(textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        hosted.refreshLayout()
        XCTAssertEqual(textView.galleyTextStorage.string, initialDocument)
        XCTAssertEqual(controller.documentState.engine.buffer.fullString(), initialDocument)

        XCTAssertTrue(undoManager.canRedo)
        undoManager.redo()
        hosted.refreshLayout()
        XCTAssertEqual(textView.galleyTextStorage.string, afterInsertText)
        XCTAssertEqual(controller.documentState.engine.buffer.fullString(), afterInsertText)

        let storageEditLoc = try nsRange(of: "Paragraph 31", in: textView.galleyTextStorage.string).location
        let storage = textView.galleyTextStorage
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: storageEditLoc, length: 0), with: "*Direct* ")
        storage.endEditing()
        hosted.refreshLayout()
        XCTAssertEqual(controller.documentState.engine.buffer.fullString(), textView.galleyTextStorage.string)

        let targetScrollY: CGFloat = 320.0
        controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetScrollY))
        controller.scrollView.reflectScrolledClipView(controller.scrollView.contentView)
        hosted.refreshLayout()
        let savedScrollY = controller.scrollView.contentView.bounds.origin.y
        XCTAssertGreaterThan(savedScrollY, 200.0)

        let savedSelection = try nsRange(of: "Paragraph 31", in: textView.galleyTextStorage.string)
        controller.setSelection(savedSelection)
        hosted.refreshLayout()
        let scrollBeforeModes = controller.scrollView.contentView.bounds.origin.y

        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter, .technicalIDE, .monospaceWriter] {
            controller.setChromeMode(mode)
            hosted.refreshLayout()
            XCTAssertEqual(controller.documentState.chromeMode, mode)
            XCTAssertEqual(controller.documentState.engine.buffer.fullString(), textView.galleyTextStorage.string)
            XCTAssertEqual(textView.selectedRange(), savedSelection)
            XCTAssertEqual(
                abs(controller.scrollView.contentView.bounds.origin.y - scrollBeforeModes),
                0.0,
                "Chrome mode switch to \(mode) drifted scrollY"
            )
            assertZeroTextKit1Fallbacks(controller, context: "chrome switch to \(mode)")
        }
    }

    func testFencedCodeBlockInteractiveTypingAndSeamlessChrome() throws {
        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            let hosted = HostedEditor(size: NSSize(width: 1080, height: 720), chromeMode: mode)
            defer { hosted.tearDown() }

            let controller = hosted.controller
            let textView = controller.textView

            controller.loadDocument(text: "", stabilize: true)
            hosted.refreshLayout()

            func typeText(_ string: String) {
                let before = textView.selectedRange()
                textView.insertText(string, replacementRange: before)
                hosted.refreshLayout()
            }

            typeText("``` csharp")
            typeText("\n")
            typeText("```")
            XCTAssertEqual(textView.galleyTextStorage.string, "``` csharp\n```")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 14, length: 0))
            let emptyOpenFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let emptyCloseFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: 11, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(
                    emptyOpenFrag.decoration.fencedCodeChrome,
                    .styledCard(position: .first, language: "csharp"),
                    "mode=\(mode): empty code block opening fence must be .first without bottom split border"
                )
                XCTAssertEqual(
                    emptyCloseFrag.decoration.fencedCodeChrome,
                    .styledCard(position: .last, language: "csharp"),
                    "mode=\(mode): empty code block closing fence must be .last"
                )
            } else {
                XCTAssertEqual(emptyOpenFrag.decoration.hangingMarker?.kind, .fencedCodeOpening(infoString: "csharp"))
                XCTAssertEqual(emptyCloseFrag.decoration.hangingMarker?.kind, .fencedCodeClosing)
            }

            controller.loadDocument(text: "", stabilize: true)
            hosted.refreshLayout()

            typeText("```")
            typeText("\n")
            typeText("public")

            let unclosedSource = textView.galleyTextStorage.string
            XCTAssertEqual(unclosedSource, "```\npublic")
            XCTAssertEqual(
                textView.selectedRange(),
                NSRange(location: (unclosedSource as NSString).length, length: 0),
                "mode=\(mode): caret jumped while typing unclosed code block"
            )

            let openFragUnclosed = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let bodyFragUnclosed = try XCTUnwrap(layoutFragment(atUTF16Offset: 4, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(
                    openFragUnclosed.decoration.fencedCodeChrome,
                    .styledCard(position: .first, language: nil),
                    "mode=\(mode): opening fence kept stale .single border after adding content line"
                )
                XCTAssertEqual(
                    bodyFragUnclosed.decoration.fencedCodeChrome,
                    .styledCard(position: .last, language: nil),
                    "mode=\(mode): content line should be .last in 2-line unclosed fence"
                )
            } else {
                XCTAssertNil(openFragUnclosed.decoration.fencedCodeChrome)
                XCTAssertEqual(
                    bodyFragUnclosed.decoration.fencedCodeChrome,
                    .hangingContent(position: .single, language: nil)
                )
            }

            typeText("\n")
            typeText("```")

            let closedSource = textView.galleyTextStorage.string
            XCTAssertEqual(closedSource, "```\npublic\n```")
            XCTAssertEqual(
                textView.selectedRange(),
                NSRange(location: (closedSource as NSString).length, length: 0),
                "mode=\(mode): caret jumped while closing code block"
            )

            let openFragClosed = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let bodyFragClosed = try XCTUnwrap(layoutFragment(atUTF16Offset: 4, in: controller))
            let closeFragClosed = try XCTUnwrap(layoutFragment(atUTF16Offset: 11, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(
                    openFragClosed.decoration.fencedCodeChrome,
                    .styledCard(position: .first, language: nil),
                    "mode=\(mode): opening fence must be .first after closing fence added"
                )
                XCTAssertEqual(
                    bodyFragClosed.decoration.fencedCodeChrome,
                    .styledCard(position: .middle, language: nil),
                    "mode=\(mode): middle content line kept stale .last border after closing fence added"
                )
                XCTAssertEqual(
                    closeFragClosed.decoration.fencedCodeChrome,
                    .styledCard(position: .last, language: nil),
                    "mode=\(mode): closing fence must be .last"
                )
            } else {
                XCTAssertNil(openFragClosed.decoration.fencedCodeChrome)
                XCTAssertEqual(
                    bodyFragClosed.decoration.fencedCodeChrome,
                    .hangingContent(position: .single, language: nil)
                )
                XCTAssertNil(closeFragClosed.decoration.fencedCodeChrome)
            }

            controller.loadDocument(text: "```csharp\n\n```\n", stabilize: true)
            hosted.refreshLayout()
            controller.setSelection(NSRange(location: 10, length: 0))
            hosted.refreshLayout()

            let typedSequence = ["h", "i", " ", "=", " ", "1", ";"]
            var expectedOffset = 10
            var expectedLine = ""
            for ch in typedSequence {
                textView.insertText(ch, replacementRange: textView.selectedRange())
                hosted.refreshLayout()
                expectedOffset += ch.utf16.count
                expectedLine += ch
                XCTAssertEqual(
                    textView.selectedRange(),
                    NSRange(location: expectedOffset, length: 0),
                    "mode=\(mode): caret jumped after typing '\(ch)' inside fenced code block; storage=\(textView.galleyTextStorage.string.debugDescription)"
                )
            }
            XCTAssertEqual(textView.galleyTextStorage.string, "```csharp\n\(expectedLine)\n```\n")

            textView.insertText("\n", replacementRange: textView.selectedRange())
            hosted.refreshLayout()
            expectedOffset += 1
            XCTAssertEqual(textView.selectedRange(), NSRange(location: expectedOffset, length: 0))
            textView.insertText("x = 2;", replacementRange: textView.selectedRange())
            hosted.refreshLayout()
            expectedOffset += 6
            XCTAssertEqual(textView.selectedRange(), NSRange(location: expectedOffset, length: 0))
            XCTAssertEqual(textView.galleyTextStorage.string, "```csharp\nhi = 1;\nx = 2;\n```\n")

            let f0 = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let f1 = try XCTUnwrap(layoutFragment(atUTF16Offset: 10, in: controller))
            let f2 = try XCTUnwrap(layoutFragment(atUTF16Offset: 18, in: controller))
            let f3 = try XCTUnwrap(layoutFragment(atUTF16Offset: 25, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(f0.decoration.fencedCodeChrome, .styledCard(position: .first, language: "csharp"))
                XCTAssertEqual(f1.decoration.fencedCodeChrome, .styledCard(position: .middle, language: "csharp"))
                XCTAssertEqual(f2.decoration.fencedCodeChrome, .styledCard(position: .middle, language: "csharp"))
                XCTAssertEqual(f3.decoration.fencedCodeChrome, .styledCard(position: .last, language: "csharp"))
            } else {
                XCTAssertNil(f0.decoration.fencedCodeChrome)
                XCTAssertEqual(f1.decoration.fencedCodeChrome, .hangingContent(position: .first, language: "csharp"))
                XCTAssertEqual(f2.decoration.fencedCodeChrome, .hangingContent(position: .last, language: "csharp"))
                XCTAssertNil(f3.decoration.fencedCodeChrome)
            }

            assertZeroTextKit1Fallbacks(controller, context: "mode=\(mode) after interactive fenced code typing")

            controller.loadDocument(text: "Title\n", stabilize: true)
            hosted.refreshLayout()
            controller.setSelection(NSRange(location: 6, length: 0))
            hosted.refreshLayout()
            for (idx, ch) in ["=", "=", "="].enumerated() {
                textView.insertText(ch, replacementRange: textView.selectedRange())
                hosted.refreshLayout()
                XCTAssertEqual(
                    textView.selectedRange(),
                    NSRange(location: 7 + idx, length: 0),
                    "mode=\(mode): caret jumped on Setext '=' character \(idx)"
                )
            }
            XCTAssertEqual(textView.galleyTextStorage.string, "Title\n===")

            controller.loadDocument(text: "", stabilize: true)
            hosted.refreshLayout()
            let inlineChars = Array("hi **bold** ok").map(String.init)
            for (idx, ch) in inlineChars.enumerated() {
                textView.insertText(ch, replacementRange: textView.selectedRange())
                hosted.refreshLayout()
                XCTAssertEqual(
                    textView.selectedRange(),
                    NSRange(location: idx + 1, length: 0),
                    "mode=\(mode): caret jumped after typing '\(ch)' at \(idx) in inline emphasis"
                )
            }
            XCTAssertEqual(textView.galleyTextStorage.string, "hi **bold** ok")
            assertZeroTextKit1Fallbacks(controller, context: "mode=\(mode) after Setext and inline typing")
        }
    }

    func testFencedCodeBlockDeletionInfoEditAndSetextReversion() throws {
        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            let hosted = HostedEditor(size: NSSize(width: 1080, height: 720), chromeMode: mode)
            defer { hosted.tearDown() }

            let controller = hosted.controller
            let textView = controller.textView

            controller.loadDocument(text: "", stabilize: true)
            hosted.refreshLayout()

            textView.insertText("```", replacementRange: textView.selectedRange())
            hosted.refreshLayout()
            textView.insertText("\n", replacementRange: textView.selectedRange())
            hosted.refreshLayout()
            XCTAssertEqual(textView.galleyTextStorage.string, "```\n")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 4, length: 0))

            let eofOpenFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(eofOpenFrag.decoration.fencedCodeChrome, .styledCard(position: .single, language: nil))
            } else {
                XCTAssertNil(eofOpenFrag.decoration.fencedCodeChrome)
                XCTAssertEqual(eofOpenFrag.decoration.hangingMarker?.kind, .fencedCodeOpening(infoString: nil))
            }

            var expectedLoc = 4
            for ch in ["p", "u", "b"] {
                textView.insertText(ch, replacementRange: textView.selectedRange())
                hosted.refreshLayout()
                expectedLoc += 1
                XCTAssertEqual(
                    textView.selectedRange(),
                    NSRange(location: expectedLoc, length: 0),
                    "mode=\(mode): caret jumped typing '\(ch)' after EOF fence newline"
                )
            }
            XCTAssertEqual(textView.galleyTextStorage.string, "```\npub")

            let grownOpen = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let grownBody = try XCTUnwrap(layoutFragment(atUTF16Offset: 4, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(grownOpen.decoration.fencedCodeChrome, .styledCard(position: .first, language: nil))
                XCTAssertEqual(grownBody.decoration.fencedCodeChrome, .styledCard(position: .last, language: nil))
            } else {
                XCTAssertNil(grownOpen.decoration.fencedCodeChrome)
                XCTAssertEqual(grownBody.decoration.fencedCodeChrome, .hangingContent(position: .single, language: nil))
            }

            for step in 1...3 {
                textView.deleteBackward(nil)
                hosted.refreshLayout()
                expectedLoc -= 1
                XCTAssertEqual(
                    textView.selectedRange(),
                    NSRange(location: expectedLoc, length: 0),
                    "mode=\(mode): caret jumped on deleteBackward step \(step)"
                )
            }
            XCTAssertEqual(textView.galleyTextStorage.string, "```\n")
            let revertedOpen = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(revertedOpen.decoration.fencedCodeChrome, .styledCard(position: .single, language: nil))
            } else {
                XCTAssertNil(revertedOpen.decoration.fencedCodeChrome)
            }

            controller.loadDocument(text: "```csharp\n\n```", stabilize: true)
            hosted.refreshLayout()
            controller.setSelection(NSRange(location: 10, length: 0))
            hosted.refreshLayout()

            let stmt = Array("public int x = 1;").map(String.init)
            var stmtOffset = 10
            for ch in stmt {
                textView.insertText(ch, replacementRange: textView.selectedRange())
                hosted.refreshLayout()
                stmtOffset += ch.utf16.count
                XCTAssertEqual(
                    textView.selectedRange(),
                    NSRange(location: stmtOffset, length: 0),
                    "mode=\(mode): caret jumped typing '\(ch)' inside code block without trailing newline"
                )
            }
            XCTAssertEqual(textView.galleyTextStorage.string, "```csharp\npublic int x = 1;\n```")
            let s0 = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let s1 = try XCTUnwrap(layoutFragment(atUTF16Offset: 10, in: controller))
            let s2 = try XCTUnwrap(layoutFragment(atUTF16Offset: 28, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(s0.decoration.fencedCodeChrome, .styledCard(position: .first, language: "csharp"))
                XCTAssertEqual(s1.decoration.fencedCodeChrome, .styledCard(position: .middle, language: "csharp"))
                XCTAssertEqual(s2.decoration.fencedCodeChrome, .styledCard(position: .last, language: "csharp"))
            } else {
                XCTAssertNil(s0.decoration.fencedCodeChrome)
                XCTAssertEqual(s1.decoration.fencedCodeChrome, .hangingContent(position: .single, language: "csharp"))
                XCTAssertNil(s2.decoration.fencedCodeChrome)
            }

            controller.loadDocument(text: "```csharp\na\nb\n```", stabilize: true)
            hosted.refreshLayout()
            controller.setSelection(NSRange(location: 17, length: 0))
            hosted.refreshLayout()

            textView.deleteBackward(nil)
            hosted.refreshLayout()
            XCTAssertEqual(textView.galleyTextStorage.string, "```csharp\na\nb\n``")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 16, length: 0))
            let brokenLine1 = try XCTUnwrap(layoutFragment(atUTF16Offset: 10, in: controller))
            let brokenLine2 = try XCTUnwrap(layoutFragment(atUTF16Offset: 12, in: controller))
            let brokenLine3 = try XCTUnwrap(layoutFragment(atUTF16Offset: 14, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(brokenLine1.decoration.fencedCodeChrome, .styledCard(position: .middle, language: "csharp"))
                XCTAssertEqual(brokenLine2.decoration.fencedCodeChrome, .styledCard(position: .middle, language: "csharp"))
                XCTAssertEqual(brokenLine3.decoration.fencedCodeChrome, .styledCard(position: .last, language: "csharp"))
            } else {
                XCTAssertEqual(brokenLine1.decoration.fencedCodeChrome, .hangingContent(position: .first, language: "csharp"))
                XCTAssertEqual(brokenLine2.decoration.fencedCodeChrome, .hangingContent(position: .middle, language: "csharp"))
                XCTAssertEqual(brokenLine3.decoration.fencedCodeChrome, .hangingContent(position: .last, language: "csharp"))
                XCTAssertNil(brokenLine3.decoration.hangingMarker)
            }

            controller.loadDocument(text: "```csharp\na\nb\n```", stabilize: true)
            hosted.refreshLayout()
            controller.setSelection(NSRange(location: 14, length: 0))
            hosted.refreshLayout()
            textView.deleteBackward(nil)
            hosted.refreshLayout()
            textView.deleteBackward(nil)
            hosted.refreshLayout()
            XCTAssertEqual(textView.galleyTextStorage.string, "```csharp\na\n```")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 12, length: 0))
            let remainingBody = try XCTUnwrap(layoutFragment(atUTF16Offset: 10, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(remainingBody.decoration.fencedCodeChrome, .styledCard(position: .middle, language: "csharp"))
            } else {
                XCTAssertEqual(remainingBody.decoration.fencedCodeChrome, .hangingContent(position: .single, language: "csharp"))
            }

            controller.setSelection(NSRange(location: 0, length: 3))
            hosted.refreshLayout()
            textView.deleteBackward(nil)
            hosted.refreshLayout()
            XCTAssertEqual(textView.galleyTextStorage.string, "csharp\na\n```")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 0))
            let unboxedLine0 = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let unboxedLine1 = try XCTUnwrap(layoutFragment(atUTF16Offset: 7, in: controller))
            XCTAssertNil(unboxedLine0.decoration.fencedCodeChrome)
            XCTAssertNil(unboxedLine0.decoration.hangingMarker)
            XCTAssertNil(unboxedLine1.decoration.fencedCodeChrome)

            controller.loadDocument(text: "```cs\nhi\n```", stabilize: true)
            hosted.refreshLayout()
            controller.setSelection(NSRange(location: 5, length: 0))
            hosted.refreshLayout()
            textView.insertText("harp", replacementRange: textView.selectedRange())
            hosted.refreshLayout()
            XCTAssertEqual(textView.galleyTextStorage.string, "```csharp\nhi\n```")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 9, length: 0))
            let updatedBody = try XCTUnwrap(layoutFragment(atUTF16Offset: 10, in: controller))
            if mode == .technicalIDE {
                XCTAssertEqual(updatedBody.decoration.fencedCodeChrome, .styledCard(position: .middle, language: "csharp"))
            } else {
                XCTAssertEqual(updatedBody.decoration.fencedCodeChrome, .hangingContent(position: .single, language: "csharp"))
            }

            let theme = GalleyEditorTheme.theme(for: mode)
            controller.loadDocument(text: "Title\n\n", stabilize: true)
            hosted.refreshLayout()
            controller.setSelection(NSRange(location: 6, length: 0))
            hosted.refreshLayout()
            textView.insertText("=", replacementRange: textView.selectedRange())
            hosted.refreshLayout()
            XCTAssertEqual(textView.galleyTextStorage.string, "Title\n=\n")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 7, length: 0))
            let headingFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let headingParagraph = try XCTUnwrap(headingFrag.textElement as? NSTextParagraph)
            let headingFont = headingParagraph.attributedString.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            XCTAssertEqual(headingFont, theme.headingFont(level: 1, traits: []))

            textView.deleteBackward(nil)
            hosted.refreshLayout()
            XCTAssertEqual(textView.galleyTextStorage.string, "Title\n\n")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 6, length: 0))
            let bodyFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: 0, in: controller))
            let bodyParagraph = try XCTUnwrap(bodyFrag.textElement as? NSTextParagraph)
            let bodyFont = bodyParagraph.attributedString.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            XCTAssertEqual(bodyFont, theme.bodyFont)

            assertZeroTextKit1Fallbacks(controller, context: "mode=\(mode) after deletion/info-edit/Setext reversion")
        }
    }

    func testEditorBenchRunnerLatencyGateFlagParsing() {
        XCTAssertTrue(EditorBenchRunner.enforcesLatencyGates(environment: [:]))
        XCTAssertTrue(EditorBenchRunner.enforcesLatencyGates(environment: ["GALLEY_BENCH_SKIP_LATENCY_GATES": "0"]))
        XCTAssertTrue(EditorBenchRunner.enforcesLatencyGates(environment: ["GALLEY_BENCH_SKIP_LATENCY_GATES": "false"]))
        XCTAssertFalse(EditorBenchRunner.enforcesLatencyGates(environment: ["GALLEY_BENCH_SKIP_LATENCY_GATES": "1"]))
        XCTAssertFalse(EditorBenchRunner.enforcesLatencyGates(environment: ["GALLEY_BENCH_SKIP_LATENCY_GATES": "true"]))
        XCTAssertFalse(EditorBenchRunner.enforcesLatencyGates(environment: ["GALLEY_BENCH_SKIP_LATENCY_GATES": " YES "]))
    }
}
