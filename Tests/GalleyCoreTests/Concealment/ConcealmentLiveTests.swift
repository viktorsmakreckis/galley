import Foundation
import XCTest
@testable import GalleyCore

final class ConcealmentLiveTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadCorpusFile(named filename: String) throws -> String {
        let url = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
            .appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            XCTFail("Missing generated corpus file at \(url.path); run python3 scripts/generate-corpus.py")
            return ""
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private struct InvariantViolationCounts {
        var singleLineAndParagraphViolations = 0
        var orderingAndOverlapViolations = 0
        var selectionIntersectionViolations = 0
        var atomicSkipViolations = 0
        var strippedProseViolations = 0

        var total: Int {
            singleLineAndParagraphViolations
                + orderingAndOverlapViolations
                + selectionIntersectionViolations
                + atomicSkipViolations
                + strippedProseViolations
        }
    }

    func testShowcaseUnicodeAndGFMCorpusSweepInvariants() throws {
        let corpusFiles = [
            "showcase_sample.md",
            "hostile_unicode.md",
            "gfm_edge_cases.md",
        ]

        var totalPlansVerified = 0

        for filename in corpusFiles {
            let markdown = try loadCorpusFile(named: filename)
            XCTAssertFalse(markdown.isEmpty, "Corpus file \(filename) must not be empty")

            let engine = DualGrammarEngine(markdown, stabilize: true)
            let utf16Units = Array(markdown.utf16)
            let totalUTF16 = utf16Units.count
            let inlineUTF16Ranges = collectInlineContainerUTF16Ranges(engine: engine)

            for chromeMode in EditorChromeMode.allCases {
                let baselinePlan = ConcealmentPlan.build(
                    engine: engine,
                    selection: nil,
                    chromeMode: chromeMode
                )
                XCTAssertFalse(
                    baselinePlan.concealedSpans.isEmpty,
                    "Expected concealed spans in \(filename) (\(chromeMode))"
                )

                var sweepSelections: [UTF16Range?] = [nil]
                var seenSelectionKeys: Set<UInt64> = []

                func addSelection(_ range: UTF16Range) {
                    let key = (UInt64(range.lowerBound.rawValue) << 32) | UInt64(range.upperBound.rawValue)
                    if seenSelectionKeys.insert(key).inserted {
                        sweepSelections.append(range)
                    }
                }

                for span in baselinePlan.concealedSpans {
                    let lower = span.range.lowerBound.rawValue
                    let upper = span.range.upperBound.rawValue
                    let mid = (lower + upper) / 2

                    let caretCandidates = [
                        max(0, lower - 1),
                        lower,
                        mid,
                        upper,
                        min(totalUTF16, upper + 1),
                    ]
                    for pos in caretCandidates {
                        if let offset = UTF16CodeUnitOffset(exact: pos) {
                            addSelection(UTF16Range(emptyAt: offset))
                        }
                    }

                    addSelection(span.range)
                    let edgeStart = max(0, lower - 1)
                    let edgeEnd = min(totalUTF16, lower + 1)
                    if let s = UTF16CodeUnitOffset(exact: edgeStart),
                       let e = UTF16CodeUnitOffset(exact: edgeEnd),
                       let overlap = UTF16Range(lowerBound: s, upperBound: e)
                    {
                        addSelection(overlap)
                    }
                }

                var violations = InvariantViolationCounts()
                for selection in sweepSelections {
                    let plan = ConcealmentPlan.build(
                        engine: engine,
                        selection: selection,
                        chromeMode: chromeMode
                    )
                    totalPlansVerified += 1
                    auditInvariants(
                        plan: plan,
                        sourceUTF16: utf16Units,
                        inlineContainerRanges: inlineUTF16Ranges,
                        violations: &violations
                    )
                }

                XCTAssertEqual(
                    violations.singleLineAndParagraphViolations,
                    0,
                    "\(filename) (\(chromeMode)) single-line/paragraph violations"
                )
                XCTAssertEqual(
                    violations.orderingAndOverlapViolations,
                    0,
                    "\(filename) (\(chromeMode)) ordering/overlap violations"
                )
                XCTAssertEqual(
                    violations.selectionIntersectionViolations,
                    0,
                    "\(filename) (\(chromeMode)) active selection intersection violations"
                )
                XCTAssertEqual(
                    violations.atomicSkipViolations,
                    0,
                    "\(filename) (\(chromeMode)) atomic skip violations"
                )
                XCTAssertEqual(
                    violations.strippedProseViolations,
                    0,
                    "\(filename) (\(chromeMode)) stripped prose violations"
                )
                XCTAssertEqual(violations.total, 0)
            }
        }

        XCTAssertGreaterThan(totalPlansVerified, 500)
    }

