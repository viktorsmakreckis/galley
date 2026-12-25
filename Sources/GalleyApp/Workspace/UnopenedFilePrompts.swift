import AppKit

public struct LargeFileQuestion: Sendable, Equatable {
    public var path: String
    public var byteCount: Int64
}

/// Completes with `true` when the user wants to open the file all the same.
public typealias LargeFilePrompt = @MainActor (
    _ controller: MainWindowController,
    _ question: LargeFileQuestion,
    _ completion: @escaping (Bool) -> Void
) -> Void

@MainActor
enum UnopenedFilePrompts {
    static func showLargeFileSheet(
        in controller: MainWindowController,
        question: LargeFileQuestion,
        completion: @escaping (Bool) -> Void
    ) {
        // At the start, the file comes before the window. A window in the Dock is there, but not visible.
        guard controller.window?.isVisible == true || controller.window?.isMiniaturized == true else {
            DispatchQueue.main.async { [weak controller] in
                guard let controller else {
                    completion(false)
                    return
                }
                present(in: controller, question: question, completion: completion)
            }
            return
        }
        present(in: controller, question: question, completion: completion)
    }

    private static func present(
        in controller: MainWindowController,
        question: LargeFileQuestion,
        completion: @escaping (Bool) -> Void
    ) {
        // Finder can send another file while a sheet is up. AppKit shows its question after that one.
        guard let window = SavePrompts.windowReadyForSheet(of: controller) ?? controller.window else {
            completion(false)
            return
        }
        let alert = makeLargeFileAlert(question)
        alert.beginSheetModal(for: window) { response in
            alert.window.orderOut(nil)
            completion(response == .alertFirstButtonReturn)
        }
    }

    static func makeLargeFileAlert(_ question: LargeFileQuestion) -> NSAlert {
        let file = UnavailableItem(path: question.path, reason: .tooLarge(byteCount: question.byteCount))
        let alert = NSAlert()
        alert.messageText = "Do you want to open “\(file.shortName)”?"
        alert.informativeText = file.explanation
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    /// `fileToShow` is the file that the second button shows in Finder.
    static func makeAlert(about error: any Error) -> (alert: NSAlert, fileToShow: URL?) {
        let alert = NSAlert(error: UnavailableItem(error) ?? error)
        guard case CoordinatedDocumentIOError.binaryFile(let path) = error else {
            return (alert, nil)
        }
        let okButton = alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Show in Finder")
        alert.window.contentView?.addSubview(EscapeKey(pressing: okButton))
        return (alert, URL(fileURLWithPath: path, isDirectory: false))
    }
}

extension MainWindowController {
    /// Runs `open`, and runs it again with permission if it stops at a very large file and the user agrees.
    func askingAboutLargeFile(_ open: @escaping (_ allowsLargeFile: Bool) throws -> Void) throws {
        do {
            try open(false)
        } catch CoordinatedDocumentIOError.largeNonMarkdownFile(let path, let byteCount) {
            askAboutLargeFile(at: path, byteCount: byteCount) { [weak self] in
                do {
                    try open(true)
                } catch {
                    self?.onError?(error)
                }
            }
        }
    }

    func reloadFailed(_ error: any Error, in editor: GalleyEditorController) {
        guard case CoordinatedDocumentIOError.largeNonMarkdownFile(let path, let byteCount) = error else {
            onError?(error)
            return
        }
        // After Save As the document has another file, and that one stays as it is.
        let fileURL = URL(fileURLWithPath: path, isDirectory: false)
        guard editor.isCurrentFile(fileURL) else {
            return
        }
        askAboutLargeFile(at: path, byteCount: byteCount) { [weak self, weak editor] in
            Task { @MainActor in
                guard let editor, editor.isCurrentFile(fileURL) else {
                    return
                }
                do {
                    _ = try await editor.reloadFromDisk(allowsLargeFile: true)
                } catch {
                    self?.onError?(error)
                }
            }
        }
    }

    private func askAboutLargeFile(at path: String, byteCount: Int64, then open: @escaping () -> Void) {
        guard largeFilesInQuestion.insert(path).inserted else {
            return
        }
        askAboutLargeFile(self, LargeFileQuestion(path: path, byteCount: byteCount)) { [weak self] agreed in
            self?.largeFilesInQuestion.remove(path)
            if agreed {
                open()
            }
        }
    }
}
