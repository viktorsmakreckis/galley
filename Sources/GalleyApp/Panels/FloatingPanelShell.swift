import AppKit
import CoreText
import Foundation
import GalleyCore

@MainActor
public final class FloatingPanelWindow: NSPanel {
    public var onCancelOperation: (() -> Void)?

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
    }

    public override var canBecomeKey: Bool {
        true
    }

    public override var canBecomeMain: Bool {
        false
    }

    public override func cancelOperation(_ sender: Any?) {
        onCancelOperation?()
    }
}

@MainActor
internal final class FlippedPanelContainerView: NSView {
    override var isFlipped: Bool {
        true
    }
}

@MainActor
public final class PanelBackdropView: NSVisualEffectView {
    public static let cornerRadius: CGFloat = 14

    public let contentContainerView: NSView

    public override init(frame frameRect: NSRect) {
        let container = FlippedPanelContainerView(frame: frameRect)
        container.wantsLayer = true
        container.layer?.cornerRadius = Self.cornerRadius
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        self.contentContainerView = container

        super.init(frame: frameRect)

        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        maskImage = Self.makeRoundedMaskImage(cornerRadius: Self.cornerRadius)
        autoresizesSubviews = false

        addSubview(container)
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
        contentContainerView.layer?.backgroundColor = PanelPalette.sheetTintOverlay.resolvedCGColor(for: appearance)
        contentContainerView.layer?.borderColor = PanelPalette.sheetBorder.resolvedCGColor(for: appearance)
        if let window, window.isVisible {
            window.invalidateShadow()
        }
    }

    public override func layout() {
        super.layout()
        contentContainerView.frame = bounds
    }

    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let side = cornerRadius * 2 + 2
        let size = NSSize(width: side, height: side)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }
}

@MainActor
public final class PanelSearchTextField: NSTextField, NSTextFieldDelegate {
    public var onQueryChanged: ((String) -> Void)?
    public var onMoveUp: (() -> Void)?
    public var onMoveDown: (() -> Void)?
    public var onCommit: (() -> Void)?
    public var onCancel: (() -> Void)?

    private let placeholderText: String
    private let fieldFont: NSFont

    public init(placeholder: String, font: NSFont) {
        self.placeholderText = placeholder
        self.fieldFont = font
        super.init(frame: .zero)

        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        isEditable = true
        isSelectable = true
        usesSingleLineMode = true
        lineBreakMode = .byTruncatingHead
        self.font = font
        if let textCell = cell as? NSTextFieldCell {
            textCell.isScrollable = true
            textCell.wraps = false
        }
        delegate = self
        applyAppearanceColors()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        textColor = PanelPalette.primaryText
        placeholderAttributedString = NSAttributedString(
            string: placeholderText,
            attributes: [
                .font: fieldFont,
                .foregroundColor: PanelPalette.placeholderText
            ]
        )
        if let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = PanelPalette.highlightBlue
            editor.textColor = PanelPalette.primaryText
        }
        needsDisplay = true
    }

    public override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result, let editor = currentEditor() as? NSTextView {
            Self.configureFieldEditor(editor)
        }
        return result
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if let editor = obj.userInfo?["NSFieldEditor"] as? NSTextView {
            Self.configureFieldEditor(editor)
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        onQueryChanged?(stringValue)
    }

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        guard !textView.hasMarkedText() else {
            return false
        }

        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
            onMoveUp?()
            return true
        case #selector(NSResponder.moveDown(_:)):
            onMoveDown?()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            onCommit?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    public static func configureFieldEditor(_ editor: NSTextView) {
        // What is typed in a field can end up in any file.
        KilledText.willLeaveDamagedFile()
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.insertionPointColor = PanelPalette.highlightBlue
    }
}

@MainActor
public final class PanelBadgePillView: NSView {
    public enum Style: Equatable {
        case blue
        case amber
        case green
        case neutral
        case disabled
    }

    private let label = NSTextField(labelWithString: "")
    private var currentText = ""
    private var currentStyle: Style = .neutral
    private var horizontalPadding: CGFloat = 9
    private var verticalPadding: CGFloat = 3
    private var cachedPreferredSize: NSSize = .zero

    public init(
        text: String = "",
        style: Style = .neutral,
        font: NSFont = NSFont.systemFont(ofSize: 11, weight: .medium),
        horizontalPadding: CGFloat = 9,
        verticalPadding: CGFloat = 3
    ) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        super.init(frame: .zero)

        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 11

