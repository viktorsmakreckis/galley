import XCTest
@testable import GalleyCore

/// Judges Tab, Shift+Tab, Return and Paste by what a second Markdown reader (cmark-gfm, through Foundation) says about who
/// belongs to whom before and after. Galley does not use it, so a mistake in how Galley reads lists shows up here.
final class ListStructureOracleTests: XCTestCase {
    func testTheTableInTheSpecification() throws {
        let cases: [(ListShiftDirection, String, String?)] = [
            (.indent, "- a\n- b¦\n  - c\n- d", "- a\n  - b¦\n    - c\n- d"),
            (.indent, "- a\n- b¦\n\n  more of b\n- d", "- a\n  - b¦\n\n    more of b\n- d"),
            (.indent, "1. a\n2. b¦\n   1. c\n3. e", "1. a\n   1. b¦\n      1. c\n2. e"),
            (.outdent, "1. a\n   1. x¦\n   2. y\n2. b", "1. a\n2. x¦\n   1. y\n3. b"),
            (.indent, "1. a\n- b¦\n  1. c", "1. a\n   - b¦\n     1. c"),
            (.indent, "> - a\n> - b¦\n>   - c", "> - a\n>   - b¦\n>     - c"),
            (.indent, "- a\n- b¦\nlazy\n  - c", "- a\n  - b¦\nlazy\n    - c"),
            (.outdent, "8. a\n   1. x¦\n9. b\n   - c", "8. a\n9. x¦\n10. b\n    - c"),
            (.indent, "- a¦\n- b", nil),
            (.outdent, "- a¦\n  - b", nil)
        ]
        for (direction, input, expected) in cases {
            let start = MarkedText(input)
            switch start.assistant().shiftListItems(direction, selection: start.selection) {
            case .edit(let plan):
                XCTAssertEqual(start.applying(plan), expected.map(MarkedText.init), "\(direction) on \(start)")
            case .atLimit:
                XCTAssertNil(expected, "\(direction) on \(start)")
            case .notAList:
                XCTFail("\(start) is a list")
            }
        }
    }

    /// Up to three moves in a row on random lists. `GALLEY_LIST_SEEDS=0-2999` runs other seeds, one list each.
    func testEveryItemKeepsItsPlaceInRandomLists() throws {
        var tally = Tally()
        for seed in Self.seeds {
            var random = SplitMix64(seed: seed)
            let (list, original) = try RandomList.next(using: &random)
            for selectsSeveral in [false, true] {
                for first in [ListShiftDirection.indent, .outdent] {
                    var document = list
                    var before = original
                    var direction = first
                    for _ in 0..<3 {
                        let items = before.randomItems(several: selectsSeveral, using: &random)
                        let start = document.selection(from: items[0].line, to: items[items.count - 1].line)
                        var end = start
                        if case .edit(let plan) = start.assistant().shiftListItems(direction, selection: start.selection) {
                            end = start.applying(plan)
                            tally.edits += 1
                        }
                        document.text = end.text
                        let after = try document.outline()
                        let problems = document.endingProblems
                            + before.shifted(direction, items: items.map(\.name)).problems(in: after)
                        guard tally.count(problems, seed: seed, "\(direction)", start, end),
                              try document.isReadAlikeWhileUnfinished(after)
                        else {
                            break
                        }
                        before = after
                        direction = Bool.random(using: &random) ? .indent : .outdent
                    }
                }
            }
        }
        tally.report()
    }

    /// Return at the end of random items, with a word typed after it.
    func testReturnKeepsEveryItemWithItsParent() throws {
        var tally = Tally()
        for seed in Self.seeds {
            var random = SplitMix64(seed: seed)
            let (document, before) = try RandomList.next(using: &random)
            for _ in 0..<4 {
                let item = before.randomItems(several: false, using: &random)[0]
                let start = document.randomCaret(atTheEndOf: item.line, using: &random)
                let end = document.pressingReturn(start)
                tally.edits += 1
                let problems = try ReturnedOutline(before: before, document: document, item: item).problems(after: end)
                _ = tally.count(problems, seed: seed, "Return", start, end)
            }
        }
        tally.report()
    }

    /// Return and a word at the end of random lines of code.
    func testReturnInCodeStaysInTheBlock() throws {
        var tally = Tally()
        for seed in Self.seeds {
            var random = SplitMix64(seed: seed)
            let (document, before) = try RandomList.next(using: &random)
            guard let code = before.codeLines.randomElement(using: &random)
            else {
                continue
            }
            let start = document.selection(from: code.line, to: code.line)
            let end = document.pressingReturn(start)
            tally.edits += 1
            let typed = document.typing("n0", in: end, linesAdded: 1, from: code.line)
            let after = try typed.outline()
            var expected = before.places
            expected["n0"] = expected[code.name]
            var problems = typed.endingProblems + after.differences(from: expected)
            if after.lineCount == before.lineCount + 1 {
                problems += before.lineProblems(in: after.withoutLine(code.line + 1))
            } else {
                problems.append("\(after.lineCount - before.lineCount) new lines")
            }
            _ = tally.count(problems, seed: seed, "Return", start, end)
        }
        tally.report()
    }

    /// Return in front of the text of a line of code, with the caret in any of its blanks.
    func testReturnInTheBlanksBeforeCodeMovesNothing() throws {
        var tally = Tally()
        for seed in Self.seeds {
            var random = SplitMix64(seed: seed)
            let (document, before) = try RandomList.next(using: &random)
            guard let line = before.linesOfCode.randomElement(using: &random),
                  let start = document.carets(inTheBlanksOf: line).randomElement(using: &random)
            else {
                continue
            }
            let end = document.pressingReturn(start)
            tally.edits += 1
            let after = try document.typing("", in: end, linesAdded: 1, from: line - 1).outline()
            _ = tally.count(after.differences(from: before.places), seed: seed, "Return", start, end)
        }
        tally.report()
    }

    /// Return over a selection from a line of code to a later line. What is left of that line stays what it was.
    func testReturnOverASelectionFromCodeKeepsTheRest() throws {
        var tally = Tally()
        for seed in Self.seeds {
            var random = SplitMix64(seed: seed)
            let (document, before) = try RandomList.next(using: &random)
            guard let code = before.codeLines.filter(\.isIndented).randomElement(using: &random),
                  let last = before.namedLines.filter({ $0.line > code.line && document.unnamed[$0.line] == nil }).prefix(4).randomElement(using: &random)
            else {
                continue
            }
            let start = document.selection(from: code.line, toStartOf: last.name)
            let end = document.pressingReturn(start)
            tally.edits += 1
            // Its marker is gone, so only a second reader knows what the rest is now.
            let after = try Outline(end.text.replacingOccurrences(of: "\r\n", with: "\n"), usesTabs: false)
            let isNewCode = !before.places[last.name]!.isCode && after.places[last.name]?.isCode != false
            let problems = isNewCode ? ["\(last.name) is code now"] : []
            _ = tally.count(problems, seed: seed, "Return", start, end)
        }
        tally.report()
    }

