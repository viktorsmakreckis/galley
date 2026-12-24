import XCTest
@testable import GalleyCore

/// Sweeps generated documents and selections, including offsets a text view would never produce.
final class InvariantEditingTests: XCTestCase {
    private static let linePrefixes = [
        "", "", "", "- ", "* ", "+ ", "1. ", "2) ", "10. ", "- [ ] ", "1. [x] ", "  - ", "\t- ", "    - ", "   1. ",
        "> ", "> > ", "> - ", ">   1. ", "- > ", "- - ", "# ", "    ", "  ", "```", "~~~", "---", "- - -", "| ", "-"
    ]

    private static let inlinePieces = [
        "a", "bc", "word", " ", " ", "  ", "*", "**", "***", "_", "__", "~", "~~", "`", "``", "\\", "[", "]", "(u)",
        "[a](b)", "![i](u)", "<https://x.y>", "<b>", "&amp;", "https://x.y", ".", "|", ">", "-", "=", "3",
        "é", "e\u{301}", "👍🏽", "👩‍👩‍👧", "🇱🇻", "日本", "\u{00A0}",
        "3\u{FE0F}\u{20E3}", "*\u{FE0F}\u{20E3}", "**b**", "*i*", "~~s~~", "`c`", "***bi***"
    ]

    private func makeDocument(using random: inout SplitMix64) -> String {
        let ending = ["\n", "\r\n", "\r"].randomElement(using: &random)!
        var lines: [String] = []
        if Int.random(in: 0..<12, using: &random) == 0 {
            lines += ["---", "- a: 1", "---"]
        }
        for _ in 0..<Int.random(in: 1...6, using: &random) {
            var line = Self.linePrefixes.randomElement(using: &random)!
            for _ in 0..<Int.random(in: 0...6, using: &random) {
                line += Self.inlinePieces.randomElement(using: &random)!
            }
            lines.append(line)
        }
        return lines.joined(separator: ending) + (Bool.random(using: &random) ? ending : "")
    }

    private func makeSelection(in text: String, using random: inout SplitMix64) -> UTF16Range {
        let length = text.utf16.count
        let first = Int.random(in: 0...length, using: &random)
        let second = Bool.random(using: &random) ? first : Int.random(in: 0...length, using: &random)
        return UTF16Range(nsRange: NSRange(location: min(first, second), length: abs(first - second)))!
    }

    private func isCharacterBoundary(_ offset: Int, in text: NSString) -> Bool {
        guard offset > 0, offset < text.length else {
            return offset == 0 || offset == text.length
        }
        if text.character(at: offset - 1) == 0x0D, text.character(at: offset) == 0x0A {
            return false
        }
        return text.rangeOfComposedCharacterSequence(at: offset).location == offset
    }

    /// Everything but Markdown punctuation, blanks, numbers and the `x` of a checked box.
    private func words(_ text: String) -> [Unicode.Scalar] {
        text.unicodeScalars.filter { $0 != "x" && ($0.properties.isAlphabetic || $0.value > 0x7F && $0 != "\u{00A0}") }
    }

    /// `nil` when `plan` is sound, otherwise what is wrong with it.
    private func problem(with plan: MarkdownEditPlan, on start: MarkedText) -> String? {
        let before = start.text as NSString
        let range = plan.replacementRange.nsRange
        guard NSMaxRange(range) <= before.length else {
            return "replacement out of bounds"
        }
        guard isCharacterBoundary(range.location, in: before), isCharacterBoundary(NSMaxRange(range), in: before) else {
            return "replacement splits a character"
        }
        let result = start.applying(plan)
        let after = result.text as NSString
        guard NSMaxRange(plan.newSelection.nsRange) <= after.length else {
            return "selection out of bounds"
        }
        guard isCharacterBoundary(plan.newSelection.lowerBound.rawValue, in: after),
              isCharacterBoundary(plan.newSelection.upperBound.rawValue, in: after)
        else {
            return "selection splits a character"
        }
        return nil
    }

    private func sweep(
        seed: UInt64,
        documents: Int = 1_000,
        selectionsPerDocument: Int = 6,
        _ check: (MarkedText, MarkdownEditAssistant) -> String?
    ) {
        var random = SplitMix64(seed: seed)
        var failures = 0
        for _ in 0..<documents {
            let text = makeDocument(using: &random)
            let assistant = MarkedText(text: text, selection: .zero).assistant()
            for _ in 0..<selectionsPerDocument {
                let start = MarkedText(text: text, selection: makeSelection(in: text, using: &random))
                if let problem = check(start, assistant) {
                    failures += 1
                    if failures <= 10 {
                        XCTFail("\(problem): \(start)")
                    }
                }
            }
        }
        XCTAssertEqual(failures, 0)
    }

