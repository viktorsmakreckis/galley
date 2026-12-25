import AppKit
import GalleyCore

@MainActor
public final class GalleyTextView: NSTextView {
    public let galleyTextStorage: NSTextStorage
    public let galleyContentStorage: NSTextContentStorage
    public let galleyTextLayoutManager: GalleyTextLayoutManager
    public let galleyTextContainer: NSTextContainer

    public private(set) var willSwitchToNSLayoutManagerCount: Int = 0
    public private(set) var unsupportedAttributeAddedCount: Int = 0

    public var pasteboard: NSPasteboard = .general
    public var clipboardContextProvider: (() -> ClipboardDocumentContext?)?
    public var focusContextProvider: (() -> FocusContext)?

    internal var onAtomicSelectionChange: ((NSRange) -> Void)?
    internal var onDidChangeText: (() -> Void)?
    internal var onDidDrawFrame: (() -> Void)?
    internal var onEffectiveAppearanceDidChange: (() -> Void)?
    internal var onContainerWidthDidChange: ((CGFloat) -> Void)?
    internal var keepTextInPlace: ((_ change: () -> Void) -> Void)?
    internal var roomForText: ((_ heightOfText: CGFloat) -> CGFloat?)?
    internal var onDidLayOut: (() -> Void)?
    internal var onScrollToEnd: (() -> Void)?
    internal var moveToEnd: ((_ move: () -> Void) -> Void)?
    internal var onScrollByKey: (() -> Void)?
    internal var onFollowLink: ((ResolvedLink) -> Void)?
    /// What the tip under a link says while Cmd is held.
    internal var addressOfLink: ((ResolvedLinkTarget) -> String)?
    internal var onToggleTaskCheckbox: ((TaskCheckboxHitTarget) -> Void)?
    internal var onMarkdownEdit: ((_ plan: MarkdownEditPlan, _ actionName: String) -> Void)?

    internal let documentState: EditorDocumentState
    private let selectionNavigation: GalleySelectionNavigation
    private let atomicNavigator: GalleyAtomicNavigator
    private var selectionAnchor: Int?
    private var isFocused = false
    private var pressedTarget: PointerTarget?
    /// While AppKit builds a menu for a finished row or from the keyboard, it can only select this.
    private var rangesForMenu: [NSValue]?
    /// Where the pointer last moved inside this view. `flagsChanged` events don't say where it is.
    private var pointerLocationInWindow: NSPoint?
    private var showsLinkCursor = false
    let linkTip = LinkTip()
    private var isDropping = false
    private var isYanking = false
    private var lastAppliedEffectiveAppearanceName: NSAppearance.Name?
    private var lastNotifiedContainerWidth: CGFloat = 0
    private var pointerTrackingArea: NSTrackingArea?
    nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []

