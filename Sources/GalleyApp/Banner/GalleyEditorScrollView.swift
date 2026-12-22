import AppKit

@MainActor
public final class GalleyEditorScrollView: NSScrollView, NSUserInterfaceValidations {
    public let conflictBannerView: ConflictBannerView
    /// Created the first time the user searches in this editor.
    public private(set) var documentFindBar: FindBarView?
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

    public var showsDocumentFindBar: Bool {
        documentFindBar?.isHidden == false
    }

    func installFindBar(_ bar: FindBarView) {
        documentFindBar = bar
        bar.isHidden = true
        addSubview(bar)
    }

    /// The find bar sits on top so that a conflict appearing under it never moves the field being typed in.
    public override func tile() {
        super.tile()
        var top: CGFloat = 0
        func place(_ view: NSView, height: CGFloat) {
            let height = min(height, bounds.height - top)
            view.frame = NSRect(
                x: bounds.minX,
                y: isFlipped ? bounds.minY + top : bounds.maxY - top - height,
                width: bounds.width,
                height: height
            )
            top += height
        }
        if let documentFindBar, showsDocumentFindBar {
            // The banner below has the same margin, so the space between the two cards would be doubled.
            let sharedMargin = conflictBannerView.isHidden ? 0 : FindBarView.outerInset
            place(documentFindBar, height: documentFindBar.preferredHeight(forWidth: bounds.width) - sharedMargin)
        }
        if !conflictBannerView.isHidden {
            place(conflictBannerView, height: ConflictBannerView.preferredHeight)
        }
        guard top > 0 else {
            return
        }

        for view in [contentView, verticalScroller].compactMap({ $0 }) where !view.isHidden {
            view.frame = NSRect(
                x: view.frame.minX,
                y: isFlipped ? view.frame.minY + top : view.frame.minY,
                width: view.frame.width,
                height: max(0, view.frame.height - top)
            )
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

    private var visibleBars: [NSView] {
        [documentFindBar, conflictBannerView].compactMap { $0 }.filter { !$0.isHidden }
    }

    public override func accessibilityChildren() -> [Any]? {
        let children = super.accessibilityChildren() ?? []
        return visibleBars + children
    }

    public nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        nonisolated(unsafe) var bannerHit: Any?
        MainActor.assumeIsolated {
            guard let window else {
                return
            }
            let windowPoint = window.convertPoint(fromScreen: point)
            let localPoint = convert(windowPoint, from: nil)
            bannerHit = visibleBars.first { $0.frame.contains(localPoint) }?.accessibilityHitTest(point)
        }
        return bannerHit ?? super.accessibilityHitTest(point)
    }
}
