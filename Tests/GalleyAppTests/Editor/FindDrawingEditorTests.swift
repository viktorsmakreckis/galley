import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
private struct Drawing {
    static let scale = 2
    let bitmap: NSBitmapImageRep
    /// Asking the bitmap for these again would keep it alive until the test ends, and each takes 8 MB.
    private let pixels: UnsafeMutablePointer<UInt8>

    init(of view: NSView) {
        let size = view.bounds.size
        bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * Self.scale, pixelsHigh: Int(size.height) * Self.scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        bitmap.size = size
        pixels = autoreleasepool { [bitmap] in
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
            return bitmap.bitmapData!
        }
    }

    func color(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let pixel = pixels + y * bitmap.bytesPerRow + x * bitmap.bitsPerPixel / 8
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    func contrast(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Double {
        func luminance(_ color: (Int, Int, Int)) -> Double {
            func linear(_ value: Int) -> Double {
                let value = Double(value) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.0) + 0.7152 * linear(color.1) + 0.0722 * linear(color.2)
        }
        let (a, b) = (luminance(a), luminance(b))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The columns with text in them, and the highest contrast between the text and the ground.
    func text(in box: Box) -> (columns: ClosedRange<Int>, contrast: Double)? {
        let ground = color((box.minX + box.maxX) / 2, box.minY + 4)
        var columns: [Int] = []
        var best = 1.0
        for x in box.minX + 3...box.maxX - 3 {
            let contrasts = (box.minY + 3...box.maxY - 3).map { contrast(color(x, $0), ground) }
            if contrasts.max()! > 1.8 {
                columns.append(x)
                best = max(best, contrasts.max()!)
            }
        }
        return columns.isEmpty ? nil : (columns.first!...columns.last!, best)
    }

    func rowsWithoutGround(in box: Box) -> Int {
        let ground = color((box.minX + box.maxX) / 2, box.minY + 4)
        return (box.minY + 3...box.maxY - 3).count { y in
            !(box.minX + 3...box.maxX - 3).contains { !Self.differ(color($0, y), ground, by: 2) }
        }
    }

    typealias Box = (minX: Int, maxX: Int, minY: Int, maxY: Int)

    func box(differingFrom other: Drawing) -> Box? {
        var box: Box?
        for y in rows(differingFrom: other) {
            for x in 0..<bitmap.pixelsWide where Self.differ(color(x, y), other.color(x, y)) {
                let old = box ?? (x, x, y, y)
                box = (min(old.minX, x), max(old.maxX, x), min(old.minY, y), max(old.maxY, y))
            }
        }
        return box
    }

    static func differ(_ a: (Int, Int, Int), _ b: (Int, Int, Int), by limit: Int = 24) -> Bool {
        max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)) > limit
    }

    func rows(differingFrom other: Drawing) -> [Int] {
        (0..<bitmap.pixelsHigh).filter {
            let start = $0 * bitmap.bytesPerRow
            return memcmp(pixels + start, other.pixels + start, bitmap.bytesPerRow) != 0
        }
    }
}

@MainActor
final class FindDrawingEditorTests: XCTestCase {
    /// `HHH` has neither descenders nor overshoot, so its ink reaches from the baseline to the capital height.
    private let places = [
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

    /// Where the text has a color of its own, or sits somewhere that is easy to miss when it is drawn twice.
    private let coloredPlaces = [
        "link": "Some [link HHH](https://a.b) here\n",
        "link in a table": "| Name | Kind |\n| --- | --- |\n| a | [HHH](https://a.b) |\n",
        "code in a table": "| Name | Kind |\n| --- | --- |\n| a | `HHH` |\n",
        "completed task": "- [x] done HHH here\n",
        "strikethrough": "Some ~~old HHH~~ here\n",
        "fence": "```HHH\ncode\n```\n",
        "after tabs": "```swift\nlet\ta\tHHH\n```\n",
        "wrapped line": String(repeating: "word\tand ", count: 40) + "HHH end\n",
        "right to left": "مرحبا HHH بالعالم\n"
    ]

    private func draw(_ match: UTF16Range, current: Bool, in editor: EditorHarness) -> (plain: Drawing, highlighted: Drawing) {
        let delegate = editor.controller.layoutManagerDelegate
        let images = [MatchHighlights.none, MatchHighlights(ranges: [match], currentIndex: current ? 0 : nil)].map {
            delegate.matchHighlights = $0
            editor.textView.redrawVisibleText()
            return Drawing(of: editor.controller.scrollView)
        }
        return (images[0], images[1])
    }

    func testTheCurrentMatchIsReadableAndInPlaceInEveryKindOfText() throws {
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for mode in EditorChromeMode.allCases {
                for (place, text) in places.merging(coloredPlaces, uniquingKeysWith: { $1 }) {
                    let editor = openEditor(text + "\nLast line\n")
                    defer { editor.window.close() }
                    editor.window.appearance = NSAppearance(named: appearance)
                    editor.controller.setChromeMode(mode)
                    let match = editor.range("HHH")
                    // Selecting a match shows the Markdown around it.
                    for selection in [NSRange(location: editor.text.utf16.count, length: 0), match] {
                        editor.select(selection)
                        editor.textView.showsSelectionAsMatch = true
                        editor.layout()
                        let name = "\(place) \(look) \(mode)\(selection == match ? " selected" : "")"
                        let (plain, highlighted) = draw(UTF16Range(nsRange: match)!, current: true, in: editor)
                        let box = try XCTUnwrap(plain.box(differingFrom: highlighted), name)
                        let before = try XCTUnwrap(plain.text(in: box), name)
                        let after = try XCTUnwrap(highlighted.text(in: box), name)
                        XCTAssertGreaterThan(after.contrast, 4.5, name)
                        XCTAssertEqual(after.columns.lowerBound, before.columns.lowerBound, accuracy: 1, name)
                        XCTAssertEqual(after.columns.upperBound, before.columns.upperBound, accuracy: 1, name)
                        let lines = highlighted.rowsWithoutGround(in: box)
                        XCTAssertLessThan(lines, 5, "\(name): nothing but a line through or under the text")
                        if ["strikethrough", "completed task", "link"].contains(place) {
                            XCTAssertGreaterThan(lines, 0, "\(name): the line is kept")
                        }
                    }
                }
            }
        }
    }

