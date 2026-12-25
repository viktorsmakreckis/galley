import AppKit

/// Finds text where the user sees it. TextKit lays a finished table row out as one tiny line of Markdown, so its own
/// answer for any point in the row is the end of that line. It also forgets the column of Up and Down in short lines.
final class GalleySelectionNavigation: NSTextSelectionNavigation {
    private weak var layoutManager: NSTextLayoutManager?

    init(layoutManager: NSTextLayoutManager) {
        self.layoutManager = layoutManager
        super.init(dataSource: layoutManager)
    }

    // MARK: Pointer

    private struct Press {
        let point: CGPoint
        let caret: Int
        /// The caret goes to the nearest edge of the character under the pointer, which is where the next word can start.
        let character: Range<Int>
    }

    private var firstPress: Press?
    private var isRepeatedPress = false

    /// The first click of a double-click opens the row, and that moves the text away from under the pointer. The
    /// second one still means the word that was there.
    func press(at point: CGPoint, clickCount: Int) {
        isRepeatedPress = clickCount > 1
        guard !isRepeatedPress else {
            return
        }
        firstPress = press(at: point)
    }

    private func press(at point: CGPoint) -> Press? {
        let fragment = layoutManager?.textLayoutFragment(for: point) as? GalleyLayoutFragment
        guard let press = fragment?.finishedPress(atContainerPoint: point),
              let text = (layoutManager?.textContentManager as? NSTextContentStorage)?.textStorage?.mutableString,
              press.character < text.length
        else {
            return nil
        }
        let character = text.rangeOfComposedCharacterSequence(at: press.character)
        return Press(point: point, caret: press.caret, character: character.lowerBound..<character.upperBound)
    }

    var isPressOnFinishedRow: Bool {
        firstPress != nil && !isRepeatedPress
    }

    private func repeatedPress(at point: CGPoint) -> Press? {
        guard isRepeatedPress, let firstPress,
              hypot(firstPress.point.x - point.x, firstPress.point.y - point.y) < 4
        else {
            return nil
        }
        return firstPress
    }

    override func textSelections(
        interactingAt point: CGPoint,
        inContainerAt location: any NSTextLocation,
        anchors: [NSTextSelection],
        modifiers: NSTextSelectionNavigation.Modifier = [],
        selecting: Bool,
        bounds: CGRect
    ) -> [NSTextSelection] {
        guard let press = repeatedPress(at: point) ?? press(at: point),
              let pointed = textRange(press.caret..<press.caret)
        else {
            return trimmed(
                super.textSelections(
                    interactingAt: point, inContainerAt: location, anchors: anchors, modifiers: modifiers,
                    selecting: selecting, bounds: bounds
                )
            )
        }
        guard modifiers.contains(.extend), let anchor = anchors.first, let fixed = anchor.textRanges.first else {
            return [NSTextSelection(pointed.location, affinity: .downstream)]
        }
        let reached = anchor.granularity == .character ? pointed : textRange(press.character) ?? pointed
        let isBackward = reached.location.compare(fixed.location) == .orderedAscending
        let start = isBackward ? reached.location : fixed.location
        let end = reached.endLocation.compare(fixed.endLocation) == .orderedDescending ? reached.endLocation : fixed.endLocation
        guard let range = NSTextRange(location: start, end: end) else {
            return [anchor]
        }
        let selection = NSTextSelection(
            range: range, affinity: isBackward ? .upstream : .downstream, granularity: anchor.granularity
        )
        return trimmed([
            anchor.granularity == .character ? selection : textSelection(for: anchor.granularity, enclosing: selection)
        ])
    }

    override func textSelection(
        for granularity: NSTextSelection.Granularity,
        enclosing point: CGPoint,
        inContainerAt location: any NSTextLocation
    ) -> NSTextSelection? {
        guard let press = repeatedPress(at: point) ?? press(at: point) else {
            return super.textSelection(for: granularity, enclosing: point, inContainerAt: location)
        }
        return selection(for: granularity, around: press)
    }

    private func selection(for granularity: NSTextSelection.Granularity, around press: Press) -> NSTextSelection? {
        textRange(press.character).flatMap {
            let selection = NSTextSelection(range: $0, affinity: .downstream, granularity: .character)
            return trimmed([textSelection(for: granularity, enclosing: selection)]).first
        }
    }

    func caretInFinishedRow(at point: CGPoint) -> Int? {
        press(at: point)?.caret
    }

    /// What a menu opened in a finished row is about: the selected text under the pointer, the word there, or a caret
    /// in the blank part of a cell. AppKit finds the text for a menu without asking this object.
    func rangeForMenu(at point: CGPoint, selected: [NSRange]) -> NSRange? {
        guard let press = press(at: point), let fragment = layoutManager?.textLayoutFragment(for: point) as? GalleyLayoutFragment else {
            return nil
        }
        let isOnText = fragment.boxes(ofText: press.character, at: fragment.layoutFragmentFrame.origin)
            .contains { $0.minX <= point.x && point.x <= $0.maxX }
        let pointed = selected.first {
            isOnText
                ? NSLocationInRange(press.character.lowerBound, $0)
                : $0.location < press.caret && press.caret < NSMaxRange($0)
        }
        if let pointed {
            return pointed
        }
        guard isOnText, let word = selection(for: .word, around: press)?.textRanges.first else {
            return NSRange(location: press.caret, length: 0)
        }
        let start = offset(of: word.location)
        return NSRange(location: start, length: offset(of: word.endLocation) - start)
    }

