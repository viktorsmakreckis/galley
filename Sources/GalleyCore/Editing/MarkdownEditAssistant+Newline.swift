extension MarkdownEditAssistant {
    /// The edit for Return, or `nil` for a plain line break.
    ///
    /// - A list item or quote carries on: `N.` counts up, a task starts unchecked, and text after the
    ///   caret moves to the new item. When the selection reaches into a task below, that keeps its checkbox.
    /// - At the end of an item with children, the new item is the first of them. Below a new item, numbers count on
    ///   up to the first gap.
    /// - Right before the closing marks of a style or link, the line breaks after them.
    /// - An empty item or quote line loses its marker. A list inside a quote leaves the quote in place.
    ///   When it ends the list or quote right above, a blank line stays in between, because text right
    ///   below an item or quote is part of it.
    /// - A nested empty item moves out one level, or goes away when that would make the items below its children.
    /// - When an item goes away and the one below would end up inside of the one above, that moves left just far enough.
    /// - With the caret in or before the marker, or in the blanks before more text of an item, the whole line moves down.
    /// - Code starts the new line with the indentation of the current one. HTML gets what keeps it in its container.
    ///
    /// Pass the `openStyles` of the last toggle, as for `toggle`.
    public func insertNewline(selection: UTF16Range, openStyles: OpenStyles = OpenStyles()) -> MarkdownEditPlan? {
        if let assistant = finishingItems(at: selection) {
            return assistant.insertNewline(selection: selection, openStyles: openStyles)
        }
        let selection = source.snapped(selection)
        let line = source.line(at: selection.lowerBound)
        let caret = selection.lowerBound - line.start
        let newline = Array(source.lineEnding(near: line).string.utf16)
        if let block = literalBlock(on: line) {
            return breakLiteral(block, on: line, selection: selection, newline: newline)
        }

        let prefix = source.prefix(of: line)
        if selection.isEmpty, isBeforeTextOfItem(caret, on: line, prefix: prefix) {
            // The line above ends the paragraph, so this text needs its indentation to stay in the item.
            let quotes = prefix.continuation()
            let blankLine = quotes.dropLast(quotes.suffix(while: \.isBlank).count)
            return plan([.insert(blankLine + newline, at: line.start, pushesSelection: true)], selection: selection)
        }
        guard let lastContainer = prefix.containers.last else {
            return endingStyles(at: selection, openStyles: openStyles).flatMap {
                breakLine(replacing: $0.range, with: $0.text + newline)
            }
        }
        let item = lastContainer.marker.isQuote
            ? nil
            : MarkdownListItem(line: line, prefix: prefix)?.withItemsOnItsLine(prefix: prefix).last
        let innermostGroup = prefix.innermostGroupStart
        if selection.isEmpty, prefix.isContentBlank,
           caret > prefix.containers[innermostGroup].markerRange.lowerBound
        {
            if let item, let plan = leaveEmptyItem(item, prefix: prefix, newline: newline, caret: caret) {
                return plan
            }
            let indent = Array(prefix.units[..<prefix.containers[innermostGroup].indent.lowerBound])
            let outer = indent.allSatisfy(\.isBlank) ? [] : indent
            let blankLine = outer.dropLast(outer.suffix(while: \.isBlank).count)
            let above = endsBlockAbove(line, prefix: prefix) ? blankLine + newline : []
            let first = item == nil ? nil : MarkdownListItem(line: line, prefix: prefix)
            // Right below the text that is typed here, another number than 1 would be more of that text.
            let next = first == nil ? nil : source.line(after: line).flatMap { listItem(on: $0) }
            let isAboveNumber = next.map { $0.isTextBelowText && $0.quoteDepth == first?.quoteDepth } ?? false
            let below = isAboveNumber ? newline + blankLine : []
            return plan(
                TextSplice(line.start..<line.end, above + outer + below),
                // An item below could end up in the one above.
                followedBy: first.map { splices(of: .end, from: $0) } ?? [],
                caret: above.count + outer.count
            )
        }
        guard caret >= prefix.contentStart else {
            return selection.isEmpty
                ? plan([.insert(newline, at: line.start, pushesSelection: true)], selection: selection)
                : nil
        }

        let ended = endingStyles(at: selection, openStyles: openStyles) ?? TextSplice(selection, [])
        let rest = remainingText(after: ended.range.upperBound, startsNewItem: item != nil)
        let start = ended.range.lowerBound
        guard let item else {
            return breakLine(replacing: start..<rest.start, with: ended.text + newline + prefix.continuation())
        }
        let lastLine = source.line(at: ended.range.upperBound)
        let nextLine = source.line(after: lastLine)
        let isEndOfText = rest.start == lastLine.end
            && nextLine.map { source.continuesParagraph($0) || source.isInTable($0) } != true
        if isEndOfText,
           let child = itemBelow(lastLine, inside: item.contentColumn, quoteDepth: item.quoteDepth)
        {
            return insertItem(above: child, in: item, breaking: TextSplice(start..<rest.start, ended.text), newline: newline)
        }
        let (number, renumbering) = splitItem(item, on: line, through: lastLine)
        let marker = prefix.newItem(number: number) + (prefix.checkbox != nil && !rest.hasCheckbox ? Self.emptyCheckbox : [])
        return plan(TextSplice(start..<rest.start, ended.text + newline + marker), followedBy: renumbering)
    }

    /// A plain line break in place of `selection`, for when `insertNewline` has nothing to add. Undo of a plan brings
    /// the selection back, and Undo of typed text doesn't.
    public func replaceWithNewline(_ selection: UTF16Range) -> MarkdownEditPlan? {
        let selection = source.snapped(selection)
        let newline = source.lineEnding(near: source.line(at: selection.lowerBound)).string
        return breakLine(replacing: selection, with: Array(newline.utf16))
    }

    private static let emptyCheckbox = Array("[ ] ".utf16)

    /// Whether `caret` is in the blanks before text that belongs to an item from a line above.
    private func isBeforeTextOfItem(_ caret: Int, on line: SourceLine, prefix: MarkdownLinePrefix) -> Bool {
        guard prefix.containers.allSatisfy(\.marker.isQuote), prefix.containers.last?.isPassed(by: caret) != false,
              !prefix.isContentBlank, caret <= MarkdownLinePrefix.skipBlanks(in: line.units, from: prefix.contentStart),
              let container = container(on: line, at: caret)
        else {
            return false
        }
        // Inside a quote, only an item asks for more blanks.
        return prefix.containers.isEmpty || container.width > 0
    }

    /// Return in code, HTML or frontmatter.
    private func breakLiteral(
        _ block: MarkdownSource.LiteralBlock,
        on line: SourceLine,
        selection: Range<Int>,
        newline: [UInt16]
    ) -> MarkdownEditPlan? {
        let prefix = MarkdownLinePrefix(line.units)
        let markerCount = markerCount(on: line, prefix: prefix, in: block)
        let caret = selection.lowerBound - line.start
        guard let container = container(on: line, at: caret), container.literal != nil else {
            // In front of the marker or in it.
            return selection.isEmpty && markerCount > 0
                ? plan([.insert(newline, at: line.start, pushesSelection: true)], selection: selection)
                : nil
        }
        let indent = literalIndent(of: line, prefix: prefix, in: block)
        // The first blank after `>` is part of the mark.
        let start = max(caret, indent.range.lowerBound)
        let lastLine = source.line(at: selection.upperBound)
        let staysInBlock = lastLine.start == line.start || literalBlock(on: lastLine)?.startByte == block.startByte

        let isInIndent = start < indent.range.upperBound
        // HTML has no indentation of its own that matters. A blank line of code can be too short to stay in its item.
        let keepsIndent = isInIndent || block.kind != .html && indent.width >= container.width || container.width == 0
        var newPrefix = container.prefix
        if !staysInBlock {
            // What is left of the last line is not code, so only the quotes go on.
            newPrefix = block.quoteDepth > 0 ? prefix.continuation(through: markerCount) : []
        } else if keepsIndent {
            let blanks = block.kind == .html && !isInIndent ? [] : indent.units.prefix(start - indent.range.lowerBound)
            newPrefix = prefix.continuation(through: markerCount) + blanks
        }
        guard !newPrefix.isEmpty else {
            return nil
        }
        let range = line.start + start..<max(line.start + start, selection.upperBound)
        return breakLine(replacing: range, with: newline + newPrefix)
    }

    /// Return on an empty item, or `nil` when it ends its list.
    private func leaveEmptyItem(
        _ item: MarkdownListItem,
        prefix: MarkdownLinePrefix,
        newline: [UInt16],
        caret: Int
    ) -> MarkdownEditPlan? {
        let line = item.line
        func itemBelow(inside column: Int) -> MarkdownListItem? {
            self.itemBelow(line, inside: column, quoteDepth: item.quoteDepth)
        }
        if let child = itemBelow(inside: item.contentColumn) {
            let end = TextSplice.insert([], at: line.end, pushesSelection: true)
            return insertItem(above: child, in: item, breaking: end, newline: newline)
        }
        guard let first = MarkdownListItem(line: line, prefix: prefix) else {
            return nil
        }
        if first.markerRange != item.markerRange, itemBelow(inside: first.contentColumn) != nil {
            // In `- - `, the first item stays and keeps the ones below.
            let end = line.start + prefix.containers[prefix.containers.count - 2].end
            return removeItem(from: first, replacing: end..<line.end, with: [])
        }
        guard let parent = innermostItem(around: line, column: first.column, quoteDepth: item.quoteDepth) else {
            return nil
        }
        if itemBelow(inside: parent.contentColumn) != nil, let above = source.line(before: line) {
            // Right behind a marker, the next letter would make it text.
            let isBareMarker = MarkdownLinePrefix(above.units).textStart > above.units.count
            return removeItem(from: first, replacing: above.end..<line.end, with: isBareMarker ? [.space] : [])
        }
        var splices = splices(of: .shift(.outdent), from: first)
        guard !splices.isEmpty else {
            return nil
        }
        // The next letter has to become the text of the item, so the caret goes behind the marker and one space.
        let marker = prefix.checkbox ?? prefix.containers[prefix.containers.count - 1].markerRange
        if marker.upperBound == line.units.count {
            let next = splices.firstIndex { $0.range.lowerBound > line.end } ?? splices.endIndex
            splices.insert(.insert([.space], at: line.end, pushesSelection: true), at: next)
        }
        let caret = min(max(caret, marker.upperBound + 1), line.units.count) + line.start
        return plan(splices, selection: caret..<caret)
    }

    private func removeItem(from first: MarkdownListItem, replacing range: Range<Int>, with text: [UInt16]) -> MarkdownEditPlan? {
        plan(TextSplice(range, text), followedBy: splices(of: .remove, from: first))
    }

    private func splices(of change: ListWalk.Change, from item: MarkdownListItem) -> [TextSplice] {
        var walk = ListWalk(change, from: item, through: item.line, in: self)
        walk.run()
        return walk.splices
    }

    /// The number of a new item below `item` that takes over the rest of it, and what changes below `lastLine`.
    private func splitItem(
        _ item: MarkdownListItem,
        on line: SourceLine,
        through lastLine: SourceLine
    ) -> (number: Int?, renumbering: [TextSplice]) {
        guard item.number != nil, let first = MarkdownListItem(line: line, prefix: source.prefix(of: line)) else {
            // Nothing below a bullet has to move or count on.
            return (nil, [])
        }
        var walk = ListWalk(.split, from: first, through: lastLine, in: self)
        walk.run()
        var replaced = line
        while replaced.start < lastLine.start, let next = source.line(after: replaced) {
            replaced = next
            if let other = listItem(on: next, quoteDepth: item.quoteDepth), other.column < item.contentColumn {
                // The new item takes the place of another one.
                return (walk.newNumber, [])
            }
        }
        return (walk.newNumber, walk.splices)
    }

    /// A new item in front of `child`, the first one in `parent`. `breaking` ends the text of the parent.
    private func insertItem(
        above child: MarkdownListItem,
        in parent: MarkdownListItem,
        breaking: TextSplice,
        newline: [UInt16]
    ) -> MarkdownEditPlan? {
        let prefix = MarkdownLinePrefix(child.line.units)
        let hasCheckbox = prefix.checkbox != nil && prefix.containers.last?.markerRange == child.markerRange
        let marker = child.line.units[..<child.contentStart] + (hasCheckbox ? Self.emptyCheckbox : [])

        // Right below the caret, unless the new item would take in what is there. Right below text, only the number 1
        // starts a list. And wrapped text without indentation needs text above it to stay in the list.
        var line = source.line(at: breaking.range.upperBound)
        var isRightBelow = (child.number ?? 1) == 1 && source.line(after: line).map(source.isInTable) != true
        var isRightAboveChild = true
        while let next = source.line(after: line), next.start < child.line.start {
            line = next
            if let block = source.block(continuedBy: next) {
                line = source.line(containingByte: block.upperBound - 1)
                continue
            }
            let indent = textIndent(of: next, quoteDepth: child.quoteDepth)
            if indent?.range.upperBound == next.units.count {
                continue
            }
            isRightAboveChild = false
            isRightBelow = isRightBelow && (indent?.width ?? 0) < child.contentColumn
        }

        let renumbering = child.number != nil && (isRightAboveChild || !isRightBelow) ? splices(of: .insertAbove, from: child) : []
        guard !isRightBelow else {
            return plan(TextSplice(breaking.range, breaking.text + newline + marker), followedBy: renumbering)
        }
        return plan(
            .insert(marker + newline, at: child.line.start, pushesSelection: true),
            after: breaking.range.isEmpty && breaking.text.isEmpty ? nil : breaking,
            followedBy: renumbering,
            caret: marker.count
        )
    }

    /// `caret` counts from the start of the new text in `splice`, and is at the end of it by default.
    private func plan(
        _ splice: TextSplice,
        after first: TextSplice? = nil,
        followedBy others: [TextSplice],
        caret: Int? = nil
    ) -> MarkdownEditPlan? {
        let added = first.map { $0.text.count - $0.range.count } ?? 0
        let caret = splice.range.lowerBound + added + (caret ?? splice.text.count)
        let edited = plan([first, splice].compactMap(\.self) + others, selection: 0..<0)
        return edited.flatMap {
            MarkdownEditPlan(replacing: Range($0.replacementRange), with: Array($0.replacementText.utf16), selecting: caret..<caret)
        }
    }

    /// Whether the empty item or quote on `line` carries on a list or quote whose text is right above it.
    private func endsBlockAbove(_ line: SourceLine, prefix: MarkdownLinePrefix) -> Bool {
        guard prefix.containers[..<prefix.innermostGroupStart].allSatisfy(\.marker.isQuote),
              let above = source.line(before: line).map({ MarkdownLinePrefix($0.units) }),
              !above.isContentBlank || above.itemIndex != nil
        else {
            return false
        }
        if prefix.containers.last?.marker.isQuote == true {
            return above.quoteDepth > 0
        }
        return MarkdownListItem(line: line, prefix: prefix).map(hasItemAbove) ?? false
    }

    private func breakLine(replacing range: Range<Int>, with text: [UInt16]) -> MarkdownEditPlan? {
        let caret = range.lowerBound + text.count
        return MarkdownEditPlan(replacing: range, with: text, selecting: caret..<caret)
    }

    /// Skips the spaces, and any list or quote marker, that would otherwise end up doubled behind the new
    /// marker. A checkbox after `offset` stays. In a quote, so does the list marker that it needs.
    private func remainingText(after offset: Int, startsNewItem: Bool) -> (start: Int, hasCheckbox: Bool) {
        let line = source.line(at: offset)
        let prefix = MarkdownLinePrefix(line.units)
        let checkbox = prefix.checkbox.flatMap { offset - line.start <= $0.lowerBound ? $0 : nil }
        var local = offset - line.start
        if let checkbox {
            let lastItem = prefix.containers[prefix.containers.count - 1]
            local = max(local, startsNewItem ? checkbox.lowerBound : lastItem.markerRange.lowerBound)
        } else if !prefix.containers.isEmpty {
            local = max(local, prefix.contentStart)
        }
        return (line.start + MarkdownLinePrefix.skipBlanks(in: line.units, from: local), checkbox != nil)
    }
}
