import XCTest
@testable import GalleyCore

final class PasteEditingTests: XCTestCase {
    private typealias Case = (before: String, text: String, after: String)

    private func check(_ cases: [Case], asIs: Bool = false, line: UInt = #line) {
        for (before, text, after) in cases {
            assertEdit(before, after, line: line) { $0.paste(text, selection: $1, asIs: asIs) }
        }
    }

    func testLinesAfterTheFirstStayInTheContainer() {
        check([
            ("- on¦e\n- two", "x\ny", "- onx\n  y¦e\n- two"),
            ("12. a¦\n13. b", "x\n\ny", "12. ax\n\n    y¦\n13. b"),
            ("- [ ] a¦", "x\ny", "- [ ] ax\n  y¦"),
            ("- a\n  - b¦", "- x\n- y", "- a\n  - b- x\n    - y¦"),
            ("- a\nlazy¦", "x\ny", "- a\nlazyx\n  y¦"),
            ("- a\n\n  later¦", "x\ny", "- a\n\n  laterx\n  y¦"),
            ("- a\n\n  ¦", "x\ny", "- a\n\n  x\n  y¦"),
            ("-\ta¦", "x\ny", "-\tax\n \ty¦"),
            // Quotes, and both nestings of quote and list.
            ("> a¦", "x\n\ny", "> ax\n>\n> y¦"),
            (">a¦", "x\ny", ">ax\n>y¦"),
            ("> - a¦", "x\n\ny", "> - ax\n>\n>   y¦"),
            ("- > a¦", "x\n\ny", "- > ax\n  >\n  > y¦"),
            // A table row and a heading in an item are text of that item.
            ("- a\n\n  | b¦ |\n  |---|", "x\ny", "- a\n\n  | bx\n  y¦ |\n  |---|"),
            ("- # a¦", "x\ny", "- # ax\n  y¦")
        ])
    }

    func testCodeStaysInItsBlock() {
        check([
            ("1. a\n   ```sh\n   ¦\n   ```\n\n2. b", "if x\n  y\n\nfi", "1. a\n   ```sh\n   if x\n     y\n\n   fi¦\n   ```\n\n2. b"),
            // A line of the block that is not indented yet, and lines that are indented already.
            ("1. a\n   ```\n¦\n   ```\n2. b", "x\n\ty", "1. a\n   ```\n   x\n   \ty¦\n   ```\n2. b"),
            ("1. a\n   ```\n¦   b\n   ```\n2. b", "x\ny\n", "1. a\n   ```\n   x\n   y\n   ¦b\n   ```\n2. b"),
            ("1. a\n   ```\n¦   b\n   ```\n2. b", "   x\n   y\n", "1. a\n   ```\n   x\n   y\n¦   b\n   ```\n2. b"),
            ("> ```\n> a¦\n> ```", "x\n\ny", "> ```\n> ax\n>\n> y¦\n> ```"),
            ("- a\n\n      b¦", "x\ny", "- a\n\n      bx\n      y¦"),
            ("a\n\n    b¦", "x\ny", "a\n\n    bx\n    y¦"),
            ("```\na¦\n```", "x\n\ty", "```\nax\n\ty¦\n```"),
            ("- a\n  <div>\n  b¦\n  </div>", "x\ny", "- a\n  <div>\n  bx\n  y¦\n  </div>"),
            ("- a\n  ```\n  b¦\n  ```", "\n```\nx\n```", "- a\n  ```\n  b\n  ```\n  x\n  ```¦\n  ```")
        ])
    }

