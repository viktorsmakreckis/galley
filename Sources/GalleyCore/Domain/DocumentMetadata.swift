public struct DocumentMetadata: Sendable, Equatable, Hashable, Codable {
    public var encoding: TextEncoding
    public var hasUTF8BOM: Bool
    /// Whether the characters of `DamagedByte` in the text stand for bytes of the file.
    public var hasDamagedBytes: Bool
    public var lineEndingProfile: LineEndingProfile
    public var hasTrailingNewline: Bool
    public var posixPermissions: UInt16?
    /// Only for a file with mixed line endings. It travels with them, so that they never meet the text of another version.
    public var lineEndingBase: LineEndingBase?

    public init(
        encoding: TextEncoding = .utf8,
        hasUTF8BOM: Bool = false,
        hasDamagedBytes: Bool = false,
        lineEndingProfile: LineEndingProfile = .lf,
        hasTrailingNewline: Bool = true,
        posixPermissions: UInt16? = nil,
        lineEndingBase: LineEndingBase? = nil
    ) {
        self.encoding = encoding
        self.hasUTF8BOM = hasUTF8BOM
        self.hasDamagedBytes = hasDamagedBytes
        self.lineEndingProfile = lineEndingProfile
        self.hasTrailingNewline = hasTrailingNewline
        self.posixPermissions = posixPermissions
        self.lineEndingBase = lineEndingBase
    }

    /// Without an `encoding`, everything stays.
    public func converted(to encoding: TextEncoding?) -> DocumentMetadata {
        var metadata = self
        metadata.encoding = encoding ?? metadata.encoding
        return metadata
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        encoding = try values.decode(TextEncoding.self, forKey: .encoding)
        hasUTF8BOM = try values.decode(Bool.self, forKey: .hasUTF8BOM)
        // Unsaved text that Galley 1.2 left behind doesn't have this.
        hasDamagedBytes = try values.decodeIfPresent(Bool.self, forKey: .hasDamagedBytes) ?? false
        lineEndingProfile = try values.decode(LineEndingProfile.self, forKey: .lineEndingProfile)
        hasTrailingNewline = try values.decode(Bool.self, forKey: .hasTrailingNewline)
        posixPermissions = try values.decodeIfPresent(UInt16.self, forKey: .posixPermissions)
        lineEndingBase = try values.decodeIfPresent(LineEndingBase.self, forKey: .lineEndingBase)
    }
}
