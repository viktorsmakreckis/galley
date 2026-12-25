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
        guard let plan = selection.flatMap({ selection in
            editAssistant.insertNewline(selection: selection, openStyles: openStyles)
                // AppKit replaces all parts of a column selection.
                ?? (selection.isEmpty || selectedRanges.count > 1 ? nil : editAssistant.replaceWithNewline(selection))
        }) else {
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

    @objc public func pasteAsIs(_ sender: Any?) {
        if canFormat {
            pasteText(asIs: true, actionName: "Paste as Is")
        }
    }

    private func pasteOverColumn(actionName: String) {
        guard !hasMarkedText(), pasteboard.insertableText != nil else {
            return
        }
        breakUndoCoalescing()
        if readSelection(from: pasteboard) {
            undoManager?.setActionName(actionName)
        }
        breakUndoCoalescing()
    }

    func pasteText(asIs: Bool, actionName: String) {
        guard selectedRanges.count == 1 else {
            // Option-drag selects a column. AppKit replaces all of it, not only its first part.
            pasteOverColumn(actionName: actionName)
            return
        }
        guard !hasMarkedText(), let selection, let text = insertableText(from: pasteboard),
              let plan = editAssistant.paste(text, selection: selection, asIs: asIs)
        else {
            return
        }
        onMarkdownEdit?(plan, actionName)
    }

    /// In a damaged file, a save would write a byte for the character of another app that looks like a stand-in.
    func insertableText(from pasteboard: NSPasteboard) -> String? {
        let text = pasteboard.insertableText
        return documentState.metadata.hasDamagedBytes ? text.map(DamagedByte.replaced) : text
    }

    /// AppKit has put the caret where the text goes. Returns `false` for a file, which AppKit inserts as its path.
    func dropText(from pasteboard: NSPasteboard) -> Bool {
        guard pasteboard.availableType(from: [.fileURL]) == nil, let selection,
              let text = insertableText(from: pasteboard),
              let plan = editAssistant.paste(text, selection: selection)
        else {
            return false
        }
        // After a move, AppKit deletes the dragged text. It only knows where that is now if it hears of this change.
        let range = plan.replacementRange.nsRange
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: plan.replacementText) else {
            return false
        }
        galleyTextStorage.replaceCharacters(in: range, with: plan.replacementText)
        didChangeText()
        setSelectedRange(NSRange(location: range.location, length: plan.replacementText.utf16.count))
        return true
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
    func commitMarkedText() -> Bool {
        guard hasMarkedText() else {
            return false
        }
        unmarkText()
        inputContext?.discardMarkedText()
        return true
    }
}

private extension NSPasteboard {
    /// `nil` when there is no text to insert, as with an image.
    var insertableText: String? {
        if let text = string(forType: .string) {
            return text
        }
        // Some apps offer text only as RTF, HTML or an address.
        let objects = readObjects(forClasses: [NSAttributedString.self, NSURL.self]) ?? []
        let texts = objects.compactMap { object -> String? in
            if let url = object as? URL {
                return url.isFileURL ? url.path : url.absoluteString
            }
            let attachment = "\u{FFFC}"
            return (object as? NSAttributedString)?.string.replacingOccurrences(of: attachment, with: "")
        }
        let text = texts.joined(separator: "\n")
        return text.allSatisfy(\.isWhitespace) ? nil : text
    }
}
