import AppKit

/// Says that the file of the text below is gone, and offers to write it again.
@MainActor
public final class FileDeletedBannerView: NSView {
    public static let preferredHeight = ConflictBannerView.preferredHeight

    let titleLabel = NSTextField(labelWithString: "")
    let subtitleLabel = NSTextField(labelWithString: "Your text is still in Galley")
    private(set) lazy var saveAgainButton = BannerActionButton(
        title: "Save Again", style: .primaryAmber, target: self, action: #selector(saveAgain(_:))
    )
    private(set) lazy var closeButton = BannerActionButton(
        title: "Close", style: .secondarySlate, target: self, action: #selector(close(_:))
    )

    var onSaveAgain: (() -> Void)?
    var onClose: (() -> Void)?

    /// `nil` hides the bar.
    var fileName: String? {
        didSet {
            isHidden = fileName == nil
            if let fileName {
                titleLabel.stringValue = "“\(fileName)” was moved or deleted"
                titleLabel.toolTip = titleLabel.stringValue
                setAccessibilityLabel(titleLabel.stringValue)
                needsLayout = true
            }
        }
    }

    private let cardView = FlippedBannerContainerView(frame: .zero)
    private let iconView = NSImageView(frame: .zero)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("galley.fileDeletedBanner")

        cardView.wantsLayer = true
        cardView.layer?.borderWidth = 1
        cardView.layer?.cornerRadius = 8
        iconView.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        iconView.contentTintColor = BannerPalette.titleAmber

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = BannerPalette.titleAmber
        // Both the name and what happened to it have to stay readable in a narrow window.
        titleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = BannerPalette.subtitleAmber
        subtitleLabel.alignment = .right
        subtitleLabel.lineBreakMode = .byTruncatingTail

        addSubview(cardView)
        for view in [iconView, titleLabel, subtitleLabel, saveAgainButton, closeButton] {
            cardView.addSubview(view)
        }
        applyAppearanceColors()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        let appearance = effectiveAppearance
        layer?.backgroundColor = BannerPalette.canvasBackground.resolvedCGColor(for: appearance)
        cardView.layer?.backgroundColor = BannerPalette.cardFill.resolvedCGColor(for: appearance)
        cardView.layer?.borderColor = BannerPalette.cardBorder.resolvedCGColor(for: appearance)
    }

    public override func isAccessibilityElement() -> Bool {
        !isHidden
    }

    public override func accessibilityChildren() -> [Any]? {
        isHidden ? [] : [titleLabel, subtitleLabel, saveAgainButton, closeButton]
    }

    public override func layout() {
        super.layout()
        let inset: CGFloat = 12
        cardView.frame = bounds.insetBy(dx: min(inset, bounds.width / 2), dy: min(inset, bounds.height / 2))
        let right = max(inset, cardView.bounds.width - inset)

        iconView.frame = NSRect(x: inset, y: inset + 1, width: 14, height: 14)
        let titleX = iconView.frame.maxX + 6
        let titleWidth = min(Self.width(of: titleLabel), max(0, right - titleX))
        titleLabel.frame = NSRect(x: titleX, y: inset, width: titleWidth, height: 16)

        // Half of it would say nothing.
        let subtitleWidth = Self.width(of: subtitleLabel)
        subtitleLabel.isHidden = titleLabel.frame.maxX + inset + subtitleWidth > right
        subtitleLabel.frame = NSRect(x: right - subtitleWidth, y: inset + 1, width: subtitleWidth, height: 15)

        var x = inset
        for button in [saveAgainButton, closeButton] {
            let size = button.preferredSize(height: 26)
            button.frame = NSRect(
                x: x, y: cardView.bounds.height - inset - size.height,
                width: min(size.width, max(0, right - x)), height: size.height
            )
            x = button.frame.maxX + 8
        }
    }

    /// A label cuts its text off when it gets no more than the width of the letters.
    private static func width(of label: NSTextField) -> CGFloat {
        ceil(label.intrinsicContentSize.width) + 4
    }

    @objc private func saveAgain(_ sender: Any?) {
        onSaveAgain?()
    }

    @objc private func close(_ sender: Any?) {
        onClose?()
    }
}