    /// A paragraph that starts with the prefix of the container has to land where the text of the line is. On a blank
    /// line, that is where a word typed at the caret would be.
    func testTheContainerHoldsAnotherParagraphAtAnyCaret() throws {
        var tally = Tally()
        for seed in Self.seeds {
            var random = SplitMix64(seed: seed)
            let (document, before) = try RandomList.next(using: &random)
            for _ in 0..<4 {
                guard let (line, start) = document.randomCaretInAContainer(using: &random) else {
                    continue
                }
                let assistant = start.assistant()
                let caret = start.selection.lowerBound.rawValue
                let sourceLine = assistant.source.line(at: caret)
                let container = assistant.container(on: sourceLine, at: caret - sourceLine.start)
                let prefix = container.map { String(decoding: $0.prefix, as: UTF16.self) } ?? ""
                // A blank line in code belongs to the line above. Elsewhere, a word typed at the caret shows what holds it.
                let isInCode = container?.literal != nil
                let name = before.namedLines.last { $0.line == line || isInCode && $0.line < line }?.name
                let blankLine = prefix.contains(">") ? String(prefix.reversed().drop { " \t".contains($0) }.reversed()) : ""
                let new = [name == nil ? "n1" : "", blankLine, prefix + "n0"].joined(separator: document.ending)
                let end = (name == nil ? start : document.selection(from: line, to: line)).typing(new)
                let after = try document.typing("", in: end, linesAdded: 2, from: line).outline().places
                guard let expected = name.map({ before.places[$0] }) ?? after["n1"], name != nil || !expected.isCode else {
                    continue
                }
                tally.edits += 1
                let problems = after["n0"] == expected ? [] : [
                    "n0 is in \(after["n0"]?.path ?? []), not in \(expected.path). The prefix is \(prefix.debugDescription)"
                ]
                _ = tally.count(problems, seed: seed, "Paste", start, end)
            }
        }
        tally.report()
    }

    /// Two list lines, at the end of random items.
    func testPasteKeepsEveryItemWithItsParent() throws {
        var tally = Tally()
        for seed in Self.seeds {
            var random = SplitMix64(seed: seed)
            let (list, before) = try RandomList.next(using: &random)
            let document = list.withLineFeeds
            for _ in 0..<4 {
                let item = before.randomItems(several: false, using: &random)[0]
                // Right below pasted items, the first row of a table is text. Lines of code have a test of their own.
                guard !before.places[item.name]!.isCode, !document.hasTable(rightBelow: item.line) else {
                    continue
                }
                let start = document.randomCaret(atTheEndOf: item.line, using: &random)
                let end = start.applying(try XCTUnwrap(start.assistant().paste("- n0\n- n1", selection: start.selection)))
                tally.edits += 1

                var pasted = document
                pasted.unnamed[item.line] = nil
                let after = try pasted.typing("", in: end, linesAdded: 1, from: item.line).outline()
                let isEmpty = document.unnamed[item.line] != nil
                func problems(owner: [String], ofItems path: [String], ofChildren parent: String) -> [String] {
                    var expected = before.places
                    // Wrapped text goes on with the last pasted line, and code can be too far right to stay out of it.
                    let code = before.codeLines.filter { $0.isIndented && before.places[$0.name]!.path == item.path }.map(\.name)
                    for name in before.wrappedNames(of: item) + code + (isEmpty ? [item.name] : []) {
                        expected[name] = nil
                    }
                    for (name, place) in expected {
                        expected[name]!.path = place.path.map { $0 == item.name ? parent : $0 }
                    }
                    expected["n0"] = Outline.Place(path: owner, isCode: false)
                    expected["n1"] = Outline.Place(path: path + ["n1"], isCode: false)
                    return after.differences(from: expected)
                }
                let outer = Array(item.path.dropLast())
                var found = isEmpty
                    ? problems(owner: outer + ["n0"], ofItems: outer, ofChildren: "n1")
                    : problems(owner: item.path, ofItems: item.path, ofChildren: item.name)
                if isEmpty, !found.isEmpty {
                    // What is below did not fit into `n1`, so the empty item is still there. Its first word is `n0` now.
                    found = problems(owner: outer + ["n0", "n0"], ofItems: outer + ["n0"], ofChildren: "n0")
                }
                _ = tally.count(found, seed: seed, "Paste", start, end)
            }
        }
        tally.report()
    }

    /// Three lines, at the end of random lines of code.
    func testPasteInCodeStaysInTheBlock() throws {
        var tally = Tally()
        for seed in Self.seeds {
            var random = SplitMix64(seed: seed)
            let (list, before) = try RandomList.next(using: &random)
            guard let code = before.codeLines.randomElement(using: &random)
            else {
                continue
            }
            let document = list.withLineFeeds
            let start = document.selection(from: code.line, to: code.line)
            let end = start.applying(try XCTUnwrap(start.assistant().paste("\nn0\n\n\tn1", selection: start.selection)))
            tally.edits += 1
            var expected = before.places
            expected["n0"] = expected[code.name]
            expected["n1"] = expected[code.name]
            let after = try document.typing("", in: end, linesAdded: 3, from: code.line).outline()
            _ = tally.count(after.differences(from: expected), seed: seed, "Paste", start, end)
        }
        tally.report()
    }

    private static let seeds: ClosedRange<UInt64> = {
        guard let range = ProcessInfo.processInfo.environment["GALLEY_LIST_SEEDS"] else {
            return 0...199
        }
        let bounds = range.split(separator: "-").compactMap { UInt64($0) }
        return bounds[0]...bounds[1]
    }()

    private struct Tally {
        var edits = 0
        private var presses = 0
        private var failures: [String] = []

        /// Returns whether there were no problems.
        mutating func count(_ problems: [String], seed: UInt64, _ key: String, _ start: MarkedText, _ end: MarkedText) -> Bool {
            presses += 1
            if !problems.isEmpty {
                failures.append("seed \(seed), \(key)\n\(start.marked)\n-->\n\(end.marked)\n" + problems.joined(separator: "\n"))
            }
            return problems.isEmpty
        }

