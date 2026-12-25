import XCTest
@testable import GalleyCore

final class ListShiftEditingTests: XCTestCase {
    private func result(_ direction: ListShiftDirection, _ start: MarkedText) -> ListShiftResult {
        start.assistant().shiftListItems(direction, selection: start.selection)
    }

    private func assertShift(
        _ direction: ListShiftDirection,
        _ input: String,
        _ expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let start = MarkedText(input)
        guard case .edit(let plan) = result(direction, start) else {
            XCTFail("\(result(direction, start)) for \(start)", file: file, line: line)
            return
        }
        XCTAssertEqual(start.applying(plan), MarkedText(expected), "from \(start)", file: file, line: line)
    }

    private func assertTab(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        assertShift(.indent, input, expected, file: file, line: line)
    }

    private func assertShiftTab(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        assertShift(.outdent, input, expected, file: file, line: line)
    }

    private func assertAtLimit(
        _ direction: ListShiftDirection,
        _ input: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(result(direction, MarkedText(input)), .atLimit, input, file: file, line: line)
    }

    private func assertNotAList(_ input: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(result(.indent, MarkedText(input)), .notAList, input, file: file, line: line)
        XCTAssertEqual(result(.outdent, MarkedText(input)), .notAList, input, file: file, line: line)
    }

