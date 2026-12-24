import Foundation
import GalleyCore

struct SaveFailure: LocalizedError, Equatable {
    enum Reason: Equatable {
        case changedOnDisk
        case openInAnotherWorkspace
        case nameTakenMeanwhile
        case goneMeanwhile
        case linkChangedMeanwhile
        case unsupportedCharacter(String, encoding: String)
        case other(String)
    }

    let fileName: String
    let reason: Reason

    init(fileName: String, reason: Reason) {
        self.fileName = fileName
        self.reason = reason
    }

    init(fileName: String, error: any Error) {
        self.init(fileName: fileName, reason: Self.reason(for: error))
    }

    var errorDescription: String? {
        "“\(fileName)” couldn’t be saved."
    }

    var recoverySuggestion: String? {
        switch reason {
        case .changedOnDisk:
            return "Another app changed the file. Choose which version to keep in the bar above the text."
        case .openInAnotherWorkspace:
            return "That file is open in another workspace. Close it there first, or save under another name."
        case .nameTakenMeanwhile:
            return "Another version was saved under that name in the meantime. "
                + "Choose Save As again to replace it or to use another name."
        case .goneMeanwhile:
            return "The file was moved or deleted in the meantime. Save again to create it."
        case .linkChangedMeanwhile:
            return "A link was changed in the meantime and leads to another file now. "
                + "Save again to write to that one."
        case .unsupportedCharacter(let character, let encoding):
            return "The file uses the \(encoding) text encoding, which has no “\(character)”."
        case .other(let explanation):
            return "\(explanation). Your text is still in Galley."
        }
    }

    private static func reason(for error: any Error) -> Reason {
        switch error {
        case let failure as SaveFailure:
            return failure.reason
        case GalleyEditorIOError.changedOnDisk:
            return .changedOnDisk
        case CoordinatedDocumentIOError.codecError(.unrepresentableScalar(let scalar, let encoding)):
            return .unsupportedCharacter(Unicode.Scalar(scalar).map(String.init) ?? "?", encoding: encoding.displayName)
        case CoordinatedDocumentIOError.atomicWriteError(.targetChanged):
            return .nameTakenMeanwhile
        case CoordinatedDocumentIOError.atomicWriteError(.targetMissing):
            return .goneMeanwhile
        case CoordinatedDocumentIOError.atomicWriteError(.linkChanged):
            return .linkChangedMeanwhile
        case CoordinatedDocumentIOError.atomicWriteError(.linksInACircle):
            return .other("It is a link that leads back to itself")
        case CoordinatedDocumentIOError.atomicWriteError(.folderMissing(let path)):
            // The path can hold “..” from a link.
            let folder = CanonicalFilePath(path: path).path as NSString
            return .other("The folder “\(folder.abbreviatingWithTildeInPath)” doesn’t exist")
        case CoordinatedDocumentIOError.atomicWriteError(.posixError(_, EISDIR, _)):
            return .other("There is already a folder with that name")
        case CoordinatedDocumentIOError.atomicWriteError(.posixError(_, let code, _)),
             CoordinatedDocumentIOError.posixError(_, let code, _):
            return .other(String(cString: strerror(code)))
        case CoordinatedDocumentIOError.invalidFileURL(let url) where url.hasDirectoryPath:
            return .other("There is already a folder with that name")
        case CoordinatedDocumentIOError.notRegularFile:
            return .other("The item with that name isn’t a file")
        case CoordinatedDocumentIOError.fileNotFound:
            return .other(String(cString: strerror(ENOENT)))
        case CoordinatedDocumentIOError.coordinationFailed(_, let message):
            return .other(message)
        default:
            return .other(error.localizedDescription)
        }
    }
}
