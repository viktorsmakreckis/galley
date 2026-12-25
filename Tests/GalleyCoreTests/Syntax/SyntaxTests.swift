import CTreeSitter
import CTreeSitterMarkdown
import CTreeSitterMarkdownInline
import Foundation
import XCTest
@testable import GalleyCore

final class SyntaxTests: XCTestCase {
    func testUTF8GapBufferBasicOperationsAndBounds() throws {
        var empty = UTF8GapBuffer()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.byteCount, 0)
        XCTAssertEqual(empty.fullString(), "")
        XCTAssertNil(empty.byte(at: .zero))
        XCTAssertEqual(empty.bytes(in: .zero), [])
        XCTAssertEqual(empty.string(in: .zero), "")
        XCTAssertTrue(empty.equalsBytes(in: .zero, to: []))
        XCTAssertNotNil(empty.hash128(in: .zero))

        let oobRange = try XCTUnwrap(UTF8ByteRange(location: .zero, length: 1))
        XCTAssertNil(empty.bytes(in: oobRange))
        XCTAssertNil(empty.string(in: oobRange))
        XCTAssertFalse(empty.equalsBytes(in: oobRange, to: [0x61]))
        XCTAssertNil(empty.hash128(in: oobRange))
        XCTAssertFalse(empty.replaceBytes(in: oobRange, with: [0x61]))

        var copyTarget: [UInt8] = [1, 2, 3]
        XCTAssertFalse(empty.copyBytes(in: oobRange, into: &copyTarget))
        XCTAssertTrue(empty.copyBytes(in: .zero, into: &copyTarget))
        XCTAssertEqual(copyTarget, [])

        XCTAssertTrue(empty.replaceBytes(in: .zero, withUTF8Of: "Hello, 🌍!"))
        XCTAssertFalse(empty.isEmpty)
        XCTAssertEqual(empty.fullString(), "Hello, 🌍!")
        XCTAssertEqual(empty.byteCount, "Hello, 🌍!".utf8.count)
        XCTAssertEqual(empty.byte(at: .zero), UInt8(ascii: "H"))

