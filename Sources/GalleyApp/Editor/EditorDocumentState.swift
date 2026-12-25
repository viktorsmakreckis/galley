import Foundation
import GalleyCore

public struct TextKit2Diagnostics: Sendable, Equatable {
    public var willSwitchToNSLayoutManagerCount: Int
    public var unsupportedAttributeAddedCount: Int
    public var activeLayoutFragmentCount: Int
    public var lastEditToFrameMilliseconds: Double

    public init(
        willSwitchToNSLayoutManagerCount: Int = 0,
        unsupportedAttributeAddedCount: Int = 0,
        activeLayoutFragmentCount: Int = 0,
        lastEditToFrameMilliseconds: Double = 0
    ) {
        self.willSwitchToNSLayoutManagerCount = willSwitchToNSLayoutManagerCount
        self.unsupportedAttributeAddedCount = unsupportedAttributeAddedCount
        self.activeLayoutFragmentCount = activeLayoutFragmentCount
        self.lastEditToFrameMilliseconds = lastEditToFrameMilliseconds
    }
}

public enum EditorSyncPhase: Sendable, Equatable {
    case idle
    case replacingDocument
    case refreshingAttributes
    case syncingCharacterEdit
}

@MainActor
public final class EditorDocumentState {
    private static let initialViewportLines = 120
    private static let recenterOverscanLines = 60
    private static let scrollOverscanLines = 40
    private static let scrollEdgeThresholdLines = 15

    public private(set) var engine: DualGrammarEngine
    public internal(set) var metadata: DocumentMetadata
    private var linkReferences: LinkReferenceDefinitionIndex
    public var chromeMode: EditorChromeMode {
        didSet {
            guard chromeMode != oldValue else {
                return
            }
            tableColumnWidthsCache.removeAll()
            dropWhatWasDerived()
            rebuildCurrentPlan()
        }
    }
    public private(set) var activeSelection: UTF16Range?
    private var openTableRow = OpenTableRow.at(.zero)
    /// Set while the button is down. No row opens or closes then, because that would move the text under the pointer.
    var isSelectingWithMouse = false
    /// The styles that shortcuts have turned on around the caret.
    var openStyles = OpenStyles()
    public private(set) var viewportLineRange: ClosedRange<DocumentLineIndex>
    private var linesOnScreen: ClosedRange<DocumentLineIndex>?
    public private(set) var currentPlan: ConcealmentPlan
    public var tableContainerWidth: CGFloat = 640 {
        didSet {
            if abs(tableContainerWidth - lastCachedTableContainerWidth) >= 0.5 {
                lastCachedTableContainerWidth = tableContainerWidth
                pipeTableLayoutCache.removeAll(keepingCapacity: true)
            }
        }
    }

    private struct PipeTableLayoutCacheKey: Hashable {
        let tableFullRange: UTF16Range
        let chromeMode: EditorChromeMode
        let roundedContainerWidth: Int
        let blockquoteDepth: Int
    }

    private var lastCachedTableContainerWidth: CGFloat = 640
    /// The rows in the lines of the current plan.
    private var pipeTableLayoutCache: [PipeTableLayoutCacheKey: PipeTableLayoutSnapshot] = [:]
    /// By the place of the measured rows. Only an edit in them or another mode takes it out. The widths are those that the
    /// text wants, so a window of another width needs no new ones.
    private(set) var tableColumnWidthsCache: [UTF16Range: MeasuredTableColumns] = [:]
    private var cachedFullAccessibilityProjection: StrippedProseProjection?
    private var cachedFullAccessibilitySelection: UTF16Range?
    private var cachedFullAccessibilityChromeMode: EditorChromeMode?

    public init(
        text: String = "",
        metadata: DocumentMetadata = DocumentMetadata(),
        chromeMode: EditorChromeMode = .monospaceWriter,
        stabilize: Bool = true
    ) {
        let initialEngine = DualGrammarEngine(text, stabilize: stabilize)
        let initialLines = Self.clampedLineRange(
            lower: 0,
            upper: Self.initialViewportLines,
            lineCount: initialEngine.bridge.lineCount
        )
        let initialSelection: UTF16Range? = UTF16Range.zero

        self.engine = initialEngine
        self.metadata = metadata
        let references = LinkReferenceDefinitionIndex(engine: initialEngine)
        self.linkReferences = references
        self.chromeMode = chromeMode
        self.activeSelection = initialSelection
        self.viewportLineRange = initialLines
        self.currentPlan = ConcealmentPlan.build(
            engine: initialEngine,
            references: references,
            lineRange: initialLines,
            selection: initialSelection,
            chromeMode: chromeMode
        )
    }

    public func replaceDocument(
        text: String,
        metadata: DocumentMetadata = DocumentMetadata(),
        stabilize: Bool = true
    ) {
        engine = DualGrammarEngine(text, stabilize: stabilize)
        linkReferences = LinkReferenceDefinitionIndex(engine: engine)
        self.metadata = metadata
        activeSelection = .zero
        openTableRow = .at(.zero)
        openStyles = OpenStyles()
        viewportLineRange = Self.clampedLineRange(
            lower: 0,
            upper: Self.initialViewportLines,
            lineCount: engine.bridge.lineCount
        )
        tableColumnWidthsCache.removeAll()
        dropWhatWasDerived()
        rebuildCurrentPlan()
    }

    public func link(atUTF16Offset offset: Int) -> ResolvedLink? {
        UTF16CodeUnitOffset(exact: offset).flatMap {
            LinkTargetResolver.link(at: $0, in: engine, references: linkReferences)
        }
    }

    public func accessibilityProseProjection() -> StrippedProseProjection {
        let totalUTF16 = engine.bridge.utf16CodeUnitCount
        if currentPlan.viewportUTF16Range.lowerBound == .zero,
           currentPlan.viewportUTF16Range.upperBound.rawValue == totalUTF16
        {
            return shown(currentPlan.strippedProse)
        }

        if let cached = cachedFullAccessibilityProjection,
           cachedFullAccessibilitySelection == activeSelection,
           cachedFullAccessibilityChromeMode == chromeMode
        {
            return cached
        }

        let fullPlan = ConcealmentPlan.build(
            engine: engine,
            references: linkReferences,
            viewport: nil,
            selection: activeSelection,
            openTableRow: openTableRow,
            chromeMode: chromeMode
        )
        let projection = shown(fullPlan.strippedProse)
        cachedFullAccessibilityProjection = projection
        cachedFullAccessibilitySelection = activeSelection
        cachedFullAccessibilityChromeMode = chromeMode
        return projection
    }

    /// VoiceOver reads what is on the page.
    private func shown(_ projection: StrippedProseProjection) -> StrippedProseProjection {
        guard metadata.hasDamagedBytes else {
            return projection
        }
        return StrippedProseProjection(
            sourceRange: projection.sourceRange,
            proseText: DamagedByte.drawn(in: projection.proseText),
            proseUTF16Length: projection.proseUTF16Length,
            hiddenRanges: projection.hiddenRanges,
            segments: projection.segments
        )
    }

    public func plan(covering utf16Range: UTF16Range) -> ConcealmentPlan {
        let totalUTF16 = engine.bridge.utf16CodeUnitCount
        let clampedLower = min(utf16Range.lowerBound.rawValue, totalUTF16)
        let clampedUpper = min(max(clampedLower, utf16Range.upperBound.rawValue), totalUTF16)

        if clampedLower >= currentPlan.viewportUTF16Range.lowerBound.rawValue,
           clampedUpper <= currentPlan.viewportUTF16Range.upperBound.rawValue
        {
            return currentPlan
        }

        let startOffset = UTF16CodeUnitOffset(exact: clampedLower) ?? .zero
        let endOffset = UTF16CodeUnitOffset(exact: clampedUpper) ?? startOffset
        let startLine = engine.bridge.lineIndex(for: startOffset)?.rawValue ?? 0
        let endLine = engine.bridge.lineIndex(for: endOffset)?.rawValue ?? startLine

        viewportLineRange = Self.clampedLineRange(
            lower: startLine - Self.recenterOverscanLines,
            upper: endLine + Self.recenterOverscanLines,
            lineCount: engine.bridge.lineCount
        )
        rebuildCurrentPlan()
        return currentPlan
    }

    /// Replace All, or a paste over everything, changes all text at once. A plan of 50,000 lines takes half a second,
    /// and so does every step that follows while the plan stays that long.
    private func isLong(_ range: UTF16Range) -> Bool {
        guard let first = engine.bridge.lineIndex(for: range.lowerBound)?.rawValue,
              let last = engine.bridge.lineIndex(for: range.upperBound)?.rawValue
        else {
            return false
        }
        return last - first > 2 * Self.recenterOverscanLines
    }

