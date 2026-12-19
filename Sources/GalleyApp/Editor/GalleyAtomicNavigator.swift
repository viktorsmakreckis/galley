import AppKit
import GalleyCore

@MainActor
public struct GalleyAtomicNavigator {
    public init() {}

    public func resolveDestination(
        from currentSelection: NSRange,
        direction: CursorStepDirection,
        extending: Bool,
        granularity: NSTextSelectionNavigation.Destination = .character,
        in textLayoutManager: NSTextLayoutManager,
        documentState: EditorDocumentState,
        anchorOffset: Int? = nil
    ) -> NSRange {
        guard let contentManager = textLayoutManager.textContentManager else {
            return currentSelection
        }

        let docRange = contentManager.documentRange
        let totalUTF16 = contentManager.offset(from: docRange.location, to: docRange.endLocation)
        guard totalUTF16 >= 0, totalUTF16 != NSNotFound else {
            return currentSelection
        }

        let clampedLoc = min(max(0, currentSelection.location), totalUTF16)
        let clampedEnd = min(max(clampedLoc, NSMaxRange(currentSelection)), totalUTF16)
        let clampedSelection = NSRange(location: clampedLoc, length: clampedEnd - clampedLoc)

        if !extending && clampedSelection.length > 0 {
            let collapsed = direction == .forward ? clampedEnd : clampedLoc
            let snapped = snapOffset(
                collapsed,
                direction: direction,
                totalUTF16: totalUTF16,
                documentState: documentState
            )
            return NSRange(location: snapped, length: 0)
        }

        let anchor: Int
        let head: Int
        if extending {
            if let explicitAnchor = anchorOffset {
                anchor = min(max(0, explicitAnchor), totalUTF16)
                head = (anchor == clampedLoc) ? clampedEnd : clampedLoc
            } else if clampedSelection.length == 0 {
                anchor = clampedLoc
                head = clampedLoc
            } else if direction == .forward {
                anchor = clampedLoc
                head = clampedEnd
            } else {
                anchor = clampedEnd
                head = clampedLoc
            }
        } else {
            anchor = clampedLoc
            head = clampedLoc
        }

        let proposedHead = stepHead(
            from: head,
            direction: direction,
            granularity: granularity,
            totalUTF16: totalUTF16,
            textLayoutManager: textLayoutManager,
            contentManager: contentManager,
            documentState: documentState
        )

        let snappedHead = snapOffset(
            proposedHead,
            direction: direction,
            totalUTF16: totalUTF16,
            documentState: documentState
        )

        if extending {
            let lower = min(anchor, snappedHead)
            let upper = max(anchor, snappedHead)
            return NSRange(location: lower, length: upper - lower)
        }
        return NSRange(location: snappedHead, length: 0)
    }

    private func stepHead(
        from head: Int,
        direction: CursorStepDirection,
        granularity: NSTextSelectionNavigation.Destination,
        totalUTF16: Int,
        textLayoutManager: NSTextLayoutManager,
        contentManager: NSTextContentManager,
        documentState: EditorDocumentState
    ) -> Int {
        if direction == .backward && head == 0 {
            return 0
        }
        if direction == .forward && head >= totalUTF16 {
            return totalUTF16
        }

        let docStart = contentManager.documentRange.location
        guard let headLocation = contentManager.location(docStart, offsetBy: head) else {
            return head
        }

        let ensureEnd = contentManager.location(docStart, offsetBy: min(totalUTF16, head + 1)) ?? headLocation
        let ensureStart = contentManager.location(docStart, offsetBy: max(0, head - 1)) ?? headLocation
        if let ensureRange = NSTextRange(location: ensureStart, end: ensureEnd) {
            textLayoutManager.ensureLayout(for: ensureRange)
        }

        let affinity: NSTextSelection.Affinity = direction == .forward ? .downstream : .upstream
        let selection = NSTextSelection(headLocation, affinity: affinity)
        let navDirection: NSTextSelectionNavigation.Direction = direction == .forward ? .forward : .backward

        if let destination = textLayoutManager.textSelectionNavigation.destinationSelection(
            for: selection,
            direction: navDirection,
            destination: granularity,
            extending: false,
            confined: false
        ),
            let destLocation = destination.textRanges.first?.location
        {
            let offset = contentManager.offset(from: docStart, to: destLocation)
            if offset != NSNotFound && offset >= 0 && offset <= totalUTF16 && offset != head {
                return offset
            }
        }

        return fallbackGraphemeStep(
            from: head,
            direction: direction,
            totalUTF16: totalUTF16,
            contentManager: contentManager,
            documentState: documentState
        )
    }

    private func fallbackGraphemeStep(
        from head: Int,
        direction: CursorStepDirection,
        totalUTF16: Int,
        contentManager: NSTextContentManager,
        documentState: EditorDocumentState
    ) -> Int {
        let backingText: String
        if let contentStorage = contentManager as? NSTextContentStorage,
           let textStorage = contentStorage.textStorage
        {
            backingText = textStorage.string
        } else {
            let buffer = documentState.engine.buffer
            backingText = buffer.string(in: buffer.fullRange) ?? ""
        }

        let utf16 = backingText.utf16
        let clamped = min(max(0, head), utf16.count)
        let utf16Idx = utf16.index(utf16.startIndex, offsetBy: clamped)

        switch direction {
        case .forward:
            guard clamped < totalUTF16 else {
                return totalUTF16
            }
            if let charIdx = utf16Idx.samePosition(in: backingText), charIdx < backingText.endIndex {
                let nextChar = backingText.index(after: charIdx)
                return utf16.distance(from: utf16.startIndex, to: nextChar.samePosition(in: utf16) ?? utf16.endIndex)
            }
            return min(totalUTF16, clamped + 1)

        case .backward:
            guard clamped > 0 else {
                return 0
            }
            if let charIdx = utf16Idx.samePosition(in: backingText), charIdx > backingText.startIndex {
                let prevChar = backingText.index(before: charIdx)
                return utf16.distance(from: utf16.startIndex, to: prevChar.samePosition(in: utf16) ?? utf16.startIndex)
            }
            return max(0, clamped - 1)
        }
    }

    private func snapOffset(
        _ proposed: Int,
        direction: CursorStepDirection,
        totalUTF16: Int,
        documentState: EditorDocumentState
    ) -> Int {
        var current = min(max(0, proposed), totalUTF16)

        for _ in 0..<8 {
            guard let offset = UTF16CodeUnitOffset(exact: current) else {
                break
            }
            let plan = documentState.plan(covering: UTF16Range(emptyAt: offset))
            var next = plan.resolveAtomicStep(proposed: offset, direction: direction).rawValue

            if let nextOffset = UTF16CodeUnitOffset(exact: next),
               let marker = hangingMarkerStrictlyContaining(nextOffset, in: plan)
            {
                next = direction == .forward
                    ? marker.prefixRange.upperBound.rawValue
                    : marker.prefixRange.lowerBound.rawValue
            }

            next = min(max(0, next), totalUTF16)
            if next == current {
                break
            }
            current = next
        }

        return current
    }

    private func hangingMarkerStrictlyContaining(
        _ offset: UTF16CodeUnitOffset,
        in plan: ConcealmentPlan
    ) -> HangingMarginMarker? {
        var low = 0
        var high = plan.hangingMarkers.count
        while low < high {
            let mid = low + (high - low) / 2
            let candidate = plan.hangingMarkers[mid]
            if candidate.prefixRange.upperBound <= offset {
                low = mid + 1
            } else if candidate.prefixRange.lowerBound >= offset {
                high = mid
            } else {
                return candidate
            }
        }
        return nil
    }
}