    public init(
        frame frameRect: NSRect,
        documentState: EditorDocumentState,
        contentStorageDelegate: GalleyContentStorageDelegate,
        layoutManagerDelegate: GalleyLayoutManagerDelegate,
        atomicNavigator: GalleyAtomicNavigator = GalleyAtomicNavigator()
    ) {
        self.documentState = documentState
        self.atomicNavigator = atomicNavigator

        let contentStorage = NSTextContentStorage()
        let textStorage: NSTextStorage
        if let existingStorage = contentStorage.textStorage {
            textStorage = existingStorage
        } else {
            let created = NSTextStorage()
            contentStorage.textStorage = created
            textStorage = created
        }
        contentStorage.delegate = contentStorageDelegate

        let textLayoutManager = GalleyTextLayoutManager()
        textLayoutManager.delegate = layoutManagerDelegate

        let initialWidth = max(frameRect.width - GalleyEditorTheme.theme(for: documentState.chromeMode).leftGutterWidth * 2, 120)
        let textContainer = NSTextContainer(
            size: NSSize(width: initialWidth, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        textLayoutManager.textContainer = textContainer
        let selectionNavigation = GalleySelectionNavigation(layoutManager: textLayoutManager)
        textLayoutManager.textSelectionNavigation = selectionNavigation
        self.selectionNavigation = selectionNavigation

        contentStorage.addTextLayoutManager(textLayoutManager)
        contentStorage.primaryTextLayoutManager = textLayoutManager

        self.galleyTextStorage = textStorage
        self.galleyContentStorage = contentStorage
        self.galleyTextLayoutManager = textLayoutManager
        self.galleyTextContainer = textContainer

        super.init(frame: frameRect, textContainer: textContainer)

        configureEditorDefaults()
        applyTheme(GalleyEditorTheme.theme(for: documentState.chromeMode))
        let syncedWidth = max(120, galleyTextContainer.size.width)
        documentState.tableContainerWidth = syncedWidth
        lastNotifiedContainerWidth = syncedWidth
        lastAppliedEffectiveAppearanceName = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        installObservers()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func applyTheme(_ theme: GalleyEditorTheme) {
        let targetInset = NSSize(width: theme.leftGutterWidth, height: theme.topBottomInset)
        if textContainerInset != targetInset {
            textContainerInset = targetInset
        }
        let availableWidth = bounds.width - targetInset.width * 2
        if availableWidth >= 120, abs(galleyTextContainer.size.width - availableWidth) >= 0.5 {
            galleyTextContainer.size = NSSize(width: availableWidth, height: galleyTextContainer.size.height)
        }
        if galleyTextContainer.size.width >= 120 {
            documentState.tableContainerWidth = galleyTextContainer.size.width
        }
        backgroundColor = theme.canvasColor
        drawsBackground = true
        insertionPointColor = theme.insertionPointColor
        applySelectionColor()
        typingAttributes = theme.defaultTypingAttributes()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let resolvedName = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        guard resolvedName != lastAppliedEffectiveAppearanceName else {
            return
        }
        lastAppliedEffectiveAppearanceName = resolvedName
        onEffectiveAppearanceDidChange?()
    }

    var showsSelectionAsMatch = false {
        didSet {
            if showsSelectionAsMatch != oldValue {
                applySelectionColor()
            }
        }
    }

    func applySelectionColor() {
        let theme = GalleyEditorTheme.theme(for: documentState.chromeMode)
        // Without a color nothing is drawn. AppKit turns a clear one gray while the text is not focused.
        selectedTextAttributes = showsSelectionAsMatch ? [:] : [.backgroundColor: theme.selectionBackgroundColor]
        updateTableSelection()
    }

    /// AppKit paints the selection where TextKit thinks the text is. Finished table rows draw their own.
    private func updateTableSelection() {
        guard let layoutDelegate = galleyTextLayoutManager.delegate as? GalleyLayoutManagerDelegate else {
            return
        }
        let range = selectedRange()
        let color = isFocused && window?.isKeyWindow == true
            ? GalleyEditorTheme.theme(for: documentState.chromeMode).selectionBackgroundColor
            : NSColor.unemphasizedSelectedTextBackgroundColor
        let new = range.length == 0 || showsSelectionAsMatch
            ? nil
            : TableSelection(range: range.lowerBound..<range.upperBound, color: color)
        let old = layoutDelegate.tableSelection
        guard new != old else {
            return
        }
        layoutDelegate.tableSelection = new
        for range in [old?.range, new?.range].compactMap({ $0 }) {
            redrawFinishedRows(in: range)
        }
    }

    /// Only what is on the page, because all of a long table can be selected.
    private func redrawFinishedRows(in changed: Range<Int>) {
        guard !documentState.currentPlan.pipeTables.isEmpty,
              let page = galleyTextLayoutManager.textViewportLayoutController.viewportRange,
              let start = galleyContentStorage.location(galleyContentStorage.documentRange.location, offsetBy: changed.lowerBound),
              let end = galleyContentStorage.location(galleyContentStorage.documentRange.location, offsetBy: changed.upperBound),
              start.compare(page.endLocation) != .orderedDescending, end.compare(page.location) != .orderedAscending
        else {
            return
        }
        var frames: [CGRect] = []
        let first = start.compare(page.location) == .orderedAscending ? page.location : start
        galleyTextLayoutManager.enumerateTextLayoutFragments(from: first, options: []) { fragment in
            let isInRange = fragment.rangeInElement.location.compare(end) != .orderedDescending
                && fragment.rangeInElement.location.compare(page.endLocation) == .orderedAscending
            if isInRange, (fragment as? GalleyLayoutFragment)?.isRenderedTableRow == true {
                frames.append(fragment.layoutFragmentFrame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y))
            }
            return isInRange
        }
        redrawText { view in
            guard view.subviews.isEmpty else {
                return false
            }
            let frame = convert(view.bounds, from: view)
            return frames.contains { $0.minY < frame.maxY - 0.5 && frame.minY < $0.maxY - 0.5 }
        }
    }

    public override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let previous = selectedRanges
        super.setSelectedRanges(rangesForMenu ?? ranges, affinity: affinity, stillSelecting: stillSelecting)
        if selectedRanges != previous {
            endTypingStep()
        }
        selectionNavigation.forgetColumn()
        updateTableSelection()
    }

    public override func becomeFirstResponder() -> Bool {
        isFocused = super.becomeFirstResponder()
        updateTableSelection()
        return isFocused
    }

    public override func resignFirstResponder() -> Bool {
        removePrediction()
        isFocused = !super.resignFirstResponder()
        updateTableSelection()
        return !isFocused
    }

    /// Each paragraph draws into a view of its own, which only redraws when it is told to.
    func redrawVisibleText() {
        redrawText { _ in true }
        setNeedsDisplay(visibleRect)
    }

    private func redrawText(where isIncluded: (NSView) -> Bool) {
        func markNeedsDisplay(_ view: NSView) {
            for subview in view.subviews {
                if isIncluded(subview) {
                    subview.needsDisplay = true
                }
                markNeedsDisplay(subview)
            }
        }
        markNeedsDisplay(self)
    }

    public func clearSelectionAnchor() {
        selectionAnchor = nil
    }

    public func hasEmptyRenderingAttributes() -> Bool {
        let docRange = galleyContentStorage.documentRange
        let viewportUTF16 = documentState.currentPlan.viewportUTF16Range
        let startLocation = galleyContentStorage.location(
            docRange.location,
            offsetBy: viewportUTF16.lowerBound.rawValue
        ) ?? docRange.location
        let endLocation = galleyContentStorage.location(
            docRange.location,
            offsetBy: viewportUTF16.upperBound.rawValue
        ) ?? docRange.endLocation

        var foundNonEmpty = false
        galleyTextLayoutManager.enumerateRenderingAttributes(
            from: startLocation,
            reverse: false
        ) { _, attributes, textRange in
            if textRange.location.compare(endLocation) == .orderedDescending {
                return false
            }
            if !attributes.isEmpty {
                foundNonEmpty = true
                return false
            }
            return true
        }
        return !foundNonEmpty
    }

    private static let textEditedRenderingAttributeKey = NSAttributedString.Key("NSTextEdited")

    // MARK: - Undo steps while typing

    /// AppKit's name for the attribute on an inline prediction. It arrives as marked text, like a composition.
    private static let predictionAttributeKey = NSAttributedString.Key("NSTextCompletion")
    private static let returnCommands: Set<Selector> = [
        #selector(insertNewline(_:)),
        #selector(insertNewlineIgnoringFieldEditor(_:)),
        #selector(insertLineBreak(_:)),
        #selector(insertParagraphSeparator(_:))
    ]

    var typingClock: () -> ContinuousClock.Instant = { .now }
    private var typingUndo = TypingUndoCoalescer()
    private var isTyping = false
    /// The letters of the prediction that is marked text now.
    private var prediction: String?
    /// What a prediction is about to change as it comes or goes.
    private var predictionChange: (editedRange: NSRange, delta: Int)?

    private var showsPrediction: Bool {
        predictionRange != nil
    }

    /// Where the prediction on screen is. What stands there is left out of a save, so any other letters are text.
    var predictionRange: NSRange? {
        guard let prediction, hasMarkedText() else {
            return nil
        }
        let range = markedRange()
        let text = galleyTextStorage.string as NSString
        guard NSMaxRange(range) <= text.length, text.substring(with: range) == prediction else {
            return nil
        }
        return range
    }

    /// Whether an input method holds text that isn't finished. A prediction isn't the user's text at all.
    var isComposing: Bool {
        hasMarkedText() && !showsPrediction
    }

    /// Every way to type goes through here, so any other change of the text or the caret ends the step.
    /// `edit` is `nil` when the user typed nothing.
    private func type(_ edit: TypingUndoCoalescer.Edit?, _ change: () -> Void) {
        guard !isTyping else {
            change()
            return
        }
        isTyping = true
        defer { isTyping = false }
        if let edit {
            clearPrediction()
            if typingUndo.startsNewStep(edit, at: typingClock()) {
                breakUndoCoalescing()
            }
        }
        change()
    }

    func endTypingStep() {
        if !isTyping {
            typingUndo.endStep()
        }
    }

    /// The one way to take a prediction off the page, for everything but typing. Whoever replaces the text calls it before
    /// they look at it. Whoever only reads the text takes `textToKeep` of the controller.
    func removePrediction() {
        if showsPrediction {
            clearPrediction()
            inputContext?.discardMarkedText()
        }
    }

    /// Before other text comes on the page. The letters stay until then, but they are marked no more.
    func forgetPrediction() {
        if showsPrediction {
            prediction = nil
            withoutUndoStep { super.unmarkText() }
            inputContext?.discardMarkedText()
        }
    }

    private func clearPrediction() {
        guard let range = predictionRange else {
            return
        }
        prediction = nil
        changePrediction(at: range.location, by: -range.length) {
            super.setMarkedText("", selectedRange: NSRange(), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    /// Nobody typed a prediction, so it comes and goes without an undo step. Undo would bring it back as text.
    private func changePrediction(at location: Int, by length: Int, _ change: () -> Void) {
        predictionChange = (NSRange(location: location, length: max(0, length)), length)
        withoutUndoStep(change)
        predictionChange = nil
    }

    /// Whether this change of the text is the one that a prediction is making. Only then does a saved file stay saved, so
    /// the answer is yes at most once, and only for exactly that change. Everything else counts as typed.
    func isChangeOfPrediction(in editedRange: NSRange, changeInLength delta: Int) -> Bool {
        defer { predictionChange = nil }
        return predictionChange.map { $0 == (editedRange, delta) } ?? false
    }

    private func withoutUndoStep(_ change: () -> Void) {
        let wasTyping = isTyping
        isTyping = true
        undoManager?.disableUndoRegistration()
        defer {
            undoManager?.enableUndoRegistration()
            isTyping = wasTyping
        }
        change()
    }

    /// Where `range` is once the prediction on screen is gone.
    private func withoutPrediction(_ range: NSRange) -> NSRange {
        guard showsPrediction, range.location != NSNotFound else {
            return range
        }
        let prediction = markedRange()
        func place(_ offset: Int) -> Int {
            offset <= prediction.location ? offset : max(prediction.location, offset - prediction.length)
        }
        let start = place(range.location)
        return NSRange(location: start, length: place(NSMaxRange(range)) - start)
    }

    private func textBefore(_ offset: Int) -> String {
        let end = min(offset, galleyTextStorage.length)
        let start = max(0, end - 2)
        return (galleyTextStorage.string as NSString).substring(with: NSRange(location: start, length: end - start))
    }

    private func edit(inserting string: Any, replacing replacementRange: NSRange) -> TypingUndoCoalescer.Edit {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        var range = replacementRange
        if range.location == NSNotFound {
            range = showsPrediction ? NSRange(location: markedRange().location, length: 0) : selectedRange()
        }
        if isComposing {
            return .composition
        }
        if text.isEmpty {
            return .deletion
        }
        return range.length > 0 ? .replacement : .insertion(text, after: textBefore(range.location))
    }

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        var string = string
        if isYanking, documentState.metadata.hasDamagedBytes,
           let text = (string as? NSAttributedString)?.string ?? string as? String
        {
            string = KilledText.forDamagedFile(text)
        }
        let range = withoutPrediction(replacementRange)
        type(edit(inserting: string, replacing: range)) {
            super.insertText(string, replacementRange: range)
        }
        clearTransientEditedRenderingAttribute()
    }

    public override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = string as? NSAttributedString ?? NSAttributedString(string: string as? String ?? "")
        let range = withoutPrediction(replacementRange)
        let isPrediction = text.length > 0 && !isComposing
            && text.attribute(Self.predictionAttributeKey, at: 0, effectiveRange: nil) != nil
            && (range.location == NSNotFound ? self.selectedRange().length : range.length) == 0
        if showsPrediction, text.length == 0 {
            clearPrediction()
            return
        }
        guard !isPrediction else {
            clearPrediction()
            let start = range.location == NSNotFound ? self.selectedRange().location : range.location
            changePrediction(at: start, by: text.length) {
                super.setMarkedText(string, selectedRange: selectedRange, replacementRange: range)
            }
            prediction = text.string
            return
        }
        let edit: TypingUndoCoalescer.Edit?
        if isComposing {
            edit = .composition
        } else if text.length == 0 {
            edit = nil
        } else {
            let start = range.location == NSNotFound ? self.selectedRange().location : range.location
            edit = .compositionStart(after: textBefore(start))
        }
        type(edit) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: range)
        }
        prediction = nil
    }

