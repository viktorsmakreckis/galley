import XCTest
@testable import GalleyCore

/// A document written with its selection in place: `¦` is a caret, `‹` and `›` mark a selection.
struct MarkedText: Equatable, CustomStringConvertible {
    let text: String
    let selection: UTF16Range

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

    func applying(_ plan: MarkdownEditPlan) -> MarkedText {
        MarkedText(
            text: (text as NSString).replacingCharacters(
                in: plan.replacementRange.nsRange,
                with: plan.replacementText
            ),
            selection: plan.newSelection
        )
    }

    func assistant(lineEndings: LineEndingProfile = .lf) -> MarkdownEditAssistant {
        MarkdownEditAssistant(engine: DualGrammarEngine(text), lineEndingProfile: lineEndings)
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
