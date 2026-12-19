import AppKit
import CoreText
import GalleyCore

public enum BlockEdgePosition: Sendable, Equatable {
    case single
    case first
    case middle
    case last
}

public enum FencedCodeFragmentChrome: Sendable, Equatable {
    case styledCard(position: BlockEdgePosition, language: String?)
    case hangingContent(position: BlockEdgePosition, language: String?)

    public var position: BlockEdgePosition {
        switch self {
        case .styledCard(let position, _), .hangingContent(let position, _):
            return position
        }
    }

    public var language: String? {
        switch self {
        case .styledCard(_, let language), .hangingContent(_, let language):
            return language
        }
    }
}

public struct GalleyFragmentDecoration: Sendable, Equatable {
    public let hangingMarker: HangingMarginMarker?
    public let isActiveLine: Bool
    public let blockquoteDepth: Int
    public let fencedCodeChrome: FencedCodeFragmentChrome?
    public let theme: GalleyEditorTheme
    public let containerWidth: CGFloat

    public init(
        hangingMarker: HangingMarginMarker?,
        isActiveLine: Bool,
        blockquoteDepth: Int,
        fencedCodeChrome: FencedCodeFragmentChrome?,
        theme: GalleyEditorTheme,
        containerWidth: CGFloat
    ) {
        self.hangingMarker = hangingMarker
        self.isActiveLine = isActiveLine
        self.blockquoteDepth = blockquoteDepth
        self.fencedCodeChrome = fencedCodeChrome
        self.theme = theme
        self.containerWidth = containerWidth
    }

    public static func plain(
        theme: GalleyEditorTheme,
        containerWidth: CGFloat
    ) -> GalleyFragmentDecoration {
        GalleyFragmentDecoration(
            hangingMarker: nil,
            isActiveLine: false,
            blockquoteDepth: 0,
            fencedCodeChrome: nil,
            theme: theme,
            containerWidth: containerWidth
        )
    }
}

public final class GalleyLayoutFragment: NSTextLayoutFragment {
    public let decoration: GalleyFragmentDecoration
    internal weak var layoutDelegate: GalleyLayoutManagerDelegate?

    public init(
        textElement: NSTextElement,
        range rangeInElement: NSTextRange?,
        decoration: GalleyFragmentDecoration
    ) {
        self.decoration = decoration
        super.init(textElement: textElement, range: rangeInElement)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var topMargin: CGFloat {
        guard let chrome = decoration.fencedCodeChrome else {
            return super.topMargin
        }
        switch chrome.position {
        case .single, .first:
            return decoration.theme.fencedCodeVerticalPadding
        case .middle, .last:
            return 0
        }
    }

    public override var bottomMargin: CGFloat {
        guard let chrome = decoration.fencedCodeChrome else {
            return super.bottomMargin
        }
        switch chrome.position {
        case .single, .last:
            return decoration.theme.fencedCodeVerticalPadding
        case .first, .middle:
            return 0
        }
    }

    public override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds
        let height = max(bounds.height, decoratedContentHeight)
        let columnOffsetX = -layoutFragmentFrame.origin.x

        if decoration.hangingMarker != nil {
            let gutterRect = CGRect(
                x: columnOffsetX - decoration.theme.leftGutterWidth,
                y: bounds.minY,
                width: decoration.theme.leftGutterWidth,
                height: height
            )
            bounds = bounds.union(gutterRect)
        }

        if decoration.blockquoteDepth > 0 {
            let barSpanWidth = CGFloat(decoration.blockquoteDepth) * decoration.theme.blockquoteIndent
            let barRect = CGRect(
                x: columnOffsetX,
                y: bounds.minY,
                width: barSpanWidth,
                height: height
            )
            bounds = bounds.union(barRect)
        }

        if decoration.fencedCodeChrome != nil {
            let cardWidth = max(bounds.width + layoutFragmentFrame.origin.x, decoration.containerWidth)
            let cardRect = CGRect(
                x: columnOffsetX - 1,
                y: bounds.minY - 1,
                width: cardWidth + 2,
                height: height + 2
            )
            bounds = bounds.union(cardRect)
        }

        return bounds
    }

    public override func draw(at renderingOrigin: CGPoint, in context: CGContext) {
        if let chrome = decoration.fencedCodeChrome {
            drawFencedCodeChrome(chrome, at: renderingOrigin, in: context)
        }

        if decoration.blockquoteDepth > 0 {
            drawBlockquoteBars(depth: decoration.blockquoteDepth, at: renderingOrigin, in: context)
        }

        super.draw(at: renderingOrigin, in: context)

        if let marker = decoration.hangingMarker {
            drawHangingMarker(marker, at: renderingOrigin, in: context)
        }

        if let delegate = layoutDelegate {
            MainActor.assumeIsolated {
                delegate.recordFragmentDraw()
            }
        }
    }

