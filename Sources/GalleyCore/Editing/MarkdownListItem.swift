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
    /// Where the text starts on the line.
    let contentStart: Int

    /// In `- > - a`, the item in the quote, unless the one that holds the quote is asked for with a `quoteDepth` of 0.
    init?(line: SourceLine, prefix: MarkdownLinePrefix, quoteDepth: Int? = nil) {
        let outermost = prefix.containers.firstIndex { !$0.marker.isQuote }
        guard let index = quoteDepth == outermost ? outermost : prefix.itemIndex else {
            return nil
        }
        self.init(line: line, prefix: prefix, index: index)
    }

    /// The first marker on `line` that is not a quote.
    init?(outermostOn line: SourceLine) {
        let prefix = MarkdownLinePrefix(line.units)
        self.init(line: line, prefix: prefix, quoteDepth: prefix.containers.prefix { $0.marker.isQuote }.count)
    }

    private init(line: SourceLine, prefix: MarkdownLinePrefix, index: Int) {
        let container = prefix.containers[index]
        let outer = prefix.containers[..<index]
        self.line = line
        quoteDepth = outer.count { $0.marker.isQuote }
        marker = container.marker
        indent = (outer.last { $0.marker.isQuote }?.end ?? 0)..<container.markerRange.lowerBound
        markerRange = container.markerRange
        contentStart = container.end
        let origin = Self.columnWidth(of: line.units[..<indent.lowerBound])
        self.origin = origin
        column = Self.columnWidth(of: line.units[indent], from: origin)
        contentColumn = contentStart == line.units.count
            ? Self.columnWidth(of: line.units[indent.lowerBound..<markerRange.upperBound], from: origin) + 1
            : Self.columnWidth(of: line.units[indent.lowerBound..<contentStart], from: origin)
    }

    /// This item and those that start further right on its line, as in `- 1. a`. Their `indent` includes the markers
    /// in front of them.
    func withItemsOnItsLine(prefix: MarkdownLinePrefix) -> [MarkdownListItem] {
        prefix.containers.indices
            .drop { prefix.containers[$0].markerRange.lowerBound < markerRange.lowerBound }
            .prefix { !prefix.containers[$0].marker.isQuote }
            .map { MarkdownListItem(line: line, prefix: prefix, index: $0) }
    }

    /// Whether blanks in front of the marker need one more, because the first one after `>` is part of that mark.
    var needsSpaceAfterQuote: Bool {
        quoteDepth > 0 && LineIndent(indent, in: line).needsSpaceAfterQuote
    }

    /// `contentColumn` once the line begins with `newIndent` and `digits`. A tab after the marker can make it
    /// move by more or less than the marker does.
    func contentColumn(indent newIndent: [UInt16], digits: [UInt16]) -> Int {
        let origin = origin + (needsSpaceAfterQuote && !newIndent.isEmpty ? 1 : 0)
        let marker = newIndent + digits + Array(line.units[digitsRange.upperBound..<markerRange.upperBound])
        return contentStart == line.units.count
            ? Self.columnWidth(of: marker[...], from: origin) + 1
            : Self.columnWidth(of: (marker + line.units[markerRange.upperBound..<contentStart])[...], from: origin)
    }

    /// The digits of a numbered marker. Empty at the front of a bullet.
    var digitsRange: Range<Int> {
        number == nil ? markerRange.lowerBound..<markerRange.lowerBound : markerRange.dropLast()
    }

    /// Right below text, only a bullet or the number 1 starts a list.
    var isTextBelowText: Bool {
        (number ?? 1) != 1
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
    /// The last line that is not blank.
    var lastLine: SourceLine
    /// In front of the first text below that lines up with the item.
    var indent: LineIndent?

    /// From the start of the marker line to the end of the last line, without its line ending.
    var range: Range<Int> {
        item.line.start..<lastLine.end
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
    /// In `>text`. The first blank after `>` is part of that mark, so blanks put here need one more.
    let needsSpaceAfterQuote: Bool

    init(_ range: Range<Int>, in line: SourceLine) {
        self.range = range
        units = line.units[range]
        needsSpaceAfterQuote = range.isEmpty && range.lowerBound > 0 && line.units[range.lowerBound - 1] == UInt16(ascii: ">")
        origin = MarkdownListItem.columnWidth(of: line.units[..<range.lowerBound]) + (needsSpaceAfterQuote ? 1 : 0)
        width = MarkdownListItem.columnWidth(of: units, from: origin)
    }

    /// Leading whitespace after `quoteDepth` quote markers, or `nil` when the line is not quoted that deep.
    init?(of line: SourceLine, prefix: MarkdownLinePrefix, quoteDepth: Int) {
        let containers = prefix.containers
        guard containers.count >= quoteDepth, containers.prefix(quoteDepth).allSatisfy(\.marker.isQuote) else {
            return nil
        }
        let start = quoteDepth == 0 ? 0 : containers[quoteDepth - 1].end
        self.init(start..<MarkdownLinePrefix.skipBlanks(in: line.units, from: start), in: line)
    }

    /// `offset` counts from the start of the line.
    func width(upTo offset: Int) -> Int {
        MarkdownListItem.columnWidth(of: units.prefix(max(0, offset - range.lowerBound)), from: origin)
    }

    /// How many of the blanks end within `columns`. A tab can reach across that point.
    func endOfUnits(before columns: Int, includingTabAcross: Bool) -> Int {
        var count = 0
        var width = 0
        while count < units.count, width < columns {
            width = MarkdownListItem.columnWidth(of: units.prefix(count + 1), from: origin)
            count += width <= columns || includingTabAcross ? 1 : 0
        }
        return count
    }

    /// The first `columns` and what comes after them. A tab that reaches across turns into spaces.
    func split(at columns: Int) -> (outer: [UInt16], inner: [UInt16]) {
        let end = endOfUnits(before: columns, includingTabAcross: false)
        var outer = Array(units.prefix(end))
        var inner = Array(units.dropFirst(end))
        let missing = columns - MarkdownListItem.columnWidth(of: outer[...], from: origin)
        if missing > 0, !inner.isEmpty {
            let tabWidth = MarkdownListItem.columnWidth(of: units.prefix(end + 1), from: origin) - columns
            outer += [UInt16](repeating: .space, count: missing)
            inner.replaceSubrange(..<1, with: [UInt16](repeating: .space, count: tabWidth))
        }
        return (outer, inner)
    }

    /// The same blanks with the first `outerWidth` columns made `columns` wider or narrower. What comes after them
    /// is code, which keeps its own spaces and tabs.
    func resized(outerWidth: Int, by columns: Int, adding added: AddedIndent?) -> [UInt16] {
        func width(_ units: ArraySlice<UInt16>) -> Int {
            MarkdownListItem.columnWidth(of: units, from: origin)
        }
        var (outer, code) = split(at: outerWidth)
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
