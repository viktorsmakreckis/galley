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
        [collapsed]: https://example.com
        [colimg]: https://example.com/i.png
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

    /// What the first line shows, and the parts of it that look like links or pictures.
    private func firstLine(of markdown: String) -> (shown: String, links: [String]) {
        let engine = DualGrammarEngine(markdown)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)
        let end = (markdown as NSString).lineRange(for: NSRange(location: 0, length: 0)).length
        let links = plan.semanticSpans.filter { [.link, .image].contains($0.kind) && $0.range.upperBound.rawValue <= end }
        XCTAssertEqual(
            plan,
            ConcealmentPlan.build(
                engine: engine, references: LinkReferenceDefinitionIndex(engine: engine), selection: nil, chromeMode: .technicalIDE
            )
        )
        return (
            plan.strippedProse.proseText.components(separatedBy: "\n")[0],
            links.map { sliceUTF16(markdown, range: $0.range) }
        )
    }

    func testBracketsShowUnlessTheirDefinitionExists() {
        let definitions = "\n\n[j]: j.md\n[Two  Words]: <t w.md>\n[x]: x.md\n[^1]: note\n"
        let cases: [(source: String, shown: String, links: [String])] = [
            ("matrix[i][j]", "matrixi", ["i"]),
            ("matrix[i][k]", "matrix[i][k]", []),
            ("matrix[j][i]", "matrix[j][i]", []),
            ("a[i][k] = b[k][i] and c[0][]", "a[i][k] = b[k][i] and c[0][]", []),
            ("[j] [J][] [t][two\twords] [Two Words]", "j J t Two Words", ["j", "J", "t", "Two Words"]),
            ("![pic][j] ![j][] ![j]", "pic j j", ["pic", "j", "j"]),
            ("![pic][k] ![k][] ![k]", "![pic][k] ![k][] ![k]", []),
            ("[j] (see) and [k](k.md)", "j (see) and k", ["j", "k"]),
            ("[k] (see) [a **b** `c`][k]", "[k] (see) [a b c][k]", []),
            ("[^1] and [ ] and [!NOTE] and []", "[^1] and [ ] and [!NOTE] and []", []),
            ("`[j]` \\[j] \\[j][j]", "[j] [j] [j]j", ["j"])
        ]
        for (source, shown, links) in cases {
            let line = firstLine(of: source + definitions)
            XCTAssertEqual(line.shown, shown, source)
            XCTAssertEqual(line.links, links, source)
            if !links.contains("k") {
                let undefined = firstLine(of: source + "\n\n```\n[j]: j.md\n[k]: k.md\n```\n")
                XCTAssertEqual(undefined.links, [], "a definition in code defines nothing: \(source)")
            }
        }
        XCTAssertEqual(firstLine(of: "matrix[i][j]\n").shown, "matrix[i][j]")
        XCTAssertEqual(firstLine(of: "[j]\n\n> - [j]: j.md\n").shown, "j", "a definition in a list in a quote counts")
    }

    func testTaskBoxesStayTaskBoxesWhenTheirLetterHasADefinition() {
        let engine = DualGrammarEngine("- [x] done\n- [ ] open\n1. [X] three\n\n[x]: x.md\n")
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)
        XCTAssertEqual(plan.taskCheckboxes.map(\.isChecked), [true, false, true])
        XCTAssertFalse(plan.semanticSpans.contains { $0.kind == .link })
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
        let nonEscapeTokens = concealedTokens.filter { $0.1 != .backslashEscape }
        let escapeTokens = concealedTokens.filter { $0.1 == .backslashEscape }

        XCTAssertEqual(nonEscapeTokens.count, 4)
        XCTAssertEqual(nonEscapeTokens[0].0, "**")
        XCTAssertEqual(nonEscapeTokens[0].1, .strongEmphasis)
        XCTAssertEqual(nonEscapeTokens[1].0, "**")
        XCTAssertEqual(nonEscapeTokens[1].1, .strongEmphasis)
        XCTAssertEqual(nonEscapeTokens[2].0, "`")
        XCTAssertEqual(nonEscapeTokens[2].1, .codeSpan)
        XCTAssertEqual(nonEscapeTokens[3].0, "`")
        XCTAssertEqual(nonEscapeTokens[3].1, .codeSpan)

        XCTAssertEqual(escapeTokens.count, 12)
        XCTAssertTrue(escapeTokens.allSatisfy { $0.0 == "\\" })

        let frontmatter = try XCTUnwrap(plan.frontmatter)
        XCTAssertEqual(frontmatter.kind, .yaml)
        for span in plan.concealedSpans {
            let overlapsFrontmatter = span.range.lowerBound < frontmatter.fullRange.upperBound
                && span.range.upperBound > frontmatter.fullRange.lowerBound
            XCTAssertFalse(overlapsFrontmatter, "Frontmatter must never contain concealed Markdown spans")
        }

        XCTAssertTrue(plan.hangingMarkers.isEmpty)
        XCTAssertTrue(plan.strippedProse.proseText.contains("[TODO]"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("[NOTE]"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("![shortcut]"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("[](https://empty.test)"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("![](https://empty.img)"))
        XCTAssertTrue(
            plan.strippedProse.proseText.contains(
                "Escapes *star* _under_ `tick` ~~tilde~~ [brackets](https://example.com)."
            )
        )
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

    func testTier1UnorderedAndOrderedNestedLists() throws {
        let markdown = """
        - **bold** root
          * level two
            + level three
        1. first ordered
           1) nested ordered

        > - quoted item
        >   - nested quoted
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        XCTAssertEqual(plan.listItems.count, 7)
        XCTAssertEqual(plan.listItems.map(\.depth), [1, 2, 3, 1, 2, 1, 2])
        XCTAssertEqual(
            plan.listItems.map(\.markerKind),
            [
                .unordered(.minus),
                .unordered(.star),
                .unordered(.plus),
                .ordered(number: 1, delimiter: .dot),
                .ordered(number: 1, delimiter: .parenthesis),
                .unordered(.minus),
                .unordered(.minus),
            ]
        )
        XCTAssertTrue(plan.listItems.allSatisfy { !$0.hasTaskCheckbox })
        XCTAssertEqual(
            plan.listItems.map { sliceUTF16(markdown, range: $0.markerRange) },
            ["-", "*", "+", "1.", "1)", "-", "-"]
        )
        XCTAssertEqual(
            plan.listItems.map { sliceUTF16(markdown, range: $0.prefixRange) },
            ["- ", "  * ", "    + ", "1. ", "   1) ", "- ", "  - "]
        )

        let listConcealed = plan.concealedSpans.filter { $0.kind == .listMarker }
        XCTAssertEqual(listConcealed.count, 5)
        XCTAssertTrue(listConcealed.allSatisfy { $0.kind.isBlockLevel })
        XCTAssertEqual(
            listConcealed.map { sliceUTF16(markdown, range: $0.range) },
            ["- ", "  * ", "    + ", "- ", "  - "]
        )

        let orderedSemantic = plan.semanticSpans.filter { $0.kind == .orderedListMarker }
        XCTAssertEqual(orderedSemantic.map { sliceUTF16(markdown, range: $0.range) }, ["1.", "1)"])

        for marker in plan.hangingMarkers {
            for span in plan.concealedSpans {
                let overlaps = span.range.lowerBound < marker.prefixRange.upperBound
                    && span.range.upperBound > marker.prefixRange.lowerBound
                XCTAssertFalse(overlaps, "List concealed span overlapped blockquote hanging marker")
            }
        }

        let levelTwoItem = plan.listItems[1]
        let revealedPlan = ConcealmentPlan.build(
            engine: engine,
            selection: UTF16Range(emptyAt: levelTwoItem.markerRange.lowerBound),
            chromeMode: .technicalIDE
        )
        XCTAssertFalse(revealedPlan.listItems[0].isMarkerRevealed)
        XCTAssertTrue(revealedPlan.listItems[1].isMarkerRevealed)
        XCTAssertFalse(revealedPlan.listItems[2].isMarkerRevealed)
        XCTAssertTrue(revealedPlan.listItems[3].isMarkerRevealed)
        XCTAssertEqual(
            revealedPlan.revealedDelimiterSpans.map { sliceUTF16(markdown, range: $0.range) },
            ["  * "]
        )
        XCTAssertEqual(revealedPlan.concealedSpans.filter { $0.kind == .listMarker }.count, 4)

        let proseLines = plan.strippedProse.proseText.components(separatedBy: "\n")
        XCTAssertEqual(proseLines[0], "bold root")
        XCTAssertEqual(proseLines[1], "level two")
        XCTAssertEqual(proseLines[2], "level three")
        XCTAssertEqual(proseLines[3], "1. first ordered")
        XCTAssertEqual(proseLines[4], "   1) nested ordered")
        XCTAssertEqual(proseLines[6], "> quoted item")
        XCTAssertEqual(proseLines[7], "> nested quoted")

        assertSymmetricAtomicSteps(markdown: markdown, plan: plan)
    }

    func testTier1GFMTaskLists() throws {
        let markdown = """
        - [ ] Open item
        - [x] Done parent
          - [X] Nested done
          - [ ] Nested open
        1. [ ] Ordered open
        2) [X] Ordered done

        > - [x] Quoted done
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        XCTAssertEqual(plan.taskCheckboxes.count, 7)
        XCTAssertEqual(plan.listItems.count, 7)
        XCTAssertTrue(plan.listItems.allSatisfy(\.hasTaskCheckbox))
        XCTAssertTrue(plan.concealedSpans.filter { $0.kind == .listMarker }.isEmpty)

        let taskDelimiters = plan.concealedSpans.filter { $0.kind == .taskListMarker }
        XCTAssertEqual(taskDelimiters.count, 7)
        XCTAssertEqual(
            taskDelimiters.map { sliceUTF16(markdown, range: $0.range) },
            ["- [ ] ", "- [x] ", "  - [X] ", "  - [ ] ", "[ ] ", "[X] ", "- [x] "]
        )

        XCTAssertEqual(plan.taskCheckboxes.map(\.isChecked), [false, true, true, false, false, true, true])
        XCTAssertEqual(plan.taskCheckboxes.map(\.depth), [1, 1, 2, 2, 1, 1, 1])
        XCTAssertEqual(plan.taskCheckboxes.map(\.isOrderedList), [false, false, false, false, true, true, false])
        XCTAssertEqual(plan.taskCheckboxes.map(\.orderedPrefixColumnCount), [0, 0, 0, 0, 3, 3, 0])
        XCTAssertEqual(
            plan.taskCheckboxes.map { sliceUTF16(markdown, range: $0.bracketRange) },
            ["[ ]", "[x]", "[X]", "[ ]", "[ ]", "[X]", "[x]"]
        )
        XCTAssertTrue(plan.taskCheckboxes.allSatisfy { $0.bracketRange.length == 3 })
        XCTAssertEqual(
            plan.taskCheckboxes.compactMap { $0.itemTextRange.map { sliceUTF16(markdown, range: $0) } },
            ["Open item", "Done parent", "Nested done", "Nested open", "Ordered open", "Ordered done", "Quoted done"]
        )

        let completedSpans = plan.semanticSpans.filter { $0.kind == .completedTaskItem }
        XCTAssertEqual(
            completedSpans.map { sliceUTF16(markdown, range: $0.range) },
            ["Done parent", "Nested done", "Ordered done", "Quoted done"]
        )

        let orderedSpans = plan.semanticSpans.filter { $0.kind == .orderedListMarker }
        XCTAssertEqual(orderedSpans.map { sliceUTF16(markdown, range: $0.range) }, ["1.", "2)"])

        let proseLines = plan.strippedProse.proseText.components(separatedBy: "\n")
        XCTAssertEqual(proseLines[0], "Open item")
        XCTAssertEqual(proseLines[1], "Done parent")
        XCTAssertEqual(proseLines[2], "Nested done")
        XCTAssertEqual(proseLines[3], "Nested open")
        XCTAssertEqual(proseLines[4], "1. Ordered open")
        XCTAssertEqual(proseLines[5], "2) Ordered done")
        XCTAssertEqual(proseLines[7], "> Quoted done")

        let doneParent = plan.taskCheckboxes[1]
        let revealedPlan = ConcealmentPlan.build(
            engine: engine,
            selection: UTF16Range(emptyAt: doneParent.bracketRange.lowerBound),
            chromeMode: .technicalIDE
        )
        XCTAssertTrue(revealedPlan.taskCheckboxes[1].isRevealed)
        XCTAssertTrue(revealedPlan.listItems[1].isMarkerRevealed)
        XCTAssertFalse(revealedPlan.taskCheckboxes[0].isRevealed)
        XCTAssertEqual(
            revealedPlan.revealedDelimiterSpans.map { sliceUTF16(markdown, range: $0.range) },
            ["- [x] "]
        )
        XCTAssertEqual(
            revealedPlan.strippedProse.proseText.components(separatedBy: "\n")[1],
            "- [x] Done parent"
        )

        assertSymmetricAtomicSteps(markdown: markdown, plan: plan)
    }

    func testTier1ThematicBreaks() throws {
        let markdown = """
        Above

        ---

        ***

        ___

        - - -

        > ---

        Setext Heading
        ---
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        XCTAssertEqual(plan.thematicBreaks.count, 5)
        XCTAssertEqual(
            plan.thematicBreaks.map { sliceUTF16(markdown, range: $0.range) },
            ["---", "***", "___", "- - -", "---"]
        )
        XCTAssertTrue(plan.thematicBreaks.allSatisfy { !$0.isRevealed })

        let concealedBreaks = plan.concealedSpans.filter { $0.kind == .thematicBreak }
        XCTAssertEqual(concealedBreaks.count, 5)
        XCTAssertTrue(concealedBreaks.allSatisfy { $0.kind.isBlockLevel })

        for marker in plan.hangingMarkers {
            for span in concealedBreaks {
                let overlaps = span.range.lowerBound < marker.prefixRange.upperBound
                    && span.range.upperBound > marker.prefixRange.lowerBound
                XCTAssertFalse(overlaps)
            }
        }

        let firstBreak = plan.thematicBreaks[0]
        for pos in firstBreak.range.lowerBound.rawValue...firstBreak.range.upperBound.rawValue {
            let activePlan = ConcealmentPlan.build(
                engine: engine,
                selection: try caret(pos),
                chromeMode: .technicalIDE
            )
            XCTAssertTrue(activePlan.thematicBreaks[0].isRevealed)
            XCTAssertFalse(activePlan.thematicBreaks[1].isRevealed)
            XCTAssertEqual(activePlan.revealedDelimiterSpans.map { sliceUTF16(markdown, range: $0.range) }, ["---"])
            XCTAssertEqual(activePlan.concealedSpans.filter { $0.kind == .thematicBreak }.count, 4)
        }

        let proseLines = plan.strippedProse.proseText.components(separatedBy: "\n")
        XCTAssertEqual(proseLines[2], "")
        XCTAssertEqual(proseLines[4], "")
        XCTAssertEqual(proseLines[10], "> ")

        assertSymmetricAtomicSteps(markdown: markdown, plan: plan)
    }

    func testTier1PipeTables() throws {
        let markdown = """
        | Key | Value |
        | :--- | ---: |
        | **bold** | a \\| b |

        Name | Detail
        --- | ---
        *italic* | `code`

        > | Q1 | Q2 |
        > | - | - |
        > | [link](https://example.com) | 2 |
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        XCTAssertEqual(plan.pipeTables.count, 3)

        let table1 = plan.pipeTables[0]
        XCTAssertEqual(sliceUTF16(markdown, range: table1.headerRowRange), "| Key | Value |")
        XCTAssertEqual(
            table1.delimiterRowRange.map { sliceUTF16(markdown, range: $0) },
            "| :--- | ---: |"
        )
        XCTAssertEqual(table1.pipeDelimiterRanges.count, 9)
        XCTAssertTrue(table1.pipeDelimiterRanges.allSatisfy { sliceUTF16(markdown, range: $0) == "|" })
        XCTAssertEqual(table1.columnAlignments, [.left, .right])
        XCTAssertEqual(table1.columnCount, 2)
        XCTAssertEqual(table1.rows.count, 3)
        XCTAssertEqual(table1.rows.map(\.kind), [.header, .delimiter, .body])
        XCTAssertEqual(table1.rows.map(\.line.rawValue), [0, 1, 2])
        XCTAssertEqual(
            table1.rows[0].cells.map { sliceUTF16(markdown, range: $0.contentRange) },
            ["Key", "Value"]
        )
        XCTAssertTrue(table1.rows[1].cells.isEmpty)
        XCTAssertEqual(
            table1.rows[2].cells.map { sliceUTF16(markdown, range: $0.contentRange) },
            ["**bold**", "a \\| b"]
        )
        XCTAssertTrue(table1.rows.allSatisfy { !$0.isActive })

        let table2 = plan.pipeTables[1]
        XCTAssertEqual(sliceUTF16(markdown, range: table2.headerRowRange), "Name | Detail")
        XCTAssertEqual(table2.delimiterRowRange.map { sliceUTF16(markdown, range: $0) }, "--- | ---")
        XCTAssertEqual(table2.pipeDelimiterRanges.count, 3)
        XCTAssertEqual(table2.columnAlignments, [.none, .none])
        XCTAssertEqual(table2.columnCount, 2)
        XCTAssertEqual(table2.rows.count, 3)
        XCTAssertEqual(table2.rows.map(\.kind), [.header, .delimiter, .body])
        XCTAssertEqual(table2.rows.map(\.line.rawValue), [4, 5, 6])
        XCTAssertEqual(
            table2.rows[0].cells.map { sliceUTF16(markdown, range: $0.contentRange) },
            ["Name", "Detail"]
        )
        XCTAssertEqual(
            table2.rows[2].cells.map { sliceUTF16(markdown, range: $0.contentRange) },
            ["*italic*", "`code`"]
        )

        let table3 = plan.pipeTables[2]
        XCTAssertEqual(table3.pipeDelimiterRanges.count, 9)
        XCTAssertEqual(table3.columnAlignments, [.none, .none])
        XCTAssertEqual(table3.columnCount, 2)
        XCTAssertEqual(table3.rows.count, 3)
        XCTAssertEqual(table3.rows.map(\.kind), [.header, .delimiter, .body])
        XCTAssertEqual(table3.rows.map(\.line.rawValue), [8, 9, 10])
        XCTAssertEqual(
            table3.rows.map { sliceUTF16(markdown, range: $0.range) },
            ["| Q1 | Q2 |", "| - | - |", "| [link](https://example.com) | 2 |"]
        )
        XCTAssertEqual(
            table3.rows[0].cells.map { sliceUTF16(markdown, range: $0.contentRange) },
            ["Q1", "Q2"]
        )
        XCTAssertEqual(
            table3.rows[2].cells.map { sliceUTF16(markdown, range: $0.contentRange) },
            ["[link](https://example.com)", "2"]
        )

        let headerSpans = plan.semanticSpans.filter { $0.kind == .pipeTableHeader }
        let delimiterSpans = plan.semanticSpans.filter { $0.kind == .pipeTableDelimiterRow }
        let pipeSpans = plan.semanticSpans.filter { $0.kind == .pipeTablePipe }
        XCTAssertEqual(headerSpans.count, 3)
        XCTAssertEqual(delimiterSpans.count, 3)
        XCTAssertEqual(pipeSpans.count, 21)

        let concealedPairs = plan.concealedSpans.map { (sliceUTF16(markdown, range: $0.range), $0.kind) }
        XCTAssertEqual(
            concealedPairs.map(\.0),
            ["**", "**", "\\", "*", "*", "`", "`", "[", "](https://example.com)"]
        )
        XCTAssertEqual(
            concealedPairs.map(\.1),
            [
                .strongEmphasis,
                .strongEmphasis,
                .backslashEscape,
                .emphasis,
                .emphasis,
                .codeSpan,
                .codeSpan,
                .linkOpening,
                .linkClosing,
            ]
        )
        XCTAssertTrue(plan.strippedProse.proseText.contains("| bold | a | b |"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("italic | code"))
        XCTAssertTrue(plan.strippedProse.proseText.contains("> | link | 2 |"))

        let gridMarkdown = """
        Outside before

        | Left | Center | Right |
        | :--- | :---: | ---: |
        | a |  | c |
        | Escaped \\| pipe |   mid   | z |
        | x || w |

          | Indented A | Indented B |
          | --- | --- |
          | 1 | 2 |

        Outside after
        """
        let gridEngine = DualGrammarEngine(gridMarkdown, stabilize: false)
        let gridBaseline = ConcealmentPlan.build(engine: gridEngine, selection: nil, chromeMode: .technicalIDE)
        XCTAssertEqual(gridBaseline.pipeTables.count, 2)

        let alignedTable = gridBaseline.pipeTables[0]
        XCTAssertEqual(alignedTable.columnAlignments, [.left, .center, .right])
        XCTAssertEqual(alignedTable.columnCount, 3)
        XCTAssertEqual(alignedTable.rows.count, 5)
        XCTAssertEqual(alignedTable.rows.map(\.kind), [.header, .delimiter, .body, .body, .body])
        XCTAssertEqual(alignedTable.rows.map(\.line.rawValue), [2, 3, 4, 5, 6])
        XCTAssertEqual(
            alignedTable.rows[0].cells.map { sliceUTF16(gridMarkdown, range: $0.contentRange) },
            ["Left", "Center", "Right"]
        )
        XCTAssertTrue(alignedTable.rows[1].cells.isEmpty)
        XCTAssertEqual(
            alignedTable.rows[2].cells.map { sliceUTF16(gridMarkdown, range: $0.contentRange) },
            ["a", "", "c"]
        )
        XCTAssertEqual(
            alignedTable.rows[2].cells[1].contentRange,
            UTF16Range(emptyAt: alignedTable.rows[2].cells[1].rawRange.lowerBound)
        )
        XCTAssertEqual(
            alignedTable.rows[3].cells.map { sliceUTF16(gridMarkdown, range: $0.contentRange) },
            ["Escaped \\| pipe", "mid", "z"]
        )
        XCTAssertEqual(sliceUTF16(gridMarkdown, range: alignedTable.rows[3].cells[1].rawRange), "mid   ")
        XCTAssertEqual(
            alignedTable.rows[4].cells.map { sliceUTF16(gridMarkdown, range: $0.contentRange) },
            ["x", "", "w"]
        )
        XCTAssertEqual(
            alignedTable.rows[4].cells[1].contentRange,
            UTF16Range(emptyAt: alignedTable.rows[4].cells[1].rawRange.lowerBound)
        )
        XCTAssertTrue(alignedTable.rows.allSatisfy { !$0.isActive })

        let outsideBeforePlan = ConcealmentPlan.build(
            engine: gridEngine,
            selection: try caret(0),
            chromeMode: .technicalIDE
        )
        XCTAssertTrue(outsideBeforePlan.pipeTables[0].rows.allSatisfy { !$0.isActive })
        XCTAssertTrue(outsideBeforePlan.pipeTables[1].rows.allSatisfy { !$0.isActive })

        let outsideAfterPlan = ConcealmentPlan.build(
            engine: gridEngine,
            selection: try caret(gridMarkdown.utf16.count),
            chromeMode: .technicalIDE
        )
        XCTAssertTrue(outsideAfterPlan.pipeTables[0].rows.allSatisfy { !$0.isActive })
        XCTAssertTrue(outsideAfterPlan.pipeTables[1].rows.allSatisfy { !$0.isActive })

        let row2Range = alignedTable.rows[2].range
        for offset in [
            row2Range.lowerBound.rawValue,
            (row2Range.lowerBound.rawValue + row2Range.upperBound.rawValue) / 2,
            row2Range.upperBound.rawValue,
        ] {
            let activeRow2Plan = ConcealmentPlan.build(
                engine: gridEngine,
                selection: try caret(offset),
                chromeMode: .technicalIDE
            )
            XCTAssertEqual(
                activeRow2Plan.pipeTables[0].rows.map(\.isActive),
                [false, false, true, false, false]
            )
        }

        let delimiterCaretPlan = ConcealmentPlan.build(
            engine: gridEngine,
            selection: UTF16Range(emptyAt: alignedTable.rows[1].range.lowerBound),
            chromeMode: .technicalIDE
        )
        XCTAssertEqual(
            delimiterCaretPlan.pipeTables[0].rows.map(\.isActive),
            [false, true, false, false, false]
        )

        let multiRowSelection = try utf16Range(
            alignedTable.rows[1].range.lowerBound.rawValue + 2,
            alignedTable.rows[3].range.lowerBound.rawValue + 4
        )
        let multiRowPlan = ConcealmentPlan.build(
            engine: gridEngine,
            selection: multiRowSelection,
            chromeMode: .technicalIDE
        )
        XCTAssertEqual(
            multiRowPlan.pipeTables[0].rows.map(\.isActive),
            [false, false, false, false, false]
        )
        for (open, row) in [(multiRowSelection.lowerBound, 1), (multiRowSelection.upperBound, 3)] {
            let plan = ConcealmentPlan.build(
                engine: gridEngine,
                selection: multiRowSelection,
                openTableRow: .at(open),
                chromeMode: .technicalIDE
            )
            XCTAssertEqual(plan.pipeTables[0].rows.map(\.isActive), (0..<5).map { $0 == row })
        }

        let indentedTable = gridBaseline.pipeTables[1]
        XCTAssertEqual(indentedTable.columnAlignments, [.none, .none])
        XCTAssertEqual(
            sliceUTF16(gridMarkdown, range: indentedTable.rows[0].range),
            "  | Indented A | Indented B |"
        )
        let indentedCol0Plan = ConcealmentPlan.build(
            engine: gridEngine,
            selection: UTF16Range(emptyAt: indentedTable.rows[0].range.lowerBound),
            chromeMode: .technicalIDE
        )
        XCTAssertEqual(indentedCol0Plan.pipeTables[1].rows.map(\.isActive), [true, false, false])

        var tallLines = ["| Col A | Col B |", "| :--- | ---: |"]
        for idx in 1...140 {
            tallLines.append("| row \(idx) | val \(idx) |")
        }
        let tallMarkdown = tallLines.joined(separator: "\n")
        let tallEngine = DualGrammarEngine(tallMarkdown, stabilize: false)
        let tallLow = try XCTUnwrap(DocumentLineIndex(exact: 135))
        let tallHigh = try XCTUnwrap(DocumentLineIndex(exact: 141))
        let tallPartialPlan = ConcealmentPlan.build(
            engine: tallEngine,
            lineRange: tallLow...tallHigh,
            selection: nil,
            chromeMode: .technicalIDE
        )
        XCTAssertEqual(tallPartialPlan.pipeTables.count, 1)
        let tallTable = tallPartialPlan.pipeTables[0]
        XCTAssertEqual(tallTable.columnAlignments, [.left, .right])
        XCTAssertEqual(tallTable.columnCount, 2)
        XCTAssertEqual(tallTable.rows.first?.kind, .header)
        XCTAssertEqual(tallTable.rows.dropFirst().first?.kind, .delimiter)
        XCTAssertEqual(tallTable.rows.count, 135)
        XCTAssertEqual(tallTable.rows.last?.line.rawValue, 141)
        XCTAssertEqual(
            tallTable.rows.last?.cells.map { sliceUTF16(tallMarkdown, range: $0.contentRange) },
            ["row 140", "val 140"]
        )
        for idx in 1..<tallTable.rows.count {
            XCTAssertLessThan(tallTable.rows[idx - 1].line, tallTable.rows[idx].line)
        }
    }

    func testTrialTablesPutEveryCellInItsGitHubColumn() throws {
        for table in try TrialTable.loadAll() {
            let markdown = table.markdown + "\n# After\n"
            let engine = DualGrammarEngine(markdown, stabilize: false)
            let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)
            XCTAssertEqual(plan.pipeTables.count, 1, table.name)
            let descriptor = try XCTUnwrap(plan.pipeTables.first, table.name)
            XCTAssertEqual(descriptor.columnCount, table.header.count, table.name)

            let shown = descriptor.rows.filter { $0.kind != .delimiter }.map { row in
                let cells = row.cells.prefix(descriptor.columnCount).map { cell in
                    sliceUTF16(markdown, range: cell.contentRange)
                }
                return cells + Array(repeating: "", count: descriptor.columnCount - cells.count)
            }
            let expected = [table.header] + table.rows
            let withoutMarkup = shown.map { row in
                row.map { cell in
                    let isWholeCodeSpan = cell.count > 1 && cell.hasPrefix("`") && cell.hasSuffix("`")
                    return (isWholeCodeSpan ? String(cell.dropFirst().dropLast()) : cell)
                        .replacingOccurrences(of: "\\|", with: "|")
                }
            }
            XCTAssertEqual(withoutMarkup, expected, table.name)
            XCTAssertEqual(DocumentSymbolExtractor.extract(from: engine).map(\.title), ["After"], table.name)
        }
    }

    func testClosedCodeBlockEndsAtItsClosingFence() throws {
        for prefix in ["  ", "> ", "> > ", "  > "] {
            let lead = prefix.hasPrefix(" ") ? "- item\n\n" : ""
            let closed = "\(lead)\(prefix)```sh\n\(prefix)run\n\(prefix)```\n\(prefix)**after**\n"
            let plan = ConcealmentPlan.build(
                engine: DualGrammarEngine(closed, stabilize: false),
                selection: nil,
                chromeMode: .technicalIDE
            )
            let block = try XCTUnwrap(plan.fencedCodeBlocks.first, closed)
            XCTAssertEqual(sliceUTF16(closed, range: block.fullRange), "```sh\n\(prefix)run\n\(prefix)```", closed)
            XCTAssertEqual(plan.concealedSpans.filter { $0.kind == .strongEmphasis }.count, 2, closed)
        }

        let open = "- item\n\n  ```sh\n  run\n  **code**\n\nAfter\n"
        let plan = ConcealmentPlan.build(
            engine: DualGrammarEngine(open, stabilize: false),
            selection: nil,
            chromeMode: .technicalIDE
        )
        let block = try XCTUnwrap(plan.fencedCodeBlocks.first)
        XCTAssertNil(block.closingDelimiterRange)
        XCTAssertTrue(sliceUTF16(open, range: block.fullRange).hasPrefix("```sh\n  run\n  **code**"))
        XCTAssertFalse(sliceUTF16(open, range: block.fullRange).contains("After"))
    }

    func testTier1YAMLAndTOMLFrontmatter() throws {
        let yamlMarkdown = """
        ---
        title: **Literal Bold**
        # comment: ignored
        url: https://example.com
        author:
          name: <user@example.com>
        tags:
          - item: ignored
        escaped : \\*literal\\*
        ---

        Body **bold** text
        """
        let yamlEngine = DualGrammarEngine(yamlMarkdown, stabilize: false)
        let yamlPlan = ConcealmentPlan.build(engine: yamlEngine, selection: nil, chromeMode: .technicalIDE)

        let yamlFM = try XCTUnwrap(yamlPlan.frontmatter)
        XCTAssertEqual(yamlFM.kind, .yaml)
        XCTAssertEqual(sliceUTF16(yamlMarkdown, range: yamlFM.openingFenceRange), "---")
        XCTAssertEqual(yamlFM.closingFenceRange.map { sliceUTF16(yamlMarkdown, range: $0) }, "---")
        XCTAssertEqual(
            yamlFM.keyRanges.map { sliceUTF16(yamlMarkdown, range: $0) },
            ["title", "url", "author", "name", "tags", "escaped"]
        )

        let yamlFenceSpans = yamlPlan.semanticSpans.filter { $0.kind == .frontmatterFence }
        let yamlKeySpans = yamlPlan.semanticSpans.filter { $0.kind == .frontmatterKey }
        XCTAssertEqual(yamlFenceSpans.count, 2)
        XCTAssertEqual(yamlKeySpans.count, 6)

        XCTAssertEqual(yamlPlan.concealedSpans.count, 2)
        for span in yamlPlan.concealedSpans {
            XCTAssertGreaterThanOrEqual(span.range.lowerBound, yamlFM.fullRange.upperBound)
        }
        XCTAssertTrue(yamlPlan.strippedProse.proseText.contains("title: **Literal Bold**"))
        XCTAssertTrue(yamlPlan.strippedProse.proseText.contains("Body bold text"))

        let tomlMarkdown = """
        +++
        title = "**Literal**"
        # ignored = true
        [author]
        name = "<user@example.com>" # trailing comment
        [[links]]
        href = "https://example.com"
        +++

        Body *italic*
        """
        let tomlEngine = DualGrammarEngine(tomlMarkdown, stabilize: false)
        let tomlPlan = ConcealmentPlan.build(engine: tomlEngine, selection: nil, chromeMode: .technicalIDE)

        let tomlFM = try XCTUnwrap(tomlPlan.frontmatter)
        XCTAssertEqual(tomlFM.kind, .toml)
        XCTAssertEqual(sliceUTF16(tomlMarkdown, range: tomlFM.openingFenceRange), "+++")
        XCTAssertEqual(tomlFM.closingFenceRange.map { sliceUTF16(tomlMarkdown, range: $0) }, "+++")
        XCTAssertEqual(
            tomlFM.keyRanges.map { sliceUTF16(tomlMarkdown, range: $0) },
            ["title", "[author]", "name", "[[links]]", "href"]
        )

        XCTAssertEqual(tomlPlan.concealedSpans.count, 2)
        for span in tomlPlan.concealedSpans {
            XCTAssertGreaterThanOrEqual(span.range.lowerBound, tomlFM.fullRange.upperBound)
        }
        XCTAssertTrue(tomlPlan.strippedProse.proseText.contains("title = \"**Literal**\""))
        XCTAssertTrue(tomlPlan.strippedProse.proseText.contains("Body italic"))
    }

    func testTier1AutolinksAndBackslashEscapes() throws {
        let markdown = "Visit <https://example.com/a> or <user@example.com> with \\* \\_ \\[ \\] \\\\ \\` end."
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        let pairs = plan.concealedSpans.map { (sliceUTF16(markdown, range: $0.range), $0.kind) }
        XCTAssertEqual(
            pairs.map(\.0),
            ["<", ">", "<", ">", "\\", "\\", "\\", "\\", "\\", "\\"]
        )
        XCTAssertEqual(
            pairs.map(\.1),
            [
                .autolinkOpening,
                .autolinkClosing,
                .autolinkOpening,
                .autolinkClosing,
                .backslashEscape,
                .backslashEscape,
                .backslashEscape,
                .backslashEscape,
                .backslashEscape,
                .backslashEscape,
            ]
        )
        XCTAssertTrue(plan.concealedSpans.allSatisfy { !$0.kind.isBlockLevel })

        let linkSpans = plan.semanticSpans.filter { $0.kind == .link }
        XCTAssertEqual(
            linkSpans.map { sliceUTF16(markdown, range: $0.range) },
            ["https://example.com/a", "user@example.com"]
        )

        XCTAssertEqual(
            plan.strippedProse.proseText,
            "Visit https://example.com/a or user@example.com with * _ [ ] \\ ` end."
        )

        let uriOwner = plan.concealedSpans[0].ownerNodeRange
        for pos in [uriOwner.lowerBound.rawValue, uriOwner.lowerBound.rawValue + 5, uriOwner.upperBound.rawValue] {
            let active = ConcealmentPlan.build(engine: engine, selection: try caret(pos), chromeMode: .technicalIDE)
            XCTAssertEqual(
                active.revealedDelimiterSpans.map { sliceUTF16(markdown, range: $0.range) },
                ["<", ">"]
            )
            XCTAssertTrue(active.strippedProse.proseText.contains("<https://example.com/a>"))
        }

        let escapeOwner = plan.concealedSpans[4].ownerNodeRange
        XCTAssertEqual(sliceUTF16(markdown, range: escapeOwner), "\\*")
        for pos in escapeOwner.lowerBound.rawValue...escapeOwner.upperBound.rawValue {
            let active = ConcealmentPlan.build(engine: engine, selection: try caret(pos), chromeMode: .technicalIDE)
            XCTAssertEqual(
                active.revealedDelimiterSpans.map { sliceUTF16(markdown, range: $0.range) },
                ["\\"]
            )
            XCTAssertTrue(active.strippedProse.proseText.contains("\\*"))
        }

        assertSymmetricAtomicSteps(markdown: markdown, plan: plan)
    }

    func testTier1PartialViewportClippingAndCRLF() throws {
        let markdown = [
            "---",
            "title: CRLF Test",
            "---",
            "",
            "- parent",
            "  - [x] nested done <https://example.com>",
            "  - [ ] nested open \\*star\\*",
            "",
            "---",
            "",
            "| A | B |",
            "| - | - |",
            "| **x** | y |",
            "",
        ].joined(separator: "\r\n")

        let engine = DualGrammarEngine(markdown, stabilize: false)
        let fullPlan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        for span in fullPlan.concealedSpans {
            let text = sliceUTF16(markdown, range: span.range)
            XCTAssertFalse(text.contains("\r"), "Concealed span must not contain CR: \(text)")
            XCTAssertFalse(text.contains("\n"), "Concealed span must not contain LF: \(text)")
        }

        let line5 = try XCTUnwrap(DocumentLineIndex(exact: 5))
        let line11 = try XCTUnwrap(DocumentLineIndex(exact: 11))
        let partialPlan = ConcealmentPlan.build(
            engine: engine,
            lineRange: line5...line11,
            selection: nil,
            chromeMode: .technicalIDE
        )

        for span in partialPlan.concealedSpans {
            XCTAssertGreaterThanOrEqual(span.range.lowerBound, partialPlan.viewportUTF16Range.lowerBound)
            XCTAssertLessThanOrEqual(span.range.upperBound, partialPlan.viewportUTF16Range.upperBound)
            let text = sliceUTF16(markdown, range: span.range)
            XCTAssertFalse(text.contains("\r"))
            XCTAssertFalse(text.contains("\n"))
        }

        let nestedTasks = partialPlan.taskCheckboxes
        XCTAssertEqual(nestedTasks.count, 2)
        XCTAssertEqual(nestedTasks.map(\.depth), [2, 2])
        XCTAssertEqual(partialPlan.thematicBreaks.count, 1)
        XCTAssertEqual(partialPlan.pipeTables.count, 1)
        XCTAssertEqual(partialPlan.pipeTables[0].pipeDelimiterRanges.count, 6)

        let partialProse = partialPlan.strippedProse
        XCTAssertEqual(partialProse.proseUTF16Length, partialProse.proseText.utf16.count)
        for p in 0...partialProse.proseUTF16Length {
            let po = try utf16Offset(p)
            XCTAssertEqual(
                partialProse.proseOffset(for: partialProse.sourceOffset(forProseOffset: po, preferAfterHidden: false)),
                po
            )
            XCTAssertEqual(
                partialProse.proseOffset(for: partialProse.sourceOffset(forProseOffset: po, preferAfterHidden: true)),
                po
            )
        }
    }

    func testTier1EdgeCasesEmptyItemsSameLineNestingAndAdjacentDelimiters() throws {
        let markdown = """
        ---
        key: value
        ---

        -
        - - same line nested
        - ---

        >- tight quote list
        >---

          ***

        **<https://example.com>** and \\\\*ital*
        """
        let engine = DualGrammarEngine(markdown, stabilize: false)
        let plan = ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)

        let fm = try XCTUnwrap(plan.frontmatter)
        XCTAssertEqual(fm.kind, .yaml)
        XCTAssertEqual(fm.closingFenceRange.map { sliceUTF16(markdown, range: $0) }, "---")
        XCTAssertEqual(fm.keyRanges.map { sliceUTF16(markdown, range: $0) }, ["key"])

        var prevEnd = UTF16CodeUnitOffset.zero
        for span in plan.concealedSpans {
            XCTAssertGreaterThanOrEqual(span.range.lowerBound, prevEnd)
            XCTAssertLessThan(span.range.lowerBound, span.range.upperBound)
            prevEnd = span.range.upperBound
            for marker in plan.hangingMarkers {
                let overlaps = span.range.lowerBound < marker.prefixRange.upperBound
                    && span.range.upperBound > marker.prefixRange.lowerBound
                XCTAssertFalse(overlaps, "Concealed span overlapped hanging marker on tight quote")
            }
        }

        let indentedBreak = try XCTUnwrap(plan.thematicBreaks.first { sliceUTF16(markdown, range: $0.range) == "  ***" })
        let col0Plan = ConcealmentPlan.build(
            engine: engine,
            selection: UTF16Range(emptyAt: indentedBreak.range.lowerBound),
            chromeMode: .technicalIDE
        )
        let revealedBreak = try XCTUnwrap(col0Plan.thematicBreaks.first { $0.line == indentedBreak.line })
        XCTAssertTrue(revealedBreak.isRevealed)

        XCTAssertTrue(plan.strippedProse.proseText.contains("https://example.com and \\ital"))
        assertSymmetricAtomicSteps(markdown: markdown, plan: plan)

        let emptyItem = try XCTUnwrap(plan.listItems.first)
        XCTAssertTrue(emptyItem.contentRange.isEmpty)
    }

    private func assertSymmetricAtomicSteps(markdown: String, plan: ConcealmentPlan, file: StaticString = #filePath, line: UInt = #line) {
        let totalUTF16 = markdown.utf16.count
        var forwardStops: [Int] = [0]
        var cursor = 0
        while cursor < totalUTF16 {
            let nextIdx = markdown.index(after: String.Index(utf16Offset: cursor, in: markdown))
            let proposedRaw = nextIdx.utf16Offset(in: markdown)
            guard let proposed = UTF16CodeUnitOffset(exact: proposedRaw) else {
                XCTFail("Invalid proposed offset \(proposedRaw)", file: file, line: line)
                return
            }
            let resolved = plan.resolveAtomicStep(proposed: proposed, direction: .forward)
            XCTAssertNil(plan.atomicSkipRange(containing: resolved), file: file, line: line)
            XCTAssertGreaterThan(resolved.rawValue, cursor, file: file, line: line)
            cursor = resolved.rawValue
            forwardStops.append(cursor)
        }

        var backwardStops: [Int] = [totalUTF16]
        cursor = totalUTF16
        while cursor > 0 {
            let prevIdx = markdown.index(before: String.Index(utf16Offset: cursor, in: markdown))
            let proposedRaw = prevIdx.utf16Offset(in: markdown)
            guard let proposed = UTF16CodeUnitOffset(exact: proposedRaw) else {
                XCTFail("Invalid proposed offset \(proposedRaw)", file: file, line: line)
                return
            }
            let resolved = plan.resolveAtomicStep(proposed: proposed, direction: .backward)
            XCTAssertNil(plan.atomicSkipRange(containing: resolved), file: file, line: line)
            XCTAssertLessThan(resolved.rawValue, cursor, file: file, line: line)
            cursor = resolved.rawValue
            backwardStops.append(cursor)
        }

        XCTAssertEqual(forwardStops, backwardStops.reversed(), file: file, line: line)
    }
}