    /// Takes hidden Markdown off the end of selected text, such as the `**` after a bold word.
    private func trimmed(_ selections: [NSTextSelection]) -> [NSTextSelection] {
        selections.map(withWholeEscape).map { selection in
            guard let range = selection.textRanges.first, !range.isEmpty,
                  let row = fragment(at: range.endLocation), row.isRenderedTableRow,
                  let end = location(at: row.endOfFinishedText(before: offset(of: range.endLocation))),
                  end.compare(range.location) == .orderedDescending, end.compare(range.endLocation) == .orderedAscending,
                  let text = NSTextRange(location: range.location, end: end)
            else {
                return selection
            }
            return NSTextSelection(range: text, affinity: selection.affinity, granularity: selection.granularity)
        }
    }

    private func withWholeEscape(_ selection: NSTextSelection) -> NSTextSelection {
        guard let range = selection.textRanges.first, !range.isEmpty, let row = fragment(at: range.location),
              let start = location(at: row.startOfEscape(at: offset(of: range.location))),
              start.compare(range.location) == .orderedAscending,
              let text = NSTextRange(location: start, end: range.endLocation)
        else {
            return selection
        }
        return NSTextSelection(range: text, affinity: selection.affinity, granularity: selection.granularity)
    }

    // MARK: Up and Down

    /// A caret. Where a line wraps, the same offset is the end of one line and the start of the next.
    private struct Place {
        let offset: Int
        let isAtLineEnd: Bool
    }

    private struct Column {
        let x: CGFloat
        /// The caret that `x` comes from. Showing or hiding Markdown moves the text, but this line still goes back to it.
        let origin: Place
        /// Where Up and Down left the caret.
        var caret: Place
        /// The caret before the last step with Shift, when that step found no more lines and went to the start or end of
        /// the text.
        var beforeEdge: Place?
    }

    private struct Line {
        let fragment: GalleyLayoutFragment
        let number: Int
    }

    private var column: Column?
    private var isMovingVertically = false
    private var fixedEnd: Int?

    /// Only the commands for Up and Down keep the column. An input method moves in its own text and does without.
    /// `fixedEnd` is the end of selected text that stays with Shift.
    func moveVertically(fixedEnd: Int?, _ move: () -> Void) {
        self.fixedEnd = fixedEnd
        isMovingVertically = true
        defer { isMovingVertically = false }
        move()
    }

    /// Call this when the caret goes somewhere by other means.
    func forgetColumn() {
        if !isMovingVertically {
            column = nil
        }
    }

    override func destinationSelection(
        for selection: NSTextSelection,
        direction: NSTextSelectionNavigation.Direction,
        destination: NSTextSelectionNavigation.Destination,
        extending: Bool,
        confined: Bool
    ) -> NSTextSelection? {
        guard isMovingVertically, destination == .character, direction == .up || direction == .down,
              let selected = selection.textRanges.first
        else {
            return super.destinationSelection(
                for: selection, direction: direction, destination: destination, extending: extending, confined: confined
            )
        }
        let isDown = direction == .down
        let movesEnd = extending ? fixedEnd == offset(of: selected.location) : isDown
        let offset = offset(of: movesEnd ? selected.endLocation : selected.location)
        let caret = Place(
            offset: offset,
            isAtLineEnd: column?.caret.isAtLineEnd ?? (selected.isEmpty ? selection.affinity == .upstream : movesEnd)
        )
        guard let line = line(of: caret) else {
            return super.destinationSelection(
                for: selection, direction: direction, destination: destination, extending: extending, confined: confined
            )
        }
        var column = column ?? Column(x: x(of: caret, on: line), origin: caret, caret: caret)
        let beforeEdge = extending ? column.beforeEdge : nil
        column.beforeEdge = nil
        if let beforeEdge, isDown != (column.caret.offset > 0) {
            column.caret = beforeEdge
        } else if let next = next(to: line, isDown: isDown, atX: column.x) {
            let isBack = self.line(of: column.origin).map { $0.fragment === next.fragment && $0.number == next.number } ?? false
            column.caret = isBack ? column.origin : place(on: next, atX: column.x)
        } else {
            let edge = isDown ? lengthOfText : 0
            if extending {
                column.beforeEdge = column.caret.offset == edge ? beforeEdge : column.caret
            }
            column.caret = Place(offset: edge, isAtLineEnd: false)
        }
        self.column = column
        guard let end = location(at: column.caret.offset) else {
            return nil
        }
        guard extending else {
            return NSTextSelection(end, affinity: column.caret.isAtLineEnd ? .upstream : .downstream)
        }
        let fixed = movesEnd ? selected.location : selected.endLocation
        let isBackward = end.compare(fixed) == .orderedAscending
        return NSTextRange(location: isBackward ? end : fixed, end: isBackward ? fixed : end).map {
            NSTextSelection(range: $0, affinity: isBackward ? .upstream : .downstream, granularity: .character)
        }
    }