    private var decoratedContentHeight: CGFloat {
        if textLineFragments.count > 1,
           let last = textLineFragments.last,
           last.characterRange.length == 0
        {
            let prev = textLineFragments[textLineFragments.count - 2]
            return prev.typographicBounds.maxY + bottomMargin
        }
        return layoutFragmentFrame.height
    }

    private func drawFencedCodeChrome(
        _ chrome: FencedCodeFragmentChrome,
        at origin: CGPoint,
        in context: CGContext
    ) {
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let width = max(layoutFragmentFrame.width + layoutFragmentFrame.origin.x, decoration.containerWidth)
        let height = decoratedContentHeight
        guard width > 0, height > 0 else {
            return
        }

        let position = chrome.position
        let roundTop = position == .single || position == .first
        let roundBottom = position == .single || position == .last

        let topBleed: CGFloat = roundTop ? 0 : 0.5
        let bottomBleed: CGFloat = roundBottom ? 0 : 0.5
        let rect = CGRect(
            x: columnOriginX,
            y: origin.y - topBleed,
            width: width,
            height: height + topBleed + bottomBleed
        )
        let radius = min(theme.fencedCodeCornerRadius, min(width, height) * 0.5)

        let fillPath = Self.cardPath(
            in: rect,
            topRadius: roundTop ? radius : 0,
            bottomRadius: roundBottom ? radius : 0
        )

        context.saveGState()
        context.setFillColor(theme.fencedCodeBackgroundColor.cgColor)
        context.addPath(fillPath)
        context.fillPath()

        let strokeRect = rect.insetBy(dx: 0.5, dy: 0)
        let topY = roundTop ? (rect.minY + 0.5) : rect.minY
        let bottomY = roundBottom ? (rect.maxY - 0.5) : rect.maxY
        let borderRect = CGRect(
            x: strokeRect.minX,
            y: topY,
            width: strokeRect.width,
            height: max(0, bottomY - topY)
        )
        let strokeRadius = min(radius, min(borderRect.width, borderRect.height) * 0.5)

        context.setStrokeColor(theme.fencedCodeBorderColor.cgColor)
        context.setLineWidth(1.0)

        let borderPath = CGMutablePath()
        switch position {
        case .single:
            borderPath.addPath(
                Self.cardPath(in: borderRect, topRadius: strokeRadius, bottomRadius: strokeRadius)
            )
        case .first:
            borderPath.move(to: CGPoint(x: borderRect.minX, y: borderRect.maxY))
            borderPath.addLine(to: CGPoint(x: borderRect.minX, y: borderRect.minY + strokeRadius))
            borderPath.addArc(
                tangent1End: CGPoint(x: borderRect.minX, y: borderRect.minY),
                tangent2End: CGPoint(x: borderRect.minX + strokeRadius, y: borderRect.minY),
                radius: strokeRadius
            )
            borderPath.addLine(to: CGPoint(x: borderRect.maxX - strokeRadius, y: borderRect.minY))
            borderPath.addArc(
                tangent1End: CGPoint(x: borderRect.maxX, y: borderRect.minY),
                tangent2End: CGPoint(x: borderRect.maxX, y: borderRect.minY + strokeRadius),
                radius: strokeRadius
            )
            borderPath.addLine(to: CGPoint(x: borderRect.maxX, y: borderRect.maxY))
        case .middle:
            borderPath.move(to: CGPoint(x: borderRect.minX, y: borderRect.minY))
            borderPath.addLine(to: CGPoint(x: borderRect.minX, y: borderRect.maxY))
            borderPath.move(to: CGPoint(x: borderRect.maxX, y: borderRect.minY))
            borderPath.addLine(to: CGPoint(x: borderRect.maxX, y: borderRect.maxY))
        case .last:
            borderPath.move(to: CGPoint(x: borderRect.minX, y: borderRect.minY))
            borderPath.addLine(to: CGPoint(x: borderRect.minX, y: borderRect.maxY - strokeRadius))
            borderPath.addArc(
                tangent1End: CGPoint(x: borderRect.minX, y: borderRect.maxY),
                tangent2End: CGPoint(x: borderRect.minX + strokeRadius, y: borderRect.maxY),
                radius: strokeRadius
            )
            borderPath.addLine(to: CGPoint(x: borderRect.maxX - strokeRadius, y: borderRect.maxY))
            borderPath.addArc(
                tangent1End: CGPoint(x: borderRect.maxX, y: borderRect.maxY),
                tangent2End: CGPoint(x: borderRect.maxX, y: borderRect.maxY - strokeRadius),
                radius: strokeRadius
            )
            borderPath.addLine(to: CGPoint(x: borderRect.maxX, y: borderRect.minY))
        }
        context.addPath(borderPath)
        context.strokePath()
        context.restoreGState()

        if roundTop, let language = chrome.language, !language.isEmpty {
            let badgeText = NSAttributedString(
                string: language,
                attributes: [
                    .font: theme.languageBadgeFont,
                    .foregroundColor: theme.fencedCodeLanguageBadgeColor
                ]
            )
            let ctLine = CTLineCreateWithAttributedString(badgeText)
            let badgeWidth = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            let badgeX = rect.maxX - theme.fencedCodeHorizontalInset - badgeWidth
            let baselineY = baselineYForFirstLine(at: origin, fallbackAscender: theme.languageBadgeFont.ascender + 4)
            drawCTLine(ctLine, at: CGPoint(x: badgeX, y: baselineY), in: context)
        }
    }

