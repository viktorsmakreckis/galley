import AppKit
import GalleyCore

/// Shows where a link goes, while Cmd is held over it.
///
/// AppKit's own tooltip closes as soon as a key goes down, and it does not come up while the pointer rests.
@MainActor
final class LinkTip {
    private static let maximumTextWidth: CGFloat = 420

    /// Pressing Cmd for a shortcut must not flash a tip.
    var delay: Duration = .milliseconds(300)
    /// `nil` while no tip is on screen.
    private(set) var panel: NSPanel?
    private var link: ResolvedLink?
    private var opening: Task<Void, Never>?

    var text: String? {
        (panel?.contentView?.subviews.first as? NSTextField)?.stringValue
    }

    /// Cmd is held. `address` is only asked for when the tip opens.
    func pointerIsOver(
        _ link: ResolvedLink, at point: NSPoint, in window: NSWindow, address: @escaping @MainActor () -> String?
    ) {
        guard link != self.link else {
            return
        }
        let isOpen = panel != nil
        close()
        self.link = link
        guard !isOpen else {
            open(address(), at: point, in: window)
            return
        }
        opening = Task { [weak self, weak window, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let window else {
                return
            }
            self?.open(address(), at: point, in: window)
        }
    }

    /// Off the link, or Cmd is up. After this the same link can show its tip again.
    func pointerLeft() {
        link = nil
        close()
    }

    /// Stays closed until the pointer goes to another link or Cmd is pressed again.
    func close() {
        opening?.cancel()
        opening = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.close()
            self.panel = nil
        }
    }

    private func open(_ address: String?, at point: NSPoint, in window: NSWindow) {
        guard let address, !address.isEmpty else {
            return
        }
        let panel = Self.makePanel(address)
        panel.appearance = window.effectiveAppearance
        let pointer = window.convertPoint(toScreen: point)
        panel.setFrameOrigin(Self.origin(for: panel.frame.size, below: pointer, on: window.screen?.visibleFrame))
        window.addChildWindow(panel, ordered: .above)
        self.panel = panel
        NSAccessibility.post(
            element: window,
            notification: .announcementRequested,
            userInfo: [.announcement: address, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
        )
    }

    static func origin(for size: NSSize, below pointer: NSPoint, on screen: NSRect?) -> NSPoint {
        let below = NSPoint(x: pointer.x, y: pointer.y - 22 - size.height)
        guard let screen else {
            return below
        }
        return NSPoint(
            x: max(screen.minX, min(below.x, screen.maxX - size.width)),
            y: below.y >= screen.minY ? below.y : pointer.y + 12
        )
    }

    private static func makePanel(_ address: String) -> NSPanel {
        let label = NSTextField(wrappingLabelWithString: address)
        label.font = .toolTipsFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .labelColor
        label.isSelectable = false
        // An address has no spaces, and a name in Arabic must not turn the path around.
        label.lineBreakMode = .byCharWrapping
        label.baseWritingDirection = .leftToRight
        label.preferredMaxLayoutWidth = maximumTextWidth
        let textSize = label.sizeThatFits(NSSize(width: maximumTextWidth, height: .greatestFiniteMagnitude))
        label.frame = NSRect(x: 8, y: 5, width: ceil(textSize.width), height: ceil(textSize.height))

        let size = NSSize(width: label.frame.width + 16, height: label.frame.height + 10)
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .toolTip
        background.state = .active
        background.maskImage = roundedMask(radius: 6)
        background.addSubview(label)

        let panel = NSPanel(contentRect: background.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.contentView = background
        panel.setAccessibilityRole(.helpTag)
        return panel
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = 2 * radius + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
