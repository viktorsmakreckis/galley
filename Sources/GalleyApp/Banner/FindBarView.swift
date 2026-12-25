import AppKit
import GalleyCore

public enum FindBarStatus: Equatable {
    case empty
    case searching
    case matches(current: Int?, total: Int, hidden: Int = 0)
    case replaced(Int, remaining: Int)
    case failed(DocumentSearchFailure)

    var text: String {
        switch self {
        case .empty: ""
        case .searching: "Searching…"
        case .matches(_, total: 0, _): "No matches"
        case .matches(let current, let total, let hidden) where hidden > 0:
            "\(FindBarStatus.matches(current: current, total: total).text), \(hidden.formatted()) hidden"
        case .matches(let current?, let total, _): "\(current.formatted()) of \(total.formatted())"
        case .matches(nil, total: 1, _): "1 match"
        case .matches(nil, let total, _): "\(total.formatted()) matches"
        case .replaced(let count, _): "\(count.formatted()) replaced"
        case .failed(.invalidPattern): "Invalid pattern"
        case .failed: "Pattern too complex"
        }
    }
}

/// What Replace All asks when some matches are in the text and others in addresses that the page hides.
struct ReplaceAllQuestion: Equatable {
    let inText: Int
    let all: Int
}

@MainActor
protocol FindBarViewDelegate: AnyObject {
    func findBarQueryDidChange(_ bar: FindBarView)
    func findBar(_ bar: FindBarView, step direction: FindDirection)
    func findBarReplace(_ bar: FindBarView)
    func findBarReplaceAll(_ bar: FindBarView)
    func findBarToggleReplaceRow(_ bar: FindBarView)
    func findBarClose(_ bar: FindBarView)
    func documentUndoManager(for bar: FindBarView) -> UndoManager?
}

@MainActor
public final class FindBarView: NSView, NSTextFieldDelegate, NSUserInterfaceValidations {
    let queryField = FindBarTextField(placeholder: "Find", identifier: "galley.findBar.query")
    let replacementField = FindBarTextField(placeholder: "Replace", identifier: "galley.findBar.replacement")
    public let statusLabel = NSTextField(labelWithString: "")
    public let caseButton: NSButton
    public let wholeWordButton: NSButton
    public let regularExpressionButton: NSButton
    public let previousButton: NSButton
    public let nextButton: NSButton
    public let replaceRowButton: NSButton
    let replaceButton: BannerActionButton
    let replaceAllButton: BannerActionButton
    public let doneButton: NSButton

    weak var delegate: (any FindBarViewDelegate)?

    private let card = FlippedBannerContainerView()
    private let queryBox: FindBarFieldBox
    private let replacementBox: FindBarFieldBox

    static let outerInset: CGFloat = 12
    private static let innerInset: CGFloat = 10
    private static let rowHeight: CGFloat = 26
    private static let rowSpacing: CGFloat = 8
    private static let gap: CGFloat = 8
    private static let compactWidth: CGFloat = 500

