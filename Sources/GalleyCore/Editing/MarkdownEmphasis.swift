/// Pairs `*`, `_` and `~` delimiters by the CommonMark and GFM rules, as cmark-gfm does.
///
/// The grammar cannot be used for this. It reads `**word **.` as italic, and misses style changes in the
/// middle of a word, as in `**bold*both***`.
struct MarkdownEmphasis {
    private struct Run {
        let delimiter: UInt16
        /// What is left once pairs have taken their share.
        var range: Range<Int>
        let length: Int
        let canOpen: Bool
        let canClose: Bool
    }

    private let units: [UInt16]

    init(units: [UInt16]) {
        self.units = units
    }

    /// The styled spans in `text`. Delimiters inside `opaque`, in ascending order, are not looked at.
    func spans(in text: Range<Int>, skipping opaque: [Range<Int>]) -> [InlineSpan] {
        var runs = delimiterRuns(in: text, skipping: opaque)
        var spans: [InlineSpan] = []
        /// Indices into `runs` that can still open a span.
        var openers: [Int] = []
        for index in runs.indices {
            while runs[index].canClose, !runs[index].range.isEmpty,
                  let position = openers.lastIndex(where: { canPair(runs[$0], runs[index]) }) {
                let opener = openers[position]
                openers.removeSubrange((position + 1)...)
                let isTilde = runs[index].delimiter == .tilde
                if isTilde, runs[opener].length != runs[index].length {
                    openers.removeLast()
                    runs[index].range = runs[index].range.upperBound..<runs[index].range.upperBound
                    break
                }
                let width = isTilde ? runs[index].length : min(2, runs[opener].range.count, runs[index].range.count)
                let opening = runs[opener].range.upperBound - width..<runs[opener].range.upperBound
                let closing = runs[index].range.lowerBound..<runs[index].range.lowerBound + width
                spans.append(
                    InlineSpan(kind: isTilde ? .strikethrough : width == 2 ? .strong : .emphasis, opening: opening, closing: closing)
                )
                runs[opener].range = runs[opener].range.lowerBound..<opening.lowerBound
                runs[index].range = closing.upperBound..<runs[index].range.upperBound
                if runs[opener].range.isEmpty {
                    openers.removeLast()
                }
            }
            if runs[index].canOpen, !runs[index].range.isEmpty {
                openers.append(index)
            }
        }
        return spans
    }

    private func canPair(_ opener: Run, _ closer: Run) -> Bool {
        guard opener.delimiter == closer.delimiter else {
            return false
        }
        // The "multiple of 3" rule, which keeps `*a**b*` one italic span.
        let isAmbiguous = opener.canClose || closer.canOpen
        return !isAmbiguous || !(opener.length + closer.length).isMultiple(of: 3)
            || (opener.length.isMultiple(of: 3) && closer.length.isMultiple(of: 3))
    }

    private func delimiterRuns(in text: Range<Int>, skipping opaque: [Range<Int>]) -> [Run] {
        var runs: [Run] = []
        var opaque = opaque[...]
        var cursor = text.lowerBound
        while cursor < text.upperBound {
            if let next = opaque.first, next.lowerBound <= cursor {
                cursor = max(cursor, next.upperBound)
                opaque.removeFirst()
                continue
            }
            let delimiter = units[cursor]
            guard delimiter == UInt16(ascii: "*") || delimiter == UInt16(ascii: "_") || delimiter == .tilde,
                  units.isDelimiter(delimiter, at: cursor)
            else {
                cursor += 1
                continue
            }
            let start = cursor
            while cursor < text.upperBound, units.isDelimiter(delimiter, at: cursor) {
                cursor += 1
            }
            runs.append(run(of: delimiter, in: start..<cursor))
        }
        return runs
    }

    private func run(of delimiter: UInt16, in range: Range<Int>) -> Run {
        var (lower, upper) = (range.lowerBound, range.upperBound)
        if delimiter != .tilde {
            // For the other delimiters, tildes are not there: `*` closes in `*a~~*b`.
            while lower > 0, units[lower - 1] == .tilde {
                lower -= 1
            }
            while upper < units.count, units[upper] == .tilde {
                upper += 1
            }
        }
        let before = kind(at: lower - 1)
        let after = kind(at: upper)
        let isLeftFlanking = after != .space && (after != .punctuation || before != .other)
        let isRightFlanking = before != .space && (before != .punctuation || after != .other)
        var canOpen = isLeftFlanking
        var canClose = isRightFlanking
        if delimiter == UInt16(ascii: "_") {
            canOpen = isLeftFlanking && (!isRightFlanking || before == .punctuation)
            canClose = isRightFlanking && (!isLeftFlanking || after == .punctuation)
        } else if delimiter == .tilde, range.count > 2 {
            (canOpen, canClose) = (false, false)
        }
        return Run(delimiter: delimiter, range: range, length: range.count, canOpen: canOpen, canClose: canClose)
    }

    private enum CharacterKind {
        case space
        case punctuation
        case other
    }

    /// Past either end of the text counts as a space.
    private func kind(at offset: Int) -> CharacterKind {
        guard units.indices.contains(offset) else {
            return .space
        }
        // Half of a character outside the BMP, such as an emoji, has no scalar.
        guard let scalar = Unicode.Scalar(units[offset]) else {
            return .other
        }
        if scalar.properties.isWhitespace {
            return .space
        }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return .punctuation
        case .mathSymbol, .currencySymbol, .modifierSymbol:
            // `$` counts as punctuation, `€` does not.
            return scalar.isASCII ? .punctuation : .other
        default:
            return .other
        }
    }
}
