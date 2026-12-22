import AppKit
import UniformTypeIdentifiers

public enum UnsavedChangesChoice: Sendable, Equatable {
    case save
    case discard
    case cancel
}

public struct UnsavedChangesQuestion: Sendable, Equatable {
    /// `nil` for text that was never saved to a file.
    public var fileName: String?
    /// How many other documents the user will be asked about after this one.
    public var documentsAfterThis = 0
}

public typealias UnsavedChangesPrompt = @MainActor (
    _ controller: MainWindowController,
    _ question: UnsavedChangesQuestion,
    _ completion: @escaping (UnsavedChangesChoice) -> Void
) -> Void

public struct SaveLocationSuggestion: Sendable, Equatable {
    /// `nil` lets the panel start where it was last used.
    public var folder: URL?
    public var fileName: String
}

/// Completes with `nil` when the user cancels.
public typealias SaveLocationPrompt = @MainActor (
    _ controller: MainWindowController,
    _ suggestion: SaveLocationSuggestion,
    _ completion: @escaping (URL?) -> Void
) -> Void

@MainActor
enum SavePrompts {
    static func showUnsavedChangesSheet(
        in controller: MainWindowController,
        question: UnsavedChangesQuestion,
        completion: @escaping (UnsavedChangesChoice) -> Void
    ) {
        guard let window = windowReadyForSheet(of: controller) else {
            completion(.cancel)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes you made to “\(question.fileName ?? "Untitled")”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        switch question.documentsAfterThis {
        case 0:
            break
        case 1:
            alert.informativeText += " 1 other document has unsaved changes too."
        case let count:
            alert.informativeText += " \(count) other documents have unsaved changes too."
        }
        alert.addButton(withTitle: question.fileName == nil ? "Save…" : "Save")
        alert.addButton(withTitle: "Cancel")
        let discard = alert.addButton(withTitle: "Don’t Save")
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        let choices: [UnsavedChangesChoice] = [.save, .cancel, .discard]
        alert.beginSheetModal(for: window) { response in
            // The window has no room for the sheet that may follow until this one is gone.
            alert.window.orderOut(nil)
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            completion(choices.indices.contains(index) ? choices[index] : .cancel)
        }
    }

    static func showSavePanel(
        in controller: MainWindowController,
        suggestion: SaveLocationSuggestion,
        completion: @escaping (URL?) -> Void
    ) {
        guard let window = windowReadyForSheet(of: controller) else {
            completion(nil)
            return
        }
        let panel = NSSavePanel()
        panel.directoryURL = suggestion.folder
        panel.nameFieldStringValue = suggestion.fileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = contentTypes(forSaving: suggestion.fileName)
        panel.allowsOtherFileTypes = true
        panel.beginSheetModal(for: window) { response in
            panel.orderOut(nil)
            completion(response == .OK ? panel.url : nil)
        }
    }

    /// The panel adds the first type's extension to a name without one. A file that has no extension
    /// itself, such as `LICENSE`, keeps it that way.
    static func contentTypes(forSaving fileName: String) -> [UTType] {
        let fileExtension = (fileName as NSString).pathExtension
        guard !fileExtension.isEmpty, let type = UTType(filenameExtension: fileExtension) else {
            return []
        }
        return [type, .text]
    }

    private static func windowReadyForSheet(of controller: MainWindowController) -> NSWindow? {
        guard let window = controller.window, window.attachedSheet == nil else {
            return nil
        }
        // Quitting from the Dock or at logout can find the window hidden.
        if NSApplication.shared.isHidden {
            NSApplication.shared.unhide(nil)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        return window
    }
}
