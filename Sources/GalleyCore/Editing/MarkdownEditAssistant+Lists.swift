extension MarkdownEditAssistant {
    /// Moves the selected list items one level in or out. Other selected lines stay put, except wrapped
    /// text and code that belong to a selected item, which move with it.
    ///
    /// - Indenting follows the list's own style (aligned, a fixed number of spaces, or tabs) and always
    ///   goes far enough to nest under the item above. That is two spaces under `- ` and three under `1. `.
    /// - Outdenting lines the first item up with its parent.
    /// - Moved numbered items continue the numbering of the list they land in. One that leaves its list to
    ///   start another becomes 1. The items after them close the gap. A list numbered `1. 1. 1.` stays that way.
    public func shiftListItems(_ direction: ListShiftDirection, selection: UTF16Range) -> ListShiftResult {
        let selection = source.snapped(selection)
        let lines = source.lines(in: selection)
        var remaining = lines.compactMap(listItem(on:))[...]
        guard !remaining.isEmpty else {
            return .notAList
        }

        var remainingLines = lines[...]
        var splices: [TextSplice] = []
        while let first = remaining.first {
            let list = [first] + listItems(from: first, .down).prefix { $0.line.start < selection.upperBound }
            let last = list[list.count - 1]
            // An item in a quote inside this list moves along with the quote.
            remaining = remaining.drop { $0.line.start <= last.line.start || isText($0.line, of: last) }
            let nextList = remaining.first?.line.start ?? .max
            splices += shiftSplices(
                direction,
                items: list,
                lines: remainingLines.prefix { $0.start < nextList }.drop { $0.start < first.line.start }
            )
            remainingLines = remainingLines.drop { $0.start < nextList }
        }
        splices.sort { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }
        return plan(splices, selection: selection).map(ListShiftResult.edit) ?? .atLimit
    }

    private func shiftSplices(
        _ direction: ListShiftDirection,
        items selected: [MarkdownListItem],
        lines: ArraySlice<SourceLine>
    ) -> [TextSplice] {
        let above = itemsAbove(selected[0])
        let selectedAndAbove = above + selected
        let relations = ListRelations(selectedAndAbove.map { ($0.column, $0.contentColumn) })
        let lead: Int
        switch direction {
        case .indent:
            lead = above.count
        case .outdent:
            guard let indented = selected.firstIndex(where: { $0.column > 0 }) else {
                return []
            }
            lead = above.count + indented
        }
        guard let shift = shift(
            direction,
            item: selectedAndAbove[lead],
            parent: relations.parents[lead].map { selectedAndAbove[$0] },
            sibling: relations.siblings[lead].map { selectedAndAbove[$0] }
        ) else {
            return []
        }

        var splices: [TextSplice] = []
        var nextItem = 0
        for line in lines {
            if nextItem < selected.count, selected[nextItem].line.start == line.start {
                splices.append(shift.splice(for: line, indent: selected[nextItem].indent))
                nextItem += 1
                continue
            }
            let owner = selected[nextItem - 1]
            if isText(line, of: owner), let indent = textIndent(of: line, quoteDepth: owner.quoteDepth) {
                splices.append(shift.splice(for: line, indent: indent))
            }
        }
        return splices + renumberingSplices(above: above, moved: selected, shift: shift)
    }

    private func isText(_ line: SourceLine, of item: MarkdownListItem) -> Bool {
        guard let indent = textIndent(of: line, quoteDepth: item.quoteDepth), indent.upperBound < line.units.count else {
            return false
        }
        return MarkdownListItem.columnWidth(of: line.units[indent]) >= item.contentColumn
    }

    /// `nil` when the item cannot move that way and still be a list item.
    private func shift(
        _ direction: ListShiftDirection,
        item: MarkdownListItem,
        parent: MarkdownListItem?,
        sibling: MarkdownListItem?
    ) -> ListIndentShift? {
        guard direction == .indent else {
            return .remove(columns: item.column - (parent?.column ?? 0))
        }
        let style = indentStyle(around: item)
        // CommonMark reads text indented four columns past its container as code or as wrapped text.
        let deepest = (sibling ?? parent).map(\.contentColumn) ?? 0
        let limit = deepest + 3
        if style == .tabs {
            let indent = item.line.units[item.indent]
            var added: [UInt16] = [.tab]
            while let sibling, MarkdownListItem.columnWidth(of: indent + added) < sibling.contentColumn {
                added.append(.tab)
            }
            return MarkdownListItem.columnWidth(of: indent + added) <= limit ? .add(added) : nil
        }

        let step: Int
        if case .columns(let columns) = style {
            step = columns
        } else {
            step = 2
        }
        var target = item.column + step
        if let sibling, style == .aligned || !(sibling.contentColumn...limit).contains(target) {
            target = sibling.contentColumn
        }
        guard target <= limit else {
            return nil
        }
        return .add([UInt16](repeating: .space, count: target - item.column))
    }

    private func indentStyle(around item: MarkdownListItem) -> ListIndentStyle {
        let searchLimit = 200
        var child = item
        for candidate in listItems(from: item, .up).prefix(searchLimit) {
            if candidate.contentColumn <= child.column {
                return ListIndentStyle(parent: candidate, child: child)
            }
            child = candidate
        }
        var parent = item
        for candidate in listItems(from: item, .down).prefix(searchLimit) {
            if parent.contentColumn <= candidate.column {
                return ListIndentStyle(parent: parent, child: candidate)
            }
            parent = candidate
        }
        return item.line.units[item.indent].contains(.tab) ? .tabs : .aligned
    }

    private func renumberingSplices(
        above: [MarkdownListItem],
        moved: [MarkdownListItem],
        shift: ListIndentShift
    ) -> [TextSplice] {
        guard moved.contains(where: { $0.number != nil }) else {
            return []
        }
        func newColumn(_ item: MarkdownListItem) -> Int {
            MarkdownListItem.columnWidth(of: shift.newIndent(for: item.line.units[item.indent])[...])
        }

        let level = moved.reduce(Int.max) { min($0, $1.column, newColumn($1)) }
        let below = listItems(from: moved[moved.count - 1], .down).prefix {
            $0.column > level || ($0.column == level && $0.number != nil)
        }
        let items = above + moved + below
        let movedIndexes = above.count..<above.count + moved.count
        let before = ListRelations(items.map { ($0.column, $0.contentColumn) })
        let after = ListRelations(items.enumerated().map { index, item in
            let column = movedIndexes.contains(index) ? newColumn(item) : item.column
            return (column, column + item.contentColumn - item.column)
        })

        var numbers = items.map { $0.number ?? 0 }
        var splices: [TextSplice] = []
        for index in movedIndexes.lowerBound..<items.count {
            let item = items[index]
            guard let number = item.number else {
                continue
            }
            func sibling(in relations: ListRelations) -> Int? {
                relations.siblings[index].flatMap { items[$0].marker.continuesList(of: item.marker) ? $0 : nil }
            }
            let oldSibling = sibling(in: before)
            let newSibling = sibling(in: after)
            if let newSibling {
                let oldNumber = oldSibling.map { items[$0].number ?? 0 }
                guard oldSibling != newSibling || numbers[newSibling] != oldNumber else {
                    continue
                }
                let step = oldNumber.map { number >= $0 ? number - $0 : 1 } ?? 1
                numbers[index] = numbers[newSibling] + step
            } else if oldSibling != nil {
                numbers[index] = 1
            }
            guard numbers[index] != number else {
                continue
            }
            let digits = item.markerRange.dropLast()
            splices.append(
                TextSplice(
                    item.line.start + digits.lowerBound..<item.line.start + digits.upperBound,
                    MarkdownLinePrefix.orderedDigits(numbers[index], replacing: item.line.units[digits])
                )
            )
        }
        return splices
    }

    enum ListSearchDirection {
        case up
        case down
    }

    /// The item that `line` starts, unless the line is code, HTML or frontmatter.
    func listItem(on line: SourceLine) -> MarkdownListItem? {
        guard let item = MarkdownListItem(line: line, prefix: MarkdownLinePrefix(line.units)),
              source.literalBlockQuoteDepth(on: line) == nil
        else {
            return nil
        }
        return item
    }

    /// Items above `item` in document order, starting at the nearest one that cannot be nested.
    private func itemsAbove(_ item: MarkdownListItem) -> [MarkdownListItem] {
        var items: [MarkdownListItem] = []
        for candidate in listItems(from: item, .up) {
            items.append(candidate)
            let narrowestNestedColumn = 2
            if candidate.column < narrowestNestedColumn {
                break
            }
        }
        return items.reversed()
    }

    /// Whether `item` carries on a list, instead of starting one.
    func hasItemAbove(_ item: MarkdownListItem) -> Bool {
        listItems(from: item, .up).contains { _ in true }
    }

    /// Items of the same list in the given direction, nearest first. Stops at whatever ends the list:
    /// a heading, a rule, a fence, a different quote depth, or a new unindented paragraph.
    private func listItems(from item: MarkdownListItem, _ direction: ListSearchDirection) -> some Sequence<MarkdownListItem> {
        sequence(state: (line: item.line, crossedBlank: false, sawOutsideText: false)) { state in
            while let line = direction == .up ? source.line(before: state.line) : source.line(after: state.line) {
                state.line = line
                let prefix = MarkdownLinePrefix(line.units)
                if let candidate = MarkdownListItem(line: line, prefix: prefix),
                   candidate.quoteDepth == item.quoteDepth,
                   source.literalBlockQuoteDepth(on: line) == nil
                {
                    state.crossedBlank = false
                    state.sawOutsideText = false
                    return candidate
                }
                guard let indent = textIndent(of: line, quoteDepth: item.quoteDepth) else {
                    return nil
                }
                let isBlank = indent.upperBound == line.units.count
                if isBlank {
                    guard !state.sawOutsideText else {
                        return nil
                    }
                    state.crossedBlank = true
                    continue
                }
                let isNestedText = MarkdownListItem.columnWidth(of: line.units[indent]) >= 2
                let text = line.units[indent.upperBound...]
                let endsList = text.first == UInt16(ascii: "#") || text.first == UInt16(ascii: ">")
                    || prefix.opensFence || MarkdownLinePrefix.isThematicBreak(text)
                // Unindented text right below an item's own text still belongs to it.
                guard isNestedText || (!endsList && !(direction == .down && state.crossedBlank)) else {
                    return nil
                }
                state.sawOutsideText = !isNestedText
                state.crossedBlank = false
            }
            return nil
        }
    }

    /// Leading whitespace after `quoteDepth` quote markers, or `nil` when the line is not quoted that deep.
    private func textIndent(of line: SourceLine, quoteDepth: Int) -> Range<Int>? {
        let containers = MarkdownLinePrefix(line.units).containers
        guard containers.count >= quoteDepth, containers.prefix(quoteDepth).allSatisfy(\.marker.isQuote) else {
            return nil
        }
        let start = quoteDepth == 0 ? 0 : containers[quoteDepth - 1].end
        return start..<MarkdownLinePrefix.skipBlanks(in: line.units, from: start)
    }
}
