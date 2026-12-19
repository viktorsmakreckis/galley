import Foundation

/// Multi-representation rich-text pasteboard payload produced by `Copy Rendered Rich Text`.
public struct RenderedRichTextPayload: Sendable, Equatable, Hashable {
    public let html: String
    public let rtf: String
    public let plainText: String

    public init(html: String, rtf: String, plainText: String) {
        self.html = html
        self.rtf = rtf
        self.plainText = plainText
    }

    public var htmlData: Data {
        Data(html.utf8)
    }

    public var rtfData: Data {
        Data(rtf.utf8)
    }

    public var plainTextData: Data {
        Data(plainText.utf8)
    }
}

/// Document path representation used by `Copy Path and Heading Reference`.
public enum ClipboardDocumentLocation: Sendable, Equatable, Hashable {
    case worktreeRelative(String)
    case standaloneFile(name: String)

    /// Resolves `fileURL` relative to `worktreeRootURL` when strictly inside the worktree,
    /// falling back to the standalone filename otherwise.
    public static func resolve(fileURL: URL, worktreeRootURL: URL?) -> ClipboardDocumentLocation {
        let standardizedFile = fileURL.standardizedFileURL
        let filePath = standardizedFile.path
        if let worktreeRootURL {
            var rootPath = worktreeRootURL.standardizedFileURL.path
            while rootPath.count > 1 && rootPath.hasSuffix("/") {
                rootPath.removeLast()
            }
            if rootPath == "/" {
                if filePath.hasPrefix("/"), filePath.count > 1 {
                    let relative = String(filePath.dropFirst())
                    if !relative.isEmpty {
                        return .worktreeRelative(normalizeRelativePath(relative))
                    }
                }
            } else if !rootPath.isEmpty {
                let prefix = rootPath + "/"
                if filePath.hasPrefix(prefix) {
                    let relative = String(filePath.dropFirst(prefix.count))
                    if !relative.isEmpty {
                        return .worktreeRelative(normalizeRelativePath(relative))
                    }
                }
            }
        }
        return .standaloneFile(name: standardizedFile.lastPathComponent)
    }

    /// Normalized path string formatted for clipboard reference output.
    public var displayPath: String {
        switch self {
        case .worktreeRelative(let path):
            return Self.normalizeRelativePath(path)
        case .standaloneFile(let name):
            return name
        }
    }

    private static func normalizeRelativePath(_ rawPath: String) -> String {
        var normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        while true {
            if normalized.hasPrefix("./") {
                normalized.removeFirst(2)
            } else if normalized.hasPrefix("/") {
                normalized.removeFirst()
            } else {
                break
            }
        }
        return normalized
    }
}

struct RichTextDocument: Sendable, Equatable, Hashable {
    var blocks: [RichTextBlock]
}

enum RichTextBlock: Sendable, Equatable, Hashable {
    case heading(level: Int, content: [RichTextInline])
    case paragraph([RichTextInline])
    case codeBlock(language: String?, code: String)
    case blockQuote([RichTextBlock])
    case list(kind: ListKind, items: [RichTextListItem])
    case thematicBreak
    case table(headers: [[RichTextInline]], rows: [[[RichTextInline]]])
}

struct RichTextListItem: Sendable, Equatable, Hashable {
    var taskState: TaskListState?
    var blocks: [RichTextBlock]
}

enum ListKind: Sendable, Equatable, Hashable {
    case unordered
    case ordered(start: Int)
}

enum TaskListState: Sendable, Equatable, Hashable {
    case unchecked
    case checked
}

enum RichTextInline: Sendable, Equatable, Hashable {
    case text(String)
    case emphasis([RichTextInline])
    case strong([RichTextInline])
    case strikethrough([RichTextInline])
    case code(String)
    case link(destination: String, title: String?, content: [RichTextInline])
    case image(source: String, altText: String)
    case lineBreak(hard: Bool)
}

enum ClipboardURLSanitizer {
    static func sanitize(_ rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        var schemeBytes: [UInt8] = []
        var foundColon = false

        for byte in trimmed.utf8 {
            if byte <= 0x20 || byte == 0x7F {
                continue
            }
            if byte == UInt8(ascii: ":") {
                foundColon = true
                break
            }
            if byte == UInt8(ascii: "/") || byte == UInt8(ascii: "?") || byte == UInt8(ascii: "#") {
                return trimmed
            }
            if byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") {
                schemeBytes.append(byte &+ 32)
            } else {
                schemeBytes.append(byte)
            }
        }

        guard foundColon else {
            return trimmed
        }

        switch String(decoding: schemeBytes, as: UTF8.self) {
        case "http", "https", "mailto":
            return trimmed
        default:
            return nil
        }
    }
}