    public func updateViewportLines(_ visibleRange: ClosedRange<DocumentLineIndex>) {
        let lineCount = engine.bridge.lineCount
        let maxLine = max(0, lineCount - 1)
        linesOnScreen = visibleRange
        let visLow = min(visibleRange.lowerBound.rawValue, maxLine)
        let visHigh = min(max(visLow, visibleRange.upperBound.rawValue), maxLine)

        let curLow = viewportLineRange.lowerBound.rawValue
        let curHigh = viewportLineRange.upperBound.rawValue

        let nearTopEdge = curLow > 0 && visLow < curLow + Self.scrollEdgeThresholdLines
        let nearBottomEdge = curHigh < maxLine && visHigh > curHigh - Self.scrollEdgeThresholdLines
        let outsideWindow = visLow < curLow || visHigh > curHigh

        guard nearTopEdge || nearBottomEdge || outsideWindow else {
            return
        }

        let nextRange = Self.clampedLineRange(
            lower: visLow - Self.scrollOverscanLines,
            upper: visHigh + Self.scrollOverscanLines,
            lineCount: lineCount
        )
        guard nextRange != viewportLineRange else {
            return
        }
        viewportLineRange = nextRange
        rebuildCurrentPlan()
    }

    public func updateSelection(_ selection: UTF16Range?, openingTableRow: Bool = false) -> [NSRange] {
        let clampedSelection = clampSelection(selection)
        openStyles.selectionChanged(to: clampedSelection ?? .zero)
        let newOpenRow = tableRowToOpen(for: clampedSelection, isMatch: openingTableRow)
        if clampedSelection == activeSelection, newOpenRow == openTableRow {
            return []
        }

        let oldSelection = activeSelection
        // The plan moves along with the screen. It has to be back at the old caret to close what that caret opened.
        let isLongSelection = oldSelection.map(isLong) ?? false
        let oldPlan = isLongSelection ? currentPlan : oldSelection.map(plan(covering:)) ?? currentPlan
        let oldOpenRow = openTableRow
        activeSelection = clampedSelection
        openTableRow = newOpenRow
        dropWhatWasDerived()

        // The plan only has to cover the screen. Text far away gets its look when it is laid out.
        let willBeLong = clampedSelection.map(isLong) ?? false
        // Each step of a long selection only changes what is at its ends.
        let staysLong = isLongSelection && willBeLong
        if willBeLong, let linesOnScreen {
            viewportLineRange = Self.clampedLineRange(
                lower: linesOnScreen.lowerBound.rawValue - Self.scrollOverscanLines,
                upper: linesOnScreen.upperBound.rawValue + Self.scrollOverscanLines,
                lineCount: engine.bridge.lineCount
            )
        } else if let sel = clampedSelection,
           (sel.lowerBound < viewportUTF16LowerBound || sel.upperBound > viewportUTF16UpperBound)
        {
            let startLine = engine.bridge.lineIndex(for: sel.lowerBound)?.rawValue ?? 0
            let endLine = engine.bridge.lineIndex(for: sel.upperBound)?.rawValue ?? startLine
            viewportLineRange = Self.clampedLineRange(
                lower: startLine - Self.recenterOverscanLines,
                upper: endLine + Self.recenterOverscanLines,
                lineCount: engine.bridge.lineCount
            )
        }

        rebuildCurrentPlan()
        let newPlan = currentPlan

        var dirtyUTF16Ranges: [UTF16Range] = []
        if staysLong, let oldSelection, let clampedSelection {
            let ends = [
                (oldSelection.lowerBound, clampedSelection.lowerBound), (oldSelection.upperBound, clampedSelection.upperBound)
            ]
            dirtyUTF16Ranges += ends.filter { $0 != $1 }.compactMap {
                UTF16Range(lowerBound: min($0, $1), upperBound: max($0, $1))
            }
        } else if isLongSelection, let oldSelection {
            dirtyUTF16Ranges.append(oldSelection)
        } else if willBeLong, linesOnScreen != nil, let clampedSelection {
            dirtyUTF16Ranges.append(clampedSelection)
        }

        // A row that stays finished looks the same with and without a selection in it.
        let finishedRows = finishedRows(in: oldPlan).intersection(finishedRows(in: newPlan))
        func canChange(_ span: ConcealedSpan) -> Bool {
            if staysLong, [oldPlan, newPlan].contains(where: { clip(span.range, to: $0.viewportUTF16Range) != span.range }) {
                return false
            }
            guard !finishedRows.isEmpty, let line = engine.bridge.lineIndex(for: span.range.lowerBound) else {
                return true
            }
            return !finishedRows.contains(line)
        }

        if oldPlan.revealedDelimiterSpans != newPlan.revealedDelimiterSpans {
            let oldRevealed = Set(oldPlan.revealedDelimiterSpans)
            let newRevealed = Set(newPlan.revealedDelimiterSpans)

            for span in oldRevealed where !newRevealed.contains(span) && canChange(span) {
                dirtyUTF16Ranges.append(span.ownerNodeRange)
            }
            for span in newRevealed where !oldRevealed.contains(span) && canChange(span) {
                dirtyUTF16Ranges.append(span.ownerNodeRange)
            }
        }

        let (oldShaped, newShaped) = (engine.textShapedByCaret(at: oldSelection), engine.textShapedByCaret(at: clampedSelection))
        if oldShaped != newShaped {
            dirtyUTF16Ranges += [oldShaped, newShaped].compactMap { $0 }
        }

        let oldActiveLine = oldSelection.flatMap { engine.bridge.lineIndex(for: $0.lowerBound) }
        let newActiveLine = clampedSelection.flatMap { engine.bridge.lineIndex(for: $0.lowerBound) }
        if oldActiveLine != newActiveLine {
            if let oldLine = oldActiveLine,
               hasHangingMarker(on: oldLine, in: oldPlan),
               let lineRange = engine.bridge.lineUTF16Range(for: oldLine)
            {
                dirtyUTF16Ranges.append(lineRange)
            }
            if let newLine = newActiveLine,
               hasHangingMarker(on: newLine, in: newPlan),
               let lineRange = engine.bridge.lineUTF16Range(for: newLine)
            {
                dirtyUTF16Ranges.append(lineRange)
            }
        } else if let line = newActiveLine, let lineRange = engine.bridge.lineUTF16Range(for: line),
                  newPlan.hangingMarkers.contains(where: { $0.line == line && $0.followsTheCaret })
        {
            dirtyUTF16Ranges.append(lineRange)
        }

        if !oldPlan.pipeTables.isEmpty || !newPlan.pipeTables.isEmpty {
            var oldActiveRows: [DocumentLineIndex: PipeTableRowDescriptor] = [:]
            for table in oldPlan.pipeTables {
                for row in table.rows where row.isActive {
                    oldActiveRows[row.line] = row
                }
            }
            var newActiveRows: [DocumentLineIndex: PipeTableRowDescriptor] = [:]
            for table in newPlan.pipeTables {
                for row in table.rows where row.isActive {
                    newActiveRows[row.line] = row
                }
            }
            for (line, oldRow) in oldActiveRows where newActiveRows[line] == nil {
                dirtyUTF16Ranges.append(oldRow.range)
                if oldRow.kind == .delimiter,
                   let nextLine = DocumentLineIndex(exact: line.rawValue + 1),
                   let nextRange = engine.bridge.lineUTF16Range(for: nextLine)
                {
                    dirtyUTF16Ranges.append(nextRange)
                }
            }
            for (line, newRow) in newActiveRows where oldActiveRows[line] == nil {
                dirtyUTF16Ranges.append(newRow.range)
                if newRow.kind == .delimiter,
                   let nextLine = DocumentLineIndex(exact: line.rawValue + 1),
                   let nextRange = engine.bridge.lineUTF16Range(for: nextLine)
                {
                    dirtyUTF16Ranges.append(nextRange)
                }
            }
        }

        // With the button down, the caret can already be far from the row that is still open.
        if case .at(let offset) = oldOpenRow, oldOpenRow != newOpenRow,
           offset < oldPlan.viewportUTF16Range.lowerBound || oldPlan.viewportUTF16Range.upperBound < offset,
           let line = engine.bridge.lineIndex(for: offset)
        {
            let lines = [line.rawValue, line.rawValue + 1].compactMap(DocumentLineIndex.init(exact:))
            dirtyUTF16Ranges += lines.compactMap { engine.bridge.lineUTF16Range(for: $0) }
        }

        return coalescedParagraphNSRanges(for: dirtyUTF16Ranges)
    }

