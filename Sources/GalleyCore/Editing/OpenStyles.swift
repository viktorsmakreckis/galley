/// The delimiters of one style around the caret, in document offsets.
struct StylePair: Sendable, Equatable {
    let style: MarkdownInlineStyle
    var opening: Range<Int>
    var closing: Range<Int>

    var content: Range<Int> {
        opening.upperBound..<closing.lowerBound
    }

    var range: Range<Int> {
        opening.lowerBound..<closing.upperBound
    }

    func shifted(opening openingDelta: Int, closing closingDelta: Int) -> StylePair {
        StylePair(
            style: style,
            opening: opening.shifted(by: openingDelta),
            closing: closing.shifted(by: closingDelta)
        )
    }

    /// Whether each of `others` is inside this pair, around it or next to it.
    func nests(with others: [StylePair]) -> Bool {
        others.allSatisfy { other in
            content.encloses(other.range) || other.content.encloses(range) || !range.overlaps(other.range)
        }
    }
}

/// The styles that are on at the caret because a shortcut turned them on, outermost first.
///
/// Which delimiters belong to the shortcut is known from the moment it puts them there. The text cannot always
/// tell: `report**.md**` is not bold by the rules of Markdown, and in front of `**bold**` a new pair reads as part
/// of the old one. Forgetting a pair is always safe, because the text is read again then.
public struct OpenStyles: Sendable, Equatable {
    var pairs: [StylePair]

    init(pairs: [StylePair]) {
        self.pairs = pairs
    }

    public init() {
        self.init(pairs: [])
    }

    /// Follows an edit anywhere in the document. A pair is forgotten when its delimiters are touched or a line
    /// break lands in it.
    public mutating func textChanged(in range: UTF16Range, to text: String) {
        guard !pairs.isEmpty else {
            return
        }
        textChanged(in: Range(range), to: Array(text.utf16))
    }

    mutating func textChanged(in range: Range<Int>, to text: [UInt16]) {
        let delta = text.count - range.count
        pairs = pairs.compactMap { pair in
            if pair.content.encloses(range) {
                return text.contains(where: \.isLineBreak) ? nil : pair.shifted(opening: 0, closing: delta)
            }
            if range.upperBound <= pair.opening.lowerBound {
                return pair.shifted(opening: delta, closing: delta)
            }
            return range.lowerBound >= pair.closing.upperBound ? pair : nil
        }
    }

    /// Forgets the pairs that `selection` has left. Right behind the closing delimiter still counts as in, so
    /// that another press can go back.
    public mutating func selectionChanged(to selection: UTF16Range) {
        selectionChanged(to: Range(selection))
    }

    mutating func selectionChanged(to selection: Range<Int>) {
        pairs.removeAll { !($0.opening.upperBound..<$0.closing.upperBound).encloses(selection) }
    }

    func after(_ plan: MarkdownEditPlan) -> OpenStyles {
        var next = self
        next.textChanged(in: plan.replacementRange, to: plan.replacementText)
        next.selectionChanged(to: plan.newSelection)
        return next
    }
}

/// What a style shortcut does, and the styles that are on after it.
public struct MarkdownStyleToggle: Sendable, Equatable {
    public let plan: MarkdownEditPlan
    public let openStyles: OpenStyles
}

extension Range<Int> {
    init(_ range: UTF16Range) {
        self = range.lowerBound.rawValue..<range.upperBound.rawValue
    }

    func shifted(by delta: Int) -> Range<Int> {
        lowerBound + delta..<upperBound + delta
    }
}
