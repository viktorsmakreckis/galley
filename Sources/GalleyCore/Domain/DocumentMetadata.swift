public struct DocumentMetadata: Sendable, Equatable, Hashable, Codable {
    public var encoding: TextEncoding
    public var hasUTF8BOM: Bool
    public var lineEndingProfile: LineEndingProfile
    public var hasTrailingNewline: Bool
    public var posixPermissions: UInt16?

    public init(
        encoding: TextEncoding = .utf8,
        hasUTF8BOM: Bool = false,
        lineEndingProfile: LineEndingProfile = .lf,
        hasTrailingNewline: Bool = true,
        posixPermissions: UInt16? = nil
    ) {
        self.encoding = encoding
        self.hasUTF8BOM = hasUTF8BOM
        self.lineEndingProfile = lineEndingProfile
        self.hasTrailingNewline = hasTrailingNewline
        self.posixPermissions = posixPermissions
    }
}