    public func applyCharacterEdit(
        oldUTF16Range: UTF16Range,
        replacement: String,
        newSelection: UTF16Range?
    ) -> [NSRange] {
        let oldTotalUTF16 = engine.bridge.utf16CodeUnitCount
        let oldLineCount = engine.bridge.lineCount
        let clampedOldLower = min(oldUTF16Range.lowerBound.rawValue, oldTotalUTF16)
        let clampedOldUpper = min(max(clampedOldLower, oldUTF16Range.upperBound.rawValue), oldTotalUTF16)
        guard let safeLower = UTF16CodeUnitOffset(exact: clampedOldLower),
              let safeUpper = UTF16CodeUnitOffset(exact: clampedOldUpper),
              let safeOldRange = UTF16Range(lowerBound: safeLower, upperBound: safeUpper)
        else {
            return []
        }
        // An undo can change text far from the caret, and the caret then leaves the place it was in.
        var leftByCaret: [NSRange] = []
        if let selection = activeSelection,
           selection.upperBound < safeOldRange.lowerBound || selection.lowerBound > safeOldRange.upperBound
        {
            leftByCaret = updateSelection(UTF16Range(emptyAt: safeLower))
        }
        let oldPlan = isLong(safeOldRange) ? currentPlan : plan(covering: safeOldRange)
        openStyles.textChanged(in: safeOldRange, to: replacement)
        let shapedByOldCaret = engine.textShapedByCaret(at: activeSelection)

        if let editLine = engine.bridge.lineIndex(for: safeOldRange.lowerBound)?.rawValue,
           editLine < viewportLineRange.lowerBound.rawValue || editLine > viewportLineRange.upperBound.rawValue
        {
            viewportLineRange = Self.clampedLineRange(
                lower: editLine - Self.recenterOverscanLines,
                upper: editLine + Self.recenterOverscanLines,
                lineCount: engine.bridge.lineCount
            )
        }

        guard let editResult = engine.applyEdit(
            utf16Range: safeOldRange,
            replacement: replacement,
            viewport: currentViewportUTF8Range()
        ) else {
            return []
        }
        let changedLabels = linkReferences.update(after: editResult, in: engine)

        let deltaUTF16 = replacement.utf16.count - safeOldRange.length
        let columnsBefore = tableColumnWidthsCache
        tableColumnWidthsCache = [:]
        for (rows, columns) in columnsBefore where rows.upperBound != safeOldRange.lowerBound {
            if let shifted = shift(rows, past: safeOldRange, delta: deltaUTF16) {
                tableColumnWidthsCache[shifted] = columns
            }
        }
        let changedLinks = textChanged(byDefinitionsOf: changedLabels)

        let newLineCount = engine.bridge.lineCount
        viewportLineRange = Self.clampedLineRange(
            lower: viewportLineRange.lowerBound.rawValue,
            upper: viewportLineRange.upperBound.rawValue,
            lineCount: newLineCount
        )

        let clampedSelection = clampSelection(newSelection)
        if case .at(let offset) = openTableRow {
            openTableRow = remapRange(UTF16Range(emptyAt: offset), past: safeOldRange, delta: deltaUTF16).map { .at($0.lowerBound) } ?? .none
        }
        activeSelection = clampedSelection
        openTableRow = tableRowToOpen(for: clampedSelection)
        if let sel = clampedSelection,
           let selLine = engine.bridge.lineIndex(for: sel.lowerBound)?.rawValue,
           selLine < viewportLineRange.lowerBound.rawValue || selLine > viewportLineRange.upperBound.rawValue
        {
            viewportLineRange = Self.clampedLineRange(
                lower: selLine - Self.recenterOverscanLines,
                upper: selLine + Self.recenterOverscanLines,
                lineCount: newLineCount
            )
        }

        dropWhatWasDerived()
        rebuildCurrentPlan()
        let newPlan = currentPlan

        func changes(to newPlan: ConcealmentPlan) -> [UTF16Range] {
            changedLooks(
                from: oldPlan, to: newPlan, past: safeOldRange, delta: deltaUTF16, columnsBefore: columnsBefore,
                hasOtherLineCount: oldLineCount != newLineCount
            )
        }
        var extraDirtyRanges = changedLinks + leftByCaret.compactMap(UTF16Range.init(nsRange:)).compactMap {
            remapRange($0, past: safeOldRange, delta: deltaUTF16)
        }
        // The caret has left for the place of the edit. An edit in the item itself does not change its look.
        if let shifted = shapedByOldCaret.flatMap({ shift($0, past: safeOldRange, delta: deltaUTF16) }) {
            extraDirtyRanges.append(shifted)
        }

        // Not clipped to the plan. Text further down keeps its layout, so nothing else would style it again.
        for changedBlock in editResult.changedBlockRanges {
            if let changedUTF16 = engine.bridge.utf16Range(for: changedBlock.byteRange, in: engine.buffer) {
                extraDirtyRanges.append(changedUTF16)
            }
        }

        extraDirtyRanges += changes(to: newPlan)
        if safeLower < newPlan.viewportUTF16Range.lowerBound, let line = engine.bridge.lineIndex(for: safeLower)?.rawValue {
            // An undo can bring back more lines than a plan has, and the caret is then behind the last one.
            let start = ConcealmentPlan.build(
                engine: engine,
                references: linkReferences,
                lineRange: Self.clampedLineRange(
                    lower: line - Self.recenterOverscanLines, upper: line + Self.recenterOverscanLines, lineCount: newLineCount
                ),
                selection: activeSelection,
                openTableRow: openTableRow,
                chromeMode: chromeMode
            )
            extraDirtyRanges += changes(to: start)
        }
        return coalescedParagraphNSRanges(for: extraDirtyRanges)
    }

