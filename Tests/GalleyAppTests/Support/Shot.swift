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
    var width: Int { bitmap.pixelsWide }
    var height: Int { bitmap.pixelsHigh }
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

    init(of window: NSWindow, scale: Int = 2) {
        self.init(of: window.contentView!.superview!, scale: scale)
    }

    /// Paragraphs under each other on an empty ground, each as if nothing could cut it off.
    init(of fragments: [GalleyLayoutFragment], appearance: NSAppearance, scale: Int = 2) {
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
                var y: CGFloat = 0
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
    }

    // MARK: Colors

    func color(_ x: Int, _ y: Int) -> Color {
        let pixel = pixels + y * bitmap.bytesPerRow + x * bitmap.bitsPerPixel / 8
        return Color(Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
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
        bounds(in: area) { Self.differ(color($0, $1), ground, by: limit) }
    }

    func box(differingFrom other: Shot) -> Box? {
        bounds(in: whole) { Self.differ(color($0, $1), other.color($0, $1)) }
    }

    private func bounds(in area: Box, where isPart: (Int, Int) -> Bool) -> Box? {
        var box: Box?
        for y in area.minY...max(area.minY, area.maxY) {
            for x in area.minX...max(area.minX, area.maxX) where isPart(x, y) {
                let old = box ?? (x, x, y, y)
                box = (min(old.minX, x), max(old.maxX, x), min(old.minY, y), max(old.maxY, y))
            }
        }
        return box
    }

    func rows(differingFrom other: Shot) -> [Int] {
        (0..<height).filter {
            let start = $0 * bitmap.bytesPerRow
            return memcmp(pixels + start, other.pixels + start, bitmap.bytesPerRow) != 0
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

    func save(to file: URL) throws {
        try bitmap.representation(using: .png, properties: [:])!.write(to: file)
    }
}
