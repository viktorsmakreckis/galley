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
    public private(set) var metadata: DocumentMetadata
    public var chromeMode: EditorChromeMode {
        didSet {
            guard chromeMode != oldValue else {
                return
            }
            invalidateAccessibilityCache()
            rebuildCurrentPlan()
        }
    }
    public private(set) var activeSelection: UTF16Range?
    public private(set) var viewportLineRange: ClosedRange<DocumentLineIndex>
    public private(set) var currentPlan: ConcealmentPlan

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
        self.chromeMode = chromeMode
        self.activeSelection = initialSelection
        self.viewportLineRange = initialLines
        self.currentPlan = ConcealmentPlan.build(
            engine: initialEngine,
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
        self.metadata = metadata
        activeSelection = .zero
        viewportLineRange = Self.clampedLineRange(
            lower: 0,
            upper: Self.initialViewportLines,
            lineCount: engine.bridge.lineCount
        )
        invalidateAccessibilityCache()
        rebuildCurrentPlan()
    }

    public func accessibilityProseProjection() -> StrippedProseProjection {
        let totalUTF16 = engine.bridge.utf16CodeUnitCount
        if currentPlan.viewportUTF16Range.lowerBound == .zero,
           currentPlan.viewportUTF16Range.upperBound.rawValue == totalUTF16
        {
            return currentPlan.strippedProse
        }

        if let cached = cachedFullAccessibilityProjection,
           cachedFullAccessibilitySelection == activeSelection,
           cachedFullAccessibilityChromeMode == chromeMode
        {
            return cached
        }

        let fullPlan = ConcealmentPlan.build(
            engine: engine,
            viewport: nil,
            selection: activeSelection,
            chromeMode: chromeMode
        )
        cachedFullAccessibilityProjection = fullPlan.strippedProse
        cachedFullAccessibilitySelection = activeSelection
        cachedFullAccessibilityChromeMode = chromeMode
        return fullPlan.strippedProse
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

    public func updateViewportLines(_ visibleRange: ClosedRange<DocumentLineIndex>) {
        let lineCount = engine.bridge.lineCount
        let maxLine = max(0, lineCount - 1)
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

    public func updateSelection(_ selection: UTF16Range?) -> [NSRange] {
        let clampedSelection = clampSelection(selection)
        if clampedSelection == activeSelection {
            return []
        }

        let oldSelection = activeSelection
        let oldPlan = currentPlan
        activeSelection = clampedSelection
        invalidateAccessibilityCache()

        if let sel = clampedSelection,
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

        if oldPlan.revealedDelimiterSpans != newPlan.revealedDelimiterSpans {
            let oldRevealed = Set(oldPlan.revealedDelimiterSpans)
            let newRevealed = Set(newPlan.revealedDelimiterSpans)

            for span in oldRevealed where !newRevealed.contains(span) {
                dirtyUTF16Ranges.append(span.ownerNodeRange)
            }
            for span in newRevealed where !oldRevealed.contains(span) {
                dirtyUTF16Ranges.append(span.ownerNodeRange)
            }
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
        }

        return coalescedParagraphNSRanges(for: dirtyUTF16Ranges)
    }

    public func applyCharacterEdit(
        oldUTF16Range: UTF16Range,
        replacement: String,
        newSelection: UTF16Range?
    ) -> [NSRange] {
        let oldPlan = currentPlan
        let oldTotalUTF16 = engine.bridge.utf16CodeUnitCount
        let clampedOldLower = min(oldUTF16Range.lowerBound.rawValue, oldTotalUTF16)
        let clampedOldUpper = min(max(clampedOldLower, oldUTF16Range.upperBound.rawValue), oldTotalUTF16)
        guard let safeLower = UTF16CodeUnitOffset(exact: clampedOldLower),
              let safeUpper = UTF16CodeUnitOffset(exact: clampedOldUpper),
              let safeOldRange = UTF16Range(lowerBound: safeLower, upperBound: safeUpper)
        else {
            return []
        }

        if let editLine = engine.bridge.lineIndex(for: safeOldRange.lowerBound)?.rawValue,
           editLine < viewportLineRange.lowerBound.rawValue || editLine > viewportLineRange.upperBound.rawValue
        {
            viewportLineRange = Self.clampedLineRange(
                lower: editLine - Self.recenterOverscanLines,
                upper: editLine + Self.recenterOverscanLines,
                lineCount: engine.bridge.lineCount
            )
        }

        let viewportUTF8 = currentViewportUTF8Range(paddingBytes: replacement.utf8.count + 256)
        guard let editResult = engine.applyEdit(
            utf16Range: safeOldRange,
            replacement: replacement,
            viewport: viewportUTF8
        ) else {
            return []
        }

        let newLineCount = engine.bridge.lineCount
        viewportLineRange = Self.clampedLineRange(
            lower: viewportLineRange.lowerBound.rawValue,
            upper: viewportLineRange.upperBound.rawValue,
            lineCount: newLineCount
        )

        let clampedSelection = clampSelection(newSelection)
        activeSelection = clampedSelection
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

        invalidateAccessibilityCache()
        rebuildCurrentPlan()
        let newPlan = currentPlan

        let deltaUTF16 = replacement.utf16.count - safeOldRange.length
        var extraDirtyRanges: [UTF16Range] = []

        for changedBlock in editResult.changedBlockRanges {
            if let changedUTF16 = engine.bridge.utf16Range(for: changedBlock.byteRange, in: engine.buffer),
               let clipped = clip(changedUTF16, to: newPlan.viewportUTF16Range)
            {
                extraDirtyRanges.append(clipped)
            }
        }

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

        return coalescedParagraphNSRanges(for: extraDirtyRanges)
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

        let fencedCodeChrome = resolveFencedCodeChrome(
            paragraphLine: paragraphLine,
            in: plan
        )

        return GalleyFragmentDecoration(
            hangingMarker: primaryMarker,
            isActiveLine: isActiveLine,
            blockquoteDepth: blockquoteDepth,
            fencedCodeChrome: fencedCodeChrome,
            theme: theme,
            containerWidth: containerWidth
        )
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

    private func invalidateAccessibilityCache() {
        cachedFullAccessibilityProjection = nil
        cachedFullAccessibilitySelection = nil
        cachedFullAccessibilityChromeMode = nil
    }

    private func rebuildCurrentPlan() {
        currentPlan = ConcealmentPlan.build(
            engine: engine,
            lineRange: viewportLineRange,
            selection: activeSelection,
            chromeMode: chromeMode
        )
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

    private func currentViewportUTF8Range(paddingBytes: Int) -> UTF8ByteRange {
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
        let paddedEnd = UTF8ByteOffset(exact: highRange.upperBound.rawValue + max(0, paddingBytes)) ?? highRange.upperBound
        return UTF8ByteRange(lowerBound: lowRange.lowerBound, upperBound: paddedEnd) ?? lowRange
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

    private static func isBlockStructuralSemanticSpan(_ kind: SemanticSpanKind) -> Bool {
        switch kind {
        case .heading, .headingUnderline, .blockquote:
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
