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

    /// The other side of the closing delimiter next to `caret` when it ends text in `style`. `nil` anywhere
    /// else, and in an empty pair of delimiters, which `removal` takes away.
    func caretAcrossClosingDelimiter(of style: MarkdownInlineStyle, from caret: Int) -> Int? {
        let innermostFirst = spans.reversed().filter { $0.kind == style.spanKind }
        let places = innermostFirst.flatMap(closingDelimiterPlaces)
        guard let target = places.first(where: { $0.lowerBound == caret })?.upperBound
            ?? places.first(where: { $0.upperBound == caret })?.lowerBound
        else {
            return nil
        }
        let isInsideDelimiters = spans.contains { $0.splitsDelimiter(at: caret) }
        return isInsideDelimiters || huggingDelimiters(of: style, around: caret..<caret) == nil ? target : nil
    }

    /// Ends `style` in `**word ¦**` by putting the closing delimiter right after the word. The caret
    /// belongs after the splice.
    func closingDelimiterBeforeBlanks(of style: MarkdownInlineStyle, at caret: Int) -> TextSplice? {
        let end = caret + style.delimiter.count
        guard withLetter(at: caret)?.caretAcrossClosingDelimiter(of: style, from: caret + 1) == end + 1 else {
            return nil
        }
        let textEnd = trimmed(0..<caret).upperBound
        let splice = TextSplice(textEnd..<end, Array(units[caret..<end] + units[textEnd..<caret]))
        // In `**one *two* **` the grammar only finds the italic word once more bold text follows. In `**a\ **`
        // the backslash would escape the delimiter.
        let ended = MarkdownInlineRun(units: [splice, Self.letter(at: end)].applied(to: units), parser: parser)
        return ended.caretAcrossClosingDelimiter(of: style, from: textEnd) == textEnd + style.delimiter.count ? splice : nil
    }

    /// This run once a letter is typed at `caret`, when a style ends there. Until then `**word ¦**` is not
    /// bold because of the space, and the grammar can read its delimiters as something else.
    private func withLetter(at caret: Int) -> MarkdownInlineRun? {
        guard caret > 0, isWhitespace(units[caret - 1]), !spans.contains(where: { $0.opening.contains(caret) }) else {
            return nil
        }
        let typed = MarkdownInlineRun(units: [Self.letter(at: caret)].applied(to: units), parser: parser)
        return typed.spans.contains { $0.kind != .code && $0.closing.lowerBound == caret + 1 } ? typed : nil
    }

    private static func letter(at offset: Int) -> TextSplice {
        .insert([UInt16(ascii: "x")], at: offset, pushesSelection: false)
    }

    /// Splices for this run from those for `withLetter(at: caret)`.
    private static func withoutLetter(at caret: Int, _ splices: [TextSplice]) -> [TextSplice] {
        splices.map { $0.range.lowerBound > caret ? $0.shifted(by: -1) : $0 }
    }

    /// Where the closing delimiter of `span` can be. In `***both***` bold and italic can end in either order,
    /// so each has two places. The space that pads `` `a` `` counts as part of the delimiter.
    private func closingDelimiterPlaces(of span: InlineSpan) -> [Range<Int>] {
        let closing = span.closing
        guard span.kind != .code else {
            return [closing.lowerBound - codePadding(of: span)..<closing.upperBound, closing]
        }
        let twin = spans.first { other in
            [span.kind, other.kind].contains(.strong) && [span.kind, other.kind].contains(.emphasis)
                && (other.content == span.range || other.range == span.content)
                && units[other.closing.lowerBound] == units[closing.lowerBound]
        }
        guard let twin else {
            return [closing]
        }
        let both = min(closing.lowerBound, twin.closing.lowerBound)..<max(closing.upperBound, twin.closing.upperBound)
        // After a stray `***`, the grammar counts part of an empty pair as text.
        guard !units.isDelimiter(units[both.lowerBound], at: both.lowerBound - 1) else {
            return [closing]
        }
        return [
            both.lowerBound..<both.lowerBound + closing.count,
            both.upperBound - closing.count..<both.upperBound
        ]
    }

    /// Splices that remove `style` from `selection`, or `nil` when no selected text has it.
    func removal(of style: MarkdownInlineStyle, from selection: Range<Int>) -> [TextSplice]? {
        let caret = selection.lowerBound
        if selection.isEmpty, let typed = withLetter(at: caret) {
            return typed.removal(of: style, from: caret..<caret + 1).map { Self.withoutLetter(at: caret, $0) }
        }
        if selection.isEmpty, let split = spans.last(where: { $0.splitsDelimiter(at: selection.lowerBound) }) {
            guard split.kind == style.spanKind else {
                return nil
            }
            // After a stray `**`, the grammar takes the middle of an empty `****` as the closing delimiter.
            return huggingDelimiters(of: style, around: selection) ?? removal(of: split)
        }
        guard let target = selection.isEmpty ? selection : core(of: selection, for: style) else {
            return nil
        }
        if let hugging = huggingDelimiters(of: style, around: target) {
            return hugging
        }

        let styled = spans.filter { span in
            guard span.kind == style.spanKind else {
                return false
            }
            if target.isEmpty {
                return span.content.lowerBound <= target.lowerBound && target.upperBound <= span.content.upperBound
            }
            return style == .inlineCode
                ? span.range == target || span.content.encloses(target)
                : span.content.overlaps(target)
        }
        guard let innermost = styled.last else {
            return nil
        }
        if target.isEmpty {
            return removal(of: innermost)
        }
        let splices = styled.flatMap(removal(of:)).sorted { $0.range.lowerBound < $1.range.lowerBound }
        // In malformed text the grammar can count one delimiter towards two spans.
        let areDisjoint = zip(splices, splices.dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound }
        return areDisjoint ? splices : nil
    }

    /// Splices that add `style` to `selection`, or `nil` when toggling again would not restore this exact text.
    func addition(of style: MarkdownInlineStyle, to selection: Range<Int>) -> [TextSplice]? {
        let caret = selection.lowerBound
        if selection.isEmpty, let typed = withLetter(at: caret) {
            return typed.addition(of: style, to: caret..<caret + 1).map { Self.withoutLetter(at: caret, $0) }
        }
        guard let target = selection.isEmpty ? selection : core(of: selection, for: style),
              !isInsideUnstylableText(target, for: style),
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

    private func removal(of span: InlineSpan) -> [TextSplice] {
        let padding = codePadding(of: span)
        return [
            .delete(span.opening.lowerBound..<span.opening.upperBound + padding),
            .delete(span.closing.lowerBound - padding..<span.closing.upperBound)
        ]
    }

    /// The number of spaces inside each delimiter that are not part of the code, as in ``` `` `a` `` ```.
    private func codePadding(of span: InlineSpan) -> Int {
        let content = units[span.content]
        let isPadded = span.kind == .code && content.count > 2 && content.first == .space && content.last == .space
            && content.contains { $0 != .space }
        return isPadded ? 1 : 0
    }

    /// Delimiters typed directly against `target`, whether or not they parse as a span. This is what
    /// finds an empty pair around the caret.
    private func huggingDelimiters(of style: MarkdownInlineStyle, around target: Range<Int>) -> [TextSplice]? {
        let delimiter = style.delimiter
        let run = delimiterRun(delimiter[0], around: target)
        let isPresent: Bool
        switch style {
        case .bold, .strikethrough:
            isPresent = run >= 2
        case .italic:
            // `***` is bold plus italic, so an odd run is what carries the italic.
            isPresent = !run.isMultiple(of: 2)
        case .inlineCode:
            isPresent = target.isEmpty && run == 1
        }
        guard isPresent else {
            return nil
        }
        return [
            .delete(target.lowerBound - delimiter.count..<target.lowerBound),
            .delete(target.upperBound..<target.upperBound + delimiter.count)
        ]
    }

    /// Length of the run of `delimiter` found on both sides of `target`.
    ///
    /// Escaped delimiters and those of a span that only sits next to `target`, as in `**a**[b]`, do not
    /// count. An empty pair after a stray `**` is the exception: the grammar pairs its first half with the stray one.
    private func delimiterRun(_ delimiter: UInt16, around target: Range<Int>) -> Int {
        func length(countingNeighbors: Bool) -> (before: Int, after: Int) {
            func counts(_ offset: Int) -> Bool {
                units.isDelimiter(delimiter, at: offset)
                    && !spans.contains { $0.kind == .atom && $0.range.contains(offset) }
                    && (countingNeighbors || !isNeighborDelimiter(offset, of: target))
            }
            var lower = target.lowerBound
            while lower > 0, counts(lower - 1) {
                lower -= 1
            }
            var upper = target.upperBound
            while upper < units.count, counts(upper) {
                upper += 1
            }
            return (target.lowerBound - lower, upper - target.upperBound)
        }

        let own = length(countingNeighbors: false)
        let all = length(countingNeighbors: true)
        let isAfterStrayDelimiter = target.isEmpty && all.before == all.after
            && (own.before < all.before) != (own.after < all.after)
        return isAfterStrayDelimiter ? all.before : min(own.before, own.after)
    }

    private func isNeighborDelimiter(_ offset: Int, of target: Range<Int>) -> Bool {
        spans.contains { span in
            guard span.opening.contains(offset) || span.closing.contains(offset) else {
                return false
            }
            return target.isEmpty
                ? target.lowerBound <= span.range.lowerBound || target.lowerBound >= span.range.upperBound
                : !span.range.overlaps(target)
        }
    }

    private func isInsideUnstylableText(_ target: Range<Int>, for style: MarkdownInlineStyle?) -> Bool {
        target.isEmpty && spans.contains { span in
            span.splitsDelimiter(at: target.lowerBound)
                || (span.isOpaque(to: style) && span.range.lowerBound < target.lowerBound
                    && target.lowerBound < span.range.upperBound)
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
        if target.isEmpty {
            return (delimiter, delimiter)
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
        var core = trimmed(selection.clamped(to: 0..<units.count))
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
                core = trimmed(core)
            }
            if core == previous {
                break
            }
        }
        return core.isEmpty ? nil : core
    }

    private func trimmed(_ range: Range<Int>) -> Range<Int> {
        let text = NSString(string: String(decoding: units, as: UTF16.self))
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, isWhitespace(units[lower]) || isQuoteMarker(at: lower) {
            lower = NSMaxRange(text.rangeOfComposedCharacterSequence(at: lower))
        }
        while lower < upper {
            let last = text.rangeOfComposedCharacterSequence(at: upper - 1).location
            guard isWhitespace(units[last]) || isQuoteMarker(at: last) else {
                break
            }
            upper = last
        }
        return lower..<max(lower, upper)
    }

    private func isWhitespace(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit)?.properties.isWhitespace ?? false
    }

    /// Inline text can only have `>` at the start of a line when a block quote continues there.
    private func isQuoteMarker(at offset: Int) -> Bool {
        guard units[offset] == UInt16(ascii: ">") else {
            return false
        }
        let before = units[..<offset].last { !$0.isBlank && $0 != UInt16(ascii: ">") }
        return before?.isLineBreak ?? false
    }

    /// Whether a link around `target` would sit inside another link, or contain one.
    func wouldNestLinks(_ target: Range<Int>) -> Bool {
        isInsideUnstylableText(target, for: nil) || spans.contains { span in
            guard span.kind == .link else {
                return false
            }
            return target.isEmpty
                ? span.range.lowerBound < target.lowerBound && target.lowerBound < span.range.upperBound
                : span.range.overlaps(target)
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

private extension Range<Int> {
    func encloses(_ other: Range<Int>) -> Bool {
        lowerBound <= other.lowerBound && other.upperBound <= upperBound
    }

    func union(_ other: Range<Int>) -> Range<Int> {
        Swift.min(lowerBound, other.lowerBound)..<Swift.max(upperBound, other.upperBound)
    }
}
