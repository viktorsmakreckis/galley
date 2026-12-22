import XCTest
@testable import GalleyCore

/// A style that a shortcut turned on is remembered, so that the same shortcut ends it whatever the text in
/// between looks like.
final class OpenStylesTests: XCTestCase {
    /// Types `text` with `style` on, then `rest`. `start` marks the caret.
    private func assertTyping(
        _ style: MarkdownInlineStyle,
        _ text: String,
        then rest: String,
        at start: String,
        gives expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let result = MarkedText(start).pressing(style)?.typing(text).pressing(style)?.typing(rest)
        XCTAssertEqual(result, MarkedText(expected), file: file, line: line)
    }

    func testAStyleEndsAroundPunctuationNextToLetters() {
        assertTyping(.bold, "“确定”", then: "按钮。", at: "请点击¦", gives: "请点击**“确定”**按钮。¦")
        assertTyping(.bold, ".md", then: " file", at: "report¦", gives: "report**.md** file¦")
        assertTyping(.italic, "%", then: " off", at: "50¦", gives: "50*%* off¦")
        assertTyping(.bold, "(s)", then: " left", at: "item¦", gives: "item**(s)** left¦")
        assertTyping(.strikethrough, "-ish", then: ", so", at: "ten¦", gives: "ten~~-ish~~, so¦")
        assertTyping(.bold, "done.", then: "Next", at: "¦", gives: "**done.**Next¦")
    }

    func testAStyleInFrontOfStyledTextLeavesThatAlone() {
        assertTyping(.bold, "Full", then: " ", at: "¦**Name**: x", gives: "**Full** ¦**Name**: x")
        assertTyping(.italic, "so", then: " ", at: "¦*it* x", gives: "*so* ¦*it* x")
        assertTyping(.strikethrough, "old", then: " ", at: "a ¦~~st~~", gives: "a ~~old~~ ¦~~st~~")
        assertTyping(.inlineCode, "a", then: " ", at: "¦`b`", gives: "`a` ¦`b`")
        assertTyping(.italic, "done.", then: " ", at: "¦2*3", gives: "*done.* ¦2*3")
    }

    func testAStyleEndsBetweenDollarSigns() {
        assertTyping(.inlineCode, "$HOME", then: " is set", at: "¦", gives: "`$HOME` is set¦")
        assertTyping(.inlineCode, "a", then: ".", at: "from $5 ¦ to $7", gives: "from $5 `a`.¦ to $7")
        assertTyping(.bold, "$x$", then: ".", at: "¦", gives: "**$x$**.¦")
    }

    func testAnotherPressGoesBackInWhileTheCaretHasNotMoved() {
        let ended = MarkedText("report¦").pressing(.bold)?.typing(".md").pressing(.bold)
        XCTAssertEqual(ended, MarkedText("report**.md**¦"))
        let back = ended?.pressing(.bold)?.typing("x")
        XCTAssertEqual(back, MarkedText("report**.mdx¦**"))
        XCTAssertEqual(back?.pressing(.bold), MarkedText("report**.mdx**¦"))
    }

    // MARK: What is remembered

    /// `report**.md¦**`, typed.
    private let typed = MarkedText("report¦ x").pressing(.bold)!.typing(".md")
    private let nothing = OpenStyles()

    func testEditsOutsideAndInsideThePairKeepIt() {
        let caret = typed.selection.lowerBound.rawValue
        let start = NSRange(location: 0, length: 2)
        let renamed = typed.replacing(UTF16Range(nsRange: start)!, with: "THE re", movesCaret: false).selecting(caret + 4)
        XCTAssertEqual(renamed.text, "THE report**.md** x")
        XCTAssertNotEqual(renamed.openStyles, nothing)
        XCTAssertEqual(renamed.pressing(.bold), MarkedText("THE report**.md**¦ x"))

        let end = NSRange(location: typed.text.utf16.count, length: 0)
        let longer = typed.replacing(UTF16Range(nsRange: end)!, with: "y", movesCaret: false)
        XCTAssertEqual(longer.openStyles, typed.openStyles)

        let word = NSRange(location: caret - 2, length: 2)
        let corrected = typed.replacing(UTF16Range(nsRange: word)!, with: "text")
        XCTAssertEqual(corrected.pressing(.bold), MarkedText("report**.text**¦ x"))
    }