        func report(_ test: String = #function) {
            print("[ListStructureOracleTests] \(test): \(presses) presses, \(edits) edits, \(failures.count) wrong")
            XCTAssertGreaterThan(edits, seeds.count / 4)
            for failure in failures.sorted(by: { $0.count < $1.count }).prefix(5) {
                XCTFail(failure)
            }
            XCTAssertEqual(failures.count, 0)
        }
    }
}

/// A document with lists in it. Every piece of text has a name of its own, and an item's name is `w` and a number.
private struct RandomList {
    private enum Indent: CaseIterable {
        case aligned, fourSpaces, tabs, uneven
    }

    private(set) var names: [String] = []
    private var lines: [String] = []
    /// Names of the items without text, by line.
    private var unnamed: [Int: String] = [:]
    private let quote: String
    private let indent: Indent
    private let repeatsNumbers: Bool
    private let delimiter: String
    private let fence: String
    private let hasTasks: Bool
    private let padsMarkers: Bool
    private let hasItemsThatStartWithCode: Bool
    private let hasEmptyItems: Bool
    private let hasWideNumbers: Bool
    private let ending: String

    /// Makes lists until one can be judged, so that each seed counts.
    static func next(using random: inout SplitMix64) throws -> (document: ListDocument, outline: Outline) {
        while true {
            if let list = try readable(using: &random) {
                return list
            }
        }
    }

    /// `nil` for a list that comes out as something else than it was meant to be, such as `- - a`. Also when that only
    /// happens while its empty items are empty: below `a`, the line `1.` is text, and so is `2. b` after it.
    private static func readable(using random: inout SplitMix64) throws -> (document: ListDocument, outline: Outline)? {
        guard let list = isShort ? try RandomList(shortUsing: &random) : RandomList(using: &random) else {
            return nil
        }
        let document = ListDocument(
            text: (list.lines + [""]).joined(separator: list.ending),
            unnamed: list.unnamed,
            ending: list.ending,
            usesTabs: list.indent == .tabs
        )
        let outline = try document.outline()
        guard outline.items.map(\.name).filter(list.names.contains) == list.names,
              // A wrapped line that starts with a number is an item where no text is above it.
              !outline.items.contains(where: { $0.name.hasSuffix("v") })
        else {
            return nil
        }
        return try document.isReadAlikeWhileUnfinished(outline) ? (document, outline) : nil
    }

    /// `GALLEY_LIST_KIND=short` makes a few lines with any indentation, so that markers of all widths stand next to each other.
    private static let isShort = ProcessInfo.processInfo.environment["GALLEY_LIST_KIND"] == "short"

    /// Numbers are what the second reader counts, or all 1.
    private init?(shortUsing random: inout SplitMix64) throws {
        func oneIn(_ count: Int) -> Bool {
            Int.random(in: 0..<count, using: &random) == 0
        }
        quote = oneIn(5) ? "> " : ""
        indent = .uneven
        repeatsNumbers = oneIn(3)
        delimiter = "."
        fence = "```"
        (hasTasks, padsMarkers, hasItemsThatStartWithCode, hasWideNumbers) = (false, oneIn(4), false, false)
        hasEmptyItems = oneIn(3)
        ending = "\n"

        var numbers: [Int: Int] = [:]
        var starts: [Int: (indent: String, rest: String)] = [:]
        var lastIndent = 0
        for index in 0..<Int.random(in: 2...6, using: &random) {
            let name = "w\(index)"
            let column = index == 0 ? (oneIn(4) ? 2 : 0) : max(0, lastIndent + Int.random(in: -4...4, using: &random))
            lastIndent = column
            let indent = String(repeating: " ", count: column)
            let isEmpty = hasEmptyItems && oneIn(3)
            let rest = String(repeating: " ", count: padsMarkers && !isEmpty ? Int.random(in: 1...4, using: &random) : 1) + (isEmpty ? "" : name)
            if isEmpty {
                unnamed[lines.count] = name
            }
            if oneIn(3) {
                lines.append(indent + "-" + rest)
            } else {
                numbers[lines.count] = repeatsNumbers || !oneIn(3) ? 1 : [5, 9, 98].randomElement(using: &random)!
                starts[lines.count] = (indent, "." + rest)
                lines.append("")
            }
            names.append(name)
            let textIndent = String(repeating: " ", count: column + Int.random(in: 1...5, using: &random))
            // A blank line or text right below an empty item ends it or becomes a part of it.
            switch isEmpty ? 10 : Int.random(in: 0..<10, using: &random) {
            case 0, 1:
                lines += ["", textIndent + name + "p", ""]
            case 2:
                lines += ["", textIndent + "    " + name + "c", ""]
            case 3:
                lines.append(textIndent + name + "v")
            case 4:
                lines.append("")
            default:
                break
            }
        }
        let plain = lines
        for _ in 0..<5 {
            lines = plain
            for (line, start) in starts {
                lines[line] = start.indent + String(numbers[line]!) + start.rest
            }
            lines = lines.map { $0.isEmpty ? quote.trimmingCharacters(in: .whitespaces) : quote + $0 }
            guard !repeatsNumbers else {
                return
            }
            let document = ListDocument(text: lines.joined(separator: "\n"), unnamed: unnamed, ending: "\n", usesTabs: false)
            let counted = try document.outline().ordinals.filter { numbers[$0.key] != nil }
            guard counted.count == numbers.count else {
                return nil
            }
            guard counted != numbers else {
                return
            }
            numbers = counted
        }
        return nil
    }

    private init(using random: inout SplitMix64) {
        func oneIn(_ count: Int) -> Bool {
            Int.random(in: 0..<count, using: &random) == 0
        }
        quote = oneIn(4) ? "> " : ""
        indent = Indent.allCases.randomElement(using: &random)!
        repeatsNumbers = oneIn(5)
        delimiter = oneIn(4) ? ")" : "."
        fence = oneIn(3) ? "~~~" : "```"
        hasTasks = oneIn(4)
        padsMarkers = indent != .tabs && oneIn(4)
        hasItemsThatStartWithCode = oneIn(3)
        hasEmptyItems = oneIn(3)
        hasWideNumbers = oneIn(6)
        ending = oneIn(4) ? "\r\n" : "\n"
        let spacesInBlankLines = oneIn(3)
        // Markdown takes one space after `>` as part of the mark, so only a line without indentation can do without.
        let isTightQuote = oneIn(2)

        addList(depth: 0, indent: "", using: &random)
        switch Int.random(in: 0..<6, using: &random) {
        case 0, 1:
            lines += ["", "after"]
        case 2:
            lines += ["", "    t0c", "", "      t0k"]
        case 3:
            lines += ["", String(repeating: " ", count: Int.random(in: 1...3, using: &random)) + "t0p"]
        default:
            break
        }
        lines = lines.map { line in
            guard line.isEmpty else {
                let isTight = isTightQuote && line.first != " " && line.first != "\t"
                return (isTight ? quote.trimmingCharacters(in: .whitespaces) : quote) + line
            }
            let blanks = spacesInBlankLines ? ["", " ", "   ", "      ", "\t"].randomElement(using: &random)! : ""
            return blanks.isEmpty ? quote.trimmingCharacters(in: .whitespaces) : quote + blanks
        }
    }