    private func drawBlockquoteBars(
        depth: Int,
        at origin: CGPoint,
        in context: CGContext
    ) {
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let height = decoratedContentHeight
        guard height > 0 else {
            return
        }

        context.saveGState()
        context.setFillColor(theme.blockquoteBarColor.cgColor)
        let cornerRadius = theme.blockquoteBarWidth * 0.5
        for level in 0..<depth {
            let barX = columnOriginX + CGFloat(level) * theme.blockquoteIndent + 2
            let barRect = CGRect(
                x: barX,
                y: origin.y + 1,
                width: theme.blockquoteBarWidth,
                height: max(0, height - 2)
            )
            let barPath = CGPath(
                roundedRect: barRect,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
            context.addPath(barPath)
            context.fillPath()
        }
        context.restoreGState()
    }

    private func drawHangingMarker(
        _ marker: HangingMarginMarker,
        at origin: CGPoint,
        in context: CGContext
    ) {
        guard !marker.displayText.isEmpty else {
            return
        }
        let theme = decoration.theme
        let columnOriginX = origin.x - layoutFragmentFrame.origin.x
        let ink = decoration.isActiveLine ? theme.gutterMarkerActiveColor : theme.gutterMarkerColor

        let preferredFont: NSFont
        switch marker.kind {
        case .fencedCodeOpening, .fencedCodeClosing:
            preferredFont = theme.languageBadgeFont
        case .heading, .blockquote:
            preferredFont = theme.gutterMarkerFont
        }

        var markerFont = preferredFont
        var attrText = NSAttributedString(
            string: marker.displayText,
            attributes: [
                .font: markerFont,
                .foregroundColor: ink
            ]
        )
        var ctLine = CTLineCreateWithAttributedString(attrText)
        var markerWidth = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))

        let availableWidth = max(16, theme.leftGutterWidth - theme.gutterMarkerGap - 4)
        if markerWidth > availableWidth, markerWidth > 0 {
            let scaledSize = max(8.5, floor(markerFont.pointSize * (availableWidth / markerWidth) * 2) / 2)
            markerFont = NSFont.monospacedSystemFont(ofSize: scaledSize, weight: .regular)
            attrText = NSAttributedString(
                string: marker.displayText,
                attributes: [
                    .font: markerFont,
                    .foregroundColor: ink
                ]
            )
            ctLine = CTLineCreateWithAttributedString(attrText)
            markerWidth = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
        }

        let drawX = columnOriginX - theme.gutterMarkerGap - markerWidth
        let baselineY = baselineYForFirstLine(at: origin, fallbackAscender: markerFont.ascender)
        drawCTLine(ctLine, at: CGPoint(x: drawX, y: baselineY), in: context)
    }

    private func baselineYForFirstLine(at origin: CGPoint, fallbackAscender: CGFloat) -> CGFloat {
        if let firstLine = textLineFragments.first {
            return origin.y + firstLine.typographicBounds.origin.y + firstLine.glyphOrigin.y
        }
        return origin.y + fallbackAscender
    }

    private func drawCTLine(_ ctLine: CTLine, at baselinePoint: CGPoint, in context: CGContext) {
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = baselinePoint
        CTLineDraw(ctLine, context)
        context.restoreGState()
    }

    private static func cardPath(
        in rect: CGRect,
        topRadius: CGFloat,
        bottomRadius: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + topRadius, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - topRadius, y: rect.minY))
        if topRadius > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                tangent2End: CGPoint(x: rect.maxX, y: rect.minY + topRadius),
                radius: topRadius
            )
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottomRadius))
        if bottomRadius > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                tangent2End: CGPoint(x: rect.maxX - bottomRadius, y: rect.maxY),
                radius: bottomRadius
            )
        }
        path.addLine(to: CGPoint(x: rect.minX + bottomRadius, y: rect.maxY))
        if bottomRadius > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bottomRadius),
                radius: bottomRadius
            )
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + topRadius))
        if topRadius > 0 {
            path.addArc(
                tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                tangent2End: CGPoint(x: rect.minX + topRadius, y: rect.minY),
                radius: topRadius
            )
        }
        path.closeSubpath()
        return path
    }
}

