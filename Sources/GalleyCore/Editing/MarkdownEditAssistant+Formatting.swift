import Foundation

extension MarkdownEditAssistant {
    /// Adds `style` to the selection, or removes it when any of the selected text already has it.
    ///
    /// A caret at the end of text in that style only moves over the closing delimiter: out, so that typing
    /// goes on in plain text, or back in. Spaces typed before moving out go along, because `**word **` is
    /// not bold.
    ///
    /// Removing first keeps the source clean (never `**a **b** c**`) and makes a second press restore
    /// the text and selection exactly. A selection across several paragraphs, list items or cells gets
    /// one pair of delimiters in each. Returns `nil` where the style cannot apply, such as in code.
    public func toggle(_ style: MarkdownInlineStyle, selection: UTF16Range) -> MarkdownEditPlan? {
        let selection = source.snapped(selection)
        if let edit = toggleInSpacedPair(style, selection: selection) {
            return edit
        }
        let runs = inlineRuns(touching: selection)
        if selection.isEmpty {
            guard let placed = runs.first else {
                return nil
            }
            switch placed.run.toggle(style, at: placed.selection.lowerBound) {
            case .move(let target):
                let caret = target + placed.base
                return MarkdownEditPlan(replacing: caret..<caret, with: [], selecting: caret..<caret)
            case .end(let splice):
                let splice = splice.shifted(by: placed.base)
                let end = splice.range.upperBound
                return MarkdownEditPlan(replacing: splice.range, with: splice.text, selecting: end..<end)
            case .remove(let splices):
                return plan(splices.map { $0.shifted(by: placed.base) }, selection: selection).map(spacingBareTildes)
            case .add(let splices):
                let splices = splices.map { $0.shifted(by: placed.base) }
                guard !changesBlocks(splices, of: placed, selection: selection) else {
                    return nil
                }
                return plan(splices, selection: selection).map(spacingBareTildes)
            case nil:
                return nil
            }
        }

        let removals = runs.flatMap { $0.splices { run, local in run.removal(of: style, from: local) } }
        if !removals.isEmpty {
            return plan(removals, selection: selection).map(spacingBareTildes)
        }
        let additions = runs.flatMap { placed in
            let splices = placed.splices { run, local in run.addition(of: style, to: local) }
            return changesBlocks(splices, of: placed, selection: selection) ? [] : splices
        }
        return plan(additions, selection: selection).map(spacingBareTildes)
    }

    /// `~~~~` at the start of a line would turn the rest of the document into a code block, so the empty
    /// pair holds a selected space there, which the first typed letter replaces.
    private func spacingBareTildes(_ plan: MarkdownEditPlan) -> MarkdownEditPlan {
        let start = plan.replacementRange.lowerBound.rawValue
        let line = source.line(at: start)
        let caret = plan.newSelection.lowerBound.rawValue
        let end = plan.replacementRange.upperBound.rawValue
        guard plan.newSelection.isEmpty, end <= line.end else {
            return plan
        }
        var text = Array(plan.replacementText.utf16)
        let edited = [TextSplice(start..<end, text)].applied(to: line.units, base: line.start)
        guard MarkdownLinePrefix(edited).startsWithTildes(around: caret - line.start..<caret - line.start) else {
            return plan
        }
        text.insert(.space, at: caret - start)
        return MarkdownEditPlan(replacing: start..<end, with: text, selecting: caret..<caret + 1) ?? plan
    }

    /// Toggles `style` when the selection is the space that `spacingBareTildes` put there.
    private func toggleInSpacedPair(_ style: MarkdownInlineStyle, selection: Range<Int>) -> MarkdownEditPlan? {
        guard selection.count == 1, source.units(in: selection) == [.space] else {
            return nil
        }
        let line = source.line(at: selection.lowerBound)
        let space = selection.lowerBound - line.start..<selection.upperBound - line.start
        guard MarkdownLinePrefix(line.units).startsWithTildes(around: space) else {
            return nil
        }
        guard style != .strikethrough else {
            let start = selection.lowerBound - 2
            return MarkdownEditPlan(replacing: start..<selection.upperBound + 2, with: [], selecting: start..<start)
        }
        let caret = selection.lowerBound + style.delimiter.count
        return MarkdownEditPlan(replacing: selection, with: style.delimiter + style.delimiter, selecting: caret..<caret)
    }

