import XCTest
@testable import GalleyCore

final class FormattingEditingTests: XCTestCase {
    private func assertToggle(
        _ style: MarkdownInlineStyle,
        _ input: String,
        _ expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertEdit(input, expected, file: file, line: line) { $0.toggle(style, selection: $1)?.plan }
    }

    /// Checks that `style` turns `plain` into `styled` and back again, selection included.
    private func assertRoundTrip(
        _ style: MarkdownInlineStyle,
        _ plain: String,
        _ styled: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let start = MarkedText(plain)
        let pressed = start.pressing(style)
        XCTAssertEqual(pressed, MarkedText(styled), "from \(start)", file: file, line: line)
        XCTAssertEqual(pressed?.pressing(style), start, "after \(MarkedText(styled))", file: file, line: line)
    }

    /// Presses one shortcut after the other, with what the editor remembers in between.
    private func assertPresses(
        _ input: String,
        _ presses: [(MarkdownInlineStyle, String)],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var editor = MarkedText(input)
        for (style, expected) in presses {
            guard let next = editor.pressing(style) else {
                XCTFail("\(style) does nothing at \(editor)", file: file, line: line)
                return
            }
            XCTAssertEqual(next, MarkedText(expected), "\(style) at \(editor)", file: file, line: line)
            editor = next
        }
    }

    private func assertNoToggle(
        _ style: MarkdownInlineStyle,
        _ input: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertNoEdit(input, file: file, line: line) { $0.toggle(style, selection: $1)?.plan }
    }

    func testWrapAndUnwrapAreInverses() {
        assertRoundTrip(.bold, "a ‹word› b", "a **‹word›** b")
        assertRoundTrip(.italic, "a ‹word› b", "a *‹word›* b")
        assertRoundTrip(.strikethrough, "a ‹word› b", "a ~~‹word›~~ b")
        assertRoundTrip(.inlineCode, "a ‹word› b", "a `‹word›` b")
        assertRoundTrip(.bold, "‹whole line›", "**‹whole line›**")
        assertRoundTrip(.bold, "mid‹dle›word", "mid**‹dle›**word")
    }

    func testEmptySelectionPutsTheCaretBetweenDelimiters() {
        assertRoundTrip(.bold, "- ¦ two", "- **¦** two")
        for prefix in ["", "text ", "te", "- ", "> ", "- [ ] ", "# ", "a\n\n"] {
            assertRoundTrip(.bold, "\(prefix)¦", "\(prefix)**¦**")
            assertRoundTrip(.italic, "\(prefix)¦", "\(prefix)*¦*")
            assertRoundTrip(.inlineCode, "\(prefix)¦", "\(prefix)`¦`")
        }
        assertRoundTrip(.bold, "wo¦rd", "wo**¦**rd")
        assertRoundTrip(.bold, "a\n¦\nb", "a\n**¦**\nb")
    }

    func testStrikethroughAtTheStartOfALineDoesNotOpenACodeFence() {
        for prefix in ["", "- ", "> ", "- [ ] ", "a\n\n", "a\n", "  ", "> - "] {
            assertPresses("\(prefix)¦\n\nb", [
                (.strikethrough, "\(prefix)~~‹ ›~~\n\nb"),
                (.bold, "\(prefix)~~**¦**~~\n\nb"),
                (.bold, "\(prefix)~~‹ ›~~\n\nb"),
                (.strikethrough, "\(prefix)¦\n\nb")
            ])
        }
        for prefix in ["text ", "te", "# "] {
            assertRoundTrip(.strikethrough, "\(prefix)¦", "\(prefix)~~¦~~")
        }
        assertNoToggle(.strikethrough, "a ~~‹ ›~~")
        // The tildes are the user's own, and so is the text at the caret.
        assertToggle(.bold, "**~~~~a¦b**", "~~~~a¦b")
    }

