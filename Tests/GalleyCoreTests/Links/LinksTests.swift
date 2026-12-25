import Foundation
import XCTest
@testable import GalleyCore

final class LinksTests: XCTestCase {
    private struct Document {
        let text: String
        let engine: DualGrammarEngine
        var references: LinkReferenceDefinitionIndex

        init(_ text: String) {
            self.text = text
            engine = DualGrammarEngine(text)
            references = LinkReferenceDefinitionIndex(engine: engine)
        }

        func link(at offset: Int) -> ResolvedLink? {
            UTF16CodeUnitOffset(exact: offset).flatMap {
                LinkTargetResolver.link(at: $0, in: engine, references: references)
            }
        }
    }

    private func range(of needle: String, in text: String, file: StaticString = #filePath, line: UInt = #line) -> NSRange {
        let range = (text as NSString).range(of: needle)
        XCTAssertNotEqual(range.location, NSNotFound, "'\(needle)' is not in the text", file: file, line: line)
        return range
    }

    private func assertLink(
        _ source: String,
        in text: String,
        leadsTo target: ResolvedLinkTarget,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let document = Document(text)
        let range = range(of: source, in: text, file: file, line: line)
        for offset in [range.location, range.location + range.length / 2, NSMaxRange(range) - 1] {
            let link = document.link(at: offset)
            XCTAssertEqual(link?.target, target, "offset \(offset) in \(source)", file: file, line: line)
            XCTAssertEqual(link?.range.nsRange, range, "offset \(offset) in \(source)", file: file, line: line)
        }
        for offset in [range.location - 1, NSMaxRange(range)] {
            XCTAssertNotEqual(document.link(at: offset)?.range.nsRange, range, "offset \(offset)", file: file, line: line)
        }
    }

    private func web(_ string: String) -> ResolvedLinkTarget {
        .externalURL(URL(string: string)!)
    }

    func testDestinationsResolveToURLsAnchorsAndFiles() {
        let cases: [(String, ResolvedLinkTarget?)] = [
            ("https://example.com/a?b=c#d", web("https://example.com/a?b=c#d")),
            ("HTTP://EXAMPLE.COM", web("HTTP://EXAMPLE.COM")),
            ("mailto:someone@example.com", web("mailto:someone@example.com")),
            ("x-custom+app.v2:open", web("x-custom+app.v2:open")),
            ("//example.com/path", web("https://example.com/path")),
            ("https://example.com/ünïcode path", web("https://example.com/%C3%BCn%C3%AFcode%20path")),
            ("#setup", .documentAnchor(slug: "setup")),
            ("#", .documentAnchor(slug: "")),
            ("#caf%C3%A9", .documentAnchor(slug: "café")),
            ("docs/target.md", .relativeFile(path: "docs/target.md", anchor: nil)),
            ("docs/target.md#section-2", .relativeFile(path: "docs/target.md", anchor: "section-2")),
            ("docs/target.md#", .relativeFile(path: "docs/target.md", anchor: nil)),
            ("../up/one.md", .relativeFile(path: "../up/one.md", anchor: nil)),
            ("./here.md#a#b", .relativeFile(path: "./here.md", anchor: "a#b")),
            ("my%20notes.md", .relativeFile(path: "my notes.md", anchor: nil)),
            ("my notes.md", .relativeFile(path: "my notes.md", anchor: nil)),
            ("a%23b.md#c%20d", .relativeFile(path: "a#b.md", anchor: "c d")),
            ("100%.md", .relativeFile(path: "100%.md", anchor: nil)),
            ("/from/root.md", .relativeFile(path: "/from/root.md", anchor: nil)),
            ("dir/a:b.md", .relativeFile(path: "dir/a:b.md", anchor: nil)),
            ("C:\\notes.md", .relativeFile(path: "C:\\notes.md", anchor: nil)),
            ("", nil),
            ("   ", nil),
            ("a%00b.md", nil)
        ]
        for (destination, expected) in cases {
            XCTAssertEqual(LinkTargetResolver.target(forDestination: destination), expected, "'\(destination)'")
        }
    }

