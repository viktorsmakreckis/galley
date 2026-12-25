import AppKit
import GalleyCore

/// Asks before a link opens another app, or an address that its text hides.
@MainActor
public enum ExternalLinkPrompt {
    /// Completes with `true` when the user wants to open the link.
    public typealias Ask = @MainActor (
        _ controller: MainWindowController,
        _ question: LinkOpenQuestion,
        _ appName: String,
        _ completion: @escaping (Bool) -> Void
    ) -> Void

    static func nameOfApp(opening url: URL) -> String? {
        NSWorkspace.shared.urlForApplication(toOpen: url).map { app in
            let name = FileManager.default.displayName(atPath: app.path(percentEncoded: false))
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
    }

    static func showSheet(
        in controller: MainWindowController,
        question: LinkOpenQuestion,
        appName: String,
        completion: @escaping (Bool) -> Void
    ) {
        guard let window = SavePrompts.windowReadyForSheet(of: controller) else {
            completion(false)
            return
        }
        let alert = makeAlert(question, appName: appName)
        alert.beginSheetModal(for: window) { response in
            alert.window.orderOut(nil)
            completion(response == .alertFirstButtonReturn)
        }
    }

    static func makeAlert(_ question: LinkOpenQuestion, appName: String) -> NSAlert {
        let alert = NSAlert()
        let open = "Open “\(question.address)” in \(appName)?"
        let openButton = alert.addButton(withTitle: "Open")
        let cancelButton = alert.addButton(withTitle: "Cancel")
        if let falseHost = question.falseHost {
            alert.messageText = "This link doesn’t go to \(falseHost)."
            alert.informativeText = open
            alert.alertStyle = .critical
            // Return and Escape both cancel. A button can only have one of them.
            openButton.keyEquivalent = ""
            cancelButton.keyEquivalent = "\r"
            alert.window.contentView?.addSubview(EscapeKey(pressing: cancelButton))
        } else {
            alert.messageText = open
        }
        return alert
    }
}

/// Lets Escape press a button that has another key already.
final class EscapeKey: NSView {
    private weak var button: NSButton?

    init(pressing button: NSButton) {
        self.button = button
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.charactersIgnoringModifiers == "\u{1B}", let button else {
            return super.performKeyEquivalent(with: event)
        }
        button.performClick(nil)
        return true
    }
}

extension MainWindowController {
    func openOutsideGalley(_ url: URL, displayText: String) throws {
        let open = { [weak self] in
            if let self, !self.openExternalURL(url) {
                self.onError?(LinkFollowError.cannotOpen(url))
            }
        }
        switch LinkOpenPolicy.decision(for: url, displayText: displayText) {
        case .open:
            open()
        case .refuse:
            throw LinkFollowError.cannotOpen(url)
        case .ask(let question):
            // There is nothing to ask when no app could open it anyway.
            guard let appName = nameOfAppOpening(url) else {
                throw LinkFollowError.cannotOpen(url)
            }
            askAboutExternalLink(self, question, appName) { agreed in
                if agreed {
                    open()
                }
            }
        }
    }

    /// The full address, the path of the file, or the heading in this document.
    func address(of target: ResolvedLinkTarget) -> String {
        let limit = 300
        switch target {
        case .externalURL(let url) where !url.isFileURL:
            return LinkAddress.shortened(url, limit: limit)
        case .externalURL(let url):
            let anchor = url.fragment(percentEncoded: false).map { "#" + $0 } ?? ""
            return LinkAddress.shortened(abbreviated(url.path(percentEncoded: false)) + anchor, limit: limit)
        case .documentAnchor(let slug):
            return LinkAddress.shortened("#" + slug, limit: limit)
        case .relativeFile(let path, let anchor):
            let places = LinkedFile.places(for: path, from: activeFileURL, workspaceRoot: workspaceRootURL)
            let place = places.count == 1
                ? places.first
                : places.first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? places.first
            let shown = place.map { abbreviated($0.path(percentEncoded: false)) } ?? path
            return LinkAddress.shortened(shown + (anchor.map { "#" + $0 } ?? ""), limit: limit)
        }
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}
