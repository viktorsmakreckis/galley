/// A line that starts a list item. Columns count from the end of any quote markers, with tab stops every four.
struct MarkdownListItem {
    let line: SourceLine
    let quoteDepth: Int
    let marker: MarkdownLinePrefix.Marker
    let indent: Range<Int>
    let markerRange: Range<Int>
    let column: Int
    /// Items indented at least this far are children of this one.
    let contentColumn: Int

    init?(line: SourceLine, prefix: MarkdownLinePrefix) {
        guard let index = prefix.itemIndex else {
            return nil
        }
        let container = prefix.containers[index]
        self.line = line
        quoteDepth = prefix.containers[..<index].count { $0.marker.isQuote }
        marker = container.marker
        indent = container.indent
        markerRange = container.markerRange
        column = Self.columnWidth(of: line.units[container.indent])
        contentColumn = Self.columnWidth(of: line.units[container.indent.lowerBound..<container.end])
    }

    var number: Int? {
        guard case .ordered(let number, _) = marker else {
            return nil
        }
        return number
    }

    static func columnWidth(of units: ArraySlice<UInt16>) -> Int {
        units.reduce(0) { column, unit in
            unit == .tab ? (column / 4 + 1) * 4 : column + 1
        }
    }
}

/// How one nested item in a list is indented relative to its parent.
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

/// The change Tab or Shift+Tab makes to the leading whitespace of every line it moves.
enum ListIndentShift {
    case add([UInt16])
    case remove(columns: Int)

    func newIndent(for indent: ArraySlice<UInt16>) -> [UInt16] {
        switch self {
        case .add(let whitespace):
            return indent + whitespace
        case .remove(let columns):
            let target = max(0, MarkdownListItem.columnWidth(of: indent) - columns)
            var kept = indent
            while MarkdownListItem.columnWidth(of: kept) > target {
                kept.removeLast()
            }
            return kept + [UInt16](repeating: .space, count: target - MarkdownListItem.columnWidth(of: kept))
        }
    }

    func splice(for line: SourceLine, indent: Range<Int>) -> TextSplice {
        let old = line.units[indent]
        let new = newIndent(for: old)
        let common = zip(old, new).prefix { $0 == $1 }.count
        return TextSplice(
            line.start + indent.lowerBound + common..<line.start + indent.upperBound,
            Array(new[common...])
        )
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
