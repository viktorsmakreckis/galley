import Foundation

/// The empty set is the Find bar's default: plain text, ignoring case.
public struct DocumentSearchOptions: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// Without this option, plain-text search pairs one character with one character that differs only
    /// in case: `é` finds `É`, `ß` finds `ẞ` but not `SS`, and the user's language never matters.
    /// Letters outside ASCII never match letters inside it, so `ı`, `İ`, `ſ` and the Kelvin sign
    /// match only themselves. Accents always count, and text is compared as stored, without
    /// Unicode normalization. Regular expressions use ICU's own, slightly wider, case rules.
    public static let caseSensitive = DocumentSearchOptions(rawValue: 1 << 0)

    /// Keeps only matches whose two ends do not fall inside a word. Letters, marks, digits and `_`
    /// join into words. Han characters and Hiragana never join, because those scripts have no spaces.
    /// An end of the query that is punctuation needs no particular neighbour.
    public static let wholeWord = DocumentSearchOptions(rawValue: 1 << 1)

    /// Reads the query as an `NSRegularExpression` pattern in which `^` and `$` match at every line,
    /// before and after a CRLF pair but never inside it.
    public static let regularExpression = DocumentSearchOptions(rawValue: 1 << 2)
}

public struct DocumentSearchMatch: Sendable, Equatable {
    /// Empty when a pattern such as `^` matched a position instead of text.
    public let range: UTF16Range
    /// The pattern's capture groups, starting with group 1. A group that took no part is `nil`.
    public let captures: [UTF16Range?]
}

public enum DocumentSearchFailure: Error, Sendable, Equatable {
    case invalidPattern
    /// The search ran past its time limit, or the pattern needed more backtracking memory than ICU allows.
    case limitExceeded
    /// The enclosing `Task` was cancelled.
    case cancelled
}

/// Matches in document order, never overlapping.
public typealias DocumentSearchResult = Result<[DocumentSearchMatch], DocumentSearchFailure>

public struct DocumentSearchEdit: Sendable, Equatable {
    public let range: UTF16Range
    public let replacement: String
}

public enum DocumentSearchEngine {
    /// Fails with `.limitExceeded` once `timeLimit` has passed and with `.cancelled` once the enclosing
    /// `Task` is cancelled, so a failed search never yields a partial list.
    ///
    /// Plain-text search is fast enough for the main thread. Run a regular expression in a background
    /// `Task`: an ordinary pattern such as `.*foo.*bar` takes seconds on 50,000 lines, and ICU can only be
    /// stopped between backtracking steps, which a back-reference such as `(a*)\1` on a line of 100,000
    /// characters also stretches to seconds.
    public static func search(
        _ query: String,
        options: DocumentSearchOptions = [],
        in buffer: UTF8GapBuffer,
        timeLimit: Duration = .seconds(10)
    ) -> DocumentSearchResult {
        guard !query.isEmpty else {
            return .success([])
        }
        if options.contains(.regularExpression) {
            return regularExpressionMatches(of: query, options: options, in: buffer, timeLimit: timeLimit)
        }
        return literalMatches(of: query, options: options, in: buffer, timeLimit: timeLimit)
    }

    /// The single edit that replaces every match and keeps the text between them. Replace passes the
    /// current match and Replace All passes all of them, so both produce the same text.
    ///
    /// With `.regularExpression`, `$0` inserts the match, `$1` to `$99` insert capture groups, `\n` and
    /// `\t` insert a newline and a tab, and `\` before any other character inserts that character. A `$`
    /// that names no group of the pattern stays as typed. Without the option the template is inserted
    /// exactly as typed, so `$` and `\` mean nothing special.
    ///
    /// `matches` must come from searching this same text. Returns `nil` when there are none.
    public static func edit(
        replacing matches: [DocumentSearchMatch],
        with template: String,
        options: DocumentSearchOptions,
        in buffer: UTF8GapBuffer
    ) -> DocumentSearchEdit? {
        guard let first = matches.first, let last = matches.last else {
            return nil
        }
        let text = utf16CodeUnits(of: buffer)
        let parts = options.contains(.regularExpression)
            ? ReplacementPart.parse(template, groupCount: first.captures.count)
            : [.text(Array(template.utf16))]

        var replacement: [UInt16] = []
        var copied = first.range.lowerBound.rawValue
        for match in matches {
            replacement += text[copied..<match.range.lowerBound.rawValue]
            for part in parts {
                switch part {
                case .text(let units):
                    replacement += units
                case .group(let number):
                    if let range = number == 0 ? match.range : match.captures[number - 1] {
                        replacement += text[range.lowerBound.rawValue..<range.upperBound.rawValue]
                    }
                }
            }
            copied = match.range.upperBound.rawValue
        }
        return DocumentSearchEdit(
            range: UTF16Range(lowerBound: first.range.lowerBound, upperBound: last.range.upperBound)!,
            replacement: String(decoding: replacement, as: UTF16.self)
        )
    }