    func testDelimitersInsideTheSelectionAreRemoved() {
        assertToggle(.bold, "a ‹**word**› b", "a ‹word› b")
        assertToggle(.italic, "‹*word*›", "‹word›")
        assertToggle(.strikethrough, "‹~~word~~›", "‹word›")
        assertToggle(.inlineCode, "‹`word`›", "‹word›")
        assertToggle(.bold, "‹__word__›", "‹word›")
        assertToggle(.italic, "_‹word›_", "‹word›")
        assertToggle(.strikethrough, "~‹word›~", "‹word›")
        assertToggle(.strikethrough, "‹a ~~&amp;~~›", "‹a &amp;›")
    }

    func testAPartlySelectedStyledSpanIsUnwrapped() {
        assertToggle(.bold, "**one ‹two› three**", "one ‹two› three")
        assertToggle(.bold, "**wo¦rd**", "wo¦rd")
        assertToggle(.bold, "**¦word**", "¦word")
        assertToggle(.bold, "*¦*word**", "¦word")
        assertToggle(.bold, "‹**wo›rd**", "‹wo›rd")
        assertToggle(.bold, "**one\ntwo¦ three**\nfour", "one\ntwo¦ three\nfour")
        assertToggle(.bold, "> **one\n> tw¦o**", "> one\n> tw¦o")
        assertToggle(.inlineCode, "`one ¦two`", "one ¦two")
        assertToggle(.bold, "‹one **two** three›", "‹one two three›")
        assertToggle(.bold, "one ‹two **thr›ee**", "one ‹two thr›ee")
    }

    private func assertCaretMoves(
        _ style: MarkdownInlineStyle,
        _ input: String,
        _ expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertToggle(style, input, expected, file: file, line: line)
        let start = MarkedText(input)
        let plan = start.assistant().toggle(style, selection: start.selection)?.plan
        XCTAssertEqual(plan?.onlyMovesCaret, true, "\(start) changes text", file: file, line: line)
    }

    /// Checks that `style` moves the caret out of the styled text, and then back in.
    private func assertStepsOutAndIn(
        _ style: MarkdownInlineStyle,
        _ inside: String,
        _ outside: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertCaretMoves(style, inside, outside, file: file, line: line)
        assertCaretMoves(style, outside, inside, file: file, line: line)
    }

    func testAtTheEndOfAStyleOnlyTheCaretMoves() {
        for (before, after) in [("", ""), ("a ", " b"), ("a ", "b"), ("- ", "\n- b"), ("> ", ""), ("# ", ""), ("- [ ] ", ""), ("|", "|\n|-|\n")] {
            assertStepsOutAndIn(.bold, "\(before)**word¦**\(after)", "\(before)**word**¦\(after)")
            assertStepsOutAndIn(.italic, "\(before)*word¦*\(after)", "\(before)*word*¦\(after)")
            assertStepsOutAndIn(.strikethrough, "\(before)~~word¦~~\(after)", "\(before)~~word~~¦\(after)")
            assertStepsOutAndIn(.inlineCode, "\(before)`word¦`\(after)", "\(before)`word`¦\(after)")
        }
        assertStepsOutAndIn(.bold, "__word¦__", "__word__¦")
        assertStepsOutAndIn(.italic, "_word¦_", "_word_¦")
        assertStepsOutAndIn(.strikethrough, "~word¦~", "~word~¦")
        assertStepsOutAndIn(.bold, "**né 👩‍👩‍👧¦**", "**né 👩‍👩‍👧**¦")
        assertStepsOutAndIn(.bold, "> **one\n> two¦**", "> **one\n> two**¦")
        assertStepsOutAndIn(.bold, "[**word¦**](a.md)", "[**word**¦](a.md)")
        assertStepsOutAndIn(.italic, "*word\\*¦*", "*word\\**¦")
        assertStepsOutAndIn(.italic, "[*word\\*¦*](a.md)", "[*word\\**¦](a.md)")
    }

