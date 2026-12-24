import XCTest
@testable import GalleyCore

/// Judges Tab and Shift+Tab by what a second Markdown reader (cmark-gfm, through Foundation) says about who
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

    /// `GALLEY_LIST_SEEDS=0-2999` runs other seeds, one random list each.
    func testEveryItemKeepsItsPlaceInRandomLists() throws {
        var seeds: ClosedRange<UInt64> = 0...149
        if let range = ProcessInfo.processInfo.environment["GALLEY_LIST_SEEDS"] {
            let bounds = range.split(separator: "-").compactMap { UInt64($0) }
            seeds = bounds[0]...bounds[1]
        }
        var presses = 0
        var edits = 0
        var failures: [String] = []
        for seed in seeds {
            var random = SplitMix64(seed: seed)
            let list = RandomList(using: &random)
            let before = try Outline(list.text, usesTabs: list.usesTabs)
            // Some lists come out as something else than they were meant to be, such as `- - a`.
            guard before.items.filter(list.names.contains) == list.names else {
                continue
            }
            for start in [list.caret(using: &random), list.selection(using: &random)] {
                for direction in [ListShiftDirection.indent, .outdent] {
                    presses += 1
                    var end = start
                    if case .edit(let plan) = start.assistant().shiftListItems(direction, selection: start.selection) {
                        end = start.applying(plan)
                        edits += 1
                    }
                    let expected = before.shifted(direction, items: list.names(in: start.selection, among: before.items))
                    let problems = try expected.problems(in: Outline(end.text, usesTabs: list.usesTabs), before: before)
                    if !problems.isEmpty {
                        failures.append(
                            "seed \(seed), \(direction)\n\(start.marked)\n-->\n\(end.marked)\n" + problems.joined(separator: "\n")
                        )
                    }
                }
            }
        }
        print("[ListStructureOracleTests] \(presses) presses, \(edits) edits, \(failures.count) wrong")
        XCTAssertGreaterThan(edits, seeds.count)
        for failure in failures.sorted(by: { $0.count < $1.count }).prefix(5) {
            XCTFail(failure)
        }
        XCTAssertEqual(failures.count, 0)
    }
}

/// A document with one list in it. Every piece of text has a name of its own, and an item's name starts with `w`.
private struct RandomList {
    private enum Indent: CaseIterable {
        case aligned, fourSpaces, tabs, uneven
    }

    private(set) var names: [String] = []
    private var lines: [String] = []
    private let quote: String
    private let indent: Indent
    private let repeatsNumbers: Bool

    init(using random: inout SplitMix64) {
        quote = Int.random(in: 0..<5, using: &random) == 0 ? "> " : ""
        indent = Indent.allCases.randomElement(using: &random)!
        repeatsNumbers = Int.random(in: 0..<5, using: &random) == 0
        addList(depth: 0, indent: "", using: &random)
        if Bool.random(using: &random) {
            lines += ["", "after"]
        }
        lines = lines.map { ($0.isEmpty ? quote.trimmingCharacters(in: .whitespaces) : quote) + $0 }
    }

    var usesTabs: Bool {
        indent == .tabs
    }

    var text: String {
        lines.joined(separator: "\n") + "\n"
    }

    private mutating func addList(depth: Int, indent outer: String, using random: inout SplitMix64) {
        let isNumbered = Bool.random(using: &random)
        let bullet = ["-", "*", "+"].randomElement(using: &random)!
        let isAfterBlank = lines.last?.isEmpty ?? true
        // Right below text, a list that starts with another number is more text.
        let first = repeatsNumbers || !isAfterBlank ? 1 : [1, 1, 7, 8, 9, 98].randomElement(using: &random)!
        for index in 0..<Int.random(in: 1...4, using: &random) {
            let marker = isNumbered ? "\(repeatsNumbers ? first : first + index)." : bullet
            addItem(marker: marker, depth: depth, indent: outer, using: &random)
        }
    }

    private mutating func addItem(marker: String, depth: Int, indent outer: String, using random: inout SplitMix64) {
        let name = "w\(names.count)"
        names.append(name)
        let aligned = String(repeating: " ", count: marker.count + 1)
        let inner = switch indent {
        case .aligned: outer + aligned
        case .fourSpaces: outer + (marker.count > 3 ? aligned : "    ")
        case .tabs: outer + (marker.count > 3 ? "\t\t" : "\t")
        case .uneven: outer + aligned + String(repeating: " ", count: Int.random(in: 0...1, using: &random))
        }
        lines.append(outer + marker + " " + name)
        let addsBlocks = Int.random(in: 0..<2, using: &random) == 0
        if addsBlocks {
            addBlock(name, indent: inner, using: &random)
        }
        if depth < 3, Bool.random(using: &random) {
            addList(depth: depth + 1, indent: inner, using: &random)
        }
        if addsBlocks, Bool.random(using: &random) {
            addBlock("z" + name, indent: inner, using: &random)
        }
    }

