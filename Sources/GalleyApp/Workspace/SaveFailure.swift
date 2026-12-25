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
        case readOnly(AtomicFileWriterError.ReadOnlyReason)
        case folderNotWritable
        case diskFull
        case diskNotAnswering
        /// The file has to be written in place, and the copy that has to come first couldn't be made.
        case textNotKept(String)
        case leftDamaged(isDiskFull: Bool, isTextKept: Bool)
        case other(String)
    }

    let fileName: String
    let reason: Reason

    init(fileName: String, reason: Reason) {
        self.fileName = fileName
        self.reason = reason
    }

    /// `isTextKept` says whether the text is in the Recovery folder too.
    init(fileName: String, error: any Error, isTextKept: Bool = false) {
        self.init(fileName: fileName, reason: Self.reason(for: error, isTextKept: isTextKept))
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
            return "The file uses the \(encoding) text encoding, which has no “\(character)”. "
                + "Convert to UTF-8 writes the whole file in UTF-8, which has every character."
        case .readOnly(.permissions):
            return "You can only read this file, so it stays as it is. Allow writing with Get Info in the Finder "
                + "and save again, or choose Save As to use another name."
        case .readOnly(.locked):
            return "The file is locked, so it stays as it is. Unlock it with Get Info in the Finder and save again, "
                + "or choose Save As to use another name."
        case .readOnly(.disk):
            return "Nothing can be written to the disk it is on. Choose Save As to use another disk."
        case .folderNotWritable:
            return "You can’t add files to that folder. Choose Save As to use another one."
        case .diskFull:
            return "The disk is full. Make some room and save again, or choose Save As to use another disk. "
                + "Your text is still in Galley."
        case .diskNotAnswering:
            return "The disk doesn’t answer. Connect it again and save, or choose Save As to use another disk. "
                + "Your text is still in Galley."
        case .textNotKept(let explanation):
            return "Galley can only write into the file itself, and an interruption would damage it. "
                + "So a copy of your text has to be kept first, and that failed: \(explanation) "
                + "The file is as it was. Save again, or choose Save As to use another name."
        case .leftDamaged(let isDiskFull, let isTextKept):
            return (isDiskFull ? "The disk is full" : "The disk failed during the save")
                + ", so the file may be damaged now. All of your text is still in Galley"
                + (isTextKept ? ", and a copy is kept in case Galley closes. " : ". ")
                + (isDiskFull ? "Make some room and save again" : "Save again")
                + ", or choose Save As to use another disk."
        case .other(let explanation):
            return "\(explanation). Your text is still in Galley."
        }
    }

    /// The character itself, or its number when there is nothing to see.
    private static func name(of scalar: UInt32) -> String {
        guard let scalar = Unicode.Scalar(scalar) else {
            return "?"
        }
        switch scalar.properties.generalCategory {
        case .control, .format, .nonspacingMark, .spacingMark, .enclosingMark, .spaceSeparator, .lineSeparator,
             .paragraphSeparator, .privateUse, .unassigned:
            return String(format: "U+%04X", scalar.value)
        default:
            return String(scalar)
        }
    }

    private static func reason(for error: any Error, isTextKept: Bool) -> Reason {
        switch error {
        case let failure as SaveFailure:
            return failure.reason
        case GalleyEditorIOError.changedOnDisk:
            return .changedOnDisk
        case CoordinatedDocumentIOError.codecError(.unrepresentableScalar(let scalar, let encoding)):
            return .unsupportedCharacter(name(of: scalar), encoding: encoding.displayName)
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
        case CoordinatedDocumentIOError.atomicWriteError(.readOnly(_, let reason)):
            return .readOnly(reason)
        case CoordinatedDocumentIOError.atomicWriteError(.leftDamaged(_, let code)):
            return .leftDamaged(isDiskFull: code == ENOSPC || code == EDQUOT, isTextKept: isTextKept)
        case CoordinatedDocumentIOError.atomicWriteError(.posixError(_, ENOSPC, _)),
             CoordinatedDocumentIOError.atomicWriteError(.posixError(_, EDQUOT, _)):
            return .diskFull
        case CoordinatedDocumentIOError.atomicWriteError(.posixError("open", EROFS, _)):
            return .readOnly(.disk)
        case CoordinatedDocumentIOError.atomicWriteError(.posixError("open", EACCES, _)),
             CoordinatedDocumentIOError.atomicWriteError(.posixError("open", EPERM, _)):
            return .folderNotWritable
        case CoordinatedDocumentIOError.atomicWriteError(.posixError(_, EISDIR, _)):
            return .other("There is already a folder with that name")
        case CoordinatedDocumentIOError.atomicWriteError(.posixError(let operation, let code, let path)),
             CoordinatedDocumentIOError.posixError(let operation, let code, let path):
            let item = UnavailableItem(CoordinatedDocumentIOError.posixError(operation: operation, code: code, path: path))
            return item?.reason == .diskNotAnswering ? .diskNotAnswering : .other(String(cString: strerror(code)))
        case CoordinatedDocumentIOError.invalidFileURL(let url) where url.hasDirectoryPath:
            return .other("There is already a folder with that name")
        case CoordinatedDocumentIOError.notRegularFile:
            return .other("The item with that name isn’t a file")
        case CoordinatedDocumentIOError.binaryFile:
            return .other("Another app replaced the file, and it isn’t text any more")
        case CoordinatedDocumentIOError.largeNonMarkdownFile:
            return .other("Another app changed the file, and it is very large now")
        case CoordinatedDocumentIOError.fileNotFound:
            return .other(String(cString: strerror(ENOENT)))
        case CoordinatedDocumentIOError.coordinationFailed(_, let message):
            return .other(message)
        default:
            return .other(error.localizedDescription)
        }
    }
}