    public override func unmarkText() {
        if showsPrediction {
            // Now it counts as typed.
            let prediction = (galleyTextStorage.string as NSString).substring(with: markedRange())
            insertText(prediction, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        type(isComposing ? .composition : nil) {
            super.unmarkText()
        }
        clearTransientEditedRenderingAttribute()
    }

    public override func doCommand(by selector: Selector) {
        let name = NSStringFromSelector(selector)
        if Self.returnCommands.contains(selector) {
            type(isComposing ? .composition : .lineBreak) { super.doCommand(by: selector) }
        } else if name.hasPrefix("delete") {
            // Ctrl+Y doesn't bring back what the others delete, such as a word.
            let isCut = name.hasPrefix("deleteTo")
            let isDamaged = documentState.metadata.hasDamagedBytes
            if isCut {
                KilledText.willCut(inDamagedFile: isDamaged)
            }
            clearPrediction()
            let length = galleyTextStorage.length
            type(isComposing ? .composition : .deletion) { super.doCommand(by: selector) }
            if isCut, galleyTextStorage.length < length {
                KilledText.hasCut(inDamagedFile: isDamaged)
            }
        } else if name.hasPrefix("yank") {
            if !documentState.metadata.hasDamagedBytes {
                KilledText.willLeaveDamagedFile()
            }
            isYanking = true
            defer { isYanking = false }
            // Ctrl+Y is a paste, but AppKit types the text.
            endTypingStep()
            super.doCommand(by: selector)
            endTypingStep()
        } else {
            super.doCommand(by: selector)
        }
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else {
            return false
        }
        // Cmd was held for a shortcut, not for the link that happens to be under the pointer.
        linkTip.close()
        return super.performKeyEquivalent(with: event)
    }

    public override func copy(_ sender: Any?) {
        copyMarkdown(sender)
    }

    public override func cut(_ sender: Any?) {
        guard !hasMarkedText() else {
            return
        }
        super.cut(sender)
    }

    public override func paste(_ sender: Any?) {
        pasteText(asIs: false, actionName: "Paste")
    }

    /// AppKit takes every point of a finished table row for the end of its line, behind the last cell.
    public override func characterIndexForInsertion(at point: NSPoint) -> Int {
        selectionNavigation.caretInFinishedRow(at: containerPoint(for: point)) ?? super.characterIndexForInsertion(at: point)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard !hasMarkedText() else {
            return false
        }
        isDropping = true
        defer { isDropping = false }
        return super.performDragOperation(sender)
    }

    /// Services come through here as well, and their text already has the prefixes it needs.
    public override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if isDropping, dropText(from: pboard) {
            return true
        }
        guard let text = pboard.string(forType: .string), let insertable = insertableText(from: pboard), insertable != text else {
            return super.readSelection(from: pboard, type: type)
        }
        let clean = NSPasteboard.withUniqueName()
        defer { clean.releaseGlobally() }
        GalleyPasteboardWriter.writeMarkdown(insertable, to: clean)
        return super.readSelection(from: clean, type: .string)
    }

    /// For Cut, text that is dragged out, and Services.
    public override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard super.writeSelection(to: pboard, type: type) else {
            return false
        }
        if documentState.metadata.hasDamagedBytes, let text = pboard.string(forType: type) {
            pboard.setString(DamagedByte.replaced(in: text), forType: type)
        }
        return true
    }

    @objc public func saveDocument(_ sender: Any?) {
        guard !hasMarkedText() else {
            return
        }
        if let coordinator = window?.delegate as? any GalleyInputContextProviding {
            guard coordinator.validateCommand(.saveDocument) else {
                return
            }
        } else if let focusContextProvider {
            let focus = focusContextProvider()
            guard focus == .editor || focus == .outline else {
                return
            }
        }
        (enclosingScrollView as? GalleyEditorScrollView)?.saveDocument(sender)
    }

    @objc public func followLink(_ sender: Any?) {
        guard !hasMarkedText(), let link = linkAtCaret else {
            return
        }
        onFollowLink?(link)
    }

    @objc public func copyMarkdown(_ sender: Any?) {
        _ = performCopyMarkdown()
    }

    @objc public func copyRenderedRichText(_ sender: Any?) {
        _ = performCopyRenderedRichText()
    }

    @objc public func copyPathAndHeadingReference(_ sender: Any?) {
        _ = performCopyPathAndHeadingReference()
    }