    init() {
        caseButton = FindBarButton(.text("Aa"), label: "Match Case", toolTip: "Match Case", isToggle: true)
        wholeWordButton = FindBarButton(.text(#"\b"#), label: "Whole Word", toolTip: "Whole Word", isToggle: true)
        regularExpressionButton = FindBarButton(
            .text(".*"), label: "Regular Expression", toolTip: "Regular Expression", isToggle: true
        )
        previousButton = FindBarButton(.symbol("chevron.left"), label: "Find Previous", toolTip: "Find Previous (⇧⌘G)")
        nextButton = FindBarButton(.symbol("chevron.right"), label: "Find Next", toolTip: "Find Next (⌘G)")
        replaceRowButton = FindBarButton(
            .symbol("chevron.forward"), label: "Show Replace", toolTip: "Show Replace (⌥⌘F)", isPlain: true
        )
        replaceButton = BannerActionButton(
            title: "Replace", style: .secondarySlate, blocksFocus: false, target: nil, action: nil
        )
        replaceAllButton = BannerActionButton(
            title: "Replace All", style: .secondarySlate, blocksFocus: false, target: nil, action: nil
        )
        doneButton = BannerActionButton(title: "Done", style: .secondarySlate, blocksFocus: false, target: nil, action: nil)
        queryBox = FindBarFieldBox(field: queryField, symbol: "magnifyingglass", readout: statusLabel)
        replacementBox = FindBarFieldBox(field: replacementField, symbol: "arrow.2.squarepath")
        super.init(frame: .zero)

        replaceAllButton.ignoresRepeatedPresses = true
        wantsLayer = true
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.borderWidth = 1
        addSubview(card)

        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setAccessibilityIdentifier("galley.findBar.status")

        for box in [queryBox, replacementBox] {
            box.field.delegate = self
            box.field.onFocus = { [weak box] in box?.isFocused = true }
            card.addSubview(box)
        }

        let actions: [(NSButton, String, Selector)] = [
            (replaceRowButton, "replaceRow", #selector(toggleReplaceRow(_:))),
            (caseButton, "matchCase", #selector(changeOptions(_:))),
            (wholeWordButton, "wholeWord", #selector(changeOptions(_:))),
            (regularExpressionButton, "regularExpression", #selector(changeOptions(_:))),
            (previousButton, "previous", #selector(stepBackward(_:))),
            (nextButton, "next", #selector(stepForward(_:))),
            (doneButton, "done", #selector(close(_:))),
            (replaceButton, "replace", #selector(replace(_:))),
            (replaceAllButton, "replaceAll", #selector(replaceAll(_:)))
        ]
        for (button, name, action) in actions {
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier("galley.findBar.\(name)")
            card.addSubview(button)
        }

        identifier = NSUserInterfaceItemIdentifier("galley.findBar")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find")
        setAccessibilityIdentifier("galley.findBar")

        connectKeyViews()
        applyReplaceRowVisibility()
        applyStatus()
        applyAppearanceColors()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: What the user entered

    public var query: String {
        get { queryField.stringValue }
        set {
            queryField.stringValue = newValue
            queryField.typingUndoManager.removeAllActions()
        }
    }

    public var replacement: String {
        replacementField.stringValue
    }

    public var options: DocumentSearchOptions {
        var options: DocumentSearchOptions = []
        if caseButton.state == .on { options.insert(.caseSensitive) }
        if wholeWordButton.state == .on { options.insert(.wholeWord) }
        if regularExpressionButton.state == .on { options.insert(.regularExpression) }
        return options
    }

    public var showsReplaceRow = false {
        didSet { applyReplaceRowVisibility() }
    }

    public var status: FindBarStatus = .empty {
        didSet {
            if status != oldValue {
                applyStatus()
            }
        }
    }

    /// While it is set, the two replace buttons are its two answers.
    var question: ReplaceAllQuestion? {
        didSet {
            if question != oldValue {
                applyQuestion()
            }
        }
    }

    private var pressWasAnAnswer = false

    var hasMarkedText: Bool {
        fieldEditor?.hasMarkedText() ?? false
    }

    func clear() {
        query = ""
        replacementField.stringValue = ""
        for button in [caseButton, wholeWordButton, regularExpressionButton] {
            button.state = .off
        }
        status = .empty
        forgetTypingUndo()
    }

    func focusQuery() {
        guard !hasMarkedText else {
            return
        }
        // `selectText` alone would skip what the field does when it gets the focus.
        window?.makeFirstResponder(queryField)
    }

    func forgetTypingUndo() {
        queryField.typingUndoManager.removeAllActions()
        replacementField.typingUndoManager.removeAllActions()
    }

    private var fieldEditor: NSTextView? {
        guard let editor = window?.firstResponder as? NSTextView, editor.isDescendant(of: self) else {
            return nil
        }
        return editor
    }

    // MARK: Layout

    public override var isFlipped: Bool { true }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        var rows = 1
        if width < Self.compactWidth {
            rows += 1
        }
        if showsReplaceRow {
            rows += width < Self.compactWidth ? 2 : 1
        }
        let cardHeight = CGFloat(rows) * Self.rowHeight + CGFloat(rows - 1) * Self.rowSpacing + 2 * Self.innerInset
        return cardHeight + 2 * Self.outerInset
    }

    public override func layout() {
        super.layout()
        let height = preferredHeight(forWidth: bounds.width) - 2 * Self.outerInset
        card.frame = NSRect(
            x: Self.outerInset, y: Self.outerInset, width: max(0, bounds.width - 2 * Self.outerInset), height: height
        )

        let isCompact = bounds.width < Self.compactWidth
        let fieldX = Self.innerInset + 18
        let right = card.bounds.width - Self.innerInset
        var y = Self.innerInset

        func place(_ views: [(NSView, CGFloat)], from start: CGFloat) {
            var x = start
            for (view, width) in views {
                view.frame = NSRect(x: x, y: y, width: width, height: Self.rowHeight)
                x += width + 4
            }
        }
        func width(_ views: [(NSView, CGFloat)]) -> CGFloat {
            views.reduce(-4) { $0 + $1.1 + 4 }
        }
        func titleWidth(_ button: NSButton) -> CGFloat {
            (button as! BannerActionButton).preferredSize(height: Self.rowHeight).width
        }
        func nextRow() {
            y += Self.rowHeight + Self.rowSpacing
        }

        let toggles: [(NSView, CGFloat)] = [(caseButton, 28), (wholeWordButton, 28), (regularExpressionButton, 28)]
        let steps: [(NSView, CGFloat)] = [(previousButton, 28), (nextButton, 28)]
        let done: [(NSView, CGFloat)] = [(doneButton, titleWidth(doneButton))]
        let doneX = right - width(done)
        let stepsX = doneX - Self.gap - width(steps)
        let togglesX = isCompact ? fieldX : stepsX - Self.gap - width(toggles)
        let fieldRight = isCompact ? right : togglesX - Self.gap

        replaceRowButton.frame = NSRect(x: Self.innerInset - 6, y: y, width: 20, height: Self.rowHeight)
        queryBox.frame = NSRect(x: fieldX, y: y, width: max(0, fieldRight - fieldX), height: Self.rowHeight)
        if isCompact {
            nextRow()
        }
        place(toggles, from: togglesX)
        place(steps, from: stepsX)
        place(done, from: doneX)

        nextRow()
        var replaceButtons: [(NSView, CGFloat)] = [replaceButton, replaceAllButton].map { ($0, titleWidth($0)) }
        // Two long titles need more than the space below the switches, and in a narrow bar more than one row has.
        let excess = max(0, width(replaceButtons) - (right - Self.innerInset))
        replaceButtons = replaceButtons.map { ($0.0, $0.1 - excess / 2) }
        let replaceX = min(isCompact ? fieldX : togglesX, right - width(replaceButtons))
        let replacementRight = isCompact ? right : replaceX - Self.gap
        replacementBox.frame = NSRect(x: fieldX, y: y, width: max(0, replacementRight - fieldX), height: Self.rowHeight)
        if isCompact {
            nextRow()
        }
        place(replaceButtons, from: replaceX)
    }

    private func applyReplaceRowVisibility() {
        if !showsReplaceRow {
            question = nil
            if fieldEditor?.isDescendant(of: replacementField) == true {
                focusQuery()
            }
        }
        for view in [replacementBox, replaceButton, replaceAllButton] {
            view.isHidden = !showsReplaceRow
        }
        let symbol = showsReplaceRow ? "chevron.down" : "chevron.forward"
        replaceRowButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        replaceRowButton.setAccessibilityLabel(showsReplaceRow ? "Hide Replace" : "Show Replace")
        replaceRowButton.toolTip = showsReplaceRow ? "Hide Replace" : "Show Replace (⌥⌘F)"
        needsLayout = true
    }

    /// Tab moves between the fields, and with keyboard navigation turned on also through the buttons.
    private func connectKeyViews() {
        let order: [NSView] = [
            queryField, replacementField, replaceButton, replaceAllButton,
            replaceRowButton, caseButton, wholeWordButton, regularExpressionButton, previousButton, nextButton, doneButton
        ]
        for (view, next) in zip(order, order.dropFirst() + [queryField]) {
            view.nextKeyView = next
        }
    }

    private func applyQuestion() {
        replaceButton.title = question.map { "Replace \($0.inText.formatted()) in Text" } ?? "Replace"
        replaceAllButton.title = question.map { "Replace All \($0.all.formatted())" } ?? "Replace All"
        replaceButton.style = question == nil ? .secondarySlate : .primaryAmber
        replaceButton.keyEquivalent = question == nil ? "" : "\r"
        replaceButton.ignoresRepeatedPresses = question != nil
        needsLayout = true
        guard question != nil else {
            return
        }
        // Another press of the same key must not choose the answer that changes what nobody sees.
        if window?.firstResponder === replaceAllButton {
            window?.makeFirstResponder(replaceButton)
        }
        NSAccessibility.post(
            element: window ?? self,
            notification: .announcementRequested,
            userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    var announcement: String {
        "\(status.text). \(replaceButton.title), or \(replaceAllButton.title)."
    }

    private func applyStatus() {
        statusLabel.stringValue = status.text
        if case .failed = status {
            statusLabel.textColor = FindBarPalette.failure
        } else {
            statusLabel.textColor = ChromePalette.mutedText
        }
        let hasMatches = switch status {
        case .matches(_, let count, _), .replaced(_, remaining: let count): count > 0
        case .empty, .searching, .failed: false
        }
        for button in [previousButton, nextButton, replaceButton, replaceAllButton] {
            button.isEnabled = hasMatches
        }
        queryBox.needsLayout = true
        NSAccessibility.post(element: statusLabel, notification: .valueChanged)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        layer?.backgroundColor = BannerPalette.canvasBackground.resolvedCGColor(for: effectiveAppearance)
        card.layer?.backgroundColor = FindBarPalette.cardFill.resolvedCGColor(for: effectiveAppearance)
        card.layer?.borderColor = FindBarPalette.cardBorder.resolvedCGColor(for: effectiveAppearance)
    }

    // MARK: Fields

    public func controlTextDidChange(_ notification: Notification) {
        question = nil
        guard notification.object as? NSTextField === queryField, !hasMarkedText else {
            return
        }
        delegate?.findBarQueryDidChange(self)
    }

    public func controlTextDidEndEditing(_ notification: Notification) {
        for box in [queryBox, replacementBox] where notification.object as? NSTextField === box.field {
            box.isFocused = false
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                delegate?.findBar(self, step: .backward)
            } else if control === replacementField || question != nil {
                replace(control)
            } else {
                delegate?.findBar(self, step: .forward)
            }
            return true
        case #selector(cancelOperation(_:)):
            escape()
            return true
        default:
            return false
        }
    }

    /// Esc takes the question back first and closes the bar when there is none.
    private func escape() {
        if question == nil {
            delegate?.findBarClose(self)
        } else {
            question = nil
        }
    }

    // MARK: Buttons

    /// A button passes on the keys it has no use for, and AppKit makes no command of them.
    public override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\u{1B}" {
            escape()
        } else {
            super.keyDown(with: event)
        }
    }

    @objc private func changeOptions(_ sender: Any?) {
        delegate?.findBarQueryDidChange(self)
    }

    @objc private func stepForward(_ sender: Any?) {
        delegate?.findBar(self, step: .forward)
    }

    @objc private func stepBackward(_ sender: Any?) {
        delegate?.findBar(self, step: .backward)
    }

    /// The repeats of a key that answered the question do nothing. They would go on to replace the hidden matches, which
    /// the answer left alone.
    @objc private func replace(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .keyDown, event?.isARepeat == true, pressWasAnAnswer {
            return
        }
        pressWasAnAnswer = question != nil
        delegate?.findBarReplace(self)
    }

    @objc private func replaceAll(_ sender: Any?) {
        delegate?.findBarReplaceAll(self)
    }

    @objc private func toggleReplaceRow(_ sender: Any?) {
        delegate?.findBarToggleReplaceRow(self)
    }

    @objc private func close(_ sender: Any?) {
        delegate?.findBarClose(self)
    }

    // MARK: Menu commands while a field has focus

    private var undoTarget: UndoManager? {
        if let typing = fieldEditor?.undoManager, typing.canUndo {
            return typing
        }
        return delegate?.documentUndoManager(for: self)
    }

    private var redoTarget: UndoManager? {
        if let typing = fieldEditor?.undoManager, typing.canRedo {
            return typing
        }
        return delegate?.documentUndoManager(for: self)
    }

    @objc func undo(_ sender: Any?) {
        undoTarget?.undo()
    }

    @objc func redo(_ sender: Any?) {
        redoTarget?.redo()
    }

    @objc func copyMarkdown(_ sender: Any?) {
        fieldEditor?.copy(sender)
    }

    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            let manager = undoTarget
            (item as? NSMenuItem)?.title = manager?.undoMenuItemTitle ?? "Undo"
            return manager?.canUndo ?? false
        case #selector(redo(_:)):
            let manager = redoTarget
            (item as? NSMenuItem)?.title = manager?.redoMenuItemTitle ?? "Redo"
            return manager?.canRedo ?? false
        case #selector(copyMarkdown(_:)):
            return (fieldEditor?.selectedRange().length ?? 0) > 0
        default:
            return false
        }
    }
}