    private static func literalMatches(
        of query: String,
        options: DocumentSearchOptions,
        in buffer: UTF8GapBuffer,
        timeLimit: Duration
    ) -> DocumentSearchResult {
        let literal = LiteralQuery(query, caseSensitive: options.contains(.caseSensitive))
        let wholeWord = options.contains(.wholeWord)
        var budget = SearchBudget(timeLimit: timeLimit)
        return withContiguousUTF8(of: buffer) { text in
            var matches: [DocumentSearchMatch] = []
            var utf16 = UTF16Cursor()
            var position = 0
            while let start = literal.nextCandidate(in: text, from: position) {
                if let failure = budget.failureAfterStep() {
                    return .failure(failure)
                }
                guard let end = literal.matchEnd(in: text, from: start),
                      !wholeWord || !(text.isInsideWord(at: start) || text.isInsideWord(at: end))
                else {
                    position = start + 1
                    continue
                }
                let lowerBound = utf16.advance(to: start, in: text)
                let upperBound = utf16.advance(to: end, in: text)
                matches.append(DocumentSearchMatch(
                    range: UTF16Range(lowerBound: lowerBound, upperBound: upperBound)!,
                    captures: []
                ))
                position = end
            }
            return .success(matches)
        }
    }

    private static func regularExpressionMatches(
        of pattern: String,
        options: DocumentSearchOptions,
        in buffer: UTF8GapBuffer,
        timeLimit: Duration
    ) -> DocumentSearchResult {
        var regexOptions: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.contains(.caseSensitive) {
            regexOptions.insert(.caseInsensitive)
        }
        // The pattern has to compile alone first, or `a)(b` would become valid inside the group below.
        guard var regex = try? NSRegularExpression(pattern: pattern, options: regexOptions) else {
            return .failure(.invalidPattern)
        }
        if options.contains(.wholeWord) {
            let joining = #"[\w&&[^\p{Ideographic}\u3040-\u309F]]"#
            let notInsideWord = "(?!(?<=\(joining))\(joining))"
            guard let wrapped = try? NSRegularExpression(
                pattern: "\(notInsideWord)(?:\(pattern))\(notInsideWord)",
                options: regexOptions
            ) else {
                return .failure(.invalidPattern)
            }
            regex = wrapped
        }

        let units = utf16CodeUnits(of: buffer)
        let text = NSString(characters: units, length: units.count) as String
        var matches: [DocumentSearchMatch] = []
        var failure: DocumentSearchFailure?
        var budget = SearchBudget(timeLimit: timeLimit)
        // ICU calls back during a long match only with `.reportProgress`, and reports running out of
        // backtracking memory only with `.reportCompletion`. Without them it hangs or finds nothing.
        regex.enumerateMatches(
            in: text,
            options: [.reportProgress, .reportCompletion],
            range: NSRange(location: 0, length: units.count)
        ) { result, flags, stop in
            if let result {
                matches.append(DocumentSearchMatch(
                    range: UTF16Range(nsRange: result.range)!,
                    captures: (1..<result.numberOfRanges).map { UTF16Range(nsRange: result.range(at: $0)) }
                ))
            }
            if flags.contains(.internalError) {
                failure = .limitExceeded
            } else if let budgetFailure = budget.failureAfterStep() {
                failure = budgetFailure
                stop.pointee = true
            }
        }
        if let failure {
            return .failure(failure)
        }
        return .success(matches)
    }

    /// Copies the text only when the gap splits it.
    private static func withContiguousUTF8<R>(
        of buffer: UTF8GapBuffer,
        _ body: (UnsafeBufferPointer<UInt8>) -> R
    ) -> R {
        buffer.withSegments { prefix, suffix in
            if suffix.isEmpty {
                return body(prefix)
            }
            if prefix.isEmpty {
                return body(suffix)
            }
            return buffer.bytes(in: buffer.fullRange)!.withUnsafeBufferPointer(body)
        }
    }

