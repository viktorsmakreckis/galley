import Foundation
import XCTest
@testable import GalleyCore

final class TextOffsetsTests: XCTestCase {
    func testOffsetInvariantsArithmeticAndCodable() throws {
        XCTAssertNil(UTF8ByteOffset(exact: -1))
        XCTAssertEqual(UTF8ByteOffset(exact: 0), .zero)
        XCTAssertEqual(UTF8ByteOffset(UInt32(42)).rawValue, 42)
        XCTAssertEqual(UTF8ByteOffset(UInt32(42)).uint32Value, 42)
        XCTAssertNil(UTF8ByteOffset(exact: Int(UInt32.max) + 1)?.uint32Value)

        let utf8Ten = try XCTUnwrap(UTF8ByteOffset(exact: 10))
        XCTAssertEqual(utf8Ten.advanced(by: 5), UTF8ByteOffset(exact: 15))
        XCTAssertEqual(utf8Ten.advanced(by: -10), .zero)
        XCTAssertNil(utf8Ten.advanced(by: -11))
        XCTAssertNil(utf8Ten.advanced(by: Int.max))
        XCTAssertEqual(utf8Ten.distance(to: try XCTUnwrap(UTF8ByteOffset(exact: 25))), 15)
        XCTAssertEqual(utf8Ten.distance(to: .zero), -10)
        XCTAssertEqual(utf8Ten.description, "10")

        XCTAssertNil(UTF16CodeUnitOffset(exact: -1))
        let utf16Seven = try XCTUnwrap(UTF16CodeUnitOffset(exact: 7))
        XCTAssertEqual(utf16Seven.advanced(by: -7), .zero)
        XCTAssertNil(utf16Seven.advanced(by: -8))
        XCTAssertNil(utf16Seven.advanced(by: Int.max))
        XCTAssertEqual(utf16Seven.distance(to: try XCTUnwrap(UTF16CodeUnitOffset(exact: 2))), -5)
        XCTAssertEqual(UTF16CodeUnitOffset(UInt32(9)).uint32Value, 9)

        XCTAssertNil(DocumentLineIndex(exact: -1))
        XCTAssertNil(DocumentLineIndex(zeroBased: -1))
        XCTAssertNil(DocumentLineIndex(oneBased: 0))
        XCTAssertNil(DocumentLineIndex(oneBased: -5))
        let firstLine = try XCTUnwrap(DocumentLineIndex(oneBased: 1))
        XCTAssertEqual(firstLine, .zero)
        XCTAssertEqual(firstLine.oneBased, 1)
        let thirdLine = try XCTUnwrap(DocumentLineIndex(zeroBased: 2))
        XCTAssertEqual(thirdLine.oneBased, 3)
        XCTAssertEqual(firstLine.advanced(by: 2), thirdLine)
        XCTAssertNil(firstLine.advanced(by: -1))
        XCTAssertEqual(thirdLine.distance(to: firstLine), -2)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(UTF8ByteOffset.self, from: encoder.encode(utf8Ten)), utf8Ten)
        XCTAssertEqual(try decoder.decode(UTF16CodeUnitOffset.self, from: encoder.encode(utf16Seven)), utf16Seven)
        XCTAssertEqual(try decoder.decode(DocumentLineIndex.self, from: encoder.encode(thirdLine)), thirdLine)

