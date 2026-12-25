extension MarkdownEditAssistant {
    /// Turns `style` on or off at `selection`, which is a caret or the space in an empty pair.
    ///
    /// Turning it on puts an empty pair of delimiters around the caret. Turning it off at the end of the styled
    /// text moves the caret behind the closing delimiter, and another press goes back in. In the middle of
    /// styled text the delimiters go away.
    func toggle(_ style: MarkdownInlineStyle, at selection: Range<Int>, openStyles: OpenStyles) -> MarkdownStyleToggle? {
        guard let (placed, pairs) = stylePairs(around: selection, openStyles: openStyles) else {
            return nil
        }
        let caret = selection.upperBound
        if let index = pairs.lastIndex(where: { $0.style == style && caret < $0.closing.upperBound }) {
            let isInClosing = caret > pairs[index].closing.lowerBound
            let end = pairs[index].closing.lowerBound
            return self.end(at: index, of: pairs, selection: isInClosing ? end..<end : selection)
        }
        if let pair = pairs.last(where: { $0.style == style }) {
            let target = pair.closing.lowerBound
            return finish(replacing: target..<target, with: [], caret: target, pairs: pairs)
        }
        let isInCode = pairs.last { $0.content.encloses(selection) }?.style == .inlineCode
        guard !isInCode, placed.run.canStart(style, at: placed.selection.lowerBound) else {
            return nil
        }
        return start(style, at: selection, in: pairs)
    }

    /// The styles around `selection`, outermost first, and the text they are in. `asShown` leaves out marks that only
    /// pair up once a letter is typed at the caret.
    private func stylePairs(
        around selection: Range<Int>,
        openStyles: OpenStyles,
        asShown: Bool = false
    ) -> (placed: PlacedRun, pairs: [StylePair])? {
        var open = openStyles
        open.selectionChanged(to: selection)
        // Inside a known pair, only its own text matters, whatever stands around it.
        let container = open.pairs.last { $0.content.encloses(selection) }
        let placed = container.map { placedRun($0.content, selection: selection) } ?? inlineRuns(touching: selection).first
        // A selection can reach over more than one run.
        guard let placed, placed.selection.lowerBound >= 0, placed.selection.upperBound <= placed.run.units.count else {
            return nil
        }
        let seen = placed.run.pairs(around: placed.selection.upperBound, asShown: asShown)
            .map { $0.shifted(opening: placed.base, closing: placed.base) }
        // The rules of Markdown may give the delimiters of a known pair other partners, as in `*done.*¦2*3`.
        let pairs = (open.pairs + seen.filter { $0.nests(with: open.pairs) })
            .sorted { $0.opening.lowerBound < $1.opening.lowerBound }
        return (placed, pairs)
    }

    /// Replaces `selection` so that every style and link whose closing marks come right after it ends before a line
    /// break. `nil` when there are none.
    ///
    /// Spaces before the marks go behind them, because `**word **` is not bold. A style without text goes away.
    func endingStyles(at selection: Range<Int>, openStyles: OpenStyles) -> TextSplice? {
        let line = source.line(at: selection.upperBound)
        let next = line.units[(selection.upperBound - line.start)...].first { $0 != .space }
        guard let next, "*_~`])".utf16.contains(next),
              let (placed, pairs) = stylePairs(around: selection, openStyles: openStyles, asShown: true)
        else {
            return nil
        }
        let styles = pairs.map { (opening: $0.opening, closing: $0.closing, style: Optional($0.style)) }
        let links = placed.run.spans.filter { $0.kind == .link || $0.kind == .image }.map { span in
            let (opening, closing) = (span.opening.shifted(by: placed.base), span.closing.shifted(by: placed.base))
            return (opening: opening, closing: closing, style: MarkdownInlineStyle?.none)
        }
        var range = selection
        var marks: [UInt16] = []
        var movesSpaces = false
        let innermostFirst = (styles + links).sorted { $0.opening.lowerBound > $1.opening.lowerBound }
        for (opening, closing, style) in innermostFirst
        where opening.upperBound <= selection.lowerBound && closing.lowerBound <= range.upperBound
            && range.upperBound < closing.upperBound {
            // A link only ends at the end of its text or of its address.
            guard style != nil || [closing.lowerBound, closing.upperBound - 1].contains(range.upperBound) else {
                break
            }
            let text = source.units(in: opening.upperBound..<range.lowerBound)
            if style != nil, marks.isEmpty, text.allSatisfy(\.isBlank) {
                range = opening.lowerBound..<closing.upperBound
                continue
            }
            if marks.isEmpty, style != nil, style != .inlineCode {
                movesSpaces = true
            }
            marks += source.units(in: range.upperBound..<closing.upperBound)
            range = range.lowerBound..<closing.upperBound
        }
        guard range != selection else {
            return nil
        }
        let spaces = movesSpaces ? source.units(in: line.start..<max(line.start, range.lowerBound)).suffix(while: \.isBlank) : []
        return TextSplice(range.lowerBound - spaces.count..<range.upperBound, marks + spaces)
    }

    private func start(_ style: MarkdownInlineStyle, at selection: Range<Int>, in pairs: [StylePair]) -> MarkdownStyleToggle? {
        let delimiter = style.delimiter
        let caret = selection.lowerBound + delimiter.count
        var open = OpenStyles(pairs: pairs)
        open.textChanged(in: selection, to: delimiter + delimiter)
        open.selectionChanged(to: caret..<caret)
        open.pairs.append(StylePair(style: style, opening: selection.lowerBound..<caret, closing: caret..<caret + delimiter.count))
        return finish(replacing: selection, with: delimiter + delimiter, caret: caret, pairs: open.pairs)
    }

    /// Ends the style of `pairs[index]` at the caret.
    ///
    /// Spaces before the caret go behind the closing delimiter, because `**word **` is not bold. So do pairs with
    /// no text yet. A style that started at the same place stays on: `**~~word¦~~**` becomes `~~**word**¦~~`.
    /// One that started later ends as well, as `*b*` in `**a *b***`.
    private func end(at index: Int, of pairs: [StylePair], selection: Range<Int>) -> MarkdownStyleToggle? {
        let pair = pairs[index]
        let caret = selection.upperBound
        let inner = pairs[(index + 1)...].filter { $0.closing.lowerBound >= caret }
        let isAtEnd = pair.closing.lowerBound == caret + inner.reduce(0) { $0 + $1.closing.count }
        guard isAtEnd, let text = styledText(of: pair, inner: inner, before: caret) else {
            return remove(pair, from: pairs, selection: selection)
        }

        let innermost = text.inner.last ?? pair
        let startsTogether = innermost.opening.upperBound - pair.opening.upperBound
            == text.inner.reduce(0) { $0 + $1.opening.count }
        let stayOn = startsTogether && innermost.style != .inlineCode ? text.inner : []
        let start = stayOn.last?.opening.upperBound ?? pair.opening.upperBound
        // What closes at the end of the text, innermost first, and what stays around the caret.
        let ending = (stayOn.isEmpty ? innermost.closing.lowerBound : pair.closing.lowerBound)..<pair.closing.upperBound
        let staying = caret..<ending.lowerBound

        let range = pair.opening.lowerBound..<pair.closing.upperBound
        var result = source.units(in: pair.opening.upperBound..<start) + source.units(in: pair.opening)
            + source.units(in: start..<text.end) + source.units(in: ending) + source.units(in: text.end..<caret)
        let newCaret = range.lowerBound + result.count
        result += source.units(in: staying)

        let ended = StylePair(
            style: pair.style,
            opening: start - pair.opening.count..<start,
            closing: text.end + ending.count - pair.closing.count..<text.end + ending.count
        )
        let withoutText = inner.dropFirst(text.inner.count)
        return finish(
            replacing: range,
            with: result,
            caret: newCaret,
            pairs: Array(pairs[..<index])
                + stayOn.map { $0.shifted(opening: -pair.opening.count, closing: ending.count) }
                + [ended]
                + withoutText.map { $0.shifted(opening: ending.count, closing: ending.count) }
        )
    }

    /// Where the text of `pair` before `caret` ends, and the `inner` styles that are on for some of it. `nil`
    /// when there is no text but spaces.
    private func styledText(of pair: StylePair, inner: [StylePair], before caret: Int) -> (end: Int, inner: [StylePair])? {
        let base = pair.opening.upperBound
        let units = source.units(in: base..<caret)
        var inner = inner
        var end = caret
        while true {
            let innermost = inner.last ?? pair
            let start = innermost.opening.upperBound
            let text = units.withoutOuterSpaces(start - base..<end - base)
            guard text.isEmpty else {
                // Spaces are part of code.
                return (innermost.style == .inlineCode ? end : text.upperBound + base, inner)
            }
            guard inner.popLast() != nil else {
                return nil
            }
            end = innermost.opening.lowerBound
        }
    }

    private func remove(_ pair: StylePair, from pairs: [StylePair], selection: Range<Int>) -> MarkdownStyleToggle? {
        let selectedSpace = selection.isEmpty ? [] : [TextSplice.delete(selection)]
        let splices = [.delete(pair.opening)] + selectedSpace + [.delete(pair.closing)]
        var open = OpenStyles(pairs: pairs.filter { $0 != pair })
        for splice in splices.reversed() {
            open.textChanged(in: splice.range, to: [])
        }
        guard let plan = plan(splices, selection: selection.upperBound..<selection.upperBound) else {
            return nil
        }
        return finish(
            replacing: Range(plan.replacementRange),
            with: Array(plan.replacementText.utf16),
            caret: plan.newSelection.lowerBound.rawValue,
            pairs: open.pairs
        )
    }

    private func finish(replacing range: Range<Int>, with text: [UInt16], caret: Int, pairs: [StylePair]) -> MarkdownStyleToggle? {
        let old = source.units(in: range)
        let unchangedStart = zip(old, text).prefix { $0 == $1 }.count
        let unchangedEnd = zip(old.reversed(), text.reversed()).prefix(min(old.count, text.count) - unchangedStart)
            .prefix { $0 == $1 }.count
        var text = Array(text[unchangedStart..<text.count - unchangedEnd])
        let range = range.lowerBound + unchangedStart..<range.upperBound - unchangedEnd
        var open = OpenStyles(pairs: pairs)
        var selection = caret..<caret
        if text.isEmpty, range.isEmpty {
            open.selectionChanged(to: selection)
            return MarkdownEditPlan(replacing: selection, with: [], selecting: selection)
                .map { MarkdownStyleToggle(plan: $0, openStyles: open) }
        }
        if opensCodeBlock(at: caret, replacing: range, with: text) {
            text.insert(.space, at: caret - range.lowerBound)
            open.textChanged(in: selection, to: [.space])
            selection = caret..<caret + 1
        }
        open.selectionChanged(to: selection)
        return MarkdownEditPlan(replacing: range, with: text, selecting: selection)
            .map { MarkdownStyleToggle(plan: $0, openStyles: open) }
    }

    /// `~~~~` at the start of a line would turn the rest of the document into a code block. The empty pair holds a
    /// selected space there, which the first typed letter replaces.
    private func opensCodeBlock(at caret: Int, replacing range: Range<Int>, with text: [UInt16]) -> Bool {
        let line = source.line(at: range.lowerBound)
        guard range.upperBound <= line.end else {
            return false
        }
        let units = [TextSplice(range, text)].applied(to: line.units, base: line.start)
        let start = MarkdownLinePrefix.skipBlanks(in: units, from: MarkdownLinePrefix(units).contentStart)
        return start + 2 == caret - line.start && units[start...].starts(with: [.tilde, .tilde, .tilde, .tilde])
    }

    func isSpaceInEmptyPair(_ selection: Range<Int>, of openStyles: OpenStyles) -> Bool {
        openStyles.pairs.last?.content == selection && source.units(in: selection) == [.space]
    }
}
