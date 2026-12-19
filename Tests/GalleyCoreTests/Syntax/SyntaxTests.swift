import CTreeSitter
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

        // Only '\n' (0x0A) increments rows: "a\r\n" (line 0), "b\rc\n" (line 1), "d\n" (line 2), "" (line 3)
        XCTAssertEqual(bridge.lineCount, 4)
        XCTAssertEqual(bridge.utf8ByteCount, mixed.utf8.count)
        XCTAssertEqual(bridge.utf16CodeUnitCount, mixed.utf16.count)

        let expectedPoints: [(Int, Int, Int)] = [
            (0, 0, 0), // 'a'
            (1, 0, 1), // '\r'
            (2, 0, 2), // '\n'
            (3, 1, 0), // 'b'
            (4, 1, 1), // '\r' stays on row 1
            (5, 1, 2), // 'c'
            (6, 1, 3), // '\n'
            (7, 2, 0), // 'd'
            (8, 2, 1), // '\n'
            (9, 3, 0), // EOF on trailing empty line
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

        // Column equal to non-last line length (past '\n') is invalid because that offset is next line col 0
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

        // Verify mid-scalar UTF-8 and mid-surrogate UTF-16 return nil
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
