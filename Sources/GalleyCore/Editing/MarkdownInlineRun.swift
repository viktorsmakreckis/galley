import Foundation

struct MarkdownInlineRun {
    let units: [UInt16]
    let spans: [InlineSpan]
    private let parser: InlineSpanParser

    init(units: [UInt16], parser: InlineSpanParser) {
        self.units = units
        self.parser = parser
        spans = parser.spans(in: units)
    }

    /// The styles around `caret`, outermost first, as the text shows them. A style that ends right before the
    /// caret counts too. Unless `asShown`, so do those that a letter typed at the caret would bring out.
    func pairs(around caret: Int, asShown: Bool = false) -> [StylePair] {
        func contains(_ span: InlineSpan) -> Bool {
            span.range.lowerBound < caret && caret <= span.range.upperBound
        }
        let shown = spans.filter(contains).compactMap(pair)
        guard !asShown, let typed = withLetter(at: caret) else {
            return shown
        }
        let around = typed.spans.filter { $0.content.contains(caret) }
            .compactMap { typed.pair(of: $0)?.shifted(opening: 0, closing: -1) }
        return (around + shown.filter { $0.closing.upperBound == caret })
            .sorted { $0.opening.lowerBound < $1.opening.lowerBound }
    }

    /// This run once a letter is typed at `caret`, when that gives more delimiters a partner. `**word ¦**` is not
    /// bold until then because of the space.
    private func withLetter(at caret: Int) -> MarkdownInlineRun? {
        // In `*.txt and ¦*.md`, the asterisk belongs to what follows.
        let next = units[caret...].first { !"*_~".utf16.contains($0) }
        guard caret == 0 || !units[caret - 1].isBlank || next?.isBlank ?? true else {
            return nil
        }
        let letter = TextSplice.insert([UInt16(ascii: "x")], at: caret, pushesSelection: false)
        let typed = MarkdownInlineRun(units: [letter].applied(to: units), parser: parser)
        return typed.spans.delimiterCount > spans.delimiterCount ? typed : nil
    }

    private func pair(of span: InlineSpan) -> StylePair? {
        MarkdownInlineStyle.allCases.first { $0.spanKind == span.kind }.map { style in
            let padding = codePadding(of: span)
            return StylePair(
                style: style,
                opening: span.opening.lowerBound..<span.opening.upperBound + padding,
                closing: span.closing.lowerBound - padding..<span.closing.upperBound
            )
        }
    }

    /// Whether `style` can start at `caret`. Not inside code or a delimiter, and not where a stray backtick or
    /// tilde would join the new delimiter.
    func canStart(_ style: MarkdownInlineStyle, at caret: Int) -> Bool {
        guard !isInsideUnstylableText(at: caret, for: style) else {
            return false
        }
        guard style == .inlineCode || style == .strikethrough else {
            return true
        }
        let delimiter = style.delimiter[0]
        let joinsText = caret > 0 && units[caret - 1] == delimiter
        let joinsStrayDelimiter = caret < units.count && units[caret] == delimiter
            && !spans.contains { $0.opening.lowerBound == caret }
        return !joinsText && !joinsStrayDelimiter
    }

    /// Splices that remove `style` from `selection`, or `nil` when no selected text has it or its delimiters
    /// cannot be told apart.
    func removal(of style: MarkdownInlineStyle, from selection: Range<Int>) -> [TextSplice]? {
        guard let target = core(of: selection, for: style) else {
            return nil
        }
        let styled = spans.filter { span in
            span.kind == style.spanKind && (style == .inlineCode
                ? span.range == target || span.content.encloses(target)
                : span.content.overlaps(target))
        }
        .compactMap(pair)
        guard let first = styled.first else {
            return looseDelimiters(of: style, around: target)
        }
        if styled.count == 1 {
            return [.delete(nearest(to: target, first.opening)), .delete(nearest(to: target, first.closing))].withoutOverlaps
        }
        return styled.flatMap { [.delete($0.opening), .delete($0.closing)] }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
            .withoutOverlaps
    }

    /// The part of the same run of asterisks that touches `target`. It does not matter to the text which part of
    /// `***` goes, but a selection that starts between them would move.
    private func nearest(to target: Range<Int>, _ delimiter: Range<Int>) -> Range<Int> {
        let gap = delimiter.upperBound <= target.lowerBound
            ? delimiter.upperBound..<target.lowerBound
            : target.upperBound..<max(target.upperBound, delimiter.lowerBound)
        guard units[gap].allSatisfy({ $0 == units[delimiter.lowerBound] }) else {
            return delimiter
        }
        return delimiter.shifted(by: delimiter.upperBound <= target.lowerBound ? gap.count : -gap.count)
    }