    func testDamageToThePairForgetsIt() {
        let caret = typed.selection.lowerBound.rawValue
        for (location, length) in [(caret, 1), (caret - 1, 2), (caret + 1, 1), (6, 1), (7, 2), (6, 7), (0, 13)] {
            let range = UTF16Range(nsRange: NSRange(location: location, length: length))!
            XCTAssertEqual(typed.replacing(range, with: "", movesCaret: false).openStyles, nothing, "without \(location), \(length)")
        }
        let insideDelimiter = UTF16Range(nsRange: NSRange(location: caret + 1, length: 0))!
        XCTAssertEqual(typed.replacing(insideDelimiter, with: "y", movesCaret: false).openStyles, nothing)
        for lineBreak in ["\n", "\r\n", "a\nb"] {
            XCTAssertEqual(typed.typing(lineBreak).openStyles, nothing)
        }
    }

    func testLeavingThePairForgetsIt() {
        let caret = typed.selection.lowerBound.rawValue
        for location in [caret - 3, caret, caret + 2] {
            XCTAssertEqual(typed.selecting(location).openStyles, typed.openStyles, "caret at \(location)")
        }
        XCTAssertEqual(typed.selecting(caret - 3, length: 3).openStyles, typed.openStyles)
        for (location, length) in [(caret - 4, 0), (caret + 3, 0), (0, 0), (caret, 3), (caret - 4, 4)] {
            XCTAssertEqual(typed.selecting(location, length: length).openStyles, nothing, "at \(location), \(length)")
        }
        // Typing goes on behind the pair, and the caret comes back later.
        let ended = typed.pressing(.bold)!
        XCTAssertNotEqual(ended.openStyles, nothing)
        XCTAssertEqual(ended.typing(" ").openStyles, nothing)
    }

    func testTheOuterPairOutlivesTheInnerOne() {
        let both = MarkedText("¦").pressing(.bold)!.typing("a ").pressing(.italic)!.typing("b")
        XCTAssertEqual(both, MarkedText("**a *b¦***"))
        let afterInner = both.pressing(.italic)!.typing(" c")
        XCTAssertEqual(afterInner, MarkedText("**a *b* c¦**"))
        XCTAssertNotEqual(afterInner.openStyles, nothing)
        XCTAssertEqual(both.selecting(3).openStyles.pairs.map(\.style), [.bold])
        XCTAssertEqual(afterInner.pressing(.bold), MarkedText("**a *b* c**¦"))
        XCTAssertEqual(both.pressing(.bold), MarkedText("**a *b***¦"))
    }

    func testTextPutRightInFrontOfThePairMovesIt() {
        let caret = typed.selection.lowerBound.rawValue
        let front = UTF16Range(nsRange: NSRange(location: 6, length: 0))!
        let moved = typed.replacing(front, with: "s", movesCaret: false).selecting(caret + 1)
        XCTAssertEqual(moved.openStyles.pairs.count, 1)
        XCTAssertEqual(moved.pressing(.bold), MarkedText("reports**.md**¦ x"))
    }

    func testAPairThatTheCaretIsNotInDoesNotCount() {
        let plan = typed.assistant().toggle(.bold, selection: .zero, openStyles: typed.openStyles)?.plan
        XCTAssertEqual(plan.map(typed.applying), MarkedText("**¦**report**.md** x"))
    }

    func testNoOtherStyleStartsInsideCode() {
        let code = MarkedText("a ¦").pressing(.inlineCode)
        for style in [MarkdownInlineStyle.bold, .italic, .strikethrough] {
            XCTAssertNotNil(code)
            XCTAssertNil(code?.pressing(style))
            XCTAssertNil(code?.typing("b").pressing(style))
        }
    }

    func testSelectedTextInThePairIsASelection() {
        let word = MarkedText("a ¦").pressing(.bold)?.typing("b")
        XCTAssertEqual(word?.selecting(4, length: 1).pressing(.bold), MarkedText("a ‹b›"))
        let words = MarkedText("a ¦").pressing(.bold)?.typing("b c")
        XCTAssertNil(words?.selecting(5, length: 1).pressing(.italic))
    }

    func testTakingAStyleBackForgetsIt() {
        let pair = MarkedText("one ¦").pressing(.bold)!
        XCTAssertEqual(pair.openStyles.pairs.count, 1)
        XCTAssertEqual(pair.pressing(.bold)?.openStyles, nothing)
    }
}