    func testShowcaseAndGFMProseOmissionAndChromeModeMarkers() throws {
        let showcase = try loadCorpusFile(named: "showcase_sample.md")
        let showcaseEngine = DualGrammarEngine(showcase, stabilize: true)

        let showcaseIDE = ConcealmentPlan.build(engine: showcaseEngine, selection: nil, chromeMode: .technicalIDE)
        let showcaseMono = ConcealmentPlan.build(engine: showcaseEngine, selection: nil, chromeMode: .monospaceWriter)

        let prose = showcaseIDE.strippedProse.proseText
        XCTAssertTrue(prose.contains("Galley keeps plain-text Markdown on disk while rendering quiet, readable prose on screen."))
        XCTAssertTrue(prose.contains("Edit NSTextLayoutManager tokens directly without leaving your document."))
        XCTAssertTrue(prose.contains("See the TextKit 2 architecture notes for layout fragment behavior."))
        XCTAssertFalse(prose.contains("**plain-text Markdown**"))
        XCTAssertFalse(prose.contains("*quiet, readable prose*"))
        XCTAssertFalse(prose.contains("`NSTextLayoutManager`"))
        XCTAssertFalse(prose.contains("](https://developer.apple.com/documentation/appkit/textkit)"))
        XCTAssertTrue(prose.contains("func concealRange(_ range: NSTextRange, in layoutManager: NSTextLayoutManager)"))

        XCTAssertEqual(
            showcaseIDE.hangingMarkers.filter {
                switch $0.kind {
                case .fencedCodeOpening, .fencedCodeClosing: return true
                default: return false
                }
            }.count,
            0
        )
        XCTAssertEqual(
            showcaseMono.hangingMarkers.filter {
                switch $0.kind {
                case .fencedCodeOpening, .fencedCodeClosing: return true
                default: return false
                }
            }.count,
            2
        )

        let gfm = try loadCorpusFile(named: "gfm_edge_cases.md")
        let gfmEngine = DualGrammarEngine(gfm, stabilize: true)
        let gfmIDE = ConcealmentPlan.build(engine: gfmEngine, selection: nil, chromeMode: .technicalIDE)
        let gfmMono = ConcealmentPlan.build(engine: gfmEngine, selection: nil, chromeMode: .monospaceWriter)

        let gfmProse = gfmIDE.strippedProse.proseText
        XCTAssertTrue(gfmProse.contains("Some intro paragraph with bold, italic, strikethrough, and inline code."))
        XCTAssertTrue(gfmProse.contains("## Heading With Code and Ref Link"))
        XCTAssertFalse(gfmProse.contains("[Ref Link][ref1]"))
        XCTAssertTrue(gfmProse.contains("| Alpha | beta | gamma |"))
        XCTAssertTrue(gfmProse.contains("| link | del | 123 |"))
        XCTAssertTrue(gfmProse.contains("# Not A Heading Inside Backtick Fence"))
        XCTAssertTrue(gfmProse.contains("# Fake Heading After Unclosed Fence"))

        let gfmHeadingMarkers = gfmIDE.hangingMarkers.filter {
            if case .heading = $0.kind { return true }
            return false
        }
        XCTAssertEqual(gfmHeadingMarkers.count, 5)
        XCTAssertEqual(gfmHeadingMarkers.map(\.displayText), ["#", "##", "###", "####", "###"])

        XCTAssertEqual(gfmIDE.fencedCodeBlocks.count, 3)
        XCTAssertNotNil(gfmIDE.fencedCodeBlocks[0].closingDelimiterRange)
        XCTAssertNotNil(gfmIDE.fencedCodeBlocks[1].closingDelimiterRange)
        XCTAssertNil(gfmIDE.fencedCodeBlocks[2].closingDelimiterRange)

        XCTAssertEqual(
            gfmIDE.hangingMarkers.filter {
                switch $0.kind {
                case .fencedCodeOpening, .fencedCodeClosing: return true
                default: return false
                }
            }.count,
            0
        )
        XCTAssertEqual(
            gfmMono.hangingMarkers.filter {
                switch $0.kind {
                case .fencedCodeOpening, .fencedCodeClosing: return true
                default: return false
                }
            }.count,
            5
        )

        for fence in gfmIDE.fencedCodeBlocks {
            for span in gfmIDE.concealedSpans {
                let overlapsFence = span.range.lowerBound < fence.fullRange.upperBound
                    && span.range.upperBound > fence.fullRange.lowerBound
                XCTAssertFalse(overlapsFence, "Concealed span leaked inside fenced code block")
            }
        }

        let unicode = try loadCorpusFile(named: "hostile_unicode.md")
        let unicodeEngine = DualGrammarEngine(unicode, stabilize: true)
        let unicodePlan = ConcealmentPlan.build(engine: unicodeEngine, selection: nil, chromeMode: .technicalIDE)
        let unicodeProse = unicodePlan.strippedProse.proseText
        XCTAssertTrue(unicodeProse.contains("Family 👩‍👩‍👧‍👦 bold emoji and flag 🇺🇸 italic and skin-tone 🧑🏽‍💻 code and link 🏳️‍🌈."))
        XCTAssertTrue(unicodeProse.contains("日本語の太字テキストと斜体とコードが混在しています。"))
        XCTAssertTrue(unicodeProse.contains("Mixed RTL: مرحبا بالعالم and שלום עולם with [رابط](https://example.org) inside Latin prose."))
        XCTAssertFalse(unicodeProse.contains("**boldword**"))
        XCTAssertFalse(unicodeProse.contains("`token`"))
    }

