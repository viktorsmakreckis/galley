import Foundation
import XCTest
@testable import GalleyCore

final class ConcealmentTests: XCTestCase {
    private func utf16Offset(_ value: Int) throws -> UTF16CodeUnitOffset {
        try XCTUnwrap(UTF16CodeUnitOffset(exact: value))
    }

    private func utf16Range(_ lower: Int, _ upper: Int) throws -> UTF16Range {
        try XCTUnwrap(UTF16Range(lowerBound: try utf16Offset(lower), upperBound: try utf16Offset(upper)))
    }

    private func caret(_ offset: Int) throws -> UTF16Range {
        UTF16Range(emptyAt: try utf16Offset(offset))
    }

    private func sliceUTF16(_ source: String, range: UTF16Range) -> String {
        let utf16 = source.utf16
        let start = utf16.index(utf16.startIndex, offsetBy: range.lowerBound.rawValue)
        let end = utf16.index(start, offsetBy: range.length)
        return String(decoding: utf16[start..<end], as: UTF16.self)
    }

    func testOption2InlineConstructsInactiveClassification() throws {
        let markdown = """
        *star* _under_ **bold** __strong__ ~~strike~~ ~single~ `code` ``double `tick` `` \
        [link](https://example.com) [titled](https://example.com "Title") [angle](<https://example.com/a b>) \
        [full][ref] [collapsed][] ![alt](https://example.com/i.png) ![refimg][ref] ![colimg][]

        [ref]: https://example.com
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        XCTAssertTrue(plan.revealedDelimiterSpans.isEmpty)

        let delimiterPairs = plan.concealedSpans.map { (sliceUTF16(markdown, range: $0.range), $0.kind) }
        let expectedPairs: [(String, ConcealedDelimiterKind)] = [
            ("*", .emphasis),
            ("*", .emphasis),
            ("_", .emphasis),
            ("_", .emphasis),
            ("**", .strongEmphasis),
            ("**", .strongEmphasis),
            ("__", .strongEmphasis),
            ("__", .strongEmphasis),
            ("~~", .strikethrough),
            ("~~", .strikethrough),
            ("~", .strikethrough),
            ("~", .strikethrough),
            ("`", .codeSpan),
            ("`", .codeSpan),
            ("``", .codeSpan),
            ("``", .codeSpan),
            ("[", .linkOpening),
            ("](https://example.com)", .linkClosing),
            ("[", .linkOpening),
            ("](https://example.com \"Title\")", .linkClosing),
            ("[", .linkOpening),
            ("](<https://example.com/a b>)", .linkClosing),
            ("[", .linkOpening),
            ("][ref]", .linkClosing),
            ("[", .linkOpening),
            ("][]", .linkClosing),
            ("![", .imageOpening),
            ("](https://example.com/i.png)", .imageClosing),
            ("![", .imageOpening),
            ("][ref]", .imageClosing),
            ("![", .imageOpening),
            ("][]", .imageClosing),
        ]

        XCTAssertEqual(delimiterPairs.count, expectedPairs.count)
        for (actual, expected) in zip(delimiterPairs, expectedPairs) {
            XCTAssertEqual(actual.0, expected.0)
            XCTAssertEqual(actual.1, expected.1)
        }

        let expectedProseFirstLine = "star under bold strong strike single code double `tick`  link titled angle full collapsed alt refimg colimg"
        let actualProseFirstLine = plan.strippedProse.proseText.components(separatedBy: "\n").first
        XCTAssertEqual(actualProseFirstLine, expectedProseFirstLine)
    }

    func testNonConcealedConstructsAndEscapesArePreserved() throws {
        let markdown = """
        ---
        title: **frontmatter**
        ---

        Plain [TODO] and [**NOTE**] and ![shortcut] and [](https://empty.test) and ![](https://empty.img).

        Escapes \\*star\\* \\_under\\_ \\`tick\\` \\~\\~tilde\\~\\~ \\[brackets\\](https://example.com).

        Unclosed *italic and _under and [link](url.

        Unclosed **bold and ~~strike and `code.

        Literal code `*not* **bold** ~~del~~ [link](https://example.com)`.

            # Indented heading
            **indented bold**

        ```markdown
        # Fenced heading
        **fenced bold** *fenced italic* [link](https://example.com)
        ```

        [def]: https://example.com "**title**"
        """

        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        let concealedTokens = plan.concealedSpans.map { (sliceUTF16(markdown, range: $0.range), $0.kind) }
        XCTAssertEqual(concealedTokens.count, 4)
        XCTAssertEqual(concealedTokens[0].0, "**")
        XCTAssertEqual(concealedTokens[0].1, .strongEmphasis)
        XCTAssertEqual(concealedTokens[1].0, "**")
        XCTAssertEqual(concealedTokens[1].1, .strongEmphasis)
        XCTAssertEqual(concealedTokens[2].0, "`")
        XCTAssertEqual(concealedTokens[2].1, .codeSpan)
        XCTAssertEqual(concealedTokens[3].0, "`")
        XCTAssertEqual(concealedTokens[3].1, .codeSpan)

        XCTAssertTrue(plan.hangingMarkers.isEmpty)
        XCTAssertTrue(plan.strippedProse.proseText.contains("[TODO]"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("[NOTE]"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("![shortcut]"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("[](https://empty.test)"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("![](https://empty.img)"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("*not* **bold** ~~del~~ [link](https://example.com)"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("# Fenced heading"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("**fenced bold**"))
    }

    func testActiveInlineRevealOnCaretEntryAndSelectionOverlap() throws {
        let markdown = "ab **bold** cd"
        let engine = DualGrammarEngine(markdown, stabilize: false)

        let collapsedCases: [UTF16Range?] = [
            nil,
            try caret(0),
            try caret(2),
            try caret(12),
            try caret(14),
            try utf16Range(0, 3),
            try utf16Range(11, 14),
        ]
        for selection in collapsedCases {
            let plan = ConcealmentPlan.build(engine: engine, selection: selection, chromeMode: .technicalIDE)
            XCTAssertEqual(plan.concealedSpans.count, 2, "Expected collapsed for selection \(String(describing: selection))")
            XCTAssertTrue(plan.revealedDelimiterSpans.isEmpty, "Expected no revealed spans for selection \(String(describing: selection))")
            XCTAssertEqual(plan.strippedProse.proseText, "ab bold cd")
        }

        let revealedCases: [UTF16Range] = [
            try caret(3),
            try caret(4),
            try caret(7),
            try caret(10),
            try caret(11),
            try utf16Range(0, 4),
            try utf16Range(5, 9),
            try utf16Range(10, 14),
            try utf16Range(0, 14),
        ]
        for selection in revealedCases {
            let plan = ConcealmentPlan.build(engine: engine, selection: selection, chromeMode: .technicalIDE)
            XCTAssertTrue(plan.concealedSpans.isEmpty, "Expected revealed for selection \(selection)")
            XCTAssertEqual(plan.revealedDelimiterSpans.count, 2, "Expected 2 revealed delimiters for selection \(selection)")
            XCTAssertEqual(plan.strippedProse.proseText, markdown)
        }
    }

    func testFlushNestedEmphasisAndSelectiveNestedReveal() throws {
        let flushMarkdown = "x ***both*** y"
        let flushEngine = DualGrammarEngine(flushMarkdown, stabilize: false)

        let inactiveFlush = ConcealmentPlan.build(engine: flushEngine, selection: nil, chromeMode: .technicalIDE)
        XCTAssertEqual(inactiveFlush.strippedProse.proseText, "x both y")
        XCTAssertEqual(inactiveFlush.atomicSkipRanges.count, 2)
        XCTAssertEqual(inactiveFlush.atomicSkipRanges[0].range, try utf16Range(2, 5))
        XCTAssertEqual(inactiveFlush.atomicSkipRanges[0].role, .delimiterRun)
        XCTAssertEqual(inactiveFlush.atomicSkipRanges[1].range, try utf16Range(9, 12))
        XCTAssertEqual(inactiveFlush.atomicSkipRanges[1].role, .delimiterRun)

        for edgeOffset in [2, 5, 7, 12] {
            let activeFlush = ConcealmentPlan.build(
                engine: flushEngine,
                selection: try caret(edgeOffset),
                chromeMode: .technicalIDE
            )
            XCTAssertTrue(
                activeFlush.concealedSpans.isEmpty,
                "Expected all of ***both*** revealed at offset \(edgeOffset)"
            )
            XCTAssertEqual(activeFlush.strippedProse.proseText, flushMarkdown)
        }

        let nestedMarkdown = "**outer *inner* outer**"
        let nestedEngine = DualGrammarEngine(nestedMarkdown, stabilize: false)

        let outerCaretPlan = ConcealmentPlan.build(
            engine: nestedEngine,
            selection: try caret(4),
            chromeMode: .technicalIDE
        )
        let outerRevealed = outerCaretPlan.revealedDelimiterSpans.map { sliceUTF16(nestedMarkdown, range: $0.range) }
        let outerConcealed = outerCaretPlan.concealedSpans.map { sliceUTF16(nestedMarkdown, range: $0.range) }
        XCTAssertEqual(outerRevealed, ["**", "**"])
        XCTAssertEqual(outerConcealed, ["*", "*"])
        XCTAssertEqual(outerCaretPlan.strippedProse.proseText, "**outer inner outer**")

        let innerCaretPlan = ConcealmentPlan.build(
            engine: nestedEngine,
            selection: try caret(11),
            chromeMode: .technicalIDE
        )
        XCTAssertTrue(innerCaretPlan.concealedSpans.isEmpty)
        XCTAssertEqual(innerCaretPlan.revealedDelimiterSpans.count, 4)
        XCTAssertEqual(innerCaretPlan.strippedProse.proseText, nestedMarkdown)
    }

    func testStrikethroughCoalescingAndNestedLinks() throws {
        let strikeMarkdown = "a ~~strike~~ b"
        let strikeEngine = DualGrammarEngine(strikeMarkdown, stabilize: false)
        let inactiveStrike = ConcealmentPlan.build(engine: strikeEngine, selection: nil, chromeMode: .technicalIDE)
        XCTAssertEqual(inactiveStrike.concealedSpans.count, 2)
        XCTAssertEqual(sliceUTF16(strikeMarkdown, range: inactiveStrike.concealedSpans[0].range), "~~")
        XCTAssertEqual(sliceUTF16(strikeMarkdown, range: inactiveStrike.concealedSpans[1].range), "~~")
        XCTAssertEqual(inactiveStrike.strippedProse.proseText, "a strike b")

        let edgeStrike = ConcealmentPlan.build(engine: strikeEngine, selection: try caret(2), chromeMode: .technicalIDE)
        XCTAssertTrue(edgeStrike.concealedSpans.isEmpty)
        XCTAssertEqual(edgeStrike.revealedDelimiterSpans.count, 2)

        let nestedLinkMarkdown = "[**bold** link](https://example.com) and **a [link](https://example.com) b**"
        let nestedLinkEngine = DualGrammarEngine(nestedLinkMarkdown, stabilize: false)

        let inactiveLink = ConcealmentPlan.build(engine: nestedLinkEngine, selection: nil, chromeMode: .technicalIDE)
        XCTAssertEqual(inactiveLink.strippedProse.proseText, "bold link and a link b")
        XCTAssertEqual(inactiveLink.atomicSkipRanges[0].range, try utf16Range(0, 3))
        XCTAssertEqual(inactiveLink.atomicSkipRanges[0].role, .delimiterRun)

        let linkTextCaret = ConcealmentPlan.build(
            engine: nestedLinkEngine,
            selection: try caret(12),
            chromeMode: .technicalIDE
        )
        let revealedInLink = linkTextCaret.revealedDelimiterSpans.map { sliceUTF16(nestedLinkMarkdown, range: $0.range) }
        XCTAssertEqual(revealedInLink, ["[", "](https://example.com)"])
        XCTAssertTrue(linkTextCaret.concealedSpans.contains { sliceUTF16(nestedLinkMarkdown, range: $0.range) == "**" })
    }

    func testGFMPipeTableCellInlineConcealment() throws {
        let markdown = """
        | Column A | Column B | Column C |
        | :--- | :---: | ---: |
        | Alpha | `beta` | **gamma** |
        | [link](https://example.com) | ~~del~~ | 123 |
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        let concealedTokens = plan.concealedSpans.map { (sliceUTF16(markdown, range: $0.range), $0.kind) }
        XCTAssertEqual(concealedTokens.map(\.0), ["`", "`", "**", "**", "[", "](https://example.com)", "~~", "~~"])
        XCTAssertEqual(
            concealedTokens.map(\.1),
            [.codeSpan, .codeSpan, .strongEmphasis, .strongEmphasis, .linkOpening, .linkClosing, .strikethrough, .strikethrough]
        )
        XCTAssertTrue(plan.strippedProse.proseText.contains("| Alpha | beta | gamma |"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("| link | del | 123 |"))
    }

    func testHangingPrefixesAndFencedCodeChromeModes() throws {
        let markdown = """
        # H1 **bold**
        ## H2
        ###### H6
        ###

        Setext One
        ==========

        Setext Two
        ----------

        > Single quote
        > Second line
        >
        > > Nested quote
        >   > Spaced nested line 2
        > ### Quoted heading

        ```swift
        let a = 1
        ```

        ~~~
        tilde
        ~~~

        > ```py
        > x = 2
        > ```

        ```rust
        // unclosed EOF fence
        let z = 3
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)

        let idePlan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)
        let monoPlan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .monospaceWriter)

        let ideHeadings = idePlan.hangingMarkers.filter {
            if case .heading = $0.kind { return true }
            return false
        }
        XCTAssertEqual(ideHeadings.map(\.displayText), ["#", "##", "######", "###", "###"])
        XCTAssertEqual(
            ideHeadings.map { marker -> Int in
                if case .heading(let level) = marker.kind { return level }
                return 0
            },
            [1, 2, 6, 3, 3]
        )

        let h1Marker = try XCTUnwrap(ideHeadings.first)
        XCTAssertEqual(sliceUTF16(markdown, range: h1Marker.markerRange), "#")
        XCTAssertEqual(sliceUTF16(markdown, range: h1Marker.prefixRange), "# ")

        XCTAssertEqual(idePlan.concealedSpans.count, 2)
        XCTAssertEqual(sliceUTF16(markdown, range: idePlan.concealedSpans[0].range), "**")

        let setextUnderlines = idePlan.semanticSpans.filter {
            if case .headingUnderline = $0.kind { return true }
            return false
        }
        XCTAssertEqual(setextUnderlines.count, 2)

        let ideBlockquotes = idePlan.hangingMarkers.filter {
            if case .blockquote = $0.kind { return true }
            return false
        }
        let depthsByLine = ideBlockquotes.map { marker -> (Int, Int, String) in
            if case .blockquote(let depth) = marker.kind {
                return (marker.line.rawValue, depth, marker.displayText)
            }
            return (-1, 0, "")
        }
        XCTAssertEqual(depthsByLine.count, 9)
        XCTAssertTrue(depthsByLine.contains { $0.1 == 2 && $0.2 == "> >" })
        XCTAssertEqual(depthsByLine.filter { $0.1 == 2 }.count, 2)

        let quotedHeadingLine = try XCTUnwrap(ideHeadings.last?.line)
        let markersOnQuotedHeadingLine = idePlan.hangingMarkers.filter { $0.line == quotedHeadingLine }
        XCTAssertEqual(markersOnQuotedHeadingLine.count, 2)
        XCTAssertEqual(markersOnQuotedHeadingLine[0].kind, .blockquote(depth: 1))
        XCTAssertEqual(markersOnQuotedHeadingLine[1].kind, .heading(level: 3))
        XCTAssertLessThanOrEqual(
            markersOnQuotedHeadingLine[0].prefixRange.upperBound,
            markersOnQuotedHeadingLine[1].prefixRange.lowerBound
        )

        let ideFencedMarkers = idePlan.hangingMarkers.filter {
            switch $0.kind {
            case .fencedCodeOpening, .fencedCodeClosing: return true
            default: return false
            }
        }
        XCTAssertTrue(ideFencedMarkers.isEmpty)

        let monoFencedMarkers = monoPlan.hangingMarkers.filter {
            switch $0.kind {
            case .fencedCodeOpening, .fencedCodeClosing: return true
            default: return false
            }
        }
        XCTAssertEqual(monoFencedMarkers.count, 7)
        XCTAssertEqual(monoFencedMarkers[0].kind, .fencedCodeOpening(infoString: "swift"))
        XCTAssertEqual(monoFencedMarkers[0].displayText, "```swift")
        XCTAssertEqual(monoFencedMarkers[1].kind, .fencedCodeClosing)
        XCTAssertEqual(monoFencedMarkers[1].displayText, "```")
        XCTAssertEqual(monoFencedMarkers[2].kind, .fencedCodeOpening(infoString: nil))
        XCTAssertEqual(monoFencedMarkers[2].displayText, "~~~")
        XCTAssertEqual(monoFencedMarkers[3].kind, .fencedCodeClosing)
        XCTAssertEqual(monoFencedMarkers[4].kind, .fencedCodeOpening(infoString: "py"))
        XCTAssertEqual(monoFencedMarkers[5].kind, .fencedCodeClosing)
        XCTAssertEqual(monoFencedMarkers[6].kind, .fencedCodeOpening(infoString: "rust"))

        XCTAssertEqual(idePlan.fencedCodeBlocks.count, 4)
        XCTAssertEqual(monoPlan.fencedCodeBlocks.count, 4)
        XCTAssertTrue(idePlan.fencedCodeBlocks.allSatisfy { $0.chromeStyle == .styledBlockChrome })
        XCTAssertTrue(monoPlan.fencedCodeBlocks.allSatisfy { $0.chromeStyle == .hangingDelimiters })
        XCTAssertEqual(idePlan.fencedCodeBlocks.map(\.language), ["swift", nil, "py", "rust"])
        XCTAssertNotNil(idePlan.fencedCodeBlocks[0].closingDelimiterRange)
        XCTAssertNil(idePlan.fencedCodeBlocks[3].closingDelimiterRange)

        XCTAssertEqual(idePlan.concealedSpans, monoPlan.concealedSpans)
        XCTAssertEqual(idePlan.atomicSkipRanges, monoPlan.atomicSkipRanges)
    }

    func testAtomicSkipNavigationAndUnicodeBoundaries() throws {
        let markdown = "👩‍👩‍👧‍👦**太字**🧑🏽‍💻 [🏳️‍🌈](https://example.com) **cafe\u{0301}** مرحبا **بالعالم**"
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        let utf16Units = Array(markdown.utf16)
        for skip in plan.atomicSkipRanges {
            if skip.range.lowerBound.rawValue < utf16Units.count {
                let unit = utf16Units[skip.range.lowerBound.rawValue]
                XCTAssertFalse(unit >= 0xDC00 && unit <= 0xDFFF, "Skip lowerBound split surrogate pair")
            }
            if skip.range.upperBound.rawValue < utf16Units.count {
                let unit = utf16Units[skip.range.upperBound.rawValue]
                XCTAssertFalse(unit >= 0xDC00 && unit <= 0xDFFF, "Skip upperBound split surrogate pair")
            }
        }

        let familyLength = "👩‍👩‍👧‍👦".utf16.count
        XCTAssertEqual(familyLength, 11)
        let boldOpen = try XCTUnwrap(plan.atomicSkipRange(touching: try utf16Offset(familyLength), direction: .forward))
        XCTAssertEqual(boldOpen.range, try utf16Range(11, 13))
        XCTAssertEqual(boldOpen.role, .openingDelimiter)
        XCTAssertNil(plan.atomicSkipRange(containing: try utf16Offset(11)))
        XCTAssertEqual(plan.atomicSkipRange(containing: try utf16Offset(12)), boldOpen)
        XCTAssertNil(plan.atomicSkipRange(containing: try utf16Offset(13)))
        XCTAssertEqual(plan.atomicSkipRange(touching: try utf16Offset(13), direction: .backward), boldOpen)

        XCTAssertEqual(
            plan.resolveAtomicStep(proposed: try utf16Offset(11), direction: .forward),
            try utf16Offset(11)
        )
        XCTAssertEqual(
            plan.resolveAtomicStep(proposed: try utf16Offset(12), direction: .forward),
            try utf16Offset(13)
        )
        XCTAssertEqual(
            plan.resolveAtomicStep(proposed: try utf16Offset(12), direction: .backward),
            try utf16Offset(11)
        )
        XCTAssertEqual(
            plan.resolveAtomicStep(proposed: try utf16Offset(0), direction: .backward),
            try utf16Offset(0)
        )

        var forwardStops: [Int] = [0]
        var cursor = 0
        while cursor < utf16Units.count {
            let nextIdx = markdown.index(after: String.Index(utf16Offset: cursor, in: markdown))
            let proposedRaw = nextIdx.utf16Offset(in: markdown)
            let resolved = plan.resolveAtomicStep(
                proposed: try utf16Offset(proposedRaw),
                direction: .forward
            )
            XCTAssertNil(plan.atomicSkipRange(containing: resolved))
            XCTAssertGreaterThan(resolved.rawValue, cursor)
            cursor = resolved.rawValue
            forwardStops.append(cursor)
        }

        var backwardStops: [Int] = [utf16Units.count]
        cursor = utf16Units.count
        while cursor > 0 {
            let prevIdx = markdown.index(before: String.Index(utf16Offset: cursor, in: markdown))
            let proposedRaw = prevIdx.utf16Offset(in: markdown)
            let resolved = plan.resolveAtomicStep(
                proposed: try utf16Offset(proposedRaw),
                direction: .backward
            )
            XCTAssertNil(plan.atomicSkipRange(containing: resolved))
            XCTAssertLessThan(resolved.rawValue, cursor)
            cursor = resolved.rawValue
            backwardStops.append(cursor)
        }

        XCTAssertEqual(forwardStops, backwardStops.reversed())
    }

    func testStrippedProseProjectionMappingsAndRoundTrips() throws {
        let markdown = "**bold** a *👩‍👩‍👧‍👦* [link](https://example.com) 日本語"
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)
        let prose = plan.strippedProse

        XCTAssertEqual(prose.proseText, "bold a 👩‍👩‍👧‍👦 link 日本語")
        XCTAssertEqual(prose.proseUTF16Length, prose.proseText.utf16.count)

        XCTAssertEqual(prose.proseOffset(for: try utf16Offset(0)), try utf16Offset(0))
        XCTAssertEqual(prose.proseOffset(for: try utf16Offset(1)), try utf16Offset(0))
        XCTAssertEqual(prose.proseOffset(for: try utf16Offset(2)), try utf16Offset(0))
        XCTAssertEqual(prose.proseOffset(for: try utf16Offset(6)), try utf16Offset(4))
        XCTAssertEqual(prose.proseOffset(for: try utf16Offset(7)), try utf16Offset(4))
        XCTAssertEqual(prose.proseOffset(for: try utf16Offset(8)), try utf16Offset(4))

        XCTAssertEqual(prose.sourceOffset(forProseOffset: try utf16Offset(0), preferAfterHidden: false), try utf16Offset(0))
        XCTAssertEqual(prose.sourceOffset(forProseOffset: try utf16Offset(0), preferAfterHidden: true), try utf16Offset(2))
        XCTAssertEqual(prose.sourceOffset(forProseOffset: try utf16Offset(4), preferAfterHidden: false), try utf16Offset(6))
        XCTAssertEqual(prose.sourceOffset(forProseOffset: try utf16Offset(4), preferAfterHidden: true), try utf16Offset(8))

        XCTAssertEqual(prose.proseText(for: try utf16Range(0, 2)), "")
        XCTAssertEqual(prose.proseText(for: try utf16Range(0, 8)), "bold")
        XCTAssertEqual(prose.proseText(for: try utf16Range(1, 11)), "bold a ")
        XCTAssertEqual(prose.proseText(for: try utf16Range(0, markdown.utf16.count)), prose.proseText)
        XCTAssertEqual(prose.proseText(for: try utf16Range(markdown.utf16.count, markdown.utf16.count + 10)), "")

        for p in 0...prose.proseUTF16Length {
            let po = try utf16Offset(p)
            XCTAssertEqual(prose.proseOffset(for: prose.sourceOffset(forProseOffset: po, preferAfterHidden: false)), po)
            XCTAssertEqual(prose.proseOffset(for: prose.sourceOffset(forProseOffset: po, preferAfterHidden: true)), po)
        }

        let probeRanges: [(Int, Int)] = [
            (0, 0),
            (0, 4),
            (4, 4),
            (4, 7),
            (7, 18),
            (19, 23),
            (0, prose.proseUTF16Length),
            (prose.proseUTF16Length, prose.proseUTF16Length),
        ]
        for (start, end) in probeRanges {
            let pr = try utf16Range(start, end)
            let mappedSource = prose.sourceRange(forProseRange: pr)
            XCTAssertEqual(prose.proseRange(for: mappedSource), pr)
            if start < end {
                let expectedSub = sliceUTF16(prose.proseText, range: pr)
                XCTAssertEqual(prose.proseText(for: mappedSource), expectedSub)
            }
        }
    }

    func testCRLFEmptyDocumentAndPartialViewportClipping() throws {
        let emptyEngine = DualGrammarEngine("", stabilize: false)
        let emptyPlan = ConcealmentPlan.build(engine: emptyEngine, selection: nil, chromeMode: .technicalIDE)
        XCTAssertEqual(emptyPlan.viewportUTF8Range, .zero)
        XCTAssertEqual(emptyPlan.viewportUTF16Range, .zero)
        XCTAssertTrue(emptyPlan.concealedSpans.isEmpty)
        XCTAssertEqual(emptyPlan.strippedProse.proseText, "")
        XCTAssertEqual(emptyPlan.strippedProse.proseUTF16Length, 0)

        let crlfMarkdown = "> See [multi\r\n> line](https://example.com\r\n> \"title\") end.\r\n\r\n```swift\r\nlet a = 1\r\nlet b = 2\r\n```\r\n"
        let crlfEngine = DualGrammarEngine(crlfMarkdown, stabilize: false)
        let fullPlan = ConcealmentPlan.build(engine: crlfEngine, selection: nil, chromeMode: .monospaceWriter)

        for span in fullPlan.concealedSpans {
            let text = sliceUTF16(crlfMarkdown, range: span.range)
            XCTAssertFalse(text.contains("\n"), "Concealed span must not contain LF: \(text)")
            XCTAssertFalse(text.contains("\r"), "Concealed span must not contain CR: \(text)")
            for marker in fullPlan.hangingMarkers {
                let overlaps = span.range.lowerBound < marker.prefixRange.upperBound
                    && span.range.upperBound > marker.prefixRange.lowerBound
                XCTAssertFalse(overlaps, "Concealed span overlapped hanging marker")
            }
        }

        let line1 = try XCTUnwrap(DocumentLineIndex(exact: 1))
        let line5 = try XCTUnwrap(DocumentLineIndex(exact: 5))
        let partialPlan = ConcealmentPlan.build(
            engine: crlfEngine,
            lineRange: line1...line5,
            selection: nil,
            chromeMode: .monospaceWriter
        )
        for span in partialPlan.concealedSpans {
            XCTAssertGreaterThanOrEqual(span.range.lowerBound, partialPlan.viewportUTF16Range.lowerBound)
            XCTAssertLessThanOrEqual(span.range.upperBound, partialPlan.viewportUTF16Range.upperBound)
        }
        XCTAssertEqual(partialPlan.fencedCodeBlocks.count, 1)
        XCTAssertEqual(partialPlan.fencedCodeBlocks[0].language, "swift")

        let partialProse = partialPlan.strippedProse
        XCTAssertGreaterThan(partialProse.sourceRange.lowerBound.rawValue, 0)
        XCTAssertEqual(partialProse.proseUTF16Length, partialProse.proseText.utf16.count)
        for p in 0...partialProse.proseUTF16Length {
            let po = try utf16Offset(p)
            XCTAssertEqual(partialProse.proseOffset(for: partialProse.sourceOffset(forProseOffset: po, preferAfterHidden: false)), po)
            XCTAssertEqual(partialProse.proseOffset(for: partialProse.sourceOffset(forProseOffset: po, preferAfterHidden: true)), po)
        }
    }

    func testCrossViewportActivationIndentedFenceAndMidScalarViewport() throws {
        let markdown = """
        First line **spanning
        second line** end

           ```python
           print(1)
           ```

        Emoji 👩‍👩‍👧‍👦 **tail**
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)

        let line0 = try XCTUnwrap(DocumentLineIndex(exact: 0))
        let line0Range = try XCTUnwrap(engine.bridge.lineUTF8Range(for: line0))
        let secondRange = (markdown as NSString).range(of: "second")
        XCTAssertNotEqual(secondRange.location, NSNotFound)
        let secondLineWordOffset = secondRange.location
        let activeCrossViewport = ConcealmentPlan.build(
            engine: engine,
            viewport: line0Range,
            selection: try caret(secondLineWordOffset),
            chromeMode: .technicalIDE
        )
        XCTAssertTrue(activeCrossViewport.concealedSpans.isEmpty)
        XCTAssertEqual(activeCrossViewport.revealedDelimiterSpans.count, 1)
        XCTAssertEqual(sliceUTF16(markdown, range: activeCrossViewport.revealedDelimiterSpans[0].range), "**")

        let fullMono = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .monospaceWriter)
        XCTAssertEqual(fullMono.fencedCodeBlocks.count, 1)
        XCTAssertEqual(fullMono.fencedCodeBlocks[0].language, "python")
        let openFenceMarker = try XCTUnwrap(
            fullMono.hangingMarkers.first { $0.kind == .fencedCodeOpening(infoString: "python") }
        )
        XCTAssertEqual(openFenceMarker.displayText, "```python")
        XCTAssertEqual(sliceUTF16(markdown, range: openFenceMarker.markerRange), "```python")
        XCTAssertEqual(sliceUTF16(markdown, range: openFenceMarker.prefixRange), "   ```python")
        let closeFenceMarker = try XCTUnwrap(
            fullMono.hangingMarkers.first { $0.kind == .fencedCodeClosing }
        )
        XCTAssertEqual(closeFenceMarker.displayText, "```")
        XCTAssertEqual(sliceUTF16(markdown, range: closeFenceMarker.markerRange), "```")
        XCTAssertEqual(sliceUTF16(markdown, range: closeFenceMarker.prefixRange), "   ```")

        let spacedHeading = "  ##   Spaced Title\n"
        let spacedEngine = DualGrammarEngine(spacedHeading, stabilize: false)
        let spacedPlan = ConcealmentPlan.build(engine: spacedEngine, selection: nil, chromeMode: .technicalIDE)
        let spacedMarker = try XCTUnwrap(spacedPlan.hangingMarkers.first)
        XCTAssertEqual(spacedMarker.displayText, "##")
        XCTAssertEqual(sliceUTF16(spacedHeading, range: spacedMarker.markerRange), "##")
        XCTAssertEqual(sliceUTF16(spacedHeading, range: spacedMarker.prefixRange), "  ##   ")

        let emojiByteStart = try XCTUnwrap(markdown.utf8.indices.firstIndex { markdown.utf8[$0] == 0xF0 })
        let midScalarByte = markdown.utf8.distance(from: markdown.utf8.startIndex, to: emojiByteStart) + 2
        let midViewport = try XCTUnwrap(
            UTF8ByteRange(
                lowerBound: try XCTUnwrap(UTF8ByteOffset(exact: midScalarByte)),
                upperBound: engine.buffer.fullRange.upperBound
            )
        )
        let alignedPlan = ConcealmentPlan.build(engine: engine, viewport: midViewport, selection: nil, chromeMode: .technicalIDE)
        XCTAssertLessThan(alignedPlan.viewportUTF8Range.lowerBound.rawValue, midScalarByte)
        XCTAssertEqual(alignedPlan.strippedProse.proseText, "👩‍👩‍👧‍👦 tail")
    }
}
