import Foundation

/// What a new line needs in front of it to stay inside the list items, quotes and block of code around a caret.
struct LineContainer {
    /// Quote markers and blanks, never a list marker.
    let prefix: [UInt16]
    let quoteDepth: Int
    /// How many columns of blanks follow the quote markers in `prefix`.
    let width: Int
    /// The code, HTML or frontmatter that the caret is in. A line of code needs no more than `prefix` to stay in it.
    let literal: MarkdownSource.LiteralBlock?
}

extension MarkdownEditAssistant {
    /// The one place that knows what keeps a new line inside its container. Return, Tab and paste ask it.
    ///
    /// `caret` counts from the start of `line`. In the blanks before text or code, the answer is what holds that text, also
    /// where the caret itself is too far left for it. `nil` means that nothing does: the caret is outside lists, quotes
    /// and literal text, or not past the marker of the outermost one.
    func container(on line: SourceLine, at caret: Int) -> LineContainer? {
        let block = literalBlock(on: line)
        var line = line
        var caret = caret
        if block == nil, let paragraph = source.paragraph(continuedBy: line) {
            // All lines of a paragraph are in the same container, however little they are indented.
            line = source.line(containingByte: paragraph.lowerBound)
            caret = line.units.count
        }
        let prefix = MarkdownLinePrefix(line.units)
        let containers = prefix.containers.prefix(block.map { markerCount(on: line, prefix: prefix, in: $0) } ?? .max)
        // `>` can do without a space, a list marker cannot.
        let outer = containers.prefix { caret >= $0.markerRange.upperBound + ($0.marker.isQuote ? 0 : 1) }
        if let block, outer.count == containers.count {
            return container(of: block)
        }

        let quoteDepth = outer.count { $0.marker.isQuote }
        guard outer.last.map(\.marker.isQuote) ?? true else {
            return LineContainer(prefix: prefix.continuation(through: outer.count), quoteDepth: quoteDepth, literal: nil)
        }
        let start = outer.last?.end ?? 0
        let indent = LineIndent(start..<MarkdownLinePrefix.skipBlanks(in: line.units, from: start), in: line)
        // On a blank line, the caret is where the text is going to be.
        let column = indent.range.upperBound == line.units.count ? indent.width(upTo: caret) : indent.width
        let item = innermostItem(around: line, column: column, quoteDepth: quoteDepth)
        guard item != nil || quoteDepth > 0 else {
            return nil
        }
        let blanks = indent.split(at: item?.contentColumn ?? 0).outer
        return LineContainer(prefix: prefix.continuation(through: outer.count) + blanks, quoteDepth: quoteDepth, literal: nil)
    }

    /// The literal text that `line` belongs to, or that it opens while the grammar does not see a block yet.
    func literalBlock(on line: SourceLine) -> MarkdownSource.LiteralBlock? {
        if let block = source.literalBlock(on: line) {
            return block
        }
        let prefix = MarkdownLinePrefix(line.units)
        return prefix.opensFence
            ? .init(
                kind: .fencedCode,
                quoteDepth: prefix.quoteDepth,
                startByte: line.byteRange.lowerBound + prefix.contentStart,
                endByte: line.byteRange.upperBound,
                closingFenceByte: nil
            )
            : nil
    }

    func container(of block: MarkdownSource.LiteralBlock) -> LineContainer {
        guard block.kind != .frontmatter else {
            return LineContainer(prefix: [], quoteDepth: 0, literal: block)
        }
        let line = source.line(containingByte: block.startByte)
        let prefix = MarkdownLinePrefix(line.units)
        let markerCount = markerCount(on: line, prefix: prefix, in: block)
        let indent = literalIndent(of: line, prefix: prefix, in: block)
        let blanks: [UInt16]
        if block.kind == .fencedCode {
            blanks = Array(indent.units)
        } else {
            let isOnMarkerLine = markerCount > 0 && !prefix.containers[markerCount - 1].marker.isQuote
            let item = isOnMarkerLine
                ? nil
                : innermostItem(around: line, column: indent.width, quoteDepth: block.quoteDepth)
            let codeIndent = block.kind == .indentedCode ? Self.codeIndent : 0
            blanks = indent.split(at: (item?.contentColumn ?? 0) + codeIndent).outer
        }
        return LineContainer(
            prefix: prefix.continuation(through: markerCount) + blanks,
            quoteDepth: block.quoteDepth,
            literal: block
        )
    }

