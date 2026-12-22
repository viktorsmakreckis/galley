import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// What an editor window draws, as pixels.
@MainActor
private struct Drawing {
    static let scale = 2
    let bitmap: NSBitmapImageRep

    init(of view: NSView) {
        let size = view.bounds.size
        bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * Self.scale, pixelsHigh: Int(size.height) * Self.scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        bitmap.size = size
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
    }

    func color(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let pixel = bitmap.bitmapData! + y * bitmap.bytesPerRow + x * bitmap.bitsPerPixel / 8
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    static func differ(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Bool {
        max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)) > 24
    }

    /// The rows where the two drawings are not the same, to look at pixels only there.
    func rows(differingFrom other: Drawing) -> [Int] {
        (0..<bitmap.pixelsHigh).filter {
            let start = $0 * bitmap.bytesPerRow
            return memcmp(bitmap.bitmapData! + start, other.bitmap.bitmapData! + start, bitmap.bytesPerRow) != 0
        }
    }
}

@MainActor
final class FindDrawingEditorTests: XCTestCase {
    /// `HHH` has neither descenders nor overshoot, so its ink reaches from the baseline to the capital height.
    func testHighlightsSitEvenlyAroundTheGlyphs() throws {
        let places = [
            "body": "Body HHH text\n",
            "large heading": "# Title HHH here\n",
            "small heading": "### Title HHH here\n",
            "bold": "Some **bold HHH text** here\n",
            "inline code": "Some `code HHH` here\n",
            "code block": "```swift\nlet HHH = 1\n```\n",
            "list": "- item HHH here\n",
            "ordered list": "12. item HHH here\n",
            "task": "- [ ] task HHH here\n",
            "quote": "> quote HHH here\n",
            "table header": "| Name HHH | Kind |\n| --- | --- |\n| a | b |\n",
            "table cell": "| Name | Kind |\n| --- | --- |\n| a | cell HHH |\n",
            "wrapped table cell": "| Name | Kind |\n| --- | --- |\n| a | \(String(repeating: "word ", count: 60))HHH |\n",
            "frontmatter": "---\ntitle: HHH\n---\n\nText\n"
        ]
        for mode in EditorChromeMode.allCases {
            for (place, text) in places {
                let editor = EditorHarness(text + "\nLast line\n")
                editor.controller.setChromeMode(mode)
                editor.select(NSRange(location: editor.text.utf16.count, length: 0))
                let match = UTF16Range(nsRange: editor.range("HHH"))!
                let view = editor.controller.scrollView
                let plain = Drawing(of: view)
                editor.controller.layoutManagerDelegate.matchHighlights = MatchHighlights(ranges: [match], currentIndex: nil)
                editor.textView.redrawVisibleText()
                let highlighted = Drawing(of: view)

                var box: (minX: Int, maxX: Int, minY: Int, maxY: Int)?
                for y in plain.rows(differingFrom: highlighted) {
                    for x in 0..<plain.bitmap.pixelsWide
                    where Drawing.differ(plain.color(x, y), highlighted.color(x, y)) {
                        let old = box ?? (x, x, y, y)
                        box = (min(old.minX, x), max(old.maxX, x), min(old.minY, y), max(old.maxY, y))
                    }
                }
                let found = try XCTUnwrap(box, "\(place) \(mode) has no highlight")
                let background = plain.color(found.minX, found.minY + 1)
                let inked = (found.minY...found.maxY).filter { y in
                    (found.minX...found.maxX).contains { Drawing.differ(plain.color($0, y), background) }
                }
                let above = Double(inked.first! - found.minY) / Double(Drawing.scale)
                let below = Double(found.maxY - inked.last!) / Double(Drawing.scale)
                XCTAssertEqual(above, below, accuracy: 1, "\(place) \(mode)")
                XCTAssertGreaterThan(above, 1.5, "\(place) \(mode)")
                XCTAssertLessThan(above, 6.5, "\(place) \(mode)")
                let inkedColumns = (found.minX...found.maxX).filter { x in
                    (found.minY...found.maxY).contains { Drawing.differ(plain.color(x, $0), background) }
                }
                XCTAssertLessThan(inkedColumns.first! - found.minX, 3 * Drawing.scale, "\(place) \(mode)")
                XCTAssertLessThan(found.maxX - inkedColumns.last!, 3 * Drawing.scale, "\(place) \(mode)")
            }
        }
    }

    func testHiddenTextIsNotHighlightedUntilItIsShown() {
        let editor = EditorHarness("See [the site](https://example.com/a) now\n\nLast line\n")
        editor.select(NSRange(location: editor.text.utf16.count, length: 0))
        let address = editor.range("example")
        func boxes() -> [CGRect] {
            editor.fragment(of: "See").boxes(ofText: address.location..<NSMaxRange(address), at: .zero)
        }
        XCTAssertEqual(boxes(), [])
        editor.select(address)
        XCTAssertEqual(boxes().count, 1)
    }

    func testATableMatchIsFoundInTheRightCellAfterTextAboveChanges() throws {
        let table = "| One | Two |\n| --- | --- |\n| aaa **needle** | bbb |\n"
        let editor = EditorHarness("Top\n\n\(table)\nEnd\n")
        editor.select(NSRange(location: 0, length: 0))
        func box() throws -> CGRect {
            let match = editor.range("needle")
            return try XCTUnwrap(editor.fragment(of: "| aaa").boxes(ofText: match.location..<NSMaxRange(match), at: .zero).first)
        }
        let before = try box()
        XCTAssertGreaterThan(before.width, 30)
        editor.type("More text ")
        XCTAssertEqual(try box(), before)
    }

