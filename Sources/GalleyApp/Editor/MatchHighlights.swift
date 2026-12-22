import AppKit
import GalleyCore

/// The search matches to draw, in document order.
struct MatchHighlights: Equatable {
    static let none = MatchHighlights(ranges: [], currentIndex: nil)

    var ranges: [UTF16Range]
    var currentIndex: Int?

    /// The matches that touch `text`. An empty match at either end counts.
    func indices(touching text: Range<Int>) -> Range<Int> {
        let lower = ranges.firstIndex(ordered: { $0.upperBound.rawValue >= text.lowerBound })
        let upper = ranges.firstIndex(ordered: { $0.lowerBound.rawValue > text.upperBound })
        return lower..<max(lower, upper)
    }

    /// Keeps the matches on screen in place until the next search. Matches outside `visible` are dropped,
    /// so typing costs the same however many there are.
    mutating func textDidChange(in edited: Range<Int>, delta: Int, visible: Range<Int>) {
        ranges = ranges[indices(touching: visible)].compactMap { range in
            if range.upperBound.rawValue <= edited.lowerBound {
                return range
            }
            guard range.lowerBound.rawValue >= edited.upperBound,
                  let location = range.lowerBound.advanced(by: delta)
            else {
                return nil
            }
            return UTF16Range(location: location, length: range.length)
        }
        currentIndex = nil
    }
}

extension Array {
    /// Binary search for the first element that satisfies `predicate`, which all later ones must satisfy too.
    func firstIndex(ordered predicate: (Element) -> Bool) -> Int {
        var low = startIndex
        var high = endIndex
        while low < high {
            let middle = low + (high - low) / 2
            if predicate(self[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}

/// How one match looks. The colors are blended into the finished drawing, because each paragraph paints
/// opaque code blocks, table rows and inline code behind its own text and would cover anything below.
enum MatchHighlightStyle {
    private static let match = ChromePalette.adaptiveColor(light: 0xFFEFA8, dark: 0x4A3B0C)
    private static let currentMatch = ChromePalette.adaptiveColor(light: 0xFFC53D, dark: 0x7A4E00)
    private static let currentMatchBorder = ChromePalette.adaptiveColor(light: 0xC27C00, dark: 0xF2B642)

    static let lineBreakWidth: CGFloat = 6

    /// A box with as much room above the capitals as below the baseline. The line box can't be used,
    /// because all of its extra line height sits above the text.
    static func box(minX: CGFloat, maxX: CGFloat, baseline: CGFloat, font: NSFont) -> CGRect {
        let margin = -font.descender
        return CGRect(
            x: minX,
            y: baseline - font.capHeight - margin,
            width: maxX - minX,
            height: font.capHeight + 2 * margin
        )
    }

    static func draw(_ boxes: [CGRect], isCurrent: Bool, in context: CGContext) {
        guard !boxes.isEmpty else {
            return
        }
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        context.saveGState()
        for box in boxes {
            let box = box.width < 1 ? box.insetBy(dx: -1, dy: 0) : box
            let path = CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil)
            context.setBlendMode(isDark ? .screen : .multiply)
            context.setFillColor((isCurrent ? currentMatch : match).cgColor)
            context.addPath(path)
            context.fillPath()
            if isCurrent {
                context.setBlendMode(.normal)
                context.setStrokeColor(currentMatchBorder.cgColor)
                context.setLineWidth(1)
                context.addPath(path)
                context.strokePath()
            }
        }
        context.restoreGState()
    }
}