    /// What `newPlan` shows in another way than `oldPlan` did before the edit.
    private func changedLooks(
        from oldPlan: ConcealmentPlan,
        to newPlan: ConcealmentPlan,
        past safeOldRange: UTF16Range,
        delta deltaUTF16: Int,
        columnsBefore: [UTF16Range: MeasuredTableColumns],
        hasOtherLineCount: Bool
    ) -> [UTF16Range] {
        var extraDirtyRanges: [UTF16Range] = []
        let shiftedOldConcealed = Set(
            oldPlan.concealedSpans.compactMap { shift($0.range, past: safeOldRange, delta: deltaUTF16) }
        )
        let newConcealed = Set(newPlan.concealedSpans.map(\.range))
        for range in shiftedOldConcealed where !newConcealed.contains(range) {
            if let clipped = clip(range, to: newPlan.viewportUTF16Range) {
                extraDirtyRanges.append(clipped)
            }
        }
        for range in newConcealed where !shiftedOldConcealed.contains(range) {
            extraDirtyRanges.append(range)
        }

        let shiftedOldRevealed = Set(
            oldPlan.revealedDelimiterSpans.compactMap { shift($0.ownerNodeRange, past: safeOldRange, delta: deltaUTF16) }
        )
        let newRevealed = Set(newPlan.revealedDelimiterSpans.map(\.ownerNodeRange))
        for range in shiftedOldRevealed where !newRevealed.contains(range) {
            if let clipped = clip(range, to: newPlan.viewportUTF16Range) {
                extraDirtyRanges.append(clipped)
            }
        }
        for range in newRevealed where !shiftedOldRevealed.contains(range) {
            extraDirtyRanges.append(range)
        }

        let shiftedOldMarkers = Set(
            oldPlan.hangingMarkers.compactMap { shift($0.prefixRange, past: safeOldRange, delta: deltaUTF16) }
        )
        let newMarkers = Set(newPlan.hangingMarkers.map(\.prefixRange))
        for range in shiftedOldMarkers where !newMarkers.contains(range) {
            if let clipped = clip(range, to: newPlan.viewportUTF16Range) {
                extraDirtyRanges.append(clipped)
            }
        }
        for range in newMarkers where !shiftedOldMarkers.contains(range) {
            extraDirtyRanges.append(range)
        }

        let newFencedBlocks = Set(newPlan.fencedCodeBlocks)
        var shiftedOldFencedBlocks: Set<FencedCodeBlockDescriptor> = []
        shiftedOldFencedBlocks.reserveCapacity(oldPlan.fencedCodeBlocks.count)
        for oldBlock in oldPlan.fencedCodeBlocks {
            if let shifted = shift(oldBlock, past: safeOldRange, delta: deltaUTF16) {
                shiftedOldFencedBlocks.insert(shifted)
                if !newFencedBlocks.contains(shifted),
                   let clipped = clip(shifted.fullRange, to: newPlan.viewportUTF16Range)
                {
                    extraDirtyRanges.append(clipped)
                }
            } else if let remapped = remapRange(oldBlock.fullRange, past: safeOldRange, delta: deltaUTF16),
                      let clipped = clip(remapped, to: newPlan.viewportUTF16Range)
            {
                extraDirtyRanges.append(clipped)
            }
        }
        for newBlock in newPlan.fencedCodeBlocks where !shiftedOldFencedBlocks.contains(newBlock) {
            if let clipped = clip(newBlock.fullRange, to: newPlan.viewportUTF16Range) {
                extraDirtyRanges.append(clipped)
            }
        }

        if !oldPlan.pipeTables.isEmpty || !newPlan.pipeTables.isEmpty {
            let newPipeTables = Set(newPlan.pipeTables)
            var shiftedOldPipeTables: Set<PipeTableDescriptor> = []
            shiftedOldPipeTables.reserveCapacity(oldPlan.pipeTables.count)
            for oldTable in oldPlan.pipeTables {
                if let shifted = shift(oldTable, past: safeOldRange, delta: deltaUTF16) {
                    shiftedOldPipeTables.insert(shifted)
                    if !newPipeTables.contains(shifted),
                       let clipped = clip(shifted.fullRange, to: newPlan.viewportUTF16Range)
                    {
                        extraDirtyRanges.append(clipped)
                    }
                } else if let remapped = remapRange(oldTable.fullRange, past: safeOldRange, delta: deltaUTF16),
                          let clipped = clip(remapped, to: newPlan.viewportUTF16Range)
                {
                    extraDirtyRanges.append(clipped)
                }
            }
            for newTable in newPlan.pipeTables where !shiftedOldPipeTables.contains(newTable) {
                let oldTable = oldPlan.pipeTables.first {
                    remapRange($0.fullRange, past: safeOldRange, delta: deltaUTF16)?.lowerBound == newTable.fullRange.lowerBound
                }
                let oldColumns = oldTable.flatMap(rangeOfMeasuredRows).flatMap { columnsBefore[$0] }
                let newColumns = columns(of: newTable, in: newPlan, theme: .theme(for: chromeMode))
                // Another width or alignment changes every row, and so does a new row, because it moves the stripes.
                if hasOtherLineCount
                    || oldTable?.columnAlignments != newTable.columnAlignments
                    || oldColumns?.isSame(as: newColumns) != true
                {
                    extraDirtyRanges.append(newTable.fullRange)
                } else if let clipped = clip(newTable.fullRange, to: newPlan.viewportUTF16Range) {
                    extraDirtyRanges.append(clipped)
                }
            }
        }

        if oldPlan.frontmatter != nil || newPlan.frontmatter != nil {
            var shiftedOldFrontmatter: FrontmatterDescriptor?
            if let oldFM = oldPlan.frontmatter {
                if let shifted = shift(oldFM, past: safeOldRange, delta: deltaUTF16) {
                    shiftedOldFrontmatter = shifted
                    if shifted != newPlan.frontmatter,
                       let clipped = clip(shifted.fullRange, to: newPlan.viewportUTF16Range)
                    {
                        extraDirtyRanges.append(clipped)
                    }
                } else if let remapped = remapRange(oldFM.fullRange, past: safeOldRange, delta: deltaUTF16),
                          let clipped = clip(remapped, to: newPlan.viewportUTF16Range)
                {
                    extraDirtyRanges.append(clipped)
                }
            }
            if let newFM = newPlan.frontmatter, newFM != shiftedOldFrontmatter {
                if let clipped = clip(newFM.fullRange, to: newPlan.viewportUTF16Range) {
                    extraDirtyRanges.append(clipped)
                }
            }
        }

        if !oldPlan.listItems.isEmpty || !newPlan.listItems.isEmpty {
            let newListKeys = Set(newPlan.listItems.map(ListItemDiffKey.init))
            var shiftedOldListKeys: Set<ListItemDiffKey> = []
            shiftedOldListKeys.reserveCapacity(oldPlan.listItems.count)
            for oldItem in oldPlan.listItems {
                if let shiftedPrefix = shift(oldItem.prefixRange, past: safeOldRange, delta: deltaUTF16),
                   let shiftedMarker = shift(oldItem.markerRange, past: safeOldRange, delta: deltaUTF16)
                {
                    let key = ListItemDiffKey(
                        depth: oldItem.depth,
                        markerKind: oldItem.markerKind,
                        markerRange: shiftedMarker,
                        prefixRange: shiftedPrefix,
                        isMarkerRevealed: oldItem.isMarkerRevealed,
                        hasTaskCheckbox: oldItem.hasTaskCheckbox
                    )
                    shiftedOldListKeys.insert(key)
                    if !newListKeys.contains(key),
                       let clipped = clip(shiftedPrefix, to: newPlan.viewportUTF16Range)
                    {
                        extraDirtyRanges.append(clipped)
                    }
                } else if let remapped = remapRange(oldItem.prefixRange, past: safeOldRange, delta: deltaUTF16),
                          let clipped = clip(remapped, to: newPlan.viewportUTF16Range)
                {
                    extraDirtyRanges.append(clipped)
                }
            }
            for newItem in newPlan.listItems {
                let key = ListItemDiffKey(newItem)
                if !shiftedOldListKeys.contains(key) {
                    if let clipped = clip(newItem.prefixRange, to: newPlan.viewportUTF16Range) {
                        extraDirtyRanges.append(clipped)
                    }
                }
            }
        }

        if !oldPlan.taskCheckboxes.isEmpty || !newPlan.taskCheckboxes.isEmpty {
            let newTaskKeys = Set(newPlan.taskCheckboxes.map(TaskCheckboxDiffKey.init))
            var shiftedOldTaskKeys: Set<TaskCheckboxDiffKey> = []
            shiftedOldTaskKeys.reserveCapacity(oldPlan.taskCheckboxes.count)
            for oldTask in oldPlan.taskCheckboxes {
                if let shifted = shift(TaskCheckboxDiffKey(oldTask), past: safeOldRange, delta: deltaUTF16) {
                    shiftedOldTaskKeys.insert(shifted)
                    if !newTaskKeys.contains(shifted) {
                        if let clipped = clip(shifted.markerPrefixRange, to: newPlan.viewportUTF16Range) {
                            extraDirtyRanges.append(clipped)
                        }
                        if let textRange = shifted.itemTextRange,
                           let clipped = clip(textRange, to: newPlan.viewportUTF16Range)
                        {
                            extraDirtyRanges.append(clipped)
                        }
                    }
                } else {
                    if let remapped = remapRange(oldTask.markerPrefixRange, past: safeOldRange, delta: deltaUTF16),
                       let clipped = clip(remapped, to: newPlan.viewportUTF16Range)
                    {
                        extraDirtyRanges.append(clipped)
                    }
                    if let textRange = oldTask.itemTextRange,
                       let remapped = remapRange(textRange, past: safeOldRange, delta: deltaUTF16),
                       let clipped = clip(remapped, to: newPlan.viewportUTF16Range)
                    {
                        extraDirtyRanges.append(clipped)
                    }
                }
            }
            for newTask in newPlan.taskCheckboxes {
                let key = TaskCheckboxDiffKey(newTask)
                if !shiftedOldTaskKeys.contains(key) {
                    if let clipped = clip(newTask.markerPrefixRange, to: newPlan.viewportUTF16Range) {
                        extraDirtyRanges.append(clipped)
                    }
                    if let textRange = newTask.itemTextRange,
                       let clipped = clip(textRange, to: newPlan.viewportUTF16Range)
                    {
                        extraDirtyRanges.append(clipped)
                    }
                }
            }
        }

        if !oldPlan.thematicBreaks.isEmpty || !newPlan.thematicBreaks.isEmpty {
            let newBreakKeys = Set(newPlan.thematicBreaks.map(ThematicBreakDiffKey.init))
            var shiftedOldBreakKeys: Set<ThematicBreakDiffKey> = []
            shiftedOldBreakKeys.reserveCapacity(oldPlan.thematicBreaks.count)
            for oldBreak in oldPlan.thematicBreaks {
                if let shiftedRange = shift(oldBreak.range, past: safeOldRange, delta: deltaUTF16) {
                    let key = ThematicBreakDiffKey(range: shiftedRange, isRevealed: oldBreak.isRevealed)
                    shiftedOldBreakKeys.insert(key)
                    if !newBreakKeys.contains(key),
                       let clipped = clip(shiftedRange, to: newPlan.viewportUTF16Range)
                    {
                        extraDirtyRanges.append(clipped)
                    }
                } else if let remapped = remapRange(oldBreak.range, past: safeOldRange, delta: deltaUTF16),
                          let clipped = clip(remapped, to: newPlan.viewportUTF16Range)
                {
                    extraDirtyRanges.append(clipped)
                }
            }
            for newBreak in newPlan.thematicBreaks {
                let key = ThematicBreakDiffKey(newBreak)
                if !shiftedOldBreakKeys.contains(key),
                   let clipped = clip(newBreak.range, to: newPlan.viewportUTF16Range)
                {
                    extraDirtyRanges.append(clipped)
                }
            }
        }

        let oldBlockSemanticSpans = oldPlan.semanticSpans.filter { Self.isBlockStructuralSemanticSpan($0.kind) }
        let newBlockSemanticSpans = newPlan.semanticSpans.filter { Self.isBlockStructuralSemanticSpan($0.kind) }
        let newBlockSemanticSet = Set(newBlockSemanticSpans)
        var shiftedOldBlockSemantics: Set<SemanticSpan> = []
        shiftedOldBlockSemantics.reserveCapacity(oldBlockSemanticSpans.count)
        for oldSpan in oldBlockSemanticSpans {
            if let shiftedRange = shift(oldSpan.range, past: safeOldRange, delta: deltaUTF16) {
                let shiftedSpan = SemanticSpan(range: shiftedRange, kind: oldSpan.kind)
                shiftedOldBlockSemantics.insert(shiftedSpan)
                if !newBlockSemanticSet.contains(shiftedSpan),
                   let clipped = clip(shiftedRange, to: newPlan.viewportUTF16Range)
                {
                    extraDirtyRanges.append(clipped)
                }
            } else if let remapped = remapRange(oldSpan.range, past: safeOldRange, delta: deltaUTF16),
                      let clipped = clip(remapped, to: newPlan.viewportUTF16Range)
            {
                extraDirtyRanges.append(clipped)
            }
        }
        for newSpan in newBlockSemanticSpans where !shiftedOldBlockSemantics.contains(newSpan) {
            if let clipped = clip(newSpan.range, to: newPlan.viewportUTF16Range) {
                extraDirtyRanges.append(clipped)
            }
        }

        return extraDirtyRanges
    }

