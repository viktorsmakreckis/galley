import Foundation
import XCTest
@testable import GalleyCore

final class HiddenMatchClassifierTests: XCTestCase {
    private func check(
        _ text: String,
        _ query: String = "cat",
        _ options: DocumentSearchOptions = [],
        hidden: Int,
        inText: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let engine = DualGrammarEngine(text)
        let classifier = try XCTUnwrap(HiddenMatchClassifier(.init(engine)), file: file, line: line)
        let matches = try DocumentSearchEngine.search(query, options: options, in: engine.buffer).get()
        XCTAssertEqual(classifier.hiddenCount(in: matches), hidden, "hidden in \(text)", file: file, line: line)
        XCTAssertEqual(classifier.matchesInText(matches).count, inText, "in the text of \(text)", file: file, line: line)
    }

    func testAddressesAndTitlesOfInlineLinksAndPicturesAreHidden() throws {
        try check("[cat](https://cat.example/cat)\n", hidden: 2, inText: 1)
        try check("[cat](a \"cat\") and [b](<a cat> 'cat')\n", hidden: 3, inText: 1)
        try check("![cat](cat.png \"cat\")\n", hidden: 2, inText: 1)
        try check("[![cat](cat.png) cat](https://cat.example)\n", hidden: 2, inText: 2)
        try check("# A [link](cat) cat\n\n- [ ] [link](cat)\n\n> quoted [link](\n> cat) cat\n", hidden: 3, inText: 2)
        try check("| cat | [b](cat) |\n| --- | --- |\n| [cat](cat) | cat |\n", hidden: 2, inText: 3)
        try check("é 😀 [日本](cat) cat [b](cat)\n", hidden: 2, inText: 1)
    }

