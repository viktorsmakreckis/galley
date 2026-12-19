import AppKit

@MainActor
public final class GalleyEditorScrollView: NSScrollView, NSUserInterfaceValidations {
    public let conflictBannerView: ConflictBannerView
    public var onSaveDocument: (() -> Void)?
    public var shouldAllowTextMutatingCommand: (() -> Bool)?

    public override init(frame frameRect: NSRect) {
        let banner = ConflictBannerView(frame: .zero)
        banner.isHidden = true
        self.conflictBannerView = banner

        super.init(frame: frameRect)

        addSubview(banner)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func tile() {
        super.tile()
        guard !conflictBannerView.isHidden else {
            return
        }

        let bannerHeight = min(ConflictBannerView.preferredHeight, bounds.height)
        var clipFrame = contentView.frame

        if isFlipped {
            conflictBannerView.frame = NSRect(
                x: bounds.minX,
                y: bounds.minY,
                width: bounds.width,
                height: bannerHeight
            )
            clipFrame.origin.y += bannerHeight
            clipFrame.size.height = max(0, clipFrame.size.height - bannerHeight)
            contentView.frame = clipFrame

            if let scroller = verticalScroller, !scroller.isHidden {
                var scrollerFrame = scroller.frame
                scrollerFrame.origin.y += bannerHeight
                scrollerFrame.size.height = max(0, scrollerFrame.size.height - bannerHeight)
                scroller.frame = scrollerFrame
            }
        } else {
            conflictBannerView.frame = NSRect(
                x: bounds.minX,
                y: bounds.maxY - bannerHeight,
                width: bounds.width,
                height: bannerHeight
            )
            clipFrame.size.height = max(0, clipFrame.size.height - bannerHeight)
            contentView.frame = clipFrame

            if let scroller = verticalScroller, !scroller.isHidden {
                var scrollerFrame = scroller.frame
                scrollerFrame.size.height = max(0, scrollerFrame.size.height - bannerHeight)
                scroller.frame = scrollerFrame
            }
        }
    }

    @objc public func saveDocument(_ sender: Any?) {
        guard let onSaveDocument else {
            return
        }
        guard shouldAllowTextMutatingCommand?() ?? true else {
            return
        }
        onSaveDocument()
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers == [.command],
               event.charactersIgnoringModifiers?.lowercased() == "s"
            {
                guard onSaveDocument != nil else {
                    return super.performKeyEquivalent(with: event)
                }
                guard shouldAllowTextMutatingCommand?() ?? true else {
                    return false
                }
                if !event.isARepeat {
                    saveDocument(self)
                }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(saveDocument(_:)) {
            return onSaveDocument != nil && (shouldAllowTextMutatingCommand?() ?? true)
        }
        return false
    }

    public override func accessibilityChildren() -> [Any]? {
        var children = super.accessibilityChildren() ?? []
        if !conflictBannerView.isHidden {
            children.insert(conflictBannerView, at: 0)
        }
        return children
    }

    public nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        nonisolated(unsafe) var bannerHit: Any?
        MainActor.assumeIsolated {
            guard !conflictBannerView.isHidden, let window else {
                return
            }
            let windowPoint = window.convertPoint(fromScreen: point)
            let localPoint = convert(windowPoint, from: nil)
            if conflictBannerView.frame.contains(localPoint) {
                bannerHit = conflictBannerView.accessibilityHitTest(point)
            }
        }
        return bannerHit ?? super.accessibilityHitTest(point)
    }
}