    @discardableResult
    public func performCopyMarkdown() -> ClipboardWriteResult {
        guard !hasMarkedText() else {
            return .blockedByMarkedText
        }
        guard isEditorClipboardActive() else {
            return .unavailable
        }
        let range = selectedRange()
        guard range.length > 0 else {
            return .emptySelection
        }
        guard let utf16Range = UTF16Range(nsRange: range),
              let markdown = ClipboardFormatter.formatMarkdown(
                  in: documentState.engine,
                  utf16Range: utf16Range,
                  hasDamagedBytes: documentState.metadata.hasDamagedBytes
              )
        else {
            return .unavailable
        }
        guard GalleyPasteboardWriter.writeMarkdown(markdown, to: pasteboard) else {
            return .unavailable
        }
        return .wroteMarkdown(markdown)
    }

    @discardableResult
    public func performCopyRenderedRichText() -> ClipboardWriteResult {
        guard !hasMarkedText() else {
            return .blockedByMarkedText
        }
        guard isEditorClipboardActive() else {
            return .unavailable
        }
        let range = selectedRange()
        guard range.length > 0 else {
            return .emptySelection
        }
        guard let utf16Range = UTF16Range(nsRange: range),
              let payload = ClipboardFormatter.formatRenderedRichText(
                  in: documentState.engine,
                  utf16Range: utf16Range,
                  hasDamagedBytes: documentState.metadata.hasDamagedBytes
              )
        else {
            return .unavailable
        }
        guard GalleyPasteboardWriter.writeRenderedRichText(payload, to: pasteboard) else {
            return .unavailable
        }
        return .wroteRichText(payload)
    }

    @discardableResult
    public func performCopyPathAndHeadingReference() -> ClipboardWriteResult {
        guard !hasMarkedText() else {
            return .blockedByMarkedText
        }
        let context = resolvedClipboardContext()
        guard isEditorClipboardActive(context: context) else {
            return .unavailable
        }
        let caret = selectedRange().location
        let clampedCaret = min(max(0, caret), documentState.engine.bridge.utf16CodeUnitCount)
        guard let caretOffset = UTF16CodeUnitOffset(exact: clampedCaret),
              let reference = ClipboardFormatter.formatPathAndHeadingReference(
                  location: context.resolveLocation(),
                  caretUTF16Offset: caretOffset,
                  in: documentState.engine
              )
        else {
            return .unavailable
        }
        guard GalleyPasteboardWriter.writePathAndHeadingReference(reference, to: pasteboard) else {
            return .unavailable
        }
        return .wrotePathReference(reference)
    }

    public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let action = item.action else {
            return super.validateUserInterfaceItem(item)
        }
        switch action {
        case #selector(copyMarkdown(_:)),
             #selector(copyRenderedRichText(_:)),
             #selector(NSText.copy(_:)):
            return isEditorClipboardActive() && !hasMarkedText() && selectedRange().length > 0
        case #selector(copyPathAndHeadingReference(_:)):
            return isEditorClipboardActive() && !hasMarkedText()
        case #selector(followLink(_:)):
            return isEditorClipboardActive() && !hasMarkedText() && linkAtCaret != nil
        case #selector(pasteAsIs(_:)),
             #selector(toggleBold(_:)),
             #selector(toggleItalic(_:)),
             #selector(toggleStrikethrough(_:)),
             #selector(toggleInlineCode(_:)),
             #selector(insertLink(_:)),
             #selector(toggleTaskCheckbox(_:)):
            return canFormat
        case #selector(NSText.cut(_:)),
             #selector(NSText.paste(_:)):
            if hasMarkedText() {
                return false
            }
            return super.validateUserInterfaceItem(item)
        case #selector(saveDocument(_:)):
            if let coordinator = window?.delegate as? any GalleyInputContextProviding {
                return coordinator.validateCommand(.saveDocument)
            }
            if let focusContextProvider {
                let focus = focusContextProvider()
                guard focus == .editor || focus == .outline else {
                    return false
                }
            }
            return (enclosingScrollView as? GalleyEditorScrollView)?.validateUserInterfaceItem(item) ?? false
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    func isEditorClipboardActive(context: ClipboardDocumentContext? = nil) -> Bool {
        guard resolvedFocusContext() == .editor else {
            return false
        }
        let resolvedContext = context ?? resolvedClipboardContext()
        guard resolvedContext.hasActiveDocument else {
            return false
        }
        let hasExplicitOverride = focusContextProvider != nil
            || (window?.delegate as? any GalleyInputContextProviding)?.hasExplicitFocusContextOverride() == true
        if !hasExplicitOverride,
           let keyWindow = NSApplication.shared.keyWindow,
           let ownWindow = window,
           keyWindow !== ownWindow
        {
            return false
        }
        return true
    }

    private func resolvedFocusContext() -> FocusContext {
        if let focusContextProvider {
            return focusContextProvider()
        }
        if let provider = window?.delegate as? any GalleyInputContextProviding {
            return provider.currentFocusContext()
        }
        return .editor
    }

    private func resolvedClipboardContext() -> ClipboardDocumentContext {
        if let provided = clipboardContextProvider?() {
            return provided
        }
        if let provider = window?.delegate as? any GalleyInputContextProviding {
            return provider.currentClipboardDocumentContext()
        }
        if let mainWC = window?.windowController as? MainWindowController {
            let hasActive = mainWC.activeFileURL != nil || mainWC.activeWorkspace?.kind == .scratch
            return ClipboardDocumentContext(
                fileURL: mainWC.activeFileURL,
                worktreeRootURL: mainWC.workspaceRootURL,
                fallbackTitle: mainWC.fallbackDocumentTitle,
                hasActiveDocument: hasActive
            )
        }
        if let editorController = delegate as? GalleyEditorController {
            let fileURL = editorController.currentFileURL
            return ClipboardDocumentContext(
                fileURL: fileURL,
                worktreeRootURL: nil,
                fallbackTitle: fileURL?.lastPathComponent ?? "Untitled",
                hasActiveDocument: fileURL != nil || galleyTextStorage.length > 0
            )
        }
        return ClipboardDocumentContext(
            fileURL: nil,
            worktreeRootURL: nil,
            fallbackTitle: "Untitled",
            hasActiveDocument: true
        )
    }

    public override func didChangeText() {
        super.didChangeText()
        linkTip.close()
        selectionNavigation.forgetColumn()
        onDidChangeText?()
        clearTransientEditedRenderingAttribute()
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        onDidDrawFrame?()
    }

    /// Documents up to this size stay laid out in full. TextKit then never has to guess where a paragraph stands,
    /// and its search for one cannot run forever. From about 2,040 lines on, TextKit throws away the layout of lines
    /// off screen by itself, and laying them out again would take longer with every line.
    nonisolated static let fullLayoutLimit = (characters: 100_000, lines: 2_000)

    var staysLaidOut: Bool {
        galleyTextStorage.length <= Self.fullLayoutLimit.characters
            && documentState.engine.bridge.lineCount <= Self.fullLayoutLimit.lines
    }

    func layOutShortDocument() {
        guard staysLaidOut, !inLiveResize else {
            return
        }
        let hasChanged = galleyTextLayoutManager.hasChanged
        galleyTextLayoutManager.layOutEverything()
        if hasChanged {
            endWithTheText()
        }
    }

    /// When the text gets shorter, for example in a wider window, the page can stand below its new end. TextKit would
    /// then move the last lines down to the page and leave a hole above them.
    private func endWithTheText() {
        guard let scrollView = enclosingScrollView else {
            return
        }
        let height = max(heightOfText, scrollView.contentSize.height)
        if visibleRect.maxY > height {
            setFrameSize(NSSize(width: frame.width, height: height))
        }
    }

    /// AppKit rounds up too, but only to a pixel.
    private var heightOfText: CGFloat {
        (galleyTextLayoutManager.usageBoundsForTextContainer.maxY + textContainerInset.height * 2).rounded(.up)
    }

    public override func layout() {
        layOutPage()
        onDidLayOut?()
    }

    /// Also for a page that moves at the end of a pass. AppKit would leave it as it is.
    func layOutPage() {
        layOutShortDocument()
        keepingPage { super.layout() }
        if !staysLaidOut {
            if isBlank || startsTooLow {
                fillPage()
            }
            rememberFirstLine()
        }
        galleyTextLayoutManager.rememberPage()
        galleyTextLayoutManager.lastEdit = nil
    }

    /// Whatever the change does to the heights above the page, the first line on the page stays where it is.
    func keepingPage(during change: () -> Void) {
        let line = staysLaidOut ? nil : firstLineOnPage()
        let wasPastAnEnd = isPastAnEnd
        change()
        if let line {
            keepOnPage(line, mayStayPastAnEnd: wasPastAnEnd)
        } else if !staysLaidOut, !wasPastAnEnd, isPastAnEnd, let line = firstLineOnPage() {
            // After a long step no line is on both pages, and TextKit can move the page to where nothing is above line 1.
            keepOnPage(line)
        }
    }

    /// While the page bounces, or after the text got a new height.
    private var isPastAnEnd: Bool {
        guard let clipView = enclosingScrollView?.contentView else {
            return false
        }
        return abs(clipView.constrainBoundsRect(clipView.bounds).minY - clipView.bounds.minY) > 0.01
    }

    /// The first line on the page, and where it stood, after the last layout pass.
    private var lastFirstLine: (start: any NSTextLocation, frame: Range<CGFloat>)?

    private func rememberFirstLine() {
        lastFirstLine = nil
        if let line = firstLineOnPage(), let fragment = galleyTextLayoutManager.textLayoutFragment(for: line.range.location) {
            let top = fragment.layoutFragmentFrame.minY
            lastFirstLine = (line.range.location, top..<max(top, fragment.layoutFragmentFrame.maxY))
        }
    }

    private var isBlank: Bool {
        guard let viewport = galleyTextLayoutManager.textViewportLayoutController.viewportRange else {
            return true
        }
        // At the end of the text a bar can cover the last lines, and the page is right with nothing on it.
        let isAtEnd = viewport.endLocation.compare(galleyTextLayoutManager.documentRange.endLocation) != .orderedAscending
        let page = (pageTop - (isAtEnd ? enclosingScrollView?.contentView.frame.minY ?? 0 : 0))..<page.upperBound
        var isBlank = true
        galleyTextLayoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            isBlank = fragment.state != .layoutAvailable || frame.maxY <= page.lowerBound || frame.minY >= page.upperBound
            return isBlank && fragment.rangeInElement.endLocation.compare(viewport.endLocation) == .orderedAscending
        }
        return isBlank
    }

