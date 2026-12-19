public enum EditorChromeMode: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case technicalIDE
    case monospaceWriter

    public var toggled: EditorChromeMode {
        switch self {
        case .technicalIDE:
            return .monospaceWriter
        case .monospaceWriter:
            return .technicalIDE
        }
    }

    public static func defaultMode(isDirectory: Bool) -> EditorChromeMode {
        isDirectory ? .technicalIDE : .monospaceWriter
    }
}