    private mutating func addList(depth: Int, indent outer: String, using random: inout SplitMix64) {
        var isNumbered = Bool.random(using: &random)
        let bullet = ["-", "*", "+"].randomElement(using: &random)!
        for part in 0..<(Int.random(in: 0..<4, using: &random) == 0 ? 2 : 1) {
            let isAfterBlank = lines.last?.isEmpty ?? true
            // Right below text, a list that starts with another number is more text.
            let starts = hasWideNumbers ? [998, 99_998, 9_999_998] : [1, 1, 7, 8, 9, 98, 99]
            let first = repeatsNumbers || !isAfterBlank ? 1 : starts.randomElement(using: &random)!
            for index in 0..<Int.random(in: 1...(part == 0 ? 4 : 3), using: &random) {
                let marker = isNumbered ? "\(repeatsNumbers ? first : first + index)\(delimiter)" : bullet
                addItem(marker: marker, depth: depth, indent: outer, using: &random)
            }
            // The other kind of list right below.
            isNumbered.toggle()
        }
    }

    private mutating func addItem(marker: String, depth: Int, indent outer: String, using random: inout SplitMix64) {
        let name = "w\(names.count)"
        names.append(name)
        let startsWithCode = hasItemsThatStartWithCode && Int.random(in: 0..<3, using: &random) == 0
        let isEmpty = !startsWithCode && hasEmptyItems && Int.random(in: 0..<3, using: &random) == 0
        // Behind an empty item, only the first space counts until there is text.
        let padding = padsMarkers && !isEmpty ? Int.random(in: 1...4, using: &random) : 1
        let width = marker.count + padding
        let aligned = String(repeating: " ", count: width)
        let inner = switch indent {
        case .aligned: outer + aligned
        case .fourSpaces: outer + (width > 4 ? aligned : "    ")
        case .tabs: outer + String(repeating: "\t", count: (width + 3) / 4)
        case .uneven: outer + aligned + String(repeating: " ", count: Int.random(in: 0...1, using: &random))
        }
        let start = outer + marker + String(repeating: " ", count: padding)
        if startsWithCode {
            lines.append(start + fence + ["", "swift"].randomElement(using: &random)!)
            addCode("y" + name, first: name, indent: inner)
        } else {
            let task = hasTasks ? ["", "[ ] ", "[x] "].randomElement(using: &random)! : ""
            if isEmpty {
                unnamed[lines.count] = name
            }
            let isTrimmed = isEmpty && !task.isEmpty && Bool.random(using: &random)
            lines.append(start + (isTrimmed ? String(task.dropLast()) : task) + (isEmpty ? "" : name))
        }
        let addsBlocks = Int.random(in: 0..<2, using: &random) == 0
        if addsBlocks, !isEmpty {
            addBlock(name, indent: inner, isBelowText: !startsWithCode, using: &random)
        }
        let hasChildren = depth < 3 && Bool.random(using: &random)
        if hasChildren {
            addList(depth: depth + 1, indent: inner, using: &random)
        }
        // A blank line right below an empty item ends it.
        if addsBlocks, hasChildren || !isEmpty, Bool.random(using: &random) {
            addBlock("z" + name, indent: inner, isBelowText: false, using: &random)
        }
    }

    /// Everything in a block of code but its first fence.
    private mutating func addCode(_ name: String, first: String, indent: String) {
        lines += [indent + first, indent + "\t- " + name + "k", "", indent + "  " + name + "e", indent + fence]
    }

    /// What a wrapped line can start with and still be text: a number that starts no list right below text, a bullet too
    /// far to the right, or a sign without a space.
    private static let startsOfWrappedLines = ["", "", "", "3. ", "9) ", "31. ", "    - ", "-"]

    private mutating func addBlock(_ name: String, indent: String, isBelowText: Bool, using random: inout SplitMix64) {
        let startOfWrapped = Self.startsOfWrappedLines.randomElement(using: &random)!
        let wrapped = startOfWrapped + name + "v"
        // Text right below an empty item would become a part of that one.
        let isBelowEmptyItem = unnamed[lines.count - 1] != nil
        switch Int.random(in: 0..<8, using: &random) {
        case 2 where isBelowEmptyItem, 3 where isBelowEmptyItem:
            break
        case 0:
            lines += ["", indent + name + "p", indent + wrapped, ""]
        case 1:
            lines += ["", indent + name + "p"]
        case 2:
            lines += [indent + (isBelowText ? wrapped : name + "v")]
        case 3:
            lines += [name + "l"]
        case 4:
            lines += ["", indent + fence]
            addCode(name, first: name + "f", indent: indent)
        case 5:
            lines += ["", indent + "    " + name + "c", "", indent + "    \t1. " + name + "k", ""]
        case 6:
            // Right below the text of a nested item, the first row would go on with that text.
            let isRightBelow = isBelowText && !isBelowEmptyItem && Bool.random(using: &random)
            lines += (isRightBelow ? [] : [""]) + [indent + "| \(name)t | \(name)x |", indent + "| --- | --- |", indent + "| \(name)u | \(name)y |", ""]
        default:
            lines += ["", indent + "> \(name)q", indent + "> - \(name)r", indent + "> - \(name)s", ""]
        }
    }
}

/// A list as the editor holds it. The second reader gets a name for each item without text, because it judges the item
/// that comes of it.
private struct ListDocument {
    var text: String
    var unnamed: [Int: String]
    let ending: String
    let usesTabs: Bool

    private var lines: [String] {
        text.components(separatedBy: ending)
    }

    func outline() throws -> Outline {
        var lines = lines
        for (line, name) in unnamed {
            lines[line] += lines[line].hasSuffix("]") ? " " + name : name
        }
        return try Outline(lines.joined(separator: "\n"), usesTabs: usesTabs)
    }

    var withLineFeeds: ListDocument {
        ListDocument(text: text.replacingOccurrences(of: ending, with: "\n"), unnamed: unnamed, ending: "\n", usesTabs: usesTabs)
    }

    /// Whether the empty items leave everything else what it is in `outline`, where they have text.
    func isReadAlikeWhileUnfinished(_ outline: Outline) throws -> Bool {
        var unfinished = self
        unfinished.unnamed = [:]
        let empty = Set(unnamed.values)
        return try unfinished.outline().shape == outline.shape.filter { !empty.contains($0.key) }
    }

