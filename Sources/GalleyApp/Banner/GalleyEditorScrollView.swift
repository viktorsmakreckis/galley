import AppKit

@MainActor
public final class GalleyEditorScrollView: NSScrollView, NSUserInterfaceValidations {
    public let conflictBannerView: ConflictBannerView
    /// At most one of these three and `conflictBannerView` is up.
    let fileDeletedBannerView = FileDeletedBannerView(frame: .zero)
    let recoveryBannerView = NoticeBannerView(name: "recoveryBanner")
    let newerVersionBannerView = NoticeBannerView(name: "newerVersionBanner")
    public private(set) var documentFindBar: FindBarView?
    public var onSaveDocument: (() -> Void)?
    public var shouldAllowTextMutatingCommand: (() -> Bool)?

    public override init(frame frameRect: NSRect) {
        let banner = ConflictBannerView(frame: .zero)
        banner.isHidden = true
        self.conflictBannerView = banner

        super.init(frame: frameRect)

        addSubview(banner)
        addSubview(fileDeletedBannerView)
        addSubview(recoveryBannerView)
        addSubview(newerVersionBannerView)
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

    var keepTextInPlace: ((_ change: () -> Void) -> Void)?

    public override func setFrameSize(_ newSize: NSSize) {
        guard let keepTextInPlace, documentView != nil, newSize != frame.size else {
            return super.setFrameSize(newSize)
        }
        keepTextInPlace { super.setFrameSize(newSize) }
    }

    /// macOS changes it when somebody connects a mouse. Permanent scroll bars make the text narrower.
    public override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set {
            guard let keepTextInPlace, newValue != super.scrollerStyle else {
                super.scrollerStyle = newValue
                return
            }
            keepTextInPlace { super.scrollerStyle = newValue }
        }
    }

    /// AppKit scrolls then for a moment, when a bar is open.
    private(set) var isTiling = false

    public override func tile() {
        let isInside = isTiling
        isTiling = true
        defer { isTiling = isInside }
        let offset = contentView.bounds.origin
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
        let banner = [conflictBannerView, fileDeletedBannerView].first { !$0.isHidden }
        let notice = [recoveryBannerView, newerVersionBannerView].first { !$0.isHidden }
        if let documentFindBar, showsDocumentFindBar {
            let sharedMargin = banner == nil && notice == nil ? 0 : FindBarView.outerInset
            place(documentFindBar, height: documentFindBar.preferredHeight(forWidth: bounds.width) - sharedMargin)
        }
        if let banner {
            place(banner, height: ConflictBannerView.preferredHeight)
        }
        if let notice {
            place(notice, height: notice.preferredHeight(forWidth: bounds.width))
        }
        guard top > 0 else {
            return
        }

        // AppKit can tile again while it moves these views, so moving them down by `top` could move them twice.
        let minY = isFlipped ? bounds.minY + top : bounds.minY
        let maxY = isFlipped ? bounds.maxY : bounds.maxY - top
        for view in [contentView, verticalScroller].compactMap({ $0 }) where !view.isHidden {
            var frame = view.frame
            frame.size.height = max(0, min(frame.maxY, maxY) - max(frame.minY, minY))
            frame.origin.y = max(frame.minY, minY)
            view.frame = frame
        }

        // AppKit gave the page its full height for a moment, and near the end of the text that scrolls it.
        let page = contentView.constrainBoundsRect(NSRect(origin: offset, size: contentView.bounds.size))
        if page.origin != contentView.bounds.origin {
            contentView.scroll(to: page.origin)
            reflectScrolledClipView(contentView)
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
        [documentFindBar, conflictBannerView, fileDeletedBannerView, recoveryBannerView, newerVersionBannerView]
            .compactMap { $0 }
            .filter { !$0.isHidden }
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
