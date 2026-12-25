extension MarkdownEditAssistant {
    /// Moves the selected list items one level in or out, each with everything in it. A selection moves the items
    /// whose marker line it touches. No other line changes, except for numbers and what has to follow from them.
    ///
    /// - Tab makes an item the last child of the item above it on the same level. Without one it stays, and so do
    ///   selected items next to it. If the first one stays, nothing moves.
    /// - Shift+Tab lines an item up with its parent, and takes over what followed it in there.
    /// - Indentation follows the list's own style: aligned with the text above, a number of spaces, or tabs.
    /// - A moved item takes the next number of the list it joins, or 1 when it starts one. The list it left closes
    ///   the gap. A list numbered `1. 1. 1.` stays that way.
    /// - Without a list item, several selected lines of code move by one step of their own indentation. Other text
    ///   stays as it is.
    public func shiftListItems(_ direction: ListShiftDirection, selection: UTF16Range) -> ListShiftResult {
        if let assistant = finishingItems(at: selection) {
            return assistant.shiftListItems(direction, selection: selection)
        }
        let selection = source.snapped(selection)
        let lines = source.lines(in: selection)
        var visited: Set<Int> = []
        var splices: [TextSplice] = []
        var foundItem = false
        for line in lines where !visited.contains(line.start) {
            guard let item = listItem(on: line) else {
                continue
            }
            var walk = ListWalk(.shift(direction), from: item, through: lines[lines.count - 1], in: self)
            walk.run()
            guard foundItem || direction == .outdent || walk.firstItemMoved else {
                return .atLimit
            }
            foundItem = true
            visited.formUnion(walk.visited)
            splices += walk.splices
        }
        guard foundItem else {
            return shiftLinesOfCode(direction, selection: selection, lines: lines)
        }
        splices.sort { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }
        return plan(splices, selection: selection).map(ListShiftResult.edit) ?? .atLimit
    }

    func extent(of item: MarkdownListItem) -> MarkdownItemExtent {
        var extent = MarkdownItemExtent(item: item, lastLine: item.line)
        var line = item.line
        while let next = source.line(after: line) {
            line = next
            let prefix = MarkdownLinePrefix(next.units)
            let indent = textIndent(of: next, prefix: prefix, quoteDepth: item.quoteDepth)
            if indent?.range.upperBound == next.units.count {
                continue
            }
            let isIndented = indent.map { $0.width >= item.contentColumn } ?? false
            if isIndented {
                extent.indent = extent.indent ?? indent
            }
            let isInside = isIndented && prefix.itemIndex != nil
            if !isInside, let block = source.block(continuedBy: next) {
                line = source.line(containingByte: block.upperBound - 1)
            } else if !isIndented {
                break
            }
            extent.lastLine = line
        }
        return extent
    }

    /// The first line below that is not blank.
    fileprivate func lineBelow(_ extent: MarkdownItemExtent) -> SourceLine? {
        var line = extent.lastLine
        while let next = source.line(after: line) {
            line = next
            let indent = textIndent(of: next, quoteDepth: extent.item.quoteDepth)
            if indent?.range.upperBound != next.units.count {
                return next
            }
        }
        return nil
    }

    fileprivate func indentStyle(around item: MarkdownListItem) -> ListIndentStyle {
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
        let usesTabs = item.line.units[item.indent].contains(.tab)
            || extent(of: item).indent?.units.first == .tab
        return usesTabs ? .tabs : .aligned
    }

    /// 0 when the list of `item` repeats one number, 1 when it counts, `nil` when `item` is alone in it.
    /// Items left of `contentColumn` are outside the parent of that list.
    func countingStep(around item: MarkdownListItem, contentColumn: Int) -> Int? {
        func step(to neighbor: MarkdownListItem?) -> Int? {
            guard let neighbor, neighbor.marker.continuesList(of: item.marker) else {
                return nil
            }
            return neighbor.number == item.number ? 0 : 1
        }
        // In `- 1. a`, no line above can hold an item of the same list.
        let isFirst = item.line.units[item.indent].contains { !$0.isBlank }
        let above = isFirst ? nil : itemsAbove(item).first { $0.column >= contentColumn }
        if let above, lineBelow(extent(of: above))?.start == item.line.start, let step = step(to: above) {
            return step
        }
        let below = lineBelow(extent(of: item)).flatMap { listItem(on: $0, quoteDepth: item.quoteDepth) }
        return step(to: below.flatMap { $0.column >= contentColumn ? $0 : nil })
    }

    /// The `countingStep(around:)` of the list that goes on below the parent of `item`, whose text is at `parentColumn`.
    /// An item that leaves its parent joins that list.
    fileprivate func countingStep(below item: MarkdownListItem, parentColumn: Int, contentColumn: Int) -> Int? {
        let searchLimit = 200
        let next = listItems(from: item, .down).prefix(searchLimit).first { $0.column < parentColumn }
        guard let next, next.column >= contentColumn, next.marker.continuesList(of: item.marker) else {
            return nil
        }
        return countingStep(around: next, contentColumn: contentColumn)
    }

    enum ListSearchDirection {
        case up
        case down
    }

    /// The item that `line` starts, unless the line is code, HTML, frontmatter or more text of a paragraph.
    /// Without a `quoteDepth`, the one that holds everything else on the line.
    func listItem(on line: SourceLine, quoteDepth: Int? = nil) -> MarkdownListItem? {
        listItem(on: line, prefix: MarkdownLinePrefix(line.units), quoteDepth: quoteDepth)
    }

    func listItem(on line: SourceLine, prefix: MarkdownLinePrefix, quoteDepth: Int?) -> MarkdownListItem? {
        let depth = quoteDepth ?? prefix.containers.prefix { $0.marker.isQuote }.count
        guard let item = MarkdownListItem(line: line, prefix: prefix, quoteDepth: depth),
              !source.continuesParagraph(line), !isInLiteralBlock(item)
        else {
            return nil
        }
        return item
    }

    /// Whether the marker is a line of code, HTML or frontmatter. In `- ``` ` the block starts inside the item.
    private func isInLiteralBlock(_ item: MarkdownListItem) -> Bool {
        source.literalBlock(on: item.line).map {
            $0.startByte < item.line.byteRange.lowerBound + item.markerRange.upperBound
        } ?? false
    }

    /// The nearest item above `item` and all that hold it, outermost first. No other item above has a say in what
    /// becomes of `item`.
    fileprivate func itemsAbove(_ item: MarkdownListItem) -> [MarkdownListItem] {
        var items: [MarkdownListItem] = []
        var next = listItems(from: item, .up).first { _ in true }
        while let above = next {
            items.append(above)
            let startsQuote = textIndent(of: above.line, quoteDepth: item.quoteDepth) == nil
            next = startsQuote ? nil : innermostItem(around: above.line, column: above.column, quoteDepth: item.quoteDepth)
                .flatMap { listItem(on: $0.line, quoteDepth: item.quoteDepth) }
        }
        return items.reversed()
    }

    /// Whether `item` carries on a list, instead of starting one.
    func hasItemAbove(_ item: MarkdownListItem) -> Bool {
        listItems(from: item, .up).contains { _ in true }
    }

    /// Items of the same list in the given direction, nearest first. Stops at whatever ends the list:
    /// a heading, a rule, a fence, a different quote depth, or a new unindented paragraph.
    private func listItems(
        from item: MarkdownListItem,
        _ direction: ListSearchDirection
    ) -> some Sequence<MarkdownListItem> {
        sequence(state: (line: item.line, crossedBlank: false, sawOutsideText: false)) { state in
            while var line = direction == .up ? source.line(before: state.line) : source.line(after: state.line) {
                if let paragraph = source.paragraph(continuedBy: line) {
                    line = source.line(containingByte: direction == .up ? paragraph.lowerBound : paragraph.upperBound - 1)
                    guard direction == .up else {
                        state.line = line
                        continue
                    }
                }
                state.line = line
                let prefix = MarkdownLinePrefix(line.units)
                if let candidate = listItem(on: line, prefix: prefix, quoteDepth: item.quoteDepth),
                   candidate.quoteDepth == item.quoteDepth
                {
                    state.crossedBlank = false
                    state.sawOutsideText = false
                    return candidate
                }
                guard let indent = textIndent(of: line, prefix: prefix, quoteDepth: item.quoteDepth) else {
                    return nil
                }
                let isBlank = indent.range.upperBound == line.units.count
                if isBlank {
                    guard !state.sawOutsideText else {
                        return nil
                    }
                    state.crossedBlank = true
                    continue
                }
                let isNestedText = indent.width >= 2
                let text = line.units[indent.range.upperBound...]
                let endsList = text.first == UInt16(ascii: "#") || text.first == UInt16(ascii: ">")
                    || prefix.opensFence || MarkdownLinePrefix.isThematicBreak(text)
                // Unindented text right below an item's own text still belongs to it.
                guard isNestedText || (!endsList && !(direction == .down && state.crossedBlank)) else {
                    return nil
                }
                state.sawOutsideText = !isNestedText
                state.crossedBlank = false
                if isNestedText, let block = source.block(continuedBy: line) {
                    // The first line of a block can start an item, as in "- ```".
                    state.line = direction == .down
                        ? source.line(containingByte: block.upperBound - 1)
                        : source.line(after: source.line(containingByte: block.lowerBound)) ?? line
                }
            }
            return nil
        }
    }

    /// See `LineIndent.init(of:prefix:quoteDepth:)`.
    func textIndent(of line: SourceLine, quoteDepth: Int) -> LineIndent? {
        textIndent(of: line, prefix: MarkdownLinePrefix(line.units), quoteDepth: quoteDepth)
    }

    func textIndent(of line: SourceLine, prefix: MarkdownLinePrefix, quoteDepth: Int) -> LineIndent? {
        LineIndent(of: line, prefix: prefix, quoteDepth: quoteDepth)
    }
}

