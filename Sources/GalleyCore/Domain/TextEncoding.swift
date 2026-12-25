public enum TextEncoding: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case utf8
    case utf16LittleEndian
    case utf16BigEndian
    case windows1252
    /// Galley 1.2 read files this way. Unsaved text that it left behind can still say so.
    case isoLatin1

    public var displayName: String {
        switch self {
        case .utf8:
            return "UTF-8"
        case .utf16LittleEndian:
            return "UTF-16 LE"
        case .utf16BigEndian:
            return "UTF-16 BE"
        case .windows1252:
            return "Windows-1252"
        case .isoLatin1:
            return "ISO Latin 1"
        }
    }
}
