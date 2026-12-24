import AppKit
import GalleyCore

@MainActor
public final class GalleyTextView: NSTextView {
    public let galleyTextStorage: NSTextStorage
    public let galleyContentStorage: NSTextContentStorage
    public let galleyTextLayoutManager: NSTextLayoutManager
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
    internal var onFollowLink: ((ResolvedLinkTarget) -> Void)?
    internal var onToggleTaskCheckbox: ((TaskCheckboxHitTarget) -> Void)?
    internal var onMarkdownEdit: ((_ plan: MarkdownEditPlan, _ actionName: String) -> Void)?

    internal let documentState: EditorDocumentState
    private let atomicNavigator: GalleyAtomicNavigator
    private var selectionAnchor: Int?
    private var pressedTarget: PointerTarget?
    /// Where the pointer last moved inside this view. `flagsChanged` events don't say where it is.
    private var pointerLocationInWindow: NSPoint?
    private var showsLinkCursor = false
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

        let textLayoutManager = NSTextLayoutManager()
        textLayoutManager.delegate = layoutManagerDelegate

        let initialWidth = max(frameRect.width - GalleyEditorTheme.theme(for: documentState.chromeMode).leftGutterWidth * 2, 120)
        let textContainer = NSTextContainer(
            size: NSSize(width: initialWidth, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        textLayoutManager.textContainer = textContainer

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
    }

    /// Each paragraph draws into a view of its own, which only redraws when it is told to.
    func redrawVisibleText() {
        func markNeedsDisplay(_ view: NSView) {
            for subview in view.subviews {
                subview.needsDisplay = true
                markNeedsDisplay(subview)
            }
        }
        markNeedsDisplay(self)
        setNeedsDisplay(visibleRect)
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

    public override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        clearTransientEditedRenderingAttribute()
    }

    public override func unmarkText() {
        super.unmarkText()
        clearTransientEditedRenderingAttribute()
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else {
            return false
        }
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
        guard !hasMarkedText() else {
            return
        }
        super.paste(sender)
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
        onFollowLink?(link.target)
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
                  utf16Range: utf16Range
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
                  utf16Range: utf16Range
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
        case #selector(toggleBold(_:)),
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
        onDidChangeText?()
        clearTransientEditedRenderingAttribute()
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        onDidDrawFrame?()
    }

    /// Documents up to this length stay laid out in full. TextKit then never has to guess where a paragraph stands,
    /// and its search for one cannot run forever.
    static let fullLayoutLimit = 100_000

    func layOutShortDocument() {
        guard galleyTextStorage.length <= Self.fullLayoutLimit, !inLiveResize else {
            return
        }
        galleyTextLayoutManager.ensureLayout(for: galleyTextLayoutManager.documentRange)
    }

    public override func layout() {
        layOutShortDocument()
        super.layout()
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        needsLayout = true
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let currentWidth = galleyTextContainer.size.width
        guard currentWidth >= 120 else {
            return
        }
        documentState.tableContainerWidth = currentWidth
        if abs(currentWidth - lastNotifiedContainerWidth) >= 1.0 {
            lastNotifiedContainerWidth = currentWidth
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
        if window?.isKeyWindow == true,
           let pointerLocationInWindow,
           case .link = pointerTarget(atWindowPoint: pointerLocationInWindow, modifiers: modifiers)
        {
            showsLinkCursor = true
            NSCursor.pointingHand.set()
        } else if showsLinkCursor {
            showsLinkCursor = false
            NSCursor.iBeam.set()
        }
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
            onFollowLink?(link.target)
        case .taskCheckbox(let checkbox) where taskCheckbox(atViewPoint: point) == checkbox:
            onToggleTaskCheckbox?(checkbox)
        default:
            break
        }
    }

    public override func mouseDown(with event: NSEvent) {
        selectionAnchor = nil
        pressedTarget = pointerTarget(atWindowPoint: event.locationInWindow, modifiers: event.modifierFlags)
        if pressedTarget != nil {
            window?.makeFirstResponder(self)
            return
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.clickCount == 1,
           !modifiers.contains(.shift),
           !modifiers.contains(.command)
        {
            let viewPoint = convert(event.locationInWindow, from: nil)
            let origin = textContainerOrigin
            let containerPoint = CGPoint(x: viewPoint.x - origin.x, y: viewPoint.y - origin.y)
            if let fragment = galleyTextLayoutManager.textLayoutFragment(for: containerPoint) as? GalleyLayoutFragment,
               let hitOffset = fragment.hitTestRenderedTableUTF16Offset(atContainerPoint: containerPoint)
            {
                if window?.firstResponder !== self {
                    window?.makeFirstResponder(self)
                }
                let destination = NSRange(location: hitOffset, length: 0)
                if let onAtomicSelectionChange {
                    onAtomicSelectionChange(destination)
                } else {
                    setSelectedRange(destination)
                }
                return
            }
        }
        super.mouseDown(with: event)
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

        notificationTokens = [resignKeyToken, switchToken, unsupportedToken]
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
