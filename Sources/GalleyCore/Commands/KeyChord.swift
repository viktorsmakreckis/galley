import Foundation

public struct KeyModifiers: OptionSet, Sendable, Equatable, Hashable, Codable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let control = KeyModifiers(rawValue: 1 << 3)

    static let allKnown: KeyModifiers = [.command, .shift, .option, .control]

    public var canonicalTokens: [String] {
        var tokens: [String] = []
        if contains(.command) { tokens.append("Cmd") }
        if contains(.shift) { tokens.append("Shift") }
        if contains(.option) { tokens.append("Opt") }
        if contains(.control) { tokens.append("Ctrl") }
        return tokens
    }

    public var macOSSymbols: String {
        var result = ""
        if contains(.control) { result.append("⌃") }
        if contains(.option) { result.append("⌥") }
        if contains(.shift) { result.append("⇧") }
        if contains(.command) { result.append("⌘") }
        return result
    }
}

public enum KeyChordParseError: Error, Sendable, Equatable, Hashable {
    case emptyInput
    case missingKey
    case missingCommandModifier(modifiers: KeyModifiers, key: String)
    case unknownModifier(String)
    case duplicateModifier(KeyModifiers)
    case unsupportedKey(String)
}

public struct KeyChord: Sendable, Equatable, Hashable, Codable, CustomStringConvertible {
    public let key: String
    public let modifiers: KeyModifiers

    public init(key: String, modifiers: KeyModifiers) throws {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw KeyChordParseError.missingKey
        }
        guard let normalizedKey = Self.normalizeKey(trimmedKey) else {
            throw KeyChordParseError.unsupportedKey(trimmedKey)
        }
        let normalizedModifiers = modifiers.intersection(.allKnown)
        guard normalizedModifiers.contains(.command) else {
            throw KeyChordParseError.missingCommandModifier(
                modifiers: normalizedModifiers,
                key: normalizedKey
            )
        }
        self.key = normalizedKey
        self.modifiers = normalizedModifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch Self.parse(raw) {
        case .success(let chord):
            self = chord
        case .failure(let error):
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid KeyChord '\(raw)': \(error)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(canonicalString)
    }