    private func line(of caret: Place) -> Line? {
        let isEndOfText = caret.offset == lengthOfText
        guard let location = location(at: isEndOfText ? max(0, caret.offset - 1) : caret.offset),
              let fragment = fragment(at: location)
        else {
            return nil
        }
        if let place = fragment.finishedPlace(ofOffset: caret.offset, isAtLineEnd: caret.isAtLineEnd) {
            return Line(fragment: fragment, number: place.line)
        }
        let local = caret.offset - self.offset(of: fragment.rangeInElement.location)
        let lines = fragment.textLineFragments
        guard var number = lines.lastIndex(where: { $0.characterRange.location <= local }) else {
            return nil
        }
        // The empty line after the last line break is a line of its own, not a place where the text wraps.
        if caret.isAtLineEnd, number > 0, lines[number].characterRange.location == local, lines[number].characterRange.length > 0 {
            number -= 1
        }
        return Line(fragment: fragment, number: number)
    }

    private func next(to line: Line, isDown: Bool, atX x: CGFloat) -> Line? {
        let number = line.number + (isDown ? 1 : -1)
        if (0..<lineCount(of: line.fragment, atX: x)).contains(number) {
            return Line(fragment: line.fragment, number: number)
        }
        var fragment = line.fragment
        repeat {
            let edge = offset(of: isDown ? fragment.rangeInElement.endLocation : fragment.rangeInElement.location)
            guard isDown ? edge < lengthOfText : edge > 0,
                  let place = location(at: isDown ? edge : edge - 1), let neighbor = self.fragment(at: place)
            else {
                return nil
            }
            fragment = neighbor
        } while fragment.isFoldedDelimiterRow
        return Line(fragment: fragment, number: isDown ? 0 : lineCount(of: fragment, atX: x) - 1)
    }

    private func lineCount(of fragment: GalleyLayoutFragment, atX x: CGFloat) -> Int {
        fragment.finishedLineCount(atX: x) ?? fragment.textLineFragments.count
    }

    private func place(on line: Line, atX x: CGFloat) -> Place {
        if let found = line.fragment.finishedOffset(atX: x, line: line.number) {
            return Place(offset: found.offset, isAtLineEnd: found.isAtLineEnd)
        }
        // Asking TextKit for the text at a point gives the end of the whole text until the next layout pass.
        let text = line.fragment.textLineFragments[line.number]
        let isLast = line.number == line.fragment.textLineFragments.count - 1
        let string = text.attributedString.string as NSString
        let start = text.characterRange.location
        let end = NSMaxRange(text.characterRange)
        var best = (index: start, distance: CGFloat.greatestFiniteMagnitude)
        var index = start
        while index <= end {
            let distance = abs(self.x(ofCharacter: index, on: line) - x)
            if distance < best.distance {
                best = (index, distance)
            }
            guard index < end else {
                break
            }
            let character = string.rangeOfComposedCharacterSequence(at: index)
            if string.substring(with: character).first?.isNewline == true {
                break
            }
            index = NSMaxRange(character)
        }
        return Place(
            offset: offset(of: line.fragment.rangeInElement.location) + best.index,
            isAtLineEnd: !isLast && best.index == end
        )
    }

    private func x(of caret: Place, on line: Line) -> CGFloat {
        line.fragment.finishedPlace(ofOffset: caret.offset, isAtLineEnd: caret.isAtLineEnd)?.x
            ?? x(ofCharacter: caret.offset - offset(of: line.fragment.rangeInElement.location), on: line)
    }

    private func x(ofCharacter index: Int, on line: Line) -> CGFloat {
        let text = line.fragment.textLineFragments[line.number]
        return line.fragment.layoutFragmentFrame.minX + text.typographicBounds.minX + text.locationForCharacter(at: index).x
    }

    // MARK: Places in the text

    private var lengthOfText: Int {
        layoutManager.map { offset(of: $0.documentRange.endLocation) } ?? 0
    }

    private func offset(of location: any NSTextLocation) -> Int {
        layoutManager.map { $0.offset(from: $0.documentRange.location, to: location) } ?? 0
    }

    private func location(at offset: Int) -> (any NSTextLocation)? {
        layoutManager.flatMap { $0.location($0.documentRange.location, offsetBy: offset) }
    }

    private func textRange(_ range: Range<Int>) -> NSTextRange? {
        guard let start = location(at: range.lowerBound) else {
            return nil
        }
        return NSTextRange(location: start, end: location(at: range.upperBound))
    }

    private func fragment(at location: any NSTextLocation) -> GalleyLayoutFragment? {
        layoutManager?.ensureLayout(for: NSTextRange(location: location))
        return layoutManager?.textLayoutFragment(for: location) as? GalleyLayoutFragment
    }
}
