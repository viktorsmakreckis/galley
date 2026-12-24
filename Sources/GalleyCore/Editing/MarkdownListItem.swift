/// A line that starts a list item. Columns count from the end of any quote markers. Tab stops are every four
/// columns from the start of the line.
struct MarkdownListItem {
    let line: SourceLine
    let quoteDepth: Int
    let marker: MarkdownLinePrefix.Marker
    let indent: Range<Int>
    let markerRange: Range<Int>
    /// Where on the line column 0 is.
    let origin: Int
    let column: Int
    /// Lines indented at least this far are part of this item. After an empty item that is one column past the
    /// marker, however many spaces the line ends in.
    let contentColumn: Int
    private let contentStart: Int

    /// In `- > - a`, the item in the quote, unless the one that holds the quote is asked for with a `quoteDepth` of 0.
    init?(line: SourceLine, prefix: MarkdownLinePrefix, quoteDepth: Int? = nil) {
        let outermost = prefix.containers.firstIndex { !$0.marker.isQuote }
        guard let index = quoteDepth == outermost ? outermost : prefix.itemIndex else {
            return nil
        }
        let container = prefix.containers[index]
        self.line = line
        self.quoteDepth = prefix.containers[..<index].count { $0.marker.isQuote }
        marker = container.marker
        indent = container.indent
        markerRange = container.markerRange
        contentStart = container.end
        let origin = Self.columnWidth(of: line.units[..<container.indent.lowerBound])
        self.origin = origin
        column = Self.columnWidth(of: line.units[container.indent], from: origin)
        contentColumn = contentStart == line.units.count
            ? Self.columnWidth(of: line.units[indent.lowerBound..<markerRange.upperBound], from: origin) + 1
            : Self.columnWidth(of: line.units[indent.lowerBound..<contentStart], from: origin)
    }

    /// `contentColumn` once the line begins with `newIndent` and `digits`. A tab after the marker can make it
    /// move by more or less than the marker does.
    func contentColumn(indent newIndent: [UInt16], digits: [UInt16]) -> Int {
        let marker = newIndent + digits + Array(line.units[digitsRange.upperBound..<markerRange.upperBound])
        return contentStart == line.units.count
            ? Self.columnWidth(of: marker[...], from: origin) + 1
            : Self.columnWidth(of: (marker + line.units[markerRange.upperBound..<contentStart])[...], from: origin)
    }

    /// The digits of a numbered marker. Empty at the front of a bullet.
    var digitsRange: Range<Int> {
        number == nil ? markerRange.lowerBound..<markerRange.lowerBound : markerRange.dropLast()
    }

    var number: Int? {
        guard case .ordered(let number, _) = marker else {
            return nil
        }
        return number
    }

    static func columnWidth(of units: ArraySlice<UInt16>, from origin: Int = 0) -> Int {
        units.reduce(origin) { column, unit in
            unit == .tab ? (column / 4 + 1) * 4 : column + 1
        } - origin
    }
}

enum ListIndentStyle: Equatable {
    /// Lined up with the parent's text: two spaces under `- `, three under `1. `.
    case aligned
    case columns(Int)
    case tabs

    init(parent: MarkdownListItem, child: MarkdownListItem) {
        if child.line.units[child.indent].contains(.tab) {
            self = .tabs
        } else if child.column == parent.contentColumn {
            self = .aligned
        } else {
            self = .columns(child.column - parent.column)
        }
    }
}

/// A list item with everything in it: wrapped lines, later paragraphs, code, tables, quotes and child items.
struct MarkdownItemExtent {
    let item: MarkdownListItem
    /// The lines below the marker line, without blank lines after the last one.
    let linesBelow: [SourceLine]

    /// From the start of the marker line to the end of the last line, without its line ending.
    var range: Range<Int> {
        item.line.start..<(linesBelow.last ?? item.line).end
    }
}

/// Whitespace that Tab puts at `column`, where the moved item's own indentation ends. Lines of the item
/// get it at the same place, so a list indented with tabs keeps them.
struct AddedIndent {
    let column: Int
    let units: [UInt16]
}

/// Blanks in front of a line's text, after any quote markers that hold the list.
struct LineIndent {
    let range: Range<Int>
    let units: ArraySlice<UInt16>
    let origin: Int
    let width: Int

    init(_ range: Range<Int>, in line: SourceLine) {
        self.range = range
        units = line.units[range]
        origin = MarkdownListItem.columnWidth(of: line.units[..<range.lowerBound])
        width = MarkdownListItem.columnWidth(of: units, from: origin)
    }

    /// The same blanks with the first `outerWidth` columns made `columns` wider or narrower. What comes after them
    /// is code, which keeps its own spaces and tabs.
    func resized(outerWidth: Int, by columns: Int, adding added: AddedIndent?) -> [UInt16] {
        func width(_ units: ArraySlice<UInt16>) -> Int {
            MarkdownListItem.columnWidth(of: units, from: origin)
        }
        var end = units.startIndex
        while end < units.endIndex, width(units[...end]) <= outerWidth {
            end += 1
        }
        var outer = Array(units[..<end])
        var code = Array(units[end...])
        let missing = outerWidth - width(outer[...])
        if missing > 0, !code.isEmpty {
            // A tab reaches from the item into the code.
            let tabWidth = width(units[...end]) - outerWidth
            outer += [UInt16](repeating: .space, count: missing)
            code.replaceSubrange(..<1, with: [UInt16](repeating: .space, count: tabWidth))
        }

        if let added, let split = (0...outer.count).first(where: { width(outer[..<$0]) == added.column }) {
            let widened = Array(outer[..<split]) + added.units + Array(outer[split...])
            // A tab further right can swallow what was added.
            let expected = outerWidth + width(outer[..<split] + added.units) - added.column
            if width(widened[...]) == expected, expected <= outerWidth + columns {
                outer = widened
            }
        }
        while width(outer[...]) > outerWidth + columns {
            outer.removeLast()
        }
        return outer + [UInt16](repeating: .space, count: outerWidth + columns - width(outer[...])) + code
    }
}

/// Parent and previous sibling of each item in a run of list lines, as indexes into that run.
struct ListRelations {
    private(set) var parents: [Int?] = []
    private(set) var siblings: [Int?] = []

    init(_ items: [(column: Int, contentColumn: Int)]) {
        var open: [Int] = []
        for (index, item) in items.enumerated() {
            var closed: Int?
            while let last = open.last, items[last].contentColumn > item.column {
                closed = open.removeLast()
            }
            parents.append(open.last)
            siblings.append(closed)
            open.append(index)
        }
    }
}