/// One walk down a list that changes some items and settles every line below them on the way. A line only
/// depends on what is above it, so indentation and numbers come out in one go.
struct ListWalk {
    enum Change: Equatable {
        /// Tab and Shift+Tab, on every selected item.
        case shift(ListShiftDirection)
        /// A new item below the last item on the first line, which takes over the rest of that item. The text down to
        /// the last line goes away.
        case split
        /// A new item right above the first one, with the number that one has now.
        case insertAbove
        /// The last item on the first line goes away.
        case remove
        /// All items on the first line go away, and their list with them. Numbers stay.
        case end
    }

    /// An item, or the space outside all items, that lines can be inside.
    private struct Container {
        /// `nil` outside all items.
        var item: MarkdownListItem?
        /// Index of the container this item ends up in.
        var parent = 0
        var column = 0
        var contentColumn = 0
        var number: Int?
        /// What the next item in the old list counts from when this one goes away.
        var numberLeft: Int?
        /// Whether the item is in another list than before, so its old neighbors do not tell how that one counts.
        var changedList = false
        /// See `countingStep(around:)`. `nil` while the walk has not worked it out.
        var countingStep: Int?
        /// A selected item with nothing above it to move into.
        var isHeld = false

        /// `nil` after text, which ends a list.
        var lastItemBefore: Int?
        var lastItem: Int?
        /// Whether a line indented far enough would still land in `lastItem`.
        var lastItemIsOpen = false
        /// The item that moved out of this one and takes over the rest of it.
        var successor: Int?

