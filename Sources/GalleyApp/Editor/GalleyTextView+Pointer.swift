import AppKit
import GalleyCore

/// What a click acts on instead of placing the caret.
enum PointerTarget: Equatable {
    case link(ResolvedLink)
    case taskCheckbox(TaskCheckboxHitTarget)
}

extension GalleyTextView {
    func pointerTarget(atWindowPoint windowPoint: NSPoint, modifiers: NSEvent.ModifierFlags) -> PointerTarget? {
        guard !hasMarkedText() else {
            return nil
        }
        let point = convert(windowPoint, from: nil)
        switch modifiers.intersection(KeyEventTranslator.relevantModifiers) {
        case .command:
            return link(atViewPoint: point).map(PointerTarget.link)
        case []:
            return taskCheckbox(atViewPoint: point).map(PointerTarget.taskCheckbox)
        default:
            return nil
        }
    }

    /// The link whose drawn text is under `viewPoint`. The blank space after a line that ends in a
    /// link is not the link.
    func link(atViewPoint viewPoint: NSPoint) -> ResolvedLink? {
        let point = containerPoint(for: viewPoint)
        guard let fragment = galleyTextLayoutManager.textLayoutFragment(for: point) as? GalleyLayoutFragment else {
            return nil
        }
        if fragment.isRenderedTableRow {
            return fragment.renderedTableTextUTF16Offset(atContainerPoint: point)
                .flatMap(documentState.link(atUTF16Offset:))
        }

        let frame = fragment.layoutFragmentFrame
        let localPoint = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        let line = fragment.textLineFragments.first { $0.typographicBounds.contains(localPoint) }
        guard let line, let paragraph = fragment.textElement?.elementRange else {
            return nil
        }
        let index = line.characterIndex(
            for: CGPoint(
                x: localPoint.x - line.typographicBounds.minX,
                y: localPoint.y - line.typographicBounds.minY
            )
        )
        let documentStart = galleyContentStorage.documentRange.location
        let paragraphStart = galleyContentStorage.offset(from: documentStart, to: paragraph.location)
        guard index != NSNotFound,
              let link = documentState.link(atUTF16Offset: paragraphStart + index),
              textSegments(of: link.range).contains(where: { $0.contains(point) })
        else {
            return nil
        }
        return link
    }

    func taskCheckbox(atViewPoint viewPoint: NSPoint) -> TaskCheckboxHitTarget? {
        let point = containerPoint(for: viewPoint)
        guard let fragment = galleyTextLayoutManager.textLayoutFragment(for: point) as? GalleyLayoutFragment,
              fragment.taskCheckboxContainerHitRect()?.contains(point) == true
        else {
            return nil
        }
        return fragment.taskCheckboxHitTarget
    }

    /// The link the caret is in or right after.
    var linkAtCaret: ResolvedLink? {
        let selection = selectedRange()
        if let link = documentState.link(atUTF16Offset: selection.location) {
            return link
        }
        return selection.length == 0 ? documentState.link(atUTF16Offset: selection.location - 1) : nil
    }

    private func containerPoint(for viewPoint: NSPoint) -> CGPoint {
        let origin = textContainerOrigin
        return CGPoint(x: viewPoint.x - origin.x, y: viewPoint.y - origin.y)
    }

    private func textSegments(of range: UTF16Range) -> [CGRect] {
        let documentStart = galleyContentStorage.documentRange.location
        guard let start = galleyContentStorage.location(documentStart, offsetBy: range.lowerBound.rawValue),
              let end = galleyContentStorage.location(documentStart, offsetBy: range.upperBound.rawValue),
              let textRange = NSTextRange(location: start, end: end)
        else {
            return []
        }
        var frames: [CGRect] = []
        galleyTextLayoutManager.enumerateTextSegments(
            in: textRange,
            type: .standard,
            options: [.rangeNotRequired]
        ) { _, frame, _, _ in
            frames.append(frame)
            return true
        }
        return frames
    }
}
