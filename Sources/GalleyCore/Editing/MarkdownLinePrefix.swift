extension UInt16 {
    static let tab = UInt16(ascii: "\t")
    static let space = UInt16(ascii: " ")
    static let backtick = UInt16(ascii: "`")
    static let tilde = UInt16(ascii: "~")

    init(ascii scalar: Unicode.Scalar) {
        self = UInt16(UInt8(ascii: scalar))
    }

    var isBlank: Bool {
        self == .space || self == .tab
    }

    var isLineBreak: Bool {
        self == 0x0A || self == 0x0D
    }

    var isDigit: Bool {
        (UInt16(ascii: "0")...UInt16(ascii: "9")).contains(self)
    }
}

struct MarkdownLinePrefix {
    enum Marker: Equatable {
        case quote
        case bullet(UInt16)
        case ordered(number: Int, delimiter: UInt16)

        var isQuote: Bool {
            self == .quote
        }

        /// CommonMark starts a new list when the bullet character or number delimiter changes.
        func continuesList(of other: Marker) -> Bool {
            switch (self, other) {
            case (.bullet(let lhs), .bullet(let rhs)):
                return lhs == rhs
            case (.ordered(_, let lhs), .ordered(_, let rhs)):
                return lhs == rhs
            default:
                return false
            }
        }
    }

    struct Container {
        let marker: Marker
        let indent: Range<Int>
        let markerRange: Range<Int>
        let padding: Range<Int>

        var end: Int {
            padding.upperBound
        }

        /// Whether text at `caret` is inside. `>` can do without a space, a list marker cannot.
        func isPassed(by caret: Int) -> Bool {
            caret >= markerRange.upperBound + (marker.isQuote ? 0 : 1)
        }
    }

    private static let maximumOrderedDigits = 9
    private static let maximumItemPadding = 4

    let units: [UInt16]
    let containers: [Container]
    let checkbox: Range<Int>?
    let contentStart: Int

    init(_ units: [UInt16], readsListMarkers: Bool = true) {
        self.units = units
        var containers: [Container] = []
        var cursor = 0

        while true {
            let markerStart = Self.skipBlanks(in: units, from: cursor)
            guard markerStart < units.count, !Self.isThematicBreak(units[markerStart...]) else {
                break
            }
            if units[markerStart] == UInt16(ascii: ">") {
                let markerEnd = markerStart + 1
                let hasPadding = markerEnd < units.count && units[markerEnd].isBlank
                let end = hasPadding ? markerEnd + 1 : markerEnd
                containers.append(
                    Container(
                        marker: .quote,
                        indent: cursor..<markerStart,
                        markerRange: markerStart..<markerEnd,
                        padding: markerEnd..<end
                    )
                )
                cursor = end
                continue
            }
            guard readsListMarkers, let (marker, markerEnd) = Self.itemMarker(in: units, at: markerStart),
                  markerEnd < units.count, units[markerEnd].isBlank
            else {
                break
            }
            let textStart = Self.skipBlanks(in: units, from: markerEnd)
            let startsWithIndentedCode = textStart < units.count
                && textStart - markerEnd > Self.maximumItemPadding
            let end = startsWithIndentedCode ? markerEnd + 1 : textStart
            containers.append(
                Container(
                    marker: marker,
                    indent: cursor..<markerStart,
                    markerRange: markerStart..<markerEnd,
                    padding: markerEnd..<end
                )
            )
            cursor = end
            if startsWithIndentedCode {
                break
            }
        }

        self.containers = containers
        if let last = containers.last, !last.marker.isQuote,
           let box = Self.checkbox(in: units, at: cursor)
        {
            checkbox = box
            contentStart = min(box.upperBound + 1, units.count)
        } else {
            checkbox = nil
            contentStart = cursor
        }
    }

    var isContentBlank: Bool {
        units[contentStart...].allSatisfy(\.isBlank)
    }

    /// Where inline text can start: `contentStart`, or after the `#` marks of a heading. Past the end of
    /// the line when the line ends in a bare marker, which typed text would turn into something else.
    var textStart: Int {
        let start = Self.skipBlanks(in: units, from: contentStart)
        let hashes = units[start...].prefix { $0 == UInt16(ascii: "#") }
        let isHeading = (1...6).contains(hashes.count)
            && (hashes.endIndex == units.count || units[hashes.endIndex].isBlank)
        if isHeading {
            return hashes.endIndex + 1
        }
        let isBareMarker = start < units.count && Self.itemMarker(in: units, at: start)?.end == units.count
        return isBareMarker ? units.count + 1 : contentStart
    }

    var isChecked: Bool {
        checkbox.map { units[$0.lowerBound + 1] != .space } ?? false
    }