    /// Text indented this many columns past its container is code.
    static let codeIndent = 4

    /// How many of the markers on a literal line hold the block. All others are part of it.
    func markerCount(on line: SourceLine, prefix: MarkdownLinePrefix, in block: MarkdownSource.LiteralBlock) -> Int {
        let start = block.startByte - line.byteRange.lowerBound
        // Everything in front of the block is ASCII, so bytes and units match.
        return start < 0
            ? min(block.quoteDepth, prefix.containers.prefix { $0.marker.isQuote }.count)
            : prefix.containers.prefix { $0.markerRange.upperBound <= start }.count
    }

    /// The blanks in front of a literal line, after the markers that hold the block.
    func literalIndent(of line: SourceLine, prefix: MarkdownLinePrefix, in block: MarkdownSource.LiteralBlock) -> LineIndent {
        let count = markerCount(on: line, prefix: prefix, in: block)
        let start = count == 0 ? 0 : prefix.containers[count - 1].end
        return LineIndent(start..<MarkdownLinePrefix.skipBlanks(in: line.units, from: start), in: line)
    }

    /// The innermost list item that holds something at `column` on `line`.
    func innermostItem(around line: SourceLine, column: Int, quoteDepth: Int) -> MarkdownListItem? {
        let narrowestNestedColumn = 2
        var next = source.line(before: line)
        // Everything between the item and `line` has to be inside the item as well.
        var column = column
        while column >= narrowestNestedColumn, let above = next {
            next = source.line(before: above)
            let prefix = MarkdownLinePrefix(above.units)
            let indent = textIndent(of: above, prefix: prefix, quoteDepth: quoteDepth)
            if prefix.itemIndex != nil, let indent, indent.width >= column {
                // Whether this is an item or text, it holds nothing at `column`.
                continue
            }
            if let block = source.block(continuedBy: above) {
                next = source.line(containingByte: block.lowerBound)
                continue
            }
            if let item = listItem(on: above, prefix: prefix, quoteDepth: quoteDepth), item.quoteDepth == quoteDepth {
                if let inner = item.withItemsOnItsLine(prefix: prefix).last(where: { $0.contentColumn <= column }) {
                    return inner
                }
                column = min(column, item.column)
                continue
            }
            guard let indent else {
                return nil
            }
            let isBlank = indent.range.upperBound == above.units.count
            column = isBlank ? column : min(column, indent.width)
        }
        return nil
    }

    /// The next item below `line`, if it and everything on the way to it is inside an item whose text is at `column`.
    func itemBelow(_ line: SourceLine, inside column: Int, quoteDepth: Int) -> MarkdownListItem? {
        var line = line
        while let below = source.line(after: line) {
            line = below
            if let block = source.block(continuedBy: below) {
                line = source.line(containingByte: block.upperBound - 1)
                continue
            }
            let prefix = MarkdownLinePrefix(below.units)
            if let item = listItem(on: below, prefix: prefix, quoteDepth: quoteDepth), item.quoteDepth == quoteDepth {
                return item.column >= column ? item : nil
            }
            guard let indent = textIndent(of: below, prefix: prefix, quoteDepth: quoteDepth),
                  indent.range.upperBound == below.units.count || indent.width >= column
            else {
                return nil
            }
        }
        return nil
    }
}