        let worldRange = try XCTUnwrap(UTF8ByteRange(location: try XCTUnwrap(UTF8ByteOffset(exact: 7)), length: 4))
        XCTAssertEqual(empty.string(in: worldRange), "🌍")
        XCTAssertTrue(empty.equalsBytes(in: worldRange, to: Array("🌍".utf8)))
        XCTAssertFalse(empty.equalsBytes(in: worldRange, to: Array("🌎".utf8)))
        XCTAssertTrue(empty.copyBytes(in: worldRange, into: &copyTarget))
        XCTAssertEqual(copyTarget, Array("🌍".utf8))
    }

    func testUTF8GapBufferGapPositionInvarianceForEqualitySegmentsAndHash() throws {
        let text = "0123456789abcdef_日本語_👩‍👩‍👧‍👦_ghijklmnop"
        let reference = UTF8GapBuffer(text)
        let fullRange = reference.fullRange
        let referenceHash = try XCTUnwrap(reference.hash128(in: fullRange))

        let subStart = try XCTUnwrap(UTF8ByteOffset(exact: 5))
        let subRange = try XCTUnwrap(UTF8ByteRange(location: subStart, length: reference.byteCount - 10))
        let referenceSubHash = try XCTUnwrap(reference.hash128(in: subRange))
        let referenceSubBytes = try XCTUnwrap(reference.bytes(in: subRange))

        for splitPosition in 0...reference.byteCount {
            var variant = UTF8GapBuffer(text)
            let splitOffset = try XCTUnwrap(UTF8ByteOffset(exact: splitPosition))
            let insertRange = UTF8ByteRange(emptyAt: splitOffset)
            XCTAssertTrue(variant.replaceBytes(in: insertRange, with: [UInt8(ascii: "X"), UInt8(ascii: "Y")]))
            let deleteRange = try XCTUnwrap(UTF8ByteRange(location: splitOffset, length: 2))
            XCTAssertTrue(variant.replaceBytes(in: deleteRange, with: []))

            XCTAssertEqual(variant, reference)
            XCTAssertEqual(variant.fullString(), text)
            XCTAssertEqual(variant.hash128(in: fullRange), referenceHash)
            XCTAssertEqual(variant.hash128(in: subRange), referenceSubHash)
            XCTAssertTrue(variant.equalsBytes(in: subRange, to: referenceSubBytes))
            XCTAssertEqual(variant.string(in: subRange), reference.string(in: subRange))

            let reconstructed = variant.withSegments { prefix, suffix -> [UInt8] in
                var out: [UInt8] = []
                out.reserveCapacity(prefix.count + suffix.count)
                out.append(contentsOf: prefix)
                out.append(contentsOf: suffix)
                return out
            }
            XCTAssertEqual(reconstructed, Array(text.utf8))
        }

        var mutated = UTF8GapBuffer(text)
        let flipRange = try XCTUnwrap(UTF8ByteRange(location: try XCTUnwrap(UTF8ByteOffset(exact: 10)), length: 1))
        XCTAssertTrue(mutated.replaceBytes(in: flipRange, with: [UInt8(ascii: "Z")]))
        XCTAssertNotEqual(mutated, reference)
        XCTAssertNotEqual(mutated.hash128(in: fullRange), referenceHash)
    }

    func testUTF8GapBufferRandomizedEditsMatchOracle() throws {
        var rng = DeterministicPRNG(seed: 0x03_6A11E7_01)
        var buffer = UTF8GapBuffer("Initial seed content\nwith multiple lines\n")
        var oracle = Array("Initial seed content\nwith multiple lines\n".utf8)

        let payloads: [[UInt8]] = [
            [],
            Array("a".utf8),
            Array("hello world\n".utf8),
            Array("日本語テキスト".utf8),
            Array("👩‍👩‍👧‍👦".utf8),
            Array(repeating: UInt8(ascii: "x"), count: 1500),
        ]

        for _ in 0..<500 {
            let start = oracle.isEmpty ? 0 : rng.nextInt(upperBound: oracle.count + 1)
            let maxLen = min(oracle.count - start, 64)
            let length = maxLen == 0 ? 0 : rng.nextInt(upperBound: maxLen + 1)
            let payload = payloads[rng.nextInt(upperBound: payloads.count)]

            let range = try XCTUnwrap(
                UTF8ByteRange(location: try XCTUnwrap(UTF8ByteOffset(exact: start)), length: length)
            )
            XCTAssertTrue(buffer.replaceBytes(in: range, with: payload))
            oracle.replaceSubrange(start..<(start + length), with: payload)

            XCTAssertEqual(buffer.byteCount, oracle.count)
            XCTAssertEqual(buffer.bytes(in: buffer.fullRange), oracle)
            XCTAssertTrue(buffer.equalsBytes(in: buffer.fullRange, to: oracle))
        }
    }

    func testUTF8UTF16BridgeLineEndingsAndPointsMatchTreeSitter() throws {
        let empty = UTF8UTF16Bridge()
        XCTAssertEqual(empty.lineCount, 1)
        XCTAssertEqual(empty.utf8ByteCount, 0)
        XCTAssertEqual(empty.utf16CodeUnitCount, 0)
        XCTAssertEqual(empty.point(for: .zero), .zero)
        XCTAssertEqual(empty.utf8Offset(for: .zero), .zero)
        XCTAssertNil(empty.utf8Offset(for: try XCTUnwrap(SyntaxPoint(line: .zero, columnUTF8Bytes: 1))))
        XCTAssertEqual(empty.lineUTF8Range(for: .zero), .zero)
        XCTAssertEqual(empty.lineUTF16Range(for: .zero), .zero)

        let mixed = "a\r\nb\rc\nd\n"
        let buffer = UTF8GapBuffer(mixed)
        let bridge = UTF8UTF16Bridge(buffer: buffer)

        XCTAssertEqual(bridge.lineCount, 4)
        XCTAssertEqual(bridge.utf8ByteCount, mixed.utf8.count)
        XCTAssertEqual(bridge.utf16CodeUnitCount, mixed.utf16.count)

        let expectedPoints: [(Int, Int, Int)] = [
            (0, 0, 0),
            (1, 0, 1),
            (2, 0, 2),
            (3, 1, 0),
            (4, 1, 1),
            (5, 1, 2),
            (6, 1, 3),
            (7, 2, 0),
            (8, 2, 1),
            (9, 3, 0),
        ]

        for (byte, row, col) in expectedPoints {
            let offset = try XCTUnwrap(UTF8ByteOffset(exact: byte))
            let expectedPoint = try XCTUnwrap(
                SyntaxPoint(line: try XCTUnwrap(DocumentLineIndex(exact: row)), columnUTF8Bytes: col)
            )
            XCTAssertEqual(bridge.point(for: offset), expectedPoint)
            XCTAssertEqual(bridge.utf8Offset(for: expectedPoint), offset)
            XCTAssertEqual(bridge.lineIndex(for: offset), expectedPoint.line)
            XCTAssertEqual(bridge.utf16Offset(for: offset, in: buffer), UTF16CodeUnitOffset(exact: byte))
            XCTAssertEqual(bridge.utf8Offset(for: try XCTUnwrap(UTF16CodeUnitOffset(exact: byte)), in: buffer), offset)
        }

        XCTAssertNil(bridge.utf8Offset(for: try XCTUnwrap(SyntaxPoint(line: .zero, columnUTF8Bytes: 3))))
        XCTAssertNil(bridge.point(for: try XCTUnwrap(UTF8ByteOffset(exact: 10))))
        XCTAssertNil(bridge.lineUTF8Range(for: try XCTUnwrap(DocumentLineIndex(exact: 4))))
    }

    func testUTF8UTF16BridgeUnicodeBoundariesAndFastPath() throws {
        let text = "ascii line\n日本語\ncafe\u{0301}\na👩‍👩‍👧‍👦b"
        let buffer = UTF8GapBuffer(text)
        let bridge = UTF8UTF16Bridge(buffer: buffer)

        XCTAssertEqual(bridge.lineCount, 4)
        XCTAssertEqual(bridge.utf8ByteCount, text.utf8.count)
        XCTAssertEqual(bridge.utf16CodeUnitCount, text.utf16.count)

        for byte in 0...text.utf8.count {
            let offset = try XCTUnwrap(UTF8ByteOffset(exact: byte))
            XCTAssertEqual(
                bridge.utf16Offset(for: offset, in: buffer),
                offset.utf16Offset(in: text),
                "UTF-8->UTF-16 mismatch at byte \(byte)"
            )
        }

        for codeUnit in 0...text.utf16.count {
            let offset = try XCTUnwrap(UTF16CodeUnitOffset(exact: codeUnit))
            XCTAssertEqual(
                bridge.utf8Offset(for: offset, in: buffer),
                offset.utf8Offset(in: text),
                "UTF-16->UTF-8 mismatch at code unit \(codeUnit)"
            )
        }

        let emojiLineRange = try XCTUnwrap(bridge.lineUTF8Range(for: try XCTUnwrap(DocumentLineIndex(exact: 3))))
        let emojiStart = try XCTUnwrap(emojiLineRange.lowerBound.advanced(by: 1))
        XCTAssertNotNil(bridge.utf16Offset(for: emojiStart, in: buffer))
        XCTAssertNil(bridge.utf16Offset(for: try XCTUnwrap(emojiStart.advanced(by: 1)), in: buffer))
        XCTAssertNil(bridge.utf16Offset(for: try XCTUnwrap(emojiStart.advanced(by: 2)), in: buffer))
        XCTAssertNil(bridge.utf16Offset(for: try XCTUnwrap(emojiStart.advanced(by: 3)), in: buffer))
        let emojiUTF16Start = try XCTUnwrap(bridge.utf16Offset(for: emojiStart, in: buffer))
        XCTAssertNil(bridge.utf8Offset(for: try XCTUnwrap(emojiUTF16Start.advanced(by: 1)), in: buffer))
        XCTAssertEqual(
            bridge.utf8Offset(for: try XCTUnwrap(emojiUTF16Start.advanced(by: 2)), in: buffer),
            emojiStart.advanced(by: 4)
        )

        let fullUTF16Range = try XCTUnwrap(bridge.utf16Range(for: buffer.fullRange, in: buffer))
        XCTAssertEqual(fullUTF16Range.length, text.utf16.count)
        XCTAssertEqual(bridge.utf8Range(for: fullUTF16Range, in: buffer), buffer.fullRange)
    }

    func testSyntaxPointAndSyntaxRangeInvariants() throws {
        XCTAssertNil(SyntaxPoint(line: .zero, columnUTF8Bytes: -1))
        let p0 = SyntaxPoint.zero
        let p1 = try XCTUnwrap(SyntaxPoint(line: .zero, columnUTF8Bytes: 5))
        let p2 = try XCTUnwrap(SyntaxPoint(line: try XCTUnwrap(DocumentLineIndex(exact: 1)), columnUTF8Bytes: 0))
        XCTAssertLessThan(p0, p1)
        XCTAssertLessThan(p1, p2)
        XCTAssertEqual(SyntaxPoint(p1.tsPoint), p1)
        XCTAssertEqual(p1.description, "0:5")

        let byteRange = try XCTUnwrap(UTF8ByteRange(location: .zero, length: 5))
        XCTAssertNil(SyntaxRange(byteRange: byteRange, startPoint: p2, endPoint: p1))
        let syntaxRange = try XCTUnwrap(SyntaxRange(byteRange: byteRange, startPoint: p0, endPoint: p1))
        XCTAssertEqual(SyntaxRange(syntaxRange.tsRange), syntaxRange)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(SyntaxPoint.self, from: encoder.encode(p1)), p1)
        XCTAssertEqual(try decoder.decode(SyntaxRange.self, from: encoder.encode(syntaxRange)), syntaxRange)
    }

    func testManagedTreeCopyEditChangedRangesAndSnapshot() throws {
        let language = try XCTUnwrap(tree_sitter_markdown())
        let parser = ManagedTSParser(language: language)
        var buffer = UTF8GapBuffer("# Title\n\nParagraph one.\n\nParagraph two.\n")
        var bridge = UTF8UTF16Bridge(buffer: buffer)
        let tree = try XCTUnwrap(parser.parse(buffer: buffer))
        let snapshot = SyntaxNodeSnapshot(node: tree.rootNode())
        XCTAssertEqual(snapshot.type, "document")
        XCTAssertTrue(snapshot.isNamed)
        XCTAssertFalse(snapshot.hasError)
        XCTAssertEqual(snapshot.byteRange.length, buffer.byteCount)

        let treeCopy = tree.copy()
        XCTAssertEqual(treeCopy.sExpression(), tree.sExpression())

        let insertAt = try XCTUnwrap(UTF8ByteOffset(exact: 9))
        let editRange = UTF8ByteRange(emptyAt: insertAt)
        let replacement = Array("**bold** ".utf8)
        XCTAssertTrue(buffer.replaceBytes(in: editRange, with: replacement))
        let bridgeEdit = try XCTUnwrap(bridge.applyEdit(utf8Range: editRange, replacementUTF8: replacement, in: buffer))

        tree.edit(bridgeEdit.tsInputEdit)
        let reparsed = try XCTUnwrap(parser.parse(buffer: buffer, oldTree: tree))
        let changed = tree.changedRanges(comparedTo: reparsed)
        XCTAssertFalse(changed.isEmpty)

        let cold = try XCTUnwrap(parser.parse(buffer: buffer, oldTree: nil))
        XCTAssertEqual(reparsed.sExpression(), cold.sExpression())
    }

    /// Fails when an update of the vendored grammar loses a part of patches/tree-sitter-markdown-41ff24a.patch.
    func testVendoredGrammarKeepsTheTablePatches() throws {
        let rowCases = [
            ("scanner.c: a row of empty cells is not a delimiter row", "|  |  |  |"),
            ("grammar.js: a cell may be empty", "||Ann|May|"),
            ("grammar.js: a cell may be empty at the end", "|Build|||"),
            ("scanner.c: a row of dashes in a table is a row", "|---|:-:|---|"),
        ]
        for (patch, row) in rowCases {
            let engine = DualGrammarEngine("|A|B|C|\n|---|---|---|\n|1|2|3|\n\(row)\n|4|5|6|\n\nAfter\n", stabilize: false)
            let tree = engine.blockSExpression()
            XCTAssertFalse(tree.contains("ERROR"), "\(patch): \(tree)")

            var rows: [String] = []
            var paragraphs: [String] = []
            engine.withBlockTree { blockTree in
                SyntaxNode.forEachDescendant(of: blockTree.rootNode(), in: nil) { node in
                    let text = engine.buffer.string(in: SyntaxNode.byteRange(of: node)) ?? ""
                    if SyntaxNode.isType(node, "pipe_table_row") {
                        rows.append(text)
                    } else if SyntaxNode.isType(node, "paragraph") {
                        paragraphs.append(text)
                    }
                    return true
                }
            }
            XCTAssertEqual(rows, ["|1|2|3|", row, "|4|5|6|"], patch)
            XCTAssertEqual(paragraphs, ["After\n"], patch)
        }
    }

    /// The same tables and headings as in cmark-gfm, except for a line with only `|`.
    func testWhereATableStartsAndEnds() {
        let table = "| a | b |\n| --- | --- |\n"
        let cases: [(markdown: String, blocks: [String])] = [
            // Every new row starts with a `|`, so the table must not end there.
            (table + "| x | y |\n|\n| z | w |\n", ["pipe_table"]),
            (table + "|  \n", ["pipe_table"]),
            (table + "||\n| z | w |\n", ["pipe_table"]),
            // One column.
            ("| A\n| --- |\n| x |\n", ["pipe_table"]),
            // The start of a list, not a row of dashes.
            ("text\n- |\n", ["paragraph", "paragraph"]),
            ("text\n-|\nx\n", ["pipe_table"]),
            ("A\n--- |\nx\n", ["pipe_table"]),
            ("text\n| A\n| --- |\n", ["paragraph", "pipe_table"]),
            ("| A\n---\nx\n", ["setext_heading", "paragraph"]),
            ("|\n| --- |\n| x |\n", ["paragraph"]),
        ]
        // Signs that could start another block.
        let rows = ["1", "12", "-", "--", "-- ", "*", "**", "_", "+", "#", "=", "<", "`", "~", "1.", "1)"].flatMap { start in
            ["", "  "].map { ("Name|Count\n---|---\nabc|3\n\($0)\(start)|\nbcd|4\n", ["pipe_table"]) }
        }
        for (markdown, blocks) in cases + rows {
            for (first, rest) in [("", ""), ("> ", "> "), ("- ", "  ")] {
                let text = first + markdown.dropLast().replacingOccurrences(of: "\n", with: "\n" + rest) + "\n"
                let engine = DualGrammarEngine(text, stabilize: false)
                XCTAssertFalse(engine.blockSExpression().contains("ERROR"), text)
                var found: [String] = []
                engine.withBlockTree { tree in
                    SyntaxNode.forEachDescendant(of: tree.rootNode(), in: nil) { node in
                        let type = String(cString: ts_node_type(node))
                        guard ["pipe_table", "paragraph", "setext_heading"].contains(type) else {
                            return true
                        }
                        found.append(type)
                        return false
                    }
                }
                XCTAssertEqual(found, blocks, text)
            }
        }
    }

    /// A table is often typed at the very end of a text, where no line break follows the blank.
    func testBlanksAtTheVeryEndOfTheTextKeepTheTable() {
        func rows(in text: String) -> [String] {
            let engine = DualGrammarEngine(text, stabilize: false)
            XCTAssertFalse(engine.blockSExpression().contains("ERROR"), text)
            var rows: [String] = []
            engine.withBlockTree { tree in
                SyntaxNode.forEachDescendant(of: tree.rootNode(), in: nil) { node in
                    if SyntaxNode.isType(node, "pipe_table_row") {
                        rows.append((engine.buffer.string(in: SyntaxNode.byteRange(of: node)) ?? "").trimmingCharacters(in: .whitespaces))
                    }
                    return true
                }
            }
            return rows
        }
        for (table, lasts) in [
            ("| a | b |\n| --- | --- |\n| x | y |\n", ["| ", "|  ", "|\t", "| a ", "| a | ", "| a | b | "]),
            ("a|b\n---|---\n| x | y |\n", ["a ", "a| ", "a | ", "a | b ", "| "])
        ] {
            for (first, rest) in [("", ""), ("> ", "> "), ("- ", "  ")] {
                for last in lasts {
                    let text = first + (table + last).replacingOccurrences(of: "\n", with: "\n" + rest)
                    XCTAssertEqual(rows(in: text), ["| x | y |", last.trimmingCharacters(in: .whitespaces)], text)
                    XCTAssertEqual(rows(in: text), rows(in: text + "\n"), text)
                }
            }
        }
    }

    func testSyntaxCursorTrailingBlankLineLinearFallback() throws {
        let doc = "# Heading One\n\nFirst paragraph.\n\n\n\n## Heading Two\n\nSecond paragraph.\n\n\n"
        let engine = DualGrammarEngine(doc, stabilize: false)

        var sawFallbackFindingChild = false
        var sawFastPathFindingChild = false

        engine.withBlockTree { tree in
            let root = tree.rootNode()
            SyntaxNode.forEachDescendant(of: root, in: nil) { parent in
                guard ts_node_child_count(parent) > 0 else {
                    return false
                }
                let pStart = Int(ts_node_start_byte(parent))
                let pEnd = Int(ts_node_end_byte(parent))
                let cursor = SyntaxCursor(node: parent)
                for byte in pStart..<pEnd {
                    cursor.reset(to: parent)
                    let goal = UTF8ByteOffset(UInt32(byte))
                    let seek = cursor.gotoFirstChildWithDiagnostics(forByte: goal)
                    if seek.childIndex >= 0 {
                        let found = cursor.currentNode
                        let foundStart = Int(ts_node_start_byte(found))
                        let foundEnd = Int(ts_node_end_byte(found))
                        XCTAssertTrue(foundEnd > byte || foundStart >= byte)
                        if seek.usedLinearFallback {
                            sawFallbackFindingChild = true
                        } else {
                            sawFastPathFindingChild = true
                        }
                    }
                }

                cursor.reset(to: parent)
                let pastEnd = UTF8ByteOffset(UInt32(pEnd + 100))
                let pastResult = cursor.gotoFirstChildWithDiagnostics(forByte: pastEnd)
                XCTAssertEqual(pastResult.childIndex, -1)
                XCTAssertTrue(ts_node_eq(cursor.currentNode, parent))
                return true
            }
        }

        XCTAssertTrue(sawFastPathFindingChild)
        XCTAssertTrue(sawFallbackFindingChild, "Expected upstream tree_cursor.c -1 fallback to trigger on trailing blank lines")

        let secondIdx = try XCTUnwrap(doc.range(of: "Second")?.lowerBound)
        let secondHeadingByte = doc.utf8.distance(from: doc.utf8.startIndex, to: secondIdx)
        let blankIdx = try XCTUnwrap(doc.range(of: "\n\n\n\n")?.lowerBound)
        let blankStartByte = doc.utf8.distance(from: doc.utf8.startIndex, to: blankIdx) + 2
        let blankStart = try XCTUnwrap(UTF8ByteOffset(exact: blankStartByte))
        let queryRange = try XCTUnwrap(
            UTF8ByteRange(lowerBound: blankStart, upperBound: try XCTUnwrap(UTF8ByteOffset(exact: secondHeadingByte + 6)))
        )
        let descriptors = engine.inlineDescriptors(in: queryRange)
        let texts = descriptors.compactMap { engine.buffer.string(in: $0.byteRange) }
        XCTAssertTrue(texts.contains(where: { $0.contains("Heading Two") }))
        XCTAssertTrue(texts.contains(where: { $0.contains("Second paragraph") }))
    }

    /// Our own change to the vendored `scanner.c`, which an update of the grammar must not lose. Right below text, only the
    /// number 1 starts a list. Below a table every number does.
    func testOnlyTheNumberOneStartsAListRightBelowText() {
        let cases: [(text: String, items: Int)] = [
            ("a\n3. b", 0), ("a\n0. b", 0), ("a\n9) b\n10) c", 0), ("a\n31. b", 0), ("a\n  2. b\n\nc", 0),
            ("> a\n> 3. b", 0), ("- a\n  3. b", 1), ("1. a\n   3. b\n   4) c", 1), ("3. a\n   8. b\n\n      c\n   9. d", 1),
            ("a\n1. b\n3. c", 2), ("a\n01. b\n02. c", 2), ("a\n001) b", 1), ("- a\n  1. b\n  2. c", 3),
            ("a\n\n3. b", 1), ("# a\n3. b", 1), ("- a\n3. b", 2), ("1. a\n2. b\n3. c", 3), ("> a\n3. b", 1),
            ("| a |\n| --- |\n| b |\n3. c", 1), ("| a |\n| --- |\n31. c", 1), ("1. a\n   | b |\n   | --- |\n   9. c", 2)
        ]
        for (text, count) in cases {
            for ending in ["\n", "\r\n"] {
                let engine = DualGrammarEngine(text.replacingOccurrences(of: "\n", with: ending) + ending)
                var items = 0
                engine.withBlockTree { tree in
                    SyntaxNode.forEachDescendant(of: tree.rootNode()) { node in
                        items += SyntaxNode.isType(node, "list_item") ? 1 : 0
                        return true
                    }
                }
                XCTAssertEqual(items, count, text.debugDescription)
            }
        }
    }

    func testChunkedInlineTreeCacheReuseBlockContinuationAndEviction() throws {
        let doc = """
        First **bold** paragraph.

        > Quoted *italic* line one
        > and **strong** line two.

        Third `code` paragraph.
        """
        let engine = DualGrammarEngine(doc, stabilize: true)
        engine.resetInlineCacheStats()

        let descriptors = engine.allInlineDescriptors()
        XCTAssertEqual(descriptors.count, 3)

        let quotedDescriptor = descriptors[1]
        XCTAssertFalse(quotedDescriptor.relativeIncludedRanges.isEmpty)

        var strongBytes: UTF8ByteRange?
        engine.withInlineRoot(for: quotedDescriptor) { root in
            XCTAssertEqual(SyntaxNode.byteRange(of: root).lowerBound, quotedDescriptor.byteRange.lowerBound)
            SyntaxNode.forEachDescendant(of: root, in: nil) { node in
                if SyntaxNode.isType(node, "strong_emphasis") {
                    strongBytes = SyntaxNode.byteRange(of: node)
                }
                return true
            }
        }
        let resolvedStrong = try XCTUnwrap(strongBytes)
        XCTAssertEqual(engine.buffer.string(in: resolvedStrong), "**strong**")

        for descriptor in descriptors {
            _ = engine.withInlineRoot(for: descriptor) { SyntaxNode.type(of: $0) }
        }
        XCTAssertEqual(engine.inlineCacheStats.misses, 3)
        XCTAssertEqual(engine.inlineCacheStats.hits, 1)

        let prefixRange = UTF8ByteRange(emptyAt: .zero)
        XCTAssertNotNil(engine.applyEdit(utf8Range: prefixRange, replacementUTF8: Array("Added ".utf8), viewport: nil))
        let statsBeforeQuery = engine.inlineCacheStats
        let shiftedDescriptors = engine.allInlineDescriptors()
        XCTAssertEqual(shiftedDescriptors.count, 3)
        XCTAssertEqual(
            shiftedDescriptors[2].byteRange.lowerBound.rawValue,
            descriptors[2].byteRange.lowerBound.rawValue + 6
        )
        for descriptor in shiftedDescriptors {
            _ = engine.withInlineRoot(for: descriptor) { SyntaxNode.sExpression(of: $0) }
        }
        let statsAfterQuery = engine.inlineCacheStats
        XCTAssertEqual(statsAfterQuery.misses, statsBeforeQuery.misses, "Shifted untouched paragraphs should be cache hits")
        XCTAssertEqual(statsAfterQuery.hits, statsBeforeQuery.hits + 3)

        let smallCache = ChunkedInlineTreeCache(maxEntries: 64)
        for index in 0..<120 {
            let line = "Paragraph number **\(index)** with `inline_\(index)`.\n"
            let buf = UTF8GapBuffer(line)
            let desc = InlineNodeDescriptor(
                byteRange: buf.fullRange,
                startPoint: .zero,
                endPoint: SyntaxPoint(TSPoint(row: 1, column: 0)),
                relativeIncludedRanges: []
            )
            smallCache.beginEpoch()
            XCTAssertNotNil(smallCache.tree(for: desc, in: buf))
        }
        XCTAssertLessThanOrEqual(smallCache.cachedCount, 64)
    }

    /// Without a limit, the shortest of these takes half a second and the longest minutes. 12 KB is a length where
    /// the parser spends its time at the end of the text, long after its last parse action.
    func testAParagraphThatIsTooSlowToParseStaysPlainAndIsNotTriedAgain() {
        continueAfterFailure = false
        for kilobytes in [4, 12, 16, 64] {
            let paragraph = String(repeating: "**a __b ", count: kilobytes * 125)
            let engine = DualGrammarEngine("Before **bold**.\n\n\(paragraph)\n\nAfter *italic*.\n")
            engine.resetInlineCacheStats()

            for lookup in 1...3 {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                let trees = engine.allInlineDescriptors().map { engine.withInlineRoot(for: $0, SyntaxNode.sExpression(of:)) }
                let seconds = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
                XCTAssertLessThan(seconds, 1, "\(kilobytes) KB")
                XCTAssertEqual(trees.count, 3)
                XCTAssertTrue(trees[0]?.contains("strong_emphasis") ?? false)
                XCTAssertNil(trees[1], "\(kilobytes) KB")
                XCTAssertTrue(trees[2]?.contains("emphasis") ?? false, "the parser must start clean after it was stopped")
                XCTAssertEqual(engine.inlineCacheStats.misses, 3, "lookup \(lookup)")
                XCTAssertEqual(engine.inlineCacheStats.hits, 3 * (lookup - 1))
            }
        }
    }

    /// With the same 50 ms for each of them, a short file of these blocked the window for seconds.
    func testManyShortParagraphsThatNeverCloseCostLittle() {
        let paragraph = String(repeating: "**a __b ", count: 192)
        let engine = DualGrammarEngine((1...40).map { "p\($0) \(paragraph)" }.joined(separator: "\n\n"))
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let trees = engine.allInlineDescriptors().map { engine.withInlineRoot(for: $0, SyntaxNode.type(of:)) }
        XCTAssertLessThan(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9, 1.7)
        XCTAssertEqual(trees, Array(repeating: nil, count: 40))
    }

    /// A hidden app that reads a file again runs on slow cores. Dense text needs up to 7 ms for each kilobyte there, and a
    /// paragraph that runs out of time stays plain until it is edited or read again. The time is not measured here, because
    /// it depends on the machine.
    func testTheTimeLimitLeavesRoomForParagraphsFullOfMarks() {
        for (bytes, milliseconds) in [(1_000, 15), (2_000, 25), (4_500, 50), (16_000, 50)] as [(Int, UInt64)] {
            XCTAssertEqual(ManagedTSParser.cpuTimeLimitNanoseconds(byteCount: bytes), milliseconds * 1_000_000, "\(bytes) bytes")
        }
        let texts = [
            "*a* _b_ **c** __d__ ",
            "**sail *and* rope** ~~oar~~ ![knot](k.png) ",
            "* **deck:** mend the net ([#31](https://example.org/31)) ([f00d123](https://example.org/c/f00d123)), see [#7](https://example.org/7) ",
        ]
        for text in texts {
            for kilobytes in [1, 2, 4] {
                let bytes = Array(String(repeating: text, count: kilobytes * 1_024 / text.utf8.count).utf8)
                XCTAssertNotNil(ManagedTSParser.forInlineText().parse(bytes: bytes), "\(kilobytes) KB of \(text)")
            }
        }
    }

    func testAHeadingThatIsTooSlowToParseKeepsItsPlainTitleAndSlug() {
        let title = String(repeating: "**a __b ", count: 2_000).trimmingCharacters(in: .whitespaces)
        let symbols = DocumentSymbolExtractor.extract(from: DualGrammarEngine("# \(title)\n\n# After *it*\n"))
        XCTAssertEqual(symbols.map(\.title), [title, "After *it*"])
        XCTAssertEqual(symbols.last?.slug, "after-it")
        XCTAssertEqual(DocumentSymbolExtractor.githubSlug(for: title), symbols.first?.slug)
    }

    func testTheTimeLimitChangesNoParagraphInTheCorpus() throws {
        let corpus = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/test-corpus/markdown")
        let files = try FileManager.default.contentsOfDirectory(at: corpus, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
        XCTAssertFalse(files.isEmpty, "run python3 scripts/generate-corpus.py")
        let unlimited = ManagedTSParser(language: try XCTUnwrap(tree_sitter_markdown_inline()))
        var compared = 0
        for file in files {
            let engine = DualGrammarEngine(FileCodec.decode(try Data(contentsOf: file)).text)
            // The 50,000-line file repeats the same few kinds of paragraph.
            for descriptor in engine.allInlineDescriptors().prefix(5_000) {
                let expected = unlimited.parseSlice(
                    buffer: engine.buffer,
                    range: descriptor.byteRange,
                    includedRanges: descriptor.includedRanges
                )
                let limited = engine.withInlineRoot(for: descriptor, SyntaxNodeSnapshot.init(node:))
                XCTAssertNotNil(limited, "\(file.lastPathComponent) \(descriptor.byteRange)")
                XCTAssertEqual(
                    engine.withInlineRoot(for: descriptor, SyntaxNode.sExpression(of:)),
                    expected?.sExpression()
                )
                compared += 1
            }
        }
        XCTAssertGreaterThan(compared, 1_000)
    }

    func testDualGrammarEngineViewportLazyMaterializationFrontmatterAndAsyncOpen() async throws {
        let yamlDoc = "---\ntitle: Galley\n---\n\n# Real Heading\n"
        let yamlEngine = DualGrammarEngine(yamlDoc)
        let fmRange = try XCTUnwrap(yamlEngine.frontmatterRange)
        XCTAssertEqual(yamlEngine.buffer.string(in: fmRange), "---\ntitle: Galley\n---\n")

        let tomlDoc = "+++\ntitle = 'Galley'\n+++\n\n# Real Heading\n"
        let tomlEngine = DualGrammarEngine(tomlDoc)
        XCTAssertNotNil(tomlEngine.frontmatterRange)

        let plainEngine = DualGrammarEngine("# No Frontmatter\n\nBody.\n")
        XCTAssertNil(plainEngine.frontmatterRange)

        let opened = await DualGrammarEngine.openAndStabilize("# Async **Open**\n\nParagraph.\n")
        XCTAssertTrue(opened.hasStabilizedBlockTree)
        XCTAssertEqual(DocumentSymbolExtractor.extract(from: opened).map(\.title), ["Async **Open**"])

        await Self.verifyMainActorSendingTransfer()

        let emojiEngine = DualGrammarEngine("a👩‍👩‍👧‍👦b")
        let beforeText = emojiEngine.buffer.fullString()
        let midSurrogate = try XCTUnwrap(
            UTF16Range(location: try XCTUnwrap(UTF16CodeUnitOffset(exact: 1)), length: 1)
        )
        XCTAssertNil(emojiEngine.applyEdit(utf16Range: midSurrogate, replacement: "X"))
        XCTAssertEqual(emojiEngine.buffer.fullString(), beforeText)

        var manyParagraphs = "Intro\n\n"
        for idx in 0..<300 {
            manyParagraphs += "Paragraph \(idx) with **bold** and `code`.\n\n"
        }
        let bulkEngine = DualGrammarEngine(manyParagraphs, stabilize: true)
        bulkEngine.resetInlineCacheStats()

        let viewport = try XCTUnwrap(UTF8ByteRange(location: .zero, length: 200))
        let flipResult = try XCTUnwrap(
            bulkEngine.applyEdit(utf8Range: .zero, replacementUTF8: Array("```markdown\n".utf8), viewport: viewport)
        )
        XCTAssertLessThan(flipResult.materializedInlineCount, 10)
        XCTAssertLessThan(bulkEngine.inlineCacheStats.misses, 10)

        let unflipResult = try XCTUnwrap(
            bulkEngine.applyEdit(
                utf8Range: try XCTUnwrap(UTF8ByteRange(location: .zero, length: 12)),
                replacementUTF8: [],
                viewport: nil
            )
        )
        XCTAssertLessThanOrEqual(unflipResult.materializedInlineCount, 64)
        XCTAssertEqual(bulkEngine.blockSExpression(), DualGrammarEngine(manyParagraphs, stabilize: false).blockSExpression())
    }

    func testDocumentSymbolExtractorHeadingsSlugsAndDeduplication() throws {
        let doc = """
        # Top Title

        Setext One
        ==========

        Setext Two
        ----------

        ## Heading With `Code` and [Ref Link][ref1]

        ### Closing Hash Heading ###

        #### Escaped Hash \\#

        ##### Attached#

        ## 
        #
        ### ###

        > Multiline
        > Setext Quote
        > ------------

        - List item
          ###### Nested List Heading

        ```markdown
        # Ignored Backtick Fence
        ```

        ~~~
        # Ignored Tilde Fence
        ~~~

            # Ignored Indented Code

        # Duplicate
        # Duplicate 1
        # Duplicate
        # API `foo_bar` & **日本語**

        [ref1]: https://example.com
        """

        let engine = DualGrammarEngine(doc)
        let symbols = DocumentSymbolExtractor.extract(from: engine)

        struct ExpectedSymbol: Equatable {
            let kind: HeadingKind
            let level: Int
            let title: String
            let slug: String
        }

        let actual = symbols.map { ExpectedSymbol(kind: $0.kind, level: $0.level, title: $0.title, slug: $0.slug) }
        XCTAssertEqual(
            actual,
            [
                ExpectedSymbol(kind: .atx, level: 1, title: "Top Title", slug: "top-title"),
                ExpectedSymbol(kind: .setext, level: 1, title: "Setext One", slug: "setext-one"),
                ExpectedSymbol(kind: .setext, level: 2, title: "Setext Two", slug: "setext-two"),
                ExpectedSymbol(kind: .atx, level: 2, title: "Heading With `Code` and [Ref Link][ref1]", slug: "heading-with-code-and-ref-link"),
                ExpectedSymbol(kind: .atx, level: 3, title: "Closing Hash Heading", slug: "closing-hash-heading"),
                ExpectedSymbol(kind: .atx, level: 4, title: "Escaped Hash \\#", slug: "escaped-hash-"),
                ExpectedSymbol(kind: .atx, level: 5, title: "Attached#", slug: "attached"),
                ExpectedSymbol(kind: .atx, level: 2, title: "", slug: ""),
                ExpectedSymbol(kind: .atx, level: 1, title: "", slug: "-1"),
                ExpectedSymbol(kind: .atx, level: 3, title: "", slug: "-2"),
                ExpectedSymbol(kind: .setext, level: 2, title: "Multiline Setext Quote", slug: "multiline-setext-quote"),
                ExpectedSymbol(kind: .atx, level: 6, title: "Nested List Heading", slug: "nested-list-heading"),
                ExpectedSymbol(kind: .atx, level: 1, title: "Duplicate", slug: "duplicate"),
                ExpectedSymbol(kind: .atx, level: 1, title: "Duplicate 1", slug: "duplicate-1"),
                ExpectedSymbol(kind: .atx, level: 1, title: "Duplicate", slug: "duplicate-2"),
                ExpectedSymbol(kind: .atx, level: 1, title: "API `foo_bar` & **日本語**", slug: "api-foo_bar--日本語"),
            ]
        )

        let reverseDupEngine = DualGrammarEngine("# Foo\n# Foo\n# Foo 1\n")
        XCTAssertEqual(
            DocumentSymbolExtractor.extract(from: reverseDupEngine).map(\.slug),
            ["foo", "foo-1", "foo-1-1"]
        )

        XCTAssertEqual(
            DocumentSymbolExtractor.githubSlug(for: "Heading With `Code` and [Ref Link][ref1]"),
            "heading-with-code-and-ref-link"
        )
        XCTAssertEqual(
            DocumentSymbolExtractor.githubSlug(for: "API `foo_bar` & **日本語**"),
            "api-foo_bar--日本語"
        )

        for symbol in symbols {
            XCTAssertEqual(
                engine.bridge.utf16Range(for: symbol.utf8Range, in: engine.buffer),
                symbol.utf16Range
            )
            XCTAssertEqual(
                engine.bridge.utf16Range(for: symbol.contentUTF8Range, in: engine.buffer),
                symbol.contentUTF16Range
            )
        }
    }

    func testUTF8UTF16BridgeMultiBlockSplitMergeAndIncrementalEdits() throws {
        var initialLines: [String] = []
        for idx in 0..<700 {
            if idx % 13 == 0 {
                initialLines.append("Line \(idx): 日本語 **👩‍👩‍👧‍👦** cafe\u{0301}")
            } else {
                initialLines.append("Line \(idx): plain ascii markdown paragraph")
            }
        }
        let initialText = initialLines.joined(separator: "\n") + "\n"
        var buffer = UTF8GapBuffer(initialText)
        var bridge = UTF8UTF16Bridge(buffer: buffer)
        XCTAssertEqual(bridge.lineCount, 701)

        var rng = DeterministicPRNG(seed: 0x03_B11D6E_02)
        let replacements = [
            "",
            "x",
            "\n",
            "hello\nworld",
            "日本語\ncafe\u{0301}\n👩‍👩‍👧‍👦",
            Array(repeating: "inserted line\n", count: 300).joined(),
            "a\r\nb\rc",
        ]

        for step in 0..<250 {
            let currentText = buffer.fullString()
            let scalarOffsets = validUTF8ScalarBoundaries(in: currentText)
            let startIdx = rng.nextInt(upperBound: scalarOffsets.count)
            let maxEndIdx = min(scalarOffsets.count - 1, startIdx + (step % 25 == 0 ? 4000 : 80))
            let endIdx = startIdx + rng.nextInt(upperBound: maxEndIdx - startIdx + 1)

            let startByte = scalarOffsets[startIdx]
            let endByte = scalarOffsets[endIdx]
            let editRange = try XCTUnwrap(
                UTF8ByteRange(
                    lowerBound: try XCTUnwrap(UTF8ByteOffset(exact: startByte)),
                    upperBound: try XCTUnwrap(UTF8ByteOffset(exact: endByte))
                )
            )
            let replacement = replacements[rng.nextInt(upperBound: replacements.count)]
            let replacementBytes = Array(replacement.utf8)

            let expectedOldStartPoint = try XCTUnwrap(bridge.point(for: editRange.lowerBound))
            let expectedOldEndPoint = try XCTUnwrap(bridge.point(for: editRange.upperBound))

            XCTAssertTrue(buffer.replaceBytes(in: editRange, with: replacementBytes))
            let editResult = try XCTUnwrap(
                bridge.applyEdit(utf8Range: editRange, replacementUTF8: replacementBytes, in: buffer)
            )

            let freshBridge = UTF8UTF16Bridge(buffer: buffer)
            XCTAssertEqual(bridge, freshBridge, "Bridge diverged from cold build at step \(step)")
            XCTAssertEqual(editResult.startPoint, expectedOldStartPoint)
            XCTAssertEqual(editResult.oldEndPoint, expectedOldEndPoint)
            XCTAssertEqual(editResult.newEndPoint, freshBridge.point(for: editResult.newByteRange.upperBound))
            XCTAssertEqual(editResult.tsInputEdit.start_byte, UInt32(startByte))
            XCTAssertEqual(editResult.tsInputEdit.old_end_byte, UInt32(endByte))
            XCTAssertEqual(editResult.tsInputEdit.new_end_byte, UInt32(startByte + replacementBytes.count))

            if step % 15 == 0 {
                let updatedString = buffer.fullString()
                for probe in [0, buffer.byteCount / 2, buffer.byteCount] {
                    let probeOffset = try XCTUnwrap(UTF8ByteOffset(exact: probe))
                    XCTAssertEqual(
                        bridge.utf16Offset(for: probeOffset, in: buffer),
                        probeOffset.utf16Offset(in: updatedString)
                    )
                }
            }
        }
    }

    @MainActor
    private static func verifyMainActorSendingTransfer() async {
        let engine = await DualGrammarEngine.openAndStabilize("## MainActor Transfer\n\nBody.\n")
        XCTAssertTrue(engine.hasStabilizedBlockTree)
        XCTAssertEqual(DocumentSymbolExtractor.extract(from: engine).map(\.title), ["MainActor Transfer"])
    }

    private func validUTF8ScalarBoundaries(in string: String) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(string.unicodeScalars.count + 1)
        var bytePos = 0
        offsets.append(0)
        for scalar in string.unicodeScalars {
            bytePos += scalar.utf8.count
            offsets.append(bytePos)
        }
        return offsets
    }
}

private struct DeterministicPRNG {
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