        var oldContentColumn: Int {
            item?.contentColumn ?? 0
        }

        /// How far lines inside move. A longer number takes them along, a shorter one does not.
        var shift: Int {
            max(column - (item?.column ?? 0), contentColumn - oldContentColumn)
        }

        /// Whether text directly inside may move. Everywhere else it keeps its bytes, even where an item that is
        /// now above it takes it in. The space outside all items never changes, so text after a list stays.
        var movesItsText: Bool {
            successor != nil || shift != 0 || contentColumn != oldContentColumn
        }
    }

    /// A block of code or HTML inside an item that moves its text.
    private struct LiteralBlock {
        let startByte: Int
        /// Where the block's own text starts, before and after.
        let textColumn: Int
        let newTextColumn: Int
        /// The item that holds the block has its text here. A line further left would end the block.
        let contentColumn: Int
    }

    private static let codeIndent = MarkdownEditAssistant.codeIndent

    private let assistant: MarkdownEditAssistant
    private let change: Change
    private let selected: ClosedRange<Int>
    private let firstItem: MarkdownListItem
    private let lastLine: SourceLine

    private(set) var splices: [TextSplice] = []
    /// Starts of the selected lines that need no other walk.
    private(set) var visited: Set<Int> = []
    private(set) var firstItemMoved = false
    /// The number of the item that `split` adds.
    private(set) var newNumber: Int?

