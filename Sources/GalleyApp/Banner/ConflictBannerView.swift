import AppKit
import os

internal enum BannerPalette {
    static let canvasBackground = ChromePalette.adaptiveColor(light: 0xFFFFFF, dark: 0x16181D)
    static let cardFill = ChromePalette.adaptiveColor(light: 0xFFF8EB, dark: 0x2A2012)
    static let cardBorder = ChromePalette.adaptiveColor(light: 0xE2B86B, dark: 0x8A611E)
    static let titleAmber = ChromePalette.adaptiveColor(light: 0x92400E, dark: 0xF2B642)
    static let subtitleAmber = ChromePalette.adaptiveColor(light: 0xA15C07, dark: 0xD99B2E)

    static let primaryFill = ChromePalette.adaptiveColor(light: 0xB45309, dark: 0xE59A1E)
    static let primaryPressedFill = ChromePalette.adaptiveColor(light: 0x92400E, dark: 0xCF8816)
    static let primaryText = ChromePalette.adaptiveColor(light: 0xFFFFFF, dark: 0x16181D)

    static let secondaryFill = ChromePalette.adaptiveColor(light: 0xFFFFFF, dark: 0x2E3440)
    static let secondaryPressedFill = ChromePalette.adaptiveColor(light: 0xEEF1F5, dark: 0x3B4352)
    static let secondaryBorder = ChromePalette.adaptiveColor(light: 0xCBD2DC, dark: 0x434B59)
    static let secondaryText = ChromePalette.adaptiveColor(light: 0x1F2328, dark: 0xE6EDF3)

    static let sheetHeaderBackground = ChromePalette.adaptiveColor(light: 0xF5F6F8, dark: 0x1C2029)
    static let sheetDivider = ChromePalette.adaptiveColor(light: 0xD8DEE6, dark: 0x2E3440)
    static let sheetTitleText = ChromePalette.adaptiveColor(light: 0x1F2328, dark: 0xF0F3F8)
    static let sheetSecondaryText = ChromePalette.adaptiveColor(light: 0x525D6B, dark: 0xA5B1C2)
    static let sheetGutterText = ChromePalette.adaptiveColor(light: 0x6E7781, dark: 0x6E7681)

    static let diffHunkBackground = ChromePalette.adaptiveColor(light: 0xDDF4FF, dark: 0x1C2536)
    static let diffHunkText = ChromePalette.adaptiveColor(light: 0x0969DA, dark: 0x79C0FF)
    static let diffRemovedBackground = ChromePalette.adaptiveColor(light: 0xFFEBE9, dark: 0x331C20)
    static let diffRemovedText = ChromePalette.adaptiveColor(light: 0xA40E26, dark: 0xFFA198)
    static let diffAddedBackground = ChromePalette.adaptiveColor(light: 0xDAFBE1, dark: 0x173022)
    static let diffAddedText = ChromePalette.adaptiveColor(light: 0x116329, dark: 0x7EE787)
    static let diffContextBackground = ChromePalette.adaptiveColor(light: 0xFFFFFF, dark: 0x16181D)
    static let diffContextText = ChromePalette.adaptiveColor(light: 0x1F2328, dark: 0xC9D1D9)
    static let diffMetaBackground = ChromePalette.adaptiveColor(light: 0xF6F8FA, dark: 0x1C2029)
    static let diffMetaText = ChromePalette.adaptiveColor(light: 0x57606A, dark: 0x8B949E)
}

internal enum BannerButtonStyle {
    case primaryAmber
    case secondarySlate
}

@MainActor
internal final class BannerActionButton: NSButton {
    var style: BannerButtonStyle {
        didSet { applyStyle() }
    }
    /// The second half of a double-click and the repeats of a key that is held down do nothing.
    var ignoresRepeatedPresses = false
    private let blocksFocus: Bool
    private var isPressed = false

