import AppKit

/// Stands in place of the text when a Workspace, or the open file of a folder, can't be read.
@MainActor
final class MissingWorkspaceView: NSView {
    let titleLabel = NSTextField(wrappingLabelWithString: "")
    let pathLabel = NSTextField(wrappingLabelWithString: "")
    let reasonLabel = NSTextField(wrappingLabelWithString: "")
    let tryAgainButton: NSButton
    let closeButton: NSButton

    var onTryAgain: (() -> Void)?
    var onCloseWorkspace: (() -> Void)?

    private(set) var missing: MissingPart?

    private let tryAgainAction = BannerActionButton(
        title: "Try Again", style: .primaryAmber, blocksFocus: false, target: nil, action: nil
    )
    private let closeAction = BannerActionButton(
        title: "Close Workspace", style: .secondarySlate, blocksFocus: false, target: nil, action: nil
    )

    override init(frame frameRect: NSRect) {
        tryAgainButton = tryAgainAction
        closeButton = closeAction
        super.init(frame: frameRect)

        wantsLayer = true
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = ChromePalette.primaryText
        pathLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        pathLabel.textColor = ChromePalette.statusText
        pathLabel.lineBreakMode = .byCharWrapping
        reasonLabel.font = .systemFont(ofSize: 13)
        reasonLabel.textColor = ChromePalette.secondaryText
        for label in [titleLabel, pathLabel, reasonLabel] {
            label.alignment = .center
            // A click must not put a text cursor on the page.
            label.isSelectable = label === pathLabel
            addSubview(label)
        }
        for button in [closeAction, tryAgainAction] {
            button.target = self
            button.focusRingType = .default
            addSubview(button)
        }
        tryAgainAction.action = #selector(tryAgain(_:))
        closeAction.action = #selector(closeWorkspace(_:))
        nextKeyView = tryAgainAction
        tryAgainAction.nextKeyView = closeAction
        closeAction.nextKeyView = self

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("galley.missingWorkspace")
        tryAgainAction.setAccessibilityIdentifier("galley.missingWorkspace.tryAgain")
        closeAction.setAccessibilityIdentifier("galley.missingWorkspace.close")
        applyAppearanceColors()
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        layer?.backgroundColor = ChromePalette.canvasBackground.resolvedCGColor(for: effectiveAppearance)
    }

    /// `nil` takes the page off the screen.
    func show(_ missing: MissingPart?) {
        self.missing = missing
        stopWaiting()
        isHidden = missing == nil
        // A hidden default button would still take Return.
        tryAgainAction.keyEquivalent = missing == nil ? "" : "\r"
        guard let missing else {
            return
        }
        if case .openFile = missing {
            closeAction.isHidden = true
        } else {
            closeAction.isHidden = false
        }
        tryAgainAction.title = missing.item.isTooLarge ? "Open" : "Try Again"
        titleLabel.stringValue = missing.item.title
        pathLabel.stringValue = missing.item.path
        reasonLabel.stringValue = missing.item.explanation
        setAccessibilityLabel("\(missing.item.title). \(missing.item.explanation)")
        needsLayout = true
    }

    /// Says so when the disk takes longer than a moment to answer.
    func startWaiting() {
        stopWaiting()
        perform(#selector(showWaiting), with: nil, afterDelay: 0.5)
    }

    private func stopWaiting() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(showWaiting), object: nil)
    }

    @objc private func showWaiting() {
        reasonLabel.stringValue = "Waiting for the disk to answer…"
        needsLayout = true
    }

    func announce(_ text: String) {
        NSAccessibility.post(
            element: window ?? self,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    override func layout() {
        super.layout()
        let width = min(460, max(0, bounds.width - 48))
        let x = floor((bounds.width - width) / 2)
        let labels: [(label: NSTextField, gapAbove: CGFloat)] = [(titleLabel, 0), (pathLabel, 8), (reasonLabel, 12)]
        let heights = labels.map { label, _ in
            ceil(label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        }
        let buttonHeight: CGFloat = 26
        let gapAboveButtons: CGFloat = 20
        let height = heights.reduce(0, +) + labels.map(\.gapAbove).reduce(0, +) + gapAboveButtons + buttonHeight

        // A little above the middle looks like the middle.
        var y = max(16, floor((bounds.height - height) * 0.42))
        for ((label, gapAbove), height) in zip(labels, heights) {
            y += gapAbove
            label.frame = NSRect(x: x, y: y, width: width, height: height)
            y += height
        }
        y += gapAboveButtons

        let buttons = [closeAction, tryAgainAction].filter { !$0.isHidden }
        let widths = buttons.map { $0.preferredSize(height: buttonHeight, horizontalPadding: 14).width }
        var buttonX = floor((bounds.width - widths.reduce(0, +) - CGFloat(buttons.count - 1) * 8) / 2)
        for (button, width) in zip(buttons, widths) {
            button.frame = NSRect(x: buttonX, y: y, width: width, height: buttonHeight)
            buttonX += width + 8
        }
    }

    /// The view below the page would give the click to its text.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func scrollWheel(with event: NSEvent) {}

    @objc private func tryAgain(_ sender: Any?) {
        onTryAgain?()
    }

    @objc private func closeWorkspace(_ sender: Any?) {
        onCloseWorkspace?()
    }
}
