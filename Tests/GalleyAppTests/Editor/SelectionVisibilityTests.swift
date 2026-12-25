import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// AppKit paints the selection under the text, so it only shows where the fills on top let it through.
@MainActor
final class SelectionVisibilityTests: XCTestCase {
    private struct Place {
        let name: String
        let text: String
        /// Has a space in it, where nothing covers the fill.
        let words: String
        /// Where the caret goes to get this look. Without it, the caret stays away.
        var caret: String?
        let light: UInt32
        let dark: UInt32
    }

    private let cards = [
        Place(name: "code", text: "```swift\nlet aa bb\nlet cc\n```", words: "aa bb", light: 0xF6F8FA, dark: 0x1C2029),
        Place(name: "quoted code", text: "> ```\n> let aa bb\n> let cc\n> ```", words: "aa bb", light: 0xF6F8FA, dark: 0x1C2029),
        Place(name: "frontmatter", text: "---\ntitle: aa bb\nkind: cc\n---", words: "aa bb", light: 0xF6F8FA, dark: 0x1A1E26),
        Place(
            name: "raw table row", text: "| Name | Kind |\n| --- | --- |\n| aa bb | c |", words: "aa bb", caret: "| c",
            light: 0xEDF4FD, dark: 0x1F2A3C
        ),
        Place(
            name: "raw table header", text: "| aa bb | Kind |\n| --- | --- |\n| a | c |", words: "aa bb", caret: "Kind",
            light: 0xEDF4FD, dark: 0x1F2A3C
        )
    ]

    private let inlineCode = [
        Place(name: "inline code", text: "Some `aa bb` here", words: "aa bb", light: 0xF1F3F6, dark: 0x232730),
        Place(name: "code in a heading", text: "# Some `aa bb` here", words: "aa bb", light: 0xF1F3F6, dark: 0x232730),
        Place(name: "code in a quote", text: "> Some `aa bb` here", words: "aa bb", light: 0xF1F3F6, dark: 0x232730),
        Place(
            name: "code in a raw table row", text: "| Name | Kind |\n| --- | --- |\n| x `aa bb` | c |", words: "aa bb", caret: "| c",
            light: 0xF1F3F6, dark: 0x232730
        )
    ]

    private let looks: [(name: NSAppearance.Name, isDark: Bool)] = [
        (.aqua, false), (.darkAqua, true), (.accessibilityHighContrastAqua, false), (.accessibilityHighContrastDarkAqua, true)
    ]

    private func open(_ place: Place, _ mode: EditorChromeMode, _ look: NSAppearance.Name) -> EditorHarness {
        let intro = place.text.hasPrefix("---") ? "" : "Intro\n\n"
        let editor = openEditor(intro + place.text + "\n\nLast\n")
        editor.window.appearance = NSAppearance(named: look)
        editor.controller.setChromeMode(mode)
        let end = NSRange(location: editor.text.utf16.count, length: 0)
        editor.select(place.caret.map { NSRange(location: NSMaxRange(editor.range($0)), length: 0) } ?? end)
        return editor
    }

    private func shots(of editor: EditorHarness) -> [(name: String, shot: Shot)] {
        let view = editor.controller.scrollView
        return [("at 1x", Shot(of: view, scale: 1)), ("at 2x", Shot(of: view))]
    }

