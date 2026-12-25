import XCTest
@testable import GalleyCore

final class TypingUndoCoalescerTests: XCTestCase {
    private typealias Edit = TypingUndoCoalescer.Edit

    private let start = ContinuousClock.now

    /// Which of the edits start a new step. Each comes with the milliseconds since the one before.
    private func steps(_ edits: [(Int, Edit)]) -> [Bool] {
        var coalescer = TypingUndoCoalescer()
        var time = start
        return edits.map { wait, edit in
            time = time.advanced(by: .milliseconds(wait))
            return coalescer.startsNewStep(edit, at: time)
        }
    }

    private func startsStep(_ text: String, after before: String) -> Bool {
        steps([(0, .insertion("x", after: "")), (10, .insertion(text, after: before))])[1]
    }

    func testAPauseOfASecondStartsAStep() {
        let letter = Edit.insertion("a", after: "bc")
        XCTAssertEqual(steps([(0, letter), (999, letter), (999, letter), (1_000, letter)]), [true, false, false, true])
        XCTAssertEqual(steps([(0, .deletion), (999, .deletion), (1_000, .deletion)]), [true, false, true])
    }

    func testTypingAndDeletingAreStepsOfTheirOwn() {
        let letter = Edit.insertion("a", after: "bc")
        XCTAssertEqual(
            steps([(0, letter), (1, .deletion), (1, .deletion), (1, letter), (1, letter)]),
            [true, true, false, true, false]
        )
    }

    func testALetterAfterTheEndOfASentenceStartsAStep() {
        for end in [". ", "! ", "? "] {
            XCTAssertTrue(startsStep("A", after: end), end)
        }
        for letter in ["a", "é", "Ж", "中", "あ", "א", "한"] {
            XCTAssertTrue(startsStep(letter, after: ". "), letter)
        }
        for other in ["1", " ", "🎉", "👩‍👩‍👧", "*", "\"", "-"] {
            XCTAssertFalse(startsStep(other, after: ". "), other)
        }
        for before in ["", " ", ".", "a ", ", ", ": ", " .", "..", ".\t", ".\n"] {
            XCTAssertFalse(startsStep("A", after: before), before)
        }
    }

    func testReturnIsAStepOfItsOwn() {
        let letter = Edit.insertion("a", after: "bc")
        XCTAssertEqual(
            steps([(0, letter), (1, .lineBreak), (1, .lineBreak), (1, letter), (1, letter)]),
            [true, true, true, true, false]
        )
        XCTAssertEqual(steps([(0, .lineBreak), (1, .deletion)]), [true, true])
    }

    /// The rule needs the Return key. A line break that arrives as text says nothing about the edit.
    func testALineBreakInsideInsertedTextIsNoStep() {
        XCTAssertEqual(
            steps([(0, .insertion("a\n", after: "")), (1, .insertion("b", after: "a\n"))]),
            [true, false]
        )
    }

    func testACompositionIsNeverSplit() {
        let letter = Edit.insertion("a", after: "bc")
        let begin = Edit.compositionStart(after: "bc")
        XCTAssertEqual(
            steps([(0, letter), (1, begin), (5_000, .composition), (5_000, .composition), (999, letter)]),
            [true, false, false, false, false]
        )
        XCTAssertEqual(steps([(0, letter), (1_000, begin), (1, .composition)]), [true, true, false])
        XCTAssertEqual(steps([(0, letter), (1, .compositionStart(after: "? "))]), [true, true])
        XCTAssertEqual(steps([(0, .deletion), (1, begin)]), [true, true])
    }

    func testNewTextForWhatWasJustTypedStaysInTheStep() {
        XCTAssertEqual(steps([(0, .insertion("e", after: "")), (3_000, .replacement)]), [true, false])
        XCTAssertEqual(steps([(0, .deletion), (1, .replacement)]), [true, true])
        XCTAssertEqual(steps([(0, .replacement)]), [true])
    }

    func testEverythingElseEndsTheStep() {
        var coalescer = TypingUndoCoalescer()
        XCTAssertTrue(coalescer.startsNewStep(.insertion("a", after: ""), at: start))
        coalescer.endStep()
        XCTAssertTrue(coalescer.startsNewStep(.insertion("b", after: "a"), at: start))
        XCTAssertFalse(coalescer.startsNewStep(.insertion("c", after: "ab"), at: start))
    }
}