    var endingProblems: [String] {
        let rest = lines.joined().utf16
        return rest.contains(0x0A) || rest.contains(0x0D) ? ["mixed line endings"] : []
    }

    /// From the end of one line to the end of another.
    func selection(from first: Int, to last: Int) -> MarkedText {
        let ends = [first, last].map { lines[...$0].joined(separator: ending).utf16.count }
        let range = NSRange(location: ends[0], length: ends[1] - ends[0])
        return MarkedText(text: text, selection: UTF16Range(nsRange: range)!)
    }

    /// From the end of a line to the start of a word further down.
    func selection(from first: Int, toStartOf name: String) -> MarkedText {
        let lower = selection(from: first, to: first).selection.lowerBound.rawValue
        let upper = (text as NSString).range(of: "\\b\(name)\\b", options: .regularExpression).location
        return MarkedText(text: text, selection: UTF16Range(nsRange: NSRange(location: lower, length: upper - lower))!)
    }

    /// The end of the line. In an item without text, any place behind its marker.
    func randomCaret(atTheEndOf line: Int, using random: inout SplitMix64) -> MarkedText {
        let behindMarker = lines[line].drop { !"-*+.)".contains($0) }.count - 1
        return caret(before: unnamed[line] == nil ? 0 : Int.random(in: 0...behindMarker, using: &random), unitsFromTheEndOf: line)
    }

    private func caret(before count: Int, unitsFromTheEndOf line: Int) -> MarkedText {
        selection(from: line, to: line).selecting(selection(from: line, to: line).selection.lowerBound.rawValue - count)
    }

    /// Every caret between the marks of the quotes and items that `line` starts with and its text.
    func carets(inTheBlanksOf line: Int) -> [MarkedText] {
        let units = Array(lines[line].utf16)
        let start = MarkdownLinePrefix(units).containers.prefix { $0.marker.isQuote }.last?.markerRange.upperBound ?? 0
        return (start...MarkdownLinePrefix.skipBlanks(in: units, from: start)).map {
            caret(before: units.count - $0, unitsFromTheEndOf: line)
        }
    }

    /// A caret behind the marker of a random line, in the blanks in front of its text or at its end. Right below text, a
    /// word in a blank line goes on with that text, so only other blank lines count.
    func randomCaretInAContainer(using random: inout SplitMix64) -> (line: Int, caret: MarkedText)? {
        let line = Int.random(in: 1..<lines.count, using: &random)
        let prefix = MarkdownLinePrefix(Array(lines[line].utf16))
        let isBlank = prefix.isContentBlank && prefix.itemIndex == nil
        let above = MarkdownLinePrefix(Array(lines[line - 1].utf16))
        let isBelowText = !above.isContentBlank || above.itemIndex != nil
        guard unnamed[line] == nil, isBlank ? !isBelowText : !ListLine.names(in: lines[line]).isEmpty else {
            return nil
        }
        let caret = if let item = prefix.containers.last, !item.marker.isQuote {
            caret(before: prefix.units.count - Int.random(in: item.markerRange.upperBound + 1...item.end, using: &random), unitsFromTheEndOf: line)
        } else {
            (carets(inTheBlanksOf: line) + [selection(from: line, to: line)]).randomElement(using: &random)!
        }
        return (line, caret)
    }

    func hasTable(rightBelow line: Int) -> Bool {
        lines.indices.contains(line + 2) && lines[line + 2].contains("| --- |")
    }

    func pressingReturn(_ start: MarkedText) -> MarkedText {
        start.assistant().insertNewline(selection: start.selection).map(start.applying) ?? start.typing(ending)
    }

    /// The document after an edit that added lines below `line`, with `word` typed at the caret.
    func typing(_ word: String, in end: MarkedText, linesAdded: Int, from line: Int) -> ListDocument {
        var result = self
        result.text = end.typing(word).text
        result.unnamed = Dictionary(uniqueKeysWithValues: unnamed.map { ($0.key > line ? $0.key + linesAdded : $0.key, $0.value) })
        return result
    }

    func caretLine(in end: MarkedText) -> Int {
        let above = (end.text as NSString).substring(to: end.selection.lowerBound.rawValue)
        return above.components(separatedBy: ending).count - 1
    }

    func lineCount(of end: MarkedText) -> Int {
        end.text.components(separatedBy: ending).count
    }
}

/// Every piece of text in a document with the items it is inside.
private struct Outline {
    struct Item {
        let name: String
        let path: [String]
        /// The line that holds the marker.
        let line: Int
    }

    struct Place: Equatable {
        var path: [String]
        let isCode: Bool
    }

    private struct Piece {
        let text: String
        let names: [String]
        /// Names of the items around it, outermost first. An item's own name comes last in its own path.
        var path: [String]
        /// What the reader counts for an item, whatever its marker says.
        var ordinal: Int?
        var list: Int?
        var isCode = false
        var isIndentedCode = false
        /// The paragraph or other block that it is part of.
        var block: Int?
        /// The line that holds its first name, or the marker of an item.
        var line = 0

        var item: String? {
            ordinal == nil ? nil : path.last
        }
    }

    static let quote = ">"

    private var lines: [ListLine]
    private var pieces: [Piece] = []

