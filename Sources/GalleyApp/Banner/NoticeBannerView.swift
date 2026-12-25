import AppKit

enum BannerNotice: Equatable {
    /// The text comes from before a crash.
    case unsavedText
    /// Galley opened nothing, because it had crashed twice right after its start.
    case safeStart
    /// The file has a version that Galley doesn't show by itself: a very large one, or no text. Another app wrote it, or
    /// another workspace did.
    case newerVersionNotShown

    var text: String {
        switch self {
        case .unsavedText:
            return "Galley closed unexpectedly. This text was not saved."
        case .safeStart:
            return "Galley did not start properly. Your documents and unsaved text are kept."
        case .newerVersionNotShown:
            return "This file has changed, and the page shows the version from before."
        }
    }

    var symbolName: String {
        switch self {
        case .unsavedText, .safeStart:
            return "clock.arrow.circlepath"
        case .newerVersionNotShown:
            return "exclamationmark.triangle"
        }
    }

    var actions: [BannerNoticeAction] {
        switch self {
        case .unsavedText:
            return [.keep, .discard]
        case .safeStart:
            return [.openThemAgain]
        case .newerVersionNotShown:
            return [.reloadFromDisk]
        }
    }
}

enum BannerNoticeAction: String {
    case keep = "Keep"
    case discard = "Discard"
    case openThemAgain = "Open Them Again"
    case reloadFromDisk = "Reload from Disk"
}

/// Looks like `ConflictBannerView` and has the same height, so the text stands still when that one takes its place.
@MainActor
final class NoticeBannerView: NSView {
    private(set) var notice: BannerNotice?
    var onAction: ((BannerNoticeAction) -> Void)?

    let label = NSTextField(wrappingLabelWithString: "")
    private(set) var buttons: [BannerActionButton] = []
    private let cardView = FlippedBannerContainerView(frame: .zero)
    private let iconView = NSImageView(frame: .zero)
    private let name: String

    private static let inset: CGFloat = 12
    private static let iconSize: CGFloat = 14
    private static let lineHeight: CGFloat = 16
    /// From the edge of the card.
    private static let labelX = inset + iconSize + 6

    /// `name` is for tests and assistive apps.
    init(name: String) {
        self.name = name
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("galley.\(name)")

        cardView.wantsLayer = true
        cardView.layer?.borderWidth = 1
        cardView.layer?.cornerRadius = 8
        addSubview(cardView)

        iconView.contentTintColor = BannerPalette.titleAmber
        cardView.addSubview(iconView)

        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.textColor = BannerPalette.titleAmber
        label.isSelectable = false
        label.setAccessibilityIdentifier("galley.\(name).text")
        cardView.addSubview(label)

        applyAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func apply(_ newNotice: BannerNotice?) {
        notice = newNotice
        isHidden = newNotice == nil
        iconView.image = newNotice.flatMap { NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: nil) }?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        buttons.forEach { $0.removeFromSuperview() }
        buttons = (newNotice?.actions ?? []).enumerated().map { index, action in
            let button = BannerActionButton(
                title: action.rawValue,
                style: index == 0 ? .primaryAmber : .secondarySlate,
                target: self,
                action: #selector(handleClick(_:))
            )
            button.setAccessibilityIdentifier("galley.\(name).\(action)")
            cardView.addSubview(button)
            return button
        }
        label.stringValue = newNotice?.text ?? ""
        setAccessibilityLabel(newNotice?.text)
        needsLayout = true
    }

    @objc private func handleClick(_ sender: NSButton) {
        if let action = BannerNoticeAction(rawValue: sender.title) {
            onAction?(action)
        }
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        ConflictBannerView.preferredHeight - Self.lineHeight + labelHeight(forWidth: width)
    }

    private func labelHeight(forWidth width: CGFloat) -> CGFloat {
        let labelWidth = max(0, width - Self.inset * 3 - Self.labelX)
        return max(Self.lineHeight, ceil(label.sizeThatFits(NSSize(width: labelWidth, height: .greatestFiniteMagnitude)).height))
    }

    override func layout() {
        super.layout()
        // Before the bar is shown it has no size, and an inset of that is no rectangle.
        guard bounds.height > Self.inset * 2, bounds.width > Self.inset * 2 else {
            return
        }
        cardView.frame = bounds.insetBy(dx: Self.inset, dy: Self.inset)
        iconView.frame = NSRect(x: Self.inset, y: Self.inset + 1, width: Self.iconSize, height: Self.iconSize)
        label.frame = NSRect(
            x: Self.labelX,
            y: Self.inset,
            width: max(0, cardView.bounds.width - Self.inset - Self.labelX),
            height: labelHeight(forWidth: bounds.width)
        )
        let buttonHeight: CGFloat = 26
        var x = Self.inset
        for button in buttons {
            let width = button.preferredSize(height: buttonHeight).width
            button.frame = NSRect(
                x: x,
                y: cardView.bounds.height - Self.inset - buttonHeight,
                width: width,
                height: buttonHeight
            )
            x += width + 8
        }
    }

    override var isFlipped: Bool {
        true
    }

    override func isAccessibilityElement() -> Bool {
        !isHidden
    }

    override func accessibilityChildren() -> [Any]? {
        isHidden ? [] : [label] + buttons
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        layer?.backgroundColor = BannerPalette.canvasBackground.resolvedCGColor(for: effectiveAppearance)
        cardView.layer?.backgroundColor = BannerPalette.cardFill.resolvedCGColor(for: effectiveAppearance)
        cardView.layer?.borderColor = BannerPalette.cardBorder.resolvedCGColor(for: effectiveAppearance)
    }
}