@MainActor
public final class GalleyLayoutManagerDelegate: NSObject, NSTextLayoutManagerDelegate {
    private unowned let documentState: EditorDocumentState
    private let liveFragments = NSHashTable<GalleyLayoutFragment>.weakObjects()
    public private(set) var drawnFragmentCount: Int = 0
    internal var onDidDrawFragment: (() -> Void)?

    public init(documentState: EditorDocumentState) {
        self.documentState = documentState
        super.init()
    }

    public var liveFragmentCount: Int {
        liveFragments.allObjects.count
    }

    public var activeLayoutFragmentCount: Int {
        liveFragments.allObjects.reduce(into: 0) { count, fragment in
            if fragment.state == .layoutAvailable {
                count += 1
            }
        }
    }

    public func resetTrackedFragments() {
        liveFragments.removeAllObjects()
        drawnFragmentCount = 0
    }

    internal func recordFragmentDraw() {
        drawnFragmentCount += 1
        onDidDrawFragment?()
    }

    internal func offscreenActiveRanges(
        keepingUTF16Range keepRange: ClosedRange<Int>,
        in contentManager: NSTextContentManager
    ) -> [NSTextRange] {
        let docStart = contentManager.documentRange.location
        var spans: [(start: Int, end: Int, startLoc: any NSTextLocation, endLoc: any NSTextLocation)] = []

        for fragment in liveFragments.allObjects {
            guard fragment.state == .layoutAvailable else {
                continue
            }
            let range = fragment.textElement?.elementRange ?? fragment.rangeInElement
            let start = contentManager.offset(from: docStart, to: range.location)
            let end = contentManager.offset(from: docStart, to: range.endLocation)
            guard start != NSNotFound, end != NSNotFound, start >= 0, end >= start else {
                continue
            }
            if end <= keepRange.lowerBound || start >= keepRange.upperBound {
                spans.append((start, end, range.location, range.endLocation))
            }
        }

        guard !spans.isEmpty else {
            return []
        }
        spans.sort { $0.start < $1.start }

        var merged: [NSTextRange] = []
        var runStart = spans[0].startLoc
        var runEnd = spans[0].endLoc
        var runEndOffset = spans[0].end

        for span in spans.dropFirst() {
            if span.start <= runEndOffset + 4_096 {
                if span.end > runEndOffset {
                    runEnd = span.endLoc
                    runEndOffset = span.end
                }
            } else {
                if let range = NSTextRange(location: runStart, end: runEnd) {
                    merged.append(range)
                }
                runStart = span.startLoc
                runEnd = span.endLoc
                runEndOffset = span.end
            }
        }
        if let range = NSTextRange(location: runStart, end: runEnd) {
            merged.append(range)
        }
        return merged
    }

    public nonisolated func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        nonisolated(unsafe) let layoutManager = textLayoutManager
        nonisolated(unsafe) let element = textElement
        nonisolated(unsafe) var result: NSTextLayoutFragment!
        MainActor.assumeIsolated {
            let containerWidth = layoutManager.textContainer?.size.width ?? 640
            let theme = GalleyEditorTheme.theme(for: documentState.chromeMode)
            let decoration: GalleyFragmentDecoration

            if let elementRange = element.elementRange,
               let contentManager = layoutManager.textContentManager
            {
                let docStart = contentManager.documentRange.location
                let startOffset = contentManager.offset(from: docStart, to: elementRange.location)
                let length = contentManager.offset(from: elementRange.location, to: elementRange.endLocation)
                if startOffset != NSNotFound,
                   length != NSNotFound,
                   startOffset >= 0,
                   length >= 0,
                   let paragraphUTF16 = UTF16Range(nsRange: NSRange(location: startOffset, length: length))
                {
                    decoration = documentState.fragmentDecoration(
                        forParagraphRange: paragraphUTF16,
                        theme: theme,
                        containerWidth: containerWidth
                    )
                } else {
                    decoration = .plain(theme: theme, containerWidth: containerWidth)
                }
            } else {
                decoration = .plain(theme: theme, containerWidth: containerWidth)
            }

            let fragment = GalleyLayoutFragment(
                textElement: element,
                range: element.elementRange,
                decoration: decoration
            )
            fragment.layoutDelegate = self
            liveFragments.add(fragment)
            result = fragment
        }
        return result
    }
}
