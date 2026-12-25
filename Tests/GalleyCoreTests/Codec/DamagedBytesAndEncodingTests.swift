import Foundation
import XCTest
@testable import GalleyCore

final class DamagedBytesAndEncodingTests: XCTestCase {
    private func lines(_ data: Data) -> [Data] {
        data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
    }

    private func standIn(_ byte: UInt8) -> String {
        String(Unicode.Scalar(0x10FF00 + UInt32(byte))!)
    }

    private func checkRoundTrip(_ file: Data, _ message: String = "", line: UInt = #line) throws {
        let document = FileCodec.decode(file)
        XCTAssertEqual(try FileCodec.encode(document.text, metadata: document.metadata), file, message, line: line)
    }

    // MARK: - Damaged UTF-8

    func testAWordChangedNextToADamagedByteIsAOneLineDiff() throws {
        for byte in UInt8(0x80)...0xFF {
            let file = Data("# Rīga\n\nJūra ".utf8) + Data([byte]) + Data("\n\nplain prose\n".utf8)
            let document = FileCodec.decode(file)
            XCTAssertEqual(document.metadata.encoding, .utf8)
            XCTAssertTrue(document.metadata.hasDamagedBytes)
            XCTAssertEqual(document.text, "# Rīga\n\nJūra \(standIn(byte))\n\nplain prose\n")
            XCTAssertEqual(try FileCodec.encode(document.text, metadata: document.metadata), file)

            let edited = document.text.replacingOccurrences(of: "plain", with: "other")
            let saved = try FileCodec.encode(edited, metadata: document.metadata)
            let expected = Data("# Rīga\n\nJūra ".utf8) + Data([byte]) + Data("\n\nother prose\n".utf8)
            XCTAssertEqual(saved, expected)
            XCTAssertEqual(zip(lines(saved), lines(file)).filter { $0 != $1 }.count, 1)
        }
    }

    /// Also for old Mac endings, for several kinds of them in one file, and with a byte order mark.
    func testADamagedByteBetweenLineEndings() throws {
        for mark in [[], [0xEF, 0xBB, 0xBF]] as [[UInt8]] {
            for endings in [["\r\n"], ["\r"], ["\r\n", "\n", "\r", "\r", "\n"]] {
                func file(_ word: String) -> Data {
                    let lines = ["# Rīga", "Jūra", "BAD", word, "ērgļi"].enumerated()
                    let text = lines.map { $1 + endings[$0 % endings.count] }.joined()
                    let parts = text.components(separatedBy: "BAD")
                    return Data(mark) + Data(parts[0].utf8) + Data([0xFF, 0xC3]) + Data(parts[1].utf8)
                }
                let document = FileCodec.decode(file("plain"))
                XCTAssertEqual(document.metadata.encoding, .utf8)
                XCTAssertEqual(document.metadata.hasUTF8BOM, !mark.isEmpty)
                XCTAssertTrue(document.metadata.hasTrailingNewline)
                XCTAssertEqual(document.text, "# Rīga\nJūra\n\(standIn(0xFF))\(standIn(0xC3))\nplain\nērgļi\n")
                try checkRoundTrip(file("plain"))
                let edited = document.text.replacingOccurrences(of: "plain", with: "other")
                XCTAssertEqual(try FileCodec.encode(edited, metadata: document.metadata), file("other"))
            }
        }
    }

    /// Cut off, too long, half of a pair, past the last character: no byte of these is UTF-8, and the ASCII behind stays.
    func testSequencesThatAreNoCharacters() throws {
        let sequences: [[UInt8]] = [
            [0xC3], [0xE2, 0x82], [0xF0, 0x9F, 0x98], [0xC0, 0xAF], [0xE0, 0x80, 0xAF], [0xED, 0xA0, 0x80],
            [0xF0, 0x80, 0x80, 0xAF], [0xF4, 0x90, 0x80, 0x80], [0xF5, 0x80], [0x80, 0xBF], [0xFE, 0xFF]
        ]
        let letters = "ā ē ī ū 😀 "
        for sequence in sequences {
            for end in ["", "a", "\r", "\r\n", "ā"] {
                let file = Data(letters.utf8) + Data(sequence) + Data(end.utf8)
                let document = FileCodec.decode(file)
                let shown = end.isEmpty || end == "a" || end == "ā" ? end : "\n"
                XCTAssertEqual(document.text, letters + sequence.map(standIn).joined() + shown, "\(sequence) \(end)")
                try checkRoundTrip(file, "\(sequence) \(end)")
            }
        }
    }

    func testAFileNeedsAsManyCharactersAsDamagedBytes() throws {
        let mark: [UInt8] = [0xEF, 0xBB, 0xBF]
        let files: [(file: Data, encoding: TextEncoding)] = [
            (Data("# Rīga ".utf8) + [0xFF], .utf8),
            (Data("ā".utf8) + [0xFF, 0xFF], .windows1252),
            (Data("āē".utf8) + [0xFF, 0xFF], .utf8),
            (Data("āē".utf8) + [0xFF, 0xFF, 0xFF], .windows1252),
            (Data("āēī".utf8) + [0xFF, 0xFF], .utf8),
            (Data("plain".utf8) + [0xE9], .windows1252),
            (Data(mark) + Data("ā".utf8) + [0xFF], .utf8),
            (Data(mark) + [0xFF], .utf8),
            (Data(mark) + [0xFF, 0xFF], .windows1252)
        ]
        for (file, encoding) in files {
            let metadata = FileCodec.decode(file).metadata
            XCTAssertEqual(metadata.encoding, encoding, "\([UInt8](file))")
            XCTAssertEqual(metadata.hasDamagedBytes, encoding == .utf8, "\([UInt8](file))")
            try checkRoundTrip(file)
        }
    }

