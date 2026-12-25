/// Decides where typing starts a new undo step.
public struct TypingUndoCoalescer: Sendable {
    public enum Edit: Sendable, Equatable {
        /// `after` is the text in front of the new text. The last two characters are enough.
        case insertion(String, after: String)
        /// New text for something just typed, from the accent menu or from dictation.
        case replacement
        case deletion
        /// The Return key, whatever it changes. In a list it can add an item or remove an empty one.
        case lineBreak
        /// The first text of a dead key or an input method.
        case compositionStart(after: String)
        /// Everything that follows until the composition is committed or given up.
        case composition
    }

    public static let pause: Duration = .seconds(1)

    /// `nil` when the next edit starts a new step in any case.
    private var last: (isDeletion: Bool, time: ContinuousClock.Instant)?

    public init() {}

    public mutating func startsNewStep(_ edit: Edit, at time: ContinuousClock.Instant) -> Bool {
        let previous = last
        last = edit == .lineBreak ? nil : (edit == .deletion, time)
        if edit == .composition {
            return false
        }
        guard edit != .lineBreak, let previous, previous.isDeletion == (edit == .deletion) else {
            return true
        }
        let isAfterPause = previous.time.duration(to: time) >= Self.pause
        switch edit {
        case .insertion(let text, let before):
            return isAfterPause || text.first?.isLetter == true && Self.endsSentence(before)
        case .compositionStart(let before):
            // A dead key shows an accent first, and that is no letter.
            return isAfterPause || Self.endsSentence(before)
        case .deletion:
            return isAfterPause
        case .replacement, .composition, .lineBreak:
            return false
        }
    }

    /// For everything that isn't typing, such as moving the caret, a paste or a command.
    public mutating func endStep() {
        last = nil
    }

    private static func endsSentence(_ text: String) -> Bool {
        let end = text.suffix(2)
        return end.count == 2 && end.last == " " && end.first.map(".!?".contains) == true
    }
}