    private var containers = [Container()]
    /// The containers that the current line was inside before the edit, outermost first.
    private var open = [0]
    private var previousLineIsBlank = false
    private var literalBlock: LiteralBlock?

    private var style: ListIndentStyle?
    private var movedRange = 0..<0
    private var addedIndent: AddedIndent?
    /// The outermost container that an item left or arrived in. Below it nothing can change.
    private var outermostChanged: Int?

    init(
        _ change: Change,
        from item: MarkdownListItem,
        through lastLine: SourceLine,
        in assistant: MarkdownEditAssistant
    ) {
        self.assistant = assistant
        self.change = change
        self.lastLine = lastLine
        selected = item.line.start...lastLine.start
        firstItem = item
    }

    private var direction: ListShiftDirection? {
        guard case .shift(let direction) = change else {
            return nil
        }
        return direction
    }

    mutating func run() {
        let above = assistant.itemsAbove(firstItem)
        for item in above {
            _ = visit(item)
        }
        var line = above.last.map { assistant.source.line(after: $0.line) } ?? firstItem.line
        while let current = line, visit(current) {
            let skipsReplacedText = direction == nil && current.start == firstItem.line.start
            line = assistant.source.line(after: skipsReplacedText ? lastLine : lastLineToKeep(from: current))
        }
    }

    /// The end of the text or code that goes on with `line`, when all of it keeps its bytes. Otherwise `line`.
    private func lastLineToKeep(from line: SourceLine) -> SourceLine {
        let isItem = containers[open[open.count - 1]].item?.line.start == line.start
        guard !isItem, !selected.contains(line.start), open.allSatisfy(keepsItsText),
              let block = assistant.source.block(continuedBy: line)
        else {
            return line
        }
        return assistant.source.line(containingByte: block.upperBound - 1)
    }

    private func keepsItsText(_ container: Int) -> Bool {
        let old = containers[container]
        guard let successor = old.successor.map({ containers[$0] }) else {
            return !old.movesItsText
        }
        return old.shift == 0 && successor.contentColumn == old.oldContentColumn && !successor.lastItemIsOpen
    }

    /// Returns `false` when nothing further down can change.
    private mutating func visit(_ line: SourceLine) -> Bool {
        let isPastSelection = line.start > selected.upperBound
        if isPastSelection, outermostChanged == nil {
            return false
        }
        if movedRange.contains(line.start), selected.contains(line.start) {
            visited.insert(line.start)
        }
        let prefix = MarkdownLinePrefix(line.units)
        let indent = assistant.textIndent(of: line, prefix: prefix, quoteDepth: firstItem.quoteDepth)
        if let indent, indent.range.upperBound == line.units.count {
            previousLineIsBlank = true
            let parent = open[open.count - 1]
            if !indent.units.isEmpty, containers[parent].movesItsText,
               let block = assistant.source.literalBlock(on: line)
            {
                moveLiteral(line, indent, in: block, from: parent)
            }
            return true
        }
        let isBelowBlank = previousLineIsBlank
        defer {
            // An item that goes away leaves the line above it.
            previousLineIsBlank = change == .remove && line.start == firstItem.line.start && isBelowBlank
        }
        if let item = assistant.listItem(on: line, prefix: prefix, quoteDepth: firstItem.quoteDepth),
           item.quoteDepth == firstItem.quoteDepth
        {
            let startsQuote = indent == nil
            return (!startsQuote || leaveList(at: line) || line.start == firstItem.line.start) && visit(item)
        }
        guard let indent else {
            return assistant.source.continuesParagraph(line) || leaveList(at: line)
        }

        if indent.width < containers[open[open.count - 1]].oldContentColumn, assistant.source.continuesParagraph(line) {
            let owner = open.last { containers[$0].oldContentColumn <= indent.width } ?? 0
            resize(line, indent, by: containers[owner].shift)
            return true
        }
        guard close(to: indent.width) || !isPastSelection else {
            return false
        }
        placeText(line, indent)
        return open.count > 1 || containers[0].lastItemIsOpen || leaveList(at: line)
    }