extension MarkdownEditAssistant {
    /// Tab and Shift+Tab with several lines selected and no list item among them. Without this, Tab replaces them.
    func shiftLinesOfCode(_ direction: ListShiftDirection, selection: Range<Int>, lines: [SourceLine]) -> ListShiftResult {
        guard selection.upperBound > lines[0].end else {
            return .notAList
        }
        let lines = lines.filter { line in
            let prefix = MarkdownLinePrefix(line.units)
            return !prefix.isContentBlank || prefix.itemIndex != nil
        }
        guard let block = lines.first.flatMap(source.literalBlock(on:)), block.kind != .html,
              lines.allSatisfy({ source.literalBlock(on: $0)?.startByte == block.startByte })
        else {
            return .atLimit
        }
        let container = container(of: block)
        let step = indentStep(of: block, in: container)
        let splices = lines.compactMap { line -> TextSplice? in
            guard let indent = movableIndent(of: line, in: block, container) else {
                return nil
            }
            let start = line.start + indent.range.lowerBound
            guard direction == .outdent else {
                let space: [UInt16] = indent.needsSpaceAfterQuote ? [.space] : []
                let position = min(indent.endOfUnits(before: container.width, includingTabAcross: true), indent.units.count)
                return .insert(space + step, at: start + position, pushesSelection: true)
            }
            let (outer, inner) = indent.split(at: container.width)
            let new = outer + inner.dropFirst(count(ofStep: step, in: inner))
            let common = zip(indent.units, new).prefix { $0 == $1 }.count
            return common == indent.units.count ? nil : TextSplice(start + common..<start + indent.units.count, Array(new[common...]))
        }
        return plan(splices, selection: selection).map(ListShiftResult.edit) ?? .atLimit
    }

    /// How many of `blanks` make up one step.
    private func count(ofStep step: [UInt16], in blanks: [UInt16]) -> Int {
        let width = step == [.tab] ? Self.codeIndent : step.count
        let spaces = blanks.prefix(width).prefix { $0 == .space }.count
        return spaces < width && spaces < blanks.count ? spaces + 1 : spaces
    }

    /// A tab if the code in the block is indented with one, else its smallest indentation, else four spaces.
    private func indentStep(of block: MarkdownSource.LiteralBlock, in container: LineContainer) -> [UInt16] {
        var smallest: Int?
        var line: SourceLine? = source.line(containingByte: block.startByte)
        while let current = line, current.isBlank || source.literalBlock(on: current)?.startByte == block.startByte {
            if let indent = movableIndent(of: current, in: block, container) {
                let code = indent.units.dropFirst(indent.endOfUnits(before: container.width, includingTabAcross: false))
                if code.contains(.tab) {
                    return [.tab]
                }
                smallest = code.isEmpty ? smallest : min(smallest ?? .max, code.count)
            }
            line = source.line(after: current)
        }
        return [UInt16](repeating: .space, count: smallest ?? Self.codeIndent)
    }

    /// `nil` for a blank line and for the lines that open and close the block, which are no code.
    private func movableIndent(of line: SourceLine, in block: MarkdownSource.LiteralBlock, _ container: LineContainer) -> LineIndent? {
        guard let indent = textIndent(of: line, quoteDepth: container.quoteDepth), indent.range.upperBound < line.units.count else {
            return nil
        }
        let isFirst = line.byteRange.contains(block.startByte)
        switch block.kind {
        case .indentedCode, .html:
            return indent
        case .fencedCode:
            return isFirst || block.closingFenceByte.map(line.byteRange.contains) == true ? nil : indent
        case .frontmatter:
            let text = String(decoding: line.units, as: UTF16.self).trimmingCharacters(in: .whitespaces)
            return isFirst || ["---", "+++"].contains(text) ? nil : indent
        }
    }
}

extension LineContainer {
    init(prefix: [UInt16], quoteDepth: Int, literal: MarkdownSource.LiteralBlock?) {
        let blanks = prefix.suffix(while: \.isBlank)
        // The first blank after `>` is part of the mark.
        let start = quoteDepth > 0 ? min(blanks.startIndex + 1, prefix.count) : blanks.startIndex
        self.init(
            prefix: prefix,
            quoteDepth: quoteDepth,
            width: MarkdownListItem.columnWidth(of: prefix[start...], from: MarkdownListItem.columnWidth(of: prefix[..<start])),
            literal: literal
        )
    }
}

extension [UInt16] {
    func suffix(while predicate: (UInt16) -> Bool) -> ArraySlice<UInt16> {
        self[(lastIndex { !predicate($0) }.map { $0 + 1 } ?? 0)...]
    }
}
