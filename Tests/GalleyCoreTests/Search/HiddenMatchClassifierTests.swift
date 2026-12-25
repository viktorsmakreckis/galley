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
