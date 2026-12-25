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
            TestApplication.start()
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

    /// Galley 1.1 needed about 20 seconds to open this paragraph and as long again for one letter.
    func testAParagraphThatIsTooSlowToParseOpensAsPlainTextAndTakesKeys() {
        let slow = String(repeating: "**a __b ", count: 2_000)
        let before = "Before **bold**.\n\n"
        let hosted = HostedEditor()
        defer {
            hosted.tearDown()
        }
        let start = ContinuousClock.now
        hosted.controller.loadDocument(text: "\(before)\(slow)\n\nAfter\n")
        hosted.refreshLayout()
        hosted.controller.textView.insertText("x", replacementRange: NSRange(location: before.utf16.count, length: 0))
        hosted.refreshLayout()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))

        let text = hosted.controller.textView.string
        XCTAssertEqual(text, "\(before)x\(slow)\n\nAfter\n")
        // Away from the caret, so that only what the parser found hides markers.
        hosted.controller.setSelection(NSRange(location: text.utf16.count, length: 0))
        hosted.refreshLayout()
        XCTAssertEqual(
            concealedRanges(in: hosted.controller).map { (text as NSString).substring(with: $0) }, ["**", "**"],
            "only the markers of the first paragraph are hidden"
        )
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
        let lineBelow = try nsRange(of: "Line 46 ", in: document).location

        for iteration in 0..<10 {
            let beforeRevealY = try controller.heightOnScreen(ofLineAt: lineBelow)
            controller.setSelection(NSRange(location: insideOffset, length: 0))
            hosted.refreshLayout()
            let afterRevealY = try controller.heightOnScreen(ofLineAt: lineBelow)
            let fragmentRevealed = try XCTUnwrap(layoutFragment(atUTF16Offset: targetLineRange.location, in: controller))
            XCTAssertEqual(fragmentRevealed.textLineFragments.count, wrapBefore)
            XCTAssertFalse(controller.documentState.currentPlan.revealedDelimiterSpans.isEmpty)
            XCTAssertEqual(
                abs(afterRevealY - beforeRevealY),
                0.0,
                "Reveal iteration \(iteration) jumped vertically by \(afterRevealY - beforeRevealY)pt"
            )

            let beforeCollapseY = try controller.heightOnScreen(ofLineAt: lineBelow)
            controller.setSelection(NSRange(location: outsideOffset, length: 0))
            hosted.refreshLayout()
            let afterCollapseY = try controller.heightOnScreen(ofLineAt: lineBelow)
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
        let positionBeforeModes = controller.readingPosition

        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter, .technicalIDE, .monospaceWriter] {
            controller.setChromeMode(mode)
            hosted.refreshLayout()
            XCTAssertEqual(controller.documentState.chromeMode, mode)
            XCTAssertEqual(controller.documentState.engine.buffer.fullString(), textView.galleyTextStorage.string)
            XCTAssertEqual(textView.selectedRange(), savedSelection)
            XCTAssertLessThanOrEqual(controller.drift(from: positionBeforeModes), 1, "Chrome mode switch to \(mode) moved the text")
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

    private func paragraphAttributedString(
        atUTF16Offset offset: Int,
        in controller: GalleyEditorController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> (paragraph: NSAttributedString, localOffset: Int, fragment: GalleyLayoutFragment) {
        let fragment = try XCTUnwrap(
            layoutFragment(atUTF16Offset: offset, in: controller),
            "Missing layout fragment at UTF-16 offset \(offset)",
            file: file,
            line: line
        )
        let paragraph = try XCTUnwrap(
            fragment.textElement as? NSTextParagraph,
            "Expected NSTextParagraph at UTF-16 offset \(offset)",
            file: file,
            line: line
        )
        let contentStorage = controller.textView.galleyContentStorage
        let docStart = contentStorage.documentRange.location
        let elemRange = try XCTUnwrap(paragraph.elementRange, file: file, line: line)
        let elemStart = contentStorage.offset(from: docStart, to: elemRange.location)
        let localOffset = offset - elemStart
        XCTAssertGreaterThanOrEqual(localOffset, 0, file: file, line: line)
        XCTAssertLessThan(localOffset, paragraph.attributedString.length, file: file, line: line)
        return (paragraph.attributedString, localOffset, fragment)
    }

    func testTier1UnorderedAndOrderedListsRenderingAndHitTesting() throws {
        let markdown = """
        Intro line

        - **bold** root
          * level two
            + level three
        1. first ordered
           1) nested ordered

        > - quoted item
        """
        let expectedUTF8 = Array(markdown.utf8)

        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            let hosted = HostedEditor(chromeMode: mode)
            defer { hosted.tearDown() }

            let controller = hosted.controller
            let theme = GalleyEditorTheme.theme(for: mode)
            controller.loadDocument(text: markdown, stabilize: true)

            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                hosted.window.appearance = appearance
                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()

                XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)

                let rootLine = try nsRange(of: "- **bold** root", in: markdown)
                let level2Line = try nsRange(of: "  * level two", in: markdown)
                let level3Line = try nsRange(of: "    + level three", in: markdown)
                let ord1Line = try nsRange(of: "1. first ordered", in: markdown)
                let ord2Line = try nsRange(of: "   1) nested ordered", in: markdown)
                let quotedLine = try nsRange(of: "> - quoted item", in: markdown)

                let rootInfo = try paragraphAttributedString(atUTF16Offset: rootLine.location, in: controller)
                let level2Info = try paragraphAttributedString(atUTF16Offset: level2Line.location, in: controller)
                let level3Info = try paragraphAttributedString(atUTF16Offset: level3Line.location, in: controller)
                let ord1Info = try paragraphAttributedString(atUTF16Offset: ord1Line.location, in: controller)
                let ord2Info = try paragraphAttributedString(atUTF16Offset: ord2Line.location, in: controller)
                let quotedInfo = try paragraphAttributedString(atUTF16Offset: quotedLine.location, in: controller)

                XCTAssertEqual(rootInfo.fragment.decoration.listOrnament, .unorderedBullet(depth: 1, bullet: .minus))
                XCTAssertEqual(level2Info.fragment.decoration.listOrnament, .unorderedBullet(depth: 2, bullet: .star))
                XCTAssertEqual(level3Info.fragment.decoration.listOrnament, .unorderedBullet(depth: 3, bullet: .plus))
                XCTAssertNil(ord1Info.fragment.decoration.listOrnament)
                XCTAssertNil(ord2Info.fragment.decoration.listOrnament)
                XCTAssertEqual(quotedInfo.fragment.decoration.blockquoteDepth, 1)
                XCTAssertEqual(quotedInfo.fragment.decoration.listOrnament, .unorderedBullet(depth: 1, bullet: .minus))

                let rootStyle = try XCTUnwrap(rootInfo.paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                let level2Style = try XCTUnwrap(level2Info.paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                let level3Style = try XCTUnwrap(level3Info.paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                let quotedStyle = try XCTUnwrap(quotedInfo.paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertEqual(rootStyle.headIndent, theme.listIndentStep, accuracy: 0.01)
                XCTAssertEqual(level2Style.headIndent, theme.listIndentStep * 2, accuracy: 0.01)
                XCTAssertEqual(level3Style.headIndent, theme.listIndentStep * 3, accuracy: 0.01)
                XCTAssertEqual(quotedStyle.headIndent, theme.blockquoteIndent + theme.listIndentStep, accuracy: 0.01)

                XCTAssertLessThanOrEqual(controller.concealedWidth(for: NSRange(location: rootLine.location, length: 2)), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: NSRange(location: level2Line.location, length: 4)), 0.05)

                let ord1MarkerFont = ord1Info.paragraph.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                let ord1MarkerColor = ord1Info.paragraph.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
                XCTAssertEqual(ord1MarkerFont, theme.listMarkerFont)
                XCTAssertEqual(ord1MarkerColor, theme.listMarkerColor)
                XCTAssertGreaterThan(controller.concealedWidth(for: NSRange(location: ord1Line.location, length: 2)), 4.0)

                let ord2MarkerOffset = try nsRange(of: "1)", in: markdown).location
                let ord2MarkerInfo = try paragraphAttributedString(atUTF16Offset: ord2MarkerOffset, in: controller)
                XCTAssertEqual(ord2MarkerInfo.paragraph.attribute(.font, at: ord2MarkerInfo.localOffset, effectiveRange: nil) as? NSFont, theme.listMarkerFont)
                XCTAssertEqual(ord2MarkerInfo.paragraph.attribute(.foregroundColor, at: ord2MarkerInfo.localOffset, effectiveRange: nil) as? NSColor, theme.listMarkerColor)
                let ord2Style = try XCTUnwrap(ord2Info.paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertGreaterThan(ord2Style.headIndent, ord2Style.firstLineHeadIndent)

                assertDrawn(
                    [
                        rootInfo.fragment,
                        level2Info.fragment,
                        level3Info.fragment,
                        ord1Info.fragment,
                        ord2Info.fragment,
                        quotedInfo.fragment,
                    ],
                    appearance: appearance
                )

                let starOffset = try nsRange(of: "* level two", in: markdown).location
                controller.setSelection(NSRange(location: starOffset, length: 0))
                hosted.refreshLayout()
                let revealedLevel2 = try XCTUnwrap(layoutFragment(atUTF16Offset: level2Line.location, in: controller))
                XCTAssertNil(revealedLevel2.decoration.listOrnament)
                XCTAssertGreaterThan(controller.concealedWidth(for: NSRange(location: level2Line.location, length: 4)), 4.0)

                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()
                let hiddenSpans = concealedRanges(in: controller)
                for span in hiddenSpans {
                    guard let frame = controller.selectionFrames(for: span).first else {
                        continue
                    }
                    for step in -3...3 {
                        let x = max(0, frame.midX + CGFloat(step) * 1.5)
                        if let hit = controller.hitTestUTF16Offset(atViewPoint: NSPoint(x: x, y: frame.midY)) {
                            XCTAssertFalse(
                                isStrictlyInsideAnyRange(hit, ranges: hiddenSpans),
                                "Trapped click at \(hit) inside hidden span \(span)"
                            )
                        }
                    }
                }

                assertZeroTextKit1Fallbacks(controller, context: "lists mode=\(mode) appearance=\(appearanceName.rawValue)")
            }
        }
    }

    func testTier1GFMTaskListsCheckboxesHitTargetsAndLiveToggle() throws {
        let markdown = """
        Header

        - [ ] Open item
        - [x] Done **bold** task
          - [X] Nested done
        1. [ ] Ordered open
        2) [X] Ordered done
        > - [x] Quoted done
        """

        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            let hosted = HostedEditor(chromeMode: mode)
            defer { hosted.tearDown() }

            let controller = hosted.controller
            let theme = GalleyEditorTheme.theme(for: mode)
            controller.loadDocument(text: markdown, stabilize: true)

            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                hosted.window.appearance = appearance
                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()

                let openLine = try nsRange(of: "- [ ] Open item", in: markdown)
                let openBracket = try nsRange(of: "[ ]", in: markdown)
                let doneLine = try nsRange(of: "- [x] Done **bold** task", in: markdown)
                let doneWord = try nsRange(of: "Done", in: markdown)
                let doneBold = try nsRange(of: "bold", in: markdown)
                let upperLine = try nsRange(of: "  - [X] Nested done", in: markdown)
                let ordOpenLine = try nsRange(of: "1. [ ] Ordered open", in: markdown)
                let ordOpenWord = try nsRange(of: "Ordered open", in: markdown)
                let ordDoneLine = try nsRange(of: "2) [X] Ordered done", in: markdown)
                let quotedLine = try nsRange(of: "> - [x] Quoted done", in: markdown)

                let openFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: openLine.location, in: controller))
                let doneFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: doneLine.location, in: controller))
                let upperFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: upperLine.location, in: controller))
                let ordOpenFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: ordOpenLine.location, in: controller))
                let ordDoneFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: ordDoneLine.location, in: controller))
                let quotedFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: quotedLine.location, in: controller))

                let openTarget = try XCTUnwrap(openFrag.taskCheckboxHitTarget)
                XCTAssertFalse(openTarget.isChecked)
                XCTAssertEqual(openTarget.bracketRange.nsRange, openBracket)
                XCTAssertEqual(openTarget.visualRect.size, CGSize(width: theme.taskCheckboxSize, height: theme.taskCheckboxSize))
                XCTAssertEqual(openTarget.hitRect, openTarget.visualRect.insetBy(dx: -3, dy: -3))
                let openContainerHit = try XCTUnwrap(openFrag.taskCheckboxContainerHitRect())
                XCTAssertEqual(
                    openContainerHit,
                    openTarget.hitRect.offsetBy(
                        dx: openFrag.layoutFragmentFrame.origin.x,
                        dy: openFrag.layoutFragmentFrame.origin.y
                    )
                )

                let doneTarget = try XCTUnwrap(doneFrag.taskCheckboxHitTarget)
                XCTAssertTrue(doneTarget.isChecked)
                let doneContainerHit = try XCTUnwrap(doneFrag.taskCheckboxContainerHitRect())
                let upperTarget = try XCTUnwrap(upperFrag.taskCheckboxHitTarget)
                XCTAssertTrue(upperTarget.isChecked)
                let upperContainerHit = try XCTUnwrap(upperFrag.taskCheckboxContainerHitRect())
                XCTAssertEqual(
                    upperContainerHit.minX - doneContainerHit.minX,
                    theme.listIndentStep,
                    accuracy: 0.5
                )

                let ordOpenTarget = try XCTUnwrap(ordOpenFrag.taskCheckboxHitTarget)
                XCTAssertFalse(ordOpenTarget.isChecked)
                let ordDoneTarget = try XCTUnwrap(ordDoneFrag.taskCheckboxHitTarget)
                XCTAssertTrue(ordDoneTarget.isChecked)
                let quotedTarget = try XCTUnwrap(quotedFrag.taskCheckboxHitTarget)
                XCTAssertTrue(quotedTarget.isChecked)
                XCTAssertEqual(quotedFrag.decoration.blockquoteDepth, 1)

                let ordOpenContainerVisual = ordOpenTarget.visualRect.offsetBy(
                    dx: ordOpenFrag.layoutFragmentFrame.origin.x,
                    dy: ordOpenFrag.layoutFragmentFrame.origin.y
                )
                let ordOpenTextRect = try XCTUnwrap(
                    controller.selectionFrames(for: NSRange(location: ordOpenWord.location, length: 1)).first
                )
                let ordOpenTextContainerX = ordOpenTextRect.minX - controller.textView.textContainerOrigin.x
                XCTAssertGreaterThanOrEqual(
                    ordOpenTextContainerX,
                    ordOpenContainerVisual.maxX,
                    "Ordered task checkbox overlapped prose: boxMaxX=\(ordOpenContainerVisual.maxX), textX=\(ordOpenTextContainerX)"
                )

                let doneWordInfo = try paragraphAttributedString(atUTF16Offset: doneWord.location, in: controller)
                XCTAssertEqual(
                    doneWordInfo.paragraph.attribute(.foregroundColor, at: doneWordInfo.localOffset, effectiveRange: nil) as? NSColor,
                    theme.completedTaskTextColor
                )
                XCTAssertEqual(
                    doneWordInfo.paragraph.attribute(.strikethroughStyle, at: doneWordInfo.localOffset, effectiveRange: nil) as? Int,
                    NSUnderlineStyle.single.rawValue
                )

                let doneBoldInfo = try paragraphAttributedString(atUTF16Offset: doneBold.location, in: controller)
                XCTAssertEqual(
                    doneBoldInfo.paragraph.attribute(.font, at: doneBoldInfo.localOffset, effectiveRange: nil) as? NSFont,
                    theme.bodyBoldFont
                )
                XCTAssertEqual(
                    doneBoldInfo.paragraph.attribute(.foregroundColor, at: doneBoldInfo.localOffset, effectiveRange: nil) as? NSColor,
                    theme.completedTaskTextColor
                )
                XCTAssertEqual(
                    doneBoldInfo.paragraph.attribute(.strikethroughStyle, at: doneBoldInfo.localOffset, effectiveRange: nil) as? Int,
                    NSUnderlineStyle.single.rawValue
                )

                assertDrawn(
                    [openFrag, doneFrag, upperFrag, ordOpenFrag, ordDoneFrag, quotedFrag],
                    appearance: appearance
                )

                controller.setSelection(NSRange(location: openBracket.location + 1, length: 0))
                hosted.refreshLayout()
                let revealedOpenFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: openLine.location, in: controller))
                XCTAssertNil(revealedOpenFrag.taskCheckboxHitTarget)
                XCTAssertNil(revealedOpenFrag.decoration.listOrnament)
                XCTAssertGreaterThan(controller.concealedWidth(for: NSRange(location: openLine.location, length: 6)), 8.0)

                assertZeroTextKit1Fallbacks(controller, context: "tasks mode=\(mode) appearance=\(appearanceName.rawValue)")
            }

            controller.loadDocument(text: "Top\n- [ ] Flip me\n", stabilize: true)
            controller.setSelection(NSRange(location: 0, length: 0))
            hosted.refreshLayout()
            let flipSpaceOffset = try nsRange(of: "[ ]", in: "Top\n- [ ] Flip me\n").location + 1
            let flipWordOffset = try nsRange(of: "Flip", in: "Top\n- [ ] Flip me\n").location

            let beforeFlipFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: flipWordOffset, in: controller))
            XCTAssertEqual(beforeFlipFrag.taskCheckboxHitTarget?.isChecked, false)

            controller.textView.insertText("x", replacementRange: NSRange(location: flipSpaceOffset, length: 1))
            hosted.refreshLayout()
            XCTAssertEqual(controller.textView.galleyTextStorage.string, "Top\n- [x] Flip me\n")

            let flippedWordInfo = try paragraphAttributedString(atUTF16Offset: flipWordOffset, in: controller)
            XCTAssertEqual(
                flippedWordInfo.paragraph.attribute(.foregroundColor, at: flippedWordInfo.localOffset, effectiveRange: nil) as? NSColor,
                theme.completedTaskTextColor
            )
            XCTAssertEqual(
                flippedWordInfo.paragraph.attribute(.strikethroughStyle, at: flippedWordInfo.localOffset, effectiveRange: nil) as? Int,
                NSUnderlineStyle.single.rawValue
            )

            controller.setSelection(NSRange(location: 0, length: 0))
            hosted.refreshLayout()
            let afterFlipFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: flipWordOffset, in: controller))
            XCTAssertEqual(afterFlipFrag.taskCheckboxHitTarget?.isChecked, true)
            assertZeroTextKit1Fallbacks(controller, context: "task live flip mode=\(mode)")
        }
    }

    func testTier1ThematicBreaksRenderingRevealAndZeroScrollJump() throws {
        let markdown = """
        Above

        ---

        ***

        ___

        > ---

        Setext Heading
        ---
        """

        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            let hosted = HostedEditor(chromeMode: mode)
            defer { hosted.tearDown() }

            let controller = hosted.controller
            controller.loadDocument(text: markdown, stabilize: true)

            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                hosted.window.appearance = appearance
                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()

                let dashBreak = try nsRange(of: "\n---\n", in: markdown)
                let dashRange = NSRange(location: dashBreak.location + 1, length: 3)
                let starRange = try nsRange(of: "***", in: markdown)
                let underRange = try nsRange(of: "___", in: markdown)
                let quoteBreak = try nsRange(of: "> ---", in: markdown)
                let setextUnderline = (markdown as NSString).range(of: "---", options: .backwards)

                let dashFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: dashRange.location, in: controller))
                let starFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: starRange.location, in: controller))
                let underFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: underRange.location, in: controller))
                let quoteFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: quoteBreak.location, in: controller))
                let setextFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: setextUnderline.location, in: controller))

                XCTAssertEqual(dashFrag.decoration.blockSurface, .thematicBreak)
                XCTAssertEqual(starFrag.decoration.blockSurface, .thematicBreak)
                XCTAssertEqual(underFrag.decoration.blockSurface, .thematicBreak)
                XCTAssertEqual(quoteFrag.decoration.blockSurface, .thematicBreak)
                XCTAssertEqual(quoteFrag.decoration.blockquoteDepth, 1)
                XCTAssertNil(setextFrag.decoration.blockSurface)

                XCTAssertLessThanOrEqual(controller.concealedWidth(for: dashRange), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: starRange), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: underRange), 0.05)

                assertDrawn([dashFrag, starFrag, underFrag, quoteFrag], appearance: appearance)

                controller.setSelection(NSRange(location: dashRange.location + 1, length: 0))
                hosted.refreshLayout()
                let revealedDashFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: dashRange.location, in: controller))
                XCTAssertNil(revealedDashFrag.decoration.blockSurface)
                XCTAssertGreaterThan(controller.concealedWidth(for: dashRange), 4.0)

                assertZeroTextKit1Fallbacks(controller, context: "thematicBreak mode=\(mode) appearance=\(appearanceName.rawValue)")
            }
        }
    }

    /// Each paragraph leaves something on an empty page.
    private func assertDrawn(
        _ fragments: [GalleyLayoutFragment],
        appearance: NSAppearance,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for fragment in fragments {
            let shot = Shot(of: [fragment], appearance: appearance, scale: 1)
            XCTAssertNotNil(shot.ink(in: shot.whole, on: shot.color(0, 0), by: 4), file: file, line: line)
        }
    }

    private func pipeTableRowModel(
        from fragment: GalleyLayoutFragment,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> PipeTableRowRenderModel {
        guard case .pipeTable(let row) = fragment.decoration.blockSurface else {
            XCTFail("Expected .pipeTable blockSurface, got \(String(describing: fragment.decoration.blockSurface))", file: file, line: line)
            throw NSError(domain: "EditorTests", code: 2)
        }
        return row
    }

    func testTier1PipeTablesRenderingInlineConcealmentAndInteractiveRows() throws {
        let markdown = """
        Intro

        | Key | Value |
        | :--- | ---: |
        | **bold** | *ital* `code` <https://example.com> ~~del~~ a \\| b |
        | Second | Row |

        > | Q1 | Q2 |
        > | - | - |
        > | 1 | 2 |
        """
        let expectedUTF8 = Array(markdown.utf8)

        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            let hosted = HostedEditor(chromeMode: mode)
            defer { hosted.tearDown() }

            let controller = hosted.controller
            let theme = GalleyEditorTheme.theme(for: mode)
            controller.loadDocument(text: markdown, stabilize: true)

            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                hosted.window.appearance = appearance
                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()

                XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)

                let headerLine = try nsRange(of: "| Key | Value |", in: markdown)
                let delimLine = try nsRange(of: "| :--- | ---: |", in: markdown)
                let bodyLine = try nsRange(of: "| **bold**", in: markdown)
                let secondBodyLine = try nsRange(of: "| Second | Row |", in: markdown)
                let boldWord = try nsRange(of: "bold", in: markdown)
                let italWord = try nsRange(of: "ital", in: markdown)
                let codeWord = try nsRange(of: "code", in: markdown)
                let autolinkHost = try nsRange(of: "https://example.com", in: markdown)
                let escapedPipe = try nsRange(of: "\\|", in: markdown)
                let quotedHeader = try nsRange(of: "> | Q1 | Q2 |", in: markdown)

                let headerInfo = try paragraphAttributedString(atUTF16Offset: headerLine.location, in: controller)
                let delimInfo = try paragraphAttributedString(atUTF16Offset: delimLine.location, in: controller)
                let bodyInfo = try paragraphAttributedString(atUTF16Offset: bodyLine.location, in: controller)
                let secondBodyInfo = try paragraphAttributedString(atUTF16Offset: secondBodyLine.location, in: controller)
                let quotedInfo = try paragraphAttributedString(atUTF16Offset: quotedHeader.location, in: controller)

                let headerRow = try pipeTableRowModel(from: headerInfo.fragment)
                let delimRow = try pipeTableRowModel(from: delimInfo.fragment)
                let bodyRow = try pipeTableRowModel(from: bodyInfo.fragment)
                let secondBodyRow = try pipeTableRowModel(from: secondBodyInfo.fragment)
                let quotedRow = try pipeTableRowModel(from: quotedInfo.fragment)

                XCTAssertEqual(headerRow.kind, .header)
                XCTAssertEqual(headerRow.position, .first)
                XCTAssertFalse(headerRow.isActive)
                XCTAssertEqual(headerRow.columnWidths.count, 2)
                XCTAssertEqual(headerRow.columnWidths.reduce(0, +), headerRow.tableWidth, accuracy: 0.01)
                XCTAssertLessThanOrEqual(headerRow.tableWidth, controller.textView.galleyTextContainer.size.width)

                XCTAssertEqual(delimRow.kind, .delimiter)
                XCTAssertEqual(delimRow.position, .middle)
                XCTAssertFalse(delimRow.isActive)
                XCTAssertEqual(delimRow.rowHeight, 1.0, accuracy: 0.01)
                XCTAssertLessThanOrEqual(delimInfo.fragment.layoutFragmentFrame.height, 2.0)

                XCTAssertEqual(bodyRow.kind, .body)
                XCTAssertEqual(bodyRow.bodyRowIndex, 0)
                XCTAssertEqual(bodyRow.position, .middle)
                XCTAssertFalse(bodyRow.isActive)
                XCTAssertEqual(secondBodyRow.kind, .body)
                XCTAssertEqual(secondBodyRow.bodyRowIndex, 1)
                XCTAssertEqual(secondBodyRow.position, .last)
                XCTAssertFalse(secondBodyRow.isActive)
                XCTAssertTrue(secondBodyRow.hasRenderedRowAbove)

                XCTAssertEqual(headerInfo.fragment.topMargin, theme.tableOuterVerticalMargin)
                XCTAssertEqual(
                    headerInfo.fragment.bottomMargin,
                    max(0, headerRow.rowHeight - headerRow.collapsedFirstLineHeight),
                    accuracy: 0.01
                )
                XCTAssertEqual(
                    headerInfo.fragment.layoutFragmentFrame.height,
                    theme.tableOuterVerticalMargin + headerRow.rowHeight,
                    accuracy: 0.5
                )
                XCTAssertEqual(delimInfo.fragment.topMargin, 0)
                XCTAssertEqual(delimInfo.fragment.bottomMargin, 0)
                XCTAssertEqual(secondBodyInfo.fragment.topMargin, 0)
                XCTAssertEqual(
                    secondBodyInfo.fragment.bottomMargin,
                    theme.tableOuterVerticalMargin + max(0, secondBodyRow.rowHeight - secondBodyRow.collapsedFirstLineHeight),
                    accuracy: 0.01
                )
                XCTAssertEqual(
                    secondBodyInfo.fragment.layoutFragmentFrame.height,
                    secondBodyRow.rowHeight + theme.tableOuterVerticalMargin,
                    accuracy: 0.5
                )

                XCTAssertEqual(quotedInfo.fragment.decoration.blockquoteDepth, 1)
                XCTAssertEqual(quotedRow.kind, .header)
                XCTAssertEqual(quotedRow.position, .first)
                XCTAssertEqual(quotedRow.blockquoteOffset, theme.blockquoteIndent, accuracy: 0.01)

                XCTAssertEqual(bodyRow.cells.count, 2)
                let col0Cell = bodyRow.cells[0]
                let col1Cell = bodyRow.cells[1]
                XCTAssertEqual(col0Cell.alignment, .left)
                XCTAssertEqual(col1Cell.alignment, .right)
                XCTAssertEqual(col0Cell.displayAttributedString.string, "bold")
                XCTAssertEqual(col0Cell.displayAttributedString.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, theme.tableBodyBoldFont)

                let col1Text = col1Cell.displayAttributedString.string
                XCTAssertTrue(col1Text.contains("ital code https://example.com del a | b"), "Unexpected rendered cell text: \(col1Text)")
                XCTAssertFalse(col1Text.contains("\\|"))
                let col1Ital = (col1Text as NSString).range(of: "ital")
                let col1Code = (col1Text as NSString).range(of: "code")
                let col1Link = (col1Text as NSString).range(of: "https://example.com")
                let col1Del = (col1Text as NSString).range(of: "del")
                XCTAssertEqual(col1Cell.displayAttributedString.attribute(.font, at: col1Ital.location, effectiveRange: nil) as? NSFont, theme.tableBodyItalicFont)
                XCTAssertEqual(col1Cell.displayAttributedString.attribute(.font, at: col1Code.location, effectiveRange: nil) as? NSFont, theme.tableInlineCodeFont)
                XCTAssertEqual(col1Cell.displayAttributedString.attribute(GalleyTableAttributes.inlineCodeBackground, at: col1Code.location, effectiveRange: nil) as? NSColor, theme.tableCodeBackgroundColor)
                XCTAssertEqual(col1Cell.displayAttributedString.attribute(.foregroundColor, at: col1Link.location, effectiveRange: nil) as? NSColor, theme.linkColor)
                XCTAssertEqual(col1Cell.displayAttributedString.attribute(GalleyTableAttributes.underlineColor, at: col1Link.location, effectiveRange: nil) as? NSColor, theme.linkColor)
                XCTAssertEqual(col1Cell.displayAttributedString.attribute(GalleyTableAttributes.strikethroughColor, at: col1Del.location, effectiveRange: nil) as? NSColor, theme.secondaryTextColor)

                assertDrawn(
                    [headerInfo.fragment, delimInfo.fragment, bodyInfo.fragment, secondBodyInfo.fragment, quotedInfo.fragment],
                    appearance: appearance
                )

                controller.setSelection(NSRange(location: bodyLine.location + 1, length: 0))
                hosted.refreshLayout()

                let activeHeaderInfo = try paragraphAttributedString(atUTF16Offset: headerLine.location, in: controller)
                let activeBodyInfo = try paragraphAttributedString(atUTF16Offset: bodyLine.location, in: controller)
                let activeSecondInfo = try paragraphAttributedString(atUTF16Offset: secondBodyLine.location, in: controller)
                XCTAssertFalse(try pipeTableRowModel(from: activeHeaderInfo.fragment).isActive)
                XCTAssertTrue(try pipeTableRowModel(from: activeBodyInfo.fragment).isActive)
                XCTAssertFalse(try pipeTableRowModel(from: activeSecondInfo.fragment).isActive)

                let activeBoldInfo = try paragraphAttributedString(atUTF16Offset: boldWord.location, in: controller)
                let activeItalInfo = try paragraphAttributedString(atUTF16Offset: italWord.location, in: controller)
                let activeCodeInfo = try paragraphAttributedString(atUTF16Offset: codeWord.location, in: controller)
                let activeLinkInfo = try paragraphAttributedString(atUTF16Offset: autolinkHost.location, in: controller)

                XCTAssertEqual(activeBodyInfo.paragraph.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, theme.tableFont)
                XCTAssertEqual(activeBodyInfo.paragraph.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, theme.revealedDelimiterColor)
                XCTAssertEqual(activeBoldInfo.paragraph.attribute(.font, at: activeBoldInfo.localOffset, effectiveRange: nil) as? NSFont, theme.tableBoldFont)
                XCTAssertEqual(activeItalInfo.paragraph.attribute(.font, at: activeItalInfo.localOffset, effectiveRange: nil) as? NSFont, theme.tableItalicFont)
                XCTAssertEqual(activeCodeInfo.paragraph.attribute(.font, at: activeCodeInfo.localOffset, effectiveRange: nil) as? NSFont, theme.inlineCodeFont)
                XCTAssertEqual(activeLinkInfo.paragraph.attribute(.foregroundColor, at: activeLinkInfo.localOffset, effectiveRange: nil) as? NSColor, theme.linkColor)
                XCTAssertNil(activeLinkInfo.paragraph.attribute(.link, at: activeLinkInfo.localOffset, effectiveRange: nil))
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: NSRange(location: escapedPipe.location, length: 1)), 0.05)

                assertDrawn(
                    [activeHeaderInfo.fragment, activeBodyInfo.fragment, activeSecondInfo.fragment],
                    appearance: appearance
                )

                assertZeroTextKit1Fallbacks(controller, context: "pipeTable mode=\(mode) appearance=\(appearanceName.rawValue)")
            }

            let smallTable = "| A | B |\n| - | - |\n| 1 | 2 |"
            controller.loadDocument(text: smallTable, stabilize: true)
            hosted.refreshLayout()
            let row2Start = try nsRange(of: "| 1 | 2 |", in: smallTable).location
            let initialRow2 = try pipeTableRowModel(from: try XCTUnwrap(layoutFragment(atUTF16Offset: row2Start, in: controller)))
            XCTAssertEqual(initialRow2.position, .last)
            XCTAssertEqual(initialRow2.kind, .body)

            let endOffset = (smallTable as NSString).length
            controller.setSelection(NSRange(location: endOffset, length: 0))
            controller.textView.insertText("\n| 3 | 4 |", replacementRange: NSRange(location: endOffset, length: 0))
            hosted.refreshLayout()
            let updatedRow2 = try pipeTableRowModel(from: try XCTUnwrap(layoutFragment(atUTF16Offset: row2Start, in: controller)))
            XCTAssertEqual(updatedRow2.position, .middle)
            let row3Start = try nsRange(of: "| 3 | 4 |", in: controller.textView.galleyTextStorage.string).location
            let row3Model = try pipeTableRowModel(from: try XCTUnwrap(layoutFragment(atUTF16Offset: row3Start, in: controller)))
            XCTAssertEqual(row3Model.position, .last)
            XCTAssertTrue(row3Model.isActive)

            controller.textView.insertText("", replacementRange: NSRange(location: endOffset, length: 10))
            hosted.refreshLayout()
            let revertedRow2 = try pipeTableRowModel(from: try XCTUnwrap(layoutFragment(atUTF16Offset: row2Start, in: controller)))
            XCTAssertEqual(revertedRow2.position, .last)
            assertZeroTextKit1Fallbacks(controller, context: "pipeTable interactive rows mode=\(mode)")
        }
    }

    func testTier1WideMultiColumnPipeTableGridLayoutHitTestingResizeAndBitmaps() throws {
        let markdown = try String(
            contentsOf: Self.repoRootURL.appendingPathComponent("Tests/Fixtures/wide_pipe_table.md"),
            encoding: .utf8
        )
        let tableHeaderNeedle = "| PR | Title | Depends on | Branch base | Review gate | Allowed paths |"
        let expectedUTF8 = Array(markdown.utf8)

        let hosted = HostedEditor(size: NSSize(width: 1080, height: 800), chromeMode: .technicalIDE)
        defer { hosted.tearDown() }

        let controller = hosted.controller
        let theme = GalleyEditorTheme.technicalIDE
        controller.loadDocument(text: markdown, stabilize: true)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()

        XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)

        let hdrOffset = try nsRange(of: tableHeaderNeedle, in: markdown).location
        let delimOffset = try nsRange(of: "| --- | --- | --- | --- | --- | --- |", in: markdown).location
        let pr17Offset = try nsRange(of: "| `PR-17` |", in: markdown).location
        let pr18Offset = try nsRange(of: "| `PR-18` |", in: markdown).location
        let pr19Offset = try nsRange(of: "| `PR-19` |", in: markdown).location
        let pr20Offset = try nsRange(of: "| `PR-20` |", in: markdown).location

        let hdrFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: hdrOffset, in: controller))
        let delimFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: delimOffset, in: controller))
        let pr17Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: pr17Offset, in: controller))
        let pr18Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: pr18Offset, in: controller))
        let pr19Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: pr19Offset, in: controller))
        let pr20Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: pr20Offset, in: controller))

        let hdrRow = try pipeTableRowModel(from: hdrFrag)
        let delimRow = try pipeTableRowModel(from: delimFrag)
        let pr17Row = try pipeTableRowModel(from: pr17Frag)
        let pr18Row = try pipeTableRowModel(from: pr18Frag)
        let pr19Row = try pipeTableRowModel(from: pr19Frag)
        let pr20Row = try pipeTableRowModel(from: pr20Frag)

        let containerWidth = controller.textView.galleyTextContainer.size.width
        XCTAssertEqual(hdrRow.columnWidths.count, 6)
        XCTAssertEqual(hdrRow.columnWidths.reduce(0, +), hdrRow.tableWidth, accuracy: 0.01)
        XCTAssertLessThanOrEqual(hdrRow.tableWidth, containerWidth)
        XCTAssertEqual(pr17Row.columnWidths, hdrRow.columnWidths)
        XCTAssertEqual(pr19Row.columnWidths, hdrRow.columnWidths)
        XCTAssertEqual(pr20Row.columnWidths, hdrRow.columnWidths)
        XCTAssertEqual(pr20Row.bodyRowIndex, 3)

        XCTAssertLessThan(hdrRow.columnWidths[0], 140, "PR column should stay compact")
        XCTAssertLessThan(hdrRow.columnWidths[4], 140, "Review gate column should stay compact")
        XCTAssertGreaterThan(hdrRow.columnWidths[5], 200, "Allowed paths column should receive bulk width")
        XCTAssertGreaterThan(pr17Row.rowHeight, 40, "Wrapped Allowed paths row must expand vertically")
        XCTAssertGreaterThan(pr18Row.rowHeight, 40)

        XCTAssertEqual(delimRow.rowHeight, 1.0, accuracy: 0.01)
        XCTAssertLessThanOrEqual(delimFrag.layoutFragmentFrame.height, 2.0)

        let hdrFirstLine = try XCTUnwrap(hdrFrag.textLineFragments.first)
        let delimFirstLine = try XCTUnwrap(delimFrag.textLineFragments.first)
        let pr17FirstLine = try XCTUnwrap(pr17Frag.textLineFragments.first)
        let hdrBaselineY = hdrFrag.layoutFragmentFrame.minY
            + hdrFirstLine.typographicBounds.origin.y
            + hdrFirstLine.glyphOrigin.y
        let delimBaselineY = delimFrag.layoutFragmentFrame.minY
            + delimFirstLine.typographicBounds.origin.y
            + delimFirstLine.glyphOrigin.y
        let pr17BaselineLocalY = pr17FirstLine.typographicBounds.origin.y + pr17FirstLine.glyphOrigin.y
        XCTAssertGreaterThanOrEqual(
            delimBaselineY - hdrBaselineY,
            11.0,
            "Header line number must clear delimiter line number without gutter overlap"
        )
        XCTAssertLessThan(
            pr17BaselineLocalY,
            30.0,
            "Multi-line body row line number must stay top-aligned with first text line"
        )
        XCTAssertEqual(
            pr17Frag.layoutFragmentFrame.height,
            pr17Row.rowHeight,
            accuracy: 0.5
        )

        let origin = controller.textView.textContainerOrigin
        var colX: CGFloat = 0
        let clickY = origin.y + pr18Frag.layoutFragmentFrame.minY + min(20, pr18Frag.layoutFragmentFrame.height * 0.5)
        for col in 0..<4 {
            let colWidth = pr18Row.columnWidths[col]
            let viewPoint = NSPoint(x: origin.x + colX + min(colWidth * 0.5, theme.tableCellHorizontalPadding + 14), y: clickY)
            let hitOffset = try XCTUnwrap(controller.hitTestUTF16Offset(atViewPoint: viewPoint))
            let expectedRange = pr18Row.cells[col].sourceContentRange
            XCTAssertGreaterThanOrEqual(hitOffset, expectedRange.lowerBound.rawValue, "col \(col) hit below cell start")
            XCTAssertLessThanOrEqual(hitOffset, expectedRange.upperBound.rawValue, "col \(col) hit above cell end")
            colX += colWidth
        }

        let col2ClickViewPoint = NSPoint(
            x: origin.x + pr18Row.columnWidths[0] + pr18Row.columnWidths[1] + theme.tableCellHorizontalPadding + 8,
            y: clickY
        )
        let col2WindowPoint = controller.textView.convert(col2ClickViewPoint, to: nil)
        let clickEvent = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: col2WindowPoint,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: hosted.window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1.0
            )
        )
        let releaseEvent = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: col2WindowPoint,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: hosted.window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 0
            )
        )
        XCTAssertTrue(EditorHarness.waitUntilQueueKeepsPlace(of: releaseEvent))
        NSApp.postEvent(releaseEvent, atStart: true)
        controller.textView.mouseDown(with: clickEvent)
        hosted.refreshLayout()
        let clickedCaret = controller.textView.selectedRange().location
        let expectedCol2Range = pr18Row.cells[2].sourceContentRange
        XCTAssertGreaterThanOrEqual(clickedCaret, expectedCol2Range.lowerBound.rawValue)
        XCTAssertLessThanOrEqual(clickedCaret, expectedCol2Range.upperBound.rawValue)
        XCTAssertTrue(try pipeTableRowModel(from: try XCTUnwrap(layoutFragment(atUTF16Offset: pr18Offset, in: controller))).isActive)
        XCTAssertFalse(try pipeTableRowModel(from: try XCTUnwrap(layoutFragment(atUTF16Offset: pr17Offset, in: controller))).isActive)

        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let freshHdrFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: hdrOffset, in: controller))
        let freshDelimFrag = try XCTUnwrap(layoutFragment(atUTF16Offset: delimOffset, in: controller))
        let freshPr17Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: pr17Offset, in: controller))
        let freshPr18Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: pr18Offset, in: controller))
        let lightTable = Shot(of: [freshHdrFrag, freshDelimFrag, freshPr17Frag, freshPr18Frag], appearance: light)
        let darkTable = Shot(of: [freshHdrFrag, freshDelimFrag, freshPr17Frag, freshPr18Frag], appearance: dark)
        let ground = lightTable.color(lightTable.width / 2, lightTable.height / 2)
        let darkGround = darkTable.color(darkTable.width / 2, darkTable.height / 2)
        XCTAssertGreaterThan(Shot.contrast(ground, darkGround), 10, "Expected a light and a dark table")

        controller.setSelection(NSRange(location: pr19Offset + 2, length: 0))
        hosted.refreshLayout()
        let revealedHdr = try pipeTableRowModel(from: try XCTUnwrap(layoutFragment(atUTF16Offset: hdrOffset, in: controller)))
        let revealedPr19Info = try paragraphAttributedString(atUTF16Offset: pr19Offset, in: controller)
        let revealedPr19 = try pipeTableRowModel(from: revealedPr19Info.fragment)
        let revealedPr20 = try pipeTableRowModel(from: try XCTUnwrap(layoutFragment(atUTF16Offset: pr20Offset, in: controller)))
        XCTAssertFalse(revealedHdr.isActive)
        XCTAssertTrue(revealedPr19.isActive)
        XCTAssertFalse(revealedPr20.isActive)
        XCTAssertEqual(revealedPr19Info.paragraph.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, theme.tableFont)
        XCTAssertEqual(revealedPr19Info.paragraph.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, theme.revealedDelimiterColor)

        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()
        let wideTableWidth = hdrRow.tableWidth
        let widePr17Height = pr17Row.rowHeight

        hosted.window.setContentSize(NSSize(width: 720, height: 800))
        hosted.refreshLayout()
        let narrowContainerWidth = controller.textView.galleyTextContainer.size.width
        let narrowPr17Frag = try XCTUnwrap(layoutFragment(atUTF16Offset: pr17Offset, in: controller))
        let narrowPr17Row = try pipeTableRowModel(from: narrowPr17Frag)
        XCTAssertLessThan(narrowPr17Row.tableWidth, wideTableWidth)
        XCTAssertLessThanOrEqual(narrowPr17Row.tableWidth, narrowContainerWidth)
        XCTAssertEqual(narrowPr17Row.columnWidths.reduce(0, +), narrowPr17Row.tableWidth, accuracy: 0.01)
        XCTAssertGreaterThan(narrowPr17Row.rowHeight, widePr17Height)

        XCTAssertEqual(Array(controller.textView.galleyTextStorage.string.utf8), expectedUTF8)
        assertZeroTextKit1Fallbacks(controller, context: "wide 6-column table after reveal and resize")
    }

    private static let shortTableMarkdown = """
    # Table

    | Name | Notes | Status |
    | --- | --- | --- |
    | First | Some words that wrap once the column gets narrow | Done |
    | Second | Some words that wrap once the column gets narrow | Open |

    """

    private static let tallTableMarkdown = shortTableMarkdown
        + (0..<60).map { "| Row \($0) | Some words that wrap once the column gets narrow | Open |\n" }.joined()

    private func scrollToTop(_ hosted: HostedEditor) {
        let scrollView = hosted.controller.scrollView
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        hosted.refreshLayout()
    }

    private func assertVisibleBlocksFillTextColumn(
        _ hosted: HostedEditor,
        scrollerVisible: Bool,
        minimumBlocks: Int = 4,
        _ context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let textView = hosted.controller.textView
        XCTAssertEqual(
            hosted.controller.scrollView.verticalScroller?.isHidden,
            !scrollerVisible,
            "\(context): scroller visibility",
            file: file,
            line: line
        )
        let columnWidth = textView.galleyTextContainer.size.width
        let visible = textView.visibleRect.offsetBy(dx: -textView.textContainerOrigin.x, dy: -textView.textContainerOrigin.y)
        var blocks = 0
        textView.galleyTextLayoutManager.enumerateTextLayoutFragments(from: nil, options: []) { fragment in
            if let fragment = fragment as? GalleyLayoutFragment,
               fragment.decoration.blockSurface != nil,
               fragment.layoutFragmentFrame.intersects(visible)
            {
                blocks += 1
                XCTAssertEqual(
                    fragment.layoutFragmentFrame.minX + fragment.renderingSurfaceBounds.maxX,
                    columnWidth,
                    accuracy: 1.0,
                    "\(context): painted right edge",
                    file: file,
                    line: line
                )
            }
            return true
        }
        XCTAssertGreaterThanOrEqual(blocks, minimumBlocks, "\(context): blocks on screen", file: file, line: line)
    }

    func testTypingAnEmptyRowKeepsTheTableAndTheTextBelowIt() throws {
        let hosted = HostedEditor(chromeMode: .technicalIDE)
        defer { hosted.tearDown() }
        let controller = hosted.controller
        let table = "| Name | Role |\n|---|---|\n| Ann | Lead |"
        controller.loadDocument(text: "# Top\n\n\(table)\n\n## After\n\n| K | V |\n|---|---|\n| a | b |\n\n## Last\n")
        let rowEnd = try nsRange(of: "| Lead |", in: controller.textView.galleyTextStorage.string)
        controller.setSelection(NSRange(location: NSMaxRange(rowEnd), length: 0))
        hosted.refreshLayout()

        for (key, rows) in [("\n", 3), ("|", 4), (" ", 4), (" ", 4), ("|", 4), (" ", 4), (" ", 4), ("|", 4)] {
            controller.textView.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0))
            hosted.refreshLayout()
            let typed = controller.textView.galleyTextStorage.string
            XCTAssertEqual(controller.documentState.currentPlan.pipeTables.map(\.rows.count), [rows, 3], typed)
            XCTAssertEqual(
                DocumentSymbolExtractor.extract(from: controller.documentState.engine).map(\.title),
                ["Top", "After", "Last"],
                typed
            )
        }
    }

    func testNoKeyOfANewRowTakesAnotherRowOutOfTheTable() throws {
        let hosted = HostedEditor(chromeMode: .technicalIDE)
        defer { hosted.tearDown() }
        let controller = hosted.controller
        let piped = (table: "| Name | Role |\n|---|---|\n| Ann | Lead |\n| Bob | Dev |", rows: ["| Cy | 1 |", "||", "| - |"])
        let open = (table: "Name|Role\n---|---\nAnn|Lead\nBob|Dev", rows: ["Cy|1", "|1", "12|Cy"])
        for (table, rows) in [piped, open] {
            for (first, rest) in [("", ""), ("> ", "> "), ("- ", "  ")] {
                for (row, above) in rows.flatMap({ [($0, "Lead"), ($0, "Dev")] }) {
                    let lines = first + table.replacingOccurrences(of: "\n", with: "\n" + rest)
                    controller.loadDocument(text: "# Top\n\n\(lines)\n\nAfter\n")
                    let string = controller.textView.galleyTextStorage.string as NSString
                    let lineEnd = NSMaxRange(string.lineRange(for: string.range(of: above))) - 1
                    controller.setSelection(NSRange(location: lineEnd, length: 0))
                    for key in ["\n" + rest] + row.map(String.init) {
                        controller.textView.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0))
                        hosted.refreshLayout()
                        // The empty line right after Return ends the table, as in any Markdown.
                        if key != "\n" + rest {
                            let counts = controller.documentState.currentPlan.pipeTables.map(\.rows.count)
                            XCTAssertEqual(counts, [5], controller.textView.galleyTextStorage.string)
                        }
                    }
                }
            }
        }
    }

    func testTypingAWholeTableInAnEmptyDocumentNeverLosesARow() throws {
        let hosted = HostedEditor(chromeMode: .technicalIDE)
        defer { hosted.tearDown() }
        let controller = hosted.controller
        for table in [
            ["| Name | Role |", "| --- | --- |", "| Ann | Lead |", "| Bob |  |"],
            ["Name | Role", "--- | ---", "Ann | Lead", "Bob | Dev"]
        ] {
            for (first, rest) in [("", ""), ("> ", "> "), ("- ", "  ")] {
                controller.loadDocument(text: "")
                var rows = 0
                for (index, line) in table.enumerated() {
                    for key in [index == 0 ? first : "\n" + rest] + line.map(String.init) where !key.isEmpty {
                        controller.textView.insertText(key, replacementRange: NSRange(location: NSNotFound, length: 0))
                        hosted.refreshLayout()
                        let tables = controller.documentState.currentPlan.pipeTables.map(\.rows.count)
                        let typed = controller.textView.galleyTextStorage.string
                        XCTAssertLessThanOrEqual(tables.count, 1, typed)
                        XCTAssertGreaterThanOrEqual(tables.first ?? 0, rows, typed)
                        rows = tables.first ?? 0
                    }
                }
                XCTAssertEqual(rows, 4)
            }
        }
    }

    func testTextAfterACodeBlockInAListIsNotDrawnAsCode() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let hosted = HostedEditor(chromeMode: mode)
            defer { hosted.tearDown() }
            let controller = hosted.controller
            controller.loadDocument(text: "Top\n\n- item\n\n  ```sh\n  run\n  ```\n  **after** the block\n")
            hosted.refreshLayout()
            let text = controller.textView.galleyTextStorage.string
            let codeRange = try nsRange(of: "run", in: text)
            let code = try XCTUnwrap(layoutFragment(atUTF16Offset: codeRange.location, in: controller))
            XCTAssertNotNil(code.decoration.fencedCodeChrome, "\(mode)")
            let afterRange = try nsRange(of: "**after**", in: text)
            let after = try XCTUnwrap(layoutFragment(atUTF16Offset: afterRange.location, in: controller))
            XCTAssertNil(after.decoration.fencedCodeChrome, "\(mode)")
        }
    }

    func testTablesFillTextColumnWhenAlwaysVisibleScrollerAppearsAndDisappears() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let hosted = HostedEditor(chromeMode: mode)
            defer { hosted.tearDown() }
            let controller = hosted.controller
            controller.scrollView.scrollerStyle = .legacy

            controller.loadDocument(text: Self.tallTableMarkdown)
            assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: true, "\(mode) tall document, first layout")
            hosted.refreshLayout()
            assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: true, "\(mode) tall document")

            controller.loadDocument(text: Self.shortTableMarkdown)
            assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: false, "\(mode) short document, first layout")
            hosted.refreshLayout()
            assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: false, "\(mode) short document")

            for (text, scrollerVisible) in [(Self.tallTableMarkdown, true), (Self.shortTableMarkdown, false)] {
                let url = URL(fileURLWithPath: "/nonexistent/table.md")
                controller.applyCleanAutoReload(
                    DocumentSnapshot(
                        url: url,
                        canonicalPath: CanonicalFilePath(url: url),
                        text: text,
                        metadata: DocumentMetadata(),
                        identity: FileIdentity(inode: 1, sha256: FileIdentity.sha256(of: Data(text.utf8)))
                    )
                )
                hosted.refreshLayout()
                assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: scrollerVisible, "\(mode) reload from disk")
            }
            assertZeroTextKit1Fallbacks(controller, context: "always-visible scroller \(mode)")
        }
    }

    func testTableAboveALongPasteFillsTextColumnAfterScrollingBack() throws {
        let hosted = HostedEditor()
        defer { hosted.tearDown() }
        let controller = hosted.controller
        controller.scrollView.scrollerStyle = .legacy
        controller.loadDocument(text: Self.shortTableMarkdown)
        hosted.refreshLayout()
        assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: false, "before paste")

        let end = controller.textView.galleyTextStorage.length
        let paste = String(repeating: "\n", count: 120)
        controller.textView.insertText(paste, replacementRange: NSRange(location: end, length: 0))
        hosted.refreshLayout()
        scrollToTop(hosted)
        assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: true, "after paste")

        controller.textView.insertText("", replacementRange: NSRange(location: end, length: (paste as NSString).length))
        hosted.refreshLayout()
        scrollToTop(hosted)
        assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: false, "after deleting the paste")
    }

    func testTablesFillTextColumnWhenWindowResizesDuringDocumentSync() throws {
        for (text, scrollerVisible) in [(Self.tallTableMarkdown, true), (Self.shortTableMarkdown, false)] {
            let hosted = HostedEditor()
            defer { hosted.tearDown() }
            let controller = hosted.controller
            controller.scrollView.scrollerStyle = .legacy
            controller.loadDocument(text: Self.shortTableMarkdown)
            hosted.refreshLayout()

            var phaseDuringResize: EditorSyncPhase?
            let window = hosted.window
            let token = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification,
                object: controller.textView.galleyTextStorage,
                queue: nil
            ) { _ in
                MainActor.assumeIsolated {
                    if phaseDuringResize == nil {
                        phaseDuringResize = controller.syncPhase
                        window.setContentSize(NSSize(width: 760, height: 720))
                    }
                }
            }
            controller.loadDocument(text: text)
            NotificationCenter.default.removeObserver(token)
            XCTAssertEqual(phaseDuringResize, .replacingDocument)
            hosted.refreshLayout()
            XCTAssertLessThan(controller.textView.galleyTextContainer.size.width, 700)
            assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: scrollerVisible, "resized during sync")
        }
    }

    func testCodeFrontmatterAndRulesFillTextColumnAfterWindowResize() throws {
        let hosted = HostedEditor()
        defer { hosted.tearDown() }
        hosted.controller.scrollView.scrollerStyle = .legacy
        hosted.controller.loadDocument(text: "---\ntitle: x\n---\n\n```swift\nlet a = 1\n```\n\n---\n\n" + Self.shortTableMarkdown)
        hosted.refreshLayout()
        assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: false, minimumBlocks: 9, "initial size")

        for width in [760.0, 1000.0] {
            hosted.window.setContentSize(NSSize(width: width, height: 720))
            hosted.refreshLayout()
            assertVisibleBlocksFillTextColumn(hosted, scrollerVisible: false, minimumBlocks: 9, "width \(width)")
        }
    }

    func testTier1YAMLAndTOMLFrontmatterRenderingAndStrictIsolation() throws {
        let yamlDoc = """
        ---
        title: **Literal Bold**
        url: <https://example.com>
        escaped: \\*raw\\*
        ---

        Body **bold** text
        """
        let tomlDoc = """
        +++
        title = "**Literal**"
        [author]
        name = "<user@example.com>"
        +++

        Body *italic* text
        """

        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            let hosted = HostedEditor(chromeMode: mode)
            defer { hosted.tearDown() }

            let controller = hosted.controller
            let theme = GalleyEditorTheme.theme(for: mode)

            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                hosted.window.appearance = appearance

                controller.loadDocument(text: yamlDoc, stabilize: true)
                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()

                let yamlTitle = try nsRange(of: "title", in: yamlDoc)
                let yamlLiteralStars = try nsRange(of: "**Literal Bold**", in: yamlDoc)
                let yamlAutolink = try nsRange(of: "<https://example.com>", in: yamlDoc)
                let yamlClose = try nsRange(of: "\n---\n", in: yamlDoc)
                let yamlBodyStars = try nsRange(of: "**bold**", in: yamlDoc)

                let yOpen = try paragraphAttributedString(atUTF16Offset: 0, in: controller)
                let yTitle = try paragraphAttributedString(atUTF16Offset: yamlTitle.location, in: controller)
                let yLiteral = try paragraphAttributedString(atUTF16Offset: yamlLiteralStars.location, in: controller)
                let yClose = try paragraphAttributedString(atUTF16Offset: yamlClose.location + 1, in: controller)

                XCTAssertEqual(yOpen.fragment.decoration.blockSurface, .frontmatter(position: .first, kind: .yaml))
                XCTAssertEqual(yTitle.fragment.decoration.blockSurface, .frontmatter(position: .middle, kind: .yaml))
                XCTAssertEqual(yClose.fragment.decoration.blockSurface, .frontmatter(position: .last, kind: .yaml))
                XCTAssertEqual(yOpen.fragment.topMargin, theme.frontmatterVerticalPadding)
                XCTAssertEqual(yClose.fragment.bottomMargin, theme.frontmatterVerticalPadding)

                XCTAssertEqual(yOpen.paragraph.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, theme.frontmatterFenceColor)
                XCTAssertEqual(yClose.paragraph.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, theme.frontmatterFenceColor)
                XCTAssertEqual(yTitle.paragraph.attribute(.font, at: yTitle.localOffset, effectiveRange: nil) as? NSFont, theme.frontmatterKeyFont)
                XCTAssertEqual(yTitle.paragraph.attribute(.foregroundColor, at: yTitle.localOffset, effectiveRange: nil) as? NSColor, theme.frontmatterKeyColor)

                XCTAssertEqual(yLiteral.paragraph.attribute(.font, at: yLiteral.localOffset, effectiveRange: nil) as? NSFont, theme.frontmatterFont)
                XCTAssertEqual(yLiteral.paragraph.attribute(.foregroundColor, at: yLiteral.localOffset, effectiveRange: nil) as? NSColor, theme.frontmatterTextColor)
                XCTAssertGreaterThan(controller.concealedWidth(for: NSRange(location: yamlLiteralStars.location, length: 2)), 4.0)
                XCTAssertGreaterThan(controller.concealedWidth(for: NSRange(location: yamlAutolink.location, length: 1)), 2.0)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: NSRange(location: yamlBodyStars.location, length: 2)), 0.05)

                assertDrawn([yOpen.fragment, yTitle.fragment, yClose.fragment], appearance: appearance)

                controller.loadDocument(text: tomlDoc, stabilize: true)
                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()

                let tomlSection = try nsRange(of: "[author]", in: tomlDoc)
                let tomlLiteral = try nsRange(of: "**Literal**", in: tomlDoc)
                let tomlClose = try nsRange(of: "\n+++\n", in: tomlDoc)
                let tomlBodyItal = try nsRange(of: "*italic*", in: tomlDoc)

                let tOpen = try paragraphAttributedString(atUTF16Offset: 0, in: controller)
                let tSection = try paragraphAttributedString(atUTF16Offset: tomlSection.location, in: controller)
                let tClose = try paragraphAttributedString(atUTF16Offset: tomlClose.location + 1, in: controller)

                XCTAssertEqual(tOpen.fragment.decoration.blockSurface, .frontmatter(position: .first, kind: .toml))
                XCTAssertEqual(tSection.fragment.decoration.blockSurface, .frontmatter(position: .middle, kind: .toml))
                XCTAssertEqual(tClose.fragment.decoration.blockSurface, .frontmatter(position: .last, kind: .toml))
                XCTAssertEqual(tSection.paragraph.attribute(.font, at: tSection.localOffset, effectiveRange: nil) as? NSFont, theme.frontmatterKeyFont)
                XCTAssertEqual(tSection.paragraph.attribute(.foregroundColor, at: tSection.localOffset, effectiveRange: nil) as? NSColor, theme.frontmatterKeyColor)
                XCTAssertGreaterThan(controller.concealedWidth(for: NSRange(location: tomlLiteral.location, length: 2)), 4.0)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: NSRange(location: tomlBodyItal.location, length: 1)), 0.05)

                assertDrawn([tOpen.fragment, tSection.fragment, tClose.fragment], appearance: appearance)

                assertZeroTextKit1Fallbacks(controller, context: "frontmatter mode=\(mode) appearance=\(appearanceName.rawValue)")
            }
        }
    }

    func testTier1AutolinksAndBackslashEscapesRenderingAndReveal() throws {
        let markdown = "Visit <https://example.com/docs> or <user@example.com> with \\* and \\[ and \\_ end."

        for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
            let hosted = HostedEditor(chromeMode: mode)
            defer { hosted.tearDown() }

            let controller = hosted.controller
            let theme = GalleyEditorTheme.theme(for: mode)
            controller.loadDocument(text: markdown, stabilize: true)

            for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                hosted.window.appearance = appearance
                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()

                let uriFull = try nsRange(of: "<https://example.com/docs>", in: markdown)
                let uriOpen = NSRange(location: uriFull.location, length: 1)
                let uriClose = NSRange(location: NSMaxRange(uriFull) - 1, length: 1)
                let emailFull = try nsRange(of: "<user@example.com>", in: markdown)
                let emailOpen = NSRange(location: emailFull.location, length: 1)
                let emailClose = NSRange(location: NSMaxRange(emailFull) - 1, length: 1)
                let escStar = try nsRange(of: "\\*", in: markdown)
                let escBracket = try nsRange(of: "\\[", in: markdown)
                let escUnder = try nsRange(of: "\\_", in: markdown)

                XCTAssertLessThanOrEqual(controller.concealedWidth(for: uriOpen), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: uriClose), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: emailOpen), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: emailClose), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: NSRange(location: escStar.location, length: 1)), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: NSRange(location: escBracket.location, length: 1)), 0.05)
                XCTAssertLessThanOrEqual(controller.concealedWidth(for: NSRange(location: escUnder.location, length: 1)), 0.05)

                let uriInfo = try paragraphAttributedString(atUTF16Offset: uriFull.location + 2, in: controller)
                XCTAssertEqual(uriInfo.paragraph.attribute(.foregroundColor, at: uriInfo.localOffset, effectiveRange: nil) as? NSColor, theme.linkColor)
                XCTAssertEqual(uriInfo.paragraph.attribute(.underlineStyle, at: uriInfo.localOffset, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
                XCTAssertNil(uriInfo.paragraph.attribute(.link, at: uriInfo.localOffset, effectiveRange: nil))

                let emailInfo = try paragraphAttributedString(atUTF16Offset: emailFull.location + 2, in: controller)
                XCTAssertEqual(emailInfo.paragraph.attribute(.foregroundColor, at: emailInfo.localOffset, effectiveRange: nil) as? NSColor, theme.linkColor)
                XCTAssertEqual(emailInfo.paragraph.attribute(.underlineStyle, at: emailInfo.localOffset, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
                XCTAssertNil(emailInfo.paragraph.attribute(.link, at: emailInfo.localOffset, effectiveRange: nil))

                XCTAssertGreaterThan(controller.concealedWidth(for: NSRange(location: escStar.location + 1, length: 1)), 2.0)

                controller.setSelection(NSRange(location: uriFull.location + 4, length: 0))
                hosted.refreshLayout()
                XCTAssertGreaterThan(controller.concealedWidth(for: uriOpen), 2.0)
                XCTAssertGreaterThan(controller.concealedWidth(for: uriClose), 2.0)

                controller.setSelection(NSRange(location: escStar.location + 1, length: 0))
                hosted.refreshLayout()
                XCTAssertGreaterThan(controller.concealedWidth(for: NSRange(location: escStar.location, length: 1)), 2.0)

                assertZeroTextKit1Fallbacks(controller, context: "autolinks/escapes mode=\(mode) appearance=\(appearanceName.rawValue)")
            }
        }
    }

    func testTier1SymmetricNavigationAccessibilityAdaptiveColorsAndZeroScrollJump() throws {
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let theme = GalleyEditorTheme.technicalIDE
        let newColorTokens: [(String, NSColor)] = [
            ("listBulletColor", theme.listBulletColor),
            ("listMarkerColor", theme.listMarkerColor),
            ("checkboxBorderColor", theme.checkboxBorderColor),
            ("checkboxUncheckedFillColor", theme.checkboxUncheckedFillColor),
            ("checkboxCheckedFillColor", theme.checkboxCheckedFillColor),
            ("checkboxCheckmarkColor", theme.checkboxCheckmarkColor),
            ("completedTaskTextColor", theme.completedTaskTextColor),
            ("thematicBreakColor", theme.thematicBreakColor),
            ("tableBackgroundColor", theme.tableBackgroundColor),
            ("tableAltRowBackgroundColor", theme.tableAltRowBackgroundColor),
            ("tableHeaderBackgroundColor", theme.tableHeaderBackgroundColor),
            ("tableBorderColor", theme.tableBorderColor),
            ("tableHeaderBorderColor", theme.tableHeaderBorderColor),
            ("tableGridLineColor", theme.tableGridLineColor),
            ("tableActiveRowBackgroundColor", theme.tableActiveRowBackgroundColor),
            ("tableDelimiterColor", theme.tableDelimiterColor),
            ("frontmatterBackgroundColor", theme.frontmatterBackgroundColor),
            ("frontmatterBorderColor", theme.frontmatterBorderColor),
            ("frontmatterFenceColor", theme.frontmatterFenceColor),
            ("frontmatterKeyColor", theme.frontmatterKeyColor),
            ("frontmatterTextColor", theme.frontmatterTextColor),
        ]
        for (name, color) in newColorTokens {
            let lightRGB = color.resolvedColor(for: light)
            let darkRGB = color.resolvedColor(for: dark)
            XCTAssertNotEqual(
                lightRGB,
                darkRGB,
                "Adaptive token GalleyEditorTheme.\(name) must differ between Light and Dark"
            )
        }

        let hosted = HostedEditor(chromeMode: .monospaceWriter)
        defer { hosted.tearDown() }
        let controller = hosted.controller
        let textView = controller.textView
        let navigator = controller.atomicNavigator

        let navSamples = [
            "a\n- **bold**\nb",
            "a\n- [x] task\nb",
            "a\n---\nb",
            "see <https://example.com> now",
            "a \\* b \\[ c \\_ d",
            "| **hi** | a \\| b |\n| - | - |\n| 1 | 2 |",
        ]

        for sample in navSamples {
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
                XCTAssertLessThan(prev.location, cursor, "Atomic backward stalled at \(cursor) in '\(sample)'")
                XCTAssertFalse(
                    isStrictlyInsideAnyRange(prev.location, ranges: hidden),
                    "Atomic backward landed inside concealed delimiter at \(prev.location) in '\(sample)'"
                )
                cursor = prev.location
                atomicBackward.append(cursor)
            }
            XCTAssertEqual(atomicForward, atomicBackward.reversed(), "Atomic stepping asymmetric on '\(sample)'")

            controller.setSelection(NSRange(location: 0, length: 0))
            hosted.refreshLayout()
            var liveForward = [0]
            while textView.selectedRange().location < total {
                let before = textView.selectedRange().location
                textView.moveRight(nil)
                let after = textView.selectedRange().location
                XCTAssertGreaterThan(after, before, "moveRight stalled at \(before) in '\(sample)'")
                liveForward.append(after)
            }

            var liveBackward = [total]
            while textView.selectedRange().location > 0 {
                let before = textView.selectedRange().location
                textView.moveLeft(nil)
                let after = textView.selectedRange().location
                XCTAssertLessThan(after, before, "moveLeft stalled at \(before) in '\(sample)'")
                liveBackward.append(after)
            }
            XCTAssertEqual(liveForward, liveBackward.reversed(), "Live moveRight/moveLeft asymmetric on '\(sample)'")
        }

        let axDoc = """
        ---
        title: **Raw Frontmatter**
        ---

        - Bullet item
        1. Ordered item
        - [ ] Open task
        - [x] Done task

        ---

        Visit <https://example.com> and <user@example.com> with \\*escaped\\*.
        """
        let expectedAXUTF8 = Array(axDoc.utf8)
        controller.loadDocument(text: axDoc, stabilize: true)
        controller.setSelection(NSRange(location: 0, length: 0))
        hosted.refreshLayout()

        let axValue = try XCTUnwrap(textView.accessibilityValue())
        XCTAssertEqual(textView.accessibilityNumberOfCharacters(), axValue.utf16.count)
        XCTAssertEqual(Array(textView.galleyTextStorage.string.utf8), expectedAXUTF8)
        XCTAssertTrue(axValue.contains("title: **Raw Frontmatter**"))
        XCTAssertTrue(axValue.contains("\nBullet item\n"))
        XCTAssertTrue(axValue.contains("\n1. Ordered item\n"))
        XCTAssertTrue(axValue.contains("\nOpen task\n"))
        XCTAssertTrue(axValue.contains("\nDone task\n"))
        XCTAssertTrue(axValue.contains("Visit https://example.com and user@example.com with *escaped*."))
        XCTAssertFalse(axValue.contains("- [ ]"))
        XCTAssertFalse(axValue.contains("- [x]"))
        XCTAssertFalse(axValue.contains("<https://example.com>"))
        XCTAssertFalse(axValue.contains("\\*escaped"))

        let axSliceRange = try nsRange(of: "Visit https://example.com and user@example.com with *escaped*.", in: axValue)
        XCTAssertEqual(
            textView.accessibilityString(for: axSliceRange),
            "Visit https://example.com and user@example.com with *escaped*."
        )
        XCTAssertEqual(
            textView.accessibilityAttributedString(for: axSliceRange)?.string,
            "Visit https://example.com and user@example.com with *escaped*."
        )

        var scrollLines: [String] = []
        for idx in 0..<110 {
            switch idx {
            case 42:
                scrollLines.append("- List line item")
            case 44:
                scrollLines.append("- [ ] Task line item")
            case 46:
                scrollLines.append("---")
            case 48:
                scrollLines.append("Link <https://example.com> inline.")
            case 50:
                scrollLines.append("Escaped \\*star\\* inline.")
            default:
                scrollLines.append("Filler line \(idx) with steady prose.")
            }
        }
        let scrollDoc = scrollLines.joined(separator: "\n") + "\n"
        controller.loadDocument(text: scrollDoc, stabilize: true)
        hosted.refreshLayout()

        let outsideLine = try nsRange(of: "Filler line 40", in: scrollDoc).location
        let toggleTargets: [(label: String, needle: String, offsetDelta: Int)] = [
            ("list_marker", "- List line item", 0),
            ("task_checkbox", "- [ ] Task line item", 3),
            ("thematic_break", "\n---\n", 2),
            ("autolink", "<https://example.com>", 4),
            ("backslash_escape", "\\*star", 1),
        ]

        let anchorRect = try XCTUnwrap(controller.selectionFrames(for: NSRange(location: outsideLine, length: 1)).first)
        let targetScrollY = max(250, floor(anchorRect.minY - 120))
        controller.scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetScrollY))
        controller.scrollView.reflectScrolledClipView(controller.scrollView.contentView)
        hosted.refreshLayout()

        let lineBelow = try nsRange(of: "Filler line 51 ", in: scrollDoc).location
        for target in toggleTargets {
            let match = try nsRange(of: target.needle, in: scrollDoc)
            let insideOffset = match.location + target.offsetDelta

            controller.setSelection(NSRange(location: outsideLine, length: 0))
            hosted.refreshLayout()

            for iteration in 0..<10 {
                let beforeRevealY = try controller.heightOnScreen(ofLineAt: lineBelow)
                controller.setSelection(NSRange(location: insideOffset, length: 0))
                hosted.refreshLayout()
                let afterRevealY = try controller.heightOnScreen(ofLineAt: lineBelow)
                XCTAssertEqual(
                    abs(afterRevealY - beforeRevealY),
                    0.0,
                    "\(target.label) reveal iteration \(iteration) jumped by \(afterRevealY - beforeRevealY)pt"
                )

                let beforeCollapseY = try controller.heightOnScreen(ofLineAt: lineBelow)
                controller.setSelection(NSRange(location: outsideLine, length: 0))
                hosted.refreshLayout()
                let afterCollapseY = try controller.heightOnScreen(ofLineAt: lineBelow)
                XCTAssertEqual(
                    abs(afterCollapseY - beforeCollapseY),
                    0.0,
                    "\(target.label) collapse iteration \(iteration) jumped by \(afterCollapseY - beforeCollapseY)pt"
                )
            }
        }

        for switchIter in 0..<4 {
            hosted.window.appearance = (switchIter % 2 == 0) ? light : dark
            hosted.refreshLayout()
            assertZeroTextKit1Fallbacks(controller, context: "Tier 1 Light/Dark switch \(switchIter)")
        }
    }

    func testTier1CombinedFixtureSweepSaveAndGitDiffExitCode() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-pr19-save-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        func runGit(_ arguments: [String]) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = tempDir
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }

        let combinedFixture = """
        ---
        title: Galley Tier 1 Round-Trip
        url: https://galley.dev/v1.1
        tags: [markdown, textkit2]
        ---

        # Tier 1 Round-Trip

        Autolinks <https://galley.dev/docs> and <team@galley.dev> with literal \\* asterisk, \\[brackets\\], and \\\\ slash.

        ---

        - Top bullet with **bold** and `code`
          * Nested bullet with *italic*
            + Deep bullet
          1. Ordered item one
          2) Ordered item two
        - [x] Checked **bold** task
        - [ ] Open task with <https://example.org>

        | Col A | Col B | Col C |
        | :--- | :---: | ---: |
        | Alpha | `beta` | **gamma** |
        | Escaped \\| pipe | <https://galley.dev> | ~~del~~ |
        """

        let tomlFixture = """
        +++
        title = "TOML Round-Trip"
        draft = false
        +++

        > - Quoted item
        > - [x] Quoted done task
        >
        > | Key | Value |
        > | --- | --- |
        > | Mode | Native |

        ***

        1. [ ] Ordered open task
        2. [x] Ordered done task
        """

        let fixtures: [(name: String, content: String)] = [
            ("tier1_combined.md", combinedFixture),
            ("tier1_toml.md", tomlFixture),
            ("showcase_sample.md", try loadCorpusMarkdown("showcase_sample.md")),
            ("gfm_edge_cases.md", try loadCorpusMarkdown("gfm_edge_cases.md")),
        ]

        var writtenFiles: [(url: URL, originalBytes: Data)] = []
        for item in fixtures {
            let fileURL = tempDir.appendingPathComponent(item.name)
            let bytes = Data(item.content.utf8)
            try bytes.write(to: fileURL)
            writtenFiles.append((fileURL, bytes))
        }

        XCTAssertEqual(try runGit(["init", "-q", "-b", "main"]), 0)
        XCTAssertEqual(try runGit(["add", "."]), 0)
        XCTAssertEqual(
            try runGit(["-c", "user.name=Galley Test", "-c", "user.email=test@galley.local", "commit", "-q", "-m", "Init"]),
            0
        )

        let hosted = HostedEditor(chromeMode: .technicalIDE)
        defer { hosted.tearDown() }
        let controller = hosted.controller

        for entry in writtenFiles {
            try controller.loadFile(at: entry.url)
            hosted.refreshLayout()
            XCTAssertEqual(Data(controller.textView.galleyTextStorage.string.utf8), entry.originalBytes)

            for mode in [EditorChromeMode.technicalIDE, EditorChromeMode.monospaceWriter] {
                controller.setChromeMode(mode)
                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()

                let spans = controller.documentState.currentPlan.concealedSpans
                for span in spans {
                    let mid = span.ownerNodeRange.lowerBound.rawValue + max(1, span.ownerNodeRange.length / 2)
                    controller.setSelection(NSRange(location: mid, length: 0))
                    hosted.refreshLayout()
                    XCTAssertEqual(Data(controller.textView.galleyTextStorage.string.utf8), entry.originalBytes)
                }

                controller.setSelection(NSRange(location: 0, length: 0))
                hosted.refreshLayout()
                assertZeroTextKit1Fallbacks(controller, context: "round-trip sweep \(entry.url.lastPathComponent) \(mode)")
            }

            let inodeBefore = (try FileManager.default.attributesOfItem(atPath: entry.url.path)[.systemFileNumber] as? NSNumber)?.uint64Value
            let saveResult = try await controller.saveDocument()
            let inodeAfter = (try FileManager.default.attributesOfItem(atPath: entry.url.path)[.systemFileNumber] as? NSNumber)?.uint64Value
            XCTAssertNotEqual(inodeBefore, inodeAfter, "Expected atomic save to replace inode for \(entry.url.lastPathComponent)")
            XCTAssertEqual(saveResult.identity.inode, inodeAfter)
            XCTAssertEqual(try Data(contentsOf: entry.url), entry.originalBytes)
        }

        XCTAssertEqual(try runGit(["diff", "--exit-code"]), 0)
    }
}