    /// Whether the edit would turn a line into a list item, thematic break or code fence, as when `**`
    /// lands next to a lone `*`. A second press would not find its way back from there.
    private func changesBlocks(_ splices: [TextSplice], of placed: PlacedRun, selection: Range<Int>) -> Bool {
        splices.contains { splice in
            let line = source.line(at: splice.range.lowerBound)
            let onLine = splices.filter { $0.range.lowerBound >= line.start && $0.range.upperBound <= line.end }
            let edited = MarkdownLinePrefix(onLine.applied(to: line.units, base: line.start))
            if selection.isEmpty, edited.hasEmptyPair(around: onLine.mappedOffset(selection.lowerBound) - line.start) {
                return false
            }
            return edited.hidesInlineText
                || (edited.itemIndex != nil && line.start > placed.base)
                || edited.containers.count != MarkdownLinePrefix(line.units).containers.count
        }
    }

    /// Turns the selection into a link.
    ///
    /// `pasteboardText` becomes the destination when it is an `http` or `https` URL. A selected URL
    /// becomes the destination itself. The caret lands in whichever part is still empty, or after the
    /// link. Returns `nil` in code, in an existing link, and across paragraphs.
    public func insertLink(selection: UTF16Range, pasteboardText: String?) -> MarkdownEditPlan? {
        let selection = source.snapped(selection)
        let runs = inlineRuns(touching: selection)
        guard runs.count == 1, let placed = runs.first else {
            return nil
        }
        let run = placed.run
        let local = placed.selection
        guard let target = local.isEmpty ? local : run.core(of: local, for: nil), !run.wouldNestLinks(target) else {
            return nil
        }

        let range = target.lowerBound + placed.base..<target.upperBound + placed.base
        let selectedText = Array(run.units[target])
        if let destination = Self.webDestination(String(decoding: selectedText, as: UTF16.self)) {
            let caret = range.lowerBound + 1
            return MarkdownEditPlan(replacing: range, with: Self.link("", to: destination), selecting: caret..<caret)
        }

        let label = run.unbalancedBrackets(in: target)
            .map { TextSplice.insert([UInt16(ascii: "\\")], at: $0, pushesSelection: true) }
            .applied(to: selectedText, base: target.lowerBound)
        let destination = pasteboardText.flatMap(Self.webDestination)
        let link = Self.link(String(decoding: label, as: UTF16.self), to: destination ?? "")
        let caret: Int
        if target.isEmpty {
            caret = range.lowerBound + 1
        } else if destination == nil {
            caret = range.lowerBound + link.count - 1
        } else {
            caret = range.lowerBound + link.count
        }
        return MarkdownEditPlan(replacing: range, with: link, selecting: caret..<caret)
    }

    private static func link(_ label: String, to destination: String) -> [UInt16] {
        Array("[\(label)](\(destination))".utf16)
    }

    private static func webDestination(_ text: String) -> String? {
        let url = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = url.lowercased()
        guard let scheme = ["https://", "http://"].first(where: lowercased.hasPrefix),
              url.count > scheme.count,
              !url.contains(where: { $0.isWhitespace || $0 == "<" || $0 == ">" })
        else {
            return nil
        }
        var depth = 0
        for character in url where depth >= 0 {
            depth += character == "(" ? 1 : character == ")" ? -1 : 0
        }
        return depth == 0 ? url : "<\(url)>"
    }

    private struct PlacedRun {
        let run: MarkdownInlineRun
        let base: Int
        /// Relative to `base`. Reaches outside the run when the selection does.
        let selection: Range<Int>

        func splices(
            _ body: (MarkdownInlineRun, Range<Int>) -> [TextSplice]?
        ) -> [TextSplice] {
            (body(run, selection) ?? []).map { $0.shifted(by: base) }
        }
    }

