import XCTest
@testable import GalleyCore

/// Types styled words the way a person does, with a shortcut before and after each, and compares the result
/// with Markdown put together here, marker by marker. cmark-gfm then judges whether that Markdown shows
/// each word in the style that was on.
final class StyleTypingTests: XCTestCase {
    func testTypedStylesGiveTheMarkdownOfTheScript() async {
        await assertTyped(StyleScript.all(), in: TypingPlace.all())
    }

    /// The second press takes the first one back.
    func testPressingEveryShortcutThreeTimesIsLikePressingItOnce() async {
        await assertTyped(StyleScript.all(presses: 3), in: TypingPlace.oneOfEachKind())
    }

    func testASpaceTypedBeforeEndingAStyleGoesAfterIt() async {
        await assertTyped(StyleScript.all(typesSpaceBeforeEnding: true), in: TypingPlace.oneOfEachKind())
    }

    /// Text that starts or ends with punctuation often has no style by the rules of Markdown: `report**.md**`,
    /// `请点击**“确定”**按钮`. The markers still go where the person puts them, next to styled text too.
    func testStyledPunctuationIsTypedNextToLettersAndStyledText() async {
        let texts = [
            ("“确定”", "「好」"), ("(s)", "[x]"), (".md", "-ish"), ("50%", "%"), ("\"ok\"", "'s"), ("（注）", "。"),
            ("$5", "$x$"), ("a/b", "👍"), ("\\*", "_x_"), ("...", "!")
        ]
        let scripts = texts.flatMap { first, second in
            StyleScript.short(first, second) + StyleScript.short(first, second, presses: 3)
        }
        await assertTyped(scripts, in: TypingPlace.nextToStyledText()) { script, place in
            // The shortcut goes back into the style that ends there, or takes the style around it away.
            !script.usedStyles.isDisjoint(with: place.stylesAtCaret)
        }
    }

    /// Markdown has no way to write these. A closing marker counts only when it can end a word, and one that
    /// follows another marker or a backtick and stands against a letter looks like the start of a word. The
    /// markers are still put where they belong, and a space or punctuation after them is enough.
    private static let inexpressibleBeforeALetter: Set<String> = [
        "**aa`bb`**", "**aa `bb`**",
        "*aa`bb`*", "*aa `bb`*",
        "~~aa`bb`~~", "~~aa `bb`~~",
        "~~aa**bb**~~", "~~aa **bb**~~",
        "~~aa*bb*~~", "~~aa *bb*~~"
    ]

    func testMarkdownOfTheScriptShowsEachWordInItsStyles() throws {
        var checked: Set<String> = []
        var inexpressible: Set<String> = []
        for place in TypingPlace.all() {
            for script in StyleScript.all() {
                let markdown = place.inlineBefore + script.markdown + place.inlineAfter
                guard checked.insert(markdown).inserted else {
                    continue
                }
                let shown = try RenderedMarkdown(markdown)
                let isRight = zip(shown.units, shown.styles).allSatisfy { unit, styles in
                    let character = Character(UnicodeScalar(unit)!)
                    return character.isWhitespace
                        || (!"*~`".contains(character) && styles == script.styles[character, default: []])
                }
                let styled = script.styledMarkdown
                let isBeforeLetter = (script.markdown + place.inlineAfter).dropFirst(styled.count).first?.isLetter ?? false
                if isBeforeLetter, Self.inexpressibleBeforeALetter.contains(styled) {
                    XCTAssertFalse(isRight, "Markdown can express \(markdown.debugDescription) after all")
                    inexpressible.insert(styled)
                } else {
                    XCTAssertTrue(isRight, "cmark reads \(markdown.debugDescription) in another way")
                }
            }
        }
        XCTAssertEqual(inexpressible, Self.inexpressibleBeforeALetter)
    }

