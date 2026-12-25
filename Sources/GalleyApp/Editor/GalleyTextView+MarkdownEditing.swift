import AppKit
import GalleyCore

extension GalleyTextView {
    var editAssistant: MarkdownEditAssistant {
        MarkdownEditAssistant(engine: documentState.engine)
    }

    public override func insertNewline(_ sender: Any?) {
        guard !commitMarkedText() else {
            return
        }
        let openStyles = documentState.openStyles
        guard let plan = selection.flatMap({ editAssistant.insertNewline(selection: $0, openStyles: openStyles) }) else {
            super.insertNewline(sender)
            return
        }
        onMarkdownEdit?(plan, "Typing")
    }

    /// Ctrl+Return, where that key does not open the context menu, as it does by default since macOS 15. AppKit would
    /// put U+2028 into the file, which no Markdown reader takes for a line break.
    public override func insertLineBreak(_ sender: Any?) {
        guard !commitMarkedText() else {
            return
        }
        super.insertNewline(sender)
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
        toggle(.bold, actionName: "Bold")
    }

    @objc public func toggleItalic(_ sender: Any?) {
        toggle(.italic, actionName: "Italic")
    }

    @objc public func toggleStrikethrough(_ sender: Any?) {
        toggle(.strikethrough, actionName: "Strikethrough")
    }

    @objc public func toggleInlineCode(_ sender: Any?) {
        toggle(.inlineCode, actionName: "Inline Code")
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

    private func toggle(_ style: MarkdownInlineStyle, actionName: String) {
        guard canFormat, let selection,
              let toggle = editAssistant.toggle(style, selection: selection, openStyles: documentState.openStyles)
        else {
            return
        }
        onMarkdownEdit?(toggle.plan, actionName)
        documentState.openStyles = toggle.openStyles
    }

    /// Returns `false` when neither a list item nor several lines are selected, so the key keeps its normal meaning.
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
