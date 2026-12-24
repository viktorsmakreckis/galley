import XCTest
@testable import GalleyCore

final class NewlineEditingTests: XCTestCase {
    private func assertEnter(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        assertEdit(input, expected, file: file, line: line) { $0.insertNewline(selection: $1) }
    }

    private func assertPlainEnter(_ input: String, file: StaticString = #filePath, line: UInt = #line) {
        assertNoEdit(input, file: file, line: line) { $0.insertNewline(selection: $1) }
    }

    func testContinuesEveryListKind() {
        assertEnter("- one¦", "- one\n- ¦")
        assertEnter("* one¦", "* one\n* ¦")
        assertEnter("+ one¦", "+ one\n+ ¦")
        assertEnter("1. one¦", "1. one\n2. ¦")
        assertEnter("1) one¦", "1) one\n2) ¦")
        assertEnter("- one\n- two¦\n- three\n", "- one\n- two\n- ¦\n- three\n")
        assertEnter("-   wide¦", "-   wide\n-   ¦")
        assertEnter("-\ttab¦", "-\ttab\n-\t¦")
    }

    func testOrderedNumbers() {
        assertEnter("9. nine¦", "9. nine\n10. ¦")
        assertEnter("99) x¦", "99) x\n100) ¦")
        assertEnter("0. zero¦", "0. zero\n1. ¦")
        assertEnter("007. bond¦", "007. bond\n008. ¦")
        assertEnter("099. x¦", "099. x\n100. ¦")
        assertEnter("123456789. big¦", "123456789. big\n123456790. ¦")
        // Ten digits would not be a list marker, so the number stays.
        assertEnter("999999999. max¦", "999999999. max\n999999999. ¦")
        assertPlainEnter("1234567890. not a list¦")
        assertPlainEnter("1.5 is a number¦")
    }

    func testTasksContinueUnchecked() {
        assertEnter("- [ ] open¦", "- [ ] open\n- [ ] ¦")
        assertEnter("- [x] done¦", "- [x] done\n- [ ] ¦")
        assertEnter("* [X] done¦", "* [X] done\n* [ ] ¦")
        assertEnter("1. [x] done¦", "1. [x] done\n2. [ ] ¦")
        assertEnter("- [x]nope¦", "- [x]nope\n- ¦")
        assertEnter("- [link](u)¦", "- [link](u)\n- ¦")
    }

    func testQuotes() {
        assertEnter("> one¦", "> one\n> ¦")
        assertEnter("> > two¦", "> > two\n> > ¦")
        assertEnter(">> tight¦", ">> tight\n>> ¦")
        assertEnter(">bare¦", ">bare\n>¦")
        assertEnter("> - item¦", "> - item\n> - ¦")
        assertEnter("> > 3. item¦", "> > 3. item\n> > 4. ¦")
        assertEnter("- > quote in item¦", "- > quote in item\n  > ¦")
        assertEnter("- - inner¦", "- - inner\n  - ¦")
        assertEnter("10. - inner¦", "10. - inner\n    - ¦")
    }

    func testIndentationIsKept() {
        assertEnter("- a\n  - b¦", "- a\n  - b\n  - ¦")
        assertEnter("- a\n\t- b¦", "- a\n\t- b\n\t- ¦")
        assertEnter("- a\n\t- b\n\t\t1. c¦", "- a\n\t- b\n\t\t1. c\n\t\t2. ¦")
    }

    func testEmptyItemEndsTheListWithABlankLine() {
        assertEnter("- one\n- ¦", "- one\n\n¦")
        assertEnter("- one\n- ¦\n- two", "- one\n\n¦\n- two")
        assertEnter("1. one\n2. ¦", "1. one\n\n¦")
        assertEnter("- one\n- [ ] ¦", "- one\n\n¦")
        assertEnter("- one\n- [ ]¦", "- one\n\n¦")
        assertEnter("- one\n  - ¦", "- one\n\n¦")
        assertEnter("- one\n  - two\n  - ¦", "- one\n  - two\n\n¦")
        assertEnter("- one\n\t- [x] ¦\n", "- one\n\n¦\n")
        assertEnter("- one\n- ¦   \nafter", "- one\n\n¦\nafter")
        assertEnter("- one\n  wrapped\n- ¦", "- one\n  wrapped\n\n¦")
        assertEnter("- one\nwrapped\n- ¦", "- one\nwrapped\n\n¦")
        assertEnter("- one\n  ```\n  code\n  ```\n- ¦", "- one\n  ```\n  code\n  ```\n\n¦")
        assertEnter("- one\n- \n- ¦", "- one\n- \n\n¦")
        assertEnter("Buy\n- milk\n- ¦", "Buy\n- milk\n\n¦")
    }

