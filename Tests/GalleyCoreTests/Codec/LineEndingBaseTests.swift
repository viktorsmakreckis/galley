import Foundation
import XCTest
@testable import GalleyCore

final class LineEndingBaseTests: XCTestCase {
    /// A document that is edited and saved again and again. Shows `\r` as R and `\n` as N.
    private struct Document {
        var metadata: DocumentMetadata

        init(_ file: String) {
            metadata = FileCodec.decode(Data(Document.bytes(file).utf8)).metadata
        }

        mutating func save(_ text: String) throws -> String {
            metadata = metadata.withLineEndings(for: Document.bytes(text))
            let data = try FileCodec.encode(Document.bytes(text), metadata: metadata)
            return String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\r", with: "R").replacingOccurrences(of: "\n", with: "N")
        }

        private static func bytes(_ shown: String) -> String {
            shown.replacingOccurrences(of: "R", with: "\r").replacingOccurrences(of: "N", with: "\n")
        }
    }

    private func check(_ file: String, _ text: String, _ expected: String, line: UInt = #line) throws {
        var document = Document(file)
        XCTAssertEqual(try document.save(text), expected, line: line)
    }

    func testAddedLinesTakeTheEndingOfTheLineAbove() throws {
        let file = "oneRNtwoNthreeRfourRN"
        try check(file, "newNoneNtwoNthreeNfourN", "newRNoneRNtwoNthreeRfourRN")
        try check(file, "oneNtwoNnewNthreeNfourN", "oneRNtwoNnewNthreeRfourRN")
        try check(file, "oneNtwoNthreeNnewNnew tooNfourN", "oneRNtwoNthreeRnewRnew tooRfourRN")
        try check(file, "oneNtwoNthreeNfourNnewN", "oneRNtwoNthreeRfourRNnewRN")
        try check(file, "oneNtwoNthreeNfourNnew", "oneRNtwoNthreeRfourRNnew")
    }

    func testDeletedLinesLeaveTheOthersAlone() throws {
        let file = "oneRNtwoNthreeRfourRN"
        try check(file, "twoNthreeNfourN", "twoNthreeRfourRN")
        try check(file, "oneNthreeNfourN", "oneRNthreeRfourRN")
        try check(file, "oneNtwoNthreeN", "oneRNtwoNthreeR")
        try check(file, "", "")
    }

    func testAChangedLineKeepsItsEnding() throws {
        let file = "first lineRNsecond lineNthird lineRfourth lineRN"
        try check(file, "first lineNsecond wordNthird lineNfourth lineN", "first lineRNsecond wordNthird lineRfourth lineRN")
        // Next to lines that came or went.
        try check(file, "first lineNsecond wordNnewNthird wordNfourth lineN", "first lineRNsecond wordNnewNthird wordRfourth lineRN")
        try check(file, "first lineNnewNsecond wordNthird lineNfourth lineN", "first lineRNnewRNsecond wordNthird lineRfourth lineRN")
        try check(file, "first lineNthird wordNfourth lineN", "first lineRNthird wordRfourth lineRN")
        // Return in the middle of a line, and Delete at the start of one.
        try check(file, "first lineNsecondN lineNthird lineNfourth lineN", "first lineRNsecondN lineNthird lineRfourth lineRN")
        try check(file, "first lineNsecond linethird lineNfourth lineN", "first lineRNsecond linethird lineNfourth lineRN")
    }

    func testTheEndOfTheFile() throws {
        // Only the last line is odd.
        try check("aNbNcRN", "aNbNcNdN", "aNbNcRNdRN")
        try check("aNbNcRN", "newNaNbNcN", "newNaNbNcRN")
        try check("aNbNcRN", "aNbNc", "aNbNc")
        // No line break after the last line.
        try check("aNbRNc", "aNbNcN", "aNbRNcRN")
        try check("aNbRNc", "aNbNcNdNe", "aNbRNcRNdRNe")
        try check("aNbRNc", "aNb", "aNb")
        try check("aNbRNc", "xNaNbNc", "xNaNbRNc")
        // A lone CR before CRLF, and empty lines.
        try check("aRRNb", "aNNbNc", "aRRNbRNc")
        try check("NRNR", "NNN", "NRNR")
    }

    func testPastedWindowsTextCountsEachLineOnce() throws {
        try check("aRNbNcRN", "aNxRNyRzNbNcN", "aRNxRNyRNzRNbNcRN")
    }

    func testSavesFollowEachOther() throws {
        var document = Document("aRNbNcRN")
        XCTAssertEqual(try document.save("aNxNbNcN"), "aRNxRNbNcRN")
        XCTAssertEqual(try document.save("xNbNcN"), "xRNbNcRN")
        XCTAssertEqual(try document.save("yNxNbNcN"), "yRNxRNbNcRN")
        XCTAssertEqual(try document.save("aNbNcN"), "aRNbNcRN")
    }