    func testInlineLinks() {
        assertLink("[a](b.md)", in: "See [a](b.md).", leadsTo: .relativeFile(path: "b.md", anchor: nil))
        assertLink("[a](<b c.md>)", in: "See [a](<b c.md>).", leadsTo: .relativeFile(path: "b c.md", anchor: nil))
        assertLink("[a](b.md \"Title\")", in: "See [a](b.md \"Title\").", leadsTo: .relativeFile(path: "b.md", anchor: nil))
        assertLink("[a](b.md 'it\\'s')", in: "See [a](b.md 'it\\'s').", leadsTo: .relativeFile(path: "b.md", anchor: nil))
        assertLink("[a](b\\_c.md)", in: "See [a](b\\_c.md).", leadsTo: .relativeFile(path: "b_c.md", anchor: nil))
        assertLink("[a](/x?p=1&amp;q=2)", in: "See [a](/x?p=1&amp;q=2).", leadsTo: .relativeFile(path: "/x?p=1&q=2", anchor: nil))
        assertLink("[**b** `c`](d.md)", in: "See [**b** `c`](d.md).", leadsTo: .relativeFile(path: "d.md", anchor: nil))
        assertLink("[a](b_(c).md)", in: "See [a](b_(c).md).", leadsTo: .relativeFile(path: "b_(c).md", anchor: nil))
    }

    func testAutolinks() {
        assertLink("<https://example.com/a>", in: "See <https://example.com/a>.", leadsTo: web("https://example.com/a"))
        assertLink("<me@example.com>", in: "Mail <me@example.com>.", leadsTo: web("mailto:me@example.com"))
    }

    func testReferenceLinksMatchLabelsLikeCommonMark() {
        let definitions = "\n\n[Foo  Bar]: one.md \"One\"\n[foo bar]: two.md\n"
        let one = ResolvedLinkTarget.relativeFile(path: "one.md", anchor: nil)
        assertLink("[text][foo bar]", in: "See [text][foo bar]." + definitions, leadsTo: one)
        assertLink("[FOO BAR][]", in: "See [FOO BAR][]." + definitions, leadsTo: one)
        assertLink("[foo\nbar]", in: "See [foo\nbar]." + definitions, leadsTo: one)
    }

    func testDefinitionsInsideQuotesAndLists() {
        let text = "Go [a] and [b] and [c].\n\n> [a]: a.md\n\n- item\n\n  [b]: b.md\n\n```\n[c]: c.md\n```\n"
        assertLink("[a]", in: text, leadsTo: .relativeFile(path: "a.md", anchor: nil))
        assertLink("[b]", in: text, leadsTo: .relativeFile(path: "b.md", anchor: nil))
        XCTAssertNil(Document(text).link(at: range(of: "[c]", in: text).location + 1))
    }

    func testTextThatIsNotALinkDoesNotResolve() {
        let text = "[undefined] and [x][nope] and `[a](b.md)` \\[a](b.md) [empty]()\n\n    [a](b.md)\n\n```\n[a](b.md)\n```\n"
        let document = Document(text)
        for offset in 0..<text.utf16.count {
            XCTAssertNil(document.link(at: offset), "offset \(offset)")
        }
    }

    func testImagesAreNotLinksButLinkedImagesAre() {
        XCTAssertNil(Document("![alt](pic.png)").link(at: 3))
        let text = "[![alt](pic.png)](page.md)"
        XCTAssertEqual(
            Document(text).link(at: range(of: "alt", in: text).location)?.target,
            .relativeFile(path: "page.md", anchor: nil)
        )
    }

    func testLinksInHeadingsTablesQuotesAndLists() {
        let page = ResolvedLinkTarget.relativeFile(path: "p.md", anchor: nil)
        assertLink("[a](p.md)", in: "# Title [a](p.md) end\n", leadsTo: page)
        assertLink("[a](p.md)", in: "| H |\n| - |\n| x [a](p.md) y |\n", leadsTo: page)
        assertLink("[a](p.md)", in: "| H [a](p.md) |\n| - |\n| x |\n", leadsTo: page)
        assertLink("[a](p.md)", in: "> - [x] do [a](p.md) now\n", leadsTo: page)
        assertLink("[a][r]", in: "| H |\n| - |\n| x [a][r] y |\n\n[r]: p.md\n", leadsTo: page)
    }

    func testALinkThatWrapsInsideAQuoteDropsTheQuoteMarkers() {
        let text = "> [long\n> label][my\n> ref]\n\n[my ref]: p.md\n"
        XCTAssertEqual(
            Document(text).link(at: range(of: "label", in: text).location)?.target,
            .relativeFile(path: "p.md", anchor: nil)
        )
    }

    func testOffsetsAreUTF16WithCRLFEmojiAndCombiningMarks() {
        let text = "👩‍👩‍👧 e\u{301}\r\n\r\nSee [né👍](caf%C3%A9.md) 🎉 [b]\r\n\r\n[b]: b.md\r\n"
        assertLink("[né👍](caf%C3%A9.md)", in: text, leadsTo: .relativeFile(path: "café.md", anchor: nil))
        assertLink("[b]", in: text, leadsTo: .relativeFile(path: "b.md", anchor: nil))
    }

