import Foundation
import XCTest
import GalleyCore

final class ClipboardTests: XCTestCase {
    private func byteRange(of substring: String, in text: String, file: StaticString = #filePath, line: UInt = #line) throws -> UTF8ByteRange {
        guard let swiftRange = text.range(of: substring) else {
            XCTFail("Substring '\(substring)' not found", file: file, line: line)
            return .zero
        }
        let start = text.utf8.distance(from: text.startIndex, to: swiftRange.lowerBound)
        let end = text.utf8.distance(from: text.startIndex, to: swiftRange.upperBound)
        return try XCTUnwrap(
            UTF8ByteRange(
                lowerBound: try XCTUnwrap(UTF8ByteOffset(exact: start)),
                upperBound: try XCTUnwrap(UTF8ByteOffset(exact: end))
            ),
            file: file,
            line: line
        )
    }

    private func utf16Range(of substring: String, in text: String, file: StaticString = #filePath, line: UInt = #line) throws -> UTF16Range {
        guard let swiftRange = text.range(of: substring) else {
            XCTFail("Substring '\(substring)' not found", file: file, line: line)
            return .zero
        }
        let start = text.utf16.distance(from: text.startIndex, to: swiftRange.lowerBound)
        let end = text.utf16.distance(from: text.startIndex, to: swiftRange.upperBound)
        return try XCTUnwrap(
            UTF16Range(
                lowerBound: try XCTUnwrap(UTF16CodeUnitOffset(exact: start)),
                upperBound: try XCTUnwrap(UTF16CodeUnitOffset(exact: end))
            ),
            file: file,
            line: line
        )
    }

