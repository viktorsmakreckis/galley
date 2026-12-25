import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
final class LinkDefinitionEditorTests: XCTestCase {
    /// Whether the character takes any room on the page.
    private func isShown(_ offset: Int, in editor: EditorHarness) -> Bool {
        editor.frame(at: offset).width > 1
    }

    /// What the page shows of `source`, letter by letter, as it is laid out now.
    private func shown(_ source: String, in editor: EditorHarness) -> String {
        let range = editor.range(source)
        return (range.location..<NSMaxRange(range))
            .filter { isShown($0, in: editor) }
            .map { (editor.text as NSString).substring(with: NSRange(location: $0, length: 1)) }
            .joined()
    }

    private func typeAtEnd(_ text: String, in editor: EditorHarness) {
        editor.select(NSRange(location: editor.text.utf16.count, length: 0))
        text.forEach { editor.type(String($0)) }
    }

    func testBracketsHideAndShowWithTheirDefinition() {
        let editor = openEditor("Top\n\nmatrix[i][j] and [j]\n\n> ![pic][j]\n\n")
        XCTAssertEqual(shown("matrix[i][j] and [j]", in: editor), "matrix[i][j] and [j]")

        typeAtEnd("[j]:", in: editor)
        XCTAssertEqual(shown("matrix[i][j] and [j]", in: editor), "matrix[i][j] and [j]")
        typeAtEnd(" j.md", in: editor)
        XCTAssertEqual(shown("matrix[i][j] and [j]", in: editor), "matrixi and j")
        XCTAssertEqual(shown("![pic][j]", in: editor), "pic")

        // Another label, and back.
        let label = NSMaxRange(editor.range("[j]: j.md")) - 7
        editor.select(NSRange(location: label, length: 0))
        editor.type("k")
        XCTAssertTrue(editor.text.hasSuffix("[jk]: j.md"))
        XCTAssertEqual(shown("matrix[i][j] and [j]", in: editor), "matrix[i][j] and [j]")
        editor.undo()
        XCTAssertEqual(shown("matrix[i][j] and [j]", in: editor), "matrixi and j")

        editor.select(editor.range("[j]: j.md"))
        editor.textView.deleteBackward(nil)
        editor.finishEvent()
        editor.layout()
        XCTAssertEqual(shown("matrix[i][j] and [j]", in: editor), "matrix[i][j] and [j]")
        XCTAssertEqual(shown("![pic][j]", in: editor), "![pic][j]")
        XCTAssertTrue(editor.textView.hasEmptyRenderingAttributes())
    }

    func testTheCaretShowsTheBracketsOfADefinedLinkOnly() {
        let editor = openEditor("Top\n\nSee [docs] and [todo] here\n\n[docs]: d.md\n")
        XCTAssertEqual(shown("[docs] and [todo]", in: editor), "docs and [todo]")
        editor.select(NSRange(location: editor.range("docs").location + 1, length: 0))
        XCTAssertEqual(shown("[docs] and [todo]", in: editor), "[docs] and [todo]")
        editor.select(NSRange(location: 0, length: 0))
        XCTAssertEqual(shown("[docs] and [todo]", in: editor), "docs and [todo]")
    }

    /// Lines that were on the page before keep their layout, so nobody would draw them again.
    func testALinkFarFromItsDefinitionChangesToo() {
        for lines in [600, 5_000] {
            let filler = (0..<lines).map { "Line \($0) of the log" }.joined(separator: "\n\n")
            let editor = openEditor("First a[i][far] here\n\n\(filler)\n\nLast b[i][far] here\n\n")
            XCTAssertEqual(shown("a[i][far]", in: editor), "a[i][far]")
            typeAtEnd("[far]: f.md", in: editor)
            XCTAssertEqual(shown("b[i][far]", in: editor), "bi", "\(lines) lines")
            editor.textView.scrollToBeginningOfDocument(nil)
            editor.finishEvent()
            editor.layout()
            XCTAssertEqual(shown("a[i][far]", in: editor), "ai", "\(lines) lines")

            editor.textView.scrollRangeToVisible(NSRange(location: editor.text.utf16.count, length: 0))
            editor.layout()
            editor.undo()
            editor.undo()
            while editor.textView.undoManager!.canUndo { editor.undo() }
            editor.textView.scrollToBeginningOfDocument(nil)
            editor.finishEvent()
            editor.layout()
            XCTAssertEqual(shown("a[i][far]", in: editor), "a[i][far]", "\(lines) lines, after Undo")
            editor.window.close()
        }
    }
}