    func testEmptyDocumentAndOffsetsPastTheEnd() {
        XCTAssertNil(Document("").link(at: 0))
        XCTAssertNil(Document("[a](b.md)").link(at: 9))
        XCTAssertNil(Document("[a](b.md)").link(at: 5_000))
        XCTAssertNotNil(Document("[a](b.md)").link(at: 8))
    }

    func testAnchorsUseTheOutlineSlugs() {
        let symbols = DocumentSymbolExtractor.extract(
            from: DualGrammarEngine("# Setup\n\n## Setup\n\n## Café & *Bar*\n\n## Setup\n")
        )
        func line(_ anchor: String) -> Int? {
            LinkTargetResolver.symbol(forAnchor: anchor, in: symbols)?.line.rawValue
        }
        XCTAssertEqual(line("setup"), 0)
        XCTAssertEqual(line("setup-1"), 2)
        XCTAssertEqual(line("setup-2"), 6)
        XCTAssertEqual(line("Setup"), 0)
        XCTAssertEqual(line("Café & Bar"), 4)
        XCTAssertNil(line("setup-3"))
        XCTAssertNil(line("missing"))
    }

    func testEditsKeepTheIndexCurrent() throws {
        var document = Document("See [a].\n\n[a]: one.md\n[a]: two.md\n")

        func replace(_ old: String, with new: String) throws {
            let current = document.engine.buffer.fullString()
            let range = try XCTUnwrap(UTF16Range(nsRange: range(of: old, in: current)))
            let result = try XCTUnwrap(document.engine.applyEdit(utf16Range: range, replacement: new))
            document.references.update(after: result, in: document.engine)
        }
        func target() -> ResolvedLinkTarget? { document.link(at: 5)?.target }

        XCTAssertEqual(target(), .relativeFile(path: "one.md", anchor: nil))
        try replace("one.md", with: "uno.md")
        XCTAssertEqual(target(), .relativeFile(path: "uno.md", anchor: nil))
        try replace("[a]: uno.md\n", with: "")
        XCTAssertEqual(target(), .relativeFile(path: "two.md", anchor: nil))
        try replace("[a]: two.md\n", with: "```\n[a]: two.md\n")
        XCTAssertNil(target())
        try replace("```\n", with: "")
        XCTAssertEqual(target(), .relativeFile(path: "two.md", anchor: nil))
        try replace("See [a].", with: "See [a]. More text\n\nand a paragraph.")
        XCTAssertEqual(target(), .relativeFile(path: "two.md", anchor: nil))
    }

    func testAnEditTellsWhichLabelsBecameLinksOrStoppedBeing() throws {
        var document = Document("[a]\n\n[A]: one.md\n[a]: two.md\n\n[^1]: note\n")
        func replace(_ old: String, with new: String) throws -> Set<String> {
            let current = document.engine.buffer.fullString()
            let range = try XCTUnwrap(UTF16Range(nsRange: range(of: old, in: current)))
            let result = try XCTUnwrap(document.engine.applyEdit(utf16Range: range, replacement: new))
            return document.references.update(after: result, in: document.engine)
        }
        XCTAssertNil(document.references.definition(forLabel: "^1"), "a footnote is no link")
        XCTAssertEqual(try replace("one", with: "uno"), [], "the same label with another address")
        XCTAssertEqual(try replace("[A]: uno.md\n", with: ""), [], "the second definition takes over")
        XCTAssertEqual(try replace("[a]: t", with: "[ab]: t"), ["a", "ab"])
        XCTAssertEqual(try replace("[ab]: two.md\n", with: ""), ["ab"])
        XCTAssertEqual(try replace("[a]\n", with: "[a] more\n"), [])
        XCTAssertEqual(try replace("[^1]", with: "[1]"), ["1"])
    }

    func testUsesOfALabelAreFoundInTheWholeDocument() throws {
        let text = """
        See [Foo Bar], [x][foo
        bar] and ![p][FOO  bar].

        > Quoted [text
        > goes on][foo
        > bar] here

        | H | I |
        | - | - |
        | [foo bar] | [foo] |

        `[foo bar]` \\[foo bar] and [foo baz]

        ```
        [foo bar]
        ```

        [foo bar]: f.md
        """
        let engine = DualGrammarEngine(text)
        XCTAssertEqual(LinkReferenceUse.all(of: [], in: engine), [])
        let uses = LinkReferenceUse.all(of: ["foo bar"], in: engine)
        func source(_ range: UTF16Range) -> String { (text as NSString).substring(with: range.nsRange) }
        XCTAssertEqual(uses.map { String(source($0.text).prefix(12)) }, ["See [Foo Bar", "Quoted [text", "[foo bar] ", "`[foo bar]` "])
        XCTAssertEqual(uses.map { $0.table.map(source)?.prefix(5) }, [nil, nil, "| H |", nil])
    }