    /// The color in the space between two words.
    private func fill(between words: String, in shot: Shot, of editor: EditorHarness) -> Shot.Color {
        let space = editor.range(words).location + (words as NSString).range(of: " ").location
        let box = shot.box(editor.frame(at: space))
        return shot.color((box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2)
    }

    private func color(_ hex: UInt32) -> Shot.Color {
        Shot.Color(Int(hex >> 16 & 0xFF), Int(hex >> 8 & 0xFF), Int(hex & 0xFF))
    }

    func testFillsWithoutASelectionLookAsTheyAlwaysDid() {
        for place in cards + inlineCode {
            for mode in EditorChromeMode.allCases {
                for look in looks {
                    let editor = open(place, mode, look.name)
                    defer { editor.window.close() }
                    let expected = color(look.isDark ? place.dark : place.light)
                    for (kind, shot) in shots(of: editor) {
                        let found = fill(between: place.words, in: shot, of: editor)
                        XCTAssertFalse(
                            Shot.differ(found, expected, by: 1),
                            "\(place.name) \(mode) \(look.name.rawValue) \(kind): \(found), not \(expected)"
                        )
                    }
                }
            }
        }
    }

    func testASelectionShowsInEveryCard() {
        for place in cards {
            for mode in EditorChromeMode.allCases {
                for look in looks.prefix(2) {
                    let editor = open(place, mode, look.name)
                    defer { editor.window.close() }
                    for hasFocus in [true, false] {
                        editor.window.isKey = hasFocus
                        editor.select(editor.range(place.words))
                        let plain = color(look.isDark ? place.dark : place.light)
                        for (kind, shot) in shots(of: editor) {
                            let contrast = Shot.contrast(fill(between: place.words, in: shot, of: editor), plain)
                            XCTAssertGreaterThanOrEqual(
                                contrast, 1.3, "\(place.name) \(mode) \(look.name.rawValue) focus \(hasFocus) \(kind)"
                            )
                        }
                    }
                    XCTAssertTrue(editor.textView.hasEmptyRenderingAttributes(), place.name)
                }
            }
        }
    }

    func testPipesOfARawRowStayReadableInASelection() throws {
        for look in looks.prefix(2) {
            let editor = open(cards[3], .technicalIDE, look.name)
            editor.select((editor.text as NSString).lineRange(for: editor.range("aa bb")))
            let shot = Shot(of: editor.controller.scrollView)
            let ground = fill(between: "aa bb", in: shot, of: editor)
            let pipe = shot.box(editor.frame(at: editor.range("| c").location))
            var best = 1.0
            for x in pipe.minX...pipe.maxX {
                best = max(best, Shot.contrast(shot.color(x, (pipe.minY + pipe.maxY) / 2), ground))
            }
            XCTAssertGreaterThan(best, 2, look.name.rawValue)
        }
    }

    func testFencesStayReadableInASelection() {
        let looksOfFences = [(cards[0].text, "```swift", "```\n\nLast"), (cards[2].text, "---\ntitle", "---\n\nLast")]
        for look in looks.prefix(2) {
            for (text, first, last) in looksOfFences {
                let editor = openEditor(text + "\n\nLast\n")
                editor.window.appearance = NSAppearance(named: look.name)
                editor.select(NSRange(location: 0, length: editor.range("Last").location))
                let shot = Shot(of: editor.controller.scrollView)
                for fence in [first, last] {
                    let mark = shot.box(editor.frame(at: editor.range(fence).location + 1))
                    // Behind the closing fence nothing else is drawn on the card.
                    let ground = shot.color(shot.width / 2, (mark.minY + mark.maxY) / 2)
                    var best = 1.0
                    for y in mark.minY...mark.maxY {
                        for x in mark.minX...mark.maxX {
                            best = max(best, Shot.contrast(shot.color(x, y), ground))
                        }
                    }
                    XCTAssertGreaterThan(best, look.isDark ? 2 : 1.8, "\(fence) \(look.name.rawValue)")
                }
            }
        }
    }

    /// See-through fills that overlap are darker where they do, and a gap between them is lighter.
    func testNoLineShowsBetweenTheLinesOfACard() throws {
        for place in cards.prefix(3) {
            for look in looks.prefix(2) {
                let editor = open(place, .technicalIDE, look.name)
                defer { editor.window.close() }
                let lines = place.text.components(separatedBy: "\n")
                func column(_ x: CGFloat, in shot: Shot, from first: Int, to last: Int) -> Set<Shot.Color> {
                    let top = editor.fragment(of: lines[first]).layoutFragmentFrame.midY + editor.textView.textContainerOrigin.y
                    let bottom = editor.fragment(of: lines[last]).layoutFragmentFrame.midY + editor.textView.textContainerOrigin.y
                    let rows = Int(top) * shot.scale...Int(bottom) * shot.scale
                    return Set(rows.map { shot.color(Int(x) * shot.scale, $0) })
                }
                let right = editor.textView.bounds.width - editor.textView.textContainerOrigin.x - 100
                for (kind, shot) in shots(of: editor) {
                    XCTAssertEqual(column(right, in: shot, from: 0, to: 2).count, 1, "\(place.name) \(kind)")
                }
                editor.select(editor.range(place.text))
                for (kind, shot) in shots(of: editor) {
                    XCTAssertEqual(column(right, in: shot, from: 1, to: 2).count, 1, "\(place.name) selected \(kind)")
                }

                let paragraphs = lines.prefix(3).map { editor.fragment(of: $0) }
                let height = paragraphs.reduce(0) { $0 + $1.layoutFragmentFrame.height }
                for scale in [1, 2] {
                    for start in [0.25, 0.4, 0.5, 0.75] as [CGFloat] {
                        let shot = Shot(
                            of: paragraphs, from: start, appearance: editor.textView.effectiveAppearance, scale: scale
                        )
                        let rows = (80 + 20) * scale..<(80 + Int(height) - 2) * scale
                        let colors = Set(rows.map { shot.color(700 * scale, $0) })
                        XCTAssertEqual(colors.count, 1, "\(place.name) from \(start) at \(scale)x")
                    }
                }
            }
        }
    }

    /// A match is blended with what is below it. On the screen each paragraph is a picture of its own that does not
    /// know the page, while a test draws both onto one ground.
    func testAMatchOnASeeThroughFillLooksTheSameWithoutThePageBelowIt() {
        for place in cards + inlineCode {
            for look in looks.prefix(2) {
                let editor = open(place, .technicalIDE, look.name)
                defer { editor.window.close() }
                editor.controller.layoutManagerDelegate.matchHighlights = MatchHighlights(
                    ranges: [UTF16Range(nsRange: editor.range(place.words))!], currentIndex: nil
                )
                editor.textView.redrawVisibleText()
                let onPage = fill(between: place.words, in: Shot(of: editor.controller.scrollView), of: editor)

                let fragment = editor.fragment(of: place.words)
                let origin = editor.textView.textContainerOrigin
                let space = editor.frame(at: editor.range(place.words).location + 2)
                let alone = Shot(of: [fragment], appearance: editor.textView.effectiveAppearance).color(
                    Int((80 + space.midX - origin.x) * 2),
                    Int((80 + space.midY - origin.y - fragment.layoutFragmentFrame.minY) * 2)
                )
                XCTAssertFalse(
                    Shot.differ(onPage, alone, by: 1), "\(place.name) \(look.name.rawValue): \(alone), not \(onPage)"
                )
            }
        }
    }
}
