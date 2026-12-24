/// One text replacement and the selection to show after it. Applying it is one undo step, unless it only
/// moves the caret.
public struct MarkdownEditPlan: Sendable, Equatable {
    public let replacementRange: UTF16Range
    public let replacementText: String
    public let newSelection: UTF16Range

    public var onlyMovesCaret: Bool {
        replacementRange.isEmpty && replacementText.isEmpty
    }
}

public enum MarkdownInlineStyle: Sendable, Equatable, Hashable, CaseIterable {
    case bold
    case italic
    case strikethrough
    case inlineCode
}

public enum ListShiftDirection: Sendable, Equatable, Hashable {
    case indent
    case outdent
}

public enum ListShiftResult: Sendable, Equatable {
    case edit(MarkdownEditPlan)
    /// The items are already at the margin, or one level deeper would stop them being list items.
    case atLimit
    /// Nothing selected is a list item, so Tab keeps its standard behavior.
    case notAList
}

struct TextSplice: Equatable {
    let range: Range<Int>
    let text: [UInt16]
    /// Whether a selection edge sitting exactly at an insertion point ends up after the inserted text.
    let pushesSelection: Bool

    init(_ range: Range<Int>, _ text: [UInt16], pushesSelection: Bool = true) {
        self.range = range
        self.text = text
        self.pushesSelection = pushesSelection
    }

    static func insert(_ text: [UInt16], at offset: Int, pushesSelection: Bool) -> TextSplice {
        TextSplice(offset..<offset, text, pushesSelection: pushesSelection)
    }

    static func delete(_ range: Range<Int>) -> TextSplice {
        TextSplice(range, [])
    }

    func shifted(by delta: Int) -> TextSplice {
        TextSplice(
            range.lowerBound + delta..<range.upperBound + delta,
            text,
            pushesSelection: pushesSelection
        )
    }
}

/// Splices in ascending order that do not overlap.
extension [TextSplice] {
    /// `nil` when two splices overlap, as when stray delimiters pair up with the ones just added.
    var withoutOverlaps: [TextSplice]? {
        zip(self, dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound } ? self : nil
    }

    func mappedOffset(_ offset: Int) -> Int {
        var delta = 0
        for splice in self {
            let range = splice.range
            let isBefore = range.upperBound < offset
                || (range.upperBound == offset && (!range.isEmpty || splice.pushesSelection))
            if isBefore {
                delta += splice.text.count - range.count
            } else if range.lowerBound < offset {
                return range.lowerBound + delta + Swift.min(offset - range.lowerBound, splice.text.count)
            }
        }
        return offset + delta
    }

    func mappedRange(_ range: Range<Int>) -> Range<Int> {
        let lower = mappedOffset(range.lowerBound)
        return lower..<Swift.max(lower, mappedOffset(range.upperBound))
    }

    /// Rewrites `units`, whose first unit sits at offset `base`.
    func applied(to units: [UInt16], base: Int = 0) -> [UInt16] {
        var result: [UInt16] = []
        result.reserveCapacity(units.count)
        var cursor = 0
        for splice in self {
            result.append(contentsOf: units[cursor..<splice.range.lowerBound - base])
            result.append(contentsOf: splice.text)
            cursor = splice.range.upperBound - base
        }
        result.append(contentsOf: units[cursor...])
        return result
    }
}