    func testNestedStylesEndOneAtATime() {
        assertStepsOutAndIn(.bold, "***word¦***", "***word**¦*")
        assertStepsOutAndIn(.italic, "***word**¦*", "***word***¦")
        assertPresses("***word¦***", [(.italic, "***word*¦**"), (.italic, "***word¦***")])
        assertPresses("***word¦***", [(.italic, "***word*¦**"), (.bold, "***word***¦"), (.bold, "***word*¦**")])
        assertStepsOutAndIn(.bold, "___word¦___", "___word__¦_")
        assertStepsOutAndIn(.italic, "**a *b¦***", "**a *b*¦**")
        assertStepsOutAndIn(.bold, "**a *b*¦**", "**a *b***¦")
        assertStepsOutAndIn(.bold, "*a **b¦***", "*a **b**¦*")
        assertStepsOutAndIn(.italic, "*a **b**¦*", "*a **b***¦")
        assertStepsOutAndIn(.strikethrough, "**~~word¦~~**", "**~~word~~¦**")
        assertStepsOutAndIn(.bold, "**~~word~~¦**", "**~~word~~**¦")
        assertStepsOutAndIn(.bold, "**`word`¦**", "**`word`**¦")

        // The caret is between two closing delimiters of bold.
        assertCaretMoves(.bold, "****word**¦**", "****word****¦")
        assertCaretMoves(.bold, "____word__¦__", "____word____¦")

        // The style that started first ends first. One that started at the same place stays on.
        assertToggle(.italic, "_**word¦**_", "**_word_¦**")
        assertToggle(.bold, "**_word¦_**", "_**word**¦_")
        assertToggle(.bold, "**~~word ¦~~**", "~~**word** ¦~~")
        // One that started later cannot go on without the other.
        assertCaretMoves(.bold, "**a *b¦***", "**a *b***¦")
        assertCaretMoves(.italic, "*a **b¦***", "*a **b***¦")
        assertCaretMoves(.bold, "**`word¦`**", "**`word`**¦")
    }

    func testCodeEndsAfterAllItsBackticks() {
        assertStepsOutAndIn(.inlineCode, "``a`b¦``", "``a`b``¦")
        assertStepsOutAndIn(.inlineCode, "`` `a`¦ ``", "`` `a` ``¦")
        assertCaretMoves(.inlineCode, "`` `a` ¦``", "`` `a` ``¦")
        assertCaretMoves(.inlineCode, "`word ¦`", "`word `¦")
        assertToggle(.inlineCode, "``a¦`b``", "a¦`b")
    }

    func testSpacesBeforeTheClosingDelimiterMoveOut() {
        assertToggle(.bold, "**word ¦**", "**word** ¦")
        assertToggle(.bold, "a **word \t¦** b", "a **word** \t¦ b")
        assertToggle(.bold, "__word ¦__", "__word__ ¦")
        assertToggle(.italic, "*word ¦*", "*word* ¦")
        assertToggle(.strikethrough, "~~word ¦~~\n\nb", "~~word~~ ¦\n\nb")
        assertToggle(.bold, "***word ¦***", "***word** ¦*")
        assertToggle(.italic, "***word** ¦*", "***word*** ¦")
        assertToggle(.italic, "**one *two ¦***", "**one *two* ¦**")
        assertToggle(.bold, "**one *two* ¦**", "**one *two*** ¦")
        assertToggle(.italic, "***word ¦***", "***word* ¦**")
        assertToggle(.bold, "**word\u{3000}¦**", "**word**\u{3000}¦")
        assertToggle(.bold, "**one\n two ¦**", "**one\n two** ¦")
        assertToggle(.bold, "> **one\n> ¦**", "> **one**\n> ¦")
        assertCaretMoves(.inlineCode, "`word ¦`", "`word `¦")
        assertNoToggle(.bold, "** ¦**")
        assertToggle(.italic, "**word ¦**", "**word *¦***")
        assertToggle(.bold, "a ¦**b**", "a **¦****b**")
        assertToggle(.italic, "*a b ¦*c*", "*a b *¦**c*")
    }