    var quoteDepth: Int {
        containers.count { $0.marker.isQuote }
    }

    /// Index of the first container in the trailing run of quotes, or in the trailing run of list markers.
    var innermostGroupStart: Int {
        guard let last = containers.last else {
            return 0
        }
        let boundary = containers.lastIndex { $0.marker.isQuote != last.marker.isQuote }
        return boundary.map { $0 + 1 } ?? 0
    }

    /// Index of the marker that Tab moves: the first one in the last run of list markers.
    var itemIndex: Int? {
        guard let lastItem = containers.lastIndex(where: { !$0.marker.isQuote }) else {
            return nil
        }
        return containers[..<lastItem].lastIndex { $0.marker.isQuote }.map { $0 + 1 } ?? 0
    }

    var opensFence: Bool {
        guard let fence = units[contentStart...].first, fence == .backtick || fence == .tilde else {
            return false
        }
        let afterFence = units[contentStart...].drop { $0 == fence }
        return afterFence.startIndex - contentStart >= 3
            && (fence == .tilde || !afterFence.contains(.backtick))
    }

    /// Text that keeps a new line inside the first `count` containers, or all. List markers become equally wide
    /// indentation.
    func continuation(through count: Int? = nil) -> [UInt16] {
        var result: [UInt16] = []
        for container in containers.prefix(count ?? containers.count) {
            result += units[container.indent]
            if container.marker.isQuote {
                result += units[container.markerRange]
            } else {
                if result.last == UInt16(ascii: ">") {
                    // Markdown takes one space after `>` as part of the mark, and this line would lose a column.
                    result.append(.space)
                }
                result += [UInt16](repeating: .space, count: container.markerRange.count)
            }
            result += units[container.padding]
        }
        return result
    }

    /// The start of a new item below the last one on this line. `nil` as the number keeps the marker as it is.
    func newItem(number: Int?) -> [UInt16] {
        let item = containers[containers.count - 1]
        var marker = Array(units[item.markerRange])
        if let number {
            marker = Self.orderedDigits(number, replacing: marker.dropLast()) + marker.suffix(1)
        }
        var line = continuation(through: containers.count - 1)
        line += units[item.indent]
        line += marker
        line += units[item.padding]
        return line
    }

    /// Digits for `number`, zero-padded like `original`. Past the nine digits CommonMark allows, `original` stays.
    static func orderedDigits(_ number: Int, replacing original: ArraySlice<UInt16>) -> [UInt16] {
        let digits = Array(String(number).utf16)
        guard digits.count <= maximumOrderedDigits else {
            return Array(original)
        }
        guard original.count > 1, original.first == UInt16(ascii: "0") else {
            return digits
        }
        return [UInt16](repeating: UInt16(ascii: "0"), count: max(0, original.count - digits.count)) + digits
    }

    static func skipBlanks(in units: [UInt16], from start: Int) -> Int {
        units[start...].firstIndex { !$0.isBlank } ?? units.count
    }

    static func isThematicBreak(_ units: ArraySlice<UInt16>) -> Bool {
        guard let mark = units.first,
              mark == UInt16(ascii: "-") || mark == UInt16(ascii: "*") || mark == UInt16(ascii: "_")
        else {
            return false
        }
        var count = 0
        for unit in units {
            if unit == mark {
                count += 1
            } else if !unit.isBlank {
                return false
            }
        }
        return count >= 3
    }

    private static func itemMarker(in units: [UInt16], at start: Int) -> (marker: Marker, end: Int)? {
        let first = units[start]
        if first == UInt16(ascii: "-") || first == UInt16(ascii: "*") || first == UInt16(ascii: "+") {
            return (.bullet(first), start + 1)
        }
        var end = start
        var number = 0
        while end < units.count, units[end].isDigit {
            guard end - start < maximumOrderedDigits else {
                return nil
            }
            number = number * 10 + Int(units[end] - UInt16(ascii: "0"))
            end += 1
        }
        guard end > start, end < units.count,
              units[end] == UInt16(ascii: ".") || units[end] == UInt16(ascii: ")")
        else {
            return nil
        }
        return (.ordered(number: number, delimiter: units[end]), end + 1)
    }

    private static func checkbox(in units: [UInt16], at start: Int) -> Range<Int>? {
        let end = start + 3
        guard end <= units.count,
              units[start] == UInt16(ascii: "["),
              units[start + 1] == .space
                || units[start + 1] == UInt16(ascii: "x")
                || units[start + 1] == UInt16(ascii: "X"),
              units[start + 2] == UInt16(ascii: "]"),
              end == units.count || units[end].isBlank
        else {
            return nil
        }
        return start..<end
    }
}