    func testTier1CombinedFixtureSweepInvariants() throws {
        let yamlFixture = """
        ---
        title: Tier 1 Sweep **Literal**
        author:
          name: Galley <dev@example.com>
        # comment: skip
        tags:
          - markdown
        ---

        # Tier 1 Overview

        - **First** item with <https://galley.example.com/docs> and \\*escaped\\*
          * Nested bullet with <team@example.com>
            + Deep bullet with \\\\ and \\[brackets\\]
        1. Ordered item one
           2) Nested ordered item

        - [x] Completed task with *italic*
          - [ ] Pending nested task
        1. [ ] Ordered pending task
        2) [X] Ordered completed task

        > - Quoted unordered item
        >   - [x] Quoted nested task
        > ---

        ---

        ***

        | Column A | Column B |
        | :--- | ---: |
        | **Alpha** | a \\| b |
        | <https://example.org> | `code` |

        Plain A | Plain B
        --- | ---
        *one* | two
        """

        let tomlFixture = """
        +++
        title = "TOML **Literal**"
        [meta]
        url = "<https://example.com>"
        +++

        - [ ] After TOML \\*ok\\*
        """

        var totalPlansVerified = 0

        for (label, markdown) in [("yaml-combined", yamlFixture), ("toml-combined", tomlFixture)] {
            let engine = DualGrammarEngine(markdown, stabilize: true)
            let utf16Units = Array(markdown.utf16)
            let totalUTF16 = utf16Units.count
            let inlineUTF16Ranges = collectInlineContainerUTF16Ranges(engine: engine)

            for chromeMode in EditorChromeMode.allCases {
                let baselinePlan = ConcealmentPlan.build(
                    engine: engine,
                    selection: nil,
                    chromeMode: chromeMode
                )
                XCTAssertFalse(baselinePlan.concealedSpans.isEmpty, "Expected concealed spans in \(label)")
                XCTAssertNotNil(baselinePlan.frontmatter, "Expected frontmatter in \(label)")
                if label == "yaml-combined" {
                    XCTAssertFalse(baselinePlan.listItems.isEmpty)
                    XCTAssertFalse(baselinePlan.taskCheckboxes.isEmpty)
                    XCTAssertFalse(baselinePlan.thematicBreaks.isEmpty)
                    XCTAssertEqual(baselinePlan.pipeTables.count, 2)
                    XCTAssertTrue(baselinePlan.strippedProse.proseText.contains("First item with https://galley.example.com/docs and *escaped*"))
                    XCTAssertTrue(baselinePlan.strippedProse.proseText.contains("1. Ordered pending task"))
                    XCTAssertTrue(baselinePlan.strippedProse.proseText.contains("| Alpha | a | b |"))
                }

                var sweepSelections: [UTF16Range?] = [nil]
                var seenSelectionKeys: Set<UInt64> = []

                func addSelection(_ range: UTF16Range) {
                    let key = (UInt64(range.lowerBound.rawValue) << 32) | UInt64(range.upperBound.rawValue)
                    if seenSelectionKeys.insert(key).inserted {
                        sweepSelections.append(range)
                    }
                }

                for span in baselinePlan.concealedSpans {
                    let lower = span.range.lowerBound.rawValue
                    let upper = span.range.upperBound.rawValue
                    let mid = (lower + upper) / 2

                    for pos in [max(0, lower - 1), lower, mid, upper, min(totalUTF16, upper + 1)] {
                        if let offset = UTF16CodeUnitOffset(exact: pos) {
                            addSelection(UTF16Range(emptyAt: offset))
                        }
                    }
                    addSelection(span.range)
                    let edgeStart = max(0, lower - 1)
                    let edgeEnd = min(totalUTF16, lower + 1)
                    if let s = UTF16CodeUnitOffset(exact: edgeStart),
                       let e = UTF16CodeUnitOffset(exact: edgeEnd),
                       let overlap = UTF16Range(lowerBound: s, upperBound: e)
                    {
                        addSelection(overlap)
                    }
                }

                var violations = InvariantViolationCounts()
                for selection in sweepSelections {
                    let plan = ConcealmentPlan.build(
                        engine: engine,
                        selection: selection,
                        chromeMode: chromeMode
                    )
                    totalPlansVerified += 1
                    auditInvariants(
                        plan: plan,
                        sourceUTF16: utf16Units,
                        inlineContainerRanges: inlineUTF16Ranges,
                        violations: &violations
                    )
                }

                XCTAssertEqual(violations.total, 0, "\(label) (\(chromeMode)) violations: \(violations)")
            }
        }

        XCTAssertGreaterThan(totalPlansVerified, 100)
    }

