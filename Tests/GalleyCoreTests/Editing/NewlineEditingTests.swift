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
        assertEnter("- one\n- ¦   \nafter", "- one\n\n¦\nafter")
        assertEnter("- one\n  wrapped\n- ¦", "- one\n  wrapped\n\n¦")
        assertEnter("- one\nwrapped\n- ¦", "- one\nwrapped\n\n¦")
        assertEnter("- one\n  ```\n  code\n  ```\n- ¦", "- one\n  ```\n  code\n  ```\n\n¦")
        assertEnter("- one\n- \n- ¦", "- one\n- \n\n¦")
        assertEnter("Buy\n- milk\n- ¦", "Buy\n- milk\n\n¦")
    }

    /// `b` has two spaces, which is enough to be inside of `- a` but not of the item in between.
    func testEndingAListKeepsTheItemBelowOutOfTheOneAbove() {
        assertEnter("- a\n1. ¦\n  1. b", "- a\n\n¦\n 1. b")
        assertEnter("- a\n1. [ ] ¦\n  1. b\n     - c\n  2. d", "- a\n\n¦\n 1.  b\n     - c\n  2. d")
        assertEnter("- a\n1. ¦\n  1.    b\n        - c", "- a\n\n¦\n 1.    b\n       - c")
        assertEnter("- a\n1. ¦\n  1.    b\n        - c\n          d", "- a\n\n¦\n 1.    b\n       - c\n         d")
        assertEnter("> - a\n> 1. ¦\n>   1. b", "> - a\n>\n> ¦\n>  1. b")
        assertEnter("- a\n\n1. ¦\n  1. b", "- a\n\n¦\n 1. b")
        assertEnter("9. a\n10. ¦\n   11. b", "9. a\n\n¦\n\n  11. b")
        // Nothing holds the item below, so it stays where it is.
        assertEnter("1. ¦\n  1. b", "¦\n  1. b")
        assertEnter("1. a\n2. ¦\n1. b", "1. a\n\n¦\n1. b")
    }

    /// Right below text, `3. b` would be more of that text.
    func testTextTypedAboveANumberLeavesTheItemAnItem() {
        assertEnter("1. a\n2. ¦\n3. b", "1. a\n\n¦\n\n3. b")
        assertEnter("1. - ¦\n2. b", "¦\n\n2. b")
        assertEnter("> 1. a\r\n> 2. ¦\r\n> 3. b", "> 1. a\r\n>\r\n> ¦\r\n>\r\n> 3. b")
        assertEnter("1. a\n2. ¦\n\n3. b", "1. a\n\n¦\n\n3. b")
        assertEnter("1. a\n2. ¦\n> 3. b", "1. a\n\n¦\n> 3. b")
    }

    /// The same for an item that goes away inside another one.
    func testRemovingAnItemKeepsTheItemBelowOutOfTheOneAbove() {
        assertEnter("- a\n  - b\n   - ¦\n    - c", "- a\n  - b¦\n   - c")
        assertEnter("1. a\n   - b\n   1. ¦\n     1. c", "1. a\n   - b¦\n    1. c")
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
        assertEnter("- > one\n  > ¦", "- > one\n\n¦")
        assertEnter("- > - one\n  > - ¦", "- > - one\n  >\n  > ¦")
        assertEnter("> ¦", "¦")
        assertEnter("Text\n> ¦", "Text\n¦")
        assertEnter("> one\n>\n> ¦", "> one\n>\n¦")
    }

    /// Judged by the grammar: what is typed after the list is a paragraph of its own.
    func testTextTypedAfterAListIsNotPartOfIt() {
        let lists = [
            "- one\n- ¦", "1. one\n2. ¦", "- [ ] one\n- [ ] ¦", "- one\n  - two\n- ¦", "- one\n  wrapped\n- ¦",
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
    }

    func testANumberAtTheStartOfAWrappedLineNeverChanges() {
        assertEnter("1. We meet ¦here on\n   3. May", "1. We meet \n2. ¦here on\n   3. May")
        assertEnter("- We meet here on¦\n  3. May", "- We meet here on\n- ¦\n  3. May")
        assertEnter("1. a¦\n2. We meet on\n   3. May\n3. c", "1. a\n2. ¦\n3. We meet on\n   3. May\n4. c")
        assertEnter("> 1. We meet ¦on\n>    9) May", "> 1. We meet \n> 2. ¦on\n>    9) May")
        assertEnter("1. a¦\n2. We meet on\n   3. May or\n   4. May", "1. a\n2. ¦\n3. We meet on\n   3. May or\n   4. May")
        assertPlainEnter("1. We meet on\n   3. May¦")
        assertEnter("1. We meet on¦\n   3. May\n   4) June", "1. We meet on\n2. ¦\n   3. May\n   4) June")
        assertEnter("3. a¦\n   8. b\n\n      c\n   9. d", "3. a\n4. ¦\n   8. b\n\n      c\n   9. d")
        // What stands in between ends the text, and the last line is an item.
        assertEnter("1. a¦\n   3. b\n      > c\n   4. d", "1. a\n2. ¦\n   3. b\n      > c\n   4. d")
        assertEnter("1. a¦\n   3. b\n      ```\n      c\n      ```\n   4. d", "1. a\n2. ¦\n   3. b\n      ```\n      c\n      ```\n   4. d")
        // The text ends at a blank line and where a list can start.
        assertEnter("1. On\n   3. May\n\n   4. b¦", "1. On\n   3. May\n\n   4. b\n   5. ¦")
        assertEnter("1. On\n   3. May\n   1. b¦", "1. On\n   3. May\n   1. b\n   2. ¦")
        assertEnter("> On\n3. May¦", "> On\n3. May\n4. ¦")
    }

    func testAWrappedLineMovesDownWithItsIndentation() {
        assertEnter("1. We meet on\n   ¦3. May", "1. We meet on\n\n   ¦3. May")
        assertEnter("- a\n ¦ wrapped", "- a\n\n ¦ wrapped")
        assertEnter("- a\n\n  ¦more", "- a\n\n\n  ¦more")
        assertEnter("> 1. a\n>    ¦w\n> 2. b", "> 1. a\n>\n>    ¦w\n> 2. b")
        assertEnter("> 1. a\n> ¦   w\n> 2. b", "> 1. a\n>\n> ¦   w\n> 2. b")
        assertEnter("> 1. a\n>¦    w\n> 2. b", "> 1. a\n>\n>¦    w\n> 2. b")
        assertEnter("> - a\n>\n>   ¦more", "> - a\n>\n>\n>   ¦more")
        assertEnter("> > - a\r\n> >   ¦w\r\n> > - b", "> > - a\r\n> >\r\n> >   ¦w\r\n> > - b")
        assertEnter("- > 1. a\n  >    ¦w\n  > 2. b", "- > 1. a\n  >\n  >    ¦w\n  > 2. b")
        // No item inside the quote.
        assertEnter("> a\n>  ¦w", "> a\n>  \n> ¦w")
        assertEnter("- > a\n  > ¦w", "- > a\n  > \n  > ¦w")
        assertPlainEnter("a\n  ¦wrapped")
        assertPlainEnter("- a\n  w¦rapped")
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
        assertPlainEnter("---\ntags:\n- one¦\n---\n")
        assertPlainEnter("+++\n- one¦\n+++\n")
        assertPlainEnter("<div>\n- one¦\n</div>")
        assertPlainEnter("```\r- one¦\r```\r")
        assertEnter("```\ncode\n```\n- one¦", "```\ncode\n```\n- one\n- ¦")
        assertEnter("- ```\n  code\n  ```\n- one¦", "- ```\n  code\n  ```\n- one\n- ¦")
        assertEnter("- ```\n  code\n  ```\n- ¦", "- ```\n  code\n  ```\n\n¦")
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

    func testAParentGetsANewFirstChild() {
        assertEnter("- a¦\n  - b\n- c", "- a\n  - ¦\n  - b\n- c")
        assertEnter("- a¦\n    * b", "- a\n    * ¦\n    * b")
        assertEnter("- a¦\n\t- b", "- a\n\t- ¦\n\t- b")
        assertEnter("- a¦\n  - [x] b", "- a\n  - [ ] ¦\n  - [x] b")
        assertEnter("- [x] a¦\n  - b", "- [x] a\n  - ¦\n  - b")
        assertEnter("> - a¦\n>   - b", "> - a\n>   - ¦\n>   - b")
        assertEnter(">- a¦\n>   - b", ">- a\n>   - ¦\n>   - b")
        assertEnter("- a¦\r\n  - b\r\n", "- a\r\n  - ¦\r\n  - b\r\n")
        assertEnter("- a ‹b\n- c›\n  - d", "- a \n  - ¦\n  - d")
        // The empty one of `- - ` holds nothing yet, but the first one does.
        assertEnter("- - a¦\n    - b", "- - a\n    - ¦\n    - b")
        assertEnter("- - a¦\n  - b", "- - a\n  - ¦\n  - b")
        // In the middle of the text, the children go with the second half, which is right above them.
        assertEnter("- a¦b\n  - c", "- a\n- ¦b\n  - c")
    }

    func testANewFirstChildStandsWhereItStaysAChild() {
        // Right below `a`, it would take in what is there.
        assertEnter("- a¦\n\n  text\n\n  - b", "- a\n  - ¦\n\n  text\n\n  - b")
        assertEnter("- a¦\n\n      code\n\n  - b", "- a\n\n      code\n\n  - ¦\n  - b")
        // Right below text, only the number 1 starts a list.
        assertEnter("- a¦\n\n  5. b\n  6. c", "- a\n\n  5. ¦\n  6. b\n  7. c")
    }

    func testAtTheEndOfAWrappedLineTheChildrenGoWithTheSecondHalf() {
        assertEnter("- a¦\n  wrapped\n  - b", "- a\n- ¦\n  wrapped\n  - b")
        assertEnter("- a¦\nwrapped\n  - b", "- a\n- ¦\nwrapped\n  - b")
        assertEnter("1. a¦\n   wrapped\n   - b\n2. c", "1. a\n2. ¦\n   wrapped\n   - b\n3. c")
        assertEnter("- | a |¦\n  | --- |\n  | c |\n  - b", "- | a |\n- ¦\n  | --- |\n  | c |\n  - b")
    }

    /// A row right below the text of the new item would become a part of that text.
    func testANewItemDoesNotTakeATableApart() {
        assertEnter("- Prices¦\n  | a |\n  | --- |\n  - b", "- Prices\n- ¦\n  | a |\n  | --- |\n  - b")
        assertEnter("9. Prices¦\n\t| a |\n\t| --- |\n\t- b", "9. Prices\n10. ¦\n\t| a |\n\t| --- |\n\t- b")
        assertEnter("- ¦\n  | a |\n  | --- |\n  - b", "- \n  | a |\n  | --- |\n  - ¦\n  - b")
        assertEnter("- a¦\n\n  | b |\n  | --- |\n  - c", "- a\n  - ¦\n\n  | b |\n  | --- |\n  - c")
    }

    func testANumberWithZerosInFrontStartsAListRightBelowText() {
        assertEnter("Steps:\n01. a\n02. ¦", "Steps:\n01. a\n\n¦")
        assertEnter("Steps:\n01. a\n02. b¦", "Steps:\n01. a\n02. b\n03. ¦")
    }

    func testReturnTwiceInAParentGivesTheTextBack() {
        for text in ["- a¦\n  - b\n", "1. a¦\n   1. b\n   2. c\n", "> - a¦\n>   - [ ] b\n", "- a¦\n\n  5. b\n  6. c\n"] {
            assertReturnTwiceChangesNothing(text)
        }
    }

    /// Until it has text, the new item is text as well. Then `p` is outside of `b`, and `2. c` goes on with `lazy`.
    func testASecondReturnTakesBackTheNumbersBelowAWrappedLine() {
        assertReturnTwiceChangesNothing("- a¦\n  1. b\n\n     p\nlazy\n  2. c\n  3. d\n")
        assertReturnTwiceChangesNothing("1. a¦\n   1. b\n   2. ```\n      c\n      ```\n   3. d\n")
        assertReturnTwiceChangesNothing("> - a¦\r\n>   1. b\r\n>\r\n>      p\r\n> lazy\r\n>   2. c")
        assertReturnTwiceChangesNothing("1. a¦\n   1. \n   2. b\n2. c")
        // Return above an empty item, or next to one in the same text.
        assertEnter("- a¦\n  1. \n  2. b\n\n     p\nlazy\n  3. c", "- a\n  1. ¦\n  2. \n  3. b\n\n     p\nlazy\n  4. c")
        assertEnter("- a\n  1. \n  2. b¦\n  3. ```\n     c\n     ```\n  4. d", "- a\n  1. \n  2. b\n  3. ¦\n  4. ```\n     c\n     ```\n  5. d")
    }

    /// The new item has the four spaces of the others, so `1. x` stays code.
    func testASecondReturnKeepsCodeBehindAWideMarker() {
        assertReturnTwiceChangesNothing("-    a¦\n\n         1. x\n\n     -    b")
    }

    private func assertReturnTwiceChangesNothing(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let start = MarkedText(text)
        var end = start
        for _ in 0..<2 {
            end = end.assistant().insertNewline(selection: end.selection).map(end.applying) ?? end
        }
        XCTAssertEqual(end.text, start.text, "\(end)", file: file, line: line)
    }

    func testNumbersBelowANewItemCountOn() {
        assertEnter("1. a¦\n2. b\n3. c", "1. a\n2. ¦\n3. b\n4. c")
        assertEnter("1. a¦\n   1. b\n   2. c\n2. d", "1. a\n   1. ¦\n   2. b\n   3. c\n2. d")
        assertEnter("1. a¦\n2. b\n\n   text\n3. c", "1. a\n2. ¦\n3. b\n\n   text\n4. c")
        // Up to the first gap.
        assertEnter("1. a¦\n2. b\n5. c\n6. d", "1. a\n2. ¦\n3. b\n5. c\n6. d")
        assertEnter("1. a¦\n3. c", "1. a\n2. ¦\n3. c")
        // A list that repeats its number goes on doing so.
        assertEnter("1. a¦\n1. b\n1. c", "1. a\n1. ¦\n1. b\n1. c")
        assertEnter("1. a\n1. b¦", "1. a\n1. b\n1. ¦")
        // Two columns are too few for a child of `1. a`, so all three are in one list.
        assertEnter("1. a\n  1. b\n1. c¦", "1. a\n  1. b\n1. c\n1. ¦")
        assertEnter("> 1. a\n>   1. b\n> 1. c¦", "> 1. a\n>   1. b\n> 1. c\n> 1. ¦")
        assertEnter("  1. a\n1. b¦", "  1. a\n1. b\n1. ¦")
        assertEnter("- x\n\n    1. a\n  1. b¦", "- x\n\n    1. a\n  1. b\n  1. ¦")
        assertEnter("  1. a\n     1. b\n1. c¦", "  1. a\n     1. b\n1. c\n1. ¦")
        assertEnter("- x\n1. a\n  1. b\n1. c¦", "- x\n1. a\n  1. b\n1. c\n1. ¦")
        assertEnter("1. a\n  2. b\n3. c¦", "1. a\n  2. b\n3. c\n4. ¦")
        // A longer number needs more room.
        assertEnter("8. a¦\n9. b\n   - c\n\n   text\n10. d", "8. a\n9. ¦\n10. b\n    - c\n\n    text\n11. d")
        assertEnter("1. a¦\r\n2. b\r\n", "1. a\r\n2. ¦\r\n3. b\r\n")
        assertEnter("> 1. a¦\n> 2. b", "> 1. a\n> 2. ¦\n> 3. b")
        // Another list.
        assertEnter("1. a¦\n\ntext\n\n2. b", "1. a\n2. ¦\n\ntext\n\n2. b")
        assertEnter("1. a¦\n- x\n2. b", "1. a\n2. ¦\n- x\n2. b")
    }

    func testANestedEmptyItemMovesOut() {
        assertEnter("- a\n  - b\n  - ¦", "- a\n  - b\n- ¦")
        assertEnter("- a\n  - ¦\n- c", "- a\n- ¦\n- c")
        assertEnter("- a\n  - b\n    - ¦\n  - c", "- a\n  - b\n  - ¦\n  - c")
        assertEnter("- a\n\t- b\n\t- [ ] ¦", "- a\n\t- b\n- [ ] ¦")
        assertEnter("1. a\n   1. b\n   2. ¦\n2. c", "1. a\n   1. b\n2. ¦\n3. c")
        assertEnter("> - a\n>   - ¦", "> - a\n> - ¦")
        assertEnter("- a\r\n  - ¦\r\n", "- a\r\n- ¦\r\n")
    }

    func testTheNextLetterIsTheTextOfAnEmptyItemThatMovedOut() {
        assertEnter("- a\n  -¦ ", "- a\n- ¦")
        assertEnter("- a\n  - [ ]¦", "- a\n- [ ] ¦")
        assertEnter("- a\n  - [¦ ]\n- c", "- a\n- [ ] ¦\n- c")
        assertEnter("1. a\n   1.¦ \n2. c", "1. a\n2. ¦\n3. c")
        assertEnter("1. a\n   1. [ ]¦\n2. c", "1. a\n2. [ ] ¦\n3. c")
    }

    func testANestedEmptyItemWithSiblingsBelowGoesAway() {
        assertEnter("- a\n  - b\n  - ¦\n  - c", "- a\n  - b¦\n  - c")
        assertEnter("- a\n  - ¦\n  - c", "- a¦\n  - c")
        assertEnter("- a\n  1. b\n  2. ¦\n  3. c\n  4. d", "- a\n  1. b¦\n  2. c\n  3. d")
        assertEnter("- a\n  1. b\n  2. ¦\n  3. c\n  7. d", "- a\n  1. b¦\n  2. c\n  7. d")
        assertEnter("> - a\n>   - [ ] ¦\n>   - c", "> - a¦\n>   - c")
        assertEnter("- a\r\n  - b\r\n  - ¦\r\n  - c", "- a\r\n  - b¦\r\n  - c")
        assertEnter("- a\n  - ¦\n    - c", "- a\n  - \n    - ¦\n    - c")
        // Right below text, another number than 1 would be more of that text.
        assertEnter("- a\n  - ¦\n  2. b\n  3. c", "- a¦\n  1. b\n  2. c")
        assertEnter("- a\n  1. ¦\n  5. b", "- a¦\n  1. b")
        assertEnter("- a\n\n  - ¦\n  2. b", "- a\n¦\n  2. b")
        assertEnter("- a\n  - ¦\n  - b\n\n  ```\n  ```\n  5. c", "- a¦\n  - b\n\n  ```\n  ```\n  5. c")
        // Right behind the marker, the next letter would make it text.
        assertEnter("- a\n  -\n  - ¦\n  - c", "- a\n  - ¦\n  - c")
    }

    func testAnItemThatStartsWithCodeEndsLikeAnyOther() {
        assertEnter("- a\n- ```\n  x\n  ```\n- ¦", "- a\n- ```\n  x\n  ```\n\n¦")
        assertEnter("- ```\n  x\n  ```\n  - ¦", "- ```\n  x\n  ```\n- ¦")
        assertEnter("1. ```\n   x\n   ```\n2. b¦\n3. c", "1. ```\n   x\n   ```\n2. b\n3. ¦\n4. c")
    }

    func testReturnRightBeforeClosingMarksEndsTheStyle() {
        for mark in ["**", "*", "_", "__", "~~", "`", "``"] {
            assertEnter("- \(mark)one¦\(mark)", "- \(mark)one\(mark)\n- ¦")
            assertEnter("> \(mark)one¦\(mark) two", "> \(mark)one\(mark)\n> ¦two")
            assertEnter("1. a \(mark)one¦\(mark)\r\n2. b", "1. a \(mark)one\(mark)\r\n2. ¦\r\n3. b")
            assertEnter("- [x] \(mark)one¦\(mark)", "- [x] \(mark)one\(mark)\n- [ ] ¦")
            assertEnter("- \(mark)one¦\(mark)\n  - b", "- \(mark)one\(mark)\n  - ¦\n  - b")
            // On a later line of the item, the new line stays plain.
            assertEnter("- a\n  \(mark)one¦\(mark)", "- a\n  \(mark)one\(mark)\n¦")
        }
        // Not right before them.
        assertEnter("- **o¦ne**", "- **o\n- ¦ne**")
        assertEnter("- **one**¦", "- **one**\n- ¦")
        // Outside lists and quotes too.
        assertEnter("a **one¦** two", "a **one**\n¦ two")
        assertEnter("# **one¦**", "# **one**\n¦")
        assertEnter("[one¦](u)\r\nb", "[one](u)\r\n¦\r\nb")
        assertPlainEnter("**o¦ne**")
        assertPlainEnter("2 * 3 ¦* 4")
        assertPlainEnter("```\n**one¦**\n```")
    }

    func testNestedClosingMarksAllEnd() {
        assertEnter("- ***one¦***", "- ***one***\n- ¦")
        assertEnter("- **a *b¦***", "- **a *b***\n- ¦")
        assertEnter("- ~~**one¦**~~", "- ~~**one**~~\n- ¦")
        assertEnter("- **`one¦`**", "- **`one`**\n- ¦")
        // Between two closing runs, and between the two characters of one.
        assertEnter("- ~~**one**¦~~", "- ~~**one**~~\n- ¦")
        assertEnter("- **one*¦*", "- **one**\n- ¦")
        // Only the inner style ends here.
        assertEnter("- **a *b¦* c**", "- **a *b*\n- ¦c**")
    }

    func testReturnAtTheEndOfALink() {
        assertEnter("- [one¦](u)", "- [one](u)\n- ¦")
        assertEnter("- [one](u¦)", "- [one](u)\n- ¦")
        assertEnter("- [**one¦**](u)", "- [**one**](u)\n- ¦")
        assertEnter("- **[one¦](u)**", "- **[one](u)**\n- ¦")
        assertEnter("- [**one**¦](u)", "- [**one**](u)\n- ¦")
        assertEnter("- **[one](u¦)**", "- **[one](u)**\n- ¦")
        assertEnter("- [o¦ne](u)", "- [o\n- ¦ne](u)")
        assertEnter("- [one](u¦v)", "- [one](u\n- ¦v)")
    }

    func testSpacesBeforeClosingMarks() {
        // `**one **` is not bold, so the space goes behind the marks.
        assertEnter("- `` a` ¦``", "- `` a` ``\n- ¦")
        assertEnter("- `` a`¦ ``", "- `` a` ``\n- ¦")
        let bold = MarkedText("- ¦").pressing(.bold)?.typing("one ")
        let end = bold.flatMap { bold in
            bold.assistant().insertNewline(selection: bold.selection, openStyles: bold.openStyles).map(bold.applying)
        }
        XCTAssertEqual(end, MarkedText("- **one** \n- ¦"))
    }

    func testMarksThatCloseNothingStay() {
        assertPlainEnter("5 *3 ¦* 2")
        assertPlainEnter("see *.txt and foo ¦* bar")
        assertPlainEnter("char *p ¦* q")
        assertPlainEnter("a ~b ¦~ c")
        assertPlainEnter("**Note\n¦** b")
        assertEnter("- x **2 ¦** 3", "- x **2 \n- ¦** 3")
    }

    /// Judged by a second reader (cmark-gfm, through Foundation): where the marks move, every letter keeps its style.
    func testReturnNeverStylesOtherText() throws {
        var random = SplitMix64(seed: 49)
        let tokens = ["a", "b3", "c", " ", " ", " ", "*", "*", "**", "_", "__", "~", "~~", "`", "[", "](u)"]
        var edits = 0
        for _ in 0..<6_000 {
            let text = "a" + (0..<Int.random(in: 3...9, using: &random)).map { _ in tokens.randomElement(using: &random)! }.joined()
            let start = MarkedText(text + "¦").selecting(Int.random(in: 1...text.utf16.count, using: &random))
            guard let plan = start.assistant().insertNewline(selection: start.selection) else {
                continue
            }
            let end = start.applying(plan)
            let (before, after) = (try RenderedMarkdown(start.text), try RenderedMarkdown(end.text))
            // Some odd marks look different in the editor than in the other reader, whatever Return does.
            guard before == RenderedMarkdown(spans: InlineSpanParser().spans(in: Array(start.text.utf16)), of: start.text) else {
                continue
            }
            edits += 1
            XCTAssertEqual(after.withoutBlanks, before.withoutBlanks, "\(start) --> \(end)")
        }
        XCTAssertGreaterThan(edits, 100)
    }

    func testAStyleWithoutTextGoesAway() {
        for style in MarkdownInlineStyle.allCases {
            let start = MarkedText("- a¦").pressing(style)
            let end = start.flatMap { start in
                start.assistant().insertNewline(selection: start.selection, openStyles: start.openStyles).map(start.applying)
            }
            XCTAssertEqual(end, MarkedText("- a\n- ¦"), "\(style)")
        }
    }

    func testCodeStartsTheNewLineWithTheIndentationOfThisOne() {
        assertEnter("```\n  a¦\n```", "```\n  a\n  ¦\n```")
        assertEnter("```\n\t  a¦b\n```", "```\n\t  a\n\t  ¦b\n```")
        assertEnter("```\n    a\n  ¦  b\n```", "```\n    a\n  \n  ¦  b\n```")
        assertEnter("```\r\n  a¦\r\n```", "```\r\n  a\r\n  ¦\r\n```")
        assertEnter("a\n\n    code¦", "a\n\n    code\n    ¦")
        assertEnter("---\na:\n  b: 1¦\n---\n", "---\na:\n  b: 1\n  ¦\n---\n")
        assertPlainEnter("```\na¦\n```")
        assertPlainEnter("---\na: 1¦\n---\n")
    }

    func testCaretInTheBlanksBeforeCode() {
        assertEnter("> - a\n>   ```\n> ¦  x\n>   ```\n> - b", "> - a\n>   ```\n> \n> ¦  x\n>   ```\n> - b")
        assertEnter("> a\n>\n> ¦    x", "> a\n>\n> \n> ¦    x")
        assertEnter("> a\n>\n>  ¦   x", "> a\n>\n>  \n>  ¦   x")
        assertEnter("> ¦ ```\n>  x\n>  ```", "> \n> ¦ ```\n>  x\n>  ```")
        assertEnter("- a\n\n   ¦   x", "- a\n\n   \n   ¦   x")
        // The blank right after `>` is part of the mark.
        assertEnter("> ```\n>¦ x\n> ```", "> ```\n> \n> ¦x\n> ```")
        assertEnter("- a\n ¦ - ```\n    x\n    ```", "- a\n\n ¦ - ```\n    x\n    ```")
        assertPlainEnter("- a\n¦  ```\n  x\n  ```")
    }

    func testASelectionThatLeavesTheCodeTakesNoIndentationAlong() {
        assertPlainEnter("a\n\n    x‹\n\n›# h")
        assertPlainEnter("- a\n\n      x‹\n\n  - ›b")
        assertPlainEnter("---\na:\n  b: 1‹\n---\n›c")
        assertEnter("> a\n>\n>     x‹\n>\n> ›b", "> a\n>\n>     x\n> ¦b")
        assertEnter("a\n\n    x‹\n    y›z", "a\n\n    x\n    ¦z")
    }

    func testCodeInAnItemStaysInTheItem() {
        assertEnter("1. a\n   ```\n   x¦\n   ```\n2. b", "1. a\n   ```\n   x\n   ¦\n   ```\n2. b")
        assertEnter("1. a\n   ```¦\n   ```\n2. b", "1. a\n   ```\n   ¦\n   ```\n2. b")
        assertEnter("- ```¦\n  ```", "- ```\n  ¦\n  ```")
        assertEnter("- ```swift¦", "- ```swift\n  ¦")
        assertEnter("- a\n\t```\n\t\tx¦\n\t```", "- a\n\t```\n\t\tx\n\t\t¦\n\t```")
        assertEnter("> - ```\n>   x¦\n>   ```", "> - ```\n>   x\n>   ¦\n>   ```")
        // A blank line in code can be shorter than the item needs.
        assertEnter("- a\n  ```\n  x\n¦\n  ```", "- a\n  ```\n  x\n\n  ¦\n  ```")
        assertEnter("- a\n  <div>¦\n  </div>", "- a\n  <div>\n  ¦\n  </div>")
    }

    func testThreeLinesTypedInTheCodeOfAStepLeaveTheNextStepAnItem() throws {
        var text = MarkedText("1. a\n   ```¦\n   ```\n2. b\n")
        for line in ["if x {", "  y", "}"] {
            text = try XCTUnwrap(text.assistant().insertNewline(selection: text.selection).map(text.applying)).typing(line)
        }
        XCTAssertEqual(text.text, "1. a\n   ```\n   if x {\n     y\n     }\n   ```\n2. b\n")
        let outline = ConcealmentPlan.build(engine: DualGrammarEngine(text.text), selection: nil, chromeMode: .technicalIDE)
        XCTAssertEqual(outline.listItems.map(\.depth), [1, 1])
        let document = try AttributedString(markdown: text.text, options: .init(interpretedSyntax: .full))
        let last = try XCTUnwrap(document.runs.reversed().first)
        XCTAssertEqual(last.presentationIntent?.components.contains { $0.kind == .listItem(ordinal: 2) }, true)
    }
}
