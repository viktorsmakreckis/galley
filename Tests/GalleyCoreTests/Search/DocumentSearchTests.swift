import Foundation
import XCTest
@testable import GalleyCore

final class DocumentSearchTests: XCTestCase {
    func testPlainSearchIgnoresCaseUnlessAskedNotTo() {
        let text = "Galley galley GALLEY"
        XCTAssertEqual(found("gaLLey", in: text), ["Galley", "galley", "GALLEY"])
        XCTAssertEqual(ranges("galley", .caseSensitive, in: text), ["7..<13"])
        XCTAssertEqual(ranges(".", in: "a.b"), ["1..<2"], "Plain search must not read pattern characters")
    }

    func testMatchesAtEveryGapPosition() {
        let text = "needle é needle 😀 日本語 NEEDLE"
        let expected = ["0..<6", "9..<15", "23..<29"]
        for gap in 0...text.utf8.count {
            let buffer = gapBuffer(text, gapAt: gap)
            XCTAssertEqual(ranges(DocumentSearchEngine.search("needle", in: buffer)), expected, "gap at \(gap)")
            XCTAssertEqual(
                ranges(DocumentSearchEngine.search("n(e+)dle", options: .regularExpression, in: buffer)),
                expected,
                "gap at \(gap)"
            )
        }
    }

    func testDocumentEdgesAndDegenerateQueries() {
        XCTAssertEqual(ranges("ab", in: "ab--ab"), ["0..<2", "4..<6"])
        XCTAssertEqual(ranges("ab", in: "ab"), ["0..<2"])
        XCTAssertEqual(ranges("aa", in: "aaaa"), ["0..<2", "2..<4"])
        XCTAssertEqual(ranges("aa", in: "aaaaa"), ["0..<2", "2..<4"])
        XCTAssertEqual(ranges("aba", in: "ababa"), ["0..<3"])
        for options in [DocumentSearchOptions(), .wholeWord, .regularExpression] {
            XCTAssertEqual(ranges("", options, in: "text"), [])
            XCTAssertEqual(ranges("longer than the text", options, in: "text"), [])
            XCTAssertEqual(ranges("a", options, in: ""), [])
        }
        XCTAssertEqual(ranges("^", .regularExpression, in: ""), ["0..<0"])
    }

    func testRangesAreUTF16AfterEmojiCombiningMarksCJKAndCRLF() {
        let text = "👩‍👩‍👧‍👦 cafe\u{301}\r\n日本語 word\r\n😀word\u{FEFF}word"
        XCTAssertEqual(found("word", in: text), ["word", "word", "word"])
        XCTAssertEqual(found("w(o)rd", .regularExpression, in: text), ["word", "word", "word"])
        XCTAssertEqual(ranges("word", in: text), ranges("w(o)rd", .regularExpression, in: text))
        XCTAssertEqual(found("e\u{301}\r\n日", in: text), ["e\u{301}\r\n日"])
        XCTAssertEqual(ranges("a", in: "\u{FEFF}a"), ["1..<2"])
        XCTAssertEqual(ranges("a", .regularExpression, in: "\u{FEFF}a"), ["1..<2"])
    }