    func testNothingIsAddedAtAMarkerOrOutside() {
        check([
            ("¦- a\n- b", "- x\n- y\n", "- x\n- y\n¦- a\n- b"),
            ("-¦ a", "x\ny", "-x\ny¦ a"),
            ("- a\n¦  - b", "  - x\n  - y\n", "- a\n  - x\n  - y\n¦  - b"),
            ("- a\n  ¦- b", "- x\n  - y\n  ", "- a\n  - x\n  - y\n  ¦- b"),
            ("¦> a", "> x\n> y\n", "> x\n> y\n¦> a"),
            ("- a\n\n¦  later", "  x\n  y\n", "- a\n\n  x\n  y\n¦  later"),
            ("- a\n¦", "- x\n- y", "- a\n- x\n- y¦"),
            ("¦    code", "# x\ny\n", "# x\ny\n¦    code"),
            ("a¦b", "- x\n\n\t- y\u{2028}z", "a- x\n\n\t- y\u{2028}z¦b"),
            ("# a¦", "x\ny", "# ax\ny¦"),
            ("| a¦ |\n|---|", "x\ny", "| ax\ny¦ |\n|---|"),
            ("---\na: 1¦\n---\n", "\nb: 2", "---\na: 1\nb: 2¦\n---\n"),
            ("born in\n1986. A¦", "x\ny", "born in\n1986. Ax\ny¦"),
            // The marker of the item is not passed, the one of the quote is.
            ("> ¦- a", "- x\n- y\n", "> - x\n> - y\n> ¦- a")
        ])
    }

    func testASelectionGivesWay() {
        check([
            ("- a‹b\n- c›d\n- e", "x\ny", "- ax\n  y¦d\n- e"),
            ("‹- a\n- b\n›- c", "- x\n- y\n", "- x\n- y\n¦- c"),
            // The next line is whole and has a marker of its own.
            ("- a ‹b\n›- c", "x\ny\n", "- a x\n  y\n¦- c")
        ])
    }

    func testANewlineAtTheEndLeavesTheCaretInTheContainer() {
        check([
            ("- a¦b", "\n", "- a\n  ¦b"),
            ("- a ¦b\n- c", "x\ny\n", "- a x\n  y\n  ¦b\n- c"),
            ("> a¦", "x\n", "> ax\n> ¦"),
            ("a¦b", "\n", "a\n¦b")
        ])
    }

    func testBlanksBehindTheCaretDoNotTurnTheRestIntoCode() {
        check([
            ("- a¦     b", "x\n\n", "- ax\n\n  ¦b"),
            ("- a¦\t\tb", "x\n", "- ax\n  ¦b"),
            ("> a‹b›    c", "x\n\n", "> ax\n>\n> ¦c"),
            // No code, no line break in front of them, or code already.
            ("- a¦   b", "x\n\n", "- ax\n\n  ¦   b"),
            ("- a¦     b", "x\ny", "- ax\n  y¦     b"),
            ("- a¦     ", "x\n\n", "- ax\n\n  ¦     "),
            ("- ```\n  a¦     b\n  ```", "x\n\n", "- ```\n  ax\n\n  ¦     b\n  ```")
        ])
    }

    func testAListTakesThePlaceOfAnEmptyItem() {
        check([
            ("- ¦", "- x\n- y", "- x\n- y¦"),
            ("-¦ ", "- x\n- y", "- x\n- y¦"),
            ("- a\n  - ¦\n  - b", "- x\n  - y\n\n    z\n- w", "- a\n  - x\n    - y\n\n      z\n  - w¦\n  - b"),
            ("- a\n- ¦", "    - x\n      - y\n    - z", "- a\n- x\n  - y\n- z¦"),
            ("- [ ] ¦", "- [x] x\n- [ ] y", "- [x] x\n- [ ] y¦"),
            ("1. a\n2. ¦\n3. b", "- x", "1. a\n- x¦\n3. b"),
            ("> - ¦", "- x\n- y", "> - x\n> - y¦"),
            ("- - ¦", "- x\n- y", "- - x\n  - y¦"),
            ("- ‹a›\n- b", "* x\n* y", "* x\n* y¦\n- b"),
            ("- ¦\n  - c", "- x\n- y", "- x\n- y¦\n  - c"),
            // What is below would go into another item or out of one, so the list goes into the empty item.
            ("> 1) ¦\n>   - c", "- x\n- y", "> 1) - x\n>    - y¦\n>   - c"),
            ("  2. ¦\n     - c\n\n    d", "- x\n- y", "  2. - x\n     - y¦\n     - c\n\n    d"),
            (">11. [ ] ¦\n>\n>    c", "- x\n- y", ">11. - x\n>     - y¦\n>\n>    c"),
            ("- ¦\n  - c", "1. x\n2. y", "- 1. x\n  2. y¦\n  - c"),
            ("101. [ ] ¦\n\t\t- c", "- x\n- y", "101.    - x\n\t\t- y¦\n\t\t- c"),
            // Not a list, and not empty.
            ("- ¦", "x\n- y", "- x\n  - y¦"),
            ("- ¦a", "- x\n- y", "- - x\n  - y¦a")
        ])
    }

