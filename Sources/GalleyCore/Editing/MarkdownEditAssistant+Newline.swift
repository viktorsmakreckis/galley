extension MarkdownEditAssistant {
    /// The edit for Enter, or `nil` for a plain line break.
    ///
    /// - A list item or quote carries on: `N.` counts up, a task starts unchecked, and text after the
    ///   caret moves to the new item.
    /// - An empty item or quote line loses its marker. A list inside a quote leaves the quote in place.
    /// - With the caret in or before the marker, the whole line moves down.
    /// - Literal text (code, HTML, frontmatter) never continues a list. Inside a quote it keeps the `>`,
    ///   since without it the block would end.
    public func insertNewline(selection: UTF16Range) -> MarkdownEditPlan? {
        let selection = source.snapped(selection)
        let line = source.line(at: selection.lowerBound)
        let prefix = MarkdownLinePrefix(line.units)
        guard !prefix.containers.isEmpty else {
            return nil
        }
        let caret = selection.lowerBound - line.start
        let newline = Array(source.lineEnding(near: line, fallback: lineEndingProfile).string.utf16)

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
            let outer = prefix.units[..<prefix.containers[innermostGroup].indent.lowerBound]
            let kept = outer.allSatisfy(\.isBlank) ? line.start : line.start + outer.count
            return MarkdownEditPlan(replacing: kept..<line.end, with: [], selecting: kept..<kept)
        }
        guard caret >= prefix.contentStart else {
            return selection.isEmpty
                ? plan([.insert(newline, at: line.start, pushesSelection: true)], selection: selection)
                : nil
        }
        return breakLine(
            replacing: selection.lowerBound..<startOfRemainingText(after: selection.upperBound),
            with: newline + prefix.continuation(through: prefix.containers.count, startsNewItem: true)
        )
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
            with: newline + prefix.continuation(through: innermostQuote + 1, startsNewItem: false)
        )
    }

    private func breakLine(replacing range: Range<Int>, with text: [UInt16]) -> MarkdownEditPlan? {
        let caret = range.lowerBound + text.count
        return MarkdownEditPlan(replacing: range, with: text, selecting: caret..<caret)
    }

    /// Skips the spaces, and any list or quote marker, that would otherwise end up doubled behind the new marker.
    private func startOfRemainingText(after offset: Int) -> Int {
        let line = source.line(at: offset)
        let prefix = MarkdownLinePrefix(line.units)
        var local = offset - line.start
        if !prefix.containers.isEmpty {
            local = max(local, prefix.contentStart)
        }
        return line.start + MarkdownLinePrefix.skipBlanks(in: line.units, from: local)
    }
}
