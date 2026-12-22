import XCTest
@testable import GalleyCore

/// Code and HTML blocks inside quotes and list items, and the lines right below them.
final class LiteralBlockEditingTests: XCTestCase {
    private typealias Container = (name: String, head: String, prefix: String)
    private static let containers: [Container] = [
        ("top", "", ""), ("quote", "", "> "), ("item", "- a\n", "  "), ("numbered item", "1. a\n", "   "),
        ("quoted item", "> - a\n", ">   "), ("deep item", "- a\n  - b\n", "    "), ("quote in an item", "- > a\n", "  > ")
    ]

    private static let blocks: [(name: String, lines: [String])] = [
        ("fence", ["```", "code", "```"]), ("tilde fence", ["~~~", "code", "~~~"]), ("empty fence", ["```", "```"]),
        ("fence, blank", ["```", "code", "```", ""]), ("indented", ["", "    code"]), ("indented, blank", ["", "    code", ""]),
        ("comment", ["<!-- x -->"]), ("comment, blank", ["<!-- x -->", ""])
    ]

    func testAnItemRightBelowABlockIsAnItem() {
        for container in Self.containers {
            for block in Self.blocks {
                // Elsewhere one more space would make the item a child of the item above.
                for indent in container.name == "top" || container.name == "quote" ? ["", " "] : [""] {
                    let above = container.head + block.lines.map { container.prefix + $0 + "\n" }.joined()
                    let line = above + container.prefix + indent
                    let name = "\(block.name) in \(container.name)"
                    func check(
                        _ start: String,
                        _ expected: String,
                        _ edit: (MarkdownEditAssistant, UTF16Range) -> MarkdownEditPlan?
                    ) {
                        let start = MarkedText(line + start)
                        XCTAssertEqual(edit(start.assistant(), start.selection).map(start.applying), MarkedText(line + expected), name)
                    }
                    check("- [ ] task¦\nlast\n", "- [x] task¦\nlast\n") { $0.toggleTask(selection: $1) }
                    check("- [x] ta¦sk", "- [ ] ta¦sk") { $0.toggleTask(selection: $1) }
                    check("- task¦\nlast\n", "- task\n\(container.prefix)\(indent)- ¦\nlast\n") { $0.insertNewline(selection: $1) }
                    check("- one\n\(container.prefix)\(indent)- two¦\n", "- one\n\(container.prefix)\(indent)  - two¦\n") {
                        guard case .edit(let plan) = $0.shiftListItems(.indent, selection: $1) else {
                            return nil
                        }
                        return plan
                    }
                }
            }
        }
    }

    func testABlockBelowItemTextIsNotThatText() {
        for block in ["# Heading¦", "```¦\n  ```", "| a¦ |\n  |---|", "---¦"] {
            assertNoEdit("- [ ] a\n  \(block)\n") { $0.toggleTask(selection: $1) }
        }
    }

    /// `c` marks the lines that are code, HTML or frontmatter.
    func testWhichLinesAreLiteral() {
        let documents: [(text: String, expected: String)] = [
            ("```\n- a\n\n1. b\n> c\n```\n- d\n", "cccccc--"),
            ("> ```\n> - a\n> \n>\n> > b\n> ```\n> - c\n", "cccccc--"),
            ("- a\n  ```\n  - b\n\n  - \n  ```\n  - c\n", "-ccccc--"),
            ("    - a\n\n    1. b\n\n\n- c\n", "ccc----"),
            (">     - a\n> \n>     b\n> \n>\n> - c\n", "ccc----"),
            ("- a\n\n      - b\n\n      > c\n\n  - d\n", "--ccc---"),
            ("    >\n    >\n- c", "cc-"),
            ("<!-- a\n\n- b\n-->\n- c\n", "cccc--"),
            ("> <!-- a\n> - b -->\n> - c\n", "cc--"),
            ("---\n- a: 1\n---\n- b\n", "ccc--"),
            ("```\n- a", "cc"), ("```\n- a\n", "ccc"), ("```\n- ", "cc"), ("```\n\n", "ccc"),
            ("> ```\n> - a", "cc"), ("> ```\n> - ", "cc"), ("> ```\n> ", "cc"), ("- a\n  ```\n  - ", "-cc"),
            ("> ```\n> a\n- b\n", "cc--"), ("- a\n  ```\n  b\n- c\n", "-cc--"), ("> - ```\n>   a\n> \n> - b\n", "ccc--"),
            ("```\na\n```", "ccc"), ("> ```\n> a\n> ```", "ccc"), ("    a", "c"), ("    a\n", "c-"), ("    a\n    ", "c-"),
            ("> ```\n> a\n> ```\n> ", "ccc-"), ("- a\n  ```\n  ```\n  ", "-cc-"), ("> <!-- a -->\n> ", "c-"), ("```\n```\n", "cc-")
        ]
        for (text, expected) in documents {
            for ending in ["\n", "\r\n"] {
                XCTAssertEqual(literalLines(of: text.replacingOccurrences(of: "\n", with: ending)), expected, text.debugDescription)
            }
        }
    }