    /// The characters that stand for bytes are characters like any other in a file that has them already.
    func testAFileThatHoldsAStandIn() throws {
        for byte in UInt8(0x80)...0xFF {
            let healthy = Data("# Rīga ērgļi \(standIn(byte))\r\nend\n".utf8)
            let document = FileCodec.decode(healthy)
            XCTAssertEqual(document.metadata.encoding, .utf8)
            XCTAssertFalse(document.metadata.hasDamagedBytes)
            XCTAssertEqual(document.text, "# Rīga ērgļi \(standIn(byte))\nend\n")
            try checkRoundTrip(healthy)

            let damaged = healthy + [byte]
            XCTAssertEqual(FileCodec.decode(damaged).metadata.encoding, .windows1252)
            try checkRoundTrip(damaged)
        }
    }

    func testTextForThePageKeepsItsLength() {
        let text = "a\(standIn(0x80))ā\(standIn(0xFF))😀"
        XCTAssertEqual(DamagedByte.replaced(in: text), "a\u{FFFD}ā\u{FFFD}😀")
        let drawn = DamagedByte.drawn(in: text)
        XCTAssertEqual(drawn.utf16.count, text.utf16.count)
        XCTAssertEqual(drawn.filter { $0 == "\u{FFFD}\u{034F}" }.count, 2)
        for other in ["", "plain", "😀 \u{10FF7F} \u{FFFD}"] {
            XCTAssertEqual(DamagedByte.replaced(in: other), other)
            XCTAssertEqual(DamagedByte.drawn(in: other), other)
        }
    }

    // MARK: - Windows-1252

    func testWindows1252IsWhatOtherAppsRead() throws {
        for byte in UInt8.min...0xFF where byte != 0x0A && byte != 0x0D {
            let document = FileCodec.decode(Data([0xE9, 0x20, byte]))
            XCTAssertEqual(document.metadata.encoding, .windows1252)
            let scalar = try XCTUnwrap(document.text.unicodeScalars.last)
            if [0x81, 0x8D, 0x8F, 0x90, 0x9D].contains(byte) {
                XCTAssertEqual(scalar.value, UInt32(byte))
            } else {
                XCTAssertEqual(String(scalar), String(data: Data([byte]), encoding: .windowsCP1252), "\(byte)")
            }
        }
    }

    func testCharactersThatWindows1252DoesNotHave() {
        // U+0080 and U+009F are other characters than those of the bytes 80 and 9F.
        for scalar in ["ā", "\u{80}", "\u{9F}", "\u{301}", "\u{FFFD}", "😀", "\u{10FF80}"] as [Unicode.Scalar] {
            XCTAssertThrowsError(try FileCodec.encode("ok \(scalar)", metadata: DocumentMetadata(encoding: .windows1252))) {
                XCTAssertEqual($0 as? FileCodecError, .unrepresentableScalar(scalar.value, encoding: .windows1252))
            }
        }
    }

    // MARK: - Every byte

    func testEveryByteAndEveryPairOfBytes() throws {
        let everyByte = Data(UInt8.min...0xFF)
        var pairs = Data()
        for first in UInt8.min...0xFF {
            for second in UInt8.min...0xFF {
                pairs += [first, second, 0x20]
            }
        }
        for bytes in [everyByte, Data(everyByte.flatMap { [$0, 0x20] }), pairs] {
            XCTAssertEqual(FileCodec.decode(bytes).metadata.encoding, .windows1252)
            try checkRoundTrip(bytes)
            let mostlyUTF8 = Data(String(repeating: "ā", count: bytes.count).utf8) + bytes
            XCTAssertEqual(FileCodec.decode(mostlyUTF8).metadata.encoding, .utf8)
            XCTAssertTrue(FileCodec.decode(mostlyUTF8).metadata.hasDamagedBytes)
            try checkRoundTrip(mostlyUTF8)
        }
    }

    // MARK: - Unsaved text of an earlier start

    func testDamagedBytesSurviveARecoveryCopy() throws {
        let file = Data(String(repeating: "ā", count: 200).utf8) + Data(UInt8(0x80)...0xFF) + Data("\r\n\n".utf8)
        let document = FileCodec.decode(file)
        let copy = RecoveryCopy(
            id: UUID(), text: document.text, filePath: "/a.md", baseSHA256: nil, metadata: document.metadata, workspace: nil
        )
        let read = try JSONDecoder().decode(RecoveryCopy.self, from: JSONEncoder().encode(copy))
        XCTAssertEqual(read, copy)
        XCTAssertEqual(try FileCodec.encode(read.text, metadata: read.metadata), file)
    }

    func testTextThatGalley12LeftBehind() throws {
        let json = """
        {"encoding":"isoLatin1","hasUTF8BOM":false,"lineEndingProfile":\(try lineEndings()),"hasTrailingNewline":true}
        """
        let metadata = try JSONDecoder().decode(DocumentMetadata.self, from: Data(json.utf8))
        XCTAssertEqual(metadata, DocumentMetadata(encoding: .isoLatin1))
        // It took the bytes 80 to 9F for the characters U+0080 to U+009F.
        let text = String(String.UnicodeScalarView((UInt8.min...0xFF).filter { $0 != 0x0D }.map { Unicode.Scalar($0) }))
        XCTAssertEqual(try FileCodec.encode(text, metadata: metadata), Data((UInt8.min...0xFF).filter { $0 != 0x0D }))
    }

    private func lineEndings() throws -> String {
        String(decoding: try JSONEncoder().encode(LineEndingProfile.lf), as: UTF8.self)
    }
}