    init(
        title: String,
        style: BannerButtonStyle,
        blocksFocus: Bool = true,
        target: AnyObject?,
        action: Selector?
    ) {
        self.style = style
        self.blocksFocus = blocksFocus
        super.init(frame: .zero)

        self.target = target
        self.action = action
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .none
        refusesFirstResponder = blocksFocus
        wantsLayer = true

        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var acceptsFirstResponder: Bool {
        !blocksFocus
    }

    override var title: String {
        didSet {
            applyTitleStyling()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, !(ignoresRepeatedPresses && event.clickCount > 1) else {
            return
        }
        isPressed = true
        applyStyle()
        super.mouseDown(with: event)
        isPressed = false
        applyStyle()
    }

    override func keyDown(with event: NSEvent) {
        if !(ignoresRepeatedPresses && event.isARepeat) {
            super.keyDown(with: event)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    func preferredSize(height: CGFloat = 25, horizontalPadding: CGFloat = 12) -> NSSize {
        let textWidth = ceil(attributedTitle.size().width)
        return NSSize(width: textWidth + horizontalPadding * 2, height: height)
    }

    private func applyStyle() {
        guard let layer else {
            return
        }
        layer.cornerRadius = 6
        layer.masksToBounds = true
        let appearance = effectiveAppearance
        switch style {
        case .primaryAmber:
            let fill = isPressed ? BannerPalette.primaryPressedFill : BannerPalette.primaryFill
            layer.backgroundColor = fill.resolvedCGColor(for: appearance)
            layer.borderWidth = 0
            layer.borderColor = nil
        case .secondarySlate:
            let fill = isPressed ? BannerPalette.secondaryPressedFill : BannerPalette.secondaryFill
            layer.backgroundColor = fill.resolvedCGColor(for: appearance)
            layer.borderWidth = 1
            layer.borderColor = BannerPalette.secondaryBorder.resolvedCGColor(for: appearance)
        }
        applyTitleStyling()
        needsDisplay = true
    }

    private func applyTitleStyling() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail

        let font: NSFont
        let color: NSColor
        switch style {
        case .primaryAmber:
            font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            color = BannerPalette.primaryText
        case .secondarySlate:
            font = NSFont.systemFont(ofSize: 12, weight: .medium)
            color = BannerPalette.secondaryText
        }

        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
    }
}

private final class BannerTimerBox: Sendable {
    private let lock = OSAllocatedUnfairLock<DispatchSourceTimer?>(initialState: nil)

    var isActive: Bool {
        lock.withLock { $0 != nil }
    }

    func start(handler: @escaping @Sendable () -> Void) {
        let alreadyRunning = lock.withLock { $0 != nil }
        guard !alreadyRunning else {
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(250))
        timer.setEventHandler(handler: handler)
        let installed = lock.withLock { current -> Bool in
            guard current == nil else {
                return false
            }
            current = timer
            return true
        }
        if installed {
            timer.resume()
        } else {
            timer.cancel()
        }
    }

    func stop() {
        let existing = lock.withLock { current -> DispatchSourceTimer? in
            let previous = current
            current = nil
            return previous
        }
        existing?.cancel()
    }
}

@MainActor
internal final class FlippedBannerContainerView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
}

@MainActor
public final class ConflictBannerView: NSView {
    public static let preferredHeight: CGFloat = 98

    public let titleLabel: NSTextField
    public let subtitleLabel: NSTextField
    public let reloadButton: NSButton
    public let keepButton: NSButton
    public let viewDiffButton: NSButton

    public var onAction: ((ConflictBannerAction) -> Void)?
    public private(set) var state: ConflictBannerState = .hidden

    private let cardView: FlippedBannerContainerView
    private let iconView: NSImageView
    private let reloadActionButton: BannerActionButton
    private let keepActionButton: BannerActionButton
    private let viewDiffActionButton: BannerActionButton
    private let refreshTimer = BannerTimerBox()

    public override init(frame frameRect: NSRect) {
        let card = FlippedBannerContainerView(frame: .zero)
        card.wantsLayer = true
        card.layer?.backgroundColor = BannerPalette.cardFill.cgColor
        card.layer?.borderColor = BannerPalette.cardBorder.cgColor
        card.layer?.borderWidth = 1
        card.layer?.cornerRadius = 8

        let icon = NSImageView(frame: .zero)
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.image = NSImage(
            systemSymbolName: "exclamationmark.triangle",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(symbolConfig)
        icon.contentTintColor = BannerPalette.titleAmber
        icon.imageScaling = .scaleProportionallyDown

        let title = NSTextField(labelWithString: "File changed on disk")
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.textColor = BannerPalette.titleAmber
        title.lineBreakMode = .byTruncatingTail
        title.usesSingleLineMode = true
        title.identifier = NSUserInterfaceItemIdentifier("galley.conflictBanner.title")
        title.setAccessibilityIdentifier("galley.conflictBanner.title")

        let subtitle = NSTextField(labelWithString: "Modified just now · unsaved edits kept")
        subtitle.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        subtitle.textColor = BannerPalette.subtitleAmber
        subtitle.alignment = .right
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.usesSingleLineMode = true
        subtitle.identifier = NSUserInterfaceItemIdentifier("galley.conflictBanner.subtitle")
        subtitle.setAccessibilityIdentifier("galley.conflictBanner.subtitle")

        self.cardView = card
        self.iconView = icon
        self.titleLabel = title
        self.subtitleLabel = subtitle

        let reload = BannerActionButton(
            title: "Reload from Disk",
            style: .secondarySlate,
            blocksFocus: true,
            target: nil,
            action: nil
        )
        reload.identifier = NSUserInterfaceItemIdentifier("galley.conflictBanner.reloadButton")
        reload.setAccessibilityIdentifier("galley.conflictBanner.reloadButton")

        let keep = BannerActionButton(
            title: "Keep My Edits",
            style: .secondarySlate,
            blocksFocus: true,
            target: nil,
            action: nil
        )
        keep.identifier = NSUserInterfaceItemIdentifier("galley.conflictBanner.keepButton")
        keep.setAccessibilityIdentifier("galley.conflictBanner.keepButton")

        let viewDiff = BannerActionButton(
            title: "View Diff",
            style: .primaryAmber,
            blocksFocus: true,
            target: nil,
            action: nil
        )
        viewDiff.identifier = NSUserInterfaceItemIdentifier("galley.conflictBanner.viewDiffButton")
        viewDiff.setAccessibilityIdentifier("galley.conflictBanner.viewDiffButton")

        self.reloadActionButton = reload
        self.keepActionButton = keep
        self.viewDiffActionButton = viewDiff
        self.reloadButton = reload
        self.keepButton = keep
        self.viewDiffButton = viewDiff

        super.init(frame: frameRect)

        wantsLayer = true

        identifier = NSUserInterfaceItemIdentifier("galley.conflictBanner")
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("galley.conflictBanner")
        setAccessibilityLabel("File changed on disk")

        reload.target = self
        reload.action = #selector(handleReloadClicked(_:))
        keep.target = self
        keep.action = #selector(handleKeepClicked(_:))
        viewDiff.target = self
        viewDiff.action = #selector(handleViewDiffClicked(_:))

        addSubview(card)
        card.addSubview(icon)
        card.addSubview(title)
        card.addSubview(subtitle)
        card.addSubview(reload)
        card.addSubview(keep)
        card.addSubview(viewDiff)

        applyAppearanceColors()
        isHidden = true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    internal var cardBackgroundLayerColor: CGColor? {
        cardView.layer?.backgroundColor
    }

    internal var cardBorderLayerColor: CGColor? {
        cardView.layer?.borderColor
    }

    private func applyAppearanceColors() {
        let appearance = effectiveAppearance
        layer?.backgroundColor = BannerPalette.canvasBackground.resolvedCGColor(for: appearance)
        cardView.layer?.backgroundColor = BannerPalette.cardFill.resolvedCGColor(for: appearance)
        cardView.layer?.borderColor = BannerPalette.cardBorder.resolvedCGColor(for: appearance)
        iconView.contentTintColor = BannerPalette.titleAmber
        titleLabel.textColor = BannerPalette.titleAmber
        subtitleLabel.textColor = BannerPalette.subtitleAmber
        needsDisplay = true
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        refreshTimer.stop()
    }

    public override var isFlipped: Bool {
        true
    }

    public override var acceptsFirstResponder: Bool {
        false
    }

    public override func isAccessibilityElement() -> Bool {
        !isHidden
    }

    public override func accessibilityChildren() -> [Any]? {
        guard !isHidden else {
            return []
        }
        return [titleLabel, subtitleLabel, reloadButton, keepButton, viewDiffButton]
    }

    internal var isRefreshTimerActive: Bool {
        refreshTimer.isActive
    }

    public func apply(state newState: ConflictBannerState, now: Date = Date()) {
        state = newState
        switch newState {
        case .hidden:
            refreshTimer.stop()
            isHidden = true
        case .visible(let details):
            subtitleLabel.stringValue = details.relativeSubtitle(relativeTo: now)
            isHidden = false
            startRefreshTimerIfNeeded()
            needsLayout = true
            needsDisplay = true
        }
    }

    public override func layout() {
        super.layout()

        let outerInset: CGFloat = 12
        let cardWidth = max(0, bounds.width - outerInset * 2)
        let cardHeight = max(0, bounds.height - outerInset * 2)
        cardView.frame = NSRect(x: outerInset, y: outerInset, width: cardWidth, height: cardHeight)

        let innerInset: CGFloat = 12
        let innerRight = max(innerInset, cardWidth - innerInset)
        let innerWidth = max(0, innerRight - innerInset)

        let topRowY = innerInset
        let topRowHeight: CGFloat = 16
        let iconSize: CGFloat = 14
        iconView.frame = NSRect(
            x: innerInset,
            y: topRowY + floor((topRowHeight - iconSize) / 2),
            width: iconSize,
            height: iconSize
        )

        let titleX = iconView.frame.maxX + 6
        let unbounded = NSSize(width: CGFloat.greatestFiniteMagnitude, height: topRowHeight)
        let titleFitWidth = ceil(titleLabel.sizeThatFits(unbounded).width) + 4
        let subtitleFitWidth = ceil(subtitleLabel.sizeThatFits(unbounded).width) + 4
        let minGap: CGFloat = 12
        let maxTitleWidth = max(0, innerRight - titleX)
        let actualTitleWidth = min(titleFitWidth, maxTitleWidth)
        titleLabel.frame = NSRect(
            x: titleX,
            y: topRowY,
            width: actualTitleWidth,
            height: topRowHeight
        )

        let subtitleMinX = titleLabel.frame.maxX + minGap
        let availableSubtitleWidth = max(0, innerRight - subtitleMinX)
        let actualSubtitleWidth = min(subtitleFitWidth, availableSubtitleWidth)
        subtitleLabel.frame = NSRect(
            x: innerRight - actualSubtitleWidth,
            y: topRowY + 1,
            width: actualSubtitleWidth,
            height: topRowHeight - 1
        )

        let buttonHeight: CGFloat = 26
        let buttonY = max(topRowY + topRowHeight + 8, cardHeight - innerInset - buttonHeight)
        let buttonSpacing: CGFloat = 8

        let reloadSize = reloadActionButton.preferredSize(height: buttonHeight)
        let keepSize = keepActionButton.preferredSize(height: buttonHeight)
        let viewDiffSize = viewDiffActionButton.preferredSize(height: buttonHeight)

        var cursorX = innerInset
        reloadActionButton.frame = NSRect(
            x: cursorX,
            y: buttonY,
            width: min(reloadSize.width, max(0, innerWidth)),
            height: buttonHeight
        )
        cursorX = reloadActionButton.frame.maxX + buttonSpacing

        keepActionButton.frame = NSRect(
            x: cursorX,
            y: buttonY,
            width: min(keepSize.width, max(0, innerRight - cursorX)),
            height: buttonHeight
        )
        cursorX = keepActionButton.frame.maxX + buttonSpacing

        viewDiffActionButton.frame = NSRect(
            x: cursorX,
            y: buttonY,
            width: min(viewDiffSize.width, max(0, innerRight - cursorX)),
            height: buttonHeight
        )
    }

    private func startRefreshTimerIfNeeded() {
        refreshTimer.start { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshRelativeSubtitle()
            }
        }
    }

    private func refreshRelativeSubtitle() {
        guard case .visible(let details) = state else {
            refreshTimer.stop()
            return
        }
        let updated = details.relativeSubtitle(relativeTo: Date())
        if subtitleLabel.stringValue != updated {
            subtitleLabel.stringValue = updated
            needsLayout = true
        }
    }

    @objc private func handleReloadClicked(_ sender: Any?) {
        onAction?(.reloadFromDisk)
    }

    @objc private func handleKeepClicked(_ sender: Any?) {
        onAction?(.keepMyEdits)
    }

    @objc private func handleViewDiffClicked(_ sender: Any?) {
        onAction?(.viewDiff)
    }
}