    /// `- y` two columns in would take in what is below.
    func testPastedItemsDoNotTakeWhatIsBelow() {
        check([
            ("- a¦\n    - b", "- x\n- y", "- a- x\n    - y¦\n    - b"),
            ("- a¦\n\t- b", "- x\n- y", "- a- x\n\t- y¦\n\t- b"),
            ("> - a¦\n>     - b", "- x\n- y", "> - a- x\n>     - y¦\n>     - b"),
            ("- a¦\nlazy\n\n    later\n    - b", "- x\n- y", "- a- x\n    - y¦\nlazy\n\n    later\n    - b"),
            ("- a¦\n\n      code", "- x\n- y", "- a- x\n     - y¦\n\n      code"),
            ("- a¦\n\n        code\n    - b", "- x\n- y", "- a- x\n    - y¦\n\n        code\n    - b"),
            ("- a¦\n\n    later", "x\ny", "- ax\n  y¦\n\n    later")
        ])
    }

    /// A tab reaches less far behind a prefix, so `y` would leave `x`. In code it is part of the text.
    func testTabsKeepPastedItemsNested() {
        check([
            ("1. a\n\n   ¦", "- x\n\t- y", "1. a\n\n   - x\n       - y¦"),
            ("1. a\n\n   ¦", "```\n\tx\n```\n\ty", "1. a\n\n   ```\n   \tx\n   ```\n       y¦"),
            ("-\ta\n\n\t¦", "- x\n\t- y", "-\ta\n\n\t- x\n\t\t- y¦")
        ])
    }

    func testLineEndingsBecomeLineFeeds() {
        for ending in ["\n", "\r\n", "\r"] {
            let text = ["x", "", "y", ""].joined(separator: ending)
            check([("¦", text, "x\n\ny\n¦"), ("> a¦", text, "> ax\n>\n> y\n> ¦")])
            check([("- a¦", text, "- ax\n\ny\n¦")], asIs: true)
        }
        check([("¦", "\n\r\r\n\r", "\n\n\n\n¦")])
    }

    func testPasteAsIsAddsNothing() {
        check([
            ("- a¦", "- x\n- y", "- a- x\n- y¦"),
            ("- ¦", "- x\n- y", "- - x\n- y¦"),
            ("> ```\n> ‹a›\n> ```", "x\n\ty", "> ```\n> x\n\ty¦\n> ```")
        ], asIs: true)
    }

    func testAnEmptyTextLeavesTheSelection() {
        for asIs in [false, true] {
            assertNoEdit("a ‹b› c") { $0.paste("", selection: $1, asIs: asIs) }
        }
    }

    func testAPasteDoesNotSplitACharacter() {
        let text = "- 👩‍👩‍👧"
        let selection = UTF16Range(nsRange: NSRange(location: 4, length: 0))!
        let start = MarkedText(text: text, selection: selection)
        let plan = start.assistant().paste("x", selection: selection)
        XCTAssertEqual(plan.map { start.applying($0).text }, "- x👩‍👩‍👧")
    }
}