    private mutating func leaveList(at line: SourceLine) -> Bool {
        containers = [Container()]
        open = [0]
        return line.start < firstItem.line.start
    }

    /// Returns whether changes are still possible.
    private mutating func close(to width: Int) -> Bool {
        while width < containers[open[open.count - 1]].oldContentColumn {
            open.removeLast()
        }
        return open[open.count - 1] >= outermostChanged ?? 0
    }

    private mutating func placeText(_ line: SourceLine, _ indent: LineIndent) {
        let oldParent = open[open.count - 1]
        var column = indent.width
        if containers[oldParent].movesItsText {
            if let block = assistant.source.literalBlock(on: line) {
                column += moveLiteral(line, indent, in: block, from: oldParent)
            } else {
                column = place(indent.width, from: oldParent)
                resize(line, indent, by: column - indent.width)
            }
        }
        containers[oldParent].lastItemBefore = nil
        endList(in: containers[oldParent].successor ?? oldParent, withTextAt: column)
    }

    /// Text that keeps its bytes can end up in the item above it. Then the list goes on below.
    private mutating func endList(in parent: Int, withTextAt column: Int) {
        guard let last = containers[parent].lastItem, column >= containers[last].contentColumn else {
            containers[parent].lastItemIsOpen = false
            return
        }
        if containers[parent].lastItemIsOpen {
            endList(in: last, withTextAt: column)
        }
    }

    /// Moves a line of code or HTML and leaves the text of it alone, also when that is only blanks. Returns how far.
    @discardableResult
    private mutating func moveLiteral(
        _ line: SourceLine,
        _ indent: LineIndent,
        in sourceBlock: MarkdownSource.LiteralBlock,
        from oldParent: Int
    ) -> Int {
        if literalBlock?.startByte != sourceBlock.startByte {
            let old = containers[oldParent]
            let new = containers[old.successor ?? oldParent]
            let startsOnMarkerLine = sourceBlock.startByte < line.byteRange.lowerBound
            let isIndentedCode = sourceBlock.kind == .indentedCode
            let isAtContentColumn = isIndentedCode || startsOnMarkerLine
            let codeIndent = isIndentedCode ? Self.codeIndent : 0
            literalBlock = LiteralBlock(
                startByte: sourceBlock.startByte,
                textColumn: isAtContentColumn ? old.oldContentColumn + codeIndent : indent.width,
                newTextColumn: isAtContentColumn ? new.contentColumn + codeIndent : place(indent.width, from: oldParent),
                contentColumn: new.contentColumn
            )
        }
        let block = literalBlock!
        let outerWidth = min(block.textColumn, indent.width)
        let isEmpty = indent.range.upperBound == line.units.count && indent.width <= block.textColumn
        let newOuterWidth = isEmpty
            ? min(indent.width, block.newTextColumn)
            : max(outerWidth + block.newTextColumn - block.textColumn, block.contentColumn)
        resize(line, indent, outerWidth: outerWidth, by: newOuterWidth - outerWidth)
        return newOuterWidth - outerWidth
    }

    /// The new column of something at `width` directly inside `oldParent`, as close as it can be while it stays
    /// directly inside the container it belongs in now.
    private func place(_ width: Int, from oldParent: Int) -> Int {
        let old = containers[oldParent]
        let new = containers[old.successor ?? oldParent]
        let offset = width - old.oldContentColumn
        var column = max(width + old.shift, new.contentColumn)
        let looksLikeCode = offset >= Self.codeIndent
        if looksLikeCode != (column - new.contentColumn >= Self.codeIndent) {
            column = new.contentColumn + offset
        }
        if new.lastItemIsOpen, let last = new.lastItem, column >= containers[last].contentColumn {
            column = min(new.contentColumn + offset, containers[last].contentColumn - 1)
        }
        return column
    }

