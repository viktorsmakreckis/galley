import Foundation

/// A list marker with no text after it yet, laid out as the list item it becomes.
///
/// The grammar sees something else there until text follows. In `- a⏎  - ` the second dash underlines a
/// heading, and a nested `*` or `1.` is more text of the item above. A marker that ends the file is an
/// error, which also costs the list above its nesting.
struct UnfinishedListItem {
    /// Longer lines are not looked at. An unfinished item is only markers and indentation.
    private static let maximumLineLength = 200
    private static let maximumLinesAbove = 5_000
    private static let linesOnScreen = 200

    let line: DocumentLineIndex
    let markerKind: ListMarkerKind
    /// UTF-8 ranges in the document.
    let markerRange: Range<Int>
    let prefixRange: Range<Int>
    /// Nesting depth of this item and the ones above it, which an error in the tree can lose.
    let depths: [DocumentLineIndex: Int]

    /// The one on the caret's line, and the one that ends the file wherever the caret is.
    static func all(in engine: DualGrammarEngine, selection: UTF16Range?) -> [UnfinishedListItem] {
        var items: [UnfinishedListItem] = []
        if let selection, selection.isEmpty, let item = UnfinishedListItem(engine: engine, at: selection.lowerBound) {
            items.append(item)
        }
        if let end = UTF16CodeUnitOffset(exact: engine.bridge.utf16CodeUnitCount),
           let item = UnfinishedListItem(engine: engine, at: end), item.line != items.first?.line
        {
            items.append(item)
        }
        return items
    }

    fileprivate init?(engine: DualGrammarEngine, at offset: UTF16CodeUnitOffset) {
        guard let line = engine.bridge.lineIndex(for: offset),
              let lineRange = engine.bridge.lineUTF16Range(for: line),
              lineRange.length <= Self.maximumLineLength
        else {
            return nil
        }
        let source = MarkdownSource(engine: engine)
        let sourceLine = source.line(at: offset.rawValue)
        let prefix = MarkdownLinePrefix(sourceLine.units)
        guard let container = prefix.containers.last, prefix.isContentBlank,
              let item = MarkdownListItem(line: sourceLine, prefix: prefix),
              source.literalBlockQuoteDepth(on: sourceLine) == nil, !source.continuesParagraph(sourceLine)
        else {
            return nil
        }

        switch container.marker {
        case .quote:
            return nil
        case .bullet(let bullet):
            markerKind = .unordered(bullet == UInt16(ascii: "+") ? .plus : bullet == UInt16(ascii: "*") ? .star : .minus)
        case .ordered(let number, let delimiter):
            markerKind = .ordered(number: number, delimiter: delimiter == UInt16(ascii: ".") ? .dot : .parenthesis)
        }

        let isInErrorTree = sourceLine.ending == nil
        let items = Self.items(downTo: item, in: source, minimumLines: isInErrorTree ? Self.linesOnScreen : 0)
        let relations = ListRelations(items.map { ($0.column, $0.contentColumn) })
        let parent = relations.parents.last.flatMap { $0 }
        // Four columns past its container, a marker is code or more of the paragraph above.
        guard item.column - (parent.map { items[$0].contentColumn } ?? 0) < 4 else {
            return nil
        }
        var depths: [DocumentLineIndex: Int] = [:]
        var levels: [Int] = []
        for (item, parent) in zip(items, relations.parents) {
            levels.append(parent.map { levels[$0] + 1 } ?? 1)
            if let start = UTF16CodeUnitOffset(exact: item.line.start), let line = engine.bridge.lineIndex(for: start) {
                depths[line] = levels.last
            }
        }

        self.line = line
        self.depths = depths
        // Everything before the end of a marker is ASCII, so units and bytes match.
        let start = sourceLine.byteRange.lowerBound
        markerRange = start + container.markerRange.lowerBound..<start + container.markerRange.upperBound
        prefixRange = start + container.indent.lowerBound..<start + container.end
    }

    /// The items from a top-level one down to `item`, reaching at least `minimumLines` up when the list is
    /// that long. Empty when the top-level item that holds `item` is too far up.
    private static func items(
        downTo item: MarkdownListItem,
        in source: MarkdownSource,
        minimumLines: Int
    ) -> [MarkdownListItem] {
        var items = [item]
        var countFromTopLevel = item.column == 0 ? 1 : 0
        var line = item.line
        for count in 0..<maximumLinesAbove where countFromTopLevel == 0 || count < minimumLines {
            guard let above = source.line(before: line) else {
                return items.reversed()
            }
            line = above
            if let candidate = MarkdownListItem(line: above, prefix: MarkdownLinePrefix(above.units)) {
                guard candidate.quoteDepth == item.quoteDepth else {
                    return items.reversed()
                }
                items.append(candidate)
                if candidate.column == 0 {
                    countFromTopLevel = items.count
                }
            } else if let first = above.units.first, !first.isBlank {
                return items.reversed()
            }
        }
        return items[..<countFromTopLevel].reversed()
    }
}

extension DualGrammarEngine {
    /// The text that looks different while the caret is at `selection`: an empty item, and the paragraph above,
    /// which the dash turns into a heading once the caret is gone. Includes the line break. Nearly always `nil`.
    public func textShapedByCaret(at selection: UTF16Range?) -> UTF16Range? {
        let source = MarkdownSource(engine: self)
        // An item that ends the file is one wherever the caret is.
        guard let selection, selection.isEmpty, UnfinishedListItem(engine: self, at: selection.lowerBound) != nil,
              case let item = source.line(at: selection.lowerBound.rawValue), let ending = item.ending
        else {
            return nil
        }
        var first = item
        while let above = source.line(before: first),
              !above.units.allSatisfy({ $0.isBlank || $0 == UInt16(ascii: ">") })
        {
            first = above
            // An empty item right below a paragraph is part of it.
            let prefix = MarkdownLinePrefix(above.units)
            if let container = prefix.containers.last, !container.marker.isQuote, !prefix.isContentBlank {
                break
            }
        }
        return UTF16Range(nsRange: NSRange(location: first.start, length: item.end + ending.string.utf16.count - first.start))
    }
}
