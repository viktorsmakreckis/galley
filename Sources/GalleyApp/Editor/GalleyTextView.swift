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

    internal var onAtomicSelectionChange: ((NSRange) -> Void)?
    internal var onDidChangeText: (() -> Void)?
    internal var onDidDrawFrame: (() -> Void)?

    private unowned let documentState: EditorDocumentState
    private let atomicNavigator: GalleyAtomicNavigator
    private var selectionAnchor: Int?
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
        installTextKit2Observers()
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
        textContainerInset = NSSize(width: theme.leftGutterWidth, height: theme.topBottomInset)
        backgroundColor = theme.canvasColor
        drawsBackground = true
        insertionPointColor = theme.insertionPointColor
        selectedTextAttributes = [
            .backgroundColor: theme.selectionBackgroundColor
        ]
        typingAttributes = theme.defaultTypingAttributes()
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

    public override func didChangeText() {
        super.didChangeText()
        onDidChangeText?()
        clearTransientEditedRenderingAttribute()
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        onDidDrawFrame?()
    }

    public override func mouseDown(with event: NSEvent) {
        selectionAnchor = nil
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
                .accessibilityForegroundColor: theme.proseColor.cgColor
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

    private func installTextKit2Observers() {
        let center = NotificationCenter.default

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

        notificationTokens = [switchToken, unsupportedToken]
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