    private mutating func visit(_ item: MarkdownListItem) -> Bool {
        let start = item.line.start
        let isPastSelection = start > selected.upperBound
        guard close(to: item.column) || !isPastSelection else {
            return false
        }

        let oldParent = open[open.count - 1]
        if case .insertAbove = change, start == firstItem.line.start {
            let step = countingStep(around: item, in: oldParent)
            addItem(Container(
                item: item,
                parent: oldParent,
                column: item.column,
                contentColumn: item.contentColumn,
                number: item.number,
                countingStep: step
            ))
        }
        var placed = Container(item: item, parent: containers[oldParent].successor ?? oldParent)
        placed.column = place(item.column, from: oldParent)
        var isMoved = false
        if direction != nil, selected.contains(start), !movedRange.contains(start) {
            visited.insert(start)
            if let target = target(for: item, in: oldParent) {
                (placed.parent, placed.column) = target
                isMoved = true
                movedRange = assistant.extent(of: item).range
                var outermost = oldParent
                if direction == .outdent, oldParent != 0 {
                    containers[oldParent].successor = containers.count
                    outermost = open[open.count - 2]
                }
                outermostChanged = min(outermostChanged ?? outermost, outermost)
            } else {
                placed.isHeld = true
            }
            if start == firstItem.line.start {
                firstItemMoved = isMoved
            }
        }
        renumber(&placed, item, from: oldParent, isMoved: isMoved)

        placed.contentColumn = item.contentColumn
        if placed.column != item.column || placed.number != item.number {
            let indent = resize(item.line, LineIndent(item.indent, in: item.line), by: placed.column - item.column)
            let oldDigits = item.line.units[item.digitsRange]
            var digits = Array(oldDigits)
            if let number = placed.number, number != item.number {
                digits = MarkdownLinePrefix.orderedDigits(number, replacing: oldDigits)
                splices.append(
                    TextSplice(start + item.digitsRange.lowerBound..<start + item.digitsRange.upperBound, digits)
                )
            }
            placed.contentColumn = item.contentColumn(indent: indent, digits: digits)
            if direction == nil, oldParent == outermostChanged, placed.column < item.column {
                keepText(of: item, in: &placed)
            }
        }

        if start == firstItem.line.start {
            let siblingBefore = containers[placed.parent]
            append(placed, to: oldParent)
            changeLastItem(on: item.line, siblingBefore: siblingBefore)
        } else {
            append(placed, to: oldParent)
        }

        let isUnchanged = placed.parent == oldParent && placed.column == item.column
            && placed.number == item.number && placed.contentColumn == item.contentColumn
        return !(isPastSelection && isUnchanged && oldParent == outermostChanged)
    }

    /// When Return takes an item away and the next one has to go left to stay out of the one above, more space behind
    /// its marker keeps its other lines where they are.
    private mutating func keepText(of item: MarkdownListItem, in placed: inout Container) {
        let padding = item.line.units[item.markerRange.upperBound..<item.contentStart]
        let missing = item.contentColumn - placed.contentColumn
        guard missing > 0, padding.count + missing <= Self.codeIndent, padding.allSatisfy({ $0 == .space }),
              let text = item.line.units[item.contentStart...].first, !text.isBlank,
              assistant.extent(of: item).lastLine.start > item.line.start
        else {
            return
        }
        let start = item.line.start + item.contentStart
        splices.append(.insert([UInt16](repeating: .space, count: missing), at: start, pushesSelection: false))
        placed.contentColumn = item.contentColumn
    }

    private mutating func append(_ placed: Container, to oldParent: Int) {
        open.append(containers.count)
        containers[oldParent].lastItemBefore = containers.count
        containers[placed.parent].lastItem = containers.count
        containers[placed.parent].lastItemIsOpen = true
        containers.append(placed)
    }