    func testOnlyTheEndOfAStyleMovesTheCaret() {
        assertToggle(.bold, "**‹word›**", "‹word›")
        assertToggle(.bold, "**wo‹rd›**", "wo‹rd›")
        assertToggle(.bold, "**wor¦d**", "wor¦d")
        assertToggle(.italic, "*a _wor¦d_ b*", "*a wor¦d b*")
        assertToggle(.inlineCode, "`wor¦d`", "wor¦d")
        assertToggle(.bold, "a **¦**", "a ¦")
        assertToggle(.bold, "**word****¦**", "**word**¦")
        assertToggle(.bold, "**word** ¦", "**word** **¦**")
        assertToggle(.italic, "**word**¦", "**word***¦*")
    }

    func testBoldAndItalicAreIndependent() {
        for start in ["***‹both›***", "***bo¦th***", "‹***both***›"] {
            let selected = { (open: String, close: String) in
                start.replacingOccurrences(of: "***‹", with: "\(open)‹").replacingOccurrences(of: "›***", with: "›\(close)")
                    .replacingOccurrences(of: "‹***", with: "‹\(open)").replacingOccurrences(of: "***›", with: "\(close)›")
                    .replacingOccurrences(of: "***bo¦th***", with: "\(open)bo¦th\(close)")
            }
            assertToggle(.bold, start, selected("*", "*"))
            assertToggle(.italic, start, selected("**", "**"))
        }
        assertRoundTrip(.italic, "**‹word›**", "***‹word›***")
        assertRoundTrip(.bold, "*‹word›*", "***‹word›***")
        assertRoundTrip(.italic, "‹**word**›", "*‹**word**›*")
        assertRoundTrip(.italic, "‹**one** two›", "*‹**one** two›*")
        assertRoundTrip(.bold, "‹one *two*›", "**‹one *two*›**")
        assertRoundTrip(.bold, "‹~~gone~~›", "**‹~~gone~~›**")
        assertToggle(.italic, "‹**_word_**›", "‹**word**›")
        assertToggle(.strikethrough, "**~~‹word›~~**", "**‹word›**")
        assertToggle(.italic, "***a‹b›* c**", "**a‹b› c**")
    }

    func testAStyleNeverLandsInTheMiddleOfAnotherDelimiter() {
        assertNoToggle(.italic, "*¦*word**")
        assertNoToggle(.italic, "**word*¦*")
        assertNoToggle(.strikethrough, "*¦*word**")
        assertNoToggle(.bold, "~¦~word~~")
        assertToggle(.italic, "*‹*word›**", "*‹**word›***")
    }

    func testAnEmptyPairAfterAStrayDelimiterCanBeRemoved() {
        for text in ["a **b ¦", "a **b\n¦", "a ~~b ¦", "- a **b\n¦", "a `` b ¦", "a ***b ¦"] {
            for style in MarkdownInlineStyle.allCases {
                let start = MarkedText(text)
                guard let pair = start.pressing(style) else {
                    XCTFail("\(style) does nothing in \(start)")
                    continue
                }
                XCTAssertEqual(pair.pressing(style), start, "\(style) in \(pair)")
            }
        }
    }

    func testDelimitersNeverCreateABlock() {
        assertNoToggle(.bold, "--¦-")
        assertNoToggle(.bold, "***¦")
        assertNoToggle(.italic, "a ‹b\n**›")
        assertNoToggle(.inlineCode, "a\n~~~¦")
        assertNoToggle(.strikethrough, "‹~a›")
        assertNoToggle(.bold, "#¦ a")
        assertRoundTrip(.bold, "* ¦", "* **¦**")
        assertRoundTrip(.bold, "a\n*¦", "a\n***¦**")
        assertRoundTrip(.strikethrough, "- ¦a", "- ~~‹ ›~~a")
    }

    func testOuterSpacesStayOutside() {
        assertRoundTrip(.bold, "a‹ word ›b", "a‹ **word** ›b")
        assertRoundTrip(.italic, "‹word ›next", "*‹word* ›next")
        assertRoundTrip(.inlineCode, "a ‹ word\t›", "a ‹ `word`\t›")
        assertRoundTrip(.strikethrough, "‹line\n›next", "~~‹line~~\n›next")
        assertRoundTrip(.bold, "‹\u{00A0}word\u{3000}›", "‹\u{00A0}**word**\u{3000}›")
        assertNoToggle(.bold, "a‹   ›b")
    }