    /// The text that looks different now that `labels` have a definition, or have none any more. Brackets show or hide
    /// there, also far from the edit. A finished table row shows its words without them, so its columns can change too.
    private func textChanged(byDefinitionsOf labels: Set<String>) -> [UTF16Range] {
        LinkReferenceUse.all(of: labels, in: engine).map { use in
            guard let table = use.table,
                  let measured = tableColumnWidthsCache.keys.first(where: { clip(use.text, to: $0) == use.text })
            else {
                return use.text
            }
            tableColumnWidthsCache[measured] = nil
            return table
        }
    }

    public func fragmentDecoration(
        forParagraphRange range: UTF16Range,
        theme: GalleyEditorTheme,
        containerWidth: CGFloat
    ) -> GalleyFragmentDecoration {
        let plan = plan(covering: range)
        let paragraphLine = engine.bridge.lineIndex(for: range.lowerBound) ?? .zero

        var primaryMarker: HangingMarginMarker?
        var blockquoteDepth = 0

        for marker in plan.hangingMarkers {
            if marker.line > paragraphLine {
                break
            }
            guard marker.line == paragraphLine else {
                continue
            }
            if case .blockquote(let depth) = marker.kind {
                blockquoteDepth = max(blockquoteDepth, depth)
            }
            if primaryMarker == nil {
                primaryMarker = marker
            } else if case .blockquote = primaryMarker?.kind {
                primaryMarker = marker
            }
        }

        if blockquoteDepth == 0 {
            for span in plan.semanticSpans {
                if span.range.lowerBound > range.upperBound {
                    break
                }
                if case .blockquote = span.kind,
                   intersectsParagraph(span.range, paragraph: range)
                {
                    blockquoteDepth = 1
                    break
                }
            }
        }

        var isActiveLine = false
        if let selection = activeSelection {
            if selection.isEmpty {
                isActiveLine = engine.bridge.lineIndex(for: selection.lowerBound) == paragraphLine
            } else {
                let startLine = engine.bridge.lineIndex(for: selection.lowerBound) ?? .zero
                let endOffset = selection.upperBound.advanced(by: -1) ?? selection.lowerBound
                let endLine = engine.bridge.lineIndex(for: endOffset) ?? startLine
                isActiveLine = paragraphLine >= startLine && paragraphLine <= endLine
            }
        }

        let blockSurface = resolveBlockSurface(
            paragraphLine: paragraphLine,
            in: plan,
            theme: theme,
            containerWidth: containerWidth,
            blockquoteDepth: blockquoteDepth
        )

        let isHeadingMarker: Bool
        if case .heading = primaryMarker?.kind {
            isHeadingMarker = true
        } else {
            isHeadingMarker = false
        }

        let listOrnament: ListLineOrnament?
        if blockSurface == nil && !isHeadingMarker {
            listOrnament = resolveListOrnament(paragraphLine: paragraphLine, in: plan)
        } else {
            listOrnament = nil
        }

        return GalleyFragmentDecoration(
            hangingMarker: primaryMarker,
            isActiveLine: isActiveLine,
            blockquoteDepth: blockquoteDepth,
            blockSurface: blockSurface,
            listOrnament: listOrnament,
            theme: theme,
            containerWidth: containerWidth
        )
    }

    public func pipeTableRowRenderModel(
        forLine line: DocumentLineIndex,
        theme: GalleyEditorTheme,
        containerWidth: CGFloat,
        blockquoteDepth: Int
    ) -> PipeTableRowRenderModel? {
        if !viewportLineRange.contains(line),
           let lineRange = engine.bridge.lineUTF16Range(for: line)
        {
            _ = plan(covering: lineRange)
        }
        let activePlan = currentPlan
        guard !activePlan.pipeTables.isEmpty else {
            return nil
        }

        for table in activePlan.pipeTables {
            let tableStartLine = engine.bridge.lineIndex(for: table.fullRange.lowerBound) ?? .zero
            let tableLastOffset = table.fullRange.isEmpty
                ? table.fullRange.lowerBound
                : (table.fullRange.upperBound.advanced(by: -1) ?? table.fullRange.lowerBound)
            let tableEndLine = engine.bridge.lineIndex(for: tableLastOffset) ?? tableStartLine

            if line < tableStartLine {
                break
            }
            guard line <= tableEndLine else {
                continue
            }
            return pipeTableRowRenderModel(
                forTable: table,
                line: line,
                in: activePlan,
                theme: theme,
                containerWidth: containerWidth,
                blockquoteDepth: blockquoteDepth
            )
        }
        return nil
    }

    private func pipeTableRowRenderModel(
        forTable table: PipeTableDescriptor,
        line: DocumentLineIndex,
        in plan: ConcealmentPlan,
        theme: GalleyEditorTheme,
        containerWidth: CGFloat,
        blockquoteDepth: Int
    ) -> PipeTableRowRenderModel? {
        let clampedDepth = max(0, blockquoteDepth)
        let key = PipeTableLayoutCacheKey(
            tableFullRange: table.fullRange,
            chromeMode: theme.chromeMode,
            roundedContainerWidth: Int(floor(containerWidth)),
            blockquoteDepth: clampedDepth
        )
        if let cached = pipeTableLayoutCache[key] {
            return cached.rowsByLine[line]
        }
        let snapshot = PipeTableLayoutEngine.buildSnapshot(
            table: table,
            columns: columns(of: table, in: plan, theme: theme),
            plan: plan,
            engine: engine,
            theme: theme,
            containerWidth: containerWidth,
            blockquoteDepth: clampedDepth
        )
        pipeTableLayoutCache[key] = snapshot
        return snapshot.rowsByLine[line]
    }

    private func columns(
        of table: PipeTableDescriptor,
        in plan: ConcealmentPlan,
        theme: GalleyEditorTheme
    ) -> MeasuredTableColumns {
        let rows = rangeOfMeasuredRows(in: table)
        if let measured = tableColumnWidthsCache[rows] {
            return measured
        }
        var measuring = (table: table, plan: plan)
        if clip(rows, to: plan.viewportUTF16Range) != rows,
           let first = engine.bridge.lineIndex(for: rows.lowerBound),
           let last = engine.bridge.lineIndex(for: rows.upperBound)
        {
            let wider = ConcealmentPlan.build(
                engine: engine,
                references: linkReferences,
                lineRange: first...last,
                selection: activeSelection,
                openTableRow: openTableRow,
                chromeMode: chromeMode
            )
            if let same = wider.pipeTables.first(where: { $0.fullRange == table.fullRange }) {
                measuring = (same, wider)
            }
        }
        let measured = PipeTableLayoutEngine.measureColumns(
            of: measuring.table, plan: measuring.plan, engine: engine, theme: theme
        )
        tableColumnWidthsCache[rows] = measured
        return measured
    }