    /// macOS 15 sometimes starts the page with a line in the middle of it, and leaves the lines above without layout.
    private var startsTooLow: Bool {
        guard let viewport = galleyTextLayoutManager.textViewportLayoutController.viewportRange, !viewport.isEmpty,
              viewport.location.compare(galleyTextLayoutManager.documentRange.location) == .orderedDescending,
              let line = galleyTextLayoutManager.textLayoutFragment(for: viewport.location)
        else {
            return false
        }
        return line.layoutFragmentFrame.minY > pageTop + 1
    }

    /// After a jump the guesses can put the lines for this page somewhere else, or no line at all where the page is.
    /// The page then goes to those lines, or to the line as far through the text as the page is through its height.
    private func fillPage() {
        let layoutManager = galleyTextLayoutManager
        let part = min(max(0, pageTop / max(1, frame.height)), 1)
        guard let place = layoutManager.textViewportLayoutController.viewportRange?.location
            ?? layoutManager.location(layoutManager.documentRange.location, offsetBy: Int(part * CGFloat(galleyTextStorage.length)))
        else {
            return
        }
        layoutManager.ensureLayout(for: NSTextRange(location: place))
        if let line = layoutManager.textLayoutFragment(for: place) {
            keepOnPage((line.rangeInElement, 0))
        }
    }

    private var pageTop: CGFloat {
        visibleRect.minY - textContainerOrigin.y
    }

    private var page: Range<CGFloat> {
        pageTop..<(pageTop + max(1, visibleRect.height))
    }