    func testMultiLineSelections() {
        assertRoundTrip(.bold, "‹one\ntwo›", "**‹one\ntwo›**")
        assertRoundTrip(.bold, "‹one\r\ntwo›\r\n", "**‹one\r\ntwo›**\r\n")
        assertRoundTrip(.bold, "> ‹one\n> two›", "> **‹one\n> two›**")
        assertRoundTrip(.bold, "> one\n‹> two›", "> one\n‹> **two›**")
        assertRoundTrip(.bold, "‹one\n\ntwo›", "**‹one**\n\n**two›**")
        assertRoundTrip(.bold, "‹- one\n- two›\n- three", "‹- **one**\n- **two›**\n- three")
        assertRoundTrip(.italic, "‹# Title\n\n1. a\n2. [ ] b\n›", "‹# *Title*\n\n1. *a*\n2. [ ] *b*\n›")
        assertRoundTrip(
            .bold,
            "text\n\n‹one\n\n```\ncode\n```\n\ntwo›",
            "text\n\n**‹one**\n\n```\ncode\n```\n\n**two›**"
        )
        assertRoundTrip(
            .bold,
            "| ‹a | b› |\n|---|---|\n| c | d |\n",
            "| **‹a** | **b›** |\n|---|---|\n| c | d |\n"
        )
        assertToggle(.bold, "‹**one**\n\ntwo›", "‹one\n\ntwo›")
    }

    func testInlineCodeAroundBackticks() {
        assertRoundTrip(.inlineCode, "‹a`b›", "``‹a`b›``")
        assertRoundTrip(.inlineCode, "‹a``b›", "```‹a``b›```")
        assertRoundTrip(.inlineCode, "‹a`b``c›", "```‹a`b``c›```")
        assertRoundTrip(.inlineCode, "x ‹`a` and `b`› y", "x `` ‹`a` and `b`› `` y")
        assertRoundTrip(.inlineCode, "‹use `x` here›", "``‹use `x` here›``")
        assertRoundTrip(.inlineCode, "stray ` then ‹code›", "stray ` then ``‹code›``")
        assertRoundTrip(.inlineCode, "`one` ‹two›", "`one` `‹two›`")
        assertToggle(.inlineCode, "‹`` `a` ``›", "‹`a`›")
        assertNoToggle(.inlineCode, "`¦word")
        assertNoToggle(.inlineCode, "a ¦`word")
        assertNoToggle(.strikethrough, "a ¦~5")
    }

    func testCharactersAreNeverSplit() {
        assertRoundTrip(.bold, "‹👩‍👩‍👧 family›", "**‹👩‍👩‍👧 family›**")
        assertRoundTrip(.bold, "‹e\u{301}te\u{301}›", "**‹e\u{301}te\u{301}›**")
        assertRoundTrip(.italic, "日‹本›語", "日*‹本›*語")
        assertRoundTrip(.italic, "*¦*\u{FE0F}\u{20E3}", "**¦**\u{FE0F}\u{20E3}")

        let family = "a👩‍👩‍👧b"
        for offset in 2..<9 {
            let caret = UTF16Range(nsRange: NSRange(location: offset, length: 0))!
            let plan = MarkedText(text: family, selection: caret).assistant().toggle(.bold, selection: caret)?.plan
            XCTAssertEqual(plan?.replacementRange.lowerBound.rawValue, 1)
            let partial = UTF16Range(nsRange: NSRange(location: offset, length: 1))!
            let wrap = MarkedText(text: family, selection: partial).assistant().toggle(.bold, selection: partial)?.plan
            XCTAssertEqual(wrap?.replacementText, "**👩‍👩‍👧**")
        }
        let accent = "e\u{301}"
        let base = UTF16Range(nsRange: NSRange(location: 0, length: 1))!
        XCTAssertEqual(
            MarkedText(text: accent, selection: base).assistant().toggle(.bold, selection: base)?.plan.replacementText,
            "**e\u{301}**"
        )
    }

