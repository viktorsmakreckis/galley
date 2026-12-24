import XCTest
@testable import GalleyCore

/// A document written with its selection in place: `¦` is a caret, `‹` and `›` mark a selection.
struct MarkedText: Equatable, CustomStringConvertible {
    let text: String
    let selection: UTF16Range
    /// What the editor remembers between two shortcuts. Not part of the document.
    private(set) var openStyles = OpenStyles()

    init(_ marked: String) {
        var text = ""
        var lower = 0
        var upper: Int?
        for character in marked {
            switch character {
            case "¦", "‹":
                lower = text.utf16.count
            case "›":
                upper = text.utf16.count
            default:
                text.append(character)
            }
        }
        self.text = text
        selection = UTF16Range(nsRange: NSRange(location: lower, length: (upper ?? lower) - lower))!
    }

    init(text: String, selection: UTF16Range) {
        self.text = text
        self.selection = selection
    }

    static func == (lhs: MarkedText, rhs: MarkedText) -> Bool {
        lhs.text == rhs.text && lhs.selection == rhs.selection
    }

    func applying(_ plan: MarkdownEditPlan) -> MarkedText {
        MarkedText(
            text: (text as NSString).replacingCharacters(
                in: plan.replacementRange.nsRange,
                with: plan.replacementText
            ),
            selection: plan.newSelection
        )
    }

    /// Replaces the selection, as typing and pasting do.
    func typing(_ typed: String) -> MarkedText {
        replacing(selection, with: typed)
    }

    /// Puts `replacement` where `range` was and the caret after it, as an edit in the editor does. Without
    /// `movesCaret`, the selection keeps its offsets until the test moves it.
    func replacing(_ range: UTF16Range, with replacement: String, movesCaret: Bool = true) -> MarkedText {
        let caret = NSRange(location: range.lowerBound.rawValue + replacement.utf16.count, length: 0)
        var result = MarkedText(
            text: (text as NSString).replacingCharacters(in: range.nsRange, with: replacement),
            selection: movesCaret ? UTF16Range(nsRange: caret)! : selection
        )
        result.openStyles = openStyles
        result.openStyles.textChanged(in: range, to: replacement)
        if movesCaret {
            result.openStyles.selectionChanged(to: result.selection)
        }
        return result
    }

    func selecting(_ location: Int, length: Int = 0) -> MarkedText {
        var result = MarkedText(text: text, selection: UTF16Range(nsRange: NSRange(location: location, length: length))!)
        result.openStyles = openStyles
        result.openStyles.selectionChanged(to: result.selection)
        return result
    }

    /// `nil` when the shortcut does nothing.
    func pressing(_ style: MarkdownInlineStyle) -> MarkedText? {
        assistant().toggle(style, selection: selection, openStyles: openStyles).map { toggle in
            var result = applying(toggle.plan)
            result.openStyles = toggle.openStyles
            return result
        }
    }

    func assistant() -> MarkdownEditAssistant {
        MarkdownEditAssistant(engine: DualGrammarEngine(text))
    }

    var description: String {
        let marked = NSMutableString(string: text)
        if selection.isEmpty {
            marked.insert("¦", at: selection.lowerBound.rawValue)
        } else {
            marked.insert("›", at: selection.upperBound.rawValue)
            marked.insert("‹", at: selection.lowerBound.rawValue)
        }
        return (marked as String).debugDescription
    }
}

func assertEdit(
    _ input: String,
    _ expected: String,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ edit: (MarkdownEditAssistant, UTF16Range) -> MarkdownEditPlan?
) {
    let start = MarkedText(input)
    guard let plan = edit(start.assistant(), start.selection) else {
        XCTFail("No plan for \(start)", file: file, line: line)
        return
    }
    XCTAssertEqual(start.applying(plan), MarkedText(expected), "from \(start)", file: file, line: line)
}

func assertNoEdit(
    _ input: String,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ edit: (MarkdownEditAssistant, UTF16Range) -> MarkdownEditPlan?
) {
    let start = MarkedText(input)
    if let plan = edit(start.assistant(), start.selection) {
        XCTFail("Expected no plan for \(start), got \(start.applying(plan))", file: file, line: line)
    }
}

/// What cmark-gfm, through Foundation, makes of one line of Markdown: the text without its markers, and the
/// styles of each UTF-16 unit. Galley does not use it, so it can judge what Galley does.
struct RenderedMarkdown: Equatable {
    var units: [UInt16] = []
    var styles: [Set<MarkdownInlineStyle>] = []

    init() {}

    var withoutBlanks: RenderedMarkdown {
        var result = RenderedMarkdown()
        for (unit, style) in zip(units, styles) where !unit.isBlank && !unit.isLineBreak {
            result.units.append(unit)
            result.styles.append(style)
        }
        return result
    }

    /// What the editor makes of `text`.
    init(spans: [InlineSpan], of text: String) {
        let styled: [(InlineSpan.Kind, MarkdownInlineStyle)] = [
            (.strong, .bold), (.emphasis, .italic), (.strikethrough, .strikethrough), (.code, .inlineCode)
        ]
        let marks = spans.filter { $0.kind != .atom }.flatMap { [$0.opening, $0.closing] }
        for (offset, unit) in text.utf16.enumerated() where !marks.contains(where: { $0.contains(offset) }) {
            units.append(unit)
            styles.append(Set(spans.filter { $0.content.contains(offset) }.flatMap { span in
                styled.filter { $0.0 == span.kind }.map(\.1)
            }))
        }
    }

    init(_ markdown: String) throws {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let text = try AttributedString(markdown: markdown, options: options)
        let intents: [(InlinePresentationIntent, MarkdownInlineStyle)] = [
            (.stronglyEmphasized, .bold), (.emphasized, .italic), (.strikethrough, .strikethrough), (.code, .inlineCode)
        ]
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let style = Set(intents.filter { intent.contains($0.0) }.map(\.1))
            for unit in String(text[run.range].characters).utf16 {
                units.append(unit)
                styles.append(style)
            }
        }
    }
}