    /// The first line that was on the page before and still is, and how far below the top of the page it starts.
    private func firstLineOnPage() -> (range: NSTextRange, y: CGFloat)? {
        guard let viewport = galleyTextLayoutManager.textViewportLayoutController.viewportRange else {
            return nil
        }
        let page = page
        var first: NSTextLayoutFragment?
        galleyTextLayoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            if fragment.state == .layoutAvailable, fragment.layoutFragmentFrame.maxY <= page.lowerBound {
                return fragment.rangeInElement.endLocation.compare(viewport.endLocation) == .orderedAscending
            }
            first = fragment
            return false
        }
        if viewport.isEmpty {
            // Right after a key it is only a place on the page, and the lines above it have to stay too.
            galleyTextLayoutManager.enumerateTextLayoutFragments(from: viewport.location, options: [.reverse]) { fragment in
                guard fragment.state == .layoutAvailable, fragment.layoutFragmentFrame.maxY > page.lowerBound else {
                    return false
                }
                first = fragment
                return true
            }
        }
        if let first, first.state == .layoutAvailable {
            let top = first.layoutFragmentFrame.minY
            return top < page.upperBound ? (first.rangeInElement, top - page.lowerBound) : nil
        }
        // The line was just edited, or it is the only one below the place that TextKit reports. It still starts where it
        // did, and it has to grow downwards.
        guard let last = lastFirstLine, last.frame.overlaps(page),
              let line = galleyTextLayoutManager.textLayoutFragment(for: last.start),
              line.rangeInElement.location.compare(last.start) == .orderedSame
        else {
            return nil
        }
        return (line.rangeInElement, last.frame.lowerBound - page.lowerBound)
    }

    /// TextKit guesses the height of lines it has not laid out. When lines above the page turn out taller or shorter,
    /// the text would jump under the reader, so the page moves along with it.
    private func keepOnPage(_ line: (range: NSTextRange, y: CGFloat), mayStayPastAnEnd: Bool = false) {
        guard let scrollView = enclosingScrollView else {
            return
        }
        let clipView = scrollView.contentView
        // Every move shows a few more lines with wrong guesses. Four passes were the most seen.
        for _ in 0..<10 {
            galleyTextLayoutManager.ensureLayout(for: line.range)
            guard let fragment = galleyTextLayoutManager.textLayoutFragment(for: line.range.location),
                  fragment.state == .layoutAvailable
            else {
                return
            }
            let shift = fragment.layoutFragmentFrame.minY - pageTop - line.y
            var page = clipView.constrainBoundsRect(clipView.bounds.offsetBy(dx: 0, dy: shift))
            page = clipView.backingAlignedRect(page, options: .alignAllEdgesNearest)
            if shift > 0.01, page.minY - clipView.bounds.minY <= 0.01 {
                // The line may stand below the old end of the document. A layout pass finds the new one.
                let height = frame.height
                super.layout()
                if frame.height > height {
                    continue
                }
            }
            // Without a shift the page stays as it is, also while it bounces past an end. But AppKit can put it there too,
            // when the text above turns out shorter.
            let hasToMove = abs(shift) > 0.01 || !mayStayPastAnEnd && isPastAnEnd
            guard hasToMove, abs(page.minY - clipView.bounds.minY) > 0.01 else {
                // macOS 15 sometimes builds the page from other lines, as if two lines stood in one place. And the
                // guesses can put the first line so low that no line stands at the top of the page.
                let viewport = galleyTextLayoutManager.textViewportLayoutController.viewportRange
                    ?? NSTextRange(location: galleyTextLayoutManager.documentRange.location)
                guard !viewport.contains(line.range.location) else {
                    return
                }
                let wrong = viewport.union(line.range)
                galleyTextLayoutManager.invalidateLayout(for: wrong)
                galleyTextLayoutManager.ensureLayout(for: wrong)
                super.layout()
                continue
            }
            clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: page.minY))
            scrollView.reflectScrolledClipView(clipView)
            super.layout()
        }
    }

    public override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        galleyTextLayoutManager.isInLiveResize = true
    }

    /// AppKit scrolls here, to a line of its own choice. The text far from the screen gets the new width only now.
    public override func viewDidEndLiveResize() {
        func end() {
            holdingViewportRange { super.viewDidEndLiveResize() }
            galleyTextLayoutManager.isInLiveResize = false
        }
        guard let keepTextInPlace else {
            return end()
        }
        keepTextInPlace(end)
    }

    /// While it takes a new size, NSTextView uses the range of the lines on the page without holding on to it. A layout
    /// pass in between puts another range in its place, and AppKit then used freed memory.
    private func holdingViewportRange(during resize: () -> Void) {
        withExtendedLifetime(galleyTextLayoutManager.textViewportLayoutController.viewportRange, resize)
    }

    private(set) var roomBelowText: CGFloat = 0

    /// What AppKit asked for last.
    internal var heightWithoutRoom: CGFloat {
        frame.height - roomBelowText
    }

    /// Not while AppKit scrolls. For a mouse wheel macOS 15 scrolls twice, and the second time to a share of the height.
    /// With another height that is another place.
    internal func setRoomBelowText(_ room: CGFloat) {
        let text = heightWithoutRoom
        if room != roomBelowText {
            roomBelowText = room
            holdingViewportRange { super.setFrameSize(NSSize(width: frame.width, height: text + room)) }
        }
    }

    /// AppKit asks for the height of the text. The room below it has to change in the same step. In a second one, the page
    /// would be too short in between, and that scrolls it.
    public override func setFrameSize(_ newSize: NSSize) {
        // With another width or a new layer, AppKit passes on the height that the view has.
        let height = newSize.height == frame.height ? heightWithoutRoom : newSize.height
        roomBelowText = roomForText?(height) ?? roomBelowText
        holdingViewportRange { super.setFrameSize(NSSize(width: newSize.width, height: height + roomBelowText)) }
        let currentWidth = galleyTextContainer.size.width
        guard currentWidth >= 120 else {
            return
        }
        documentState.tableContainerWidth = currentWidth
        if abs(currentWidth - lastNotifiedContainerWidth) >= 1.0 {
            lastNotifiedContainerWidth = currentWidth
            galleyTextLayoutManager.hasChanged = true
            onContainerWidthDidChange?(currentWidth)
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if pointerTrackingArea == nil {
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
            addTrackingArea(area)
            pointerTrackingArea = area
        }
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointerMoved(event)
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerMoved(event)
    }

    public override func cursorUpdate(with event: NSEvent) {
        super.cursorUpdate(with: event)
        pointerMoved(event)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerLocationInWindow = nil
        updateLinkCursor(modifiers: event.modifierFlags)
    }

    public override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        updateLinkCursor(modifiers: event.modifierFlags)
    }

    private func pointerMoved(_ event: NSEvent) {
        pointerLocationInWindow = event.locationInWindow
        updateLinkCursor(modifiers: event.modifierFlags)
    }

    private func updateLinkCursor(modifiers: NSEvent.ModifierFlags) {
        if let window, window.isKeyWindow,
           let pointerLocationInWindow,
           case .link(let link) = pointerTarget(atWindowPoint: pointerLocationInWindow, modifiers: modifiers)
        {
            showsLinkCursor = true
            NSCursor.pointingHand.set()
            linkTip.pointerIsOver(link, at: pointerLocationInWindow, in: window) { [weak self] in
                self?.addressOfLink?(link.target)
            }
        } else {
            linkTip.pointerLeft()
            if showsLinkCursor {
                showsLinkCursor = false
                NSCursor.iBeam.set()
            }
        }
    }

    /// The text moved away under the pointer. The next move of the pointer tells what is there now.
    func pageDidScroll() {
        linkTip.pointerLeft()
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        linkTip.pointerLeft()
    }

    public override func mouseUp(with event: NSEvent) {
        guard let pressed = pressedTarget else {
            super.mouseUp(with: event)
            return
        }
        pressedTarget = nil
        let point = convert(event.locationInWindow, from: nil)
        switch pressed {
        case .link(let link) where self.link(atViewPoint: point) == link:
            onFollowLink?(link)
        case .taskCheckbox(let checkbox) where taskCheckbox(atViewPoint: point) == checkbox:
            onToggleTaskCheckbox?(checkbox)
        default:
            break
        }
    }

    public override func mouseDown(with event: NSEvent) {
        linkTip.close()
        selectionAnchor = nil
        pressedTarget = pointerTarget(atWindowPoint: event.locationInWindow, modifiers: event.modifierFlags)
        if pressedTarget != nil {
            window?.makeFirstResponder(self)
            return
        }
        let point = containerPoint(for: convert(event.locationInWindow, from: nil))
        selectionNavigation.press(at: point, clickCount: event.clickCount)
        // The row opens when the button is up. Before that, the caret would stand at the left edge of the row.
        // A clear `insertionPointColor` fades in, so the caret would still flash there.
        let caret = selectionNavigation.isPressOnFinishedRow ? subviews.first { $0 is NSTextInsertionIndicator } : nil
        caret?.alphaValue = 0
        documentState.isSelectingWithMouse = true
        // Follows the pointer and returns when the button is up.
        super.mouseDown(with: event)
        documentState.isSelectingWithMouse = false
        onAtomicSelectionChange?(selectedRange())
        caret?.alphaValue = 1
    }

    /// AppKit selects the line break of a finished row, wherever in the row the menu opens. Cut would then join two rows.
    public override func menu(for event: NSEvent) -> NSMenu? {
        linkTip.close()
        let point = containerPoint(for: convert(event.locationInWindow, from: nil))
        let selected = selectedRanges
        if rangesForMenu == nil,
           let range = selectionNavigation.rangeForMenu(at: point, selected: selected.map(\.rangeValue))
        {
            let pointed = NSValue(range: range)
            let ranges = selected.contains(pointed) ? selected : [pointed]
            setSelectedRanges(ranges, affinity: selectionAffinity, stillSelecting: false)
            rangesForMenu = ranges
        }
        // Before the menu opens, because its commands select too.
        defer { rangesForMenu = nil }
        return super.menu(for: event)
    }

    /// AppKit makes up a right-click for this. In a finished row it is at the left edge, wherever the selection is.
    @available(macOS 15.0, *)
    public override func showContextMenuForSelection(_ sender: Any?) {
        rangesForMenu = selectedRanges
        defer { rangesForMenu = nil }
        super.showContextMenuForSelection(sender)
    }

    /// VoiceOver's command for the menu. AppKit's own answer is also about the left edge of a finished row.
    public override func accessibilityPerformShowMenu() -> Bool {
        guard #available(macOS 15.0, *) else {
            return super.accessibilityPerformShowMenu()
        }
        // Later, because VoiceOver waits for the answer and an open menu does not return.
        perform(#selector(showContextMenuForSelection(_:)), with: nil, afterDelay: 0)
        return true
    }

    public override func moveUp(_ sender: Any?) {
        moveVertically { super.moveUp(sender) }
    }

    public override func moveDown(_ sender: Any?) {
        moveVertically { super.moveDown(sender) }
    }

    public override func moveUpAndModifySelection(_ sender: Any?) {
        moveVertically(extending: true) { super.moveUpAndModifySelection(sender) }
    }

    public override func moveDownAndModifySelection(_ sender: Any?) {
        moveVertically(extending: true) { super.moveDownAndModifySelection(sender) }
    }

    public override func moveToEndOfDocument(_ sender: Any?) {
        let move = { super.moveToEndOfDocument(sender) }
        moveToEnd?(move) ?? move()
    }

    public override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        let move = { super.moveToEndOfDocumentAndModifySelection(sender) }
        moveToEnd?(move) ?? move()
    }

    private func moveVertically(extending: Bool = false, _ move: () -> Void) {
        guard !hasMarkedText() else {
            return move()
        }
        let selection = selectedRange()
        if !extending {
            selectionAnchor = nil
        } else if selection.length == 0 {
            selectionAnchor = selection.location
        } else if selectionAnchor != selection.location, selectionAnchor != NSMaxRange(selection) {
            // AppKit made this selection, and its affinity tells which end stays.
            selectionAnchor = selectionAffinity == .upstream ? NSMaxRange(selection) : selection.location
        }
        selectionNavigation.moveVertically(fixedEnd: selectionAnchor, move)
    }

    public override func scrollPageUp(_ sender: Any?) {
        onScrollByKey?()
        super.scrollPageUp(sender)
    }

    public override func scrollPageDown(_ sender: Any?) {
        onScrollByKey?()
        super.scrollPageDown(sender)
    }

    public override func scrollToBeginningOfDocument(_ sender: Any?) {
        onScrollByKey?()
        super.scrollToBeginningOfDocument(sender)
    }

    public override func scrollToEndOfDocument(_ sender: Any?) {
        onScrollByKey?()
        guard let onScrollToEnd else {
            return super.scrollToEndOfDocument(sender)
        }
        onScrollToEnd()
    }

    public override func moveRight(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.moveRight(sender)
            return
        }
        performAtomicNavigation(direction: .forward, extending: false)
    }

    public override func moveLeft(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.moveLeft(sender)
            return
        }
        performAtomicNavigation(direction: .backward, extending: false)
    }

    public override func moveForward(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.moveForward(sender)
            return
        }
        performAtomicNavigation(direction: .forward, extending: false)
    }

    public override func moveBackward(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.moveBackward(sender)
            return
        }
        performAtomicNavigation(direction: .backward, extending: false)
    }

    public override func moveRightAndModifySelection(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.moveRightAndModifySelection(sender)
            return
        }
        performAtomicNavigation(direction: .forward, extending: true)
    }

    public override func moveLeftAndModifySelection(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.moveLeftAndModifySelection(sender)
            return
        }
        performAtomicNavigation(direction: .backward, extending: true)
    }

    public override func accessibilityValue() -> String? {
        documentState.accessibilityProseProjection().proseText
    }

    public override func accessibilityNumberOfCharacters() -> Int {
        documentState.accessibilityProseProjection().proseUTF16Length
    }

    public override func accessibilityString(for range: NSRange) -> String? {
        let projection = documentState.accessibilityProseProjection()
        guard let clamped = Self.clampedNSRange(range, length: projection.proseUTF16Length) else {
            return ""
        }
        return (projection.proseText as NSString).substring(with: clamped)
    }

    public override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard let substring = accessibilityString(for: range) else {
            return nil
        }
        let theme = GalleyEditorTheme.theme(for: documentState.chromeMode)
        var fontInfo: [NSAccessibility.FontAttributeKey: Any] = [
            .fontName: theme.bodyFont.fontName,
            .fontSize: theme.bodyFont.pointSize
        ]
        if let familyName = theme.bodyFont.familyName {
            fontInfo[.fontFamily] = familyName
        }
        if let visibleName = theme.bodyFont.displayName {
            fontInfo[.visibleName] = visibleName
        }
        return NSAttributedString(
            string: substring,
            attributes: [
                .accessibilityFont: fontInfo,
                .accessibilityForegroundColor: theme.proseColor.resolvedCGColor(for: effectiveAppearance)
            ]
        )
    }

    public override func accessibilitySelectedTextRange() -> NSRange {
        let projection = documentState.accessibilityProseProjection()
        guard let sourceSelection = UTF16Range(nsRange: selectedRange()) else {
            return NSRange(location: 0, length: 0)
        }
        return projection.proseRange(for: sourceSelection).nsRange
    }

    public override func setAccessibilitySelectedTextRange(_ selectedTextRange: NSRange) {
        let projection = documentState.accessibilityProseProjection()
        guard let clamped = Self.clampedNSRange(selectedTextRange, length: projection.proseUTF16Length),
              let proseRange = UTF16Range(nsRange: clamped)
        else {
            return
        }
        let sourceRange = projection.sourceRange(forProseRange: proseRange).nsRange
        selectionAnchor = nil
        if let onAtomicSelectionChange {
            onAtomicSelectionChange(sourceRange)
        } else {
            setSelectedRange(sourceRange)
        }
    }

    public override func accessibilitySelectedText() -> String? {
        let projection = documentState.accessibilityProseProjection()
        guard let sourceSelection = UTF16Range(nsRange: selectedRange()) else {
            return ""
        }
        return projection.proseText(for: sourceSelection)
    }

    public override func accessibilityVisibleCharacterRange() -> NSRange {
        let projection = documentState.accessibilityProseProjection()
        let visibleSourceRange: UTF16Range

        if let viewportRange = galleyTextLayoutManager.textViewportLayoutController.viewportRange {
            let docStart = galleyContentStorage.documentRange.location
            let start = galleyContentStorage.offset(from: docStart, to: viewportRange.location)
            let end = galleyContentStorage.offset(from: docStart, to: viewportRange.endLocation)
            if start != NSNotFound,
               end != NSNotFound,
               start >= 0,
               end >= start,
               let range = UTF16Range(nsRange: NSRange(location: start, length: end - start))
            {
                visibleSourceRange = range
            } else {
                visibleSourceRange = documentState.currentPlan.viewportUTF16Range
            }
        } else {
            visibleSourceRange = documentState.currentPlan.viewportUTF16Range
        }

        return projection.proseRange(for: visibleSourceRange).nsRange
    }

    private func configureEditorDefaults() {
        isEditable = true
        isSelectable = true
        allowsUndo = true
        isRichText = false
        usesFontPanel = false
        usesRuler = false
        importsGraphics = false
        allowsCharacterPickerTouchBarItem = false

        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        smartInsertDeleteEnabled = false
        enabledTextCheckingTypes = 0

        isHorizontallyResizable = false
        isVerticallyResizable = true
        autoresizingMask = [.width]
        minSize = NSSize(width: 0, height: 0)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    private func installObservers() {
        let center = NotificationCenter.default

        let resignKeyToken = center.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateLinkCursor(modifiers: [])
                self?.updateTableSelection()
            }
        }

        let becomeKeyToken = center.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateTableSelection()
            }
        }

        let switchToken = center.addObserver(
            forName: NSTextView.willSwitchToNSLayoutManagerNotification,
            object: self,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.willSwitchToNSLayoutManagerCount += 1
            }
        }

        let unsupportedToken = center.addObserver(
            forName: .unsupportedAttributeAddedNotification,
            object: galleyContentStorage,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.unsupportedAttributeAddedCount += 1
            }
        }

        notificationTokens = [resignKeyToken, becomeKeyToken, switchToken, unsupportedToken]
    }

    private func clearTransientEditedRenderingAttribute() {
        let docRange = galleyContentStorage.documentRange
        let viewportUTF16 = documentState.currentPlan.viewportUTF16Range
        let startLocation = galleyContentStorage.location(
            docRange.location,
            offsetBy: viewportUTF16.lowerBound.rawValue
        ) ?? docRange.location
        let endLocation = galleyContentStorage.location(
            docRange.location,
            offsetBy: viewportUTF16.upperBound.rawValue
        ) ?? docRange.endLocation

        var rangesToClear: [NSTextRange] = []
        galleyTextLayoutManager.enumerateRenderingAttributes(
            from: startLocation,
            reverse: false
        ) { _, attributes, textRange in
            if textRange.location.compare(endLocation) == .orderedDescending {
                return false
            }
            if attributes[Self.textEditedRenderingAttributeKey] != nil {
                rangesToClear.append(textRange)
            }
            return true
        }
        for range in rangesToClear {
            galleyTextLayoutManager.removeRenderingAttribute(
                Self.textEditedRenderingAttributeKey,
                for: range
            )
        }
    }

    private func performAtomicNavigation(direction: CursorStepDirection, extending: Bool) {
        selectionNavigation.forgetColumn()
        let current = selectedRange()
        let activeAnchor: Int?
        if extending {
            if current.length == 0 {
                selectionAnchor = current.location
            } else if selectionAnchor == nil {
                selectionAnchor = direction == .forward ? current.location : NSMaxRange(current)
            }
            activeAnchor = selectionAnchor
        } else {
            selectionAnchor = nil
            activeAnchor = nil
        }

        let destination = atomicNavigator.resolveDestination(
            from: current,
            direction: direction,
            extending: extending,
            granularity: .character,
            in: galleyTextLayoutManager,
            documentState: documentState,
            anchorOffset: activeAnchor
        )

        if let onAtomicSelectionChange {
            onAtomicSelectionChange(destination)
        } else {
            setSelectedRange(destination)
        }
        scrollRangeToVisible(destination)
    }

    private static func clampedNSRange(_ range: NSRange, length: Int) -> NSRange? {
        guard range.location != NSNotFound, length >= 0 else {
            return nil
        }
        let loc = min(max(0, range.location), length)
        let end = min(max(loc, range.location + max(0, range.length)), length)
        return NSRange(location: loc, length: end - loc)
    }
}