    func testAMatchAcrossLinesHasABoxOnEach() {
        let editor = EditorHarness("one two\nthree four\n\nLast\n")
        editor.openFind(#"two\nthree"#, .regularExpression)
        XCTAssertEqual(editor.count, "1 of 1")
        let match = editor.selection.location..<NSMaxRange(editor.selection)
        let boxes = editor.fragment(of: "one").boxes(ofText: match, at: .zero)
        XCTAssertEqual(boxes.count, 1)
        XCTAssertLessThan(boxes[0].width, 50, "the line break does not reach to the edge of the page")
        XCTAssertEqual(editor.fragment(of: "three").boxes(ofText: match, at: .zero).count, 1)
        XCTAssertEqual(editor.fragment(of: "Last").boxes(ofText: match, at: .zero).count, 0)
    }

    func testMarksBesideTheTextAreHighlighted() {
        for (text, mark) in [("# Heading", "#"), ("> quote", ">"), ("```swift\ncode\n```", "```")] {
            for mode in EditorChromeMode.allCases {
                let editor = EditorHarness("Intro\n\n\(text)\n\nLast\n")
                editor.controller.setChromeMode(mode)
                let plain = Drawing(of: editor.controller.scrollView)
                editor.controller.layoutManagerDelegate.matchHighlights = MatchHighlights(
                    ranges: [UTF16Range(nsRange: editor.range(mark))!], currentIndex: nil
                )
                editor.textView.redrawVisibleText()
                XCTAssertFalse(plain.rows(differingFrom: Drawing(of: editor.controller.scrollView)).isEmpty, "\(mark) \(mode)")
            }
        }
    }

    func testAMatchAtTheEndOfATableRowHigherThanTheWindowIsDrawn() {
        let words = String(repeating: "some words ", count: 1_500)
        let editor = EditorHarness("| a |\n| --- |\n| \(words)end |\n\nLast\n")
        let clipView = editor.controller.scrollView.contentView
        for _ in 0..<3 {
            clipView.scroll(to: NSPoint(x: 0, y: editor.textView.frame.height - clipView.bounds.height))
            editor.layout()
        }
        let view = editor.controller.scrollView
        let plain = Drawing(of: view)
        let match = UTF16Range(nsRange: editor.range("end"))!
        editor.controller.layoutManagerDelegate.matchHighlights = MatchHighlights(ranges: [match], currentIndex: nil)
        editor.textView.redrawVisibleText()
        XCTAssertFalse(plain.rows(differingFrom: Drawing(of: view)).isEmpty)
    }

    /// Only the lines on screen are searched for boxes, so each part of a long line needs its own look.
    func testMatchesAreDrawnInEveryPartOfALineHigherThanTheWindow() {
        let editor = EditorHarness(String(repeating: "some words ", count: 1_500) + "\n\nLast\n")
        let view = editor.controller.scrollView
        let highlights = editor.controller.layoutManagerDelegate
        for location in [0, 5, 8_250, 16_494] {
            let word = NSRange(location: location, length: 4)
            editor.select(word)
            editor.controller.reveal(word)
            editor.waitForScrolling()
            editor.select(NSRange(location: editor.text.utf16.count, length: 0))
            highlights.matchHighlights = .none
            editor.textView.redrawVisibleText()
            let plain = Drawing(of: view)
            highlights.matchHighlights = MatchHighlights(ranges: [UTF16Range(nsRange: word)!], currentIndex: nil)
            editor.textView.redrawVisibleText()
            let rows = plain.rows(differingFrom: Drawing(of: view))
            XCTAssertFalse(rows.isEmpty, "\(location)")
            XCTAssertLessThan(rows.count, 30 * Drawing.scale, "one line at \(location)")
        }
    }

    /// The count includes every character of the source, so stepping onto any of them has to show something.
    func testTheCurrentMatchIsDrawnWhereverItIs() {
        let blocks = [
            "# Heading", "## Two ##", "Setext\n===", "> quote", "> > deep", "- bullet", "  * nested", "1. number",
            "- [ ] task", "- [x] done", "---", "```swift\ncode\n```", "| a | b |\n| - | - |\n| c | **d** |",
            "**b** *i* ~~s~~ `c`", "[text](https://a.b)", "![image](a.png)", "[ref]\n\n[ref]: a.md",
            "a\\*b", "&amp;", "<b>x</b>", "> - [ ] mixed", "> ```\n> code\n> ```", "日本語 😀 e\u{301}"
        ]
        for mode in EditorChromeMode.allCases {
            for text in blocks {
                let editor = EditorHarness("Intro\n\n\(text)\n\nLast\n")
                editor.controller.setChromeMode(mode)
                let view = editor.controller.scrollView
                let highlights = editor.controller.layoutManagerDelegate
                (editor.text as NSString).enumerateSubstrings(
                    in: editor.range(text), options: .byComposedCharacterSequences
                ) { character, range, _, _ in
                    editor.select(range)
                    editor.textView.showsSelectionAsMatch = true
                    highlights.matchHighlights = .none
                    editor.textView.redrawVisibleText()
                    let plain = Drawing(of: view)
                    highlights.matchHighlights = MatchHighlights(ranges: [UTF16Range(nsRange: range)!], currentIndex: 0)
                    editor.controller.layoutVisibleViewport()
                    editor.textView.redrawVisibleText()
                    XCTAssertFalse(
                        plain.rows(differingFrom: Drawing(of: view)).isEmpty,
                        "\(character!.debugDescription) of \(text.debugDescription) in \(mode)"
                    )
                }
            }
        }
    }
}
