import AppKit
import CoreText
import GalleyCore

@MainActor
private enum CenteredPillTextRenderer {
    static func drawCentered(
        _ attributed: NSAttributedString,
        in rect: NSRect,
        context: CGContext,
        isFlipped: Bool
    ) {
        let line = CTLineCreateWithAttributedString(attributed)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard glyphBounds.width > 0 else {
            return
        }
        let drawX = rect.minX + (rect.width - glyphBounds.width) * 0.5 - glyphBounds.origin.x
        let baselineY: CGFloat
        if isFlipped {
            baselineY = rect.minY + (rect.height + glyphBounds.height) * 0.5 + glyphBounds.origin.y
        } else {
            baselineY = rect.minY + (rect.height - glyphBounds.height) * 0.5 - glyphBounds.origin.y
        }

        context.saveGState()
        context.textMatrix = isFlipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
        context.textPosition = CGPoint(x: round(drawX * 2) * 0.5, y: round(baselineY * 2) * 0.5)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    static func measuredWidth(of attributed: NSAttributedString) -> CGFloat {
        let line = CTLineCreateWithAttributedString(attributed)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        return ceil(glyphBounds.width)
    }
}

@MainActor
private final class WindowDraggableLabel: NSTextField {
    override var mouseDownCanMoveWindow: Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

@MainActor
private final class StaticPillBadgeView: NSView {
    private let attributedText: NSAttributedString

    init(title: String) {
        self.attributedText = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: ChromePalette.enginePillText
            ]
        )

        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = ChromePalette.enginePillFill.cgColor
        layer?.borderColor = ChromePalette.enginePillBorder.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 11
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    override var mouseDownCanMoveWindow: Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func preferredSize() -> NSSize {
        let textWidth = CenteredPillTextRenderer.measuredWidth(of: attributedText)
        return NSSize(width: textWidth + 20, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        CenteredPillTextRenderer.drawCentered(
            attributedText,
            in: bounds,
            context: context,
            isFlipped: isFlipped
        )
    }
}

@MainActor
public final class ChromeModePillButton: NSButton {
    private var currentMode: EditorChromeMode = .technicalIDE
    private var isPressed = false
    private var renderedAttributedTitle = NSAttributedString(string: "")

    public init(target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .none
        refusesFirstResponder = true
        wantsLayer = true
        applyMode(.technicalIDE)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public override var acceptsFirstResponder: Bool {
        false
    }

    public override var mouseDownCanMoveWindow: Bool {
        false
    }

    public func applyMode(_ mode: EditorChromeMode) {
        currentMode = mode
        updateAppearance()
    }

    public override func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            return
        }
        isPressed = true
        updateAppearance()
        super.mouseDown(with: event)
        isPressed = false
        updateAppearance()
    }

    public func preferredSize() -> NSSize {
        let measured = CenteredPillTextRenderer.measuredWidth(of: renderedAttributedTitle)
        switch currentMode {
        case .technicalIDE:
            return NSSize(width: measured + 20, height: 22)
        case .monospaceWriter:
            return NSSize(width: measured + 8, height: 22)
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        CenteredPillTextRenderer.drawCentered(
            renderedAttributedTitle,
            in: bounds,
            context: context,
            isFlipped: isFlipped
        )
    }

    private func updateAppearance() {
        switch currentMode {
        case .technicalIDE:
            title = "Technical IDE"
            layer?.backgroundColor = (isPressed ? ChromePalette.modePillHoverFill : ChromePalette.modePillFill).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = ChromePalette.modePillBorder.cgColor
            layer?.cornerRadius = 11
            renderedAttributedTitle = NSAttributedString(
                string: "Technical IDE",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                    .foregroundColor: ChromePalette.modePillText
                ]
            )
        case .monospaceWriter:
            title = "Monospace Writer"
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
            layer?.cornerRadius = 6
            renderedAttributedTitle = NSAttributedString(
                string: "Monospace Writer",
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
                    .foregroundColor: isPressed ? ChromePalette.secondaryText : ChromePalette.mutedText
                ]
            )
        }
        needsDisplay = true
    }
}

@MainActor
public final class PathBreadcrumbBar: NSView {
    public static let ideHeight: CGFloat = 41
    public static let monoHeight: CGFloat = 40
    public static let trafficLightInset: CGFloat = 88

    public var onToggleMode: (() -> Void)?
    public private(set) var model: BreadcrumbModel
    public let modeBadgeButton: ChromeModePillButton

    private let idePathLabel: WindowDraggableLabel
    private let monoTitleLabel: WindowDraggableLabel
    private let dirtyIndicatorLabel: WindowDraggableLabel
    private let engineBadgeView: StaticPillBadgeView
    private let bottomDividerView: NSView