/// TextKit looks for the line at a position by guessing heights. After an edit its guesses can contradict the lines it
/// has laid out, and then the search never ends and the app is frozen. In documents of up to 100,000 characters it gets
/// the line instead, or a fresh layout without contradictions.
public final class GalleyTextLayoutManager: NSTextLayoutManager {
    /// The text or the width changed after everything was last laid out.
    var hasChanged = true
    /// Laying out everything for each step of a drag would be slow.
    var isInLiveResize = false
    private var lastPage: (any NSTextLocation)?
    /// Where the text changed after the last layout pass. AppKit goes there from a page far away.
    var lastEdit: Int?

    public override func ensureLayout(for bounds: CGRect) {
        let length = offset(from: documentRange.location, to: documentRange.endLocation)
        guard hasChanged, !isInLiveResize, length <= GalleyTextView.fullLayoutLimit.characters else {
            super.ensureLayout(for: bounds)
            return
        }
        if let line = laidOutLine(at: max(0, bounds.minY)) {
            enumerateTextLayoutFragments(from: line, options: [.ensuresLayout]) { fragment in
                fragment.layoutFragmentFrame.maxY < bounds.maxY
            }
        } else {
            layOutEverything()
            super.ensureLayout(for: bounds)
        }
    }

    /// TextKit forgets its page as soon as it looks for a new one. Call this after a layout pass. In the middle of an
    /// edit macOS 15 raises an exception.
    func rememberPage() {
        lastPage = textViewportLayoutController.viewportRange?.location
    }

