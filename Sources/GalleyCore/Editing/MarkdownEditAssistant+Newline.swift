extension MarkdownEditAssistant {
    /// The edit for Enter, or `nil` for a plain line break.
    ///
    /// - A list item or quote carries on: `N.` counts up, a task starts unchecked, and text after the
    ///   caret moves to the new item. When the selection reaches into a task below, that keeps its checkbox.
    /// - An empty item or quote line loses its marker. A list inside a quote leaves the quote in place.
    ///   When it ends the list or quote right above, a blank line stays in between, because text right
    ///   below an item or quote is part of it.
    /// - With the caret in or before the marker, the whole line moves down.
    /// - Literal text (code, HTML, frontmatter) never continues a list. Inside a quote it keeps the `>`,
    ///   since without it the block would end.
    public func insertNewline(selection: UTF16Range) -> MarkdownEditPlan? {
        let selection = source.snapped(selection)
        let line = source.line(at: selection.lowerBound)
        let prefix = source.prefix(of: line)
        guard !prefix.containers.isEmpty else {
            return nil
        }
        let caret = selection.lowerBound - line.start
        let newline = Array(source.lineEnding(near: line).string.utf16)

        let literalDepth = source.literalBlockQuoteDepth(on: line) ?? (prefix.opensFence ? prefix.quoteDepth : nil)
        if let literalDepth {
            return continueQuotedLiteral(
                depth: literalDepth,
                prefix: prefix,
                newline: newline,
                line: line,
                selection: selection
            )
        }

        let innermostGroup = prefix.innermostGroupStart
        if selection.isEmpty, prefix.isContentBlank,
           caret > prefix.containers[innermostGroup].markerRange.lowerBound
        {
            let indent = prefix.units[..<prefix.containers[innermostGroup].indent.lowerBound]
            let outer = indent.allSatisfy(\.isBlank) ? [] : indent
            guard endsBlockAbove(line, prefix: prefix) else {
                let kept = line.start + outer.count
                return MarkdownEditPlan(replacing: kept..<line.end, with: [], selecting: kept..<kept)
            }
            let blankLineEnd = outer.lastIndex { !$0.isBlank }.map { $0 + 1 } ?? 0
            return breakLine(replacing: line.start + blankLineEnd..<line.end, with: newline + outer)
        }
        guard caret >= prefix.contentStart else {
            return selection.isEmpty
                ? plan([.insert(newline, at: line.start, pushesSelection: true)], selection: selection)
                : nil
        }
        let rest = remainingText(after: selection.upperBound, startsNewItem: prefix.containers.last?.marker.isQuote == false)
        return breakLine(
            replacing: selection.lowerBound..<rest.start,
            with: newline + prefix.continuation(
                through: prefix.containers.count,
                startsNewItem: true,
                addsCheckbox: prefix.checkbox != nil && !rest.hasCheckbox
            )
        )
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

    private func continueQuotedLiteral(
        depth: Int,
        prefix: MarkdownLinePrefix,
        newline: [UInt16],
        line: SourceLine,
        selection: Range<Int>
    ) -> MarkdownEditPlan? {
        let quotes = prefix.containers.indices.filter { prefix.containers[$0].marker.isQuote }
        guard depth > 0, depth <= quotes.count else {
            return nil
        }
        let innermostQuote = quotes[depth - 1]
        guard selection.lowerBound - line.start >= prefix.containers[innermostQuote].end else {
            return nil
        }
        return breakLine(
            replacing: selection,
            with: newline + prefix.continuation(through: innermostQuote + 1, startsNewItem: false, addsCheckbox: false)
        )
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