    /// Splits or removes the last item on the first line. `siblingBefore` is its parent before that line.
    private mutating func changeLastItem(on line: SourceLine, siblingBefore: Container) {
        let outermost = open.count
        switch change {
        case .shift, .insertAbove:
            break
        case .split:
            openItemsInside(line)
            let above = open[open.count - 1]
            var new = containers[above]
            guard let item = new.item, let number = item.number else {
                return
            }
            let step = countingStep(around: item, in: new.parent)
            newNumber = number + step
            new.number = newNumber
            new.countingStep = step
            new.contentColumn = item.contentColumn(
                indent: Array(line.units[item.indent]),
                digits: MarkdownLinePrefix.orderedDigits(number + step, replacing: line.units[item.digitsRange])
            )
            containers[above].successor = containers.count
            addItem(new)
        case .remove:
            openItemsInside(line)
            let parent = containers[open[open.count - 1]].parent
            let isOnlyItemOnLine = open.count == outermost
            containers[parent].lastItem = isOnlyItemOnLine ? siblingBefore.lastItem : nil
            containers[parent].lastItemIsOpen = isOnlyItemOnLine && siblingBefore.lastItemIsOpen
            outermostChanged = parent
        case .end:
            let parent = containers[open[outermost - 1]].parent
            containers[parent].lastItem = siblingBefore.lastItem
            containers[parent].lastItemIsOpen = siblingBefore.lastItemIsOpen
            outermostChanged = parent
        }
    }

    private func countingStep(around item: MarkdownListItem, in parent: Int) -> Int {
        assistant.countingStep(around: item, contentColumn: containers[parent].oldContentColumn) ?? 1
    }

    /// The items further right on the line of the last one, as in `- 1. a`.
    private mutating func openItemsInside(_ line: SourceLine) {
        let prefix = MarkdownLinePrefix(line.units)
        for item in containers[open[open.count - 1]].item!.withItemsOnItsLine(prefix: prefix).dropFirst() {
            let parent = open[open.count - 1]
            append(
                Container(item: item, parent: parent, column: item.column, contentColumn: item.contentColumn, number: item.number),
                to: parent
            )
        }
    }

    /// Puts an item that has no line in the old text at the end of its parent.
    private mutating func addItem(_ new: Container) {
        containers[new.parent].lastItem = containers.count
        containers[new.parent].lastItemIsOpen = true
        outermostChanged = new.parent
        containers.append(new)
    }

    /// Where Tab or Shift+Tab puts `item`, or `nil` when it stays.
    private mutating func target(for item: MarkdownListItem, in oldParent: Int) -> (parent: Int, column: Int)? {
        let parent = containers[oldParent]
        guard direction == .indent else {
            addedIndent = nil
            if oldParent != 0 {
                return (parent.parent, parent.column)
            }
            return canMoveToMargin(item) ? (0, 0) : nil
        }
        guard parent.lastItemBefore != nil, let sibling = parent.lastItem, !containers[sibling].isHeld else {
            return nil
        }
        let column = childColumn(in: containers[sibling], for: item)
        let indent = LineIndent(item.indent, in: item.line)
        var units: [UInt16] = []
        while style == .tabs, MarkdownListItem.columnWidth(of: indent.units + units, from: indent.origin) < column {
            units.append(.tab)
        }
        if MarkdownListItem.columnWidth(of: indent.units + units, from: indent.origin) != column {
            units = [UInt16](repeating: .space, count: max(0, column - item.column))
        }
        addedIndent = AddedIndent(column: item.column, units: units)
        return (sibling, column)
    }

    private mutating func childColumn(in parent: Container, for item: MarkdownListItem) -> Int {
        let style = style ?? assistant.indentStyle(around: item)
        self.style = style
        var limit = parent.contentColumn + Self.codeIndent - 1
        if let last = parent.lastItem {
            if parent.lastItemIsOpen {
                limit = min(limit, containers[last].contentColumn - 1)
            }
            if (parent.contentColumn...limit).contains(containers[last].column) {
                return containers[last].column
            }
        }
        let preferred = switch style {
        case .aligned: parent.contentColumn
        case .columns(let columns): parent.column + columns
        case .tabs: (item.origin + parent.contentColumn + 3) / 4 * 4 - item.origin
        }
        return (parent.contentColumn...limit).contains(preferred) ? preferred : parent.contentColumn
    }