    private func assertTyped(
        _ scripts: [StyleScript],
        in places: [TypingPlace],
        file: StaticString = #filePath,
        line: UInt = #line,
        except isException: @escaping @Sendable (StyleScript, TypingPlace) -> Bool = { _, _ in false }
    ) async {
        let failures = await withTaskGroup(of: [String].self) { group in
            for place in places {
                group.addTask {
                    scripts.compactMap { isException($0, place) ? nil : $0.failure(in: place) }
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
        XCTAssert(
            failures.isEmpty,
            "\(failures.count) of \(scripts.count * places.count) went wrong:\n" + failures.sorted().prefix(20).joined(separator: "\n"),
            file: file,
            line: line
        )
    }
}

/// What a person types and presses: `aa` in one style, `bb` in a second one on top, `c` after the second
/// one ends, `d` after both end.
private struct StyleScript: Sendable {
    enum Step {
        case type(String)
        case press(MarkdownInlineStyle)
    }

    private(set) var steps: [Step] = []
    private(set) var markdown = ""
    /// `markdown` up to where the last style ends.
    private(set) var styledMarkdown = ""
    private(set) var styles: [Character: Set<MarkdownInlineStyle>] = [:]
    private(set) var usedStyles: Set<MarkdownInlineStyle> = []
    private let presses: Int

    private static func marker(of style: MarkdownInlineStyle) -> String {
        switch style {
        case .bold: "**"
        case .italic: "*"
        case .strikethrough: "~~"
        case .inlineCode: "`"
        }
    }

    static func all(presses: Int = 1, typesSpaceBeforeEnding: Bool = false) -> [StyleScript] {
        var scripts: [StyleScript] = []
        for outer in MarkdownInlineStyle.allCases {
            for last in ["d", " d"] {
                var script = StyleScript(presses: presses)
                script.start(outer)
                script.type("aa", in: [outer])
                script.end(outer, thenType: last, in: [], typesSpaceFirst: typesSpaceBeforeEnding)
                scripts.append(script)
            }
            // Markdown has no styles inside code.
            for inner in MarkdownInlineStyle.allCases where inner != outer && outer != .inlineCode {
                for space in ["", " "] {
                    for middle in ["", "c", " c"] {
                        for last in ["d", " d"] {
                            var script = StyleScript(presses: presses)
                            script.start(outer)
                            script.type("aa" + space, in: [outer])
                            script.start(inner)
                            script.type("bb", in: [outer, inner])
                            script.end(inner, thenType: middle, in: [outer], typesSpaceFirst: typesSpaceBeforeEnding)
                            script.end(outer, thenType: last, in: [], typesSpaceFirst: typesSpaceBeforeEnding)
                            scripts.append(script)
                        }
                    }
                }
            }
        }
        return scripts
    }

    /// `first` in one style, with and without `second` in another one on top.
    static func short(_ first: String, _ second: String, presses: Int = 1) -> [StyleScript] {
        var scripts: [StyleScript] = []
        for outer in MarkdownInlineStyle.allCases {
            for inner in [nil] + MarkdownInlineStyle.allCases where inner != outer && (inner == nil || outer != .inlineCode) {
                for middle in inner == nil ? [""] : ["", "c"] {
                    var script = StyleScript(presses: presses)
                    script.start(outer)
                    script.type(first, in: [outer])
                    if let inner {
                        script.start(inner)
                        script.type(second, in: [outer, inner])
                        script.end(inner, thenType: middle, in: [outer], typesSpaceFirst: false)
                    }
                    script.end(outer, thenType: "d", in: [], typesSpaceFirst: false)
                    scripts.append(script)
                }
            }
        }
        return scripts
    }

    private init(presses: Int) {
        self.presses = presses
    }

    private mutating func start(_ style: MarkdownInlineStyle) {
        steps += [Step](repeating: .press(style), count: presses)
        markdown += Self.marker(of: style)
        usedStyles.insert(style)
    }

    private mutating func type(_ text: String, in styles: Set<MarkdownInlineStyle>) {
        steps.append(.type(text))
        markdown += text
        for character in text where character != " " {
            self.styles[character] = styles
        }
    }

    /// With `typesSpaceFirst`, the space at the start of `text` comes before the shortcut. In code it would
    /// be part of the code.
    private mutating func end(
        _ style: MarkdownInlineStyle,
        thenType text: String,
        in styles: Set<MarkdownInlineStyle>,
        typesSpaceFirst: Bool
    ) {
        markdown += Self.marker(of: style)
        styledMarkdown = markdown
        if typesSpaceFirst, text.hasPrefix(" "), style != .inlineCode {
            steps += [.type(" "), .press(style)]
            markdown += " "
            type(String(text.dropFirst()), in: styles)
        } else {
            steps += [Step](repeating: .press(style), count: presses)
            type(text, in: styles)
        }
    }

    /// What went wrong at `place`, or `nil`.
    func failure(in place: TypingPlace) -> String? {
        var editor = MarkedText(place.before + "¦" + place.after)
        var trace = [editor.description]
        for step in steps {
            switch step {
            case .type(let text):
                for character in text {
                    editor = editor.typing(String(character))
                }
            case .press(let style):
                guard let pressed = editor.pressing(style) else {
                    return (trace + ["\(style) does nothing"]).joined(separator: " → ")
                }
                editor = pressed
            }
            trace.append(editor.description)
        }
        let expected = MarkedText(place.before + markdown + "¦" + place.after)
        return editor == expected ? nil : trace.joined(separator: " → ") + ", not \(expected)"
    }
}

private struct TypingPlace: Sendable {
    let before: String
    let after: String
    /// `before` and `after` without what belongs to the list item, quote or table.
    let inlineBefore: String
    let inlineAfter: String
    /// The styles that end right before the caret or are on around it.
    var stylesAtCaret: Set<MarkdownInlineStyle> = []

    private struct Block {
        let start: String
        /// `nil` in a table cell, which is one line.
        let lineBreak: String?
        let end: String
    }

    private static let blocks = [
        Block(start: "", lineBreak: "\n", end: ""),
        Block(start: "- ", lineBreak: "\n  ", end: ""),
        Block(start: "> ", lineBreak: "\n> ", end: ""),
        Block(start: "| a |\n| --- |\n| ", lineBreak: nil, end: " |")
    ]

    private static let kindsBefore = ["", "one ", "one", "one("]
    private static let kindsAfter = ["", " two", "two", ") two"]

    /// Every character before the caret with each kind of character after it, and the other way around.
    static func all() -> [TypingPlace] {
        let punctuation = [".", ",", ";", ":", "!", "?", ")", "]", "\"", "'", "”"]
        return oneOfEachKind()
            + places(before: punctuation.map { "one" + $0 }, after: kindsAfter)
            + places(before: kindsBefore, after: punctuation.map { $0 + " two" })
    }

    static func oneOfEachKind() -> [TypingPlace] {
        places(before: kindsBefore, after: kindsAfter)
    }

    static func nextToStyledText() -> [TypingPlace] {
        let styled: [(String, Set<MarkdownInlineStyle>)] = [
            ("**old**", [.bold]), ("*old*", [.italic]), ("~~old~~", [.strikethrough]), ("`old`", [.inlineCode]),
            ("***old***", [.bold, .italic]), ("[old](u)", [])
        ]
        let plain: [(String, Set<MarkdownInlineStyle>)] = [("", []), ("one", []), ("字", []), ("one ", [])]
        let inside: [(String, String, Set<MarkdownInlineStyle>)] = [
            ("**one", "two**", [.bold]), ("*字", "字*", [.italic]), ("~~one ", " two~~", [.strikethrough]),
            ("[one", "two](u)", []), ("**one ", "*two***", [.bold])
        ]
        // "`old``old`" is a single piece of code.
        let nextTo = (plain + styled).flatMap { before, styles in
            (["", "two", "字", " two", "。"] + styled.map(\.0)).map { after in (before, after, styles) }
        }
        return (nextTo.filter { ($0.0, $0.1) != ("`old`", "`old`") } + inside)
        .map { before, after, styles in
            TypingPlace(before: before, after: after, inlineBefore: before, inlineAfter: after, stylesAtCaret: styles)
        }
    }

    private static func places(before: [String], after: [String]) -> [TypingPlace] {
        blocks.flatMap { block in
            let before = before + (block.lineBreak.map { ["one" + $0] } ?? [])
            let after = after + (block.lineBreak.map { [$0 + "two"] } ?? [])
            return before.flatMap { before in
                after.map { after in
                    TypingPlace(
                        before: block.start + before,
                        after: after + block.end,
                        inlineBefore: before,
                        inlineAfter: after
                    )
                }
            }
        }
    }
}
