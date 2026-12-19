import AppKit
import GalleyCore
import OSLog
import QuartzCore

@MainActor
public final class GalleyEditorController: NSObject, NSTextStorageDelegate, NSTextViewDelegate {
    public let scrollView: NSScrollView
    public let textView: GalleyTextView
    public let documentState: EditorDocumentState
    public let contentStorageDelegate: GalleyContentStorageDelegate
    public let layoutManagerDelegate: GalleyLayoutManagerDelegate
    public let atomicNavigator: GalleyAtomicNavigator

    public private(set) var syncPhase: EditorSyncPhase = .idle

    private var isUpdatingSelectionProgrammatically = false
    private var isPruningOffscreenFragments = false
    private var pendingPostEditDirtyRanges: [NSRange] = []
    private var isAsyncPostEditFlushScheduled = false
    private var activeEditInterval: (state: OSSignpostIntervalState, start: ContinuousClock.Instant)?
    private var lastEditToFrameMilliseconds: Double = 0
    nonisolated(unsafe) private var boundsObserverToken: NSObjectProtocol?

    public init(
        frame: NSRect = NSRect(x: 0, y: 0, width: 1080, height: 720),
        chromeMode: EditorChromeMode = .monospaceWriter
    ) {
        let state = EditorDocumentState(chromeMode: chromeMode)
        let contentDelegate = GalleyContentStorageDelegate(documentState: state)
        let layoutDelegate = GalleyLayoutManagerDelegate(documentState: state)
        let navigator = GalleyAtomicNavigator()

        let scroll = NSScrollView(frame: frame)
        let theme = GalleyEditorTheme.theme(for: chromeMode)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.canvasColor
        scroll.autoresizingMask = [.width, .height]

        let textFrame = NSRect(origin: .zero, size: scroll.contentSize)
        let editorView = GalleyTextView(
            frame: textFrame,
            documentState: state,
            contentStorageDelegate: contentDelegate,
            layoutManagerDelegate: layoutDelegate,
            atomicNavigator: navigator
        )

        self.documentState = state
        self.contentStorageDelegate = contentDelegate
        self.layoutManagerDelegate = layoutDelegate
        self.atomicNavigator = navigator
        self.scrollView = scroll
        self.textView = editorView

        super.init()

        scroll.documentView = editorView
        editorView.delegate = self
        editorView.galleyTextStorage.delegate = self

        editorView.onAtomicSelectionChange = { [weak self] destination in
            self?.setSelection(destination)
        }
        editorView.onDidChangeText = { [weak self] in
            self?.flushPendingPostEditDirtyRanges()
        }
        editorView.onDidDrawFrame = { [weak self] in
            self?.completeEditToFrameInterval()
        }
        layoutDelegate.onDidDrawFragment = { [weak self] in
            self?.completeEditToFrameInterval()
        }

        scroll.contentView.postsBoundsChangedNotifications = true
        boundsObserverToken = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleViewportBoundsDidChange()
            }
        }
    }

    deinit {
        if let token = boundsObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func loadDocument(
        text: String,
        metadata: DocumentMetadata = DocumentMetadata(),
        stabilize: Bool = true
    ) {
        completeEditToFrameInterval()
        pendingPostEditDirtyRanges.removeAll()

        syncPhase = .replacingDocument
        defer { syncPhase = .idle }

        documentState.replaceDocument(text: text, metadata: metadata, stabilize: stabilize)
        layoutManagerDelegate.resetTrackedFragments()

        let storage = textView.galleyTextStorage
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
        storage.endEditing()

        let theme = GalleyEditorTheme.theme(for: documentState.chromeMode)
        textView.applyTheme(theme)
        textView.undoManager?.removeAllActions()
        textView.clearSelectionAnchor()

        isUpdatingSelectionProgrammatically = true
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        isUpdatingSelectionProgrammatically = false

        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        layoutVisibleViewport()
    }

    public func loadFile(at url: URL) throws {
        let data = try Data(contentsOf: url)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = (attributes?[.posixPermissions] as? NSNumber).map { UInt16($0.uint16Value & 0o7777) }
        let decoded = FileCodec.decode(data, posixPermissions: permissions)
        loadDocument(text: decoded.text, metadata: decoded.metadata, stabilize: true)
    }

    public func setChromeMode(_ mode: EditorChromeMode) {
        guard documentState.chromeMode != mode else {
            return
        }

        pendingPostEditDirtyRanges.removeAll()
        let savedScrollY = scrollView.contentView.bounds.origin.y
        let savedSelection = textView.selectedRange()

        documentState.chromeMode = mode
        let theme = GalleyEditorTheme.theme(for: mode)
        textView.applyTheme(theme)
        scrollView.backgroundColor = theme.canvasColor

        let storage = textView.galleyTextStorage
        if storage.length > 0 {
            let viewportUTF16 = documentState.currentPlan.viewportUTF16Range
            let loc = min(viewportUTF16.lowerBound.rawValue, storage.length)
            let len = min(viewportUTF16.length, storage.length - loc)
            let previousPhase = syncPhase
            syncPhase = .refreshingAttributes
            storage.beginEditing()
            if len > 0 {
                storage.edited(.editedAttributes, range: NSRange(location: loc, length: len), changeInLength: 0)
            }
            storage.endEditing()
            syncPhase = previousPhase

            textView.galleyTextLayoutManager.invalidateLayout(
                for: textView.galleyContentStorage.documentRange
            )
        }

        layoutVisibleViewport()

        let clampedLoc = min(max(0, savedSelection.location), storage.length)
        let clampedLen = min(max(0, savedSelection.length), storage.length - clampedLoc)
        let clampedSelection = NSRange(location: clampedLoc, length: clampedLen)

        isUpdatingSelectionProgrammatically = true
        textView.setSelectedRange(clampedSelection)
        isUpdatingSelectionProgrammatically = false

        restoreScrollY(savedScrollY)
        textView.setNeedsDisplay(textView.visibleRect)
    }

    public func setSelection(_ range: NSRange) {
        let storageLength = textView.galleyTextStorage.length
        let clampedLoc = min(max(0, range.location), storageLength)
        let clampedLen = min(max(0, range.length), storageLength - clampedLoc)
        let clampedRange = NSRange(location: clampedLoc, length: clampedLen)

        if textView.selectedRange() != clampedRange {
            isUpdatingSelectionProgrammatically = true
            textView.setSelectedRange(clampedRange)
            isUpdatingSelectionProgrammatically = false
        }

        flushPendingPostEditDirtyRanges()
        applySelectionConcealmentUpdate(clampedRange)
    }

    public func layoutVisibleViewport() {
        flushPendingPostEditDirtyRanges()
        let layoutManager = textView.galleyTextLayoutManager
        layoutManager.textViewportLayoutController.layoutViewport()

        let visibleRect = textView.visibleRect
        if visibleRect.height > 0 {
            let origin = textView.textContainerOrigin
            let containerRect = visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
            layoutManager.ensureLayout(for: containerRect)
        }

        syncViewportLineRangeFromLayout()
    }

    public func diagnosticsSnapshot() -> TextKit2Diagnostics {
        TextKit2Diagnostics(
            willSwitchToNSLayoutManagerCount: textView.willSwitchToNSLayoutManagerCount,
            unsupportedAttributeAddedCount: textView.unsupportedAttributeAddedCount,
            activeLayoutFragmentCount: layoutManagerDelegate.activeLayoutFragmentCount,
            lastEditToFrameMilliseconds: lastEditToFrameMilliseconds
        )
    }

    public func concealedWidth(for utf16Range: NSRange) -> CGFloat {
        flushPendingPostEditDirtyRanges()
        guard let textRange = makeTextRange(for: utf16Range) else {
            return 0
        }
        let layoutManager = textView.galleyTextLayoutManager
        layoutManager.ensureLayout(for: textRange)

        var totalWidth: CGFloat = 0
        layoutManager.enumerateTextSegments(
            in: textRange,
            type: .selection,
            options: [.rangeNotRequired]
        ) { _, frame, _, _ in
            totalWidth += frame.width
            return true
        }
        return totalWidth
    }

    public func selectionFrames(for utf16Range: NSRange) -> [CGRect] {
        flushPendingPostEditDirtyRanges()
        guard let textRange = makeTextRange(for: utf16Range) else {
            return []
        }
        let layoutManager = textView.galleyTextLayoutManager
        layoutManager.ensureLayout(for: textRange)

        let origin = textView.textContainerOrigin
        var frames: [CGRect] = []
        layoutManager.enumerateTextSegments(
            in: textRange,
            type: .selection,
            options: [.rangeNotRequired]
        ) { _, frame, _, _ in
            frames.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return frames
    }

    public func hitTestUTF16Offset(atViewPoint point: NSPoint) -> Int? {
        flushPendingPostEditDirtyRanges()
        let origin = textView.textContainerOrigin
        let containerPoint = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let layoutManager = textView.galleyTextLayoutManager
        let contentStorage = textView.galleyContentStorage
        let containerWidth = max(textView.galleyTextContainer.size.width, 100)

        let probeRect = CGRect(
            x: 0,
            y: max(0, containerPoint.y - 40),
            width: containerWidth,
            height: 80
        )
        layoutManager.ensureLayout(for: probeRect)

        let docRange = contentStorage.documentRange
        let containerBounds = CGRect(origin: .zero, size: textView.galleyTextContainer.size)
        let selections = layoutManager.textSelectionNavigation.textSelections(
            interactingAt: containerPoint,
            inContainerAt: docRange.location,
            anchors: [],
            modifiers: [],
            selecting: false,
            bounds: containerBounds
        )

        if let hitLocation = selections.first?.textRanges.first?.location {
            let offset = contentStorage.offset(from: docRange.location, to: hitLocation)
            if offset != NSNotFound && offset >= 0 {
                return snapOutOfConcealedDelimiter(offset)
            }
        }

        if let fragment = layoutManager.textLayoutFragment(for: containerPoint),
           let elementRange = fragment.textElement?.elementRange
        {
            let fragmentOrigin = fragment.layoutFragmentFrame.origin
            let localPoint = CGPoint(
                x: containerPoint.x - fragmentOrigin.x,
                y: containerPoint.y - fragmentOrigin.y
            )
            let elementStart = contentStorage.offset(from: docRange.location, to: elementRange.location)
            guard elementStart != NSNotFound && elementStart >= 0 else {
                return nil
            }
            for lineFragment in fragment.textLineFragments {
                if lineFragment.typographicBounds.minY <= localPoint.y,
                   localPoint.y <= lineFragment.typographicBounds.maxY
                {
                    let linePoint = CGPoint(
                        x: localPoint.x - lineFragment.typographicBounds.origin.x,
                        y: localPoint.y - lineFragment.typographicBounds.origin.y
                    )
                    let charIndex = lineFragment.characterIndex(for: linePoint)
                    if charIndex != NSNotFound {
                        return snapOutOfConcealedDelimiter(elementStart + charIndex)
                    }
                }
            }
        }

        return nil
    }

    private func snapOutOfConcealedDelimiter(_ offset: Int) -> Int {
        guard let typed = UTF16CodeUnitOffset(exact: offset) else {
            return offset
        }
        let plan = documentState.plan(covering: UTF16Range(emptyAt: typed))
        if let skip = plan.atomicSkipRange(containing: typed) {
            let distToLower = offset - skip.range.lowerBound.rawValue
            let distToUpper = skip.range.upperBound.rawValue - offset
            return distToLower <= distToUpper
                ? skip.range.lowerBound.rawValue
                : skip.range.upperBound.rawValue
        }
        for marker in plan.hangingMarkers {
            if marker.prefixRange.lowerBound >= typed {
                break
            }
            if typed < marker.prefixRange.upperBound {
                return marker.prefixRange.upperBound.rawValue
            }
        }
        return offset
    }

    public func completeEditToFrameInterval() {
        guard let active = activeEditInterval else {
            return
        }
        activeEditInterval = nil
        GalleySignposts.shared.endInterval(.editToFrame, active.state)
        let elapsed = active.start.duration(to: ContinuousClock.now)
        lastEditToFrameMilliseconds =
            Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15
    }

    public nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        nonisolated(unsafe) let storage = textStorage
        MainActor.assumeIsolated {
            handleWillProcessEditing(
                textStorage: storage,
                editedMask: editedMask,
                editedRange: editedRange,
                changeInLength: delta
            )
        }
    }

    public nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        MainActor.assumeIsolated {
            handleDidProcessEditing(
                editedMask: editedMask,
                editedRange: editedRange
            )
        }
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        guard !isUpdatingSelectionProgrammatically else {
            return
        }
        guard syncPhase == .idle else {
            return
        }
        applySelectionConcealmentUpdate(textView.selectedRange())
    }

    private func handleWillProcessEditing(
        textStorage: NSTextStorage,
        editedMask: NSTextStorageEditActions,
        editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters),
              syncPhase != .replacingDocument,
              syncPhase != .refreshingAttributes
        else {
            return
        }

        completeEditToFrameInterval()
        activeEditInterval = (
            state: GalleySignposts.shared.beginInterval(.editToFrame),
            start: ContinuousClock.now
        )

        syncPhase = .syncingCharacterEdit
        defer { syncPhase = .idle }

        let oldLength = max(0, editedRange.length - delta)
        let oldNSRange = NSRange(location: editedRange.location, length: oldLength)
        guard let oldUTF16Range = UTF16Range(nsRange: oldNSRange) else {
            return
        }

        shiftPendingDirtyRanges(past: oldNSRange, delta: delta, newTotalLength: textStorage.length)

        let backing = textStorage.string as NSString
        let safeLoc = min(max(0, editedRange.location), backing.length)
        let safeLen = min(max(0, editedRange.length), backing.length - safeLoc)
        let replacement = backing.substring(with: NSRange(location: safeLoc, length: safeLen))

        let postEditCaret = UTF16CodeUnitOffset(exact: safeLoc + safeLen) ?? .zero
        let extraDirtyRanges = documentState.applyCharacterEdit(
            oldUTF16Range: oldUTF16Range,
            replacement: replacement,
            newSelection: UTF16Range(emptyAt: postEditCaret)
        )

        if documentState.engine.bridge.utf16CodeUnitCount != textStorage.length {
            documentState.replaceDocument(
                text: textStorage.string,
                metadata: documentState.metadata,
                stabilize: true
            )
            _ = documentState.updateSelection(UTF16Range(emptyAt: postEditCaret))
            let viewportUTF16 = documentState.currentPlan.viewportUTF16Range
            let loc = min(viewportUTF16.lowerBound.rawValue, textStorage.length)
            let len = min(viewportUTF16.length, textStorage.length - loc)
            if len > 0 {
                enqueuePostEditDirtyRanges([NSRange(location: loc, length: len)])
            }
            return
        }

        let directlyEditedParagraphRange: NSRange?
        if safeLen > 0,
           let startOffset = UTF16CodeUnitOffset(exact: safeLoc),
           let endOffset = UTF16CodeUnitOffset(exact: safeLoc + safeLen - 1),
           let startLine = documentState.engine.bridge.lineIndex(for: startOffset),
           let endLine = documentState.engine.bridge.lineIndex(for: endOffset),
           let firstLineRange = documentState.engine.bridge.lineUTF16Range(for: startLine),
           let lastLineRange = documentState.engine.bridge.lineUTF16Range(for: endLine)
        {
            let loc = min(firstLineRange.lowerBound.rawValue, textStorage.length)
            let end = min(lastLineRange.upperBound.rawValue, textStorage.length)
            directlyEditedParagraphRange = end > loc ? NSRange(location: loc, length: end - loc) : nil
        } else {
            directlyEditedParagraphRange = nil
        }

        var deferred: [NSRange] = []
        deferred.reserveCapacity(extraDirtyRanges.count)
        for dirty in extraDirtyRanges {
            let loc = min(max(0, dirty.location), textStorage.length)
            let len = min(max(0, dirty.length), textStorage.length - loc)
            guard len > 0 else {
                continue
            }
            let clamped = NSRange(location: loc, length: len)
            if let covered = directlyEditedParagraphRange,
               clamped.location >= covered.location,
               NSMaxRange(clamped) <= NSMaxRange(covered)
            {
                continue
            }
            deferred.append(clamped)
        }
        if !deferred.isEmpty {
            enqueuePostEditDirtyRanges(deferred)
        }
    }

    private func handleDidProcessEditing(
        editedMask: NSTextStorageEditActions,
        editedRange: NSRange
    ) {
        guard editedMask.contains(.editedCharacters),
              syncPhase != .replacingDocument
        else {
            return
        }
        if textView.window == nil {
            completeEditToFrameInterval()
        } else {
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in
                    self?.completeEditToFrameInterval()
                }
            }
        }
    }

    internal func flushPendingPostEditDirtyRanges() {
        guard syncPhase == .idle, !pendingPostEditDirtyRanges.isEmpty else {
            return
        }

        let storage = textView.galleyTextStorage
        let rawDirty = pendingPostEditDirtyRanges
        pendingPostEditDirtyRanges.removeAll()

        let coalesced = Self.coalescedNSRanges(rawDirty, maxLength: storage.length)
        guard !coalesced.isEmpty else {
            return
        }

        let savedSelection = textView.selectedRange()
        let savedScrollY = scrollView.contentView.bounds.origin.y

        let previousPhase = syncPhase
        syncPhase = .refreshingAttributes
        for dirty in coalesced {
            storage.beginEditing()
            storage.edited(.editedAttributes, range: dirty, changeInLength: 0)
            storage.endEditing()
        }
        syncPhase = previousPhase

        let layoutManager = textView.galleyTextLayoutManager
        for dirty in coalesced {
            if let textRange = makeTextRange(for: dirty) {
                layoutManager.invalidateLayout(for: textRange)
            }
        }

        let clampedLoc = min(max(0, savedSelection.location), storage.length)
        let clampedLen = min(max(0, savedSelection.length), storage.length - clampedLoc)
        let clampedSelection = NSRange(location: clampedLoc, length: clampedLen)
        if textView.selectedRange() != clampedSelection {
            isUpdatingSelectionProgrammatically = true
            textView.setSelectedRange(clampedSelection)
            isUpdatingSelectionProgrammatically = false
        }

        restoreScrollY(savedScrollY)
        textView.setNeedsDisplay(textView.visibleRect)
    }

    private func enqueuePostEditDirtyRanges(_ ranges: [NSRange]) {
        pendingPostEditDirtyRanges.append(contentsOf: ranges)
        guard !isAsyncPostEditFlushScheduled else {
            return
        }
        isAsyncPostEditFlushScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else {
                    return
                }
                self.isAsyncPostEditFlushScheduled = false
                self.flushPendingPostEditDirtyRanges()
            }
        }
    }

    private func shiftPendingDirtyRanges(
        past oldRange: NSRange,
        delta: Int,
        newTotalLength: Int
    ) {
        guard !pendingPostEditDirtyRanges.isEmpty else {
            return
        }
        let oldStart = oldRange.location
        let oldEnd = NSMaxRange(oldRange)
        let newEnd = max(oldStart, oldEnd + delta)
        pendingPostEditDirtyRanges = pendingPostEditDirtyRanges.compactMap { existing in
            let start = existing.location
            let end = NSMaxRange(existing)
            let mappedStart: Int
            if start <= oldStart {
                mappedStart = start
            } else if start >= oldEnd {
                mappedStart = start + delta
            } else {
                mappedStart = oldStart
            }
            let mappedEnd: Int
            if end <= oldStart {
                mappedEnd = end
            } else if end >= oldEnd {
                mappedEnd = end + delta
            } else {
                mappedEnd = newEnd
            }
            let clampedStart = min(max(0, mappedStart), newTotalLength)
            let clampedEnd = min(max(clampedStart, mappedEnd), newTotalLength)
            let length = clampedEnd - clampedStart
            return length > 0 ? NSRange(location: clampedStart, length: length) : nil
        }
    }

    private static func coalescedNSRanges(_ ranges: [NSRange], maxLength: Int) -> [NSRange] {
        guard maxLength > 0, !ranges.isEmpty else {
            return []
        }
        var clamped: [NSRange] = []
        clamped.reserveCapacity(ranges.count)
        for range in ranges {
            guard range.location != NSNotFound else {
                continue
            }
            let loc = min(max(0, range.location), maxLength)
            let end = min(max(loc, range.location + max(0, range.length)), maxLength)
            if end > loc {
                clamped.append(NSRange(location: loc, length: end - loc))
            }
        }
        guard !clamped.isEmpty else {
            return []
        }
        clamped.sort { lhs, rhs in
            if lhs.location != rhs.location {
                return lhs.location < rhs.location
            }
            return lhs.length < rhs.length
        }
        var merged: [NSRange] = [clamped[0]]
        for range in clamped.dropFirst() {
            let last = merged[merged.count - 1]
            let lastEnd = NSMaxRange(last)
            if range.location <= lastEnd {
                let newEnd = max(lastEnd, NSMaxRange(range))
                merged[merged.count - 1] = NSRange(location: last.location, length: newEnd - last.location)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private func applySelectionConcealmentUpdate(_ clampedRange: NSRange) {
        let savedScrollY = scrollView.contentView.bounds.origin.y
        let utf16Selection = UTF16Range(nsRange: clampedRange)
        let dirtyRanges = documentState.updateSelection(utf16Selection)
        guard !dirtyRanges.isEmpty else {
            return
        }

        let preWrapCounts: [Int?] = dirtyRanges.map { dirty in
            totalLineFragmentCountIfLaidOut(in: dirty)
        }

        let storage = textView.galleyTextStorage
        let previousPhase = syncPhase
        syncPhase = .refreshingAttributes
        storage.beginEditing()
        for dirty in dirtyRanges {
            let loc = min(max(0, dirty.location), storage.length)
            let len = min(max(0, dirty.length), storage.length - loc)
            if len > 0 {
                storage.edited(.editedAttributes, range: NSRange(location: loc, length: len), changeInLength: 0)
            }
        }
        storage.endEditing()
        syncPhase = previousPhase

        var wrapCountUnchanged = true
        for (index, dirty) in dirtyRanges.enumerated() {
            if let textRange = makeTextRange(for: dirty) {
                textView.galleyTextLayoutManager.ensureLayout(for: textRange)
            }
            if let before = preWrapCounts[index],
               let after = totalLineFragmentCountIfLaidOut(in: dirty),
               before != after
            {
                wrapCountUnchanged = false
            }
        }

        if wrapCountUnchanged {
            restoreScrollY(savedScrollY)
        }

        textView.setNeedsDisplay(textView.visibleRect)
    }

    private func handleViewportBoundsDidChange() {
        syncViewportLineRangeFromLayout()
    }

    private func syncViewportLineRangeFromLayout() {
        let contentStorage = textView.galleyContentStorage
        let layoutManager = textView.galleyTextLayoutManager
        let docRange = contentStorage.documentRange

        if let viewportRange = layoutManager.textViewportLayoutController.viewportRange {
            let start = contentStorage.offset(from: docRange.location, to: viewportRange.location)
            let end = contentStorage.offset(from: docRange.location, to: viewportRange.endLocation)
            if start != NSNotFound, end != NSNotFound, start >= 0, end >= start {
                updateVisibleLines(startUTF16: start, endUTF16: end)
                return
            }
        }

        let visibleRect = textView.visibleRect
        guard visibleRect.height > 0 else {
            return
        }
        let origin = textView.textContainerOrigin
        let topPoint = CGPoint(x: 0, y: max(0, visibleRect.minY - origin.y))
        let bottomPoint = CGPoint(x: 0, y: max(0, visibleRect.maxY - origin.y))

        guard let topFragment = layoutManager.textLayoutFragment(for: topPoint),
              let topElementRange = topFragment.textElement?.elementRange
        else {
            return
        }
        let bottomFragment = layoutManager.textLayoutFragment(for: bottomPoint) ?? topFragment
        let bottomElementRange = bottomFragment.textElement?.elementRange ?? topElementRange

        let start = contentStorage.offset(from: docRange.location, to: topElementRange.location)
        let end = contentStorage.offset(from: docRange.location, to: bottomElementRange.endLocation)
        if start != NSNotFound, end != NSNotFound, start >= 0, end >= start {
            updateVisibleLines(startUTF16: start, endUTF16: end)
        }
    }

    private func updateVisibleLines(startUTF16: Int, endUTF16: Int) {
        let maxUTF16 = documentState.engine.bridge.utf16CodeUnitCount
        let clampedStart = min(max(0, startUTF16), maxUTF16)
        let clampedEnd = min(max(clampedStart, endUTF16), maxUTF16)
        guard let startOffset = UTF16CodeUnitOffset(exact: clampedStart),
              let endOffset = UTF16CodeUnitOffset(exact: clampedEnd),
              let startLine = documentState.engine.bridge.lineIndex(for: startOffset),
              let endLine = documentState.engine.bridge.lineIndex(for: endOffset)
        else {
            return
        }
        let orderedHigh = max(startLine, endLine)
        documentState.updateViewportLines(startLine...orderedHigh)
        pruneOffscreenLayoutFragmentsIfNeeded(visibleStartLine: startLine, visibleEndLine: orderedHigh)
    }

    private func pruneOffscreenLayoutFragmentsIfNeeded(
        visibleStartLine: DocumentLineIndex,
        visibleEndLine: DocumentLineIndex
    ) {
        guard !isPruningOffscreenFragments, syncPhase == .idle else {
            return
        }
        let theme = GalleyEditorTheme.theme(for: documentState.chromeMode)
        let lineHeight = max(1.0, theme.bodyParagraphStyle.minimumLineHeight)
        let visibleLines = max(1, Int(ceil(scrollView.contentSize.height / lineHeight)))
        let softBudget = max(48, 2 * visibleLines)
        guard layoutManagerDelegate.activeLayoutFragmentCount > softBudget else {
            return
        }

        let lineCount = documentState.engine.bridge.lineCount
        guard lineCount > 0 else {
            return
        }
        let keepLowRaw = max(0, visibleStartLine.rawValue - 6)
        let keepHighRaw = min(lineCount - 1, visibleEndLine.rawValue + 6)
        guard let keepLowIdx = DocumentLineIndex(exact: keepLowRaw),
              let keepHighIdx = DocumentLineIndex(exact: keepHighRaw),
              let keepLowRange = documentState.engine.bridge.lineUTF16Range(for: keepLowIdx),
              let keepHighRange = documentState.engine.bridge.lineUTF16Range(for: keepHighIdx)
        else {
            return
        }

        let keepUTF16 = keepLowRange.lowerBound.rawValue...max(keepLowRange.lowerBound.rawValue, keepHighRange.upperBound.rawValue)
        let offscreenRanges = layoutManagerDelegate.offscreenActiveRanges(
            keepingUTF16Range: keepUTF16,
            in: textView.galleyContentStorage
        )
        guard !offscreenRanges.isEmpty else {
            return
        }

        isPruningOffscreenFragments = true
        defer { isPruningOffscreenFragments = false }

        let savedScrollY = scrollView.contentView.bounds.origin.y
        let layoutManager = textView.galleyTextLayoutManager
        for range in offscreenRanges {
            layoutManager.invalidateLayout(for: range)
        }
        restoreScrollY(savedScrollY)
    }

    private func totalLineFragmentCountIfLaidOut(in range: NSRange) -> Int? {
        let contentStorage = textView.galleyContentStorage
        let docRange = contentStorage.documentRange
        let total = contentStorage.offset(from: docRange.location, to: docRange.endLocation)
        guard total != NSNotFound, total > 0 else {
            return nil
        }

        let startOffset = min(max(0, range.location), max(0, total - 1))
        let endOffset = min(max(startOffset, NSMaxRange(range) - 1), max(0, total - 1))
        guard let startUTF16 = UTF16CodeUnitOffset(exact: startOffset),
              let endUTF16 = UTF16CodeUnitOffset(exact: endOffset),
              let startLine = documentState.engine.bridge.lineIndex(for: startUTF16),
              let endLine = documentState.engine.bridge.lineIndex(for: endUTF16)
        else {
            return nil
        }

        var sum = 0
        for lineRaw in startLine.rawValue...max(startLine.rawValue, endLine.rawValue) {
            guard let lineIndex = DocumentLineIndex(exact: lineRaw),
                  let lineRange = documentState.engine.bridge.lineUTF16Range(for: lineIndex)
            else {
                return nil
            }
            let probeOffset = min(lineRange.lowerBound.rawValue, max(0, total - 1))
            guard let loc = contentStorage.location(docRange.location, offsetBy: probeOffset),
                  let fragment = textView.galleyTextLayoutManager.textLayoutFragment(for: loc),
                  fragment.state == .layoutAvailable
            else {
                return nil
            }
            sum += fragment.textLineFragments.count
        }
        return sum
    }

    private func makeTextRange(for nsRange: NSRange) -> NSTextRange? {
        let contentStorage = textView.galleyContentStorage
        let docRange = contentStorage.documentRange
        let total = contentStorage.offset(from: docRange.location, to: docRange.endLocation)
        guard total != NSNotFound, total >= 0 else {
            return nil
        }
        let loc = min(max(0, nsRange.location), total)
        let end = min(max(loc, nsRange.location + max(0, nsRange.length)), total)
        guard let startLoc = contentStorage.location(docRange.location, offsetBy: loc),
              let endLoc = contentStorage.location(docRange.location, offsetBy: end)
        else {
            return nil
        }
        return NSTextRange(location: startLoc, end: endLoc)
    }

    private func restoreScrollY(_ targetY: CGFloat) {
        let clipView = scrollView.contentView
        let currentOrigin = clipView.bounds.origin
        if abs(currentOrigin.y - targetY) > 0.0001 {
            clipView.scroll(to: NSPoint(x: currentOrigin.x, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
        }
    }
}