    func testUndoAfterASaveBringsBackTheEndingOfADeletedLine() throws {
        var document = Document("aNoddRNbNcNodd tooRNdN")
        XCTAssertEqual(try document.save("aNbNcNodd tooNdN"), "aNbNcNodd tooRNdN")
        XCTAssertEqual(try document.save("aNbNcNdN"), "aNbNcNdN")
        XCTAssertEqual(document.metadata.lineEndingProfile, .lf)
        // Back to a state between the saves, with something new above.
        XCTAssertEqual(try document.save("newNaNbNcNodd tooNdN"), "newNaNbNcNodd tooRNdN")
        XCTAssertEqual(try document.save("aNoddNbNcNodd tooNdN"), "aNoddRNbNcNodd tooRNdN")
    }

    func testAnEmptiedFileAndNewText() throws {
        var document = Document("aRNbN")
        XCTAssertEqual(try document.save(""), "")
        XCTAssertEqual(try document.save("newNlinesN"), "newRNlinesRN")
        XCTAssertEqual(try document.save("aNbN"), "aRNbN")
    }

    func testOtherEncodings() throws {
        for encoding in [TextEncoding.utf16LittleEndian, .utf16BigEndian, .windows1252] {
            let file = DocumentMetadata(encoding: encoding, lineEndingProfile: .mixed([.crlf, .lf, .cr]))
            let edited = DocumentMetadata(encoding: encoding, lineEndingProfile: .mixed([.crlf, .crlf, .lf, .cr]))
            let decoded = FileCodec.decode(try FileCodec.encode("\u{E9}\nb\nc\n", metadata: file))
            let expected = try FileCodec.encode("\u{E9}\nnew\nb\nc\n", metadata: edited)
            if encoding == .windows1252 {
                XCTAssertEqual(decoded.metadata.encoding, .windows1252)
            }
            XCTAssertEqual(try FileCodec.encode("\u{E9}\nnew\nb\nc\n", metadata: decoded.metadata), expected)
        }
    }

    func testAFileWithOneKindOfEndingHasNoBase() {
        for file in ["", "a", "a\nb\n", "a\r\nb\r\n", "a\rb"] {
            XCTAssertNil(FileCodec.decode(Data(file.utf8)).metadata.lineEndingBase, file)
        }
    }

    func testWithTooManyChangesOnlyTheChangedPartGoesByOrder() throws {
        let endings = (0..<10_000).map { $0 % 3 == 0 ? "\r\n" : "\n" }
        func file(_ line: (Int) -> String) -> String {
            endings.indices.map { line($0) + endings[$0] }.joined()
        }
        let metadata = FileCodec.decode(Data(file { "line \($0)" }.utf8)).metadata
        let changed: (Int) -> String = { (1_000..<6_000).contains($0) ? "other \($0)" : "line \($0)" }
        // Line 6,999 ends in CRLF.
        let withNewLine: (Int) -> String = { $0 == 7_000 ? "new\n" + changed($0) : changed($0) }
        let text = endings.indices.map { withNewLine($0) + "\n" }.joined()
        let saved = try FileCodec.encode(text, metadata: metadata)
        let expected = file { $0 == 7_000 ? "new\r\n" + changed($0) : changed($0) }
        XCTAssertTrue(saved == Data(expected.utf8))
    }

    /// Lines carry the ending they had, so that every line nobody touched can be compared with what is saved.
    func testRandomEditsAndSaves() throws {
        for seed in 1...3_000 {
            var random = SplitMix64(seed: UInt64(seed))
            func below(_ limit: Int) -> Int { Int.random(in: 0..<limit, using: &random) }
            let all: [LineEnding] = [.lf, .crlf, .cr]
            var number = 0
            func line() -> String {
                number += 1
                return "\(number) \(["", "text", "caf\u{E9}", "\u{1F600}"][below(4)])"
            }
            var lines = (0..<(2 + below(20))).map { _ in (text: line(), ending: Optional(all[below(3)])) }
            let isOpen = below(2) == 0
            func text() -> String {
                lines.map(\.text).joined(separator: "\n") + (isOpen || lines.isEmpty ? "" : "\n")
            }
            let original = lines
            let bytes = Data(lines.enumerated().map { index, line in
                line.text + (isOpen && index == lines.count - 1 ? "" : line.ending!.string)
            }.joined().utf8)
            let decoded = FileCodec.decode(bytes)
            var metadata = decoded.metadata

            for save in 0..<4 {
                for _ in 0..<below(5) {
                    let at = below(lines.count + 1)
                    switch below(3) {
                    case 0: lines.insert((line(), nil), at: at)
                    case 1 where at < lines.count: lines.remove(at: at)
                    case 2 where at < lines.count: lines[at] = (line(), nil)
                    default: break
                    }
                }
                metadata = metadata.withLineEndings(for: text())
                let saved = FileCodec.decode(try FileCodec.encode(text(), metadata: metadata))
                XCTAssertEqual(saved.text, text())
                for index in lines.indices where !(isOpen && index == lines.count - 1) {
                    let ending = saved.metadata.lineEndingProfile.ending(forLineAt: index)
                    // The last line of an open file had no ending to keep.
                    if let known = lines[index].ending, !(isOpen && lines[index].text == original.last?.text) {
                        XCTAssertEqual(ending, known, "seed \(seed), save \(save), line \(index)")
                    }
                    lines[index].ending = ending
                }
            }
            metadata = metadata.withLineEndings(for: decoded.text)
            XCTAssertEqual(try FileCodec.encode(decoded.text, metadata: metadata), bytes, "seed \(seed)")
        }
    }
}