    private func renderAll(_ markdown: String) throws -> RenderedRichTextPayload {
        let engine = DualGrammarEngine(markdown)
        return try XCTUnwrap(
            ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: engine.buffer.fullRange)
        )
    }

    func testFormatMarkdownPreservesExactRawSourceAndHandlesBoundaries() throws {
        let markdown = "# Title\r\n\r\nHello **👩‍👩‍👧‍👦 family** and `code`.\r\n"
        let engine = DualGrammarEngine(markdown)

        let fullFromBuffer = ClipboardFormatter.formatMarkdown(in: engine.buffer, utf8Range: engine.buffer.fullRange)
        XCTAssertEqual(fullFromBuffer, markdown)

        let fullFromEngine = ClipboardFormatter.formatMarkdown(in: engine, utf8Range: engine.buffer.fullRange)
        XCTAssertEqual(fullFromEngine, markdown)

        let target = "**👩‍👩‍👧‍👦 family**"
        let targetUTF16 = try utf16Range(of: target, in: markdown)
        XCTAssertEqual(ClipboardFormatter.formatMarkdown(in: engine, utf16Range: targetUTF16), target)

        XCTAssertNil(ClipboardFormatter.formatMarkdown(in: engine.buffer, utf8Range: .zero))
        XCTAssertNil(ClipboardFormatter.formatMarkdown(in: engine, utf8Range: .zero))
        XCTAssertNil(ClipboardFormatter.formatMarkdown(in: engine, utf16Range: .zero))

        let oobUTF8 = try XCTUnwrap(UTF8ByteRange(location: .zero, length: engine.buffer.byteCount + 1))
        XCTAssertNil(ClipboardFormatter.formatMarkdown(in: engine, utf8Range: oobUTF8))

        let oobUTF16 = try XCTUnwrap(UTF16Range(location: .zero, length: engine.bridge.utf16CodeUnitCount + 1))
        XCTAssertNil(ClipboardFormatter.formatMarkdown(in: engine, utf16Range: oobUTF16))

        let emojiStart = try utf16Range(of: "👩‍👩‍👧‍👦", in: markdown).lowerBound
        let splitSurrogate = try XCTUnwrap(UTF16Range(location: emojiStart, length: 1))
        XCTAssertNil(ClipboardFormatter.formatMarkdown(in: engine, utf16Range: splitSurrogate))
    }

    func testHeadingsATXAndSetext() throws {
        let markdown = """
        #   Heading One ###
        ## C# Guide ##
        ### Level Three
        #### Level Four
        ##### Level Five
        ###### Level Six

        Setext Primary
        Line Two
        ==============

        Setext *Secondary*
        ------------------

        """
        let payload = try renderAll(markdown)
        XCTAssertTrue(payload.html.contains("<h1>Heading One</h1>"))
        XCTAssertTrue(payload.html.contains("<h2>C# Guide</h2>"))
        XCTAssertTrue(payload.html.contains("<h3>Level Three</h3>"))
        XCTAssertTrue(payload.html.contains("<h4>Level Four</h4>"))
        XCTAssertTrue(payload.html.contains("<h5>Level Five</h5>"))
        XCTAssertTrue(payload.html.contains("<h6>Level Six</h6>"))
        XCTAssertTrue(payload.html.contains("<h1>Setext Primary\nLine Two</h1>"), "Actual HTML: \(payload.html)")
        XCTAssertTrue(payload.html.contains("<h2>Setext <em>Secondary</em></h2>"), "Actual HTML: \(payload.html)")

        XCTAssertTrue(payload.plainText.contains("Heading One"))
        XCTAssertTrue(payload.plainText.contains("C# Guide"))
        XCTAssertTrue(payload.plainText.contains("Setext Primary Line Two"))
        XCTAssertTrue(payload.plainText.contains("Setext Secondary"))
        XCTAssertFalse(payload.plainText.contains("##"))
        XCTAssertFalse(payload.plainText.contains("==="))
    }

    func testInlineEmphasisStrongStrikethroughNestedAndInteriorDelimiters() throws {
        let markdown = "Mix *italic*, _under_, **bold**, __double__, ***both***, **bold *and* `code`**, **2 * 3 = 6**, and ~~strike~~."
        let payload = try renderAll(markdown)

        XCTAssertTrue(payload.html.contains("<em>italic</em>"))
        XCTAssertTrue(payload.html.contains("<em>under</em>"))
        XCTAssertTrue(payload.html.contains("<strong>bold</strong>"))
        XCTAssertTrue(payload.html.contains("<strong>double</strong>"))
        XCTAssertTrue(payload.html.contains("<strong><em>both</em></strong>") || payload.html.contains("<em><strong>both</strong></em>"))
        XCTAssertTrue(payload.html.contains("<strong>bold <em>and</em> <code>code</code></strong>"))
        XCTAssertTrue(payload.html.contains("<strong>2 * 3 = 6</strong>"))
        XCTAssertTrue(payload.html.contains("<del>strike</del>"))
        XCTAssertFalse(payload.html.contains("<del><del>"))

        XCTAssertTrue(payload.rtf.contains("{\\i italic}"))
        XCTAssertTrue(payload.rtf.contains("{\\b bold}"))
        XCTAssertTrue(payload.rtf.contains("{\\strike strike}"))
        XCTAssertTrue(payload.rtf.contains("{\\f1 code}"))

        XCTAssertEqual(
            payload.plainText,
            "Mix italic, under, bold, double, both, bold and code, 2 * 3 = 6, and strike."
        )
    }

    func testAParagraphThatIsTooSlowToParseIsCopiedAsPlainText() throws {
        let slow = String(repeating: "**a __b ", count: 1_500).trimmingCharacters(in: .whitespaces)
        XCTAssertEqual(
            try renderAll("Before **bold**.\n\n\(slow)\n\nAfter *italic*.\n").plainText,
            "Before bold.\n\n\(slow)\n\nAfter italic."
        )

        let quote = try renderAll("> \(slow)\n> second line\n")
        XCTAssertTrue(quote.html.contains("\(slow)\nsecond line"), String(quote.html.suffix(120)))
    }

    func testCodeSpansCommonMarkTrimmingAndLineEndings() throws {
        let markdown = "Normal `a < b`, padded `` `foo` ``, spaces `   `, multiline `line1\nline2`."
        let payload = try renderAll(markdown)

        XCTAssertTrue(payload.html.contains("<code>a &lt; b</code>"))
        XCTAssertTrue(payload.html.contains("<code>`foo`</code>"))
        XCTAssertTrue(payload.html.contains("<code>   </code>"))
        XCTAssertTrue(payload.html.contains("<code>line1 line2</code>"))
        XCTAssertEqual(payload.plainText, "Normal a < b, padded `foo`, spaces    , multiline line1 line2.")
    }

    func testFencedAndIndentedCodeBlocksAndBlockContinuation() throws {
        let markdown = """
        ```swift
        let x = 1
        let y = x < 2 && true
        ```

        ~~~
        plain tilde
        ~~~

            indented line 1
        \tindented tab line 2

        > ```python
        > def f():
        >     return 1
        > ```
        """
        let payload = try renderAll(markdown)

        XCTAssertTrue(payload.html.contains("<pre><code class=\"language-swift\">let x = 1\nlet y = x &lt; 2 &amp;&amp; true</code></pre>"))
        XCTAssertTrue(payload.html.contains("<pre><code>plain tilde</code></pre>"))
        XCTAssertTrue(payload.html.contains("<pre><code>indented line 1\nindented tab line 2</code></pre>"), "Actual HTML: \(payload.html)")
        XCTAssertTrue(payload.html.contains("<blockquote><pre><code class=\"language-python\">def f():\n    return 1</code></pre></blockquote>"), "Actual HTML: \(payload.html)")

        XCTAssertTrue(payload.rtf.contains("\\f1\\fs24 let x = 1\\par\nlet y = x < 2 && true"))
        XCTAssertFalse(payload.rtf.hasSuffix("\\par\n}"))
        XCTAssertFalse(payload.rtf.hasSuffix("\\par}"))

        XCTAssertTrue(payload.plainText.contains("let x = 1\nlet y = x < 2 && true"))
        XCTAssertTrue(payload.plainText.contains("indented line 1\nindented tab line 2"))
        XCTAssertFalse(payload.plainText.contains("```"))
        XCTAssertFalse(payload.plainText.contains("~~~"))
    }

    func testListsOrderedUnorderedNestedAndTaskLists() throws {
        let markdown = """
        - Alpha
        - Beta
          - Nested child

        3. Third
        4. Fourth

        - [x] Shipped
        - [ ] Planned
        """
        let payload = try renderAll(markdown)

        XCTAssertTrue(payload.html.contains("<ul><li>Alpha</li><li><p>Beta</p><ul><li>Nested child</li></ul></li></ul>"))
        XCTAssertTrue(payload.html.contains("<ol start=\"3\"><li>Third</li><li>Fourth</li></ol>"))
        XCTAssertTrue(payload.html.contains("<ul><li>☑ Shipped</li><li>☐ Planned</li></ul>"))

        XCTAssertTrue(payload.plainText.contains("• Alpha"))
        XCTAssertTrue(payload.plainText.contains("  • Nested child"))
        XCTAssertTrue(payload.plainText.contains("3. Third\n4. Fourth"))
        XCTAssertTrue(payload.plainText.contains("☑ Shipped\n☐ Planned"))
    }

    func testBlockQuotesAndThematicBreak() throws {
        let markdown = """
        > Outer quote
        >
        > > Inner **nested** quote

        ---

        """
        let payload = try renderAll(markdown)
        XCTAssertTrue(payload.html.contains("<blockquote><p>Outer quote</p><blockquote><p>Inner <strong>nested</strong> quote</p></blockquote></blockquote><hr>"), "Actual HTML: \(payload.html)")
        XCTAssertFalse(payload.plainText.contains(">"))
        XCTAssertTrue(payload.plainText.contains("Outer quote"))
        XCTAssertTrue(payload.plainText.contains("Inner nested quote"))
    }

    func testLinksReferenceLinksAutolinksImagesAndUndefinedFallback() throws {
        let markdown = """
        Inline [Galley](https://galley.dev "Editor & Notes"),
        angle [Docs](<https://galley.dev/a b>),
        full [Spec][REF 1],
        collapsed [Ref 2][],
        shortcut [Ref 2],
        undefined [missing *text*] and [foo][nope] and [bar][],
        autolink <https://example.org/path>,
        email <hi@example.org>,
        image ![Alt *pic*](https://example.org/a.png),
        ref image ![Logo][logo],
        missing image ![NoLogo][absent].

        [ref   1]: https://commonmark.org "CM"
        [ref 1]: https://duplicate-ignored.example.com
        [ref 2]: https://github.com
        [logo]: https://example.org/logo.png
        """
        let payload = try renderAll(markdown)

        XCTAssertTrue(payload.html.contains("<a href=\"https://galley.dev\" title=\"Editor &amp; Notes\">Galley</a>"))
        XCTAssertTrue(payload.html.contains("<a href=\"https://galley.dev/a b\">Docs</a>"))
        XCTAssertTrue(payload.html.contains("<a href=\"https://commonmark.org\" title=\"CM\">Spec</a>"))
        XCTAssertFalse(payload.html.contains("duplicate-ignored"))
        XCTAssertTrue(payload.html.contains("<a href=\"https://github.com\">Ref 2</a>"))
        XCTAssertTrue(payload.html.contains("undefined [missing <em>text</em>] and [foo][nope] and [bar][]"))
        XCTAssertTrue(payload.html.contains("<a href=\"https://example.org/path\">https://example.org/path</a>"))
        XCTAssertTrue(payload.html.contains("<a href=\"mailto:hi@example.org\">hi@example.org</a>"))
        XCTAssertTrue(payload.html.contains("<img src=\"https://example.org/a.png\" alt=\"Alt pic\">"))
        XCTAssertTrue(payload.html.contains("<img src=\"https://example.org/logo.png\" alt=\"Logo\">"))
        XCTAssertTrue(payload.html.contains("missing image ![NoLogo][absent]"))

        XCTAssertTrue(payload.rtf.contains("HYPERLINK \"https://commonmark.org\""))
        XCTAssertTrue(payload.rtf.contains("HYPERLINK \"mailto:hi@example.org\""))

        XCTAssertTrue(payload.plainText.contains("undefined [missing text] and [foo][nope] and [bar][]"))
        XCTAssertTrue(payload.plainText.contains("Alt pic"))
        XCTAssertFalse(payload.plainText.contains("](https://"))
    }

    func testEscapesEntitiesNumericRefsBreaksAndInlineHTML() throws {
        let markdown = "Esc \\*star\\* &amp; &lt; &gt; &quot; &apos; &mdash; &ndash; &copy; &hellip; &#65; &#x1F600; &#0; &#xD800; <span>kept</span><br/>next  \nhard\\\nslash\nsoft"
        let payload = try renderAll(markdown)

        XCTAssertTrue(payload.html.contains("Esc *star* &amp; &lt; &gt; &quot; &#39; — – © … A 😀 \u{FFFD} \u{FFFD} kept<br>next<br>hard<br>slash\nsoft"))
        XCTAssertFalse(payload.html.contains("<span>"))
        XCTAssertEqual(payload.plainText, "Esc *star* & < > \" ' — – © … A 😀 \u{FFFD} \u{FFFD} kept\nnext\nhard\nslash soft")
    }

    func testPipeTablesAndFrontmatterSkip() throws {
        let markdown = """
        ---
        title: Frontmatter
        ---

        | Name | Value |
        | --- | --- |
        | **Key** | `a \\| b` |
        | [Site](https://example.com) | ~~old~~ |
        """
        let payload = try renderAll(markdown)

        XCTAssertFalse(payload.html.contains("Frontmatter"))
        XCTAssertFalse(payload.plainText.contains("Frontmatter"))
        XCTAssertTrue(payload.html.contains("<table><thead><tr><th>Name</th><th>Value</th></tr></thead><tbody><tr><td><strong>Key</strong></td><td><code>a | b</code></td></tr><tr><td><a href=\"https://example.com\">Site</a></td><td><del>old</del></td></tr></tbody></table>"), "Actual HTML: \(payload.html)")
        XCTAssertEqual(payload.plainText, "Name\tValue\nKey\ta | b\nSite\told")
    }

    func testTrialTablesCopyTheSameCellsAsGitHub() throws {
        func rowHTML(_ cells: [String], tag: String) -> String {
            "<tr>" + cells.map { "<\(tag)>\($0)</\(tag)>" }.joined() + "</tr>"
        }
        for table in try TrialTable.loadAll() {
            let payload = try renderAll(table.markdown + "\nAfter\n")
            let html = payload.html
                .replacingOccurrences(of: "<code>", with: "")
                .replacingOccurrences(of: "</code>", with: "")
            let start = try XCTUnwrap(html.range(of: "<table>"), table.name)
            let end = try XCTUnwrap(html.range(of: "</table>"), table.name)
            let body = table.rows.map { rowHTML($0, tag: "td") }.joined()
            XCTAssertEqual(
                String(html[start.upperBound..<end.lowerBound]),
                "<thead>\(rowHTML(table.header, tag: "th"))</thead><tbody>\(body)</tbody>",
                table.name
            )
            XCTAssertTrue(html[end.upperBound...].contains("<p>After</p>"), "\(table.name): \(html)")
        }
    }

    func testPartOfAShortTableRowIsCopiedWithoutExtraCells() throws {
        let markdown = "| A | B | C |\n|---|---|---|\n| one two |\n| x || z |\n"
        let engine = DualGrammarEngine(markdown)
        func html(_ selection: String) throws -> String {
            let range = try byteRange(of: selection, in: markdown)
            return try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: range)).html
        }
        XCTAssertTrue(try html("two").contains("<tbody><tr><td>two</td></tr></tbody>"))
        XCTAssertTrue(try html("| one two |").contains("<tbody><tr><td>one two</td><td></td><td></td></tr></tbody>"))
        XCTAssertTrue(try html("x || z").contains("<tbody><tr><td>x</td><td></td><td>z</td></tr></tbody>"))
        XCTAssertEqual(ClipboardFormatter.formatMarkdown(in: engine, utf8Range: engine.buffer.fullRange), markdown)
    }

    func testHTMLBlocksLoseCommentsAndTagsAndKeepTheirText() throws {
        let cases: [(markdown: String, html: String)] = [
            ("Before\n\n<!-- internal -->\n\nAfter", "<p>Before</p><p>After</p>"),
            ("Before\n\n<!-- internal\n\n**still** internal\n-->\n\nAfter", "<p>Before</p><p>After</p>"),
            ("<!-- internal --><div>visible</div>", "<p>visible</p>"),
            ("<div>one <!-- a > b --> two</div>", "<p>one two</p>"),
            ("Before\n\n<!-- never closed\n\ninternal", "<p>Before</p>"),
            ("<!--> visible", "<p>visible</p>"),
            ("<details>\n<summary>More</summary>\n\nHidden *text*.\n\n</details>", "<p>More</p><p>Hidden <em>text</em>.</p>"),
            ("<p align=\"center\">\n  <b>Bold</b> and\n  <a href=\"x\">link</a><br>\n  next\n</p>", "<p>Bold and\nlink<br>next</p>"),
            ("<table><tr><td>a</td><td>b</td></tr></table>", "<p>a<br>b</p>"),
            ("<p title=\"5 > 4\">kept</p>", "<p>kept</p>"),
            ("<p title=\"open>kept</p>", "<p>kept</p>"),
            ("<div>Fish &amp; chips &lt;b&gt; 3 < 4 &nope;</div>", "<p>Fish &amp; chips &lt;b&gt; 3 &lt; 4 &amp;nope;</p>"),
            ("<?php echo \"a > b\"; ?>\n\nAfter", "<p>After</p>"),
            ("<!DOCTYPE html>\n\nAfter", "<p>After</p>"),
            ("> <!-- internal\n> note -->\n> said", "<blockquote><p>said</p></blockquote>"),
            ("- <div>\n  日本語 text\n  </div>", "<ul><li>日本語 text</li></ul>"),
            // A blank line ends the block, but not the comment.
            ("<div>\n<!-- internal\n\ninternal note -->\nA\n</div>\n\nB", "<p>A</p><p>B</p>"),
            ("<div><!-- a\n\n```\ninternal\n```\n\n- internal\n- note --> A\n- B", "<ul><li>A</li><li>B</li></ul>"),
            ("<div>A <!-- never closed\n\nB\n\n<!-- internal --> C", "<p>A</p><p>B</p><p>C</p>"),
            ("<div>A <!-- never closed\n\nB", "<p>A</p><p>B</p>"),
            ("<div><? x > A</div>", "<p>A</p>"),
            ("<div><? internal > 1 ?> A</div>", "<p>A</p>"),
        ]
        for (markdown, html) in cases {
            let payload = try renderAll(markdown)
            XCTAssertTrue(payload.html.contains("<body>\(html)</body>"), "\(markdown.debugDescription): \(payload.html)")
            for text in [payload.html, payload.rtf, payload.plainText] {
                XCTAssertFalse(text.contains("internal"), markdown.debugDescription)
            }
        }
    }

    func testPreformattedTextInAnHTMLBlockKeepsItsLines() throws {
        let markdown = "<div>\n<pre>\none\n  two\n\nthree\n</pre>\nafter\nthis\n</div>\n"
        for text in [markdown, markdown.replacingOccurrences(of: "\n", with: "\r\n")] {
            // A blank line ends a <div> block, so the text behind it is Markdown again.
            let copied = try renderAll(text).plainText
            XCTAssertTrue(copied.hasPrefix("one\n  two"), copied)
        }
        XCTAssertEqual(try renderAll("<pre>\none\n  two\n\nthree\n</pre>\n").plainText, "one\n  two\n\nthree")
        XCTAssertEqual(try renderAll("<div><pre>a\nb\n</pre>\nc\nd</div>\n").plainText, "a\nb\nc d")
    }

    func testSelectingOnlyCellsPastTheHeaderCopiesThem() throws {
        let markdown = "| Flag | Use |\n|---|---|\n| x | y | extra words |\n| `a|b` | text |\n"
        let engine = DualGrammarEngine(markdown)
        for (selected, copied) in [("extra words", "extra words"), ("tra wo", "tra wo"), ("text", "text"), ("y | extra", "y")] {
            let payload = ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: try byteRange(of: selected, in: markdown))
            XCTAssertEqual(payload?.plainText, copied, selected)
        }
    }

    func testAnEmptyCellInFrontOfThemChangesNothing() throws {
        for (row, selected) in [("| x || extra |", "|| extra"), ("| x || extra |", "| extra"), ("| x |  | extra |", "|  | extra")] {
            let markdown = "| Flag | Use |\n|---|---|\n\(row)\n"
            let engine = DualGrammarEngine(markdown)
            let payload = ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: try byteRange(of: selected, in: markdown))
            XCTAssertEqual(payload?.plainText, "extra", "\(selected) in \(row)")
        }
        let whole = try renderAll("| Flag | Use |\n|---|---|\n| | | extra |\n").plainText
        XCTAssertFalse(whole.contains("extra"), whole)
    }

    func testSelectionInsideAnHTMLBlockCopiesOnlyTheSelectedText() throws {
        let markdown = "<!-- internal --><div class=\"wide\">first second</div>\n"
        let engine = DualGrammarEngine(markdown)
        for (selection, copied) in [
            ("nal --><div class=\"wide\">first", "first"),
            ("second</div>", "second"),
            ("inter", ""),
            ("wide", ""),
        ] {
            let payload = ClipboardFormatter.formatRenderedRichText(
                in: engine,
                utf8Range: try byteRange(of: selection, in: markdown)
            )
            XCTAssertEqual(payload?.plainText, copied, selection)
        }
    }

    func testIndentedCodeKeepsItsIndentation() throws {
        let cases: [(markdown: String, code: String)] = [
            ("    def f(x):\n        if x:\n            return 1\n", "def f(x):\n    if x:\n        return 1"),
            ("    a\n\n      b\n    c\n", "a\n\n  b\nc"),
            ("\ta\n\t\tb\n", "a\n\tb"),
            ("  \tfoo\n \t bar\n", "foo\n bar"),
            ("- x\n\n      a\n          b\n", "a\n    b"),
            ("- x\n\n      a\n\n          b\n\n      c\n", "a\n\n    b\n\nc"),
            ("-\tx\n\n\t\ta\n\n\t\t\tb\n", "a\n\n\tb"),
            ("-     a\n          b\n", "a\n    b"),
            ("-\t\tfoo\n", "  foo"),
            ("- x\n\n\t    a\n\t        b\n", "  a\n      b"),
            (">     a\n>         b\n", "a\n    b"),
            (">     a\n >         b\n", "a\n    b"),
            (" >     a\n>         b\n", "a\n    b"),
            (">\t\tfoo\n", "  foo"),
            ("> - q\n>\n>       a\n>         b\n", "a\n  b"),
        ]
        for (markdown, code) in cases {
            let payload = try renderAll(markdown)
            XCTAssertTrue(
                payload.html.contains("<pre><code>\(code)</code></pre>"),
                "\(markdown.debugDescription): \(payload.html.debugDescription)"
            )
        }
    }

    func testHTMLEscapingAndUnsafeURLNeutralization() throws {
        let markdown = """
        Text with 5 < 6 & "quotes" & 'apos'.

        [js](javascript:alert(1))
        [js-case](JaVaScRiPt:alert(2))
        [js-tab](<java\tscript:alert(3)>)
        [vb](vbscript:msgbox(1))
        [data](data:text/html,<script>alert(1)</script>)
        ![badimg](javascript:alert(4))
        ![svgimg](data:image/svg+xml,<svg/>)

        [http](http://example.com)
        [https](https://example.com/a?x=1&y=2)
        [mail](mailto:dev@example.com)
        [anchor](#section-1)
        [rel](./docs/guide.md)

        <script>alert('raw')</script>
        """
        let payload = try renderAll(markdown)

        XCTAssertTrue(payload.html.contains("5 &lt; 6 &amp; &quot;quotes&quot; &amp; &#39;apos&#39;."))
        XCTAssertFalse(payload.html.contains("href=\"javascript:"))
        XCTAssertFalse(payload.html.contains("href=\"JaVaScRiPt:"))
        XCTAssertFalse(payload.html.contains("href=\"vbscript:"))
        XCTAssertFalse(payload.html.contains("href=\"data:"))
        XCTAssertFalse(payload.html.contains("src=\"javascript:"))
        XCTAssertFalse(payload.html.contains("src=\"data:"))
        XCTAssertFalse(payload.html.contains("<script>"))
        XCTAssertTrue(payload.html.contains("<p>alert(&#39;raw&#39;)</p>"))

        XCTAssertFalse(payload.rtf.contains("HYPERLINK \"javascript:"))
        XCTAssertFalse(payload.rtf.contains("HYPERLINK \"vbscript:"))
        XCTAssertFalse(payload.rtf.contains("HYPERLINK \"data:"))

        XCTAssertTrue(payload.html.contains("<a href=\"http://example.com\">http</a>"))
        XCTAssertTrue(payload.html.contains("<a href=\"https://example.com/a?x=1&amp;y=2\">https</a>"))
        XCTAssertTrue(payload.html.contains("<a href=\"mailto:dev@example.com\">mail</a>"))
        XCTAssertTrue(payload.html.contains("<a href=\"#section-1\">anchor</a>"))
        XCTAssertTrue(payload.html.contains("<a href=\"./docs/guide.md\">rel</a>"))
    }

    func testRTFUnicodeEscapingAndASCIISafety() throws {
        let markdown = "Special \\ { } \t café 日本語 한 \u{FFFD} 👩‍👩‍👧‍👦 🇺🇸"
        let payload = try renderAll(markdown)

        for byte in payload.rtf.utf8 {
            let isAllowed = (byte >= 0x20 && byte <= 0x7E) || byte == 0x0A
            XCTAssertTrue(isAllowed, "Non-ASCII or raw control byte 0x\(String(byte, radix: 16)) found in RTF")
        }

        XCTAssertTrue(payload.rtf.contains("\\\\"))
        XCTAssertTrue(payload.rtf.contains("\\{"))
        XCTAssertTrue(payload.rtf.contains("\\}"))
        XCTAssertTrue(payload.rtf.contains("\\tab "))
        XCTAssertTrue(payload.rtf.contains("\\u233?"))
        XCTAssertTrue(payload.rtf.contains("\\u26085?"))
        XCTAssertTrue(payload.rtf.contains("\\u-10916?"))
        XCTAssertTrue(payload.rtf.contains("\\u-3?"))
        XCTAssertTrue(payload.rtf.contains("\\u-10179?\\u-9111?"))
        XCTAssertTrue(payload.rtf.contains("\\u8205?"))

        XCTAssertEqual(payload.htmlData, Data(payload.html.utf8))
        XCTAssertEqual(payload.rtfData, Data(payload.rtf.utf8))
        XCTAssertEqual(payload.plainTextData, Data(payload.plainText.utf8))
    }

    func testPartialEmptyAndOutOfBoundsSelections() throws {
        let markdown = "## Heading Title\n\nHello **bold world** and [click here](https://example.com) end."
        let engine = DualGrammarEngine(markdown)

        let partialBold = try byteRange(of: "ld wor", in: markdown)
        let boldPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: partialBold))
        XCTAssertTrue(boldPayload.html.contains("<p><strong>ld wor</strong></p>"))
        XCTAssertEqual(boldPayload.plainText, "ld wor")

        let partialHeading = try byteRange(of: "Heading", in: markdown)
        let headingPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: partialHeading))
        XCTAssertTrue(headingPayload.html.contains("<h2>Heading</h2>"))
        XCTAssertEqual(headingPayload.plainText, "Heading")

        let onlyHeadingMarkers = try byteRange(of: "## ", in: markdown)
        let emptyHeadingPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: onlyHeadingMarkers))
        XCTAssertFalse(emptyHeadingPayload.html.contains("<h2>"))
        XCTAssertEqual(emptyHeadingPayload.plainText, "")

        let onlyDelimiters = try byteRange(of: "**", in: markdown)
        let emptyStrongPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: onlyDelimiters))
        XCTAssertFalse(emptyStrongPayload.html.contains("<strong>"))
        XCTAssertEqual(emptyStrongPayload.plainText, "")

        let partialLink = try byteRange(of: "click", in: markdown)
        let linkPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: partialLink))
        XCTAssertTrue(linkPayload.html.contains("<a href=\"https://example.com\">click</a>"))
        XCTAssertEqual(linkPayload.plainText, "click")

        let onlyURL = try byteRange(of: "https://example.com", in: markdown)
        let urlOnlyPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: onlyURL))
        XCTAssertFalse(urlOnlyPayload.html.contains("<a "))
        XCTAssertEqual(urlOnlyPayload.plainText, "")

        let partialUTF16 = try utf16Range(of: "bold world", in: markdown)
        let utf16Payload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: engine, utf16Range: partialUTF16))
        XCTAssertTrue(utf16Payload.html.contains("<strong>bold world</strong>"))

        XCTAssertNil(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: .zero))
        XCTAssertNil(ClipboardFormatter.formatRenderedRichText(in: engine, utf16Range: .zero))

        let oobUTF8 = try XCTUnwrap(UTF8ByteRange(location: .zero, length: engine.buffer.byteCount + 5))
        XCTAssertNil(ClipboardFormatter.formatRenderedRichText(in: engine, utf8Range: oobUTF8))
    }

    func testPartialSelectionInListsTablesAndCodeBlocks() throws {
        let listDoc = """
        1. First
        2. Second
        3. Third
        4. Fourth
        """
        let listEngine = DualGrammarEngine(listDoc)
        let items3And4 = try byteRange(of: "3. Third\n4. Fourth", in: listDoc)
        let listPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: listEngine, utf8Range: items3And4))
        XCTAssertTrue(listPayload.html.contains("<ol start=\"3\"><li>Third</li><li>Fourth</li></ol>"))
        XCTAssertEqual(listPayload.plainText, "3. Third\n4. Fourth")

        let tableDoc = """
        | ColA | ColB |
        | --- | --- |
        | One | Two |
        | Three | Four |
        """
        let tableEngine = DualGrammarEngine(tableDoc)
        let rowOnly = try byteRange(of: "| Three | Four |", in: tableDoc)
        let rowPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: tableEngine, utf8Range: rowOnly))
        XCTAssertFalse(rowPayload.html.contains("<thead>"))
        XCTAssertTrue(rowPayload.html.contains("<table><tbody><tr><td>Three</td><td>Four</td></tr></tbody></table>"))

        let delimOnly = try byteRange(of: "| --- | --- |", in: tableDoc)
        let delimPayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: tableEngine, utf8Range: delimOnly))
        XCTAssertFalse(delimPayload.html.contains("<table>"))
        XCTAssertEqual(delimPayload.plainText, "")

        let codeDoc = "```swift\nlet alpha = 1\nlet beta = 2\n```\n"
        let codeEngine = DualGrammarEngine(codeDoc)
        let partialCode = try byteRange(of: "alpha = 1\nlet beta", in: codeDoc)
        let codePayload = try XCTUnwrap(ClipboardFormatter.formatRenderedRichText(in: codeEngine, utf8Range: partialCode))
        XCTAssertTrue(codePayload.html.contains("<pre><code class=\"language-swift\">alpha = 1\nlet beta</code></pre>"))
        XCTAssertEqual(codePayload.plainText, "alpha = 1\nlet beta")
    }

    func testLocationResolutionAndPrefixTrapProtection() {
        let repoRoot = URL(fileURLWithPath: "/Users/dev/repo")
        let repoRootWithSlash = URL(fileURLWithPath: "/Users/dev/repo/")

        let inside = ClipboardDocumentLocation.resolve(
            fileURL: URL(fileURLWithPath: "/Users/dev/repo/docs/arch.md"),
            worktreeRootURL: repoRoot
        )
        XCTAssertEqual(inside, .worktreeRelative("docs/arch.md"))
        XCTAssertEqual(inside.displayPath, "docs/arch.md")

        let insideTrailingSlash = ClipboardDocumentLocation.resolve(
            fileURL: URL(fileURLWithPath: "/Users/dev/repo/sub/../docs/arch.md"),
            worktreeRootURL: repoRootWithSlash
        )
        XCTAssertEqual(insideTrailingSlash, .worktreeRelative("docs/arch.md"))

        let prefixTrap = ClipboardDocumentLocation.resolve(
            fileURL: URL(fileURLWithPath: "/Users/dev/repo-other/arch.md"),
            worktreeRootURL: repoRoot
        )
        XCTAssertEqual(prefixTrap, .standaloneFile(name: "arch.md"))
        XCTAssertEqual(prefixTrap.displayPath, "arch.md")

        let escapedOutside = ClipboardDocumentLocation.resolve(
            fileURL: URL(fileURLWithPath: "/Users/dev/repo/sub/../../outside.md"),
            worktreeRootURL: repoRoot
        )
        XCTAssertEqual(escapedOutside, .standaloneFile(name: "outside.md"))
        XCTAssertEqual(escapedOutside.displayPath, "outside.md")

        let exactRoot = ClipboardDocumentLocation.resolve(
            fileURL: repoRoot,
            worktreeRootURL: repoRoot
        )
        XCTAssertEqual(exactRoot, .standaloneFile(name: "repo"))

        let standalone = ClipboardDocumentLocation.resolve(
            fileURL: URL(fileURLWithPath: "/tmp/scratch/notes.md"),
            worktreeRootURL: nil
        )
        XCTAssertEqual(standalone, .standaloneFile(name: "notes.md"))
        XCTAssertEqual(standalone.displayPath, "notes.md")

        XCTAssertEqual(ClipboardDocumentLocation.worktreeRelative("./docs\\guide.md").displayPath, "docs/guide.md")
        XCTAssertEqual(ClipboardDocumentLocation.worktreeRelative("/./docs/guide.md").displayPath, "docs/guide.md")
    }

    func testPathAndHeadingReferenceFormattingAndEdgeCases() throws {
        let markdown = """
        Intro above all headings.

        # Overview

        Body under first overview with 👩‍👩‍👧‍👦 emoji.

        ## Overview

        Body under second overview.

        ### Overview

        Body under third overview.

        ## !!!

        Body under empty-slug heading.
        """
        let engine = DualGrammarEngine(markdown)
        let repoRoot = URL(fileURLWithPath: "/workspace/galley")
        let fileURL = URL(fileURLWithPath: "/workspace/galley/docs/arch.md")
        let standaloneURL = URL(fileURLWithPath: "/workspace/galley-other/notes.md")

        let aboveOffset = try byteRange(of: "Intro", in: markdown).lowerBound
        XCTAssertEqual(
            ClipboardFormatter.formatPathAndHeadingReference(
                fileURL: fileURL,
                worktreeRootURL: repoRoot,
                caretUTF8Offset: aboveOffset,
                in: engine
            ),
            "docs/arch.md"
        )
        XCTAssertEqual(
            ClipboardFormatter.formatPathAndHeadingReference(
                fileURL: standaloneURL,
                worktreeRootURL: repoRoot,
                caretUTF8Offset: aboveOffset,
                in: engine
            ),
            "notes.md"
        )

        let firstHeadingStart = try byteRange(of: "# Overview", in: markdown).lowerBound
        XCTAssertEqual(
            ClipboardFormatter.formatPathAndHeadingReference(
                fileURL: fileURL,
                worktreeRootURL: repoRoot,
                caretUTF8Offset: firstHeadingStart,
                in: engine
            ),
            "docs/arch.md#overview"
        )

        let secondBodyUTF16 = try utf16Range(of: "Body under second overview.", in: markdown).lowerBound
        XCTAssertEqual(
            ClipboardFormatter.formatPathAndHeadingReference(
                fileURL: fileURL,
                worktreeRootURL: repoRoot,
                caretUTF16Offset: secondBodyUTF16,
                in: engine
            ),
            "docs/arch.md#overview-1"
        )

        let thirdBodyUTF8 = try byteRange(of: "Body under third overview.", in: markdown).lowerBound
        XCTAssertEqual(
            ClipboardFormatter.formatPathAndHeadingReference(
                fileURL: standaloneURL,
                worktreeRootURL: repoRoot,
                caretUTF8Offset: thirdBodyUTF8,
                in: engine
            ),
            "notes.md#overview-2"
        )

        let emptySlugBodyUTF8 = try byteRange(of: "Body under empty-slug heading.", in: markdown).lowerBound
        XCTAssertEqual(
            ClipboardFormatter.formatPathAndHeadingReference(
                fileURL: fileURL,
                worktreeRootURL: repoRoot,
                caretUTF8Offset: emptySlugBodyUTF8,
                in: engine
            ),
            "docs/arch.md"
        )

        let symbols = DocumentSymbolExtractor.extract(from: engine)
        XCTAssertEqual(
            ClipboardFormatter.formatPathAndHeadingReference(
                location: .worktreeRelative("docs/arch.md"),
                caretUTF8Offset: thirdBodyUTF8,
                symbols: symbols
            ),
            "docs/arch.md#overview-2"
        )

        let oobUTF16 = try XCTUnwrap(UTF16CodeUnitOffset(exact: engine.bridge.utf16CodeUnitCount + 10))
        XCTAssertNil(
            ClipboardFormatter.formatPathAndHeadingReference(
                location: .worktreeRelative("docs/arch.md"),
                caretUTF16Offset: oobUTF16,
                in: engine
            )
        )

        let emojiUTF16Start = try utf16Range(of: "👩‍👩‍👧‍👦", in: markdown).lowerBound
        let midSurrogateUTF16 = try XCTUnwrap(emojiUTF16Start.advanced(by: 1))
        XCTAssertNil(
            ClipboardFormatter.formatPathAndHeadingReference(
                location: .worktreeRelative("docs/arch.md"),
                caretUTF16Offset: midSurrogateUTF16,
                in: engine
            )
        )

        let headingFreeEngine = DualGrammarEngine("Just prose without any headings.\n\nSecond paragraph.\n")
        XCTAssertEqual(
            ClipboardFormatter.formatPathAndHeadingReference(
                location: .worktreeRelative("docs/notes.md"),
                caretUTF8Offset: headingFreeEngine.buffer.fullRange.upperBound,
                in: headingFreeEngine
            ),
            "docs/notes.md"
        )
    }
}