    private func inlineRuns(touching selection: Range<Int>) -> [PlacedRun] {
        let parser = InlineSpanParser()
        func placed(_ range: Range<Int>) -> PlacedRun {
            PlacedRun(
                run: MarkdownInlineRun(units: source.units(in: range), parser: parser),
                base: range.lowerBound,
                selection: selection.shifted(by: -range.lowerBound)
            )
        }

        let runs = source.inlineRuns(in: selection)
        guard selection.isEmpty else {
            return runs.filter { $0.overlaps(selection) }.map(placed)
        }
        // At the end of a file, the tree can take a rule or fence that is still being typed for a paragraph.
        let line = source.line(at: selection.lowerBound)
        let prefix = MarkdownLinePrefix(line.units)
        let caret = selection.lowerBound - line.start
        let isEmptyPair = prefix.hasEmptyPair(around: caret)
        guard isEmptyPair || !prefix.hidesInlineText else {
            return []
        }
        if let run = runs.first(where: { $0.lowerBound <= selection.lowerBound && selection.lowerBound <= $0.upperBound }) {
            return [placed(run)]
        }

        // An empty line or list item has no inline text in the tree yet. Text typed between the spaces after
        // a list marker, as in `-   two`, becomes the start of the item's text.
        let isInItemPadding = prefix.containers.last.map {
            $0.padding.lowerBound < caret && caret < $0.padding.upperBound
        } ?? false
        guard isInItemPadding || caret >= prefix.textStart,
              isEmptyPair || source.literalBlockQuoteDepth(on: line) == nil
        else {
            return []
        }
        // Text typed at the caret would become part of a paragraph on the lines around it.
        var range = line.start + (isInItemPadding ? caret : prefix.contentStart)..<line.end
        if let above = source.line(before: line), prefix.continuesParagraph(of: MarkdownLinePrefix(above.units)) {
            range = (paragraph(on: above)?.lowerBound ?? range.lowerBound)..<range.upperBound
        }
        if let below = source.line(after: line), MarkdownLinePrefix(below.units).continuesParagraph(of: prefix) {
            range = range.lowerBound..<(paragraph(on: below)?.upperBound ?? range.upperBound)
        }
        return [placed(range)]
    }

    private func paragraph(on line: SourceLine) -> Range<Int>? {
        guard !line.isBlank, source.paragraphPlacement(of: line) != nil else {
            return nil
        }
        return source.inlineRuns(in: line.start..<line.end).first
    }
}

private extension MarkdownLinePrefix {
    var hidesInlineText: Bool {
        opensFence || Self.isThematicBreak(units[Self.skipBlanks(in: units, from: contentStart)...])
    }

    /// Whether text on this line can belong to a paragraph that the line above, `previous`, is part of.
    func continuesParagraph(of previous: MarkdownLinePrefix) -> Bool {
        itemIndex == nil && quoteDepth <= previous.quoteDepth
    }

    func startsWithTildes(around range: Range<Int>) -> Bool {
        let tildes: [UInt16] = [.tilde, .tilde]
        return range.lowerBound - 2 == Self.skipBlanks(in: units, from: contentStart)
            && units[contentStart..<range.lowerBound].suffix(2).elementsEqual(tildes)
            && units[range.upperBound...].starts(with: tildes)
    }

    /// Whether an empty pair of delimiters around the caret is what starts the text. Alone on a line,
    /// `****` parses as a thematic break and `~~~~` as the start of a code block.
    func hasEmptyPair(around caret: Int) -> Bool {
        guard caret > contentStart else {
            return false
        }
        let asterisk = UInt16(ascii: "*")
        let before = units[contentStart..<caret]
        let opening = before.reversed().prefix { $0 == asterisk || $0 == .tilde || $0 == .backtick }
        guard let outermost = opening.last, units[caret...].starts(with: opening),
              units[caret...].dropFirst(opening.count).first != outermost
        else {
            return false
        }
        // In `* ****` the first asterisk is a bullet that the thematic break swallowed.
        return before.dropLast(opening.count).allSatisfy { $0.isBlank || $0 == asterisk }
    }
}

private extension Range<Int> {
    func shifted(by delta: Int) -> Range<Int> {
        lowerBound + delta..<upperBound + delta
    }
}