    /// An indented item at the top level can move left when it is alone. Otherwise it would take in what follows.
    private func canMoveToMargin(_ item: MarkdownListItem) -> Bool {
        guard item.column > 0, !containers[0].lastItemIsOpen, selected.upperBound == item.line.start else {
            return false
        }
        guard let next = assistant.lineBelow(assistant.extent(of: item)),
              let indent = assistant.textIndent(of: next, quoteDepth: item.quoteDepth)
        else {
            return true
        }
        return indent.width < item.contentColumn - item.column && assistant.listItem(on: next) == nil
    }

    /// An item counts on from the one above it in its list. Without one, it starts a list: at 1 when that is a new list,
    /// and at the number of the item that went away when that is what is left of the old one.
    private func renumber(_ placed: inout Container, _ item: MarkdownListItem, from oldParent: Int, isMoved: Bool) {
        placed.number = item.number
        guard let number = item.number, change != .end else {
            return
        }
        func sibling(_ index: Int?) -> Container? {
            index.map { containers[$0] }.flatMap { $0.item!.marker.continuesList(of: item.marker) ? $0 : nil }
        }
        // An indented item at the top level can move to the margin and stay in its list.
        let changesList = placed.parent != oldParent
        placed.changedList = changesList
        let old = containers[oldParent]
        let new = containers[placed.parent]
        let oldSibling = sibling(old.lastItemBefore)
        let above = sibling(new.lastItemIsOpen ? new.lastItem : nil)
        // The item in between is gone. Right below text, only a list that starts with 1 is one.
        let isBelowText = old.lastItemBefore != nil && !new.lastItemIsOpen && !previousLineIsBlank
        // Return counts on up to the first gap only.
        if direction == nil, !isBelowText, let oldNumber = oldSibling?.item?.number, number != oldNumber + 1 {
            return
        }
        // Several items can go away in a row.
        let numberLeft = oldSibling.flatMap { direction == nil || $0.parent != oldParent ? $0.numberLeft : nil }
        placed.numberLeft = numberLeft ?? number

        func stepWithoutSibling() -> Int? {
            let stepBelow = isMoved && direction == .outdent
                ? assistant.countingStep(below: item, parentColumn: old.oldContentColumn, contentColumn: new.oldContentColumn)
                : nil
            return stepBelow ?? assistant.countingStep(around: item, contentColumn: old.oldContentColumn)
        }
        guard let above, let numberAbove = above.number else {
            if isBelowText || changesList && (isMoved || oldSibling != nil) {
                placed.number = 1
                placed.countingStep = stepWithoutSibling()
            } else if !changesList, let numberLeft {
                placed.number = numberLeft
            }
            return
        }
        if !changesList, let oldNumber = oldSibling?.item?.number {
            placed.countingStep = number == oldNumber ? 0 : 1
            let isSameSibling = old.lastItemBefore == new.lastItem
            if !isSameSibling || numberAbove != oldNumber {
                placed.number = numberAbove + (number >= oldNumber ? number - oldNumber : 1)
            }
            return
        }
        let siblingStep = above.countingStep ?? (above.changedList
            ? nil
            : assistant.countingStep(around: above.item!, contentColumn: new.oldContentColumn))
        let step = siblingStep ?? stepWithoutSibling() ?? 1
        placed.number = numberAbove + step
        placed.countingStep = step
    }

    @discardableResult
    private mutating func resize(
        _ line: SourceLine,
        _ indent: LineIndent,
        outerWidth: Int? = nil,
        by columns: Int
    ) -> [UInt16] {
        guard columns != 0 else {
            return Array(indent.units)
        }
        let new = indent.resized(
            outerWidth: outerWidth ?? indent.width,
            by: columns,
            adding: movedRange.contains(line.start) ? addedIndent : nil
        )
        let common = zip(indent.units, new).prefix { $0 == $1 }.count
        let space: [UInt16] = indent.needsSpaceAfterQuote && !new.isEmpty ? [.space] : []
        splices.append(
            TextSplice(
                line.start + indent.range.lowerBound + common..<line.start + indent.range.upperBound,
                space + new[common...]
            )
        )
        return new
    }
}
