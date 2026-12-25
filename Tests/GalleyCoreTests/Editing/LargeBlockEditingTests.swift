import XCTest
@testable import GalleyCore

/// A command that looks at every line of a code block must not look through the whole block each time.
final class LargeBlockEditingTests: XCTestCase {
    private typealias Command = (MarkdownEditAssistant, UTF16Range) -> Void

    func testTimeGrowsWithTheLengthOfTheBlock() throws {
        let blocks: [(name: String, document: (Int) -> String)] = [
            ("indented code", { "- a\n- b\n\n" + Self.lines($0, indent: "      ") }),
            ("HTML", { "- a\n- b\n\n  <div>\n" + Self.lines($0, indent: "  ") + "  </div>\n" }),
            ("fence", { "- a\n- b\n\n  ```\n" + Self.lines($0, indent: "  ") + "  ```\n" }),
            ("fence without an end", { "- a\n- b\n\n  ```\n" + Self.lines($0, indent: "  ") }),
            ("fence in a quote", { "> - a\n> - b\n>\n>   ```\n" + Self.lines($0, indent: ">   ") + ">   ```\n" })
        ]
        for (name, document) in blocks {
            let tab: Command = { _ = $0.shiftListItems(.indent, selection: $1) }
            try assertGrowsWithLength("Tab above \(name)", { (document($0), 6..<6) }, tab)
            try assertGrowsWithLength("Tab in \(name)", { (document($0), 0..<document($0).utf16.count) }, tab)
            try assertGrowsWithLength("Command-L in \(name)", { (document($0), 0..<document($0).utf16.count) }) {
                _ = $0.toggleTask(selection: $1)
            }
        }
        let blankLines = { "a\n\n    b\n" + String(repeating: "      \n", count: $0) + "    c\n" }
        try assertGrowsWithLength("Command-L on a blank line in code", { (blankLines($0), 9..<9) }) {
            _ = $0.toggleTask(selection: $1)
        }
    }

    /// These lines look like items and are text, because they are too far to the right or start with another number
    /// than 1. Asking for each of them what is above it took about 30 times as long.
    func testReturnAboveLongWrappedTextDoesNotReadItAgainForEachLine() throws {
        for (name, start) in [("bullets", "      - "), ("numbers", "  31. "), ("one-digit numbers", "  3. "), ("words", "  ")] {
            for marker in ["- ", "1. "] {
                let document = { "\(marker)text\n" + String(repeating: " \(start)w\n", count: $0) }
                let end = marker.count + 4
                try assertGrowsWithLength("Return above \(name)", limit: 16, { (document($0), end..<end) }) {
                    _ = $0.insertNewline(selection: $1)
                }
            }
        }
    }

    /// Return can change the number below, but nothing in between. Asking what each line in there is took up to 25 times
    /// as long as reading all of them. Now it takes twice as long, or 10 times with the older Swift on CI.
    func testReturnNextToLongTextOrCodeSkipsIt() throws {
        let blocks = [
            ("fence", "\n   ```\n" + Self.lines(2_000, indent: "   ") + "   ```\n"),
            ("indented code", "\n" + Self.lines(2_000, indent: "       ")),
            ("text", String(repeating: "   text\n", count: 2_000))
        ]
        for (name, block) in blocks {
            let text = "1. a\n\(block)2. b"
            let engine = DualGrammarEngine(text)
            func fastest(_ command: (MarkdownEditAssistant) -> Void) -> Duration {
                (0..<5).map { _ in ContinuousClock().measure { command(MarkdownEditAssistant(engine: engine)) } }.min()!
            }
            let reading = fastest { _ = $0.source.lines(in: 0..<text.utf16.count) }
            for caret in [4, text.utf16.count] {
                let selection = try XCTUnwrap(UTF16Range(nsRange: NSRange(location: caret, length: 0)))
                let newline = fastest { _ = $0.insertNewline(selection: selection) }
                XCTAssertLessThan(newline, reading * 16, "Return at \(caret), \(name)")
            }
        }
    }

    /// Eight times the lines take 10 to 16 times as long. Going through the whole block for each line took
    /// about 60 times as long. Both are ratios, so a limit in between holds on a slow machine too.
    private func assertGrowsWithLength(
        _ name: String,
        limit: Double = 30,
        _ document: (Int) -> (text: String, selection: Range<Int>),
        file: StaticString = #filePath,
        line: UInt = #line,
        _ command: @escaping Command
    ) throws {
        func fastest(ofLines count: Int) throws -> () -> Duration {
            let (text, selection) = document(count)
            let engine = DualGrammarEngine(text)
            let range = try XCTUnwrap(UTF16Range(nsRange: NSRange(location: selection.lowerBound, length: selection.count)))
            // Each key press has a new assistant.
            return { ContinuousClock().measure { command(MarkdownEditAssistant(engine: engine), range) } }
        }
        let (short, long) = (try fastest(ofLines: 100), try fastest(ofLines: 800))
        let runs = (0..<5).map { _ in (short: short(), long: long()) }
        let growth = runs.map(\.long).min()! / runs.map(\.short).min()!
        XCTAssertLessThan(growth, limit, "\(name) for 8 times the lines", file: file, line: line)
    }

    private static func lines(_ count: Int, indent: String) -> String {
        (0..<count).map { "\(indent)- name: \($0)\n" }.joined()
    }
}