    func testEmptyItemOnlyLosesItsMarkerWhenNoListIsRightAbove() {
        assertEnter("- ¦", "¦")
        assertEnter("- ¦\n- two", "¦\n- two")
        assertEnter("Text\n- ¦", "Text\n¦")
        assertEnter("# Title\n- ¦", "# Title\n¦")
        assertEnter("- one\n\n- ¦", "- one\n\n¦")
        assertEnter("- one\n\nText\n- ¦", "- one\n\nText\n¦")
        assertEnter("> - one\n>\n> - ¦", "> - one\n>\n> ¦")
        assertEnter("- > - one\n- > - ¦", "- > - one\n- > ¦")
    }

    func testEmptyQuoteEndsWithABlankLine() {
        assertEnter("> one\n> ¦", "> one\n\n¦")
        assertEnter("> one\n>¦", "> one\n\n¦")
        assertEnter("> > two\n> > ¦", "> > two\n\n¦")
        assertEnter("> - one\n> - ¦", "> - one\n>\n> ¦")
        assertEnter("> - one\n>   - ¦", "> - one\n>\n> ¦")
        assertEnter("- > one\n  > ¦", "- > one\n\n¦")
        assertEnter("- > - one\n  > - ¦", "- > - one\n  >\n  > ¦")
        assertEnter("> ¦", "¦")
        assertEnter("Text\n> ¦", "Text\n¦")
        assertEnter("> one\n>\n> ¦", "> one\n>\n¦")
    }

    /// Judged by the grammar: what is typed after the list is a paragraph of its own.
    func testTextTypedAfterAListIsNotPartOfIt() {
        let lists = [
            "- one\n- ¦", "1. one\n2. ¦", "- [ ] one\n- [ ] ¦", "- one\n  - two\n  - ¦", "- one\n  wrapped\n- ¦",
            "> - one\n> - ¦",
        ]
        for list in lists {
            let start = MarkedText(list)
            guard let plan = start.assistant().insertNewline(selection: start.selection) else {
                XCTFail("No plan for \(start)")
                continue
            }
            let text = start.applying(plan).typing("After.")
            let source = MarkdownSource(engine: DualGrammarEngine(text.text))
            guard case .standalone = source.paragraphPlacement(of: source.line(at: text.selection.lowerBound.rawValue)) else {
                XCTFail("Still in the list: \(text)")
                continue
            }
        }
    }

    func testCaretInsideTextSplitsTheItem() {
        assertEnter("- one ¦two", "- one \n- ¦two")
        assertEnter("- one¦ two", "- one\n- ¦two")
        assertEnter("- [x] one¦ two", "- [x] one\n- [ ] ¦two")
        assertEnter("1. ¦one", "1. \n2. ¦one")
        assertEnter("> one¦ two\n> three", "> one\n> ¦two\n> three")
        assertEnter("- a👩‍👩‍👧¦b", "- a👩‍👩‍👧\n- ¦b")
    }

    func testCaretInOrBeforeTheMarkerMovesTheWholeLine() {
        assertEnter("¦- one", "\n¦- one")
        assertEnter("-¦ one", "\n-¦ one")
        assertEnter("- a\n ¦ - b", "- a\n\n ¦ - b")
        assertEnter("- [¦ ] one", "\n- [¦ ] one")
        assertEnter("1¦2. one", "\n1¦2. one")
        assertEnter("¦> quote", "\n¦> quote")
        assertEnter("a\r\n¦- one", "a\r\n\r\n¦- one")
    }

    func testSelectionIsReplaced() {
        assertEnter("- one ‹two› three", "- one \n- ¦three")
        assertEnter("- ‹one›", "- \n- ¦")
        assertEnter("- o‹ne\n- tw›o", "- o\n- ¦o")
        assertEnter("- one‹\n›- two", "- one\n- ¦two")
        assertEnter("- one‹\n  - t›wo", "- one\n- ¦wo")
        assertEnter("1. o‹ne\n\ntext› end", "1. o\n2. ¦end")
        assertPlainEnter("‹- one›\n- two")
        assertPlainEnter("te‹xt\n- one› more")
    }