    private func rangeOfMeasuredRows(in table: PipeTableDescriptor) -> UTF16Range {
        let end = table.rows.prefix(PipeTableDescriptor.measuredRowCount).last?.range.upperBound
        return end.flatMap { UTF16Range(lowerBound: table.fullRange.lowerBound, upperBound: $0) } ?? table.fullRange
    }

    private func resolveBlockSurface(
        paragraphLine: DocumentLineIndex,
        in plan: ConcealmentPlan,
        theme: GalleyEditorTheme,
        containerWidth: CGFloat,
        blockquoteDepth: Int
    ) -> BlockSurfaceChrome? {
        if let frontmatter = plan.frontmatter {
            let fmStartLine = engine.bridge.lineIndex(for: frontmatter.fullRange.lowerBound) ?? .zero
            let fmLastOffset = frontmatter.fullRange.isEmpty
                ? frontmatter.fullRange.lowerBound
                : (frontmatter.fullRange.upperBound.advanced(by: -1) ?? frontmatter.fullRange.lowerBound)
            let fmEndLine = engine.bridge.lineIndex(for: fmLastOffset) ?? fmStartLine
            if paragraphLine >= fmStartLine && paragraphLine <= fmEndLine {
                let position = Self.edgePosition(
                    line: paragraphLine,
                    firstLine: fmStartLine,
                    lastLine: fmEndLine
                )
                return .frontmatter(position: position, kind: frontmatter.kind)
            }
        }

        if let fenced = resolveFencedCodeChrome(paragraphLine: paragraphLine, in: plan) {
            return .fencedCode(fenced)
        }

        for table in plan.pipeTables {
            let tableStartLine = engine.bridge.lineIndex(for: table.fullRange.lowerBound) ?? .zero
            let tableLastOffset = table.fullRange.isEmpty
                ? table.fullRange.lowerBound
                : (table.fullRange.upperBound.advanced(by: -1) ?? table.fullRange.lowerBound)
            let tableEndLine = engine.bridge.lineIndex(for: tableLastOffset) ?? tableStartLine

            if paragraphLine < tableStartLine {
                break
            }
            guard paragraphLine <= tableEndLine else {
                continue
            }

            if let rowModel = pipeTableRowRenderModel(
                forTable: table,
                line: paragraphLine,
                in: plan,
                theme: theme,
                containerWidth: containerWidth,
                blockquoteDepth: blockquoteDepth
            ) {
                return .pipeTable(rowModel)
            }
            return nil
        }

        for thematicBreak in plan.thematicBreaks {
            if thematicBreak.line > paragraphLine {
                break
            }
            if thematicBreak.line == paragraphLine {
                return thematicBreak.isRevealed ? nil : .thematicBreak
            }
        }

        return nil
    }

    private func resolveListOrnament(
        paragraphLine: DocumentLineIndex,
        in plan: ConcealmentPlan
    ) -> ListLineOrnament? {
        var matchingTask: TaskCheckboxDescriptor?
        for task in plan.taskCheckboxes {
            if task.line > paragraphLine {
                break
            }
            if task.line == paragraphLine {
                matchingTask = task
            }
        }
        if let task = matchingTask {
            guard !task.isRevealed else {
                return nil
            }
            return .taskCheckbox(
                depth: task.depth,
                isChecked: task.isChecked,
                bracketRange: task.bracketRange,
                orderedPrefixColumns: task.orderedPrefixColumnCount
            )
        }

        var matchingItem: ListItemDescriptor?
        for item in plan.listItems {
            if item.line > paragraphLine {
                break
            }
            if item.line == paragraphLine {
                matchingItem = item
            }
        }
        if let item = matchingItem,
           !item.hasTaskCheckbox,
           !item.isMarkerRevealed,
           case .unordered(let bullet) = item.markerKind
        {
            return .unorderedBullet(depth: item.depth, bullet: bullet)
        }

        return nil
    }

    private func resolveFencedCodeChrome(
        paragraphLine: DocumentLineIndex,
        in plan: ConcealmentPlan
    ) -> FencedCodeFragmentChrome? {
        for block in plan.fencedCodeBlocks {
            let blockStartLine = engine.bridge.lineIndex(for: block.fullRange.lowerBound) ?? .zero
            let blockLastOffset = block.fullRange.isEmpty
                ? block.fullRange.lowerBound
                : (block.fullRange.upperBound.advanced(by: -1) ?? block.fullRange.lowerBound)
            let blockEndLine = engine.bridge.lineIndex(for: blockLastOffset) ?? blockStartLine

            if paragraphLine < blockStartLine {
                break
            }
            guard paragraphLine <= blockEndLine else {
                continue
            }

            switch block.chromeStyle {
            case .styledBlockChrome:
                let position = Self.edgePosition(
                    line: paragraphLine,
                    firstLine: blockStartLine,
                    lastLine: blockEndLine
                )
                return .styledCard(position: position, language: block.language)

            case .hangingDelimiters:
                guard let contentRange = block.contentRange, !contentRange.isEmpty else {
                    return nil
                }
                let contentFirstLine = engine.bridge.lineIndex(for: contentRange.lowerBound) ?? blockStartLine
                let contentLastOffset = contentRange.upperBound.advanced(by: -1) ?? contentRange.lowerBound
                let contentLastLine = engine.bridge.lineIndex(for: contentLastOffset) ?? contentFirstLine
                guard paragraphLine >= contentFirstLine && paragraphLine <= contentLastLine else {
                    return nil
                }
                let position = Self.edgePosition(
                    line: paragraphLine,
                    firstLine: contentFirstLine,
                    lastLine: contentLastLine
                )
                return .hangingContent(position: position, language: block.language)
            }
        }
        return nil
    }

    private var viewportUTF16LowerBound: UTF16CodeUnitOffset {
        currentPlan.viewportUTF16Range.lowerBound
    }

    private var viewportUTF16UpperBound: UTF16CodeUnitOffset {
        currentPlan.viewportUTF16Range.upperBound
    }

    /// Call this when the text, the caret or the mode has changed.
    private func dropWhatWasDerived() {
        cachedFullAccessibilityProjection = nil
        cachedFullAccessibilitySelection = nil
        cachedFullAccessibilityChromeMode = nil
    }

    private func rebuildCurrentPlan() {
        pipeTableLayoutCache.removeAll(keepingCapacity: true)
        currentPlan = ConcealmentPlan.build(
            engine: engine,
            references: linkReferences,
            lineRange: viewportLineRange,
            selection: activeSelection,
            openTableRow: openTableRow,
            chromeMode: chromeMode
        )
    }

    private func finishedRows(in plan: ConcealmentPlan) -> Set<DocumentLineIndex> {
        Set(plan.pipeTables.lazy.flatMap(\.rows).filter { !$0.isActive }.map(\.line))
    }

    /// A caret opens its row, and so does a match, because the row may hide it. That row stays open while
    /// some of it is selected.
    private func tableRowToOpen(for selection: UTF16Range?, isMatch: Bool = false) -> OpenTableRow {
        guard !isSelectingWithMouse else {
            return openTableRow
        }
        guard let selection else {
            return .none
        }
        if selection.isEmpty || isMatch {
            return .at(selection.lowerBound)
        }
        guard case .at(let offset) = openTableRow,
              let row = engine.bridge.lineIndex(for: offset).flatMap({ engine.bridge.lineUTF16Range(for: $0) }),
              selection.lowerBound <= row.upperBound, row.lowerBound <= selection.upperBound
        else {
            return .none
        }
        return openTableRow
    }

    private func clampSelection(_ selection: UTF16Range?) -> UTF16Range? {
        guard let selection else {
            return nil
        }
        let maxOffset = engine.bridge.utf16CodeUnitCount
        let lower = min(selection.lowerBound.rawValue, maxOffset)
        let upper = min(max(lower, selection.upperBound.rawValue), maxOffset)
        guard let low = UTF16CodeUnitOffset(exact: lower),
              let high = UTF16CodeUnitOffset(exact: upper)
        else {
            return .zero
        }
        return UTF16Range(lowerBound: low, upperBound: high)
    }