    private mutating func addBlock(_ name: String, indent: String, using random: inout SplitMix64) {
        var kind = Int.random(in: 0..<8, using: &random)
        if kind == 5, name.hasPrefix("z"), lines.contains(where: { $0.contains("100. ") }) {
            // Only a marker of five columns lets indented code follow the list in it. Once that item is gone there
            // is no column left at which this is still code.
            kind = 4
        }
        switch kind {
        case 0:
            lines += ["", indent + name + "p", indent + name + "v", ""]
        case 1:
            lines += ["", indent + name + "p"]
        case 2:
            lines += [indent + name + "v"]
        case 3:
            lines += [name + "l"]
        case 4:
            lines += ["", indent + "```", indent + name + "f", indent + "\t- " + name + "k", "", indent + "  two", indent + "```"]
        case 5:
            lines += ["", indent + "    " + name + "c", indent + "    \t1. " + name + "k", ""]
        case 6:
            lines += ["", indent + "| \(name)t | \(name)x |", indent + "| --- | --- |", indent + "| \(name)u | \(name)y |", ""]
        default:
            lines += ["", indent + "> \(name)q", indent + "> - \(name)r", indent + "> - \(name)s", ""]
        }
    }

    private func range(of name: String) -> NSRange {
        (text as NSString).range(of: " \(name)\n")
    }

    func caret(using random: inout SplitMix64) -> MarkedText {
        let caret = range(of: names.randomElement(using: &random)!).location + 2
        return MarkedText(text: text, selection: UTF16Range(nsRange: NSRange(location: caret, length: 0))!)
    }

    func selection(using random: inout SplitMix64) -> MarkedText {
        let ends = (0..<2).map { _ in range(of: names.randomElement(using: &random)!).location + 2 }.sorted()
        return MarkedText(text: text, selection: UTF16Range(nsRange: NSRange(location: ends[0], length: ends[1] - ends[0]))!)
    }

    func names(in selection: UTF16Range, among items: [String]) -> [String] {
        items.filter {
            let caret = range(of: $0).location + 2
            return selection.lowerBound.rawValue <= caret && caret <= selection.upperBound.rawValue
        }
    }
}

/// Every piece of text in a document with the items it is inside.
private struct Outline {
    fileprivate struct Piece {
        let text: String
        /// Names of the items around it, outermost first. An item's own name comes last in its own path.
        var path: [String]
        /// What the reader counts for an item, whatever its marker says.
        var ordinal: Int?
        var list: Int?
        var line: Substring
    }

    private static let quote = ">"

    private var pieces: [Piece] = []

