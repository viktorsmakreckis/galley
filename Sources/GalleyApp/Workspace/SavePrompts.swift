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
    public var documentsAfterThis = 0
    /// Then the text can be the last copy, also without changes.
    public var isFileMissing = false
}

public typealias UnsavedChangesPrompt = @MainActor (
    _ controller: MainWindowController,
    _ question: UnsavedChangesQuestion,
    _ completion: @escaping (UnsavedChangesChoice) -> Void
) -> Void

public struct SaveLocationSuggestion: Sendable, Equatable {
    /// `nil` leaves the choice to the panel.
    public var folder: URL?
    public var fileName: String
}

/// Completes with `nil` when the user cancels.
public typealias SaveLocationPrompt = @MainActor (
    _ controller: MainWindowController,
    _ suggestion: SaveLocationSuggestion,
    _ completion: @escaping (URL?) -> Void
) -> Void

public struct LinkQuestion: Sendable, Equatable {
    public var fileName: String
    public var realPath: String
}

/// Completes with `true` when the user wants to save to the file the link leads to.
public typealias LinkPrompt = @MainActor (
    _ controller: MainWindowController,
    _ question: LinkQuestion,
    _ completion: @escaping (Bool) -> Void
) -> Void

/// Completes with `true` when the user wants the file in UTF-8 from now on.
typealias ConversionPrompt = @MainActor (
    _ controller: MainWindowController,
    _ failure: SaveFailure,
    _ completion: @escaping (Bool) -> Void
) -> Void

@MainActor
enum SavePrompts {
    /// Comes in the middle of a save, so with another sheet in the way it waits for its turn.
    static func showConversionSheet(
        in controller: MainWindowController,
        failure: SaveFailure,
        completion: @escaping (Bool) -> Void
    ) {
        guard let window = controller.window else {
            completion(false)
            return
        }
        let alert = NSAlert(error: failure)
        alert.addButton(withTitle: "Convert to UTF-8")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            alert.window.orderOut(nil)
            completion(response == .alertFirstButtonReturn)
        }
    }

    static func showLinkSheet(
        in controller: MainWindowController,
        question: LinkQuestion,
        completion: @escaping (Bool) -> Void
    ) {
        guard let window = windowReadyForSheet(of: controller) else {
            completion(false)
            return
        }
        let alert = NSAlert()
        alert.messageText = "This is a link to \((question.realPath as NSString).abbreviatingWithTildeInPath). Save there?"
        alert.informativeText = "“\(question.fileName)” leads out of the open folder. Galley won’t ask about it again until you quit."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            alert.window.orderOut(nil)
            completion(response == .alertFirstButtonReturn)
        }
    }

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
        if question.isFileMissing, let fileName = question.fileName {
            alert.messageText = "“\(fileName)” was moved or deleted. Do you want to save it again?"
            alert.informativeText = "The text in this window will be lost if you don’t save it."
        }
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
        let (panel, nameCompletion) = makeSavePanel(suggestion)
        panel.beginSheetModal(for: window) { response in
            withExtendedLifetime(nameCompletion) {
                panel.orderOut(nil)
                completion(response == .OK ? panel.url : nil)
            }
        }
    }

    /// The panel doesn't keep its delegate alive.
    static func makeSavePanel(_ suggestion: SaveLocationSuggestion) -> (NSSavePanel, SaveNameCompletion) {
        let panel = NSSavePanel()
        panel.directoryURL = suggestion.folder
        panel.nameFieldStringValue = suggestion.fileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = contentTypes(forSaving: suggestion.fileName)
        panel.allowsOtherFileTypes = true
        let nameCompletion = SaveNameCompletion(suggestedName: suggestion.fileName)
        panel.delegate = nameCompletion
        return (panel, nameCompletion)
    }

    enum SlowSaveChoice: String {
        case stopWaiting = "Stop Waiting"
        case saveCopy = "Save a Copy…"
        case quitAnyway = "Quit Anyway"
    }

    /// Returns what closes the sheet without an answer, or `nil` when there is no room for one.
    static func showSlowSaveSheet(
        in controller: MainWindowController,
        fileName: String,
        offersQuit: Bool,
        completion: @escaping (SlowSaveChoice) -> Void
    ) -> (() -> Void)? {
        guard let window = windowReadyForSheet(of: controller) else {
            return nil
        }
        let alert = NSAlert()
        alert.messageText = "“\(fileName)” is still being saved."
        alert.informativeText = "Galley waits for this before it closes anything. "
            + "If you stop waiting, everything stays open and the save goes on."
        if offersQuit {
            alert.informativeText += " If you quit anyway, unsaved text comes back at the next start."
        }
        let choices: [SlowSaveChoice] = [.stopWaiting, .saveCopy] + (offersQuit ? [.quitAnyway] : [])
        choices.forEach { alert.addButton(withTitle: $0.rawValue) }
        alert.beginSheetModal(for: window) { response in
            alert.window.orderOut(nil)
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if choices.indices.contains(index) {
                completion(choices[index])
            }
        }
        return { window.endSheet(alert.window, returnCode: .abort) }
    }

    /// What the panel saves without a question about the extension. For a file that has none, such as
    /// `LICENSE`, that is everything.
    static func contentTypes(forSaving fileName: String) -> [UTType] {
        let fileExtension = (fileName as NSString).pathExtension
        guard !fileExtension.isEmpty, let type = UTType(filenameExtension: fileExtension) else {
            return []
        }
        return [type, .text]
    }

    static func windowReadyForSheet(of controller: MainWindowController) -> NSWindow? {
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

/// Gives a name without an extension the one of the suggested name. The panel promises that itself, but
/// doesn't do it when the user has deleted the extension.
final class SaveNameCompletion: NSObject, NSOpenSavePanelDelegate {
    private let fileExtension: String

    init(suggestedName: String) {
        fileExtension = (suggestedName as NSString).pathExtension
    }

    func panel(_ sender: Any, userEnteredFilename fileName: String, confirmed: Bool) -> String? {
        // “Release 1.2”, “Draft 1.2b” and “Mr. Smith” have no extension, “x.7z” has one.
        let typed = (fileName as NSString).pathExtension
        let hasExtension = typed.first?.isLetter == true && !typed.contains(" ")
            || typed.contains(where: \.isLetter) && UTType(filenameExtension: typed)?.isDeclared == true
        return fileExtension.isEmpty || hasExtension ? fileName : "\(fileName).\(fileExtension)"
    }
}