    func testEverythingElseIsText() throws {
        try check("[cat][cat], [cat][] and [cat]\n\n[cat]: https://cat.example \"cat\"\n", hidden: 0, inText: 7)
        try check("matrix[cat][cat] and [cat][dog]\n\n[dog]: cat\n", hidden: 0, inText: 4)
        try check("<https://cat.example> https://cat.example/cat\n", hidden: 0, inText: 3)
        try check("`[a](cat)`\n\n```\n[a](cat)\n```\n\n    [a](cat)\n", hidden: 0, inText: 3)
        try check("---\nurl: \"[a](cat)\"\n---\n\n<div>\n[a](cat)\n</div>\n", hidden: 0, inText: 2)
        try check(#"\[a](cat) and [a] (cat)"# + "\n", hidden: 0, inText: 2)
    }

    func testAMatchThatTouchesAnAddressIsHiddenWhenChangingItChangesTheAddress() throws {
        try check("[a cat](cat)\n", "cat](cat", hidden: 1, inText: 0)
        try check("[a](b) c\n", "](", hidden: 0, inText: 1)
        try check("[a](b  \"c\") d\n", "  ", hidden: 1, inText: 0)
        try check("[a](b) c\n", #"\b"#, .regularExpression, hidden: 2, inText: 4)
    }

    func testTheAnswerBelongsToTheTextItWasMadeFrom() throws {
        let engine = DualGrammarEngine("[a](cat)\n")
        let source = HiddenMatchClassifier.Source(engine)
        let matches = try DocumentSearchEngine.search("cat", in: engine.buffer).get()
        engine.applyEdit(utf16Range: UTF16Range(nsRange: NSRange(location: 0, length: 0))!, replacement: "cat cat cat ")
        XCTAssertEqual(HiddenMatchClassifier(source)?.hiddenCount(in: matches), 1)

        let edited = try XCTUnwrap(HiddenMatchClassifier(.init(engine)))
        let all = try DocumentSearchEngine.search("cat", in: engine.buffer).get()
        XCTAssertEqual(edited.hiddenCount(in: all), 1)
        XCTAssertEqual(edited.matchesInText(all), Array(all.prefix(3)))
    }

    func testAfterAnEditOnlyChangedParagraphsAreParsed() throws {
        let engine = DualGrammarEngine("é [a](cat)\n\n> [b](cat)\n> [c](cat)\n\n| [d](cat) | e |\n| --- | --- |\n\nno link\n")
        func edit(_ location: Int, _ length: Int = 0, _ replacement: String) {
            engine.applyEdit(utf16Range: UTF16Range(nsRange: NSRange(location: location, length: length))!, replacement: replacement)
        }
        let first = try XCTUnwrap(HiddenMatchClassifier(.init(engine)))
        XCTAssertEqual(first.parsedCount, 3)
        var earlier = first
        // Everything moves, one paragraph gets another text, and a quote loses its second mark.
        for (location, length, replacement, parsed, hidden) in [
            (0, 0, "é cat\n\n", 0, 4), (10, 1, "z", 1, 4), (30, 2, "", 1, 4), (9, 0, "[f](cat \"cat\") ", 1, 6)
        ] {
            edit(location, length, replacement)
            let next = try XCTUnwrap(HiddenMatchClassifier(.init(engine), reusing: earlier))
            let matches = try DocumentSearchEngine.search("cat", in: engine.buffer).get()
            XCTAssertEqual(next.parsedCount, parsed, "after \(replacement) at \(location)")
            XCTAssertEqual(next.hiddenCount(in: matches), hidden, "after \(replacement) at \(location)")
            earlier = next
        }
    }

    /// The spaces of the second line belong to the list, and in the other paragraph to its text. No two paragraphs are
    /// known where that changes the addresses, so this only shows that neither takes the answer of the other.
    func testTheSameCharactersInAnotherContainerAreParsedOnTheirOwn() throws {
        let paragraph = "[a](b\n  'cat')\n"
        func parsedCount(_ text: String) throws -> Int {
            try XCTUnwrap(HiddenMatchClassifier(.init(DualGrammarEngine(text)))).parsedCount
        }
        XCTAssertEqual(try parsedCount("- " + paragraph + "\n<!-- -->\n\n" + paragraph), 2)
        XCTAssertEqual(try parsedCount(paragraph + "\n" + paragraph), 1)
    }

    func testReusingAnswersLikeStartingAnew() throws {
        let pieces = [
            "[cat](cat)", "![cat](cat \"cat\")", "](", "](cat)", "[", "`", "\n", "\n\n", "\n> ", "\n- ", "\n    ", "\n```\n", "<", "\\",
            " cat ", "é", "😀", "\n\n| [cat](cat) | cat |\n| --- | --- |\n| cat | [cat](cat) |\n\n", "\n[cat]: cat\n"
        ]
        var random = SplitMix64(seed: 2)
        var reused = 0
        for _ in 0..<12 {
            let engine = DualGrammarEngine((0..<40).map { _ in pieces.randomElement(using: &random)! }.joined())
            var earlier = try XCTUnwrap(HiddenMatchClassifier(.init(engine)))
            for _ in 0..<60 {
                let text = String(decoding: engine.buffer.bytes(in: engine.buffer.fullRange)!, as: UTF8.self) as NSString
                var range = NSRange(location: Int.random(in: 0...text.length, using: &random), length: 0)
                range.length = Int.random(in: 0...min(6, text.length - range.location), using: &random)
                range = text.rangeOfComposedCharacterSequences(for: range)
                engine.applyEdit(utf16Range: UTF16Range(nsRange: range)!, replacement: pieces.randomElement(using: &random)!)
                let fresh = try XCTUnwrap(HiddenMatchClassifier(.init(engine)))
                let next = try XCTUnwrap(HiddenMatchClassifier(.init(engine), reusing: earlier))
                for query in ["cat", "](", "[a-z]*"] {
                    let options: DocumentSearchOptions = query == "[a-z]*" ? .regularExpression : []
                    let matches = try DocumentSearchEngine.search(query, options: options, in: engine.buffer).get()
                    XCTAssertEqual(next.matchesInText(matches), fresh.matchesInText(matches), "\(query) after an edit at \(range) of \(text)")
                }
                reused += fresh.parsedCount - next.parsedCount
                earlier = next
            }
        }
        XCTAssertGreaterThan(reused, 1_000)
    }

    func testReplacingInTextLeavesEveryAddressAlone() throws {
        let text = "cat [cat](cat \"cat\") cat ![cat](cat)\n"
        let engine = DualGrammarEngine(text)
        let classifier = try XCTUnwrap(HiddenMatchClassifier(.init(engine)))
        let matches = try DocumentSearchEngine.search("(c)at", options: .regularExpression, in: engine.buffer).get()
        let edit = try XCTUnwrap(DocumentSearchEngine.edit(
            replacing: classifier.matchesInText(matches), with: "$1ow", options: .regularExpression, in: engine.buffer
        ))
        let result = (text as NSString).replacingCharacters(in: edit.range.nsRange, with: edit.replacement)
        XCTAssertEqual(result, "cow [cow](cat \"cat\") cow ![cow](cat)\n")
    }

    func testACancelledTaskGetsNoAnswer() async {
        let source = HiddenMatchClassifier.Source(DualGrammarEngine("[a](cat)\n"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return HiddenMatchClassifier(source) == nil
        }
        let gotNothing = await task.value
        XCTAssertTrue(gotNothing)
    }
}