    /// Delimiters right around `target` that style nothing, as in `report*.md*`. Not those of its neighbors, as
    /// in `*a*b*c*`, and not escaped ones.
    private func looseDelimiters(of style: MarkdownInlineStyle, around target: Range<Int>) -> [TextSplice]? {
        let delimiter = style.delimiter
        let opening = target.lowerBound - delimiter.count..<target.lowerBound
        let closing = target.upperBound..<target.upperBound + delimiter.count
        guard (0..<units.count).encloses(opening.union(closing)),
              units[opening].elementsEqual(delimiter), units[closing].elementsEqual(delimiter),
              !spans.contains(where: { span in
                  [opening, closing].contains { $0.overlaps(span.opening) || $0.overlaps(span.closing) }
              })
        else {
            return nil
        }
        return [.delete(opening), .delete(closing)]
    }

    /// Splices that add `style` to `selection`, or `nil` when toggling again would not restore this exact text.
    func addition(of style: MarkdownInlineStyle, to selection: Range<Int>) -> [TextSplice]? {
        guard let target = core(of: selection, for: style),
              let (opening, closing) = delimiters(of: style, around: target)
        else {
            return nil
        }
        let splices = [
            TextSplice.insert(opening, at: target.lowerBound, pushesSelection: true),
            TextSplice.insert(closing, at: target.upperBound, pushesSelection: false)
        ]
        let styled = MarkdownInlineRun(units: splices.applied(to: units), parser: parser)
        let styledSelection = splices.mappedRange(selection)
        guard let inverse = styled.removal(of: style, from: styledSelection),
              inverse.applied(to: styled.units) == units,
              inverse.mappedRange(styledSelection) == selection
        else {
            return nil
        }
        return splices
    }

    /// The number of spaces inside each delimiter that are not part of the code, as in ``` `` `a` `` ```.
    private func codePadding(of span: InlineSpan) -> Int {
        let content = units[span.content]
        let isPadded = span.kind == .code && content.count > 2 && content.first == .space && content.last == .space
            && content.contains { $0 != .space }
        return isPadded ? 1 : 0
    }

    private func isInsideUnstylableText(at caret: Int, for style: MarkdownInlineStyle?) -> Bool {
        spans.contains { span in
            span.splitsDelimiter(at: caret)
                || (span.isOpaque(to: style) && span.range.lowerBound < caret && caret < span.range.upperBound)
        }
    }

    private func delimiters(
        of style: MarkdownInlineStyle,
        around target: Range<Int>
    ) -> (opening: [UInt16], closing: [UInt16])? {
        let delimiter = style.delimiter
        guard style == .inlineCode || style == .strikethrough else {
            return (delimiter, delimiter)
        }
        // A longer run of backticks or tildes would mean something else.
        let touchesDelimiter = (target.lowerBound > 0 && units[target.lowerBound - 1] == delimiter[0])
            || (target.upperBound < units.count && units[target.upperBound] == delimiter[0])
        guard !touchesDelimiter else {
            return nil
        }
        guard style == .inlineCode else {
            let startsOrEndsWithTilde = units[target].first == .tilde || units[target].last == .tilde
            return startsOrEndsWithTilde ? nil : (delimiter, delimiter)
        }

        let longestRun = backtickRuns()
            .filter { $0.overlaps(target) || !isPairedOrEscaped($0) }
            .map(\.count)
            .max() ?? 0
        let length = longestRun + 1
        let fence = [UInt16](repeating: .backtick, count: length)
        let content = units[target]
        // Three backticks and no closing run on the same line would open a code block.
        guard length < 3 || !content.contains(where: \.isLineBreak) else {
            return nil
        }
        let padding: [UInt16] = content.first == .backtick || content.last == .backtick ? [.space] : []
        return (fence + padding, padding + fence)
    }

    private func isPairedOrEscaped(_ run: Range<Int>) -> Bool {
        spans.contains { span in
            span.kind == .code
                ? span.opening == run || span.closing == run
                : span.kind == .atom && span.range.encloses(run)
        }
    }