    func layOutEverything() {
        ensureLayout(for: documentRange)
        guard hasChanged else {
            return
        }
        hasChanged = false
        if hasGaps {
            invalidateLayout(for: documentRange)
            ensureLayout(for: documentRange)
        }
    }

    /// After an edit TextKit sometimes moves the lines below by far too much, and laying them out again does not bring
    /// them back.
    private var hasGaps: Bool {
        var bottom: CGFloat = 0
        var hasGaps = false
        enumerateTextLayoutFragments(from: documentRange.location, options: []) { fragment in
            hasGaps = abs(fragment.layoutFragmentFrame.minY - bottom) > 1
            bottom = fragment.layoutFragmentFrame.maxY
            return !hasGaps
        }
        return hasGaps
    }

    /// Goes up or down from the last edit or the last page, which also lays out what was just edited there. A line further
    /// off is not worth the walk.
    private func laidOutLine(at y: CGFloat) -> (any NSTextLocation)? {
        lastEdit.flatMap { location(documentRange.location, offsetBy: $0) }.flatMap { laidOutLine(at: y, near: $0) }
            ?? lastPage.flatMap { laidOutLine(at: y, near: $0) }
    }

    private func laidOutLine(at y: CGFloat, near place: any NSTextLocation) -> (any NSTextLocation)? {
        guard place.compare(documentRange.endLocation) == .orderedAscending else {
            return nil
        }
        var line: (any NSTextLocation)?
        for options: NSTextLayoutFragment.EnumerationOptions in [[.ensuresLayout], [.ensuresLayout, .reverse]] where line == nil {
            var linesLeft = 200
            enumerateTextLayoutFragments(from: place, options: options) { fragment in
                let frame = fragment.layoutFragmentFrame
                if frame.minY <= y, y < frame.maxY {
                    line = fragment.rangeInElement.location
                    return false
                }
                linesLeft -= 1
                return linesLeft > 0 && options.contains(.reverse) == (frame.minY > y)
            }
        }
        return line
    }
}