    func testLinksAndCodeStayReadableInTheOtherMatches() throws {
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for place in ["link", "link in a table", "code in a table", "inline code"] {
                let editor = openEditor((places[place] ?? coloredPlaces[place]!) + "\nLast line\n")
                defer { editor.window.close() }
                editor.window.appearance = NSAppearance(named: appearance)
                editor.select(NSRange(location: editor.text.utf16.count, length: 0))
                editor.layout()
                let (plain, highlighted) = draw(UTF16Range(nsRange: editor.range("HHH"))!, current: false, in: editor)
                let box = try XCTUnwrap(plain.box(differingFrom: highlighted))
                XCTAssertGreaterThan(try XCTUnwrap(highlighted.text(in: box)).contrast, 4.5, "\(place) \(look)")
            }
        }
    }

    func testTheOtherMatchesAreEasyToSeeInDarkButWeakerThanTheCurrentOne() throws {
        for mode in EditorChromeMode.allCases {
            for (place, text) in places.merging(coloredPlaces, uniquingKeysWith: { $1 }) {
                let editor = openEditor(text + "\nLast line\n")
                defer { editor.window.close() }
                editor.window.appearance = NSAppearance(named: .darkAqua)
                editor.controller.setChromeMode(mode)
                editor.select(NSRange(location: editor.text.utf16.count, length: 0))
                editor.layout()
                let name = "\(place) \(mode)"
                let match = UTF16Range(nsRange: editor.range("HHH"))!
                let (plain, highlighted) = draw(match, current: false, in: editor)
                let box = try XCTUnwrap(plain.box(differingFrom: highlighted), name)
                let (middleX, middleY) = ((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2)
                let ground = plain.color(middleX, box.minY)
                let edges = [(middleX, box.minY), (middleX, box.maxY), (box.minX, middleY), (box.maxX, middleY)].map {
                    plain.contrast(highlighted.color($0.0, $0.1), ground)
                }
                XCTAssertGreaterThan(edges.min()!, 3, "\(name): \(edges)")

                let current = draw(match, current: true, in: editor).highlighted.color(middleX, box.minY + 4)
                let border = highlighted.color(middleX, box.minY)
                XCTAssertGreaterThan(plain.contrast(current, ground), 2 * plain.contrast(border, ground), name)
            }
        }
    }

    func testHighlightsSitEvenlyAroundTheGlyphs() throws {
        for mode in EditorChromeMode.allCases {
            for (place, text) in places {
                let editor = openEditor(text + "\nLast line\n")
                defer { editor.window.close() }
                editor.controller.setChromeMode(mode)
                editor.select(NSRange(location: editor.text.utf16.count, length: 0))
                let (plain, highlighted) = draw(UTF16Range(nsRange: editor.range("HHH"))!, current: false, in: editor)
                let found = try XCTUnwrap(plain.box(differingFrom: highlighted), "\(place) \(mode) has no highlight")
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
        let editor = openEditor("See [the site](https://example.com/a) now\n\nLast line\n")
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
        let editor = openEditor("Top\n\n\(table)\nEnd\n")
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
        let editor = openEditor("one two\nthree four\n\nLast\n")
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
                let editor = openEditor("Intro\n\n\(text)\n\nLast\n")
                defer { editor.window.close() }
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
        let editor = openEditor("| a |\n| --- |\n| \(words)end |\n\nLast\n")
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

    func testMatchesAreDrawnInEveryPartOfALineHigherThanTheWindow() {
        let editor = openEditor(String(repeating: "some words ", count: 1_500) + "\n\nLast\n")
        let view = editor.controller.scrollView
        let highlights = editor.controller.layoutManagerDelegate
        for location in [0, 5, 8_250, 16_494] {
            let word = NSRange(location: location, length: 4)
            editor.select(word)
            editor.controller.jump(to: word, placing: .center)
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

    func testTheCurrentMatchIsDrawnWhereverItIs() {
        let blocks = [
            "# Heading", "## Two ##", "Setext\n===", "> quote", "> > deep", "- bullet", "  * nested", "1. number",
            "- [ ] task", "- [x] done", "---", "```swift\ncode\n```", "| a | b |\n| - | - |\n| c | **d** |",
            "**b** *i* ~~s~~ `c`", "[text](https://a.b)", "![image](a.png)", "[ref]\n\n[ref]: a.md",
            "a\\*b", "&amp;", "<b>x</b>", "> - [ ] mixed", "> ```\n> code\n> ```", "日本語 😀 e\u{301}"
        ]
        for mode in EditorChromeMode.allCases {
            for text in blocks {
                let editor = openEditor("Intro\n\n\(text)\n\nLast\n")
                defer { editor.window.close() }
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
