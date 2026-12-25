import AppKit
@testable import GalleyApp

/// A picture of what a view draws, and the distances, colors and contrasts in it. Places are pixels, distances points.
@MainActor
struct Shot {
    typealias Color = SIMD3<Int>
    typealias Box = (minX: Int, maxX: Int, minY: Int, maxY: Int)

    let scale: Int
    let bitmap: NSBitmapImageRep
    /// Asking the bitmap for these again would keep it alive until the test ends, and each takes 8 MB.
    private let pixels: UnsafeMutablePointer<UInt8>
    private let bytesPerRow: Int
    private let bytesPerPixel: Int
    let width: Int
    let height: Int
    var whole: Box { (0, width - 1, 0, height - 1) }

    /// `area` is in the coordinates of the view. Without it, the picture shows all of the view.
    init(of view: NSView, in area: NSRect? = nil, scale: Int = 2) {
        let area = area ?? view.bounds
        self.init(size: area.size, scale: scale) { bitmap in
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: area, to: bitmap)
            }
        }
    }

    /// Paragraphs under each other on an empty ground, each as if nothing could cut it off. `y` is where they start.
    init(of fragments: [GalleyLayoutFragment], from y: CGFloat = 0, appearance: NSAppearance, scale: Int = 2) {
        let margin: CGFloat = 80
        let size = NSSize(
            width: 1_000 + 2 * margin,
            height: fragments.reduce(2 * margin) { $0 + $1.layoutFragmentFrame.height.rounded(.up) }
        )
        self.init(size: size, scale: scale) { bitmap in
            let context = NSGraphicsContext(bitmapImageRep: bitmap)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.translateBy(x: margin, y: size.height - margin)
            context.cgContext.scaleBy(x: 1, y: -1)
            appearance.performAsCurrentDrawingAppearance {
                var y = y
                for fragment in fragments {
                    fragment.draw(at: CGPoint(x: fragment.layoutFragmentFrame.minX, y: y), in: context.cgContext)
                    y += fragment.layoutFragmentFrame.height
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private init(size: NSSize, scale: Int, draw: (NSBitmapImageRep) -> Void) {
        self.scale = scale
        bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        bitmap.size = size
        pixels = autoreleasepool { [bitmap] in
            draw(bitmap)
            return bitmap.bitmapData!
        }
        (width, height) = (bitmap.pixelsWide, bitmap.pixelsHigh)
        (bytesPerRow, bytesPerPixel) = (bitmap.bytesPerRow, bitmap.bitsPerPixel / 8)
    }

    // MARK: Colors

    func color(_ x: Int, _ y: Int) -> Color {
        let pixel = pixels + y * bytesPerRow + x * bytesPerPixel
        return Color(Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    /// Goes over the pixels of a box, row by row, and hands over neighbors of the same color as one. A picture of text
    /// has millions of pixels and few of these runs.
    func forEachRun(in box: Box, _ body: (_ color: Color, _ length: Int) -> Void) {
        for y in box.minY...max(box.minY, box.maxY) {
            var start = box.minX
            let end = max(box.minX, box.maxX)
            while start <= end {
                let next = endOfRun(from: start, to: end, y)
                body(color(start, y), next - start)
                start = next
            }
        }
    }

    /// The first pixel behind `x` that has not the same bytes.
    private func endOfRun(from x: Int, to end: Int, _ y: Int) -> Int {
        let row = pixels + y * bytesPerRow
        var next = x + 1
        while next <= end, memcmp(row + x * bytesPerPixel, row + next * bytesPerPixel, bytesPerPixel) == 0 {
            next += 1
        }
        return next
    }

    static func differ(_ a: Color, _ b: Color, by limit: Int = 24) -> Bool {
        let difference = a &- b
        return max(abs(difference.x), abs(difference.y), abs(difference.z)) > limit
    }

    static func contrast(_ a: Color, _ b: Color) -> Double {
        func luminance(_ color: Color) -> Double {
            func linear(_ value: Int) -> Double {
                let value = Double(value) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.x) + 0.7152 * linear(color.y) + 0.0722 * linear(color.z)
        }
        let (a, b) = (luminance(a), luminance(b))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    // MARK: Places

    /// The pixels that a rectangle in points touches.
    func box(_ rect: CGRect) -> Box {
        let scale = CGFloat(scale)
        return (
            max(0, Int(floor(rect.minX * scale))), min(width, Int(ceil(rect.maxX * scale))) - 1,
            max(0, Int(floor(rect.minY * scale))), min(height, Int(ceil(rect.maxY * scale))) - 1
        )
    }

    /// The smallest box around everything in `area` that stands out from `ground`.
    func ink(in area: Box, on ground: Color, by limit: Int = 60) -> Box? {
        var box: Box?
        for y in area.minY...max(area.minY, area.maxY) {
            var x = area.minX
            forEachRun(in: (area.minX, area.maxX, y, y)) { color, length in
                if Self.differ(color, ground, by: limit) {
                    add((x, x + length - 1, y, y), to: &box)
                }
                x += length
            }
        }
        return box
    }

    func box(differingFrom other: Shot) -> Box? {
        var box: Box?
        for y in rows(differingFrom: other) {
            let isPart = { Self.differ(color($0, y), other.color($0, y)) }
            if let first = (0..<width).first(where: isPart), let last = (0..<width).last(where: isPart) {
                add((first, last, y, y), to: &box)
            }
        }
        return box
    }

    private func add(_ part: Box, to box: inout Box?) {
        let old = box ?? part
        box = (min(old.minX, part.minX), max(old.maxX, part.maxX), min(old.minY, part.minY), max(old.maxY, part.maxY))
    }

    func rows(differingFrom other: Shot) -> [Int] {
        (0..<height).filter {
            let start = $0 * bytesPerRow
            return memcmp(pixels + start, other.pixels + start, bytesPerRow) != 0
        }
    }

    /// The surface of one color around the pixel at `x` and `y`, up to its edges straight above, below and beside it.
    func surface(aroundX x: Int, y: Int) -> Box {
        let ground = color(x, y)
        func isGround(_ x: Int, _ y: Int) -> Bool {
            (0..<width).contains(x) && (0..<height).contains(y) && !Self.differ(color(x, y), ground, by: 4)
        }
        var box: Box = (x, x, y, y)
        while isGround(box.minX - 1, y) { box.minX -= 1 }
        while isGround(box.maxX + 1, y) { box.maxX += 1 }
        while isGround(x, box.minY - 1) { box.minY -= 1 }
        while isGround(x, box.maxY + 1) { box.maxY += 1 }
        return box
    }

    // MARK: Distances

    /// The room between the ink of some capitals and the edges of the box around them. Capitals such as `HHH` reach
    /// from the baseline to the capital height, so this is the space that the eye compares.
    func space(around ink: Box, in box: Box) -> (above: Double, below: Double, left: Double, right: Double) {
        func points(_ pixels: Int) -> Double { Double(pixels) / Double(scale) }
        return (
            points(ink.minY - box.minY), points(box.maxY - ink.maxY),
            points(ink.minX - box.minX), points(box.maxX - ink.maxX)
        )
    }
}
