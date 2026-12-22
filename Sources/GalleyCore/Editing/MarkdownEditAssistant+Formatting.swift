import Foundation

extension MarkdownEditAssistant {
    /// Adds `style` to the selection, or removes it when any of the selected text already has it. At a caret,
    /// turns `style` on or off for the text that is typed next.
    ///
    /// Pass the `openStyles` of the last toggle, kept up to date with the edits and caret moves since. Without
    /// them, the text alone decides which styles are on.
    ///
    /// Removing first keeps the source clean (never `**a **b** c**`) and makes a second press restore
    /// the text and selection exactly. A selection across several paragraphs, list items or cells gets
    /// one pair of delimiters in each. Returns `nil` where the style cannot apply, such as in code.
    public func toggle(
        _ style: MarkdownInlineStyle,
        selection: UTF16Range,
        openStyles: OpenStyles = OpenStyles()
    ) -> MarkdownStyleToggle? {
        let selection = source.snapped(selection)
        if selection.isEmpty || isSpaceInEmptyPair(selection, of: openStyles) {
            return toggle(style, at: selection, openStyles: openStyles)
        }
        let runs = inlineRuns(touching: selection)
        var splices = runs.flatMap { $0.splices { run, local in run.removal(of: style, from: local) } }
        if splices.isEmpty {
            splices = runs.flatMap { placed in
                let splices = placed.splices { run, local in run.addition(of: style, to: local) }
                return changesBlocks(splices, of: placed) ? [] : splices
            }
        }
        return plan(splices, selection: selection).map { plan in
            MarkdownStyleToggle(plan: plan, openStyles: openStyles.after(plan))
        }
    }

    /// Whether the edit would turn a line into a list item, thematic break or code fence, as when `**`
    /// lands next to a lone `*`. A second press would not find its way back from there.
    private func changesBlocks(_ splices: [TextSplice], of placed: PlacedRun) -> Bool {
        splices.contains { splice in
            let line = source.line(at: splice.range.lowerBound)
            let onLine = splices.filter { $0.range.lowerBound >= line.start && $0.range.upperBound <= line.end }
            let edited = MarkdownLinePrefix(onLine.applied(to: line.units, base: line.start))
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

    struct PlacedRun {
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

    func inlineRuns(touching selection: Range<Int>) -> [PlacedRun] {
        let parser = InlineSpanParser()
        func placed(_ range: Range<Int>) -> PlacedRun {
            placedRun(range, selection: selection, parser: parser)
        }

        let runs = source.inlineRuns(in: selection)
        guard selection.isEmpty else {
            return runs.filter { $0.overlaps(selection) }.map(placed)
        }
        // At the end of a file, the tree can take a rule or fence that is still being typed for a paragraph.
        let line = source.line(at: selection.lowerBound)
        let prefix = MarkdownLinePrefix(line.units)
        let caret = selection.lowerBound - line.start
        guard !prefix.hidesInlineText else {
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
        guard isInItemPadding || caret >= prefix.textStart, source.literalBlockQuoteDepth(on: line) == nil else {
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

    func placedRun(_ range: Range<Int>, selection: Range<Int>, parser: InlineSpanParser = InlineSpanParser()) -> PlacedRun {
        PlacedRun(
            run: MarkdownInlineRun(units: source.units(in: range), parser: parser),
            base: range.lowerBound,
            selection: selection.shifted(by: -range.lowerBound)
        )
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
}
