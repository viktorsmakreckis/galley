import AppKit
import GalleyCore

struct MatchHighlights: Equatable {
    static let none = MatchHighlights(ranges: [], currentIndex: nil)

    var ranges: [UTF16Range]
    var currentIndex: Int?

    func indices(touching text: Range<Int>) -> Range<Int> {
        let lower = ranges.partitioningIndex(where: { $0.upperBound.rawValue >= text.lowerBound })
        let upper = ranges.partitioningIndex(where: { $0.lowerBound.rawValue > text.upperBound })
        return lower..<max(lower, upper)
    }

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
    func partitioningIndex(where predicate: (Element) -> Bool) -> Int {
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

extension CGContext {
    /// Between pixels, a thin border is drawn wider and fainter, and two see-through fills that meet show a seam.
    func onWholePixels(_ box: CGRect) -> CGRect {
        let pixels = convertToDeviceSpace(box)
        let (minX, minY) = (pixels.minX.rounded(), pixels.minY.rounded())
        return convertToUserSpace(
            CGRect(x: minX, y: minY, width: pixels.maxX.rounded() - minX, height: pixels.maxY.rounded() - minY)
        )
    }
}

enum MatchHighlightStyle {
    /// In Dark it is hardly lighter than the page, so that links and code on it stay readable. The border makes it visible.
    private static let match = ChromePalette.adaptiveColor(light: 0xFFEFA8, dark: 0x401C00)
    private static let darkMatchBorder = ChromePalette.hexColor(0x9A6B20)
    private static let currentMatch = ChromePalette.adaptiveColor(light: 0xFFC53D, dark: 0xF2B642)
    private static let currentMatchBorder = ChromePalette.adaptiveColor(light: 0xC27C00, dark: 0xFFD98A)
    private static let currentMatchText = ChromePalette.adaptiveColor(light: 0x111418, dark: 0x111418)

    static let lineBreakWidth: CGFloat = 6

    /// A box with as much room above the capitals as below the baseline, and less of it than the line has, so that
    /// the boxes of two lines do not touch.
    static func box(minX: CGFloat, maxX: CGFloat, baseline: CGFloat, font: NSFont) -> CGRect {
        let margin = -font.descender
        return CGRect(
            x: minX,
            y: baseline - font.capHeight - margin,
            width: maxX - minX,
            height: font.capHeight + 2 * margin
        )
    }

    /// Tints what is already drawn, so the text keeps its colors. A paragraph is drawn without the page below it, and
    /// blending needs all of the ground, so the page is added under the boxes in `seeThrough`.
    static func draw(_ boxes: [CGRect], seeThrough: [CGRect], in context: CGContext) {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let boxes = boxes.map { isDark ? context.onWholePixels(visible($0)) : visible($0) }
        context.saveGState()
        context.saveGState()
        context.addPath(outline(of: boxes))
        context.clip()
        context.setBlendMode(.destinationOver)
        context.setFillColor(ChromePalette.canvasBackground.cgColor)
        context.fill(seeThrough.map { context.onWholePixels(visible($0)) })
        context.restoreGState()
        context.setBlendMode(isDark ? .screen : .multiply)
        context.setFillColor(match.cgColor)
        context.addPath(outline(of: boxes))
        context.fillPath()
        if isDark {
            // Leaves text alone where it is lighter than the border.
            context.setBlendMode(.lighten)
            context.setStrokeColor(darkMatchBorder.cgColor)
            context.setLineWidth(1)
            context.addPath(outline(of: boxes.map { $0.insetBy(dx: 0.5, dy: 0.5) }, cornerRadius: 1.5))
            context.strokePath()
        }
        context.restoreGState()
    }

    private static func visible(_ box: CGRect) -> CGRect {
        box.width < 1 ? box.insetBy(dx: -1, dy: 0) : box
    }

    /// Covers what is already drawn. `drawText` draws the text again, in the one color that suits the fill.
    static func drawCurrentMatch(_ boxes: [CGRect], in context: CGContext, drawText: (NSColor) -> Void) {
        let outline = outline(of: boxes.map(visible))
        context.saveGState()
        context.setFillColor(currentMatch.cgColor)
        context.setStrokeColor(currentMatchBorder.cgColor)
        context.setLineWidth(1)
        context.addPath(outline)
        context.drawPath(using: .fillStroke)
        if !outline.isEmpty {
            context.addPath(outline)
            context.clip()
            drawText(currentMatchText)
        }
        context.restoreGState()
    }

    private static func outline(of boxes: [CGRect], cornerRadius: CGFloat = 2) -> CGPath {
        let outline = CGMutablePath()
        for box in boxes {
            outline.addPath(CGPath(roundedRect: box, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
        }
        return outline
    }
}