    init(_ markdown: String, usesTabs: Bool) throws {
        let text = try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full))
        let lines = markdown.split(separator: "\n")
        var names: [Int: String] = [:]
        for run in text.runs {
            var content = String(text[run.range].characters)
            let spaces = String(content.prefix { $0 == " " })
            if usesTabs, !spaces.isEmpty, content != spaces {
                // In an item that ends inside a tab, cmark gives every line of code too many spaces.
                content = content.dropFirst(spaces.count).replacingOccurrences(of: "\n" + spaces, with: "\n")
            }
            let word = String(content.prefix { $0.isLetter || $0.isNumber })
            var ordinal: Int?
            var list: Int?
            var path: [String] = []
            for component in run.presentationIntent?.components ?? [] {
                if case .listItem(let count) = component.kind {
                    if names[component.identity] == nil {
                        names[component.identity] = word
                        ordinal = count
                    }
                    path.insert(names[component.identity]!, at: 0)
                } else if ordinal != nil, list == nil, component.kind == .orderedList {
                    list = component.identity
                } else if component.kind == .blockQuote {
                    path.insert(Self.quote, at: 0)
                }
            }
            let line = lines.first { $0.split(whereSeparator: \.isWhitespace).contains(Substring(word)) }
            pieces.append(Piece(text: content, path: path, ordinal: ordinal, list: list, line: line ?? ""))
        }
    }

    /// The items in document order, without those in quotes inside the list.
    var items: [String] {
        pieces.filter { $0.ordinal != nil && !$0.path.dropFirst().contains(Self.quote) }.map { $0.path.last! }
    }

    /// What the specification asks for, worked out on the tree instead of the text.
    func shifted(_ direction: ListShiftDirection, items: [String]) -> Outline {
        var result = self
        var moved: Set<String> = []
        var held: Set<String> = []
        for item in items {
            let start = result.pieces.firstIndex { $0.ordinal != nil && $0.path.last == item }!
            let path = result.pieces[start].path
            guard moved.isDisjoint(with: pieces.first { $0.ordinal != nil && $0.path.last == item }!.path) else {
                continue
            }
            let level = path.count - 1
            switch direction {
            case .indent:
                let above = start > 0 ? result.pieces[start - 1].path : []
                let isBelowSibling = above.count > level && above[..<level] == path[..<level]
                guard isBelowSibling, above[level] != Self.quote, !held.contains(above[level]) else {
                    held.insert(item)
                    if moved.isEmpty, held.count == 1 {
                        return self
                    }
                    continue
                }
                for index in start..<result.pieces.count where result.pieces[index].path.contains(item) {
                    result.pieces[index].path.insert(above[level], at: level)
                }
            case .outdent:
                guard level > 0, path[level - 1] != Self.quote else {
                    continue
                }
                for index in start..<result.pieces.count where result.pieces[index].path.starts(with: path[..<level]) {
                    if result.pieces[index].path.contains(item) {
                        result.pieces[index].path.remove(at: level - 1)
                    } else {
                        result.pieces[index].path[level - 1] = item
                    }
                }
            }
            moved.insert(item)
        }
        return result
    }

    func problems(in actual: Outline, before: Outline) -> [String] {
        guard pieces.map(\.text) == actual.pieces.map(\.text) else {
            let changed = zip(pieces, actual.pieces).first { $0.text != $1.text }
            return ["text changed: \(changed.map { "\($0.text.debugDescription) to \($1.text.debugDescription)" } ?? "count")"]
        }
        var problems: [String] = []
        for (expected, actual) in zip(pieces, actual.pieces) where expected.path != actual.path {
            problems.append("\(expected.text.debugDescription) is in \(actual.path), not in \(expected.path)")
        }
        let countedBefore = before.pieces.allSatisfy { $0.number == nil || $0.number == $0.ordinal }
        for piece in actual.pieces {
            if let number = piece.number, number != piece.ordinal, countedBefore {
                problems.append("\(piece.text) has number \(number), not \(piece.ordinal!)")
            }
            // A list that had one item does not tell how it counts.
            let siblings = zip(before.pieces, actual.pieces).count { old, new in
                old.path == new.path && new.number != nil && new.list == piece.list
            }
            if let number = piece.number, before.repeatsNumbers, number != 1, siblings > 1 {
                problems.append("\(piece.text) has number \(number), not 1")
            }
        }
        // One of these can move to the margin without a change of place.
        var indentedAtTheTop: Set<String> = []
        for piece in before.pieces where piece.ordinal != nil {
            let isQuoted = piece.path[0] == Self.quote
            let indent = isQuoted ? piece.line.dropFirst(2) : piece.line
            if piece.path.count == (isQuoted ? 2 : 1), indent.first?.isWhitespace == true {
                indentedAtTheTop.insert(piece.path.last!)
            }
        }
        // Items that keep their place, in items whose number keeps its length, keep their line.
        var widened: Set<String> = []
        for (old, new) in zip(before.pieces, actual.pieces) where old.ordinal != nil {
            if old.numberLength != new.numberLength {
                widened.insert(old.path.last!)
            }
        }
        let mayMove = widened.union(indentedAtTheTop)
        for (old, new) in zip(before.pieces, actual.pieces) where old.path == new.path && !old.line.isEmpty {
            if mayMove.isDisjoint(with: old.path), old.lineWithoutNumber != new.lineWithoutNumber {
                problems.append("line changed from \(old.line.debugDescription) to \(new.line.debugDescription)")
            }
        }
        return problems
    }

    /// Whether every numbered item says 1, in a list that is long enough to tell.
    private var repeatsNumbers: Bool {
        let numbered = pieces.filter { $0.number != nil }
        return numbered.contains { $0.ordinal != 1 } && numbered.allSatisfy { $0.number == 1 }
    }
}

private extension Outline.Piece {
    /// The number written in front of an item.
    var number: Int? {
        ordinal == nil ? nil : Int(line.drop { !$0.isNumber && $0 != "w" }.prefix { $0.isNumber })
    }

    var numberLength: Int {
        number.map { String($0).count } ?? 0
    }

    var lineWithoutNumber: String {
        number == nil ? String(line) : String(line.prefix { !$0.isNumber } + line.drop { !$0.isNumber }.drop { $0.isNumber })
    }
}

private extension MarkedText {
    var marked: String {
        String(description.dropFirst().dropLast()).replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "⇥")
    }
}