    func testPastingADefinitionOverATitleKeepsTheOneItBelongedTo() throws {
        for newline in ["\n", "\r\n"] {
            let text = ["[guide]: docs/guide.md", "  \"The Guide\"", ""].joined(separator: newline)
            var document = Document(text)
            let title = try XCTUnwrap(UTF16Range(nsRange: range(of: "\"The Guide\"", in: text)))
            let result = try XCTUnwrap(document.engine.applyEdit(utf16Range: title, replacement: "[faq]: docs/faq.md"))
            document.references.update(after: result, in: document.engine)
            XCTAssertEqual(
                document.references.definition(forLabel: "guide"),
                LinkReferenceDefinition(destination: "docs/guide.md", title: nil)
            )
            XCTAssertEqual(document.references.definition(forLabel: "faq")?.destination, "docs/faq.md")
        }
    }

    func testTheIndexMatchesAFreshBuildAfterRandomEditsUndoAndRedo() throws {
        let definitions = [
            "[a]: one.md\n", "[a]: two.md 'T'\n", "[A]: three.md\n", "[b]:\n  four.md\n  \"T\nmore\"\n",
            "[c]: five.md\n  \"The Guide\"\n", "[c]:d\n \"\"\n", "> [d]: six.md\n> [e]: seven.md\n",
            "- item\n\n  [e]: eight.md\n", "[a]:", "[f]: x"
        ]
        let others = [
            "See [a] and [b][c].\n", "\n", "# H\n", "```\n", "<!--\n",
            "-->\n", "<div>\n", "| h |\n| - |\n", "---\n", "> ", "- ", "    ", "\t", "[", "]", ":", "\"", "'", "\\", "é", "👍",
            (0..<20).map { "[p\($0 % 7)]: p\($0).md\n" }.joined()
        ]
        struct Edit {
            let location: Int
            let removed: String
            let inserted: String
        }
        var random = SplitMix64(seed: 20)
        for round in 0..<2_000 {
            let newline = round.isMultiple(of: 2) ? "\n" : "\r\n"
            func text(_ count: ClosedRange<Int>) -> String {
                (0..<Int.random(in: count, using: &random))
                    .map { _ in (Bool.random(using: &random) ? definitions : others).randomElement(using: &random)! }
                    .joined()
                    .replacingOccurrences(of: "\n", with: newline)
            }
            let engine = DualGrammarEngine(text(1...6))
            var index = LinkReferenceDefinitionIndex(engine: engine)
            var undoStack: [Edit] = []
            var redoStack: [Edit] = []

            for step in 0..<10 {
                let before = engine.buffer.fullString()
                let edit: Edit
                switch Int.random(in: 0..<10, using: &random) {
                case 0..<2 where !undoStack.isEmpty:
                    let undone = undoStack.removeLast()
                    redoStack.append(undone)
                    edit = Edit(location: undone.location, removed: undone.inserted, inserted: undone.removed)
                case 2 where !redoStack.isEmpty:
                    edit = redoStack.removeLast()
                    undoStack.append(edit)
                default:
                    let scalars = Array(before.unicodeScalars)
                    let start = Int.random(in: 0...scalars.count, using: &random)
                    let count = min(scalars.count - start, [0, 0, 1, 3, 12, 40].randomElement(using: &random)!)
                    func string(_ slice: ArraySlice<Unicode.Scalar>) -> String {
                        String(String.UnicodeScalarView(slice))
                    }
                    edit = Edit(
                        location: string(scalars[..<start]).utf16.count,
                        removed: string(scalars[start..<(start + count)]),
                        inserted: Bool.random(using: &random) ? text(1...2) : ""
                    )
                    undoStack.append(edit)
                    redoStack = []
                }
                let range = NSRange(location: edit.location, length: edit.removed.utf16.count)
                let result = try XCTUnwrap(
                    engine.applyEdit(utf16Range: XCTUnwrap(UTF16Range(nsRange: range)), replacement: edit.inserted)
                )
                index.update(after: result, in: engine)
                guard index == LinkReferenceDefinitionIndex(engine: engine) else {
                    XCTFail("round \(round) step \(step): \(range) -> \(edit.inserted.debugDescription) in \(before.debugDescription)")
                    return
                }
            }
        }
    }
}

struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
