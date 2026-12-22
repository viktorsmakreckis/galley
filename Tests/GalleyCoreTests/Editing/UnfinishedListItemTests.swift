import XCTest
@testable import GalleyCore

final class UnfinishedListItemTests: XCTestCase {
    private struct Layout: Equatable {
        var items: [String]
        var headings: Int
        var above: [String]
    }

    private func layout(_ text: String, caret: Int?) -> Layout {
        let selection = caret.map { UTF16Range(emptyAt: UTF16CodeUnitOffset(exact: $0)!) }
        let plan = ConcealmentPlan.build(
            engine: DualGrammarEngine(text),
            selection: selection,
            chromeMode: .technicalIDE
        )
        let lineStart = (text as NSString).lineRange(for: NSRange(location: caret ?? 0, length: 0)).location
        return Layout(
            items: plan.listItems.map { "\($0.line.rawValue) \($0.depth) \($0.markerKind)" },
            headings: plan.semanticSpans.count {
                if case .heading = $0.kind { true } else { false }
            },
            above: plan.concealedSpans.filter { $0.range.upperBound.rawValue <= lineStart }.map { "\($0)" }
                + plan.semanticSpans.filter { $0.range.upperBound.rawValue <= lineStart }.map { "\($0)" }
        )
    }

    /// Pressing Enter, then Tab, must not lay the document out one way before the first letter and another after it.
    func testAnEmptyItemIsLaidOutLikeTheItemItBecomes() {
        let starts = [
            "", "text\n", "text\n\n", "# Title\n\n", "- a\n", "- a\n  ", "- a\n\t", "- a\n  - b\n", "- a\n  - b\n  ",
            "- a\n  - b\n    ", "- a\n  - b\n    - c\n    ", "- a\n\n  ", "- a\n  more\n  ", "1. a\n", "1. a\n   ",
            "- [ ] a\n  ", "> ", "> - a\n> ", "> - a\n>   ", "> > - a\n> >   ", "- a\n      ", "text\n     ", "* a\n  ",
            "- a\n- b\n- c\n  ", "- a\n  - b\n- c\n  ", "- a\n\ntext\n\n  ", "```\n", "```\nx\n```\n", "---\nkey: v\n"
        ]
        for start in starts {
            for marker in ["- ", "* ", "+ ", "1. ", "2. ", "1) ", "- [ ] "] {
                for end in ["", "\n", "\n\nnext\n", "\n- next\n"] {
                    let text = start + marker
                    let caret = text.utf16.count
                    XCTAssertEqual(
                        layout(text + end, caret: caret),
                        layout(text + "x" + end, caret: caret + 1),
                        (text + "¦" + end).debugDescription
                    )
                }
            }
        }
    }

    func testTheHeadingComesBackWhenTheCaretLeaves() {
        XCTAssertEqual(layout("- a\n  - \n", caret: 8).headings, 0)
        XCTAssertEqual(layout("- a\n  - \n", caret: 3).headings, 1)
        XCTAssertEqual(layout("- a\n  - \n", caret: nil).headings, 1)
        XCTAssertEqual(layout("Title\n---\n", caret: 9).headings, 1)
    }
}