        label.font = font
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        addSubview(label)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)

        configure(text: text, style: style, font: font, force: true)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public var displayText: String {
        currentText
    }

    public func configure(
        text: String,
        style: Style,
        font: NSFont? = nil,
        force: Bool = false
    ) {
        let fontChanged = font != nil && label.font != font
        guard force || currentText != text || currentStyle != style || fontChanged else {
            return
        }
        currentText = text
        currentStyle = style
        if let font {
            label.font = font
        }
        label.stringValue = text
        setAccessibilityTitle(text)
        setAccessibilityValue(text)

        let colors = Self.colors(for: style)
        label.textColor = colors.text
        let appearance = effectiveAppearance
        layer?.backgroundColor = colors.fill.resolvedCGColor(for: appearance)
        layer?.borderColor = colors.border.resolvedCGColor(for: appearance)

        label.sizeToFit()
        let width = ceil(label.frame.width) + horizontalPadding * 2
        let height = ceil(label.frame.height) + verticalPadding * 2
        cachedPreferredSize = NSSize(width: width, height: max(20, height))
        layer?.cornerRadius = min(11, cachedPreferredSize.height * 0.5)
        needsLayout = true
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let colors = Self.colors(for: currentStyle)
        let appearance = effectiveAppearance
        label.textColor = colors.text
        layer?.backgroundColor = colors.fill.resolvedCGColor(for: appearance)
        layer?.borderColor = colors.border.resolvedCGColor(for: appearance)
        needsDisplay = true
    }

    public func preferredSize() -> NSSize {
        cachedPreferredSize
    }

    public override func layout() {
        super.layout()
        let textHeight = ceil(label.frame.height)
        let textWidth = min(ceil(label.frame.width), max(0, bounds.width - horizontalPadding * 2))
        label.frame = NSRect(
            x: floor((bounds.width - textWidth) * 0.5),
            y: floor((bounds.height - textHeight) * 0.5),
            width: textWidth,
            height: textHeight
        )
    }

    private static func colors(for style: Style) -> (fill: NSColor, border: NSColor, text: NSColor) {
        switch style {
        case .blue:
            return (PanelPalette.bluePillFill, PanelPalette.bluePillBorder, PanelPalette.bluePillText)
        case .amber:
            return (PanelPalette.amberPillFill, PanelPalette.amberPillBorder, PanelPalette.amberPillText)
        case .green:
            return (PanelPalette.focusBadgeFill, PanelPalette.focusBadgeBorder, PanelPalette.focusBadgeText)
        case .neutral:
            return (PanelPalette.neutralPillFill, PanelPalette.neutralPillBorder, PanelPalette.neutralPillText)
        case .disabled:
            return (PanelPalette.disabledPillFill, PanelPalette.disabledPillBorder, PanelPalette.disabledPillText)
        }
    }
}

@MainActor
internal final class PanelKeycapView: NSView {
    static let height: CGFloat = 22
    static let minimumWidth: CGFloat = 22
    static let horizontalPadding: CGFloat = 5

    let keyText: String
    private let useMonospace: Bool
    private var isDimmed: Bool
    private var attributedText: NSAttributedString
    private var cachedWidth: CGFloat = PanelKeycapView.minimumWidth