    func testStylesThatOnlyTheScreenShows() {
        assertStepsOutAndIn(.bold, "report**.md¦**", "report**.md**¦")
        assertStepsOutAndIn(.strikethrough, "ten~~-ish¦~~", "ten~~-ish~~¦")
        assertRoundTrip(.strikethrough, "x‹(›", "x~~‹(›~~")
        assertCaretMoves(.bold, "*a/b**“hi”**¦*", "*a/b**“hi”¦***")
    }

    func testStrayDelimitersNextToStyledTextStayText() {
        assertRoundTrip(.bold, "‹2*3›", "**‹2*3›**")
        assertRoundTrip(.bold, "‹2*3 [*l*](u)›", "**‹2*3 [*l*](u)›**")
        assertRoundTrip(.bold, "***bi***‹(2›*3", "***bi*****‹(2›***3")
        assertRoundTrip(.italic, "*.txt and ¦*.md", "*.txt and *¦**.md")
        assertNoToggle(.strikethrough, "a ~‹5›")
        assertNoToggle(.strikethrough, "a ‹~›5")
        assertToggle(.italic, "‹*it* _it›_", "‹it it›")
    }

    func testStrayDelimitersThatWouldPairWithNewOnesLeaveTheTextAlone() {
        for text in ["a ***__[", "__***~~~", "~~a***![-", "![<\n***~~~"] {
            assertNoToggle(.bold, "‹\(text)›")
        }
        for text in ["**~~~[", "a#~~~__", "*** ~~~__ ", "\u{FEFF}a~~~![__"] {
            assertNoToggle(.strikethrough, "‹\(text)›")
        }
    }

    func testAByteOrderMarkInsideTheTextChangesNothing() {
        let mark = "\u{FEFF}"
        assertRoundTrip(.bold, "one\n\n‹\(mark)two›", "one\n\n**‹\(mark)two›**")
        assertRoundTrip(.inlineCode, "\(mark)‹two›", "\(mark)`‹two›`")
        for style in MarkdownInlineStyle.allCases {
            assertNoToggle(style, "- \(mark)‹ ›")
        }

        let accent = "\(mark)e\u{301}"
        let base = UTF16Range(nsRange: NSRange(location: 1, length: 1))!
        XCTAssertEqual(
            MarkedText(text: accent, selection: base).assistant().toggle(.bold, selection: base)?.plan.replacementText,
            "**e\u{301}**"
        )
    }

    func testDollarSignsDoNotHideStyles() {
        assertStepsOutAndIn(.inlineCode, "$5 for `a¦` or $7", "$5 for `a`¦ or $7")
        assertStepsOutAndIn(.inlineCode, "`$HOME¦`", "`$HOME`¦")
        assertToggle(.bold, "$5 for **‹a›** or $7", "$5 for ‹a› or $7")
        assertRoundTrip(.inlineCode, "$5 for ‹a› or $7", "$5 for `‹a›` or $7")
    }

    func testCodeAndLinksAreWrappedWhole() {
        assertRoundTrip(.bold, "‹see `co›de` now", "**‹see `co›de`** now")
        assertRoundTrip(.bold, "`c‹od›e`", "**`c‹od›e`**")
        assertRoundTrip(.bold, "‹see [li›nk](u) now", "**‹see [li›nk](u)** now")
        assertRoundTrip(.bold, "[a ‹link› b](u)", "[a **‹link›** b](u)")
        assertRoundTrip(.italic, "‹one **tw›o**", "*‹one **tw›o***")
        assertToggle(.bold, "**foo‹** bar›", "**foo‹** **bar›**")
        assertNoToggle(.bold, "`co¦de`")
        assertNoToggle(.bold, "[a](ur¦l)")
        assertNoToggle(.italic, "<https://ex¦ample.com>")
    }

    func testAdjacentStyledTextIsLeftAlone() {
        assertRoundTrip(.bold, "**a**‹b›", "**a****‹b›**")
        assertRoundTrip(.italic, "**a**‹b›", "**a***‹b›*")
        assertRoundTrip(.bold, "a‹.›b", "a**‹.›**b")
    }

