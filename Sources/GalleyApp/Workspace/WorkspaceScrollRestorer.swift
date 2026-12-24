import AppKit
import Foundation
import GalleyCore

@MainActor
public enum WorkspaceScrollRestorer {
    private static let tolerancePoints: CGFloat = 0.01
    private static let maxStabilizationPasses = 3

    @discardableResult
    public static func restore(
        editorController: GalleyEditorController,
        window: NSWindow?,
        targetScrollY: CGFloat,
        selectionUTF16Range: NSRange?
    ) -> CGFloat {
        window?.layoutIfNeeded()

        let textView = editorController.textView
        let storage = textView.galleyTextStorage
        let layoutManager = textView.galleyTextLayoutManager
        let contentStorage = textView.galleyContentStorage
        let clipView = editorController.scrollView.contentView

        let safeTargetY: CGFloat = (targetScrollY.isFinite && targetScrollY > 0) ? targetScrollY : 0

        let clampedSelection: NSRange?
        if let requestedSelection = selectionUTF16Range {
            clampedSelection = GalleyEditorController.clampedSafeUTF16Selection(
                requestedSelection,
                in: storage.string as NSString
            )
        } else {
            clampedSelection = nil
        }

        if let sel = clampedSelection {
            if let textRange = makeTextRange(for: sel, in: contentStorage) {
                layoutManager.ensureLayout(for: textRange)
            }
            editorController.setSelection(sel)
            if safeTargetY > 0.5 {
                textView.scrollRangeToVisible(sel)
            }
        } else if safeTargetY > 0.5 {
            primeDeepLayoutForScrollOffset(
                safeTargetY,
                editorController: editorController
            )
        }

        if safeTargetY <= 0.5 || storage.length == 0 {
            let zeroY: CGFloat = storage.length == 0 ? 0 : safeTargetY
            clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: zeroY))
            editorController.scrollView.reflectScrolledClipView(clipView)
            editorController.layoutVisibleViewport()
            if abs(clipView.bounds.origin.y - zeroY) > tolerancePoints {
                clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: zeroY))
                editorController.scrollView.reflectScrolledClipView(clipView)
            }
            return clipView.bounds.origin.y
        }

        let effectiveTargetY = min(safeTargetY, textView.lowestPageTop)

        for _ in 0..<maxStabilizationPasses {
            let viewportHeight = max(clipView.bounds.height, 100)
            let containerWidth = max(textView.galleyTextContainer.size.width, 100)
            let origin = textView.textContainerOrigin
            let targetRect = CGRect(
                x: 0,
                y: max(0, effectiveTargetY - origin.y),
                width: containerWidth,
                height: viewportHeight
            )
            layoutManager.ensureLayout(for: targetRect)

            let usageHeight = layoutManager.usageBoundsForTextContainer.maxY
                + textView.textContainerInset.height * 2
            let requiredHeight = effectiveTargetY + clipView.bounds.height
            let targetDocHeight = max(
                editorController.scrollView.contentSize.height,
                max(usageHeight, requiredHeight)
            )
            if textView.frame.height < targetDocHeight - 0.5 {
                textView.setFrameSize(NSSize(width: textView.frame.width, height: targetDocHeight))
            }

            clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: effectiveTargetY))
            editorController.scrollView.reflectScrolledClipView(clipView)
            editorController.layoutVisibleViewport()
            window?.layoutIfNeeded()

            if abs(clipView.bounds.origin.y - effectiveTargetY) <= tolerancePoints {
                break
            }
        }

        if abs(clipView.bounds.origin.y - effectiveTargetY) > tolerancePoints {
            let requiredHeight = effectiveTargetY + clipView.bounds.height
            if textView.frame.height < requiredHeight {
                textView.setFrameSize(NSSize(width: textView.frame.width, height: requiredHeight))
            }
            clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: effectiveTargetY))
            editorController.scrollView.reflectScrolledClipView(clipView)
            editorController.layoutVisibleViewport()
            window?.layoutIfNeeded()
            if abs(clipView.bounds.origin.y - effectiveTargetY) > tolerancePoints {
                clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: effectiveTargetY))
                editorController.scrollView.reflectScrolledClipView(clipView)
            }
        }

        return clipView.bounds.origin.y
    }

    private static func primeDeepLayoutForScrollOffset(
        _ targetScrollY: CGFloat,
        editorController: GalleyEditorController
    ) {
        let textView = editorController.textView
        let layoutManager = textView.galleyTextLayoutManager
        let contentStorage = textView.galleyContentStorage
        let bridge = editorController.documentState.engine.bridge
        guard bridge.lineCount > 0 else {
            return
        }

        let theme = GalleyEditorTheme.theme(for: editorController.documentState.chromeMode)
        let estimatedLineHeight = max(14.0, theme.bodyParagraphStyle.minimumLineHeight)
        let maxLine = max(0, bridge.lineCount - 1)
        let estimatedLine = min(max(0, Int(floor(targetScrollY / estimatedLineHeight))), maxLine)

        if let lineIndex = DocumentLineIndex(exact: estimatedLine),
           let lineUTF16 = bridge.lineUTF16Range(for: lineIndex)
        {
            let probeRange = NSRange(location: lineUTF16.lowerBound.rawValue, length: 0)
            if let textRange = makeTextRange(for: probeRange, in: contentStorage) {
                layoutManager.ensureLayout(for: textRange)
            }
            textView.scrollRangeToVisible(probeRange)
        }
    }

    private static func makeTextRange(
        for nsRange: NSRange,
        in contentStorage: NSTextContentStorage
    ) -> NSTextRange? {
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
}