    private func collectInlineContainerUTF16Ranges(engine: DualGrammarEngine) -> [UTF16Range] {
        var ranges: [UTF16Range] = []
        engine.withBlockTree { blockTree in
            SyntaxNode.forEachDescendant(of: blockTree.rootNode(), in: nil) { node in
                if SyntaxNode.isType(node, "inline") || SyntaxNode.isType(node, "pipe_table_cell") {
                    let byteRange = SyntaxNode.byteRange(of: node)
                    if let utf16 = engine.bridge.utf16Range(for: byteRange, in: engine.buffer) {
                        ranges.append(utf16)
                    }
                    return false
                }
                if SyntaxNode.isType(node, "fenced_code_block")
                    || SyntaxNode.isType(node, "indented_code_block")
                    || SyntaxNode.isType(node, "html_block")
                    || SyntaxNode.isType(node, "minus_metadata")
                    || SyntaxNode.isType(node, "plus_metadata")
                {
                    return false
                }
                return true
            }
        }
        return ranges
    }

    private func auditInvariants(
        plan: ConcealmentPlan,
        sourceUTF16: [UInt16],
        inlineContainerRanges: [UTF16Range],
        violations: inout InvariantViolationCounts
    ) {
        let viewport = plan.viewportUTF16Range

        var previousConcealedEnd = -1
        for span in plan.concealedSpans {
            let lower = span.range.lowerBound.rawValue
            let upper = span.range.upperBound.rawValue

            if lower >= upper
                || lower < viewport.lowerBound.rawValue
                || upper > viewport.upperBound.rawValue
                || span.range.lowerBound < span.ownerNodeRange.lowerBound
                || span.range.upperBound > span.ownerNodeRange.upperBound
            {
                violations.singleLineAndParagraphViolations += 1
            }

            if lower < upper && upper <= sourceUTF16.count {
                for idx in lower..<upper {
                    let unit = sourceUTF16[idx]
                    if unit == 0x000A || unit == 0x000D {
                        violations.singleLineAndParagraphViolations += 1
                        break
                    }
                }
            }

            if !span.kind.isBlockLevel {
                let containedInInline = inlineContainerRanges.contains { container in
                    span.ownerNodeRange.lowerBound >= container.lowerBound
                        && span.ownerNodeRange.upperBound <= container.upperBound
                }
                if !containedInInline {
                    violations.singleLineAndParagraphViolations += 1
                }
            } else {
                let matchesBlockDescriptor: Bool
                switch span.kind {
                case .listMarker:
                    matchesBlockDescriptor = plan.listItems.contains { item in
                        item.markerKind.isUnordered
                            && !item.hasTaskCheckbox
                            && item.prefixRange == span.ownerNodeRange
                    }
                case .taskListMarker:
                    matchesBlockDescriptor = plan.taskCheckboxes.contains { task in
                        task.markerPrefixRange == span.ownerNodeRange
                    }
                case .thematicBreak:
                    matchesBlockDescriptor = plan.thematicBreaks.contains { rule in
                        rule.range == span.ownerNodeRange
                    }
                default:
                    matchesBlockDescriptor = false
                }
                if !matchesBlockDescriptor {
                    violations.singleLineAndParagraphViolations += 1
                }
            }

            if lower < previousConcealedEnd {
                violations.orderingAndOverlapViolations += 1
            }
            previousConcealedEnd = upper

            for marker in plan.hangingMarkers {
                if span.range.lowerBound < marker.prefixRange.upperBound
                    && span.range.upperBound > marker.prefixRange.lowerBound
                {
                    violations.orderingAndOverlapViolations += 1
                }
                if span.range.lowerBound < marker.markerRange.upperBound
                    && span.range.upperBound > marker.markerRange.lowerBound
                {
                    violations.orderingAndOverlapViolations += 1
                }
            }

            if let selection = plan.selection {
                if selection.isEmpty {
                    let caret = selection.lowerBound
                    if span.range.lowerBound <= caret && caret <= span.range.upperBound {
                        violations.selectionIntersectionViolations += 1
                    }
                } else {
                    if selection.lowerBound < span.range.upperBound
                        && selection.upperBound > span.range.lowerBound
                    {
                        violations.selectionIntersectionViolations += 1
                    }
                }
            }
        }

        var revealedIdx = 0
        for concealed in plan.concealedSpans {
            while revealedIdx < plan.revealedDelimiterSpans.count
                && plan.revealedDelimiterSpans[revealedIdx].range.upperBound <= concealed.range.lowerBound
            {
                revealedIdx += 1
            }
            if revealedIdx < plan.revealedDelimiterSpans.count
                && plan.revealedDelimiterSpans[revealedIdx].range.lowerBound < concealed.range.upperBound
            {
                violations.orderingAndOverlapViolations += 1
            }
        }

        var previousSkipEnd = -1
        for skip in plan.atomicSkipRanges {
            let lower = skip.range.lowerBound.rawValue
            let upper = skip.range.upperBound.rawValue
            if lower >= upper || lower <= previousSkipEnd {
                violations.atomicSkipViolations += 1
            }
            previousSkipEnd = upper

            if lower < sourceUTF16.count && isLowSurrogate(sourceUTF16[lower]) {
                violations.atomicSkipViolations += 1
            }
            if upper < sourceUTF16.count && isLowSurrogate(sourceUTF16[upper]) {
                violations.atomicSkipViolations += 1
            }

            if upper - lower >= 2,
               let lowerPlusOne = UTF16CodeUnitOffset(exact: lower + 1),
               let upperMinusOne = UTF16CodeUnitOffset(exact: upper - 1)
            {
                let forwardResolved = plan.resolveAtomicStep(
                    proposed: lowerPlusOne,
                    direction: .forward
                )
                let backwardResolved = plan.resolveAtomicStep(
                    proposed: upperMinusOne,
                    direction: .backward
                )
                if forwardResolved != skip.range.upperBound
                    || backwardResolved != skip.range.lowerBound
                    || plan.atomicSkipRange(containing: forwardResolved) != nil
                    || plan.atomicSkipRange(containing: backwardResolved) != nil
                {
                    violations.atomicSkipViolations += 1
                }
            }
        }

        let prose = plan.strippedProse
        if prose.hiddenRanges != plan.atomicSkipRanges.map(\.range) {
            violations.strippedProseViolations += 1
        }
        if prose.proseUTF16Length != prose.proseText.utf16.count {
            violations.strippedProseViolations += 1
        }

        var expectedUTF16: [UInt16] = []
        expectedUTF16.reserveCapacity(prose.proseUTF16Length)
        var cursor = viewport.lowerBound.rawValue
        for hidden in prose.hiddenRanges {
            if hidden.lowerBound.rawValue > cursor {
                expectedUTF16.append(contentsOf: sourceUTF16[cursor..<hidden.lowerBound.rawValue])
            }
            cursor = hidden.upperBound.rawValue
        }
        if cursor < viewport.upperBound.rawValue {
            expectedUTF16.append(contentsOf: sourceUTF16[cursor..<viewport.upperBound.rawValue])
        }
        if Array(prose.proseText.utf16) != expectedUTF16 {
            violations.strippedProseViolations += 1
        }

        if let firstSkip = plan.atomicSkipRanges.first {
            let subStart = max(viewport.lowerBound.rawValue, firstSkip.range.lowerBound.rawValue - 4)
            let subEnd = min(viewport.upperBound.rawValue, firstSkip.range.upperBound.rawValue + 4)
            if let s = UTF16CodeUnitOffset(exact: subStart),
               let e = UTF16CodeUnitOffset(exact: subEnd),
               let subRange = UTF16Range(lowerBound: s, upperBound: e)
            {
                let subProse = prose.proseText(for: subRange)
                let expectedSub = manualStrip(
                    sourceUTF16: sourceUTF16,
                    subrange: subStart..<subEnd,
                    hiddenRanges: prose.hiddenRanges
                )
                if subProse != expectedSub {
                    violations.strippedProseViolations += 1
                }
            }
        }
    }

    private func manualStrip(
        sourceUTF16: [UInt16],
        subrange: Range<Int>,
        hiddenRanges: [UTF16Range]
    ) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(subrange.count)
        var cursor = subrange.lowerBound
        for hidden in hiddenRanges {
            let hs = max(hidden.lowerBound.rawValue, subrange.lowerBound)
            let he = min(hidden.upperBound.rawValue, subrange.upperBound)
            guard hs < he else { continue }
            if hs > cursor {
                units.append(contentsOf: sourceUTF16[cursor..<hs])
            }
            cursor = max(cursor, he)
        }
        if cursor < subrange.upperBound {
            units.append(contentsOf: sourceUTF16[cursor..<subrange.upperBound])
        }
        return String(decoding: units, as: UTF16.self)
    }

    @inline(__always)
    private func isLowSurrogate(_ unit: UInt16) -> Bool {
        unit >= 0xDC00 && unit <= 0xDFFF
    }
}
