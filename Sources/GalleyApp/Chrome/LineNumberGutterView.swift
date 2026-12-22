import AppKit
import CoreText
import GalleyCore

@MainActor
public final class LineNumberGutterView: NSView {
    public static let gutterWidth: CGFloat = 72
    public static let lineNumberRightEdgeX: CGFloat = 34

    public private(set) var lastEnumeratedFragmentCount: Int = 0

    private weak var editorController: GalleyEditorController?
    private let numberFont: NSFont
    private let mutedAttributes: [NSAttributedString.Key: Any]
    private let activeAttributes: [NSAttributedString.Key: Any]

    public init(frame: NSRect = .zero, editorController: GalleyEditorController) {
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        self.editorController = editorController
        self.numberFont = font
        self.mutedAttributes = [
            .font: font,
            .foregroundColor: ChromePalette.mutedLineNumber
        ]
        self.activeAttributes = [
            .font: font,
            .foregroundColor: ChromePalette.activeLineNumber
        ]

        super.init(frame: frame)

        // The number of a line that is scrolled half out of view must not end up in the bars above the text.
        clipsToBounds = true
        setAccessibilityElement(false)
        setAccessibilityIdentifier("galley.chrome.lineNumberGutter")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public override var isOpaque: Bool {
        false
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }

        let appearance = effectiveAppearance
        context.saveGState()
        context.setStrokeColor(ChromePalette.gutterDivider.resolvedCGColor(for: appearance))
        context.setLineWidth(1.0)
        let hairlineX = bounds.width - 0.5
        context.move(to: CGPoint(x: hairlineX, y: 0))
        context.addLine(to: CGPoint(x: hairlineX, y: bounds.height))
        context.strokePath()
        context.restoreGState()

        guard let controller = editorController else {
            lastEnumeratedFragmentCount = 0
            return
        }

        let textView = controller.textView
        let layoutManager = textView.galleyTextLayoutManager
        let contentStorage = textView.galleyContentStorage
        let bridge = controller.documentState.engine.bridge
        let buffer = controller.documentState.engine.buffer
        let docStart = contentStorage.documentRange.location

        let clipBounds = controller.scrollView.contentView.bounds
        let textOrigin = textView.textContainerOrigin
        let visibleMinY = clipBounds.minY - textOrigin.y
        let visibleMaxY = clipBounds.maxY - textOrigin.y

        let activeLine: Int?
        let clampedSelectionLoc = min(max(0, textView.selectedRange().location), bridge.utf16CodeUnitCount)
        if let offset = UTF16CodeUnitOffset(exact: clampedSelectionLoc),
           let lineIdx = bridge.lineIndex(for: offset)
        {
            activeLine = lineIdx.rawValue
        } else {
            activeLine = nil
        }

        let viewportRange = layoutManager.textViewportLayoutController.viewportRange
        let startLocation: any NSTextLocation
        if let viewportLocation = viewportRange?.location {
            startLocation = viewportLocation
        } else if let topFragment = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(0, visibleMinY))),
                  topFragment.state == .layoutAvailable
        {
            startLocation = topFragment.textElement?.elementRange?.location ?? topFragment.rangeInElement.location
        } else if visibleMinY <= 40 {
            startLocation = docStart
        } else {
            lastEnumeratedFragmentCount = 0
            return
        }
        let endLocation = viewportRange?.endLocation

        var enumerated = 0
        var sawLaidOutFragment = false
        var lastDrawnLine: Int?

        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        layoutManager.enumerateTextLayoutFragments(from: startLocation, options: []) { fragment in
            enumerated += 1
            if enumerated > 200 {
                return false
            }
            if let endLocation,
               fragment.rangeInElement.location.compare(endLocation) != .orderedAscending
            {
                return false
            }
            guard fragment.state == .layoutAvailable else {
                return !sawLaidOutFragment
            }
            sawLaidOutFragment = true

            let fragFrame = fragment.layoutFragmentFrame
            if fragFrame.minY > visibleMaxY + 24 {
                return false
            }
            if fragFrame.maxY < visibleMinY - 24 {
                return true
            }

            if let galleyFragment = fragment as? GalleyLayoutFragment,
               let marker = galleyFragment.decoration.hangingMarker,
               marker.displayText.count >= 4
            {
                return true
            }

            let elementRange = fragment.textElement?.elementRange ?? fragment.rangeInElement
            let startUTF16 = contentStorage.offset(from: docStart, to: elementRange.location)
            guard startUTF16 != NSNotFound,
                  startUTF16 >= 0,
                  let utf16Offset = UTF16CodeUnitOffset(exact: min(startUTF16, bridge.utf16CodeUnitCount)),
                  let lineIndex = bridge.lineIndex(for: utf16Offset)
            else {
                return true
            }

            if lastDrawnLine == lineIndex.rawValue {
                return true
            }

            guard Self.isLineNonEmpty(lineIndex, bridge: bridge, buffer: buffer) else {
                return true
            }

            lastDrawnLine = lineIndex.rawValue

            let fragGutterY = textOrigin.y + fragFrame.origin.y - clipBounds.origin.y
            let baselineY: CGFloat
            if let firstLine = fragment.textLineFragments.first {
                baselineY = fragGutterY + firstLine.typographicBounds.origin.y + firstLine.glyphOrigin.y
            } else {
                baselineY = fragGutterY + numberFont.ascender
            }

            let attrs = (lineIndex.rawValue == activeLine) ? activeAttributes : mutedAttributes
            appearance.performAsCurrentDrawingAppearance {
                let label = NSAttributedString(string: "\(lineIndex.oneBased)", attributes: attrs)
                let ctLine = CTLineCreateWithAttributedString(label)
                let width = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
                let drawX = max(2, Self.lineNumberRightEdgeX - width)

                context.textPosition = CGPoint(x: drawX, y: baselineY)
                CTLineDraw(ctLine, context)
            }
            return true
        }

        context.restoreGState()
        lastEnumeratedFragmentCount = enumerated
    }

    private static func isLineNonEmpty(
        _ lineIndex: DocumentLineIndex,
        bridge: UTF8UTF16Bridge,
        buffer: UTF8GapBuffer
    ) -> Bool {
        guard let utf8Range = bridge.lineUTF8Range(for: lineIndex) else {
            return false
        }
        var length = utf8Range.length
        guard length > 0 else {
            return false
        }
        if let lastOffset = utf8Range.upperBound.advanced(by: -1),
           let lastByte = buffer.byte(at: lastOffset)
        {
            if lastByte == 0x0A {
                length -= 1
                if length > 0,
                   let prevOffset = lastOffset.advanced(by: -1),
                   buffer.byte(at: prevOffset) == 0x0D
                {
                    length -= 1
                }
            } else if lastByte == 0x0D {
                length -= 1
            }
        }
        return length > 0
    }
}