    init(_ markdown: String, usesTabs: Bool) throws {
        lines = markdown.components(separatedBy: "\n").map(ListLine.init)
        let text = try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full))
        var itemNames: [Int: String] = [:]
        for run in text.runs {
            var content = String(text[run.range].characters)
            let spaces = String(content.prefix { $0 == " " })
            if usesTabs, !spaces.isEmpty, content != spaces {
                // In an item that ends inside a tab, cmark gives every line of code too many spaces.
                content = content.dropFirst(spaces.count).replacingOccurrences(of: "\n" + spaces, with: "\n")
            }
            let names = ListLine.names(in: content)
            guard let name = names.first else {
                continue
            }
            var piece = Piece(text: content, names: names, path: [])
            let components = run.presentationIntent?.components ?? []
            piece.block = components.first?.identity
            for (depth, component) in components.enumerated() {
                if case .listItem(let count) = component.kind {
                    if itemNames[component.identity] == nil {
                        itemNames[component.identity] = name
                        piece.ordinal = count
                        piece.list = components[depth + 1].identity
                    }
                    piece.path.insert(itemNames[component.identity]!, at: 0)
                } else if component.kind == .blockQuote {
                    piece.path.insert(Self.quote, at: 0)
                } else if case .codeBlock = component.kind {
                    piece.isCode = true
                }
            }
            piece.line = lines.firstIndex { $0.names.contains(name) }!
            let isBelowFence = piece.isCode && piece.line > 0 && lines[piece.line - 1].isFence
            piece.isIndentedCode = piece.isCode && !isBelowFence
            if isBelowFence, piece.item != nil {
                piece.line -= 1
            }
            pieces.append(piece)
        }
    }

    /// The items in document order, without those in quotes inside the list.
    var items: [Item] {
        pieces.compactMap { piece in
            guard let name = piece.item, !piece.path.dropFirst().contains(Self.quote) else {
                return nil
            }
            return Item(name: name, path: piece.path, line: piece.line)
        }
    }

    /// What the second reader counts for the item on each line.
    var ordinals: [Int: Int] {
        Dictionary(pieces.compactMap { piece in piece.ordinal.map { (piece.line, $0) } }) { first, _ in first }
    }

    /// One item, or every item from one to another.
    func randomItems(several: Bool, using random: inout SplitMix64) -> [Item] {
        let items = items
        let ends = (0..<(several ? 2 : 1)).map { _ in Int.random(in: 0..<items.count, using: &random) }.sorted()
        return Array(items[ends[0]...ends[ends.count - 1]])
    }

    /// Where each name is.
    var places: [String: Place] {
        var places: [String: Place] = [:]
        for piece in pieces {
            for name in piece.names {
                places[name] = Place(path: piece.path, isCode: piece.isCode)
            }
        }
        return places
    }

    /// How deep each name is, and whether it is code and starts an item.
    var shape: [String: [Int]] {
        var shape: [String: [Int]] = [:]
        for piece in pieces {
            for name in piece.names {
                shape[name] = [piece.path.count, piece.isCode ? 1 : 0, piece.item != nil && name == piece.names[0] ? 1 : 0]
            }
        }
        return shape
    }

    var codeLines: [(name: String, line: Int, isIndented: Bool)] {
        pieces.filter(\.isCode).flatMap { piece in
            piece.names.map { name in (name, lines.firstIndex { $0.names.contains(name) }!, piece.isIndentedCode) }
        }
    }

    /// Lines of code and fences, without those that start an item.
    var linesOfCode: [Int] {
        codeLines.map(\.line) + lines.indices.filter { lines[$0].isFence && !lines[$0].text.contains(" ") && lines[$0].number.isEmpty }
    }

    var namedLines: [(name: String, line: Int)] {
        lines.enumerated().compactMap { index, line in line.names.first.map { ($0, index) } }
    }

    /// Names on the lines that go on with the text of `item`.
    func wrappedNames(of item: Item) -> [String] {
        let first = pieces.first { $0.item == item.name }!
        return pieces.filter { $0.block == first.block }.flatMap(\.names).filter { !lines[item.line].names.contains($0) }
    }

    func differences(from expected: [String: Place]) -> [String] {
        let places = places
        return expected.sorted { $0.key < $1.key }.compactMap { name, place in
            guard let actual = places[name] else {
                return "\(name) is gone"
            }
            return actual == place ? nil : "\(name) is in \(actual.path)\(actual.isCode ? " as code" : ""), not in \(place.path)"
        }
    }

    var lineCount: Int {
        lines.count
    }

    /// Only good for comparing lines after that.
    func withoutLine(_ line: Int) -> Outline {
        var result = self
        result.lines.remove(at: line)
        return result
    }

    func replacingLines(_ range: Range<Int>, withLine line: Int, of other: Outline) -> Outline {
        var result = self
        result.lines.replaceSubrange(range, with: [other.lines[line]])
        return result
    }

    /// How many digits the numbers have, without the line of the typed word.
    var numberWidths: [Int] {
        lines.filter { $0.names != ["n0"] }.map(\.number.count)
    }

    func numberWidth(on line: Int) -> Int {
        lines[line].number.count
    }

    /// Lines of `after` that changed without a longer or shorter number as the reason. Lines in `moved` may move, and
    /// items next to `removed` may go left.
    func lineProblems(in after: Outline, contentOf moved: String? = nil, nextTo removed: String? = nil) -> [String] {
        let sameText = lines.count == after.lines.count && zip(lines, after.lines).allSatisfy { old, new in
            old.text == new.text || removed != nil && new.isMovedMarker(of: old)
        }
        guard sameText else {
            return ["the text of a line changed"]
        }
        var result = ShiftedOutline(before: self, selected: removed.map { [$0] } ?? [])
        if let moved {
            result.takenOver.formUnion(pieces.indices.filter { pieces[$0].path.contains(moved) && pieces[$0].item != moved })
        }
        return result.lineProblems(in: after, mayMove: result.piecesThatMayMove(in: after))
    }

    func numberProblems(in after: Outline) -> [String] {
        ShiftedOutline(before: self, selected: []).numberProblems(in: after)
    }

    /// What the specification asks for, worked out on the tree instead of the text.
    func shifted(_ direction: ListShiftDirection, items: [String]) -> ShiftedOutline {
        var result = ShiftedOutline(before: self, selected: items)
        var held: Set<String> = []
        for item in items {
            let start = pieces.firstIndex { $0.item == item }!
            let path = result.paths[start]
            guard result.moved.isDisjoint(with: pieces[start].path) else {
                continue
            }
            let level = path.count - 1
            switch direction {
            case .indent:
                let above = start > 0 ? result.paths[start - 1] : []
                let isBelowSibling = above.count > level && above[..<level] == path[..<level]
                guard isBelowSibling, above[level] != Self.quote, !held.contains(above[level]) else {
                    held.insert(item)
                    if result.moved.isEmpty, held.count == 1 {
                        return result
                    }
                    continue
                }
                for index in start..<pieces.count where result.paths[index].contains(item) {
                    result.paths[index].insert(above[level], at: level)
                }
            case .outdent:
                guard level > 0, path[level - 1] != Self.quote else {
                    continue
                }
                for index in start..<pieces.count where result.paths[index].starts(with: path[..<level]) {
                    if result.paths[index].contains(item) {
                        result.paths[index].remove(at: level - 1)
                    } else {
                        result.paths[index][level - 1] = item
                        result.takenOver.insert(index)
                    }
                }
            }
            result.moved.insert(item)
        }
        return result
    }

    /// Whether every numbered item says 1, in a list that is long enough to tell.
    private var repeatsNumbers: Bool {
        let numbered = pieces.filter { number(of: $0) != nil }
        return numbered.contains { $0.ordinal != 1 } && numbered.allSatisfy { number(of: $0) == 1 }
    }

    /// The number written in front of an item.
    private func number(of piece: Piece) -> Int? {
        piece.item == nil ? nil : Int(lines[piece.line].number)
    }

    /// Where the pieces of an `Outline` belong after some of its items moved.
    struct ShiftedOutline {
        fileprivate let before: Outline
        fileprivate let selected: [String]
        fileprivate var paths: [[String]]
        fileprivate var moved: Set<String> = []
        /// Indexes of the pieces that a moved item takes over from its old parent.
        fileprivate var takenOver: Set<Int> = []

        fileprivate init(before: Outline, selected: [String]) {
            self.before = before
            self.selected = selected
            paths = before.pieces.map(\.path)
        }

        func problems(in after: Outline) -> [String] {
            guard before.lines.map(\.text) == after.lines.map(\.text) else {
                return ["the text of a line changed"]
            }
            let mayMove = piecesThatMayMove(in: after)
            return lineProblems(in: after, mayMove: mayMove) + placeProblems(in: after, mayMove: mayMove)
                + numberProblems(in: after)
        }

        /// Items below text that is inside another item now, because it kept its line. That text parted two lists, and
        /// the one below it is not the list of the moved item, so it keeps its lines as well.
        private func itemsBelowTextTakenIn(in after: Outline) -> Set<String> {
            var levels: Set<[String]> = []
            var items: Set<String> = []
            for (piece, newPath) in zip(before.pieces, paths) {
                if let item = piece.item {
                    if levels.contains(piece.path.dropLast()) || levels.contains(newPath.dropLast()) {
                        items.insert(item)
                    }
                } else if after.pieces.contains(where: {
                    $0.names.contains(piece.names[0]) && $0.path.count > newPath.count
                }) {
                    // A quote below a list parts it from the next one as well.
                    var level = piece.path
                    levels.insert(level)
                    while level.last == Outline.quote {
                        level.removeLast()
                        levels.insert(level)
                    }
                }
            }
            return items
        }

        /// Everything in a moved item, what it takes over, and everything in an item whose number got longer or
        /// shorter. An item next to a moved one can go left, so that it does not end up inside.
        fileprivate func piecesThatMayMove(in after: Outline) -> Set<Int> {
            var movers = moved
            var levels: Set<ArraySlice<String>> = []
            for (piece, newPath) in zip(before.pieces, paths) {
                if let item = piece.item, selected.contains(item) {
                    levels.formUnion([piece.path.dropLast(), newPath.dropLast()])
                }
            }
            for piece in before.pieces {
                guard let item = piece.item else {
                    continue
                }
                let old = before.lines[piece.line]
                let new = after.lines[piece.line]
                let isNextToSelected = levels.contains(piece.path.dropLast())
                if old.number.count != new.number.count || isNextToSelected && new.width < old.width {
                    movers.insert(item)
                }
            }
            return takenOver.union(before.pieces.indices.filter { !movers.isDisjoint(with: before.pieces[$0].path) })
        }

        fileprivate func lineProblems(in after: Outline, mayMove: Set<Int>) -> [String] {
            var pieceOfName: [String: Int] = [:]
            for (index, piece) in before.pieces.enumerated() {
                for name in piece.names {
                    pieceOfName[name] = index
                }
            }
            func piece(on line: Int) -> Int? {
                before.lines[line].names.first.flatMap { pieceOfName[$0] }
            }
            var problems: [String] = []
            var isInFence = false
            for (index, (old, new)) in zip(before.lines, after.lines).enumerated() {
                if old.isFence {
                    isInFence.toggle()
                }
                let above = (0...index).last { piece(on: $0) != nil }.flatMap(piece)
                let below = (index..<before.lines.count).first { piece(on: $0) != nil }.flatMap(piece)
                let mayChange: Bool
                if old.isBlank {
                    mayChange = above == below && above.map(mayMove.contains) == true
                } else {
                    mayChange = (old.isFence && isInFence ? below : above).map(mayMove.contains) == true
                }
                if !mayChange, old.indent != new.indent {
                    problems.append("line \(index + 1) is outside the moved items, but its indentation changed")
                }
            }
            return problems
        }

        private func placeProblems(in after: Outline, mayMove: Set<Int>) -> [String] {
            var ignored: Set<String> = []
            let belowTextTakenIn = itemsBelowTextTakenIn(in: after)
            for (index, piece) in before.pieces.enumerated() {
                // Text outside keeps its line, even where an item that is now above it takes it in.
                let isInAnotherList = !belowTextTakenIn.isDisjoint(with: piece.path)
                if !mayMove.contains(index), piece.item == nil || isInAnotherList {
                    ignored.formUnion(piece.names)
                }
                // Code has a place right below a list only while the last item there has a wide marker, and two
                // blocks of code in a row are one.
                if piece.isIndentedCode, index > 0, before.pieces[index - 1].path.count > piece.path.count {
                    ignored.formUnion(piece.names)
                    if before.pieces[index - 1].isIndentedCode {
                        ignored.formUnion(before.pieces[index - 1].names)
                    }
                }
            }
            let expected = zip(before.pieces, paths).filter { !ignored.contains($0.0.names[0]) }
            let actual = after.pieces.filter { !ignored.contains($0.names[0]) }
            guard expected.map(\.0.text) == actual.map(\.text) else {
                let changed = zip(expected, actual).first { $0.0.text != $1.text }
                return [changed.map { "\($0.0.text.debugDescription) became \($1.text.debugDescription)" } ?? "text is missing"]
            }
            return zip(expected, actual).filter { $0.1 != $1.path }.map { expected, actual in
                "\(actual.text.debugDescription) is in \(actual.path), not in \(expected.1)"
            }
        }

        fileprivate func numberProblems(in after: Outline) -> [String] {
            var problems: [String] = []
            let countedBefore = before.pieces.allSatisfy { before.number(of: $0) == nil || before.number(of: $0) == $0.ordinal }
            for piece in after.pieces {
                guard let number = after.number(of: piece) else {
                    continue
                }
                if countedBefore, number != piece.ordinal {
                    problems.append("\(piece.text) has number \(number), not \(piece.ordinal!)")
                }
                // A list that had one item does not tell how it counts.
                let oldLists = after.pieces.filter { $0.list == piece.list }.compactMap { other in
                    before.pieces.first { $0.item == other.item && $0.path == other.path }?.list
                }
                if before.repeatsNumbers, number != 1, Set(oldLists).count < oldLists.count {
                    problems.append("\(piece.text) has number \(number), not 1")
                }
            }
            return problems
        }
    }
}

