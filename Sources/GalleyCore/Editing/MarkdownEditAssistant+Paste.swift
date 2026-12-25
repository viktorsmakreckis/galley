extension MarkdownEditAssistant {
    /// The edit for Paste and for a drop, or `nil` when there is nothing to insert.
    ///
    /// - Every line ending becomes a line feed. With `asIs`, nothing else changes.
    /// - In the text of an item, quote or code block, the lines after the first get what keeps them in there. Blank
    ///   lines stay blank, but for the `>` of a quote.
    /// - At a marker or in front of it nothing is added, because that is how people move whole lines. A quote around
    ///   the marker still goes on.
    /// - A list takes the place of an empty item.
    public func paste(_ text: String, selection: UTF16Range, asIs: Bool = false) -> MarkdownEditPlan? {
        guard !text.isEmpty else {
            return nil
        }
        let lines = Self.lines(of: text)
        let selection = source.snapped(selection)
        guard !asIs else {
            return insert(lines, at: PastePlace(range: selection))
        }
        return insert(lines, at: placeOfEmptyItem(for: lines, selection: selection) ?? place(for: lines, selection: selection))
    }

    private struct PastePlace {
        var range: Range<Int>
        /// In front of the first line.
        var start: [UInt16] = []
        /// In front of every other line.
        var prefix: [UInt16] = []
        /// In front of what follows a line feed at the end of the text.
        var prefixOfRest: [UInt16]?
        /// How many columns of blanks each line loses.
        var outdent = 0
        /// In code, tabs are part of the text.
        var isCode = false
    }

    private static func lines(of text: String) -> [ArraySlice<UInt16>] {
        let lineFeed = UInt16(ascii: "\n")
        let carriageReturn = UInt16(ascii: "\r")
        var units: [UInt16] = []
        units.reserveCapacity(text.utf8.count)
        var isAfterReturn = false
        for unit in text.utf16 {
            if !isAfterReturn || unit != lineFeed {
                units.append(unit == carriageReturn ? lineFeed : unit)
            }
            isAfterReturn = unit == carriageReturn
        }
        return units.split(separator: lineFeed, omittingEmptySubsequences: false)
    }

    private func insert(_ lines: [ArraySlice<UInt16>], at place: PastePlace) -> MarkdownEditPlan? {
        let blankPrefix = place.prefix.prefix((place.prefix.lastIndex { !$0.isBlank } ?? -1) + 1)
        let origin = MarkdownListItem.columnWidth(of: place.prefix[...])
        let changesBlanks = place.outdent > 0 || origin % 4 != 0
        var fence: PastedFence?
        var result = place.start
        for (index, line) in lines.enumerated() {
            let isLast = index == lines.count - 1
            if index > 0 {
                result.append(UInt16(ascii: "\n"))
                if isLast, line.isEmpty {
                    result += place.prefixOfRest ?? place.prefix
                } else {
                    result += !isLast && line.allSatisfy(\.isBlank) ? blankPrefix : place.prefix[...]
                }
            }
            guard changesBlanks, !place.isCode else {
                result += line
                continue
            }
            let isInFence = fence != nil
            fence = PastedFence.after(line, in: fence)
            result += Self.movingBlanks(of: line, by: place.outdent, to: origin, keepsTabs: isInFence)
        }
        let caret = place.range.lowerBound + result.count
        return MarkdownEditPlan(replacing: place.range, with: result, selecting: caret..<caret)
    }

    /// A tab in front of the text becomes spaces when it would be narrower or wider behind the prefix.
    private static func movingBlanks(
        of line: ArraySlice<UInt16>,
        by outdent: Int,
        to origin: Int,
        keepsTabs: Bool
    ) -> [UInt16] {
        let blanks = line.prefix(while: \.isBlank)
        guard outdent > 0 || blanks.contains(.tab) else {
            return Array(line)
        }
        let indent = LineIndent(0..<blanks.count, in: SourceLine(pasted: line))
        var inner = indent.split(at: outdent).inner
        let width = max(0, indent.width - outdent)
        if !keepsTabs, MarkdownListItem.columnWidth(of: inner[...], from: origin) != width {
            inner = [UInt16](repeating: .space, count: width)
        }
        return inner + line.dropFirst(blanks.count)
    }

    private func place(for lines: [ArraySlice<UInt16>], selection: Range<Int>) -> PastePlace {
        let line = source.line(at: selection.lowerBound)
        let caret = selection.lowerBound - line.start
        let block = literalBlock(on: line)
        let prefix = source.prefix(of: line)
        let markers = prefix.containers.prefix(block.map { markerCount(on: line, prefix: prefix, in: $0) } ?? .max)
        let passed = markers.prefix { $0.isPassed(by: caret) }

        var place = PastePlace(range: selection, prefix: prefix.continuation(through: passed.count), isCode: block != nil)
        let lastLine = source.line(at: selection.upperBound)
        let restIsWholeLine = lastLine.start > line.start && lastLine.start == selection.upperBound
        if restIsWholeLine {
            place.prefixOfRest = []
        }
        guard passed.count == markers.count, let container = container(on: line, at: caret) else {
            return place
        }

        let start = passed.last?.end ?? 0
        let indent = LineIndent(start..<MarkdownLinePrefix.skipBlanks(in: line.units, from: start), in: line)
        let isLeftOfContainer = passed.last?.marker.isQuote != false
            && caret <= indent.range.upperBound
            && (passed.count { $0.marker.isQuote } < container.quoteDepth || indent.width(upTo: caret) < container.width)
        guard !isLeftOfContainer else {
            let isInFence = block.map { $0.kind == .fencedCode && $0.startByte < line.byteRange.lowerBound } ?? false
            let endsBlock = lines.contains { line in
                let blanks = line.prefix(while: \.isBlank)
                return blanks.count < line.count && MarkdownListItem.columnWidth(of: blanks) < container.width
            }
            if isInFence, endsBlock {
                let end = start + indent.endOfUnits(before: container.width, includingTabAcross: false)
                place.range = line.start..<max(line.start + end, selection.upperBound)
                place.start = container.prefix
                place.prefix = container.prefix
            }
            return place
        }

        place.prefix = container.prefix
        if !restIsWholeLine, lines.count > 1, lines.last?.isEmpty == true, literalBlock(on: lastLine) == nil {
            // Behind the text these are just blanks. At the start of a line they would make code of what follows.
            let rest = lastLine.units[(selection.upperBound - lastLine.start)...]
            let blanks = rest.prefix(while: \.isBlank)
            if blanks.count < rest.count, caret > prefix.contentStart,
               MarkdownListItem.columnWidth(of: blanks, from: container.width) >= Self.codeIndent
            {
                place.range = selection.lowerBound..<selection.upperBound + blanks.count
            }
        }
        if block == nil, lines.dropFirst().contains(where: { MarkdownListItem(pasted: $0) != nil }) {
            let above = restIsWholeLine ? source.line(before: lastLine) ?? line : lastLine
            place.prefix = prefixOfBlock(below: above, in: container) ?? container.prefix
        }
        return place
    }

    /// The indentation of the next block below `line` in the same container. A pasted item further left would take that
    /// block in, with everything below it.
    private func prefixOfBlock(below line: SourceLine, in container: LineContainer) -> [UInt16]? {
        // No pasted item can leave out code any further right.
        let reach = container.width + Self.codeIndent
        guard let below = blockBelow(line, quoteDepth: container.quoteDepth, upTo: reach), below.indent.width > container.width else {
            return nil
        }
        return prefix(of: below, upTo: reach - 1)
    }

    private typealias BlockStart = (line: SourceLine, indent: LineIndent)

    private func prefix(of block: BlockStart, upTo column: Int) -> [UInt16] {
        block.line.units[..<block.indent.range.lowerBound] + block.indent.split(at: min(block.indent.width, column)).outer
    }

    /// The first block that starts below `line`, without those further right than `limit`.
    private func blockBelow(_ line: SourceLine, quoteDepth: Int, upTo limit: Int = .max) -> BlockStart? {
        var next = source.line(after: line)
        while let below = next {
            if let block = source.block(continuedBy: below) {
                next = source.line(after: source.line(containingByte: block.upperBound - 1))
                continue
            }
            guard let indent = textIndent(of: below, quoteDepth: quoteDepth) else {
                return nil
            }
            if indent.range.upperBound < below.units.count, indent.width <= limit {
                return (below, indent)
            }
            next = source.line(after: below)
        }
        return nil
    }

    /// `nil` when the text is no list, or the caret is not in an empty item.
    private func placeOfEmptyItem(for lines: [ArraySlice<UInt16>], selection: Range<Int>) -> PastePlace? {
        let line = source.line(at: selection.lowerBound)
        let caret = selection.lowerBound - line.start
        let prefix = source.prefix(of: line)
        guard let first = MarkdownListItem(pasted: lines[0]), literalBlock(on: line) == nil,
              let marker = prefix.containers.last, !marker.marker.isQuote, caret >= marker.markerRange.upperBound,
              let item = MarkdownListItem(line: line, prefix: prefix)?.withItemsOnItsLine(prefix: prefix).last
        else {
            return nil
        }
        let lastLine = source.line(at: selection.upperBound)
        let isEmpty = selection.isEmpty && prefix.isContentBlank
            || line.units[min(caret, prefix.contentStart)..<caret].allSatisfy(\.isBlank)
            && lastLine.units[(selection.upperBound - lastLine.start)...].allSatisfy(\.isBlank)
        guard isEmpty else {
            return nil
        }
        let last = lines.lazy.reversed().compactMap(MarkdownListItem.init(pasted:)).first { $0.column <= first.column } ?? first
        let contentColumn = item.column + last.contentColumn - last.column
        if contentColumn != item.contentColumn, let below = blockBelow(lastLine, quoteDepth: item.quoteDepth),
           below.indent.width >= min(contentColumn, item.contentColumn)
        {
            // Behind a narrower or wider marker, what is below could go into the last pasted item or out of it.
            let block = below.indent.width >= item.contentColumn ? below : nil
            return placeInside(marker, prefix: prefix, of: item, above: block, outdent: first.column, end: lastLine.end)
        }
        return PastePlace(
            range: line.start + marker.markerRange.lowerBound..<lastLine.end,
            prefix: prefix.continuation(through: prefix.containers.count - 1) + line.units[marker.indent],
            outdent: first.column
        )
    }

    /// Behind the marker of an empty item, lined up with the block that it holds already.
    private func placeInside(
        _ marker: MarkdownLinePrefix.Container,
        prefix: MarkdownLinePrefix,
        of item: MarkdownListItem,
        above block: BlockStart?,
        outdent: Int,
        end: Int
    ) -> PastePlace {
        var place = PastePlace(range: item.line.start + marker.markerRange.upperBound..<end, outdent: outdent)
        if let block {
            let column = min(block.indent.width, item.contentColumn + Self.codeIndent - 1)
            place.start = [UInt16](repeating: .space, count: column - item.column - item.markerRange.count)
            place.prefix = self.prefix(of: block, upTo: column)
        } else {
            // Behind more than four blanks, the pasted item would be code.
            let padding = marker.padding.count > Self.codeIndent ? marker.padding.prefix(1) : marker.padding
            place.start = Array(prefix.units[padding])
            place.prefix = Array(prefix.continuation().dropLast(marker.padding.count - padding.count))
        }
        return place
    }
}

/// A code fence that is open in the pasted text.
private struct PastedFence {
    let mark: UInt16
    let length: Int

    static func after(_ line: ArraySlice<UInt16>, in open: PastedFence?) -> PastedFence? {
        let units = Array(line)
        let start = open == nil ? MarkdownLinePrefix(units).contentStart : 0
        let text = units[MarkdownLinePrefix.skipBlanks(in: units, from: start)...]
        guard let mark = text.first else {
            return open
        }
        let length = text.prefix { $0 == mark }.count
        if let open {
            let closes = mark == open.mark && length >= open.length && text.dropFirst(length).allSatisfy(\.isBlank)
            return closes ? nil : open
        }
        return MarkdownLinePrefix(Array(text)).opensFence ? PastedFence(mark: mark, length: length) : nil
    }
}

private extension SourceLine {
    init(pasted units: ArraySlice<UInt16>) {
        self.init(start: 0, units: Array(units), ending: nil, byteRange: 0..<0)
    }
}

private extension MarkdownListItem {
    /// `nil` for a line in a quote.
    init?(pasted units: ArraySlice<UInt16>) {
        self.init(outermostOn: SourceLine(pasted: units))
        guard quoteDepth == 0 else {
            return nil
        }
    }
}