    func testLiteralBlocksAreLeftAlone() {
        for style in MarkdownInlineStyle.allCases {
            assertNoToggle(style, "```\nco¦de\n```")
            assertNoToggle(style, "```\n‹code›\n```")
            assertNoToggle(style, "```\n¦\n```")
            assertNoToggle(style, "```\n¦")
            assertNoToggle(style, "text\n\n    co¦de")
            assertNoToggle(style, "---\ntitle¦: x\n---\n")
            assertNoToggle(style, "<div>\nht¦ml\n</div>")
        }
    }

    private func assertLink(
        _ input: String,
        pasteboard: String? = nil,
        _ expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        assertEdit(input, expected, file: file, line: line) { $0.insertLink(selection: $1, pasteboardText: pasteboard) }
    }

    func testLinkFromASelection() {
        assertLink("see ‹docs› now", "see [docs](¦) now")
        assertLink("see ‹docs› now", pasteboard: "https://example.com/a", "see [docs](https://example.com/a)¦ now")
        assertLink("a‹ docs ›b", pasteboard: "http://x.y", "a [docs](http://x.y)¦ b")
        assertLink("‹docs\n›next", "[docs](¦)\nnext")
        assertLink("‹one\ntwo›", "[one\ntwo](¦)")
        assertLink("‹**bold** and `code`›", "[**bold** and `code`](¦)")
        assertLink("`c‹od›e`", "[`code`](¦)")
        assertLink("- ‹👩‍👩‍👧›", "- [👩‍👩‍👧](¦)")
    }

    func testLinkWithoutASelection() {
        assertLink("a ¦ b", "a [¦]() b")
        assertLink("¦", "[¦]()")
        assertLink("- ¦", pasteboard: "https://example.com", "- [¦](https://example.com)")
    }

    func testSelectedURLBecomesTheDestination() {
        assertLink("see ‹https://example.com/x› now", "see [¦](https://example.com/x) now")
        assertLink("‹https://a.com›", pasteboard: "https://b.com", "[¦](https://a.com)")
    }

    func testPasteboardTextIsOnlyUsedWhenItIsAWebURL() {
        assertLink("‹a›", pasteboard: "  https://example.com\n", "[a](https://example.com)¦")
        assertLink("‹a›", pasteboard: "HTTPS://EXAMPLE.COM", "[a](HTTPS://EXAMPLE.COM)¦")
        assertLink("‹a›", pasteboard: "https://w.org/A_(b)", "[a](https://w.org/A_(b))¦")
        assertLink("‹a›", pasteboard: "https://w.org/a)b", "[a](<https://w.org/a)b>)¦")
        for text in ["", "hello", "https://", "ftp://x.y", "file:///etc/passwd", "javascript:alert(1)",
                     "https://a.com https://b.com", "https://a.com\nmore", "https://a.com/<b>"] {
            assertLink("‹a›", pasteboard: text, "[a](¦)")
        }
    }

    func testBracketsInTheLinkText() {
        assertLink("‹a [b] c›", "[a [b] c](¦)")
        assertLink("‹a ] b›", "[a \\] b](¦)")
        assertLink("‹a [ b›", "[a \\[ b](¦)")
    }

    func testLinksAreNotNestedOrBroken() {
        func assertNoLink(_ input: String, line: UInt = #line) {
            assertNoEdit(input, line: line) { $0.insertLink(selection: $1, pasteboardText: "https://example.com") }
        }
        assertNoLink("[a¦b](u)")
        assertNoLink("[‹ab›](u)")
        assertNoLink("[ab](u¦rl)")
        assertNoLink("‹see [ab](u) now›")
        assertNoLink("`co¦de`")
        assertNoLink("```\n‹code›\n```")
        assertNoLink("‹one\n\ntwo›")
        assertNoLink("a‹  ›b")
        assertNoLink("<https://ex¦ample.com>")
    }
}