    /// A sweep a hundred times this size (2.4 million presses) finds 14 exceptions. All are malformed text
    /// whose blocks change when it is wrapped, such as a one-column table with an empty item for a rule.
    func testStylesWrapAndUnwrapExactly() {
        var wraps = 0
        for style in MarkdownInlineStyle.allCases {
            sweep(seed: 21) { start, assistant in
                guard let plan = assistant.toggle(style, selection: start.selection)?.plan, let styled = start.pressing(style) else {
                    return nil
                }
                if let problem = problem(with: plan, on: start) {
                    return "\(style) \(problem)"
                }
                guard words(styled.text) == words(start.text) else {
                    return "\(style) changed the words to \(styled)"
                }
                guard plan.onlyMovesCaret == (styled.text == start.text) else {
                    return "\(style) \(plan) does not say whether it changes the text"
                }
                guard styled.text.utf16.count > start.text.utf16.count else {
                    return nil
                }
                wraps += 1
                guard let restored = styled.pressing(style) else {
                    return "\(style) cannot be removed from \(styled)"
                }
                let snapped = assistant.source.snapped(start.selection)
                guard restored.text == start.text,
                      restored.selection.lowerBound.rawValue == snapped.lowerBound,
                      restored.selection.upperBound.rawValue == snapped.upperBound
                else {
                    return "\(style) gave \(styled), then \(restored)"
                }
                return nil
            }
        }
        XCTAssertGreaterThan(wraps, 4_000)
    }

    /// Stray delimiters that pair up with new ones crashed Galley 1.1, about once in a hundred of these texts.
    func testFormattingSurvivesStrayDelimiters() {
        let pieces = [
            "a", "a ", " ", "\n", "*", "**", "***", "_", "__", "~", "~~", "~~~", "`", "[", "![", "\\", "<", "#", "-",
            "\u{0}", "\u{FEFF}"
        ]
        var random = SplitMix64(seed: 25)
        for _ in 0..<5_000 {
            let text = (0..<Int.random(in: 2...6, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            let everything = UTF16Range(nsRange: NSRange(location: 0, length: text.utf16.count))!
            let start = MarkedText(text: text, selection: everything)
            let assistant = start.assistant()
            for style in MarkdownInlineStyle.allCases {
                if let plan = assistant.toggle(style, selection: everything)?.plan, let problem = problem(with: plan, on: start) {
                    XCTFail("\(style) \(problem): \(start)")
                }
            }
        }
    }

    func testEnterKeepsTheWordsAndLineEndings() {
        var edits = 0
        sweep(seed: 22, documents: 3_000) { start, assistant in
            guard let plan = assistant.insertNewline(selection: start.selection) else {
                return nil
            }
            edits += 1
            if let problem = problem(with: plan, on: start) {
                return problem
            }
            let result = start.applying(plan)
            if start.selection.isEmpty, words(result.text) != words(start.text) {
                return "changed the words to \(result)"
            }
            func strayBreaks(_ text: String) -> (cr: Bool, lf: Bool) {
                let rest = text.replacingOccurrences(of: "\r\n", with: "")
                return (rest.contains("\r"), rest.contains("\n"))
            }
            guard start.text.contains(where: \.isNewline), strayBreaks(start.text) != strayBreaks(result.text),
                  strayBreaks(result.text) != (false, false)
            else {
                return nil
            }
            return "mixed line endings in \(result)"
        }
        XCTAssertGreaterThan(edits, 3_000)
    }

    func testListShiftsOnlyTouchIndentationAndNumbers() {
        var edits = 0
        for direction in [ListShiftDirection.indent, .outdent] {
            sweep(seed: 23, documents: 2_000) { start, assistant in
                guard case .edit(let plan) = assistant.shiftListItems(direction, selection: start.selection) else {
                    return nil
                }
                edits += 1
                if let problem = problem(with: plan, on: start) {
                    return "\(direction) \(problem)"
                }
                func skeleton(_ text: String) -> [Character] {
                    text.filter { !$0.isNumber && $0 != " " && $0 != "\t" }
                }
                let result = start.applying(plan)
                return skeleton(result.text) == skeleton(start.text) ? nil : "\(direction) gave \(result)"
            }
        }
        XCTAssertGreaterThan(edits, 1_500)
    }

    func testLinksAndTasksAreSound() {
        var edits = 0
        sweep(seed: 24, documents: 2_000) { start, assistant in
            let plans = [
                assistant.insertLink(selection: start.selection, pasteboardText: nil),
                assistant.insertLink(selection: start.selection, pasteboardText: "https://example.com"),
                assistant.toggleTask(selection: start.selection)
            ].compactMap(\.self)
            edits += plans.count
            for plan in plans {
                if let problem = problem(with: plan, on: start) {
                    return problem
                }
            }
            return nil
        }
        XCTAssertGreaterThan(edits, 3_000)
    }
}