    private func currentViewportUTF8Range() -> UTF8ByteRange {
        guard !engine.buffer.isEmpty else {
            return .zero
        }
        let maxLine = max(0, engine.bridge.lineCount - 1)
        let lowIdx = DocumentLineIndex(exact: min(viewportLineRange.lowerBound.rawValue, maxLine)) ?? .zero
        let highIdx = DocumentLineIndex(exact: min(viewportLineRange.upperBound.rawValue, maxLine)) ?? lowIdx
        guard let lowRange = engine.bridge.lineUTF8Range(for: lowIdx),
              let highRange = engine.bridge.lineUTF8Range(for: highIdx)
        else {
            return .zero
        }
        return UTF8ByteRange(lowerBound: lowRange.lowerBound, upperBound: highRange.upperBound) ?? lowRange
    }

    /// The caret, or the end of a selection that stays in one line.
    var caretInActiveLine: Int? {
        guard let selection = activeSelection,
              engine.bridge.lineIndex(for: selection.lowerBound) == engine.bridge.lineIndex(for: selection.upperBound)
        else {
            return nil
        }
        return selection.upperBound.rawValue
    }

    private func hasHangingMarker(on line: DocumentLineIndex, in plan: ConcealmentPlan) -> Bool {
        var low = 0
        var high = plan.hangingMarkers.count
        while low < high {
            let mid = low + (high - low) / 2
            let candidate = plan.hangingMarkers[mid].line
            if candidate < line {
                low = mid + 1
            } else if candidate > line {
                high = mid
            } else {
                return true
            }
        }
        return false
    }