    init(key: String, useMonospace: Bool, isDimmed: Bool) {
        self.keyText = key
        self.useMonospace = useMonospace
        self.isDimmed = isDimmed
        self.attributedText = Self.makeAttributedString(
            key: key,
            useMonospace: useMonospace,
            isDimmed: isDimmed
        )

        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 5
        applyAppearance()
        recomputeWidth()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool {
        true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func setDimmed(_ dimmed: Bool) {
        guard isDimmed != dimmed else {
            return
        }
        isDimmed = dimmed
        attributedText = Self.makeAttributedString(
            key: keyText,
            useMonospace: useMonospace,
            isDimmed: dimmed
        )
        applyAppearance()
    }

    func preferredSize() -> NSSize {
        NSSize(width: cachedWidth, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let line = CTLineCreateWithAttributedString(attributedText)
            let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            guard glyphBounds.width > 0 else {
                return
            }
            let drawX = (bounds.width - glyphBounds.width) * 0.5 - glyphBounds.origin.x
            let baselineY = (bounds.height + glyphBounds.height) * 0.5 + glyphBounds.origin.y
            context.saveGState()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: round(drawX * 2) * 0.5, y: round(baselineY * 2) * 0.5)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }

    private func applyAppearance() {
        let appearance = effectiveAppearance
        let fill = isDimmed ? PanelPalette.disabledKeycapFill : PanelPalette.keycapFill
        let border = isDimmed ? PanelPalette.disabledKeycapBorder : PanelPalette.keycapBorder
        layer?.backgroundColor = fill.resolvedCGColor(for: appearance)
        layer?.borderColor = border.resolvedCGColor(for: appearance)
        needsDisplay = true
    }

    private func recomputeWidth() {
        let line = CTLineCreateWithAttributedString(attributedText)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        cachedWidth = max(Self.minimumWidth, ceil(glyphBounds.width) + Self.horizontalPadding * 2)
    }

    private static let monoFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
    private static let systemFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    private static func makeAttributedString(
        key: String,
        useMonospace: Bool,
        isDimmed: Bool
    ) -> NSAttributedString {
        NSAttributedString(
            string: key,
            attributes: [
                .font: useMonospace ? monoFont : systemFont,
                .foregroundColor: isDimmed ? PanelPalette.disabledKeycapText : PanelPalette.keycapText
            ]
        )
    }
}

@MainActor
public final class PanelKeycapGroupView: NSView {
    private static let keySpacing: CGFloat = 4

    private var currentChord: KeyChord?
    private var currentDimmed: Bool = false
    internal private(set) var keycapViews: [PanelKeycapView] = []
    private var cachedSize: NSSize = .zero

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = false
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var isFlipped: Bool {
        true
    }

    public var keycapLabels: [String] {
        keycapViews.map(\.keyText)
    }

    public func configure(chord: KeyChord?, isDimmed: Bool) {
        if currentChord == chord {
            if currentDimmed != isDimmed {
                currentDimmed = isDimmed
                for cap in keycapViews {
                    cap.setDimmed(isDimmed)
                }
            }
            isHidden = chord == nil
            return
        }

        currentChord = chord
        currentDimmed = isDimmed

        for view in keycapViews {
            view.removeFromSuperview()
        }
        keycapViews.removeAll(keepingCapacity: true)

        guard let chord else {
            cachedSize = .zero
            isHidden = true
            setAccessibilityLabel("")
            return
        }

        isHidden = false
        let tokens = Self.keycapTokens(for: chord)
        var totalWidth: CGFloat = 0
        for (index, token) in tokens.enumerated() {
            let cap = PanelKeycapView(key: token.text, useMonospace: token.monospace, isDimmed: isDimmed)
            addSubview(cap)
            keycapViews.append(cap)
            if index > 0 {
                totalWidth += Self.keySpacing
            }
            totalWidth += cap.preferredSize().width
        }
        cachedSize = NSSize(width: totalWidth, height: PanelKeycapView.height)
        setAccessibilityLabel(tokens.map(\.text).joined(separator: " "))
        needsLayout = true
    }

    public func preferredSize() -> NSSize {
        cachedSize
    }

    public override func layout() {
        super.layout()
        var cursorX: CGFloat = 0
        for cap in keycapViews {
            let size = cap.preferredSize()
            cap.frame = NSRect(
                x: cursorX,
                y: floor((bounds.height - size.height) * 0.5),
                width: size.width,
                height: size.height
            )
            cursorX += size.width + Self.keySpacing
        }
    }

    public static func keycapTokens(for chord: KeyChord) -> [(text: String, monospace: Bool)] {
        var tokens: [(text: String, monospace: Bool)] = []
        if chord.modifiers.contains(.control) { tokens.append(("⌃", false)) }
        if chord.modifiers.contains(.option) { tokens.append(("⌥", false)) }
        if chord.modifiers.contains(.shift) { tokens.append(("⇧", false)) }
        if chord.modifiers.contains(.command) { tokens.append(("⌘", false)) }

        let keyToken: (String, Bool)
        switch chord.key {
        case "return":
            keyToken = ("↩", false)
        case "escape":
            keyToken = ("⎋", false)
        case "tab":
            keyToken = ("⇥", false)
        case "space":
            keyToken = ("Space", true)
        case "delete":
            keyToken = ("⌫", false)
        case "up":
            keyToken = ("↑", false)
        case "down":
            keyToken = ("↓", false)
        case "left":
            keyToken = ("←", false)
        case "right":
            keyToken = ("→", false)
        case "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
            keyToken = (chord.key.uppercased(), true)
        default:
            if chord.key.count == 1,
               let scalar = chord.key.unicodeScalars.first,
               (0x61...0x7A).contains(scalar.value)
            {
                keyToken = (chord.key.uppercased(), true)
            } else {
                keyToken = (chord.key, true)
            }
        }
        tokens.append(keyToken)
        return tokens
    }
}
