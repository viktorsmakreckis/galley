import AppKit

/// Sends one mouse event after the other while a view tracks the mouse. Between events that already wait, macOS may lay
/// nothing out, and a real hand is never that fast.
@MainActor
final class Hand: NSObject {
    private var events: [NSEvent]

    private init(_ events: [NSEvent]) {
        self.events = events
    }

    static func send(_ events: [NSEvent], every interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, target: Hand(events), selector: #selector(move), userInfo: nil, repeats: true)
        RunLoop.current.add(timer, forMode: .eventTracking)
    }

    @objc private func move(_ timer: Timer) {
        NSApp.postEvent(events.removeFirst(), atStart: false)
        if events.isEmpty {
            timer.invalidate()
        }
    }
}