        let negativeJSON = Data("-1".utf8)
        XCTAssertThrowsError(try decoder.decode(UTF8ByteOffset.self, from: negativeJSON)) { error in
            guard case DecodingError.dataCorrupted = error else {
                XCTFail("Expected dataCorrupted, got \(error)")
                return
            }
        }
        XCTAssertThrowsError(try decoder.decode(UTF16CodeUnitOffset.self, from: negativeJSON)) { error in
            guard case DecodingError.dataCorrupted = error else {
                XCTFail("Expected dataCorrupted, got \(error)")
                return
            }
        }
        XCTAssertThrowsError(try decoder.decode(DocumentLineIndex.self, from: negativeJSON)) { error in
            guard case DecodingError.dataCorrupted = error else {
                XCTFail("Expected dataCorrupted, got \(error)")
                return
            }
        }
    }

    func testRangeInvariantsNSRangeAndCodable() throws {
        let u8Start = try XCTUnwrap(UTF8ByteOffset(exact: 4))
        let u8End = try XCTUnwrap(UTF8ByteOffset(exact: 12))
        XCTAssertNil(UTF8ByteRange(lowerBound: u8End, upperBound: u8Start))
        XCTAssertNil(UTF8ByteRange(location: u8Start, length: -1))
        XCTAssertNil(UTF8ByteRange(location: u8Start, length: Int.max))

        let u8Range = try XCTUnwrap(UTF8ByteRange(lowerBound: u8Start, upperBound: u8End))
        XCTAssertEqual(u8Range.length, 8)
        XCTAssertFalse(u8Range.isEmpty)
        XCTAssertEqual(UTF8ByteRange(location: u8Start, length: 8), u8Range)
        XCTAssertEqual(u8Range.description, "4..<12")

        let emptyU8 = UTF8ByteRange(emptyAt: u8Start)
        XCTAssertTrue(emptyU8.isEmpty)
        XCTAssertEqual(emptyU8.length, 0)

        let u16Start = try XCTUnwrap(UTF16CodeUnitOffset(exact: 3))
        let u16End = try XCTUnwrap(UTF16CodeUnitOffset(exact: 9))
        XCTAssertNil(UTF16Range(lowerBound: u16End, upperBound: u16Start))
        XCTAssertNil(UTF16Range(location: u16Start, length: -2))
        XCTAssertNil(UTF16Range(location: u16Start, length: Int.max))

        let u16Range = try XCTUnwrap(UTF16Range(lowerBound: u16Start, upperBound: u16End))
        XCTAssertEqual(u16Range.nsRange, NSRange(location: 3, length: 6))
        XCTAssertEqual(UTF16Range(nsRange: NSRange(location: 3, length: 6)), u16Range)
        XCTAssertNil(UTF16Range(nsRange: NSRange(location: NSNotFound, length: 0)))
        XCTAssertNil(UTF16Range(nsRange: NSRange(location: NSNotFound, length: 4)))
        XCTAssertNil(UTF16Range(nsRange: NSRange(location: -1, length: 2)))
        XCTAssertNil(UTF16Range(nsRange: NSRange(location: 2, length: -1)))
        XCTAssertNil(UTF16Range(nsRange: NSRange(location: Int.max - 1, length: 5)))

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(UTF8ByteRange.self, from: encoder.encode(u8Range)), u8Range)
        XCTAssertEqual(try decoder.decode(UTF16Range.self, from: encoder.encode(u16Range)), u16Range)

        let invertedJSON = Data(#"{"lowerBound":10,"upperBound":5}"#.utf8)
        XCTAssertThrowsError(try decoder.decode(UTF8ByteRange.self, from: invertedJSON)) { error in
            guard case DecodingError.dataCorrupted = error else {
                XCTFail("Expected dataCorrupted, got \(error)")
                return
            }
        }
        XCTAssertThrowsError(try decoder.decode(UTF16Range.self, from: invertedJSON)) { error in
            guard case DecodingError.dataCorrupted = error else {
                XCTFail("Expected dataCorrupted, got \(error)")
                return
            }
        }
    }

    func testUnicodeOffsetAndRangeConversions() throws {
        XCTAssertEqual(UTF8ByteOffset.zero.utf16Offset(in: ""), .zero)
        XCTAssertEqual(UTF16CodeUnitOffset.zero.utf8Offset(in: ""), .zero)
        XCTAssertNil(UTF8ByteOffset(exact: 1)?.utf16Offset(in: ""))
        XCTAssertNil(UTF16CodeUnitOffset(exact: 1)?.utf8Offset(in: ""))

        let cjk = "日本語"
        XCTAssertEqual(UTF8ByteOffset(exact: 0)?.utf16Offset(in: cjk), UTF16CodeUnitOffset(exact: 0))
        XCTAssertEqual(UTF8ByteOffset(exact: 3)?.utf16Offset(in: cjk), UTF16CodeUnitOffset(exact: 1))
        XCTAssertEqual(UTF8ByteOffset(exact: 6)?.utf16Offset(in: cjk), UTF16CodeUnitOffset(exact: 2))
        XCTAssertEqual(UTF8ByteOffset(exact: 9)?.utf16Offset(in: cjk), UTF16CodeUnitOffset(exact: 3))
        XCTAssertNil(UTF8ByteOffset(exact: 1)?.utf16Offset(in: cjk))
        XCTAssertNil(UTF8ByteOffset(exact: 2)?.utf16Offset(in: cjk))
        XCTAssertNil(UTF8ByteOffset(exact: 10)?.utf16Offset(in: cjk))
        XCTAssertEqual(UTF16CodeUnitOffset(exact: 2)?.utf8Offset(in: cjk), UTF8ByteOffset(exact: 6))
        XCTAssertNil(UTF16CodeUnitOffset(exact: 4)?.utf8Offset(in: cjk))

        let combining = "cafe\u{0301}"
        XCTAssertEqual(UTF8ByteOffset(exact: 4)?.utf16Offset(in: combining), UTF16CodeUnitOffset(exact: 4))
        XCTAssertNil(UTF8ByteOffset(exact: 5)?.utf16Offset(in: combining))
        XCTAssertEqual(UTF8ByteOffset(exact: 6)?.utf16Offset(in: combining), UTF16CodeUnitOffset(exact: 5))
        XCTAssertEqual(UTF16CodeUnitOffset(exact: 4)?.utf8Offset(in: combining), UTF8ByteOffset(exact: 4))
        XCTAssertEqual(UTF16CodeUnitOffset(exact: 5)?.utf8Offset(in: combining), UTF8ByteOffset(exact: 6))

        let zwj = "a👩‍👩‍👧‍👦b"
        XCTAssertEqual(UTF8ByteOffset(exact: 0)?.utf16Offset(in: zwj), UTF16CodeUnitOffset(exact: 0))
        XCTAssertEqual(UTF8ByteOffset(exact: 1)?.utf16Offset(in: zwj), UTF16CodeUnitOffset(exact: 1))
        XCTAssertNil(UTF8ByteOffset(exact: 2)?.utf16Offset(in: zwj))
        XCTAssertNil(UTF8ByteOffset(exact: 3)?.utf16Offset(in: zwj))
        XCTAssertNil(UTF8ByteOffset(exact: 4)?.utf16Offset(in: zwj))
        XCTAssertEqual(UTF8ByteOffset(exact: 5)?.utf16Offset(in: zwj), UTF16CodeUnitOffset(exact: 3))
        XCTAssertNil(UTF16CodeUnitOffset(exact: 2)?.utf8Offset(in: zwj))
        XCTAssertEqual(UTF16CodeUnitOffset(exact: 3)?.utf8Offset(in: zwj), UTF8ByteOffset(exact: 5))
        XCTAssertEqual(
            UTF8ByteOffset(exact: zwj.utf8.count)?.utf16Offset(in: zwj),
            UTF16CodeUnitOffset(exact: zwj.utf16.count)
        )

        let emojiUTF8Range = try XCTUnwrap(UTF8ByteRange(location: try XCTUnwrap(UTF8ByteOffset(exact: 1)), length: zwj.utf8.count - 2))
        let emojiUTF16Range = try XCTUnwrap(emojiUTF8Range.utf16Range(in: zwj))
        XCTAssertEqual(emojiUTF16Range, UTF16Range(location: try XCTUnwrap(UTF16CodeUnitOffset(exact: 1)), length: zwj.utf16.count - 2))
        XCTAssertEqual(emojiUTF16Range.utf8Range(in: zwj), emojiUTF8Range)

        let midScalarUTF8Range = try XCTUnwrap(UTF8ByteRange(location: try XCTUnwrap(UTF8ByteOffset(exact: 1)), length: 2))
        XCTAssertNil(midScalarUTF8Range.utf16Range(in: zwj))

        let midSurrogateUTF16Range = try XCTUnwrap(UTF16Range(location: try XCTUnwrap(UTF16CodeUnitOffset(exact: 1)), length: 1))
        XCTAssertNil(midSurrogateUTF16Range.utf8Range(in: zwj))
    }
}