    private func literalLines(of text: String) -> String {
        let source = MarkdownSource(engine: DualGrammarEngine(text))
        var line = source.line(at: 0)
        var result = ""
        while true {
            result += source.literalBlockQuoteDepth(on: line) == nil ? "-" : "c"
            guard let next = source.line(after: line) else {
                return result
            }
            line = next
        }
    }

    func testGeneratedBlocksKeepTheirLines() {
        var random = SplitMix64(seed: 31)
        var codeLines = 0
        for _ in 0..<2_000 {
            let document = GeneratedBlocks(using: &random)
            codeLines += document.isLiteral.count { $0 }
            let expected = document.isLiteral.map { $0 ? "c" : "-" }.joined()
            XCTAssertEqual(literalLines(of: document.text), expected, document.text.debugDescription)
        }
        XCTAssertGreaterThan(codeLines, 5_000)
    }

    func testTogglingADrawnCheckboxFlipsOnlyThatCharacter() {
        var random = SplitMix64(seed: 32)
        var checkboxes = 0
        for _ in 0..<2_000 {
            let text = GeneratedBlocks(using: &random).text
            let engine = DualGrammarEngine(text)
            let assistant = MarkdownEditAssistant(engine: engine)
            for checkbox in ConcealmentPlan.build(engine: engine, selection: nil, chromeMode: .technicalIDE).taskCheckboxes {
                checkboxes += 1
                let mark = NSRange(location: checkbox.bracketRange.lowerBound.rawValue + 1, length: 1)
                let expected = (text as NSString).replacingCharacters(in: mark, with: checkbox.isChecked ? " " : "x")
                let lineEnd = (text as NSString).lineRange(for: mark)
                for caret in [checkbox.bracketRange.lowerBound.rawValue, NSMaxRange(lineEnd) - 1] {
                    let start = MarkedText(text: text, selection: UTF16Range(nsRange: NSRange(location: caret, length: 0))!)
                    let plan = assistant.toggleTask(selection: start.selection)
                    XCTAssertEqual(plan.map(start.applying)?.text, expected, "\(start)")
                }
            }
        }
        XCTAssertGreaterThan(checkboxes, 2_000)
    }
}

/// A document in nested quotes and list items that knows which of its lines are literal.
private struct GeneratedBlocks {
    private(set) var text = ""
    private(set) var isLiteral: [Bool] = []

    private static let code = ["code", "- [ ] a", "- ", "1. b", "> c", "  - d", "# e", "", "", "---", "* * *", "**f**"]

    init(using random: inout SplitMix64) {
        var first = ""
        var prefix = ""
        for _ in 0..<Int.random(in: 0...3, using: &random) {
            let (marker, rest) = [("> ", "> "), ("- ", "  "), ("1. ", "   "), ("* ", "  ")].randomElement(using: &random)!
            first += marker
            prefix += rest
        }
        var lines: [(text: String, isLiteral: Bool)] = [("start", false), ("", false)]
        for _ in 0..<Int.random(in: 1...4, using: &random) {
            switch Int.random(in: 0..<4, using: &random) {
            case 0:
                let fence = ["```", "~~~~"].randomElement(using: &random)!
                lines.append((fence, true))
                for _ in 0..<Int.random(in: 0...4, using: &random) {
                    lines.append((Self.code.randomElement(using: &random)!, true))
                }
                lines.append((fence, true))
            case 1:
                // Text first, or the code would belong to an item above.
                lines += [("", false), ("text", false), ("", false), ("    code", true)]
                for _ in 0..<Int.random(in: 0...3, using: &random) {
                    let line = Self.code.randomElement(using: &random)!
                    lines += line.isEmpty ? [("", true), ("    more", true)] : [("    " + line, true)]
                }
            case 2:
                lines.append(("<!-- - [ ] comment -->", true))
            default:
                lines += [("", false), ("text", false), ("", false)]
            }
            for _ in 0..<Int.random(in: 0...2, using: &random) {
                lines.append((["- [ ] task", "- [x] done", "- item", ""].randomElement(using: &random)!, false))
            }
            if Bool.random(using: &random) {
                lines.append(("", false))
            }
        }
        if Int.random(in: 0..<4, using: &random) == 0 {
            lines += [("", false), ("```", true), (Self.code.randomElement(using: &random)!, true)]
        }
        let ending = ["\n", "\r\n"].randomElement(using: &random)!
        let isTight = Bool.random(using: &random)
        text = lines.enumerated().map { index, line in
            let start = index == 0 ? first : prefix
            return line.text.isEmpty && isTight ? String(start.reversed().drop { $0 == " " }.reversed()) : start + line.text
        }.joined(separator: ending)
        isLiteral = lines.map(\.isLiteral)
    }
}
