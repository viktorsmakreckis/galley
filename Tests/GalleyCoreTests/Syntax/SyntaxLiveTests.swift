import CTreeSitter
import Foundation
import XCTest
@testable import GalleyCore

final class SyntaxLiveTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private struct CommonMarkExample: Decodable {
        let example: Int
        let markdown: String
        let html: String
        let section: String
    }

    private struct ExpectedGFMHeading: Decodable {
        let level: Int
        let text: String
        let line: Int
    }

    func testCommonMark0312HeadingsParity() throws {
        let fixtureURL = Self.repoRootURL
            .appendingPathComponent("Tests")
            .appendingPathComponent("Fixtures")
            .appendingPathComponent("commonmark_0.31.2_spec.json")
        let data = try Data(contentsOf: fixtureURL)
        let examples = try JSONDecoder().decode([CommonMarkExample].self, from: data)
        XCTAssertEqual(examples.count, 652)

        var matchedCount = 0
        var mismatches: [(example: Int, expected: [Int], actual: [Int], hasFrontmatter: Bool)] = []

        for item in examples {
            let expectedLevels = Self.extractHTMLHeadingLevels(from: item.html)
            let engine = DualGrammarEngine(item.markdown, stabilize: false)
            let symbols = DocumentSymbolExtractor.extract(from: engine)
            let actualLevels = symbols.map(\.level)

            if actualLevels == expectedLevels {
                matchedCount += 1
            } else {
                mismatches.append((item.example, expectedLevels, actualLevels, engine.frontmatterRange != nil))
            }
        }

        XCTAssertEqual(matchedCount, 651, "Unexpected CommonMark mismatches: \(mismatches)")
        XCTAssertEqual(mismatches.count, 1)
        let onlyMismatch = try XCTUnwrap(mismatches.first)
        XCTAssertEqual(onlyMismatch.example, 96)
        XCTAssertEqual(onlyMismatch.expected, [2, 2])
        XCTAssertEqual(onlyMismatch.actual, [2])
        XCTAssertTrue(
            onlyMismatch.hasFrontmatter,
            "Example 96 divergence must be explained by EXTENSION_MINUS_METADATA frontmatter"
        )
    }

    func testGFMEdgeCasesHeadingsMatch() throws {
        let corpusDir = Self.repoRootURL
            .appendingPathComponent(".build")
            .appendingPathComponent("test-corpus")
            .appendingPathComponent("markdown")
        let markdownURL = corpusDir.appendingPathComponent("gfm_edge_cases.md")
        let expectedURL = corpusDir.appendingPathComponent("gfm_expected_headings.json")

        guard FileManager.default.fileExists(atPath: markdownURL.path),
              FileManager.default.fileExists(atPath: expectedURL.path)
        else {
            XCTFail("Missing generated GFM corpus at \(corpusDir.path); run python3 scripts/generate-corpus.py")
            return
        }

        let markdown = try String(contentsOf: markdownURL, encoding: .utf8)
        let expected = try JSONDecoder().decode([ExpectedGFMHeading].self, from: Data(contentsOf: expectedURL))
        XCTAssertEqual(expected.count, 7)

        let engine = DualGrammarEngine(markdown, stabilize: true)
        let symbols = DocumentSymbolExtractor.extract(from: engine)
        XCTAssertEqual(symbols.count, 7)

        for (index, pair) in zip(expected, symbols).enumerated() {
            let (exp, sym) = pair
            XCTAssertEqual(sym.level, exp.level, "Level mismatch at heading \(index)")
            XCTAssertEqual(sym.title, exp.text, "Text mismatch at heading \(index)")
            XCTAssertEqual(sym.line.oneBased, exp.line, "1-based line mismatch at heading \(index)")
        }
    }

    func testTenThousandRandomizedIncrementalEditsMatchColdParses() throws {
        let seedDoc = """
        # Galley Fuzz Document

        Intro paragraph with **bold**, *italic*, ~~strike~~, and `code`.

        > Quoted line with 日本語 and cafe\u{0301}
        > and emoji 👩‍👩‍👧‍👦 plus [link](https://galley.local).

        - List item one
          ### Nested Heading
        - List item two

        ```swift
        let x = 1
        ```

        | Name | Role | Due |
        | --- | :-: | --: |
        | Ann || May |
        ||Bob||

        Setext Title
        ------------
        """

        let engine = DualGrammarEngine(seedDoc, stabilize: true)
        var rng = LiveFuzzPRNG(seed: 0x6A11E7_10_000)

        struct UndoRecord {
            let range: UTF8ByteRange
            let previousBytes: [UInt8]
        }
        var undoStack: [UndoRecord] = []

        let snippets: [String] = [
            "a",
            " ",
            "\n",
            "\n\n",
            "**bold**",
            "*em*",
            "~~del~~",
            "`code`",
            "```\n",
            "```swift\n",
            "~~~\n",
            "# ",
            "## ",
            "### ",
            "> ",
            "- ",
            "---\n",
            "===\n",
            "|",
            "||",
            "\n|  |  |  |",
            "\n|Build|||\n",
            "[txt](https://x.test)",
            "日本語",
            "太字**強調**",
            "cafe\u{0301}",
            "a\u{0300}\u{0301}",
            "👩‍👩‍👧‍👦",
            "🧑🏽‍💻",
            "🏳️‍🌈",
            "\r\n",
        ]

        let imeSequences: [[String]] = [
            ["k", "か", "かん", "漢字"],
            ["n", "に", "にほん", "日本語"],
            ["e", "e\u{0301}", "é"],
        ]

        var totalEdits = 0
        var mismatches = 0
        var pendingIME: (startUTF16: Int, currentLengthUTF16: Int, steps: [String], stepIndex: Int)?

        while totalEdits < 10_000 {
            let textBefore = engine.buffer.fullString()
            let byteCountBefore = engine.buffer.byteCount
            let useViewport = (totalEdits % 3 != 0)

            var edited = false

            if var ime = pendingIME {
                if ime.stepIndex < ime.steps.count,
                   let startOff = UTF16CodeUnitOffset(exact: ime.startUTF16),
                   let utf16Range = UTF16Range(location: startOff, length: ime.currentLengthUTF16),
                   utf16Range.upperBound.rawValue <= engine.bridge.utf16CodeUnitCount,
                   let oldUTF8Range = engine.bridge.utf8Range(for: utf16Range, in: engine.buffer),
                   let oldBytes = engine.buffer.bytes(in: oldUTF8Range)
                {
                    let nextText = ime.steps[ime.stepIndex]
                    let viewport = makeViewport(around: oldUTF8Range.lowerBound.rawValue, totalBytes: byteCountBefore, enabled: useViewport)
                    if let res = engine.applyEdit(utf16Range: utf16Range, replacement: nextText, viewport: viewport) {
                        undoStack.append(UndoRecord(range: res.bridgeEdit.newByteRange, previousBytes: oldBytes))
                        ime.currentLengthUTF16 = nextText.utf16.count
                        ime.stepIndex += 1
                        pendingIME = ime.stepIndex < ime.steps.count ? ime : nil
                        edited = true
                    } else {
                        pendingIME = nil
                    }
                } else {
                    pendingIME = nil
                }
            }

            if !edited {
                let action = rng.nextInt(upperBound: 100)

                if action < 15 && !undoStack.isEmpty {
                    let record = undoStack.removeLast()
                    if record.range.upperBound.rawValue <= engine.buffer.byteCount {
                        let viewport = makeViewport(around: record.range.lowerBound.rawValue, totalBytes: byteCountBefore, enabled: useViewport)
                        if engine.applyEdit(utf8Range: record.range, replacementUTF8: record.previousBytes, viewport: viewport) != nil {
                            edited = true
                        }
                    }
                } else if action < 22 && byteCountBefore < 2400 {
                    let utf16Boundaries = validUTF16ScalarBoundaries(in: textBefore)
                    let pos = utf16Boundaries[rng.nextInt(upperBound: utf16Boundaries.count)]
                    let sequence = imeSequences[rng.nextInt(upperBound: imeSequences.count)]
                    if let startOff = UTF16CodeUnitOffset(exact: pos) {
                        let emptyRange = UTF16Range(emptyAt: startOff)
                        let firstStep = sequence[0]
                        let viewport = makeViewport(around: pos, totalBytes: byteCountBefore, enabled: useViewport)
                        if let res = engine.applyEdit(utf16Range: emptyRange, replacement: firstStep, viewport: viewport) {
                            undoStack.append(UndoRecord(range: res.bridgeEdit.newByteRange, previousBytes: []))
                            pendingIME = (pos, firstStep.utf16.count, sequence, 1)
                            edited = true
                        }
                    }
                } else {
                    let boundaries = validUTF8ScalarBoundaries(in: textBefore)
                    let startIndex = rng.nextInt(upperBound: boundaries.count)
                    let startByte = boundaries[startIndex]

                    let shouldDeleteHeavy = byteCountBefore > 2400
                    let shouldInsertOnly = byteCountBefore < 160
                    let maxSpanScalars: Int
                    if shouldInsertOnly {
                        maxSpanScalars = 0
                    } else if shouldDeleteHeavy {
                        maxSpanScalars = min(boundaries.count - 1 - startIndex, 80)
                    } else {
                        maxSpanScalars = min(boundaries.count - 1 - startIndex, 24)
                    }
                    let spanScalars = maxSpanScalars == 0 ? 0 : rng.nextInt(upperBound: maxSpanScalars + 1)
                    let endByte = boundaries[startIndex + spanScalars]

                    let replacement: String
                    if shouldDeleteHeavy && rng.nextInt(upperBound: 10) < 7 {
                        replacement = ""
                    } else if rng.nextInt(upperBound: 10) < 2 && endByte > startByte {
                        replacement = ""
                    } else {
                        replacement = snippets[rng.nextInt(upperBound: snippets.count)]
                    }

                    guard let low = UTF8ByteOffset(exact: startByte),
                          let high = UTF8ByteOffset(exact: endByte),
                          let utf8Range = UTF8ByteRange(lowerBound: low, upperBound: high),
                          let oldBytes = engine.buffer.bytes(in: utf8Range)
                    else {
                        continue
                    }

                    let viewport = makeViewport(around: startByte, totalBytes: byteCountBefore, enabled: useViewport)
                    let res: EngineEditResult?
                    if totalEdits % 2 == 0,
                       let utf16Range = engine.bridge.utf16Range(for: utf8Range, in: engine.buffer)
                    {
                        res = engine.applyEdit(utf16Range: utf16Range, replacement: replacement, viewport: viewport)
                    } else {
                        res = engine.applyEdit(utf8Range: utf8Range, replacementUTF8: Array(replacement.utf8), viewport: viewport)
                    }

                    if let res {
                        undoStack.append(UndoRecord(range: res.bridgeEdit.newByteRange, previousBytes: oldBytes))
                        if undoStack.count > 64 {
                            undoStack.removeFirst(32)
                        }
                        edited = true
                    }
                }
            }

            if !edited {
                continue
            }

            totalEdits += 1

            let currentBytes = engine.buffer.bytes(in: engine.buffer.fullRange) ?? []
            let cold = DualGrammarEngine(utf8Bytes: currentBytes, stabilize: false)

            let blockMatches = (engine.blockSExpression() == cold.blockSExpression())
            let bridgeMatches = (engine.bridge == cold.bridge)
            var inlineMatches = true
            if blockMatches {
                let incInlines = engine.allInlineSExpressions()
                let coldInlines = cold.allInlineSExpressions()
                if incInlines.count != coldInlines.count {
                    inlineMatches = false
                } else {
                    for (inc, cld) in zip(incInlines, coldInlines) {
                        if inc.descriptor != cld.descriptor || inc.sExpression != cld.sExpression {
                            inlineMatches = false
                            break
                        }
                    }
                }
            } else {
                inlineMatches = false
            }

            if !(blockMatches && bridgeMatches && inlineMatches) {
                mismatches += 1
                if mismatches == 1 {
                    XCTFail(
                        "Divergence at edit #\(totalEdits): blockMatches=\(blockMatches) bridgeMatches=\(bridgeMatches) inlineMatches=\(inlineMatches)"
                    )
                }
            }
        }

        XCTAssertEqual(totalEdits, 10_000)
        XCTAssertEqual(mismatches, 0, "Expected 0 incremental-vs-cold mismatches across 10,000 edits")
    }

    private func makeViewport(around byteOffset: Int, totalBytes: Int, enabled: Bool) -> UTF8ByteRange? {
        guard enabled else {
            return nil
        }
        let low = max(0, byteOffset - 128)
        let high = min(max(totalBytes, low), byteOffset + 256)
        guard let lower = UTF8ByteOffset(exact: low),
              let upper = UTF8ByteOffset(exact: high)
        else {
            return nil
        }
        return UTF8ByteRange(lowerBound: lower, upperBound: upper)
    }

    private func validUTF8ScalarBoundaries(in string: String) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(string.unicodeScalars.count + 1)
        var pos = 0
        offsets.append(0)
        for scalar in string.unicodeScalars {
            pos += scalar.utf8.count
            offsets.append(pos)
        }
        return offsets
    }

    private func validUTF16ScalarBoundaries(in string: String) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(string.unicodeScalars.count + 1)
        var pos = 0
        offsets.append(0)
        for scalar in string.unicodeScalars {
            pos += scalar.utf16.count
            offsets.append(pos)
        }
        return offsets
    }

    private static func extractHTMLHeadingLevels(from html: String) -> [Int] {
        var levels: [Int] = []
        let bytes = Array(html.utf8)
        var index = 0
        while index + 3 < bytes.count {
            if bytes[index] == UInt8(ascii: "<"),
               bytes[index + 1] == UInt8(ascii: "h"),
               bytes[index + 2] >= UInt8(ascii: "1"),
               bytes[index + 2] <= UInt8(ascii: "6")
            {
                let next = bytes[index + 3]
                if next == UInt8(ascii: ">") || next == UInt8(ascii: " ") {
                    levels.append(Int(bytes[index + 2] - UInt8(ascii: "0")))
                }
            }
            index += 1
        }
        return levels
    }
}

private struct LiveFuzzPRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 1 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(nextUInt64() % UInt64(upperBound))
    }
}
