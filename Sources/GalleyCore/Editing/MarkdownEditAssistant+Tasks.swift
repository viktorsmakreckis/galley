extension MarkdownEditAssistant {
    /// Checks or unchecks the selected tasks, or turns plain lines into tasks.
    ///
    /// - List items without a checkbox get `[ ]`. If every item has one, all are checked, or all
    ///   unchecked when none is left open.
    /// - With no list item selected, paragraph lines become `- [ ] ` items, and so does a blank line
    ///   under the caret. On the wrapped text of an item, the item itself toggles.
    /// - Headings, tables, rules, code and frontmatter are left alone.
    public func toggleTask(selection: UTF16Range) -> MarkdownEditPlan? {
        let selection = source.snapped(selection)
        let lines = source.lines(in: selection)
        var items = lines.compactMap(taskPrefix(on:))
        if items.isEmpty, lines.count == 1,
           case .insideListItem(let itemLine) = source.paragraphPlacement(of: lines[0])
        {
            items = [taskPrefix(on: itemLine)].compactMap(\.self)
        }
        return plan(items.isEmpty ? newTaskSplices(on: lines) : toggleSplices(for: items), selection: selection)
    }

    private typealias PlacedPrefix = (line: SourceLine, prefix: MarkdownLinePrefix)

    private func taskPrefix(on line: SourceLine) -> PlacedPrefix? {
        let prefix = MarkdownLinePrefix(line.units)
        guard let last = prefix.containers.last, !last.marker.isQuote,
              source.literalBlockQuoteDepth(on: line) == nil
        else {
            return nil
        }
        return (line, prefix)
    }

    private func toggleSplices(for items: [PlacedPrefix]) -> [TextSplice] {
        let unmarked = items.filter { $0.prefix.checkbox == nil }
        guard unmarked.isEmpty else {
            return unmarked.map { line, prefix in
                .insert(Array("[ ] ".utf16), at: line.start + prefix.contentStart, pushesSelection: true)
            }
        }
        let checks = items.contains { !$0.prefix.isChecked }
        return items.compactMap { line, prefix in
            guard let checkbox = prefix.checkbox, prefix.isChecked != checks else {
                return nil
            }
            let mark = line.start + checkbox.lowerBound + 1
            return TextSplice(mark..<mark + 1, [checks ? UInt16(ascii: "x") : .space])
        }
    }

    private func newTaskSplices(on lines: [SourceLine]) -> [TextSplice] {
        lines.compactMap { line in
            let prefix = MarkdownLinePrefix(line.units)
            let isEligible = prefix.isContentBlank
                ? lines.count == 1 && source.literalBlockQuoteDepth(on: line) == nil
                : source.paragraphPlacement(of: line) != nil
            guard isEligible else {
                return nil
            }
            let start = MarkdownLinePrefix.skipBlanks(in: line.units, from: prefix.contentStart)
            return .insert(Array("- [ ] ".utf16), at: line.start + start, pushesSelection: true)
        }
    }
}