/// Where everything belongs after Return at the end of `item`.
private struct ReturnedOutline {
    private static let word = "n0"

    let before: Outline
    let document: ListDocument
    let item: Outline.Item

    func problems(after end: MarkedText) throws -> [String] {
        let parent = Array(item.path.dropLast())
        let isEmpty = document.unnamed[item.line] != nil
        let isNested = parent.last.map { $0 != Outline.quote } ?? false
        // In the middle of the text or right above a table, the children go with the second half.
        let hasChildren = before.items.contains { $0.path.dropLast() == item.path }
            && before.wrappedNames(of: item).isEmpty && !document.hasTable(rightBelow: item.line)
        let hasSiblingBelow = before.items.contains { $0.line > item.line && $0.path.dropLast() == parent }
        let caretLine = document.caretLine(in: end)
        let added = document.lineCount(of: end) - document.lineCount(of: MarkedText(text: document.text, selection: .zero))

        guard isEmpty, !hasChildren else {
            return try problemsWithNewLine(at: caretLine, added: added, hasChildren: hasChildren, after: end)
        }
        guard isNested else {
            return try problemsWithListEnded(at: caretLine, added: added, after: end)
        }
        if hasSiblingBelow {
            return try problemsWithItemRemoved(at: caretLine, added: added, after: end)
        }
        let moved = try withoutItem(typing: item.name, linesAdded: added, after: end)
        return try moved.endingProblems + before.shifted(.outdent, items: [item.name]).problems(in: moved.outline())
    }

