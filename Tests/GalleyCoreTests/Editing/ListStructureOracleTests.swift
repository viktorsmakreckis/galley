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

    /// Up to three moves in a row on random lists. `GALLEY_LIST_SEEDS=0-2999` runs other seeds, one list each.
    func testEveryItemKeepsItsPlaceInRandomLists() throws {
        var seeds: ClosedRange<UInt64> = 0...199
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
            let original = try Outline(list.text, usesTabs: list.usesTabs)
            // Some lists come out as something else than they were meant to be, such as `- - a`.
            guard original.items.filter(list.names.contains) == list.names else {
                continue
            }
            for selectsSeveral in [false, true] {
                for first in [ListShiftDirection.indent, .outdent] {
                    var before = original
                    var direction = first
                    for _ in 0..<3 {
                        let start = before.selection(ofSeveral: selectsSeveral, using: &random)
                        presses += 1
                        var end = start
                        if case .edit(let plan) = start.assistant().shiftListItems(direction, selection: start.selection) {
                            end = start.applying(plan)
                            edits += 1
                        }
                        let after = try Outline(end.text, usesTabs: list.usesTabs)
                        let problems = before.shifted(direction, items: before.items(in: start.selection)).problems(in: after)
                        guard problems.isEmpty else {
                            failures.append(
                                "seed \(seed), \(direction)\n\(start.marked)\n-->\n\(end.marked)\n"
                                    + problems.joined(separator: "\n")
                            )
                            break
                        }
                        before = after
                        direction = Bool.random(using: &random) ? .indent : .outdent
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

/// A document with lists in it. Every piece of text has a name of its own, and an item's name is `w` and a number.
private struct RandomList {
    private enum Indent: CaseIterable {
        case aligned, fourSpaces, tabs, uneven
    }

    private(set) var names: [String] = []
    private var lines: [String] = []
    private let quote: String
    private let indent: Indent
    private let repeatsNumbers: Bool
    private let delimiter: String
    private let fence: String
    private let hasTasks: Bool
    private let padsMarkers: Bool
    private let hasItemsThatStartWithCode: Bool

    init(using random: inout SplitMix64) {
        func oneIn(_ count: Int) -> Bool {
            Int.random(in: 0..<count, using: &random) == 0
        }
        quote = oneIn(5) ? "> " : ""
        indent = Indent.allCases.randomElement(using: &random)!
        repeatsNumbers = oneIn(5)
        delimiter = oneIn(4) ? ")" : "."
        fence = oneIn(3) ? "~~~" : "```"
        hasTasks = oneIn(4)
        padsMarkers = indent != .tabs && oneIn(4)
        hasItemsThatStartWithCode = oneIn(3)
        let spacesInBlankLines = oneIn(3)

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
                return quote + line
            }
            let blanks = spacesInBlankLines ? ["", " ", "   ", "      ", "\t"].randomElement(using: &random)! : ""
            return blanks.isEmpty ? quote.trimmingCharacters(in: .whitespaces) : quote + blanks
        }
    }

    var usesTabs: Bool {
        indent == .tabs
    }

    var text: String {
        lines.joined(separator: "\n") + "\n"
    }

    private mutating func addList(depth: Int, indent outer: String, using random: inout SplitMix64) {
        var isNumbered = Bool.random(using: &random)
        let bullet = ["-", "*", "+"].randomElement(using: &random)!
        for part in 0..<(Int.random(in: 0..<4, using: &random) == 0 ? 2 : 1) {
            let isAfterBlank = lines.last?.isEmpty ?? true
            // Right below text, a list that starts with another number is more text.
            let starts = [1, 1, 7, 8, 9, 98, 99]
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
        let padding = padsMarkers ? Int.random(in: 1...4, using: &random) : 1
        let width = marker.count + padding
        let aligned = String(repeating: " ", count: width)
        let inner = switch indent {
        case .aligned: outer + aligned
        case .fourSpaces: outer + (width > 4 ? aligned : "    ")
        case .tabs: outer + (width > 4 ? "\t\t" : "\t")
        case .uneven: outer + aligned + String(repeating: " ", count: Int.random(in: 0...1, using: &random))
        }
        let start = outer + marker + String(repeating: " ", count: padding)
        if hasItemsThatStartWithCode, Int.random(in: 0..<3, using: &random) == 0 {
            lines.append(start + fence + ["", "swift"].randomElement(using: &random)!)
            addCode("y" + name, first: name, indent: inner)
        } else {
            let task = hasTasks ? ["", "[ ] ", "[x] "].randomElement(using: &random)! : ""
            lines.append(start + task + name)
        }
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

    /// Everything in a block of code but its first fence.
    private mutating func addCode(_ name: String, first: String, indent: String) {
        lines += [indent + first, indent + "\t- " + name + "k", "", indent + "  " + name + "e", indent + fence]
    }

    private mutating func addBlock(_ name: String, indent: String, using random: inout SplitMix64) {
        switch Int.random(in: 0..<8, using: &random) {
        case 0:
            lines += ["", indent + name + "p", indent + name + "v", ""]
        case 1:
            lines += ["", indent + name + "p"]
        case 2:
            lines += [indent + name + "v"]
        case 3:
            lines += [name + "l"]
        case 4:
            lines += ["", indent + fence]
            addCode(name, first: name + "f", indent: indent)
        case 5:
            lines += ["", indent + "    " + name + "c", "", indent + "    \t1. " + name + "k", ""]
        case 6:
            lines += ["", indent + "| \(name)t | \(name)x |", indent + "| --- | --- |", indent + "| \(name)u | \(name)y |", ""]
        default:
            lines += ["", indent + "> \(name)q", indent + "> - \(name)r", indent + "> - \(name)s", ""]
        }
    }
}

/// Every piece of text in a document with the items it is inside.
private struct Outline {
    private struct Piece {
        let text: String
        let names: [String]
        /// Names of the items around it, outermost first. An item's own name comes last in its own path.
        var path: [String]
        /// What the reader counts for an item, whatever its marker says.
        var ordinal: Int?
        var list: Int?
        var isIndentedCode = false
        /// The line that holds its first name, or the marker of an item.
        var line = 0

        var item: String? {
            ordinal == nil ? nil : path.last
        }
    }

    private static let quote = ">"

    private let markdown: String
    private let lines: [ListLine]
    private var pieces: [Piece] = []

    init(_ markdown: String, usesTabs: Bool) throws {
        self.markdown = markdown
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
            var isCode = false
            let components = run.presentationIntent?.components ?? []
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
                    isCode = true
                }
            }
            piece.line = lines.firstIndex { $0.names.contains(name) }!
            let isBelowFence = isCode && piece.line > 0 && lines[piece.line - 1].isFence
            piece.isIndentedCode = isCode && !isBelowFence
            if isBelowFence, piece.item != nil {
                piece.line -= 1
            }
            pieces.append(piece)
        }
    }

    /// The items in document order, without those in quotes inside the list.
    var items: [String] {
        pieces.filter { $0.item != nil && !$0.path.dropFirst().contains(Self.quote) }.map { $0.item! }
    }

    /// The end of the line that holds the marker.
    private func caret(in item: String) -> Int {
        let line = pieces.first { $0.item == item }!.line
        return markdown.components(separatedBy: "\n")[...line].joined(separator: "\n").utf16.count
    }

    func items(in selection: UTF16Range) -> [String] {
        items.filter { (selection.lowerBound.rawValue...selection.upperBound.rawValue).contains(caret(in: $0)) }
    }

    func selection(ofSeveral: Bool, using random: inout SplitMix64) -> MarkedText {
        let ends = (0..<(ofSeveral ? 2 : 1)).map { _ in caret(in: items.randomElement(using: &random)!) }.sorted()
        let range = NSRange(location: ends[0], length: ends[ends.count - 1] - ends[0])
        return MarkedText(text: markdown, selection: UTF16Range(nsRange: range)!)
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
        private func piecesThatMayMove(in after: Outline) -> Set<Int> {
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

        private func lineProblems(in after: Outline, mayMove: Set<Int>) -> [String] {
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

        private func numberProblems(in after: Outline) -> [String] {
            var problems: [String] = []
            let belowTextTakenIn = itemsBelowTextTakenIn(in: after)
            let countedBefore = before.pieces.allSatisfy { before.number(of: $0) == nil || before.number(of: $0) == $0.ordinal }
            for piece in after.pieces {
                guard let number = after.number(of: piece) else {
                    continue
                }
                if countedBefore, number != piece.ordinal, !belowTextTakenIn.contains(piece.item!) {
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
        let isMarker = [".", ")"].contains(rest.dropFirst(digits.count).first)
        number = isMarker ? digits : ""
        text = isMarker ? rest.dropFirst(digits.count) : rest
        names = Self.names(in: line)
    }

    var width: Int {
        MarkdownListItem.columnWidth(of: Array(indent.utf16)[...])
    }

    var isBlank: Bool {
        text.isEmpty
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
