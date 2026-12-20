import AppKit
import Foundation

@MainActor
public final class WorkspaceUndoController {
    private weak var boundEditorController: GalleyEditorController?

    public init() {}

    public var undoManager: UndoManager? {
        guard let editor = boundEditorController else {
            return nil
        }
        return editor.undoManager(for: editor.textView)
    }

    public var isBound: Bool {
        boundEditorController != nil
    }

    public var canUndo: Bool {
        undoManager?.canUndo ?? false
    }

    public var canRedo: Bool {
        undoManager?.canRedo ?? false
    }

    public func bind(to editorController: GalleyEditorController, resetHistory: Bool) {
        boundEditorController = editorController
        if resetHistory {
            editorController.undoManager(for: editorController.textView)?.removeAllActions()
        }
    }

    public func unbind() {
        flushOpenGroup()
        boundEditorController = nil
    }

    public func flushOpenGroup() {
        boundEditorController?.textView.breakUndoCoalescing()
    }

    public func undo() {
        undoManager?.undo()
    }

    public func redo() {
        undoManager?.redo()
    }

    public func removeAllActions() {
        undoManager?.removeAllActions()
    }
}