    private static func utf16CodeUnits(of buffer: UTF8GapBuffer) -> [UInt16] {
        withContiguousUTF8(of: buffer) { text in
            Array(unsafeUninitializedCapacity: text.count) { units, count in
                var position = 0
                while position < text.count {
                    let (scalar, length) = text.scalar(at: position)
                    if scalar > 0xFFFF {
                        units[count] = UInt16(0xD7C0 + scalar >> 10)
                        units[count + 1] = UInt16(0xDC00 + scalar & 0x3FF)
                        count += 2
                    } else {
                        units[count] = UInt16(scalar)
                        count += 1
                    }
                    position += length
                }
            }
        }
    }
}

private struct SearchBudget {
    private static let stepsPerCheck = 16

    private let deadline: ContinuousClock.Instant
    private var steps = 0

    init(timeLimit: Duration) {
        deadline = .now + timeLimit
    }

    mutating func failureAfterStep() -> DocumentSearchFailure? {
        steps += 1
        guard steps.isMultiple(of: Self.stepsPerCheck) else {
            return nil
        }
        if Task.isCancelled {
            return .cancelled
        }
        return ContinuousClock.now > deadline ? .limitExceeded : nil
    }
}

private enum ReplacementPart {
    case text([UInt16])
    case group(Int)

    static func parse(_ template: String, groupCount: Int) -> [ReplacementPart] {
        var parts: [ReplacementPart] = []
        var text = "".unicodeScalars
        var rest = Substring(template).unicodeScalars
        while let character = rest.popFirst() {
            if character == "\\", let escaped = rest.popFirst() {
                switch escaped {
                case "n": text.append("\n")
                case "t": text.append("\t")
                default: text.append(escaped)
                }
            } else if character == "$", let (number, digits) = groupReference(in: rest, groupCount: groupCount) {
                parts.append(.text(Array(String(text).utf16)))
                parts.append(.group(number))
                text = "".unicodeScalars
                rest = rest.dropFirst(digits)
            } else {
                text.append(character)
            }
        }
        parts.append(.text(Array(String(text).utf16)))
        return parts
    }

    /// Prefers two digits, so `$12` is group 12 when there is one and group 1 followed by `2` when not.
    private static func groupReference(
        in text: Substring.UnicodeScalarView,
        groupCount: Int
    ) -> (number: Int, digits: Int)? {
        for digits in [2, 1] {
            let candidate = text.prefix(digits)
            if candidate.count == digits,
               candidate.allSatisfy({ ("0"..."9").contains($0) }),
               let number = Int(String(candidate)),
               number <= groupCount
            {
                return (number, digits)
            }
        }
        return nil
    }
}

/// Converts UTF-8 offsets that only ever grow, so mapping every match costs one pass over the text.
private struct UTF16Cursor {
    private var position = 0
    private var units: UInt32 = 0

    mutating func advance(to target: Int, in text: UnsafeBufferPointer<UInt8>) -> UTF16CodeUnitOffset {
        while position < target {
            let byte = text[position]
            units &+= (byte & 0xC0 != 0x80 ? 1 : 0) &+ (byte >= 0xF0 ? 1 : 0)
            position += 1
        }
        return UTF16CodeUnitOffset(units)
    }
}

private struct LiteralQuery {
    /// Tests eight neighbouring bytes at once. A byte passes when it equals `value` outside `mask`.
    private struct ByteFilter {
        let mask: UInt64
        let value: UInt64

        init(accepting bytes: [UInt8]) {
            let differing = bytes.reduce(0) { $0 | ($1 ^ bytes[0]) }
            mask = UInt64(differing) &* 0x0101_0101_0101_0101
            value = UInt64(bytes[0] | differing) &* 0x0101_0101_0101_0101
        }

        @inline(__always)
        func mismatches(_ word: UInt64) -> UInt64 {
            (word | mask) ^ value
        }
    }

    /// The characters each query character accepts. Spare lanes repeat the first one.
    private let accepted: [SIMD4<UInt32>]
    private let firstFilter: ByteFilter
    private let lastFilter: ByteFilter
    private let lastFilterOffset: Int

