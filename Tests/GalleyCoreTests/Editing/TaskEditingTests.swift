import XCTest
@testable import GalleyCore

final class TaskEditingTests: XCTestCase {
    private func assertToggle(_ input: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        assertEdit(input, expected, file: file, line: line) { $0.toggleTask(selection: $1) }
    }

    private func assertNoToggle(_ input: String, file: StaticString = #filePath, line: UInt = #line) {
        assertNoEdit(input, file: file, line: line) { $0.toggleTask(selection: $1) }
    }

    func testTogglesACheckbox() throws {
        assertToggle("- [ ] a¦", "- [x] a¦")
        assertToggle("- [x] a¦", "- [ ] a¦")
        assertToggle("- [X] ¦a", "- [ ] ¦a")
        assertToggle("- [¦ ] a", "- [¦x] a")
        assertToggle("> 1. [ ] a¦", "> 1. [x] a¦")
        assertToggle("  - [ ]¦", "  - [x]¦")

        let start = MarkedText("intro\r\n- [ ] a¦\r\n")
        let plan = try XCTUnwrap(start.assistant().toggleTask(selection: start.selection))
        XCTAssertEqual(plan.replacementText, "x")
        XCTAssertEqual(plan.replacementRange.length, 1)
    }

    func testListItemsBecomeTasks() {
        assertToggle("- a¦", "- [ ] a¦")
        assertToggle("- ¦", "- [ ] ¦")
        assertToggle("¦- a", "¦- [ ] a")
        assertToggle("1. a¦", "1. [ ] a¦")
        assertToggle("2) ‹a›", "2) [ ] ‹a›")
        assertToggle("- [link](u)¦", "- [ ] [link](u)¦")
    }

    func testSelectionEndsUpUniform() {
        assertToggle("‹- a\n- [x] b\n1. c›", "‹- [ ] a\n- [x] b\n1. [ ] c›")
        assertToggle("‹- [ ] a\n- [x] b›", "‹- [x] a\n- [x] b›")
        assertToggle("‹- [x] a\n  - [X] b›", "‹- [ ] a\n  - [ ] b›")
        assertToggle("‹Intro\n\n- [ ] a\n  wrapped›", "‹Intro\n\n- [x] a\n  wrapped›")
        assertToggle("‹- [ ] a\n›- [ ] b", "‹- [x] a\n›- [ ] b")
    }

    func testPlainLinesBecomeTasks() {
        assertToggle("Buy milk¦", "- [ ] Buy milk¦")
        assertToggle("¦", "- [ ] ¦")
        assertToggle("a\n\n¦\n\nb", "a\n\n- [ ] ¦\n\nb")
        assertToggle("‹Buy milk\n\nCall home›", "- [ ] ‹Buy milk\n\n- [ ] Call home›")
        assertToggle("> note¦", "> - [ ] note¦")
        assertToggle("```\ncode\n```\n¦", "```\ncode\n```\n- [ ] ¦")
    }

    func testWrappedTextTogglesItsItem() {
        assertToggle("- [ ] a\n  wrapped¦\n", "- [x] a\n  wrapped¦\n")
        assertToggle("- a\n\n  second paragraph¦\n", "- [ ] a\n\n  second paragraph¦\n")
    }

    func testOtherBlocksAreLeftAlone() {
        assertNoToggle("# Heading¦")
        assertNoToggle("Heading¦\n===\n")
        assertNoToggle("text\n\n---¦\n\ntext")
        assertNoToggle("```\n- [ ] code¦\n```")
        assertNoToggle("```\n¦")
        assertNoToggle("---\na: b¦\n---\n")
        assertNoToggle("| a¦ | b |\n|---|---|\n| c | d |\n")
        assertNoToggle("<div>\ntext¦\n</div>\n")
        assertNoToggle("‹\n\n›")
    }
}
