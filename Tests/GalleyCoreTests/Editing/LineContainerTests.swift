import XCTest
@testable import GalleyCore

final class LineContainerTests: XCTestCase {
    /// What a new line at the caret needs in front of it. `nil` where nothing holds the caret.
    func testThePrefixThatKeepsANewLineInside() {
        let cases: [(text: String, prefix: String?)] = [
            // Items and what is in them.
            ("- a¦", "  "), ("12. a¦", "    "), ("-\ta¦", " \t"), ("- [x] a¦", "  "), ("- a\n  - b¦", "    "), ("- - a¦", "    "),
            ("- a\n  wrapped¦", "  "), ("- a\nlazy¦", "  "), ("- a\n\n  later¦", "  "), ("- a\n\n    - b\n\n      c¦", "      "),
            // Quotes.
            ("> a¦", "> "), (">a¦", ">"), ("> > a¦", "> > "), ("> - a¦", ">   "), ("- > a¦", "  > "),
            // Code, HTML and frontmatter, without the indentation of the code itself.
            ("```\n  a¦\n```", ""), ("- a\n  ```\n    b¦\n  ```", "  "), ("- ```\n  b¦\n  ```", "  "), ("> ```\n> b¦\n> ```", "> "),
            ("- a\n\n      code¦", "      "), ("a\n\n    code¦", "    "), ("- a\n  <div>¦\n  </div>", "  "), ("---\n  a: 1¦\n---\n", ""),
            ("- a\n¦  ```\n  b\n  ```", "  "), ("> - a\n>   ```\n> ¦  b\n>   ```", ">   "), ("> a\n>\n>  ¦   b", ">     "),
            // The blanks around a marker, and blank lines.
            ("-  ¦ a", "    "), (">¦ a", "> "), ("> ¦- a", "> "), ("- a\n ¦ - b", "  "), ("- ¦- a", "  "), ("- ¦", "  "),
            ("- a\n  ¦", "  "), ("- a\n\n    ¦", "  "), ("> - a\n>   ¦", ">   "), ("> a\n> ¦", "> "),
            // A number that is text, and one below an item that has none yet.
            ("1. a\n   3. b¦", "   "), ("a\n3. b¦", nil), ("1. a\n   3. b\n   4. c¦", "   "), ("> a\n> 3. b¦", "> "),
            ("1. a\n   1. \n   2. b¦", "      "),
            // At or before the outermost marker.
            ("¦- a", nil), ("-¦ a", nil), ("¦> a", nil), ("¦- ```\n  b\n  ```", nil),
            // Nothing holds these.
            ("a¦", nil), ("# a¦", nil), ("¦", nil), ("- a\n\nb¦", nil), ("- a\n¦", nil), ("- a\n ¦ ", nil), ("| a¦ |\n|---|", nil)
        ]
        for (text, prefix) in cases {
            for ending in ["\n", "\r\n"] {
                let start = MarkedText(text.replacingOccurrences(of: "\n", with: ending))
                let assistant = start.assistant()
                let line = assistant.source.line(at: start.selection.lowerBound.rawValue)
                let container = assistant.container(on: line, at: start.selection.lowerBound.rawValue - line.start)
                XCTAssertEqual(container.map { String(decoding: $0.prefix, as: UTF16.self) }, prefix, "\(start)")
            }
        }
    }
}