    public static func parse(_ raw: String) -> Result<KeyChord, KeyChordParseError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.emptyInput)
        }

        if let compactResult = parseCompactSymbolPrefix(trimmed) {
            return compactResult
        }

        return parsePlusSeparated(trimmed)
    }

    public var canonicalString: String {
        (modifiers.canonicalTokens + [canonicalKeyToken]).joined(separator: "+")
    }

    public var displayString: String {
        modifiers.macOSSymbols + displayKeyToken
    }

    public var keyEquivalent: String {
        switch key {
        case "return":
            return "\r"
        case "escape":
            return "\u{001B}"
        case "tab":
            return "\t"
        case "space":
            return " "
        case "delete":
            return "\u{0008}"
        case "up":
            return "\u{F700}"
        case "down":
            return "\u{F701}"
        case "left":
            return "\u{F702}"
        case "right":
            return "\u{F703}"
        case "f1":
            return "\u{F704}"
        case "f2":
            return "\u{F705}"
        case "f3":
            return "\u{F706}"
        case "f4":
            return "\u{F707}"
        case "f5":
            return "\u{F708}"
        case "f6":
            return "\u{F709}"
        case "f7":
            return "\u{F70A}"
        case "f8":
            return "\u{F70B}"
        case "f9":
            return "\u{F70C}"
        case "f10":
            return "\u{F70D}"
        case "f11":
            return "\u{F70E}"
        case "f12":
            return "\u{F70F}"
        default:
            return key
        }
    }

    public var description: String {
        canonicalString
    }

    private var canonicalKeyToken: String {
        if key.count == 1, let scalar = key.unicodeScalars.first, (0x61...0x7A).contains(scalar.value) {
            return key.uppercased()
        }
        switch key {
        case "return":
            return "Return"
        case "escape":
            return "Escape"
        case "tab":
            return "Tab"
        case "space":
            return "Space"
        case "delete":
            return "Delete"
        case "up":
            return "Up"
        case "down":
            return "Down"
        case "left":
            return "Left"
        case "right":
            return "Right"
        case "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
            return key.uppercased()
        default:
            return key
        }
    }

    private var displayKeyToken: String {
        if key.count == 1, let scalar = key.unicodeScalars.first, (0x61...0x7A).contains(scalar.value) {
            return key.uppercased()
        }
        switch key {
        case "return":
            return "↩"
        case "escape":
            return "⎋"
        case "tab":
            return "⇥"
        case "space":
            return "Space"
        case "delete":
            return "⌫"
        case "up":
            return "↑"
        case "down":
            return "↓"
        case "left":
            return "←"
        case "right":
            return "→"
        case "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
            return key.uppercased()
        default:
            return key
        }
    }

    private static func parseCompactSymbolPrefix(_ trimmed: String) -> Result<KeyChord, KeyChordParseError>? {
        var index = trimmed.startIndex
        var symbolModifiers: [KeyModifiers] = []

        while index < trimmed.endIndex, let modifier = parseModifierSymbol(trimmed[index]) {
            symbolModifiers.append(modifier)
            index = trimmed.index(after: index)
        }

        guard !symbolModifiers.isEmpty else {
            return nil
        }

        let remainder = trimmed[index...].trimmingCharacters(in: .whitespacesAndNewlines)
        if remainder.contains("+") && remainder != "+" {
            return nil
        }

        var modifiers: KeyModifiers = []
        for modifier in symbolModifiers {
            if modifiers.contains(modifier) {
                return .failure(.duplicateModifier(modifier))
            }
            modifiers.insert(modifier)
        }

        guard !remainder.isEmpty else {
            return .failure(.missingKey)
        }

        if let trailingModifier = parseModifierToken(remainder) {
            if modifiers.contains(trailingModifier) {
                return .failure(.duplicateModifier(trailingModifier))
            }
            return .failure(.missingKey)
        }

        return buildResult(keyToken: remainder, modifiers: modifiers)
    }

    private static func parsePlusSeparated(_ trimmed: String) -> Result<KeyChord, KeyChordParseError> {
        let modifierTokens: [String]
        let keyToken: String

        if trimmed == "+" {
            modifierTokens = []
            keyToken = "+"
        } else {
            let parts = trimmed
                .split(separator: "+", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

            if parts.count >= 3 && parts[parts.count - 1].isEmpty && parts[parts.count - 2].isEmpty {
                modifierTokens = Array(parts.dropLast(2))
                keyToken = "+"
            } else {
                modifierTokens = Array(parts.dropLast(1))
                keyToken = parts.last ?? ""
            }
        }

        var modifiers: KeyModifiers = []
        for token in modifierTokens {
            guard let modifier = parseModifierToken(token) else {
                return .failure(.unknownModifier(token))
            }
            if modifiers.contains(modifier) {
                return .failure(.duplicateModifier(modifier))
            }
            modifiers.insert(modifier)
        }

        guard !keyToken.isEmpty else {
            return .failure(.missingKey)
        }

        if let trailingModifier = parseModifierToken(keyToken) {
            if modifiers.contains(trailingModifier) {
                return .failure(.duplicateModifier(trailingModifier))
            }
            return .failure(.missingKey)
        }

        return buildResult(keyToken: keyToken, modifiers: modifiers)
    }

    private static func buildResult(
        keyToken: String,
        modifiers: KeyModifiers
    ) -> Result<KeyChord, KeyChordParseError> {
        do {
            return .success(try KeyChord(key: keyToken, modifiers: modifiers))
        } catch let error as KeyChordParseError {
            return .failure(error)
        } catch {
            return .failure(.unsupportedKey(keyToken))
        }
    }

    private static func parseModifierSymbol(_ character: Character) -> KeyModifiers? {
        switch character {
        case "⌘":
            return .command
        case "⇧":
            return .shift
        case "⌥":
            return .option
        case "⌃":
            return .control
        default:
            return nil
        }
    }

    private static func parseModifierToken(_ token: String) -> KeyModifiers? {
        switch token.lowercased() {
        case "cmd", "command", "super", "meta", "⌘":
            return .command
        case "shift", "⇧":
            return .shift
        case "opt", "option", "alt", "⌥":
            return .option
        case "ctrl", "control", "⌃":
            return .control
        default:
            return nil
        }
    }

    private static func normalizeKey(_ token: String) -> String? {
        if token.count == 1, let scalar = token.unicodeScalars.first, token.unicodeScalars.count == 1 {
            let value = scalar.value
            if (0x61...0x7A).contains(value) {
                return token
            }
            if (0x41...0x5A).contains(value) {
                return String(UnicodeScalar(value + 32)!)
            }
            if (0x30...0x39).contains(value) {
                return token
            }
            if supportedPunctuation.contains(token) {
                return token
            }
            return nil
        }

        switch token.lowercased() {
        case "plus":
            return "+"
        case "minus":
            return "-"
        case "backslash":
            return "\\"
        case "leftbracket":
            return "["
        case "rightbracket":
            return "]"
        case "return", "enter":
            return "return"
        case "escape", "esc":
            return "escape"
        case "tab":
            return "tab"
        case "space":
            return "space"
        case "delete", "backspace":
            return "delete"
        case "up":
            return "up"
        case "down":
            return "down"
        case "left":
            return "left"
        case "right":
            return "right"
        case "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
            return token.lowercased()
        default:
            return nil
        }
    }

    private static let supportedPunctuation: Set<String> = [
        "\\", "[", "]", "/", ",", ".", ";", "'", "-", "=", "`", "+"
    ]
}
