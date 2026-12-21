import Foundation
import XCTest
@testable import GalleyCore

extension DocumentSearchTests {
    func testPlainSearchEqualsScalarByScalarReference() {
        var generator = SearchCaseGenerator(seed: 22, pieces: SearchCaseGenerator.commonPieces + [
            "ß", "ẞ", "ı", "İ", "i", "I", "ſ", "\u{212A}", "å", "\u{212B}"
        ])
        var reference = ReferenceSearch()
        var matchCount = 0
        for _ in 0..<6_000 {
            let (text, query, gap) = generator.next()
            let buffer = gapBuffer(text, gapAt: gap)
            for options in [DocumentSearchOptions(), .caseSensitive, .wholeWord, [.caseSensitive, .wholeWord]] {
                let expected = reference.matches(of: query, options: options, in: text)
                matchCount += expected.count
                XCTAssertEqual(
                    ranges(DocumentSearchEngine.search(query, options: options, in: buffer)),
                    expected,
                    "\(query.debugDescription) options \(options.rawValue) in \(text.debugDescription)"
                )
            }
        }
        XCTAssertGreaterThan(matchCount, 20_000)
    }

    /// ICU's wider case rules (`ß` finds `ss`, `s` finds `ſ`) are the only intended difference,
    /// so these documents leave those letters out.
    func testPlainSearchEqualsTheSameTextAsARegularExpression() {
        var generator = SearchCaseGenerator(seed: 7, pieces: SearchCaseGenerator.commonPieces)
        for _ in 0..<2_000 {
            let (text, query, gap) = generator.next()
            let buffer = gapBuffer(text, gapAt: gap)
            let pattern = NSRegularExpression.escapedPattern(for: query)
            for options in [DocumentSearchOptions(), .caseSensitive, .wholeWord, [.caseSensitive, .wholeWord]] {
                XCTAssertEqual(
                    ranges(DocumentSearchEngine.search(query, options: options, in: buffer)),
                    ranges(DocumentSearchEngine.search(pattern, options: options.union(.regularExpression), in: buffer)),
                    "\(query.debugDescription) options \(options.rawValue) in \(text.debugDescription)"
                )
            }
        }
    }

    func testReplaceAllEqualsFoundationAndReplacingOneByOne() throws {
        var generator = SearchCaseGenerator(seed: 99, pieces: SearchCaseGenerator.commonPieces)
        for _ in 0..<2_000 {
            let (text, query, gap) = generator.next()
            let buffer = gapBuffer(text, gapAt: gap)
            for (query, options, template) in [
                (query, DocumentSearchOptions.caseSensitive, "$1é"),
                (#"(\w)(\W?)"#, [.caseSensitive, .regularExpression], "$2😀$1"),
                ("^", .regularExpression, "> ")
            ] {
                let expected: String
                if options.contains(.regularExpression) {
                    expected = try NSRegularExpression(pattern: query, options: .anchorsMatchLines)
                        .stringByReplacingMatches(
                            in: text,
                            range: NSRange(location: 0, length: text.utf16.count),
                            withTemplate: template
                        )
                } else {
                    expected = text.replacingOccurrences(of: query, with: template, options: .literal)
                }

                let matches = try DocumentSearchEngine.search(query, options: options, in: buffer).get()
                let all = DocumentSearchEngine.edit(replacing: matches, with: template, options: options, in: buffer)
                let oneByOne = matches.reversed().reduce(text) { text, match in
                    applying(
                        DocumentSearchEngine.edit(replacing: [match], with: template, options: options, in: buffer)!,
                        to: text
                    )
                }
                XCTAssertEqual(Array(oneByOne.utf16), Array(expected.utf16), "\(query) in \(text.debugDescription)")
                XCTAssertEqual(all.map { applying($0, to: text) } ?? text, oneByOne)
            }
        }
    }
}

private struct SearchCaseGenerator {
    static let commonPieces = [
        "a", "A", "b", "B", "k", "s", "_", "7", "-", ".", " ", "\n", "\r\n", "é", "É", "e\u{301}", "e",
        "σ", "ς", "Σ", "日", "本", "か", "カ", "ナ", "😀", "😁", "👩‍👩‍👧", "\u{200D}", "д", "Д"
    ]

    private var random: SeededGenerator
    private let pieces: [String]

    init(seed: UInt64, pieces: [String]) {
        random = SeededGenerator(state: seed)
        self.pieces = pieces
    }

    /// Few distinct pieces per document, so that queries match often and nearly match even more often.
    mutating func next() -> (text: String, query: String, gap: Int) {
        let local = (0..<Int.random(in: 1...5, using: &random)).map { _ in pieces.randomElement(using: &random)! }
        func run(_ lengths: ClosedRange<Int>) -> String {
            (0..<Int.random(in: lengths, using: &random)).map { _ in local.randomElement(using: &random)! }.joined()
        }
        let text = run(0...40)
        return (text, run(1...4), Int.random(in: 0...text.utf8.count, using: &random))
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// Tries the query at every character. Case comes from `String`, word characters from ICU.
private struct ReferenceSearch {
    private let wordCharacter = try! NSRegularExpression(pattern: #"^[\w&&[^\p{Ideographic}\u3040-\u309F]]$"#)
    private var joinsWords: [Unicode.Scalar: Bool] = [:]

    mutating func matches(of query: String, options: DocumentSearchOptions, in text: String) -> [String] {
        let query = Array(query.unicodeScalars)
        let text = Array(text.unicodeScalars)
        var ranges: [String] = []
        var start = 0
        while start + query.count <= text.count {
            let end = start + query.count
            let equal = zip(query, text[start..<end]).allSatisfy {
                $0 == $1 || !options.contains(.caseSensitive) && differOnlyInCase($0, $1)
            }
            if equal, !options.contains(.wholeWord) || !(isInsideWord(start, text) || isInsideWord(end, text)) {
                let lower = utf16Length(text[..<start])
                ranges.append("\(lower)..<\(lower + utf16Length(text[start..<end]))")
                start = end
            } else {
                start += 1
            }
        }
        return ranges
    }

    private func differOnlyInCase(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
        a.isASCII == b.isASCII
            && (String(a).lowercased() == String(b).lowercased() || String(a).uppercased() == String(b).uppercased())
    }

    private mutating func isInsideWord(_ index: Int, _ text: [Unicode.Scalar]) -> Bool {
        index > 0 && index < text.count && isWordCharacter(text[index - 1]) && isWordCharacter(text[index])
    }

    private mutating func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
        if let known = joinsWords[scalar] {
            return known
        }
        let string = String(scalar)
        let joins = wordCharacter.firstMatch(in: string, range: NSRange(location: 0, length: string.utf16.count)) != nil
        joinsWords[scalar] = joins
        return joins
    }

    private func utf16Length(_ scalars: ArraySlice<Unicode.Scalar>) -> Int {
        scalars.reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) }
    }
}