    /// Nesting depth of each list item, from 1, as the editor renders it.
    private func depths(_ text: String) -> [Int] {
        let engine = DualGrammarEngine(text.hasSuffix("\n") ? text : text + "\n")
        return ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE)
            .listItems.map(\.depth)
    }

    func testTabNestsUnderTheItemAbove() {
        assertTab("- a\n- b¦", "- a\n  - b¦")
        assertTab("- a\n- ¦", "- a\n  - ¦")
        assertTab("- a\n- [ ] b¦\n", "- a\n  - [ ] b¦\n")
        assertTab("- a\n  - b\n- c¦", "- a\n  - b\n  - c¦")
        assertTab("- a\n  - b\n  - c¦", "- a\n  - b\n    - c¦")
        assertTab("> - a\n> - b¦", "> - a\n>   - b¦")
        assertTab("- a\r\n- b¦\r\n", "- a\r\n  - b¦\r\n")
        assertTab("- a\r- b¦\r", "- a\r  - b¦\r")
        XCTAssertEqual(depths("- a\n  - b"), [1, 2])
    }

    func testCaretKeepsItsPlaceInTheText() {
        assertTab("- a\n¦- b", "- a\n  ¦- b")
        assertTab("- a\n-¦ b", "- a\n  -¦ b")
        assertTab("- a\n- 🎉¦b", "- a\n  - 🎉¦b")
        assertShiftTab("- a\n  ¦- b", "- a\n¦- b")
        assertShiftTab("- a\n ¦ - b", "- a\n¦- b")
        assertShiftTab("- a\n¦  - b", "- a\n¦- b")
    }

    func testTabNestsUnderNumberedItems() {
        // Two spaces would leave the item at the same level: the text of `1. a` starts at column three.
        assertTab("1. a\n2. b¦", "1. a\n   1. b¦")
        assertTab("10. a\n11. b¦", "10. a\n    1. b¦")
        assertTab("1. a\n- b¦", "1. a\n   - b¦")
        for text in ["1. a\n   1. b", "10. a\n    1. b", "1. a\n   - b"] {
            XCTAssertEqual(depths(text), [1, 2], text)
        }
    }

    func testExistingIndentUnitIsKept() {
        assertTab("- a\n    - b\n- c¦", "- a\n    - b\n    - c¦")
        assertTab("- a\n    - b\n- c\n- d¦", "- a\n    - b\n- c\n    - d¦")
        assertTab("- a\n    - b\n    - c¦", "- a\n    - b\n        - c¦")
        assertTab("- a\n\t- b\n- c¦", "- a\n\t- b\n\t- c¦")
        assertTab("- a\n\t- b\n\t- c¦", "- a\n\t- b\n\t\t- c¦")
        assertTab("- a\n- b¦\n- c\n    - d", "- a\n    - b¦\n- c\n    - d")
        assertTab("1. a\n   - b\n   - c¦", "1. a\n   - b\n     - c¦")
        assertShiftTab("- a\n    - b¦", "- a\n- b¦")
        assertShiftTab("- a\n\t- b\n\t\t- c¦", "- a\n\t- b\n\t- c¦")
        assertShiftTab("- a\n    - b\n        - c¦", "- a\n    - b\n    - c¦")
    }

    func testListsAroundAQuotedList() {
        assertTab("- a\n‹- b\n  > - c\n- d›", "- a\n  ‹- b\n    > - c\n  - d›")
        assertTab("- a\n- b\n  > - c\n  > - d¦", "- a\n- b\n  > - c\n  >   - d¦")
        // The quote ends the list, so neither `c` nor `d` has an item above it.
        assertTab("- a\n‹- b\n> - c\n- d›", "- a\n  ‹- b\n> - c\n- d›")
        assertTab("- a\n- b¦\n  > - q\n  > text\n- d", "- a\n  - b¦\n    > - q\n    > text\n- d")
        assertTab("- a\n- > - b¦\n  > - c", "- a\n  - > - b¦\n    > - c")
        assertTab("- > - a\n  > - b¦", "- > - a\n  >   - b¦")
        assertShiftTab("‹- a\n  > - q\n  >   - r\n  - b›", "‹- a\n  > - q\n  > - r\n- b›")
    }

    func testTabOnTheFirstItemOfItsLevelDoesNothing() {
        assertAtLimit(.indent, "- item¦")
        assertAtLimit(.indent, "- a¦\n- b")
        assertAtLimit(.indent, "- a¦\n  - b\n- c")
        assertAtLimit(.indent, "> - a¦\n>   - b")
        assertAtLimit(.indent, "1. a\n\n   text\n\n   1. b¦")
        assertAtLimit(.indent, "  - only¦")
        assertAtLimit(.indent, "- a\n    - b¦")
        assertAtLimit(.indent, "- a¦\n\t- b")
    }

    func testShiftTabMovesOutOneLevel() {
        assertShiftTab("- a\n  - b¦", "- a\n- b¦")
        assertShiftTab("- a\n  - b\n    - c¦", "- a\n  - b\n  - c¦")
        assertShiftTab("- a\n  - ¦", "- a\n- ¦")
        assertShiftTab("> - a\n>   - b¦", "> - a\n> - b¦")
        assertShiftTab("  - alone¦", "- alone¦")
        assertAtLimit(.outdent, "  - a¦\n  - b")
        assertAtLimit(.outdent, "- a¦\n  - b\n\n  more")
        assertAtLimit(.outdent, "- a¦")
        assertAtLimit(.outdent, "- a\n- b¦")
        assertAtLimit(.outdent, "‹1. a\n2. b›")
        assertAtLimit(.outdent, "> - a¦")
    }

    func testMultiLineSelectionKeepsItsStructure() {
        assertTab("- a\n‹- b\n  - c\n- d›", "- a\n  ‹- b\n    - c\n  - d›")
        assertShiftTab("- a\n  ‹- b\n    - c\n  - d›", "- a\n‹- b\n  - c\n- d›")
        assertTab("- a\n- b‹b\n- c›c", "- a\n  - b‹b\n  - c›c")
        assertTab("- a\n‹- b\n›- c", "- a\n  ‹- b\n›- c")
        assertShiftTab("‹- a\n  - b›", "‹- a\n- b›")
        assertTab("- a\n- b‹b›\n  - c\n- d", "- a\n  - b‹b›\n    - c\n- d")
        assertShiftTab("‹- a\n  - b›\n    - c", "‹- a\n- b›\n  - c")
        // The first item cannot move, so the others stay as well.
        assertAtLimit(.indent, "‹- a\n- b›")
        assertAtLimit(.indent, "‹- a\n  - b\n- c›\n- d")
    }

    func testMixedSelectionMovesItemsAndTheirOwnText() {
        assertTab("- a\n- ‹b\n\nOutro›", "- a\n  - ‹b\n\nOutro›")
        assertAtLimit(.indent, "‹Intro\n\n- a›")
        assertTab(
            "- a\n‹- b\n  wrapped\n\n  ```\n  - code\n  ```\n- c›",
            "- a\n  ‹- b\n    wrapped\n\n    ```\n    - code\n    ```\n  - c›"
        )
        assertShiftTab(
            "- a\n  ‹- b\n    wrapped\n  - c›",
            "- a\n‹- b\n  wrapped\n- c›"
        )
        assertTab(
            "- a\n‹- b\n\n# Heading\n\ntext\n\n1. x\n2. y›",
            "- a\n  ‹- b\n\n# Heading\n\ntext\n\n1. x\n2. y›"
        )
    }

    func testMovedNumbersJoinTheListTheyLandIn() {
        assertTab("1. a\n   1. x\n   2. y\n2. b¦\n3. c", "1. a\n   1. x\n   2. y\n   3. b¦\n2. c")
        assertTab("1. a\n2. b¦\n3. c\n4. d\n\ntext\n\n9. z", "1. a\n   1. b¦\n2. c\n3. d\n\ntext\n\n9. z")
        assertTab("1. a\n‹2. b\n3. c›\n4. d", "1. a\n   ‹1. b\n   2. c›\n2. d")
        assertTab("1) a\n2) b¦", "1) a\n   1) b¦")
        assertTab("1. a\n   - x\n2. b¦", "1. a\n   - x\n   1. b¦")
        assertShiftTab("1. a\n   1. x\n   2. y¦\n2. b", "1. a\n   1. x\n2. y¦\n3. b")
        assertShiftTab("1. a\n   1. x\n   2. y¦\n   3. z", "1. a\n   1. x\n2. y¦\n   1. z")
        assertShiftTab("- a\n  1. x\n  2. y¦", "- a\n  1. x\n1. y¦")
        assertTab("9. a\n10. b¦", "9. a\n   1. b¦")
    }

    func testListsNumberedAllOnesStayThatWay() {
        assertTab("1. a\n1. b¦\n1. c", "1. a\n   1. b¦\n1. c")
        assertTab("1. a\n   1. x\n1. b¦\n1. c", "1. a\n   1. x\n   1. b¦\n1. c")
    }

    func testAMovedItemCountsLikeTheListItJoins() {
        assertShiftTab("1. a\n   1. x¦\n1. b", "1. a\n1. x¦\n1. b")
        assertShiftTab("1. a\n1. b\n   1. x¦", "1. a\n1. b\n1. x¦")
        assertTab("1. a\n   1. x\n   2. y\n1. b¦\n1. c", "1. a\n   1. x\n   2. y\n   3. b¦\n1. c")
        // Right below text, a list has to start with 1.
        assertTab("- a\n2. b¦\n   - c", "- a\n  1. b¦\n     - c")
        assertShiftTab("- a\n  - x¦\n  5. y", "- a\n- x¦\n  1. y")
    }

    func testTextAfterTheListKeepsItsBytes() {
        // The code is right of the text of `a`, so `a` takes it in. Its line stays as it is.
        assertTab("99. a\n100. b¦\n\n    code", "99. a\n    1. b¦\n\n    code")
        assertTab("99. a\n100. b¦\n\n\tcode", "99. a\n    1. b¦\n\n\tcode")
        assertTab("99. a\n100. ¦\n\n    code", "99. a\n    1. ¦\n\n    code")
        assertTab("> 99. a\n> 100. b¦\n>\n>     code", "> 99. a\n>     1. b¦\n>\n>     code")
        assertTab("99. a\n100. b¦\n     in b\n\n    code\n\ntail", "99. a\n    1. b¦\n         in b\n\n    code\n\ntail")
        assertTab("- a\n-    b¦\n\n    code", "- a\n  -    b¦\n\n    code")
        assertTab("- a\n100. b¦\n\n    code", "- a\n  1. b¦\n\n    code")
        assertTab("- a\n-    b¦\n\n   text", "- a\n  -    b¦\n\n   text")
        assertTab("- z\n\n  99. a\n  100. b¦\n\n      code", "- z\n\n  99. a\n      1. b¦\n\n      code")
        assertShiftTab("99. a\n    - x¦\n100. b\n\n    code", "99. a\n- x¦\n100. b\n\n    code")
    }

    func testAnItemThatStartsWithCodeIsAnItem() {
        assertTab("- a\n- ```\n  x\n  ```\n- b¦", "- a\n- ```\n  x\n  ```\n  - b¦")
        assertTab("- ```swift\n  x\n  ```\n- b¦", "- ```swift\n  x\n  ```\n  - b¦")
        assertTab("1. a\n2. ~~~\n   x\n   ~~~\n3. b¦\n4. c", "1. a\n2. ~~~\n   x\n   ~~~\n   1. b¦\n3. c")
        assertTab("> - ```\n>   x\n>   ```\n> - b¦", "> - ```\n>   x\n>   ```\n>   - b¦")
        assertTab("- <div>\n  x\n  </div>\n- b¦", "- <div>\n  x\n  </div>\n  - b¦")
        // The item itself moves with its code, and gets its number.
        assertTab("- a\n- ```¦\n  \tx\n     \n  ```\n- b", "- a\n  - ```¦\n    \tx\n       \n    ```\n- b")
        assertShiftTab("1. a\n   1. ```¦\n      x\n      ```\n2. b", "1. a\n2. ```¦\n   x\n   ```\n3. b")
        assertShiftTab("1. a\n   1. x¦\n2. ```\n   y\n   ```\n3. b", "1. a\n2. x¦\n3. ```\n   y\n   ```\n4. b")
        assertTab("- a\n-     code¦\n\n      more", "- a\n  -     code¦\n\n        more")
    }

    func testAMarkerInCodeIsCode() {
        assertNotAList("- ```\n  - x¦\n  ```\n- b")
        assertNotAList("- a\n  ```\n  - ```¦\n  ```\n- b")
        assertNotAList("    - x¦")
        assertTab("- a\n- ```¦\n  - x\n  1. y\n  ```\n- b", "- a\n  - ```¦\n    - x\n    1. y\n    ```\n- b")
    }

    func testAnItemThatStaysInItsListKeepsItsNumber() {
        assertShiftTab("  5. a¦", "5. a¦")
        // With a shorter number the code would be inside the item.
        assertShiftTab("  100. a¦\n\n    code", "100. a¦\n\n    code")
    }

    func testCodeTakenOverKeepsItsText() {
        // `1. b` ends further left than `1000000. b` did, so it takes the code in.
        assertShiftTab(
            "- o\n\n  999999. x¦\n  1000000. b\n\n          code",
            "- o\n\n1. x¦\n   1. b\n\n           code"
        )
        // The first four columns make it code. The tab reaches one column further.
        assertShiftTab(
            "- a\n  - b¦\n\n     \tcode",
            "- a\n- b¦\n\n      code"
        )
    }

    func testBlankLinesInCodeKeepTheirSpaces() {
        assertTab("- a\n- b¦\n  ```\n  x\n     \n  \n\n  ```\n  ", "- a\n  - b¦\n    ```\n    x\n       \n  \n\n    ```\n  ")
        assertShiftTab("- a\n  - b¦\n    ```\n      \n    \n    ```", "- a\n- b¦\n  ```\n    \n  \n  ```")
        assertTab("- a\n- b¦\n  - ```\n       \n    x\n    ```", "- a\n  - b¦\n    - ```\n         \n      x\n      ```")
        assertTab("- a\n- b¦\n   \n  text", "- a\n  - b¦\n   \n    text")
    }

    func testAMovedItemJoinsTheListBelowIt() {
        assertShiftTab("- a\n  1. x¦\n1. b\n2. c\n3. d", "- a\n1. x¦\n2. b\n3. c\n4. d")
        assertShiftTab("- a\n  1. x¦\n\n1. b\n2. c", "- a\n1. x¦\n\n2. b\n3. c")
        assertShiftTab("- a\n  1. x¦\n1. b", "- a\n1. x¦\n2. b")
        assertShiftTab("- a\n  - b\n    1. x¦\n  1. c\n  2. d", "- a\n  - b\n  1. x¦\n  2. c\n  3. d")
        assertShiftTab("- a\n  1. x¦\n1. b\n1. c", "- a\n1. x¦\n1. b\n1. c")
        assertShiftTab("- a\n  ‹1. x\n  2. y›\n1. b\n1. c", "- a\n‹1. x\n1. y›\n1. b\n1. c")
        assertShiftTab("- a\n  1. w\n  1. ‹x\n1. b\n   1. c›", "- a\n  1. w\n1. ‹x\n1. b\n1. c›")
        assertShiftTab("- a\n  1. w\n  1. x¦\n1. b\n2. c\n3. d", "- a\n  1. w\n1. x¦\n2. b\n3. c\n4. d")
    }

    func testAWiderNumberTakesItsLinesAlong() {
        assertTab("8. a\n\n   8. p\n   9. q\n9. b¦\n   - c", "8. a\n\n   8. p\n   9. q\n   10. b¦\n       - c")
        assertShiftTab(
            "8. a\n   - x¦\n   - y\n9. b\n\n       code\n\n   more\nlazy",
            "8. a\n- x¦\n   - y\n9. b\n\n       code\n\n   more\nlazy"
        )
        assertShiftTab("8. a\n   1. x¦\n9. b\n\n       code", "8. a\n9. x¦\n10. b\n\n        code")
    }

    func testAnOutdentedItemTakesOverWhatFollowedIt() {
        assertShiftTab("- a\n  - b¦\n    - c\n  - d\n\n  more\n- e", "- a\n- b¦\n  - c\n  - d\n\n  more\n- e")
        // The text of `1. x` starts at column three.
        assertShiftTab("- a\n  1. x¦\n  2. y\n     - z\n- d", "- a\n1. x¦\n   1. y\n      - z\n- d")
        // At column four, `y` would become a child of `c`.
        assertShiftTab("10. a\n    - x¦\n      - c\n    - y", "10. a\n- x¦\n  - c\n  - y")
        // Code keeps its text.
        assertShiftTab("- a\n\n  100. x¦\n\n      code\n", "- a\n\n1. x¦\n\n       code\n")
    }

    func testCodeKeepsItsSpacesAndTabs() {
        assertTab(
            "- a\n- b¦\n\n  ```go\n  func f() {\n  \treturn\n\n  }\n  ```\n- d",
            "- a\n  - b¦\n\n    ```go\n    func f() {\n    \treturn\n\n    }\n    ```\n- d"
        )
        // The first tab reaches two columns into the code.
        assertTab("- a\n- b¦\n\n  ```\n\tcode\n  ```", "- a\n  - b¦\n\n    ```\n      code\n    ```")
        assertTab("- a\n\t- x\n- b¦\n\t```\n\t\tcode\n\t```", "- a\n\t- x\n\t- b¦\n\t\t```\n\t\t\tcode\n\t\t```")
    }

    func testSpacesInABlankLineSayNothingAboutTheIndentation() {
        assertTab("- a\n- b¦\n\t\n  text", "- a\n  - b¦\n\t\n    text")
    }

    func testAListAfterTextIsAnotherList() {
        assertTab("- z\n  1. a\n  2. b¦\n\n  text\n\n  5. c", "- z\n  1. a\n     1. b¦\n\n  text\n\n  5. c")
    }

    func testTabsAsIndentation() {
        assertTab("- a\n\t- x\n- b¦\n\t- c\n- d", "- a\n\t- x\n\t- b¦\n\t\t- c\n- d")
        assertTab("- a\n- b¦\n\t- c", "- a\n\t- b¦\n\t\t- c")
        assertShiftTab("- a\n\t- b¦\n\t\t- c\n- d", "- a\n- b¦\n\t- c\n- d")
        assertTab("- a\n\t- x\n- b¦\n\n  more", "- a\n\t- x\n\t- b¦\n\n\t  more")
    }

    private func shifted(_ direction: ListShiftDirection, _ start: MarkedText) -> String? {
        guard case .edit(let plan) = result(direction, start) else {
            return nil
        }
        return "\(start.applying(plan))"
    }

    /// An empty item right below text is text as well, which can change how everything below is read.
    func testAnEmptyItemMovesLikeTheItemItBecomes() {
        for below in ["\n  2. b\n\n     p\nlazy\n  3. c\n", "\n  2. ```\n     b\n     ```\n  3. c\n", "\n\n     p\n  2. b\n"] {
            for start in ["- a\n  1. ", "- a\n  - 0\n  1. "] {
                for direction in [ListShiftDirection.indent, .outdent] {
                    let empty = shifted(direction, MarkedText(start + "¦" + below))
                    let named = shifted(direction, MarkedText(start + "x¦" + below))
                    XCTAssertEqual(empty?.replacingOccurrences(of: "¦", with: "x¦"), named, "\(direction) on \(start)")
                }
            }
        }
    }

    func testAWrappedLineThatStartsWithANumberStaysText() {
        assertTab("1. a\n2. It was on¦\n   3. May\n3. c", "1. a\n   1. It was on¦\n      3. May\n2. c")
        assertShiftTab("- a\n  - It was on¦\n    3. May\n  - c", "- a\n- It was on¦\n  3. May\n  - c")
        assertTab("- It was on\n  3. May\n- b¦", "- It was on\n  3. May\n  - b¦")
        assertShiftTab(
            "4) a\n   2. b\n   | c |\n   | --- |\n   9. d\n      1. e¦",
            "4) a\n   2. b\n   | c |\n   | --- |\n   9. d\n   10. e¦"
        )
        assertTab("4) a\n   2. b\n   | c |\n   | --- |\n   9. d\n   - e¦", "4) a\n   2. b\n   | c |\n   | --- |\n   9. d\n      - e¦")
        assertTab("Steps:\n01. a\n02. b¦", "Steps:\n01. a\n    01. b¦")
        // Below an item that has no text yet, it is an item.
        assertTab("1. a\n   1. \n   2. b¦", "1. a\n   1. \n      1. b¦")
    }

    func testAListThatLosesItsFirstItemsStartsWhereItDid() {
        assertTab("- x\n98. a¦\n99. b\n100. c", "- x\n  1. a¦\n98. b\n99. c")
        assertTab("- x\n‹98. a\n99. b›\n100. c", "- x\n  ‹1. a\n  2. b›\n98. c")
        assertTab("- x\n1. a¦\n2. b", "- x\n  1. a¦\n1. b")
        // What an item takes over is a new list.
        assertShiftTab("- a\n\n  5. x¦\n\n  6. y", "- a\n\n1. x¦\n\n   1. y")
    }

    func testABulletBetweenTwoNumbersLeavesThemAlone() {
        assertShiftTab("9. a\n   - x¦\n10. b\n11. c", "9. a\n- x¦\n10. b\n11. c")
        assertShiftTab("- o\n\n  9. a\n     - x¦\n  10. b", "- o\n\n  9. a\n  - x¦\n  10. b")
    }

    /// Text below a list keeps its bytes, so an item that is now right above it can take it in. Then nothing parts the
    /// list from the next one.
    func testAListGoesOnBelowTextThatAnItemTakesIn() {
        assertTab("98. a\n99. b\n100. c¦\n\n    text\n\n1. d\n2. e", "98. a\n99. b\n    1. c¦\n\n    text\n\n100. d\n101. e")
        assertTab("1. a\n2. b\n10. c¦\n\n   text\n\n1. d", "1. a\n2. b\n   1. c¦\n\n   text\n\n3. d")
        assertTab("1. a\n2. b¦\n\n  text\n\n1. c", "1. a\n   1. b¦\n\n  text\n\n1. c")
        // The next list still has no item above it to move into.
        assertTab("- a\n‹1. b\n\n  text\n\n1. c›", "- a\n  ‹1. b\n\n  text\n\n1. c›")
    }

    func testBulletsLeaveNumbersAlone() {
        assertTab("- a\n- b¦\n\n5. five\n7. seven", "- a\n  - b¦\n\n5. five\n7. seven")
    }

    func testLinesOutsideListsKeepTheStandardTab() {
        assertNotAList("plain¦")
        assertNotAList("¦")
        assertNotAList("> quote¦")
        assertNotAList("# Heading¦")
        assertNotAList("- - -¦")
        assertNotAList("***¦")
        assertNotAList("- a\n  wrapped¦")
        assertNotAList("- a\n\n  later¦")
        assertNotAList("- a\n  ```\n  code¦\n  ```")
        assertNotAList("It was\n1986. A great year¦")
        assertNotAList("- It was on\n  3. May¦")
        assertNotAList("- a\n¦")
        assertNotAList("```\n- code¦\n```")
        assertNotAList("---\n- a¦\n---\n")
        assertNotAList("| a | b |\n|---|---|\n| c¦ | d |")
        assertNotAList("‹plain› text\n- a")
    }

    func testTabThenShiftTabReturnsTheOriginal() throws {
        for input in ["- a\n- b¦", "1. a\n2. b¦\n3. c", "- a\n    - x\n- b¦", "- a\n\t- x\n- b¦", "- a\n‹- b\n  - c›\n- d"] {
            let start = MarkedText(input)
            guard case .edit(let tab) = result(.indent, start) else {
                XCTFail(input)
                continue
            }
            let indented = start.applying(tab)
            guard case .edit(let back) = result(.outdent, indented) else {
                XCTFail("\(indented)")
                continue
            }
            XCTAssertEqual(indented.applying(back), start)
        }
    }

    func testSeveralLinesOfCodeMoveByOneStep() {
        // A tab if the block has one, else its smallest indentation, else four spaces.
        assertTab("```\n‹a\nb›\n```", "```\n    ‹a\n    b›\n```")
        assertTab("```\n‹a\n  b\nc›\n    d\n```", "```\n  ‹a\n    b\n  c›\n    d\n```")
        assertTab("```\n‹a\n\tb›\n  c\n```", "```\n\t‹a\n\t\tb›\n  c\n```")
        assertTab("a\n\n    ‹x\n    y›", "a\n\n        ‹x\n        y›")
        assertTab("---\n‹a: 1\nb:\n  c: 2›\n---\n", "---\n  ‹a: 1\n  b:\n    c: 2›\n---\n")
        assertTab("```\r\n‹a\r\nb›\r\n```", "```\r\n    ‹a\r\n    b›\r\n```")
        assertTab("> ```\n> ‹a\n> b›\n> ```", "> ```\n>     ‹a\n>     b›\n> ```")
        assertTab("- a\n  ```\n  ‹x\n  y›\n  ```", "- a\n  ```\n      ‹x\n      y›\n  ```")
        // Blank lines and the lines around the code stay. A selection that ends at the start of a line leaves it out.
        assertTab("‹```\na\n\nb\n```›", "‹```\n    a\n\n    b\n```›")
        assertTab("```\n‹a\n›b\n```", "```\n    ‹a\n›b\n```")
    }

    func testShiftTabInCodeStopsAtTheFence() {
        assertShiftTab("```\n  ‹a\n    b›\n```", "```\n‹a\n  b›\n```")
        assertShiftTab("```\n\t‹a\n\t\tb›\n```", "```\n‹a\n\tb›\n```")
        assertShiftTab("```\n    a\n‹   b\n  c›\n```", "```\n    a\n‹ b\nc›\n```")
        assertShiftTab("- a\n  ```\n  ‹x\n    y›\n  ```", "- a\n  ```\n  ‹x\n  y›\n  ```")
        assertShiftTab("> ```\n>   ‹a\n>   b›\n> ```", "> ```\n> ‹a\n> b›\n> ```")
        assertShiftTab("a\n\n        ‹x\n    y›", "a\n\n    ‹x\n    y›")
        assertAtLimit(.outdent, "```\n‹a\nb›\n```")
        assertAtLimit(.outdent, "- a\n  ```\n  ‹x\n  y›\n  ```")
        assertAtLimit(.outdent, "a\n\n    ‹x\n    y›")
    }

    func testSeveralLinesOfAnythingElseStayAsTheyAre() {
        for text in [
            "‹plain\ntext›", "‹plain\ntext›\n- a", "> ‹quoted\n> text›", "- a\n  ‹wrapped\n  text›", "‹# a\n\ntext›",
            "‹| a | b |\n|---|---|\n| c | d |›", "‹text\n\n```\na\n```›", "```\n‹a\n```\ntext›", "```\n‹a\n```\n\n```\nb›\n```",
            "<div>\n‹a\nb›\n</div>", "‹\n\n›"
        ] {
            assertAtLimit(.indent, text)
            assertAtLimit(.outdent, text)
        }
    }

    func testOneLineOfCodeKeepsTheStandardTab() {
        assertNotAList("```\n‹a› b\n```")
        assertNotAList("```\n‹a b›\nc\n```")
        assertNotAList("---\na: ¦1\n---\n")
    }
}