    private func problemsWithNewLine(at line: Int, added: Int, hasChildren: Bool, after end: MarkedText) throws -> [String] {
        guard added == 1 else {
            return ["\(added) new lines"]
        }
        let typed = document.typing(Self.word, in: end, linesAdded: added, from: item.line)
        let after = try typed.outline()
        var expected = before.places
        var movesContent = false
        if expected[item.name]!.isCode {
            // The first word in an item is its name.
            for (name, place) in expected {
                expected[name]!.path = place.path.map { $0 == item.name ? Self.word : $0 }
            }
            expected[Self.word] = expected[item.name]
        } else if hasChildren {
            expected[Self.word] = Outline.Place(path: item.path + [Self.word], isCode: false)
        } else {
            expected[Self.word] = Outline.Place(path: item.path.dropLast() + [Self.word], isCode: false)
            for (name, place) in expected where name != item.name && place.path.contains(item.name) {
                expected[name]!.path = place.path.map { $0 == item.name ? Self.word : $0 }
            }
            movesContent = after.numberWidth(on: line) > before.numberWidth(on: item.line)
        }
        var problems: [String] = []
        if hasChildren, !before.places[item.name]!.isCode, after.numberWidths == before.numberWidths {
            let again = document.pressingReturn(end)
            problems = again.text == document.text ? [] : ["a second Return gives\n" + again.marked]
        }
        return problems + typed.endingProblems + after.differences(from: expected)
            + before.lineProblems(in: after.withoutLine(line), contentOf: movesContent ? item.name : nil)
            + before.numberProblems(in: after)
    }

    private func problemsWithListEnded(at line: Int, added: Int, after end: MarkedText) throws -> [String] {
        // A blank line above the caret, below it, or both.
        guard (item.line...item.line + 1).contains(line), (line...line + 1).contains(item.line + added) else {
            return ["\(added) new lines, caret on line \(line)"]
        }
        let typed = try withoutItem(typing: Self.word, linesAdded: added, after: end).outline()
        let parent = Array(item.path.dropLast())
        var problems: [String] = []
        if let place = typed.places[Self.word], place.path != parent {
            problems.append("new text is in \(place.path), not in \(parent)")
        }
        problems += typed.differences(from: placesWithoutItem)
        let left = try withoutItem(typing: "", linesAdded: added, after: end)
        let after = try left.outline()
        // Indented text below a list can belong to the item above, whose marker is narrower, until something is typed here.
        let expected = placesWithoutItem.filter { $0.value.path != parent || typed.places[$0.key] != $0.value }
        return problems + left.endingProblems + after.differences(from: expected)
            + before.lineProblems(in: after.replacingLines(item.line..<item.line + added + 1, withLine: item.line, of: before), nextTo: item.name)
    }

    private func problemsWithItemRemoved(at line: Int, added: Int, after end: MarkedText) throws -> [String] {
        guard added == -1, line == item.line - 1 else {
            return ["\(added) new lines, caret on line \(line)"]
        }
        let left = try withoutItem(typing: "", linesAdded: added, after: end)
        let after = try left.outline()
        let caretProblems = left.selection(from: line, to: line).selection == end.selection ? [] : ["the caret is not at the end of the line"]
        return caretProblems + left.endingProblems + after.differences(from: placesWithoutItem)
            + before.lineProblems(in: after.replacingLines(item.line..<item.line, withLine: item.line, of: before), nextTo: item.name)
            + before.numberProblems(in: after)
    }

    private func withoutItem(typing word: String, linesAdded: Int, after end: MarkedText) throws -> ListDocument {
        var document = document
        document.unnamed[item.line] = nil
        return document.typing(word, in: end, linesAdded: linesAdded, from: item.line)
    }

    /// What was in the item besides its children has no place of its own any more.
    private var placesWithoutItem: [String: Outline.Place] {
        before.places.filter { !$0.value.path.contains(item.name) }
    }
}

/// A line taken apart: `  12. text` has an indent, a number and the rest.
private struct ListLine {
    let indent: Substring
    let number: Substring
    let text: Substring
    let names: [String]

    init(_ line: String) {
        indent = line.prefix { " \t>".contains($0) }
        let rest = line.dropFirst(indent.count)
        let digits = rest.prefix(while: \.isNumber)
        names = Self.names(in: line)
        let isWrapped = names.first?.hasSuffix("v") == true
        let isMarker = !isWrapped && [".", ")"].contains(rest.dropFirst(digits.count).first)
        number = isMarker ? digits : ""
        text = isMarker ? rest.dropFirst(digits.count) : rest
    }

    var width: Int {
        MarkdownListItem.columnWidth(of: Array(indent.utf16)[...])
    }

    var isBlank: Bool {
        text.isEmpty
    }

    /// Whether only the marker went left, and the text behind it is where it was.
    func isMovedMarker(of old: ListLine) -> Bool {
        let added = String(repeating: " ", count: max(0, old.width - width))
        return number == old.number && String(text) == old.text.prefix(1) + added + old.text.dropFirst()
    }

    var isFence: Bool {
        let content = text.drop { "-*+.) ".contains($0) }
        return content.hasPrefix("```") || content.hasPrefix("~~~")
    }

    static func names(in text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0 == "after" || $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter) }
    }
}

private extension MarkedText {
    var marked: String {
        String(description.dropFirst().dropLast()).replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "⇥")
    }
}