    init(_ query: String, caseSensitive: Bool) {
        var accepted: [SIMD4<UInt32>] = []
        var filters: [ByteFilter] = []
        var offsetsAreFixed = true
        for scalar in query.unicodeScalars {
            let variants = caseSensitive ? [scalar] : CaseVariants.of(scalar)
            var lanes = SIMD4(repeating: scalar.value)
            for (lane, variant) in zip(lanes.indices, variants) {
                lanes[lane] = variant.value
            }
            accepted.append(lanes)

            if offsetsAreFixed {
                let encodings = variants.map { Array(String($0).utf8) }
                let shortest = encodings.map(\.count).min()!
                for offset in 0..<shortest {
                    filters.append(ByteFilter(accepting: encodings.map { $0[offset] }))
                }
                offsetsAreFixed = encodings.allSatisfy { $0.count == shortest }
            }
        }
        self.accepted = accepted
        firstFilter = filters.first!
        lastFilter = filters.last!
        lastFilterOffset = filters.count - 1
    }

    /// The next position that could start a match, judged by two of the match's bytes.
    @inline(__always)
    func nextCandidate(in text: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        let bytes = UnsafeRawBufferPointer(text)
        var position = start
        while position + lastFilterOffset + 8 <= text.count {
            let first = bytes.loadUnaligned(fromByteOffset: position, as: UInt64.self)
            let last = bytes.loadUnaligned(fromByteOffset: position + lastFilterOffset, as: UInt64.self)
            let mismatches = firstFilter.mismatches(first.littleEndian) | lastFilter.mismatches(last.littleEndian)
            let zeroBytes = (mismatches &- 0x0101_0101_0101_0101) & ~mismatches & 0x8080_8080_8080_8080
            if zeroBytes != 0 {
                return position + zeroBytes.trailingZeroBitCount / 8
            }
            position += 8
        }
        while position + lastFilterOffset < text.count {
            let mismatches = firstFilter.mismatches(UInt64(text[position]))
                | lastFilter.mismatches(UInt64(text[position + lastFilterOffset]))
            if mismatches & 0xFF == 0 {
                return position
            }
            position += 1
        }
        return nil
    }

    @inline(__always)
    func matchEnd(in text: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        var position = start
        for variants in accepted {
            guard position < text.count else {
                return nil
            }
            let (scalar, length) = text.scalar(at: position)
            guard any(variants .== SIMD4(repeating: scalar)) else {
                return nil
            }
            position += length
        }
        return position
    }
}

private enum CaseVariants {
    static func of(_ scalar: Unicode.Scalar) -> [Unicode.Scalar] {
        guard scalar.isASCII else {
            return nonASCII[key(scalar)] ?? [scalar]
        }
        let bothCases = scalar.properties.lowercaseMapping + scalar.properties.uppercaseMapping
        return Array(Set(bothCases.unicodeScalars))
    }

    /// Unicode has no cased letters past its first two planes. Building this takes several milliseconds,
    /// so plain ASCII queries stay clear of it.
    private static let nonASCII = Dictionary(
        grouping: (0x80..<0x20000 as Range<UInt32>).lazy
            .compactMap { Unicode.Scalar($0) }
            .filter(\.properties.changesWhenCaseMapped),
        by: key
    )

    private static func key(_ scalar: Unicode.Scalar) -> [UInt8] {
        Array(scalar.properties.lowercaseMapping.uppercased().utf8)
    }
}

private extension UnsafeBufferPointer<UInt8> {
    @inline(__always)
    func scalar(at position: Int) -> (value: UInt32, length: Int) {
        let lead = self[position]
        if lead < 0x80 {
            return (UInt32(lead), 1)
        }
        let length = Swift.min(lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4, count - position)
        var value = UInt32(lead) & (0x7F >> UInt32(length))
        for offset in 1..<length {
            value = value << 6 | UInt32(self[position + offset] & 0x3F)
        }
        return (value, length)
    }

    func isInsideWord(at position: Int) -> Bool {
        guard position > 0, position < count, joinsWords(scalar(at: position).value) else {
            return false
        }
        var previous = position - 1
        while previous > 0, self[previous] & 0xC0 == 0x80 {
            previous -= 1
        }
        return joinsWords(scalar(at: previous).value)
    }

    private func joinsWords(_ value: UInt32) -> Bool {
        guard let scalar = Unicode.Scalar(value), !(0x3040...0x309F).contains(value) else {
            return false
        }
        let properties = scalar.properties
        if properties.isIdeographic {
            return false
        }
        if properties.isAlphabetic || value == 0x200C || value == 0x200D {
            return true
        }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .connectorPunctuation:
            return true
        default:
            return false
        }
    }
}