    func testASelectionThatReachesIntoATaskKeepsItsCheckbox() {
        assertEnter("- a‹\n›- [x] done", "- a\n- ¦[x] done")
        assertEnter("- a‹\n›- [ ] open", "- a\n- ¦[ ] open")
        assertEnter("- a‹\n- ›[X] done", "- a\n- ¦[X] done")
        assertEnter("- one ‹two\n- three\n›  - [x] done", "- one \n- ¦[x] done")
        assertEnter("- [ ] a‹\n›- [x] done", "- [ ] a\n- ¦[x] done")
        assertEnter("- [x] a‹\n›- [ ] open", "- [x] a\n- ¦[ ] open")
        assertEnter("1. a‹\r\n›2. [x] done\r\n", "1. a\r\n2. ¦[x] done\r\n")
        assertEnter("> - a‹\n›> - [x] done", "> - a\n> - ¦[x] done")
        assertEnter("> a‹\n›> - [x] done", "> a\n> ¦- [x] done")

        assertEnter("- a‹\n- [x] ›done", "- a\n- ¦done")
        assertEnter("- [x] a‹\n›- b", "- [x] a\n- [ ] ¦b")
        assertPlainEnter("a‹\n›- [x] done")
    }

    func testANumberInsideAParagraphIsText() {
        assertPlainEnter("I was born in\n1986. A great year¦")
        assertPlainEnter("I was born in\n1986. A great year¦\n\nNext")
        assertPlainEnter("I was born in\r\n1986. A ¦great year\r\n")
        assertPlainEnter("- I was born in\n  1986. A great year¦")
        assertPlainEnter("I was born in\n1986. A great year ¦")
        assertEnter("> I was born in\n> 1986. A great year¦", "> I was born in\n> 1986. A great year\n> ¦")

        assertEnter("1986. A great year¦", "1986. A great year\n1987. ¦")
        assertEnter("I was born in\n\n1986. A great year¦", "I was born in\n\n1986. A great year\n1987. ¦")
        assertEnter("Buy\n1. milk¦", "Buy\n1. milk\n2. ¦")
        assertEnter("Buy\n- milk¦", "Buy\n- milk\n- ¦")
        assertEnter("Buy\n2. ¦\n", "Buy\n¦\n")
        assertEnter("Buy\n* ¦\n", "Buy\n¦\n")
        assertEnter("1. a\n   2. b¦", "1. a\n   2. b\n   3. ¦")
    }

    func testLineEndingsArePreserved() {
        assertEnter("- a\r\n- b¦\r\n", "- a\r\n- b\r\n- ¦\r\n")
        assertEnter("- a\r- b¦\r- c", "- a\r- b\r- ¦\r- c")
        assertEnter("- a\r\n- b¦", "- a\r\n- b\r\n- ¦")
        assertEnter("- a\r- b¦", "- a\r- b\r- ¦")
        assertEnter("> a\r\n> ¦", "> a\r\n\r\n¦")
        assertEnter("- a\r- ¦\r- c", "- a\r\r¦\r- c")
        assertEnter("- a\n- b¦\r\n- c", "- a\n- b\r\n- ¦\r\n- c")
    }

    func testLiteralTextNeverContinuesAList() {
        assertPlainEnter("```\n- one¦\n```")
        assertPlainEnter("```\n- one¦")
        assertPlainEnter("~~~\n1. one\n> ¦\n~~~\n")
        assertPlainEnter("- item\n  ```\n  - code¦\n  ```")
        assertPlainEnter("- ```swift¦")
        assertPlainEnter("text\n\n    - indented code¦")
        assertPlainEnter("---\ntags:\n- one¦\n---\n")
        assertPlainEnter("+++\n- one¦\n+++\n")
        assertPlainEnter("<div>\n- one¦\n</div>")
        assertPlainEnter("```\r- one¦\r```\r")
        assertEnter("```\ncode\n```\n- one¦", "```\ncode\n```\n- one\n- ¦")
        assertEnter("- ```\n  code\n  ```\n- one¦", "- ```\n  code\n  ```\n- one\n- ¦")
        assertEnter("- ```\n  code\n  ```\n- ¦", "- ```\n  code\n  ```\n¦")
        assertEnter("---\na: b\n---\n- one¦", "---\na: b\n---\n- one\n- ¦")
    }

    func testCodeInAQuoteKeepsTheQuote() {
        assertEnter("> ```\n> - code¦\n> ```", "> ```\n> - code\n> ¦\n> ```")
        assertEnter("> ```¦", "> ```\n> ¦")
        assertEnter("> ```\n> ¦", "> ```\n> \n> ¦")
    }

    func testThematicBreaksAndPlainTextAreLeftAlone() {
        for rule in ["- - -", "* * *", "***", "---", "- - - -", "_ _ _", "*\t*\t*"] {
            assertPlainEnter("\(rule)¦")
            assertPlainEnter("text\n\n\(rule)¦\n\nmore")
        }
        assertEnter("- * * *¦", "- * * *\n- ¦")
        assertPlainEnter("¦")
        assertPlainEnter("plain¦")
        assertPlainEnter("# Heading¦")
        assertPlainEnter("-¦")
        assertPlainEnter("**bold**¦")
        assertPlainEnter("- one\n¦")
        assertPlainEnter("- one\n  wrapped¦")
    }
}