    public init(
        frame: NSRect = .zero,
        model: BreadcrumbModel = BreadcrumbModel(
            segments: ["Untitled"],
            isDirty: false,
            chromeMode: .monospaceWriter
        )
    ) {
        self.model = model
        self.modeBadgeButton = ChromeModePillButton(target: nil, action: nil)
        self.idePathLabel = WindowDraggableLabel(labelWithString: "")
        self.monoTitleLabel = WindowDraggableLabel(labelWithString: "")
        self.dirtyIndicatorLabel = WindowDraggableLabel(labelWithString: "●")
        self.engineBadgeView = StaticPillBadgeView(title: "TextKit 2")
        self.bottomDividerView = NSView(frame: .zero)

        super.init(frame: frame)

        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityIdentifier("galley.chrome.topBar")

        idePathLabel.lineBreakMode = .byTruncatingHead
        idePathLabel.maximumNumberOfLines = 1
        idePathLabel.setAccessibilityIdentifier("galley.chrome.breadcrumbPath")

        monoTitleLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        monoTitleLabel.textColor = ChromePalette.mutedText
        monoTitleLabel.alignment = .center
        monoTitleLabel.lineBreakMode = .byTruncatingMiddle
        monoTitleLabel.maximumNumberOfLines = 1
        monoTitleLabel.setAccessibilityIdentifier("galley.chrome.monoTitle")

        dirtyIndicatorLabel.font = NSFont.systemFont(ofSize: 9, weight: .bold)
        dirtyIndicatorLabel.textColor = ChromePalette.dirtyAmber
        dirtyIndicatorLabel.alignment = .center
        dirtyIndicatorLabel.setAccessibilityLabel("Unsaved changes")
        dirtyIndicatorLabel.setAccessibilityIdentifier("galley.chrome.dirtyIndicator")

        modeBadgeButton.target = self
        modeBadgeButton.action = #selector(handleToggleModeClick(_:))
        modeBadgeButton.setAccessibilityIdentifier("galley.chrome.modeBadge")

        bottomDividerView.wantsLayer = true
        bottomDividerView.layer?.backgroundColor = ChromePalette.divider.cgColor

        addSubview(idePathLabel)
        addSubview(monoTitleLabel)
        addSubview(dirtyIndicatorLabel)
        addSubview(modeBadgeButton)
        addSubview(engineBadgeView)
        addSubview(bottomDividerView)

        applyUnconditionally(model: model)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public override var mouseDownCanMoveWindow: Bool {
        true
    }

    public var preferredHeight: CGFloat {
        model.chromeMode == .technicalIDE ? Self.ideHeight : Self.monoHeight
    }

    public var breadcrumbDisplayText: String {
        idePathLabel.stringValue
    }

    public var monoTitleDisplayText: String {
        monoTitleLabel.stringValue
    }

    public var isDirtyIndicatorVisible: Bool {
        !dirtyIndicatorLabel.isHidden
    }

    public var modeBadgeTitle: String {
        modeBadgeButton.title
    }

    public var resolvedTitlebarCenterY: CGFloat {
        let fallbackCenterY = (bounds.height - (model.chromeMode == .technicalIDE ? 1 : 0)) * 0.5
        guard let window, let closeButton = window.standardWindowButton(.closeButton) else {
            return fallbackCenterY
        }
        let closeRect = convert(closeButton.bounds, from: closeButton)
        guard closeRect.height > 0, closeRect.midY >= 4, closeRect.midY <= bounds.height - 4 else {
            return fallbackCenterY
        }
        return closeRect.midY
    }

    internal var activeTitleFrame: NSRect {
        model.chromeMode == .technicalIDE ? idePathLabel.frame : monoTitleLabel.frame
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    public func apply(model: BreadcrumbModel) {
        guard self.model != model else {
            return
        }
        applyUnconditionally(model: model)
    }

    private func applyUnconditionally(model: BreadcrumbModel) {
        self.model = model
        let isIDE = model.chromeMode == .technicalIDE

        layer?.backgroundColor = (isIDE ? ChromePalette.chromeSurface : ChromePalette.canvasBackground).cgColor
        idePathLabel.isHidden = !isIDE
        monoTitleLabel.isHidden = isIDE
        engineBadgeView.isHidden = !isIDE
        bottomDividerView.isHidden = !isIDE
        dirtyIndicatorLabel.isHidden = !model.isDirty

        idePathLabel.attributedStringValue = Self.makeBreadcrumbAttributedString(segments: model.segments)
        monoTitleLabel.stringValue = model.fileName
        modeBadgeButton.applyMode(model.chromeMode)

        needsLayout = true
    }

    public override func layout() {
        super.layout()

        let width = bounds.width
        let height = bounds.height
        let isIDE = model.chromeMode == .technicalIDE
        let centerY = resolvedTitlebarCenterY
        let leftSafeInset = resolvedTrafficLightClearance()

        bottomDividerView.frame = NSRect(x: 0, y: max(0, height - 1), width: width, height: 1)

        let rightInset: CGFloat = isIDE ? 14 : 16
        var rightCursor = width - rightInset

        if isIDE {
            let engineSize = engineBadgeView.preferredSize()
            rightCursor -= engineSize.width
            engineBadgeView.frame = NSRect(
                x: rightCursor,
                y: round(centerY - engineSize.height * 0.5),
                width: engineSize.width,
                height: engineSize.height
            )
            rightCursor -= 8
        }

        let modeSize = modeBadgeButton.preferredSize()
        rightCursor -= modeSize.width
        modeBadgeButton.frame = NSRect(
            x: rightCursor,
            y: round(centerY - modeSize.height * 0.5),
            width: modeSize.width,
            height: modeSize.height
        )

        dirtyIndicatorLabel.sizeToFit()
        let dirtyWidth = ceil(dirtyIndicatorLabel.frame.width)
        let dirtyHeight = ceil(dirtyIndicatorLabel.frame.height)
        let dirtyGap: CGFloat = model.isDirty ? 6 : 0
        let dirtyFootprint: CGFloat = model.isDirty ? (dirtyGap + dirtyWidth) : 0

        if isIDE {
            idePathLabel.sizeToFit()
            let availableWidth = max(40, rightCursor - 12 - leftSafeInset - dirtyFootprint)
            let pathWidth = min(ceil(idePathLabel.frame.width), availableWidth)
            let pathHeight = ceil(idePathLabel.frame.height)
            idePathLabel.frame = NSRect(
                x: leftSafeInset,
                y: round(centerY - pathHeight * 0.5),
                width: pathWidth,
                height: pathHeight
            )
            dirtyIndicatorLabel.frame = NSRect(
                x: idePathLabel.frame.maxX + dirtyGap,
                y: round(centerY - dirtyHeight * 0.5),
                width: dirtyWidth,
                height: dirtyHeight
            )
        } else {
            monoTitleLabel.sizeToFit()
            let leftSafe = leftSafeInset + 4
            let rightSafe = rightCursor - 12
            let maxCenterWidth = max(40, rightSafe - leftSafe - dirtyFootprint)
            let titleWidth = min(ceil(monoTitleLabel.frame.width), maxCenterWidth)
            let titleHeight = ceil(monoTitleLabel.frame.height)
            let groupWidth = titleWidth + dirtyFootprint
            let centeredX = floor((width - groupWidth) * 0.5)
            let clampedX = min(max(leftSafe, centeredX), max(leftSafe, rightSafe - groupWidth))
            monoTitleLabel.frame = NSRect(
                x: clampedX,
                y: round(centerY - titleHeight * 0.5),
                width: titleWidth,
                height: titleHeight
            )
            dirtyIndicatorLabel.frame = NSRect(
                x: monoTitleLabel.frame.maxX + dirtyGap,
                y: round(centerY - dirtyHeight * 0.5),
                width: dirtyWidth,
                height: dirtyHeight
            )
        }
    }

    private func resolvedTrafficLightClearance() -> CGFloat {
        guard let window, let zoomButton = window.standardWindowButton(.zoomButton) else {
            return Self.trafficLightInset
        }
        let zoomRect = convert(zoomButton.bounds, from: zoomButton)
        guard zoomRect.width > 0 else {
            return Self.trafficLightInset
        }
        return max(Self.trafficLightInset, ceil(zoomRect.maxX) + 16)
    }

    @objc private func handleToggleModeClick(_ sender: Any?) {
        onToggleMode?()
    }

    private static func makeBreadcrumbAttributedString(segments: [String]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let parentAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: ChromePalette.mutedText
        ]
        let separatorAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
            .foregroundColor: ChromePalette.dimText
        ]
        let fileAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: ChromePalette.primaryText
        ]

        let lastIndex = max(0, segments.count - 1)
        for (index, segment) in segments.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "  ›  ", attributes: separatorAttrs))
            }
            let attrs = index == lastIndex ? fileAttrs : parentAttrs
            result.append(NSAttributedString(string: segment, attributes: attrs))
        }
        return result
    }
}
