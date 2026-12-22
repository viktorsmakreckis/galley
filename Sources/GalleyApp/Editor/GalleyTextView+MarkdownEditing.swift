import AppKit
import GalleyCore

/// Enter, Tab and the Format menu. `MarkdownEditAssistant` works out each edit, and the editor controller
/// applies it as one undo step.
extension GalleyTextView {
    var editAssistant: MarkdownEditAssistant {
        MarkdownEditAssistant(engine: documentState.engine)
    }

    public override func insertNewline(_ sender: Any?) {
        guard !commitMarkedText() else {
            return
        }
        guard let plan = selection.flatMap(editAssistant.insertNewline(selection:)) else {
            super.insertNewline(sender)
            return
        }
        onMarkdownEdit?(plan, "Typing")
    }

    public override func insertTab(_ sender: Any?) {
        guard !commitMarkedText() else {
            return
        }
        if !shiftListItems(.indent) {
            super.insertTab(sender)
        }
    }

    public override func insertBacktab(_ sender: Any?) {
        guard !commitMarkedText() else {
            return
        }
        if !shiftListItems(.outdent) {
            super.insertBacktab(sender)
        }
    }

    @objc public func toggleBold(_ sender: Any?) {
        format("Bold") { $0.toggle(.bold, selection: $1) }
    }

    @objc public func toggleItalic(_ sender: Any?) {
        format("Italic") { $0.toggle(.italic, selection: $1) }
    }

    @objc public func toggleStrikethrough(_ sender: Any?) {
        format("Strikethrough") { $0.toggle(.strikethrough, selection: $1) }
    }

    @objc public func toggleInlineCode(_ sender: Any?) {
        format("Inline Code") { $0.toggle(.inlineCode, selection: $1) }
    }

    @objc public func insertLink(_ sender: Any?) {
        format("Insert Link") {
            $0.insertLink(selection: $1, pasteboardText: pasteboard.string(forType: .string))
        }
    }

    @objc public func toggleTaskCheckbox(_ sender: Any?) {
        format("Toggle Task") { $0.toggleTask(selection: $1) }
    }

    var canFormat: Bool {
        isEditorClipboardActive() && !hasMarkedText()
    }

    private var selection: UTF16Range? {
        UTF16Range(nsRange: selectedRange())
    }

    private func format(
        _ actionName: String,
        _ makePlan: (MarkdownEditAssistant, UTF16Range) -> MarkdownEditPlan?
    ) {
        guard canFormat, let selection, let plan = makePlan(editAssistant, selection) else {
            return
        }
        onMarkdownEdit?(plan, actionName)
    }

    /// Returns `false` when no list item is selected, so the key keeps its normal meaning.
    private func shiftListItems(_ direction: ListShiftDirection) -> Bool {
        guard let selection else {
            return false
        }
        switch editAssistant.shiftListItems(direction, selection: selection) {
        case .edit(let plan):
            onMarkdownEdit?(plan, direction == .indent ? "Indent" : "Outdent")
            return true
        case .atLimit:
            return true
        case .notAList:
            return false
        }
    }

    /// Returns whether there was a composition to commit. NSTextView would replace it with the line
    /// break or tab instead.
    private func commitMarkedText() -> Bool {
        guard hasMarkedText() else {
            return false
        }
        unmarkText()
        inputContext?.discardMarkedText()
        return true
    }
}