    private func backtickRuns() -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var cursor = 0
        while let start = units[cursor...].firstIndex(of: .backtick) {
            let end = units[start...].firstIndex { $0 != .backtick } ?? units.count
            runs.append(start..<end)
            cursor = end
        }
        return runs
    }

    /// The part of `selection` that delimiters go around: no outer whitespace, no half-selected delimiters,
    /// and whole spans where the selection ends in the middle of one. `nil` when nothing is left.
    func core(of selection: Range<Int>, for style: MarkdownInlineStyle?) -> Range<Int>? {
        var core = units.withoutOuterSpaces(selection.clamped(to: 0..<units.count))
        for _ in 0...spans.count {
            let previous = core
            for span in spans where !core.isEmpty && span.range.overlaps(core) && !core.encloses(span.range) {
                let content = span.isOpaque(to: style) ? span.range.upperBound..<span.range.upperBound : span.content
                if content.encloses(core) {
                    continue
                }
                if content.overlaps(core) {
                    core = span.range.encloses(core) ? core.clamped(to: content) : core.union(span.range)
                } else if span.isOpaque(to: style) {
                    core = core.union(span.range)
                } else if span.opening.overlaps(core) {
                    core = core.lowerBound..<max(core.lowerBound, span.opening.lowerBound)
                } else {
                    core = min(core.upperBound, span.closing.upperBound)..<core.upperBound
                }
                core = units.withoutOuterSpaces(core)
            }
            if core == previous {
                break
            }
        }
        return core.isEmpty ? nil : core
    }

    /// Whether a link around `target` would sit inside another link, or contain one.
    func wouldNestLinks(_ target: Range<Int>) -> Bool {
        guard target.isEmpty else {
            return spans.contains { $0.kind == .link && $0.range.overlaps(target) }
        }
        let caret = target.lowerBound
        return isInsideUnstylableText(at: caret, for: nil) || spans.contains { span in
            span.kind == .link && span.range.lowerBound < caret && caret < span.range.upperBound
        }
    }

    /// Offsets of square brackets in `target` that would end the link text early.
    func unbalancedBrackets(in target: Range<Int>) -> [Int] {
        var open: [Int] = []
        var unbalanced: [Int] = []
        for offset in target where !spans.contains(where: { $0.isOpaque(to: nil) && $0.range.contains(offset) }) {
            if units[offset] == UInt16(ascii: "[") {
                open.append(offset)
            } else if units[offset] == UInt16(ascii: "]"), open.popLast() == nil {
                unbalanced.append(offset)
            }
        }
        return (unbalanced + open).sorted()
    }
}

extension [UInt16] {
    /// `range` without the whitespace at both ends, quote markers of continued lines included.
    func withoutOuterSpaces(_ range: Range<Int>) -> Range<Int> {
        let text = NSString(characters: self, length: count)
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, isWhitespace(at: lower) || isQuoteMarker(at: lower) {
            lower = NSMaxRange(text.rangeOfComposedCharacterSequence(at: lower))
        }
        while lower < upper {
            let last = text.rangeOfComposedCharacterSequence(at: upper - 1).location
            guard isWhitespace(at: last) || isQuoteMarker(at: last) else {
                break
            }
            upper = last
        }
        return lower..<Swift.max(lower, upper)
    }

    private func isWhitespace(at offset: Int) -> Bool {
        Unicode.Scalar(self[offset])?.properties.isWhitespace ?? false
    }

    /// Inline text can only have `>` at the start of a line when a block quote continues there.
    private func isQuoteMarker(at offset: Int) -> Bool {
        guard self[offset] == UInt16(ascii: ">") else {
            return false
        }
        let before = self[..<offset].last { !$0.isBlank && $0 != UInt16(ascii: ">") }
        return before?.isLineBreak ?? false
    }
}

private extension MarkdownInlineStyle {
    var spanKind: InlineSpan.Kind {
        switch self {
        case .bold:
            return .strong
        case .italic:
            return .emphasis
        case .strikethrough:
            return .strikethrough
        case .inlineCode:
            return .code
        }
    }
}

extension MarkdownInlineStyle {
    var delimiter: [UInt16] {
        switch self {
        case .bold:
            return Array("**".utf16)
        case .italic:
            return Array("*".utf16)
        case .strikethrough:
            return Array("~~".utf16)
        case .inlineCode:
            return Array("`".utf16)
        }
    }
}

extension Range<Int> {
    func encloses(_ other: Range<Int>) -> Bool {
        lowerBound <= other.lowerBound && other.upperBound <= upperBound
    }

    func union(_ other: Range<Int>) -> Range<Int> {
        Swift.min(lowerBound, other.lowerBound)..<Swift.max(upperBound, other.upperBound)
    }
}
