import AppKit

@MainActor
internal enum FindBarPalette {
    static let cardFill = ChromePalette.chromeSurface
    static let cardBorder = ChromePalette.popoverBorder
    static let fieldFill = ChromePalette.canvasBackground
    static let fieldBorder = BannerPalette.secondaryBorder
    static let focusedFieldBorder = ChromePalette.accentBlue
    static let failure = BannerPalette.diffRemovedText
}

/// A small icon or text button. As a toggle it stays lit while it is on.
@MainActor
internal final class FindBarButton: NSButton {
    enum Content {
        case symbol(String)
        case text(String)
    }

    private let content: Content
    private let isPlain: Bool

    init(_ content: Content, label: String, toolTip: String, isToggle: Bool = false, isPlain: Bool = false) {
        self.content = content
        self.isPlain = isPlain
        super.init(frame: .zero)

        setButtonType(isToggle ? .pushOnPushOff : .momentaryChange)
        isBordered = false
        focusRingType = .default
        wantsLayer = true
        layer?.cornerRadius = 6
        if let buttonCell = cell as? NSButtonCell {
            buttonCell.showsStateBy = []
            buttonCell.highlightsBy = []
        }
        self.toolTip = toolTip
        setAccessibilityLabel(label)

        switch content {
        case .symbol(let name):
            imagePosition = .imageOnly
            image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        case .text:
            imagePosition = .noImage
        }
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var state: NSControl.StateValue {
        didSet { applyStyle() }
    }

    /// A click changes the state of the cell without setting `state`, and the cell still counts as pressed here.
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        applyStyle(isPressed: false)
        return super.sendAction(action, to: target)
    }

    override var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1 : 0.4 }
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        applyStyle(isPressed: flag)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    private func applyStyle(isPressed: Bool = false) {
        let isOn = state == .on
        let textColor = isOn ? ChromePalette.modePillText : ChromePalette.secondaryText
        let fill: NSColor
        if isOn {
            fill = isPressed ? ChromePalette.modePillHoverFill : ChromePalette.modePillFill
        } else if isPressed {
            fill = BannerPalette.secondaryPressedFill
        } else {
            fill = isPlain ? .clear : BannerPalette.secondaryFill
        }
        let border = isOn ? ChromePalette.modePillBorder : BannerPalette.secondaryBorder
        layer?.backgroundColor = fill.resolvedCGColor(for: effectiveAppearance)
        layer?.borderWidth = isPlain ? 0 : 1
        layer?.borderColor = border.resolvedCGColor(for: effectiveAppearance)
        contentTintColor = textColor

        if case .text(let string) = content {
            let centered = NSMutableParagraphStyle()
            centered.alignment = .center
            attributedTitle = NSAttributedString(
                string: string,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: textColor,
                    .paragraphStyle: centered
                ]
            )
        }
    }
}

@MainActor
internal final class FindBarTextField: NSTextField {
    var onFocus: (() -> Void)?
    /// Kept apart from the document's, so that typing here never counts as an edit of the document.
    let typingUndoManager = UndoManager()

    init(placeholder: String, identifier: String) {
        super.init(frame: .zero)
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: 13)
        textColor = ChromePalette.primaryText
        placeholderString = placeholder
        usesSingleLineMode = true
        lineBreakMode = .byClipping
        cell?.isScrollable = true
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(placeholder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The field editor asks its field for this.
    @objc(undoManagerForTextView:) func undoManager(for view: NSTextView) -> UndoManager? {
        typingUndoManager
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            if let editor = currentEditor() as? NSTextView {
                PanelSearchTextField.configureFieldEditor(editor)
            }
            onFocus?()
        }
        return accepted
    }
}

/// The rounded box around a text field, with an icon before it and an optional readout after it.
@MainActor
internal final class FindBarFieldBox: NSView {
    let field: FindBarTextField
    let readout: NSTextField?
    var isFocused = false {
        didSet { applyAppearanceColors() }
    }

    private let icon = NSImageView()

    init(field: FindBarTextField, symbol: String, readout: NSTextField? = nil) {
        self.field = field
        self.readout = readout
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .medium))
        icon.contentTintColor = ChromePalette.mutedText
        addSubview(icon)
        addSubview(field)
        if let readout {
            addSubview(readout)
        }
        applyAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 7, y: (bounds.height - 14) / 2, width: 14, height: 14)
        let textX = icon.frame.maxX + 5
        var textMaxX = bounds.width - 8
        if let readout, !readout.stringValue.isEmpty {
            let size = readout.fittingSize
            let width = min(ceil(size.width), max(0, textMaxX - textX - 60))
            readout.frame = NSRect(x: textMaxX - width, y: (bounds.height - size.height) / 2, width: width, height: size.height)
            textMaxX = readout.frame.minX - 8
        }
        let height = ceil(field.fittingSize.height)
        field.frame = NSRect(x: textX, y: (bounds.height - height) / 2, width: max(0, textMaxX - textX), height: height)
    }

    private func applyAppearanceColors() {
        let border = isFocused ? FindBarPalette.focusedFieldBorder : FindBarPalette.fieldBorder
        layer?.backgroundColor = FindBarPalette.fieldFill.resolvedCGColor(for: effectiveAppearance)
        layer?.borderColor = border.resolvedCGColor(for: effectiveAppearance)
        layer?.borderWidth = isFocused ? 1.5 : 1
    }
}