    private func coalescedParagraphNSRanges(for utf16Ranges: [UTF16Range]) -> [NSRange] {
        guard !utf16Ranges.isEmpty else {
            return []
        }
        let totalUTF16 = engine.bridge.utf16CodeUnitCount
        guard totalUTF16 > 0 else {
            return []
        }

        var lineBounds: [ClosedRange<Int>] = []
        lineBounds.reserveCapacity(utf16Ranges.count)

        let maxLine = max(0, engine.bridge.lineCount - 1)
        for range in utf16Ranges {
            let clampedLow = min(range.lowerBound.rawValue, totalUTF16)
            let clampedHigh = min(max(clampedLow, range.upperBound.rawValue), totalUTF16)
            let startOffset = UTF16CodeUnitOffset(exact: clampedLow) ?? .zero
            let endOffsetRaw = clampedHigh > clampedLow ? (clampedHigh - 1) : clampedLow
            let endOffset = UTF16CodeUnitOffset(exact: endOffsetRaw) ?? startOffset

            let startLine = min(engine.bridge.lineIndex(for: startOffset)?.rawValue ?? 0, maxLine)
            let endLine = min(max(startLine, engine.bridge.lineIndex(for: endOffset)?.rawValue ?? startLine), maxLine)
            lineBounds.append(startLine...endLine)
        }

        lineBounds.sort { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound {
                return lhs.lowerBound < rhs.lowerBound
            }
            return lhs.upperBound < rhs.upperBound
        }

        var mergedLines: [ClosedRange<Int>] = []
        mergedLines.reserveCapacity(lineBounds.count)
        for span in lineBounds {
            if let last = mergedLines.last, span.lowerBound <= last.upperBound + 1 {
                mergedLines[mergedLines.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                mergedLines.append(span)
            }
        }

        var result: [NSRange] = []
        result.reserveCapacity(mergedLines.count)
        for lines in mergedLines {
            guard let firstIdx = DocumentLineIndex(exact: lines.lowerBound),
                  let lastIdx = DocumentLineIndex(exact: lines.upperBound),
                  let firstRange = engine.bridge.lineUTF16Range(for: firstIdx),
                  let lastRange = engine.bridge.lineUTF16Range(for: lastIdx)
            else {
                continue
            }
            let loc = min(firstRange.lowerBound.rawValue, totalUTF16)
            let end = min(lastRange.upperBound.rawValue, totalUTF16)
            let length = end - loc
            if length > 0 {
                result.append(NSRange(location: loc, length: length))
            }
        }
        return result
    }

    private func shift(_ range: UTF16Range, past editRange: UTF16Range, delta: Int) -> UTF16Range? {
        if range.upperBound <= editRange.lowerBound {
            return range
        }
        if range.lowerBound >= editRange.upperBound {
            guard let low = range.lowerBound.advanced(by: delta),
                  let high = range.upperBound.advanced(by: delta)
            else {
                return nil
            }
            return UTF16Range(lowerBound: low, upperBound: high)
        }
        return nil
    }

    private func shift(
        _ block: FencedCodeBlockDescriptor,
        past editRange: UTF16Range,
        delta: Int
    ) -> FencedCodeBlockDescriptor? {
        guard let fullRange = shift(block.fullRange, past: editRange, delta: delta),
              let openingDelimiterRange = shift(block.openingDelimiterRange, past: editRange, delta: delta)
        else {
            return nil
        }

        let infoStringRange: UTF16Range?
        if let oldInfo = block.infoStringRange {
            guard let shiftedInfo = shift(oldInfo, past: editRange, delta: delta) else {
                return nil
            }
            infoStringRange = shiftedInfo
        } else {
            infoStringRange = nil
        }

        let contentRange: UTF16Range?
        if let oldContent = block.contentRange {
            guard let shiftedContent = shift(oldContent, past: editRange, delta: delta) else {
                return nil
            }
            contentRange = shiftedContent
        } else {
            contentRange = nil
        }

        let closingDelimiterRange: UTF16Range?
        if let oldClose = block.closingDelimiterRange {
            guard let shiftedClose = shift(oldClose, past: editRange, delta: delta) else {
                return nil
            }
            closingDelimiterRange = shiftedClose
        } else {
            closingDelimiterRange = nil
        }

        return FencedCodeBlockDescriptor(
            chromeStyle: block.chromeStyle,
            fullRange: fullRange,
            openingDelimiterRange: openingDelimiterRange,
            infoStringRange: infoStringRange,
            language: block.language,
            contentRange: contentRange,
            closingDelimiterRange: closingDelimiterRange
        )
    }

    private func remapRange(_ range: UTF16Range, past editRange: UTF16Range, delta: Int) -> UTF16Range? {
        let newEditUpper = max(editRange.lowerBound.rawValue, editRange.upperBound.rawValue + delta)
        let mappedLower: Int
        if range.lowerBound <= editRange.lowerBound {
            mappedLower = range.lowerBound.rawValue
        } else if range.lowerBound >= editRange.upperBound {
            mappedLower = range.lowerBound.rawValue + delta
        } else {
            mappedLower = editRange.lowerBound.rawValue
        }

        let mappedUpper: Int
        if range.upperBound <= editRange.lowerBound {
            mappedUpper = range.upperBound.rawValue
        } else if range.upperBound >= editRange.upperBound {
            mappedUpper = range.upperBound.rawValue + delta
        } else {
            mappedUpper = newEditUpper
        }

        let safeLower = max(0, mappedLower)
        let safeUpper = max(safeLower, mappedUpper)
        guard let low = UTF16CodeUnitOffset(exact: safeLower),
              let high = UTF16CodeUnitOffset(exact: safeUpper)
        else {
            return nil
        }
        return UTF16Range(lowerBound: low, upperBound: high)
    }

    private struct ListItemDiffKey: Hashable {
        let depth: Int
        let markerKind: ListMarkerKind
        let markerRange: UTF16Range
        let prefixRange: UTF16Range
        let isMarkerRevealed: Bool
        let hasTaskCheckbox: Bool

        init(
            depth: Int,
            markerKind: ListMarkerKind,
            markerRange: UTF16Range,
            prefixRange: UTF16Range,
            isMarkerRevealed: Bool,
            hasTaskCheckbox: Bool
        ) {
            self.depth = depth
            self.markerKind = markerKind
            self.markerRange = markerRange
            self.prefixRange = prefixRange
            self.isMarkerRevealed = isMarkerRevealed
            self.hasTaskCheckbox = hasTaskCheckbox
        }

        init(_ descriptor: ListItemDescriptor) {
            self.depth = descriptor.depth
            self.markerKind = descriptor.markerKind
            self.markerRange = descriptor.markerRange
            self.prefixRange = descriptor.prefixRange
            self.isMarkerRevealed = descriptor.isMarkerRevealed
            self.hasTaskCheckbox = descriptor.hasTaskCheckbox
        }
    }

    private struct TaskCheckboxDiffKey: Hashable {
        let depth: Int
        let isChecked: Bool
        let bracketRange: UTF16Range
        let markerPrefixRange: UTF16Range
        let itemTextRange: UTF16Range?
        let isRevealed: Bool
        let isOrderedList: Bool
        let orderedPrefixColumnCount: Int

        init(
            depth: Int,
            isChecked: Bool,
            bracketRange: UTF16Range,
            markerPrefixRange: UTF16Range,
            itemTextRange: UTF16Range?,
            isRevealed: Bool,
            isOrderedList: Bool,
            orderedPrefixColumnCount: Int
        ) {
            self.depth = depth
            self.isChecked = isChecked
            self.bracketRange = bracketRange
            self.markerPrefixRange = markerPrefixRange
            self.itemTextRange = itemTextRange
            self.isRevealed = isRevealed
            self.isOrderedList = isOrderedList
            self.orderedPrefixColumnCount = orderedPrefixColumnCount
        }

        init(_ descriptor: TaskCheckboxDescriptor) {
            self.depth = descriptor.depth
            self.isChecked = descriptor.isChecked
            self.bracketRange = descriptor.bracketRange
            self.markerPrefixRange = descriptor.markerPrefixRange
            self.itemTextRange = descriptor.itemTextRange
            self.isRevealed = descriptor.isRevealed
            self.isOrderedList = descriptor.isOrderedList
            self.orderedPrefixColumnCount = descriptor.orderedPrefixColumnCount
        }
    }

    private struct ThematicBreakDiffKey: Hashable {
        let range: UTF16Range
        let isRevealed: Bool

        init(range: UTF16Range, isRevealed: Bool) {
            self.range = range
            self.isRevealed = isRevealed
        }

        init(_ descriptor: ThematicBreakDescriptor) {
            self.range = descriptor.range
            self.isRevealed = descriptor.isRevealed
        }
    }

    private func shift(
        _ table: PipeTableDescriptor,
        past editRange: UTF16Range,
        delta: Int
    ) -> PipeTableDescriptor? {
        guard let fullRange = shift(table.fullRange, past: editRange, delta: delta),
              let headerRowRange = shift(table.headerRowRange, past: editRange, delta: delta)
        else {
            return nil
        }

        let delimiterRowRange: UTF16Range?
        if let oldDelimiter = table.delimiterRowRange {
            guard let shiftedDelimiter = shift(oldDelimiter, past: editRange, delta: delta) else {
                return nil
            }
            delimiterRowRange = shiftedDelimiter
        } else {
            delimiterRowRange = nil
        }

        var shiftedPipes: [UTF16Range] = []
        shiftedPipes.reserveCapacity(table.pipeDelimiterRanges.count)
        for pipe in table.pipeDelimiterRanges {
            guard let shiftedPipe = shift(pipe, past: editRange, delta: delta) else {
                return nil
            }
            shiftedPipes.append(shiftedPipe)
        }

        var shiftedRows: [PipeTableRowDescriptor] = []
        shiftedRows.reserveCapacity(table.rows.count)
        for row in table.rows {
            guard let shiftedRowRange = shift(row.range, past: editRange, delta: delta) else {
                return nil
            }
            var shiftedCells: [PipeTableCellDescriptor] = []
            shiftedCells.reserveCapacity(row.cells.count)
            for cell in row.cells {
                guard let shiftedRaw = shift(cell.rawRange, past: editRange, delta: delta),
                      let shiftedContent = shift(cell.contentRange, past: editRange, delta: delta)
                else {
                    return nil
                }
                shiftedCells.append(
                    PipeTableCellDescriptor(rawRange: shiftedRaw, contentRange: shiftedContent)
                )
            }
            shiftedRows.append(
                PipeTableRowDescriptor(
                    line: row.line,
                    kind: row.kind,
                    range: shiftedRowRange,
                    cells: shiftedCells,
                    isActive: row.isActive
                )
            )
        }

        return PipeTableDescriptor(
            fullRange: fullRange,
            headerRowRange: headerRowRange,
            delimiterRowRange: delimiterRowRange,
            pipeDelimiterRanges: shiftedPipes,
            columnAlignments: table.columnAlignments,
            rows: shiftedRows
        )
    }

    private func shift(
        _ frontmatter: FrontmatterDescriptor,
        past editRange: UTF16Range,
        delta: Int
    ) -> FrontmatterDescriptor? {
        guard let fullRange = shift(frontmatter.fullRange, past: editRange, delta: delta),
              let openingFenceRange = shift(frontmatter.openingFenceRange, past: editRange, delta: delta)
        else {
            return nil
        }

        let closingFenceRange: UTF16Range?
        if let oldClose = frontmatter.closingFenceRange {
            guard let shiftedClose = shift(oldClose, past: editRange, delta: delta) else {
                return nil
            }
            closingFenceRange = shiftedClose
        } else {
            closingFenceRange = nil
        }

        var shiftedKeys: [UTF16Range] = []
        shiftedKeys.reserveCapacity(frontmatter.keyRanges.count)
        for key in frontmatter.keyRanges {
            guard let shiftedKey = shift(key, past: editRange, delta: delta) else {
                return nil
            }
            shiftedKeys.append(shiftedKey)
        }

        return FrontmatterDescriptor(
            kind: frontmatter.kind,
            fullRange: fullRange,
            openingFenceRange: openingFenceRange,
            closingFenceRange: closingFenceRange,
            keyRanges: shiftedKeys
        )
    }

    private func shift(
        _ task: TaskCheckboxDiffKey,
        past editRange: UTF16Range,
        delta: Int
    ) -> TaskCheckboxDiffKey? {
        guard let bracketRange = shift(task.bracketRange, past: editRange, delta: delta),
              let markerPrefixRange = shift(task.markerPrefixRange, past: editRange, delta: delta)
        else {
            return nil
        }

        let itemTextRange: UTF16Range?
        if let oldText = task.itemTextRange {
            guard let shiftedText = shift(oldText, past: editRange, delta: delta) else {
                return nil
            }
            itemTextRange = shiftedText
        } else {
            itemTextRange = nil
        }

        return TaskCheckboxDiffKey(
            depth: task.depth,
            isChecked: task.isChecked,
            bracketRange: bracketRange,
            markerPrefixRange: markerPrefixRange,
            itemTextRange: itemTextRange,
            isRevealed: task.isRevealed,
            isOrderedList: task.isOrderedList,
            orderedPrefixColumnCount: task.orderedPrefixColumnCount
        )
    }

    private static func isBlockStructuralSemanticSpan(_ kind: SemanticSpanKind) -> Bool {
        switch kind {
        case .heading, .headingUnderline, .blockquote,
             .orderedListMarker, .completedTaskItem,
             .pipeTableHeader, .pipeTableDelimiterRow, .pipeTablePipe,
             .frontmatterFence, .frontmatterKey:
            return true
        case .emphasis, .strongEmphasis, .strikethrough, .codeSpan, .link, .image,
             .fencedCodeBlock, .fencedCodeDelimiter, .fencedCodeContent:
            return false
        }
    }

    private func clip(_ range: UTF16Range, to bounds: UTF16Range) -> UTF16Range? {
        let low = max(range.lowerBound, bounds.lowerBound)
        let high = min(range.upperBound, bounds.upperBound)
        guard low <= high else {
            return nil
        }
        return UTF16Range(lowerBound: low, upperBound: high)
    }

    private func intersectsParagraph(_ span: UTF16Range, paragraph: UTF16Range) -> Bool {
        if paragraph.isEmpty {
            return span.lowerBound <= paragraph.lowerBound && paragraph.lowerBound <= span.upperBound
        }
        return span.lowerBound < paragraph.upperBound && span.upperBound > paragraph.lowerBound
    }

    private static func edgePosition(
        line: DocumentLineIndex,
        firstLine: DocumentLineIndex,
        lastLine: DocumentLineIndex
    ) -> BlockEdgePosition {
        if firstLine == lastLine {
            return .single
        }
        if line == firstLine {
            return .first
        }
        if line == lastLine {
            return .last
        }
        return .middle
    }

    private static func clampedLineRange(
        lower: Int,
        upper: Int,
        lineCount: Int
    ) -> ClosedRange<DocumentLineIndex> {
        let maxLine = max(0, lineCount - 1)
        let clampedLow = min(max(0, lower), maxLine)
        let clampedHigh = min(max(clampedLow, upper), maxLine)
        let lowIndex = DocumentLineIndex(exact: clampedLow) ?? .zero
        let highIndex = DocumentLineIndex(exact: clampedHigh) ?? lowIndex
        return lowIndex...highIndex
    }
}

private extension HangingMarginMarker {
    /// Only the first line of code can be longer than the margin.
    var followsTheCaret: Bool {
        if case .fencedCodeOpening = kind {
            return true
        }
        return false
    }
}
