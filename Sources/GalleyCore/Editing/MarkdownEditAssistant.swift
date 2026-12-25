/// Works out Markdown-aware edits for Enter, Tab and the formatting commands. It only reads.
///
/// Blocks and inline styles come from the live `DualGrammarEngine`, so "already bold" means what the user
/// sees. List and quote markers are read from the line's text, because the tree holds an error node instead
/// of a list item for an empty marker at the end of a file.
public struct MarkdownEditAssistant {
    let source: MarkdownSource

    public init(engine: DualGrammarEngine) {
        source = MarkdownSource(engine: engine)
    }

    private init(source: MarkdownSource) {
        self.source = source
    }

    /// For an edit at an empty item or right next to one. See `MarkdownSource.finishingItems(on:)`.
    func finishingItems(at selection: UTF16Range) -> MarkdownEditAssistant? {
        source.finishingItems(on: source.line(at: selection.lowerBound.rawValue)).map(MarkdownEditAssistant.init(source:))
    }

    /// `splices` must be in ascending order. `nil` when there are none or some overlap.
    func plan(_ splices: [TextSplice], selection: Range<Int>) -> MarkdownEditPlan? {
        guard let splices = splices.withoutOverlaps, let first = splices.first, let last = splices.last else {
            return nil
        }
        let range = first.range.lowerBound..<last.range.upperBound
        return MarkdownEditPlan(
            replacing: range,
            with: splices.applied(to: source.units(in: range), base: range.lowerBound),
            selecting: splices.mappedRange(selection)
        )
    }
}

extension MarkdownEditPlan {
    init?(replacing range: Range<Int>, with text: [UInt16], selecting selection: Range<Int>) {
        guard let replacementRange = UTF16Range(range), let newSelection = UTF16Range(selection) else {
            return nil
        }
        self.init(
            replacementRange: replacementRange,
            replacementText: String(decoding: text, as: UTF16.self),
            newSelection: newSelection
        )
    }
}

private extension UTF16Range {
    init?(_ range: Range<Int>) {
        guard let lower = UTF16CodeUnitOffset(exact: range.lowerBound) else {
            return nil
        }
        self.init(location: lower, length: range.count)
    }
}