    func testMatchesNeverSplitASurrogatePair() {
        XCTAssertEqual(ranges("😁", in: "😀😁😀"), ["2..<4"])
        XCTAssertEqual(ranges(".", .regularExpression, in: "😀a"), ["0..<2", "2..<3"])
        XCTAssertEqual(ranges("x*", .regularExpression, in: "😀"), ["0..<0", "2..<2"])
        XCTAssertEqual(ranges(#"\x{D83D}"#, .regularExpression, in: "😀"), [])
    }

    func testMalformedUTF8NeverReadsPastTheText() {
        for tail: [UInt8] in [[0xF0], [0xE6, 0x97], [0x80], [0xFF, 0xFF]] {
            let buffer = UTF8GapBuffer(utf8Bytes: Array("a日".utf8) + tail)
            for query in ["a", "日", "本", "😀"] {
                for options in [DocumentSearchOptions(), .wholeWord, .regularExpression] {
                    let expected = ["a": ["0..<1"], "日": ["1..<2"]][query] ?? []
                    XCTAssertEqual(ranges(DocumentSearchEngine.search(query, options: options, in: buffer)), expected)
                }
            }
        }
    }

    func testCaseRuleOutsideASCII() {
        XCTAssertEqual(found("é", in: "é É e E e\u{301}"), ["é", "É"])
        XCTAssertEqual(found("straße", in: "Straße STRAẞE STRASSE"), ["Straße", "STRAẞE"])
        XCTAssertEqual(ranges("straße", in: "ẞ STRAẞE!"), ["2..<8"], "ẞ is longer than ß in UTF-8, not in UTF-16")
        XCTAssertEqual(found("i", in: "i I ı İ"), ["i", "I"])
        XCTAssertEqual(found("ı", in: "i I ı İ"), ["ı"])
        XCTAssertEqual(found("İ", in: "i I ı İ"), ["İ"])
        XCTAssertEqual(found("σ", in: "σ ς Σ s"), ["σ", "ς", "Σ"])
        XCTAssertEqual(found("k", in: "k K \u{212A}"), ["k", "K"])
        XCTAssertEqual(found("s", in: "s S ſ ß"), ["s", "S"])
        XCTAssertEqual(found("ДОМ", in: "дом Дом"), ["дом", "Дом"])
        XCTAssertEqual(found("é", .caseSensitive, in: "é É"), ["é"])
    }

    func testCaseRuleAgreesWithICUForEveryNonASCIILetter() throws {
        let letters = (UInt32(0x80)..<0x20000).compactMap(Unicode.Scalar.init).filter(\.properties.changesWhenCaseMapped)
        XCTAssertGreaterThan(letters.count, 2_500)
        let text = letters.map { String($0) }.joined(separator: "\n")
        let buffer = UTF8GapBuffer(text)
        for letter in letters {
            let icu = try NSRegularExpression(
                pattern: String(format: "^\\x{%X}$", letter.value),
                options: [.caseInsensitive, .anchorsMatchLines]
            )
            let expected = icu.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
                .map { "\($0.range.lowerBound)..<\($0.range.upperBound)" }
            XCTAssertEqual(ranges(DocumentSearchEngine.search(String(letter), in: buffer)), expected, "\(letter)")
        }
    }

    func testWholeWord() {
        let text = "cat concat cat_ _cat cat9 9cat (cat) cat-nap cat's Cat"
        XCTAssertEqual(ranges("cat", .wholeWord, in: text), ["0..<3", "32..<35", "37..<40", "45..<48", "51..<54"])
        XCTAssertEqual(ranges("12", .wholeWord, in: "123 12 1.12 x12"), ["4..<6", "9..<11"])
        XCTAssertEqual(ranges("snake_case", .wholeWord, in: "snake_case_x snake_case"), ["13..<23"])
        XCTAssertEqual(ranges("caf", .wholeWord, in: "café"), [])
        XCTAssertEqual(ranges("cafe", .wholeWord, in: "cafe\u{301} cafe"), ["6..<10"])
        XCTAssertEqual(ranges("a-a", .wholeWord, in: "ba-a-a"), ["3..<6"], "A rejected candidate must not hide the next one")
    }

    func testWholeWordInScriptsWithoutSpaces() {
        XCTAssertEqual(found("日本", .wholeWord, in: "日本語テキスト"), ["日本"])
        XCTAssertEqual(found("テキスト", .wholeWord, in: "日本語テキストを書く"), ["テキスト"])
        XCTAssertEqual(found("テキ", .wholeWord, in: "日本語テキスト"), [])
    }

    func testWholeWordWhenTheQueryStartsOrEndsWithPunctuation() {
        XCTAssertEqual(ranges("foo()", .wholeWord, in: "foo() xfoo() foo()x"), ["0..<5", "13..<18"])
        XCTAssertEqual(ranges("#tag", .wholeWord, in: "a#tag #tags #tag"), ["1..<5", "12..<16"])
        XCTAssertEqual(ranges("**", .wholeWord, in: "a**b**"), ["1..<3", "4..<6"])
    }

    func testRegularExpressionCaseAndWholeWord() {
        XCTAssertEqual(found(#"v\d+"#, .regularExpression, in: "v1 V22"), ["v1", "V22"])
        XCTAssertEqual(found(#"v\d+"#, [.regularExpression, .caseSensitive], in: "v1 V22"), ["v1"])
        XCTAssertEqual(found("fix|fixed", [.regularExpression, .wholeWord], in: "fixed fix prefix"), ["fixed", "fix"])
        XCTAssertEqual(found("日本", [.regularExpression, .wholeWord], in: "日本語"), ["日本"])
    }

    func testLineAnchorsWithEveryLineEnding() {
        XCTAssertEqual(found(#"^\w+$"#, .regularExpression, in: "one\ntwo\n\nthree"), ["one", "two", "three"])
        XCTAssertEqual(found(#"^\w+$"#, .regularExpression, in: "one\rtwo"), ["one", "two"])
        let crlf = "one\r\ntwo\r\n\r\nthree"
        XCTAssertEqual(found("^.*$", .regularExpression, in: crlf), ["one", "two", "", "three"])
        XCTAssertEqual(ranges("^", .regularExpression, in: crlf), ["0..<0", "5..<5", "10..<10", "12..<12"])
        XCTAssertEqual(ranges("$", .regularExpression, in: crlf), ["3..<3", "8..<8", "10..<10", "17..<17"])
    }

    func testZeroLengthMatchesAreReportedOnceEachAndTerminate() {
        XCTAssertEqual(ranges("a*", .regularExpression, in: "baab"), ["0..<0", "1..<3", "3..<3", "4..<4"])
        XCTAssertEqual(ranges(#"\b"#, .regularExpression, in: "to be"), ["0..<0", "2..<2", "3..<3", "5..<5"])
    }

    func testInvalidPatternsReturnATypedFailure() {
        for pattern in ["(", ")", "a)(b", "[a", "*a", "a**", "a{2,1}", "\\", "(?<=a+)b", #"\p{Nope}"#, "(?<x>a)\\k<y>"] {
            for options in [DocumentSearchOptions.regularExpression, [.regularExpression, .wholeWord]] {
                XCTAssertEqual(
                    DocumentSearchEngine.search(pattern, options: options, in: UTF8GapBuffer("ab (a)(b)")),
                    .failure(.invalidPattern),
                    pattern
                )
            }
        }
    }

    func testRunawayPatternStopsAtTheTimeLimit() {
        let buffer = UTF8GapBuffer(String(repeating: "a", count: 5_000) + "b")
        for pattern in ["(a+)+$", "(a|aa)+$", "(.*)*x"] {
            var result: DocumentSearchResult?
            let elapsed = ContinuousClock().measure {
                result = DocumentSearchEngine.search(
                    pattern,
                    options: .regularExpression,
                    in: buffer,
                    timeLimit: .milliseconds(50)
                )
            }
            XCTAssertEqual(result, .failure(.limitExceeded), pattern)
            XCTAssertLessThan(elapsed, .seconds(2), pattern)
        }
    }

    func testRunawayPlainSearchStopsAtTheTimeLimit() {
        let half = String(repeating: "a", count: 500)
        let result = DocumentSearchEngine.search(
            half + "b" + half,
            in: UTF8GapBuffer(String(repeating: "a", count: 1_000_000)),
            timeLimit: .milliseconds(5)
        )
        XCTAssertEqual(result, .failure(.limitExceeded))
    }

    func testPatternThatExhaustsICUMemoryIsAFailureNotAnEmptyResult() {
        let result = DocumentSearchEngine.search(
            #"(.|\n)*"#,
            options: .regularExpression,
            in: UTF8GapBuffer(String(repeating: "a", count: 1_000_000)),
            timeLimit: .seconds(60)
        )
        XCTAssertEqual(result, .failure(.limitExceeded))
    }

    func testCancellingTheTaskStopsARunawayPattern() async throws {
        let search = Task.detached {
            DocumentSearchEngine.search(
                "(a+)+$",
                options: .regularExpression,
                in: UTF8GapBuffer(String(repeating: "a", count: 5_000) + "b"),
                timeLimit: .seconds(60)
            )
        }
        try await Task.sleep(for: .milliseconds(50))
        search.cancel()
        let result = await search.value
        XCTAssertEqual(result, .failure(.cancelled))
    }

    func testPlainReplacementInsertsTheTemplateAsTyped() {
        XCTAssertEqual(replacingAll("cost", with: #"$1 \n \$0"#, in: "Cost, cost"), #"$1 \n \$0, $1 \n \$0"#)
        XCTAssertEqual(replacingAll("a", with: "", in: "banana"), "bnn")
        XCTAssertEqual(replacingAll("é", with: "😀", in: "x É\r\né"), "x 😀\r\n😀")
    }

    func testRegularExpressionReplacementTemplate() {
        func swap(_ template: String, _ text: String = "key=value") -> String {
            replacingAll(#"(\w+)=(\w+)?"#, with: template, .regularExpression, in: text)
        }
        XCTAssertEqual(swap("$2=$1"), "value=key")
        XCTAssertEqual(swap("[$0]"), "[key=value]")
        XCTAssertEqual(swap("<$2>", "key="), "<>", "A group that took no part inserts nothing")
        XCTAssertEqual(swap("$12"), "key2", "There is no group 12, so this is group 1 and a 2")
        XCTAssertEqual(swap("$3 $ $x"), "$3 $ $x", "A $ that names no group stays as typed")
        XCTAssertEqual(swap(#"\$1 \\ a\tb\nc"#), "$1 \\ a\tb\nc")
        XCTAssertEqual(swap("end\\"), "end\\")
        let tenGroups = String(repeating: "(.)", count: 10)
        XCTAssertEqual(replacingAll(tenGroups, with: "$10$1$01", .regularExpression, in: "abcdefghij"), "jaa")
        XCTAssertEqual(replacingAll("^", with: "> ", .regularExpression, in: "a\r\n\r\nb"), "> a\r\n> \r\n> b")
        XCTAssertEqual(replacingAll("(?<=(a))b", with: "$1", .regularExpression, in: "ab"), "aa")
    }

    func testReplaceTouchesOnlyTheGivenMatch() throws {
        let buffer = UTF8GapBuffer("😀 one two one")
        let matches = try DocumentSearchEngine.search("one", in: buffer).get()
        let edit = DocumentSearchEngine.edit(replacing: [matches[1]], with: "1", options: [], in: buffer)
        XCTAssertEqual(edit, DocumentSearchEdit(range: matches[1].range, replacement: "1"))
        XCTAssertNil(DocumentSearchEngine.edit(replacing: [], with: "1", options: [], in: buffer))
    }

    private func ranges(_ query: String, _ options: DocumentSearchOptions = [], in text: String) -> [String] {
        ranges(DocumentSearchEngine.search(query, options: options, in: UTF8GapBuffer(text)))
    }

    private func found(_ query: String, _ options: DocumentSearchOptions = [], in text: String) -> [String] {
        let matches = (try? DocumentSearchEngine.search(query, options: options, in: UTF8GapBuffer(text)).get()) ?? []
        return matches.map { (text as NSString).substring(with: $0.range.nsRange) }
    }

    private func replacingAll(
        _ query: String,
        with template: String,
        _ options: DocumentSearchOptions = [],
        in text: String
    ) -> String {
        let buffer = UTF8GapBuffer(text)
        guard let matches = try? DocumentSearchEngine.search(query, options: options, in: buffer).get(),
              let edit = DocumentSearchEngine.edit(replacing: matches, with: template, options: options, in: buffer)
        else {
            return text
        }
        return applying(edit, to: text)
    }
}

extension DocumentSearchTests {
    func ranges(_ result: DocumentSearchResult) -> [String] {
        switch result {
        case .success(let matches):
            matches.map(\.range.description)
        case .failure(let failure):
            ["\(failure)"]
        }
    }

    func applying(_ edit: DocumentSearchEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range.nsRange, with: edit.replacement)
    }

    func gapBuffer(_ text: String, gapAt offset: Int) -> UTF8GapBuffer {
        var buffer = UTF8GapBuffer(text)
        let start = UTF8ByteOffset(UInt32(offset))
        buffer.replaceBytes(in: UTF8ByteRange(emptyAt: start), with: [0x21])
        buffer.replaceBytes(in: UTF8ByteRange(location: start, length: 1)!, with: [])
        return buffer
    }
}
