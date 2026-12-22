/// Works out Markdown-aware edits for Enter, Tab and the formatting commands. It only reads.
///
/// It reads from the live `DualGrammarEngine`, which the editor already keeps in step with every
/// keystroke, instead of from the text view's string:
/// - The gap buffer and offset bridge give the lines around the selection without copying the document.
/// - The block tree says whether a line sits in fenced code or frontmatter. Finding that in the text
///   would mean scanning back to the top of the file on every Enter.
/// - List and quote markers are read from the line's text, because the tree holds an error node
///   instead of a list item for an empty marker at the end of a file.
/// - Bold, italic, code and links come from an inline parse of just the paragraph being changed, with
///   the same grammar the editor renders with, so "already bold" means what the user sees.
public struct MarkdownEditAssistant {
    let source: MarkdownSource
    let lineEndingProfile: LineEndingProfile

    public init(engine: DualGrammarEngine, lineEndingProfile: LineEndingProfile = .lf) {
        source = MarkdownSource(engine: engine)
        self.lineEndingProfile = lineEndingProfile
    }

    /// `splices` must be in ascending order.
    func plan(_ splices: [TextSplice], selection: Range<Int>) -> MarkdownEditPlan? {
        guard let first = splices.first, let last = splices.last else {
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
