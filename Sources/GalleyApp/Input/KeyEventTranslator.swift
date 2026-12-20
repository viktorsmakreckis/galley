import AppKit
import GalleyCore

@MainActor
public enum KeyEventTranslator {
    public static let relevantModifiers: NSEvent.ModifierFlags = [
        .command,
        .shift,
        .option,
        .control
    ]

    public static func keyChord(from event: NSEvent) -> KeyChord? {
        guard event.type == .keyDown else {
            return nil
        }
        let flags = event.modifierFlags.intersection(relevantModifiers)
        guard flags.contains(.command) else {
            return nil
        }

        var modifiers: KeyModifiers = [.command]
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }

        let keyToken = resolveKeyToken(
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            characters: event.characters,
            keyCode: event.keyCode,
            includesShift: flags.contains(.shift)
        )
        guard let keyToken else {
            return nil
        }
        return try? KeyChord(key: keyToken, modifiers: modifiers)
    }

    public static func makeMenuMatchingEvent(from event: NSEvent, matching chord: KeyChord) -> NSEvent {
        let targetEquivalent = chord.menuKeyEquivalent
        let targetModifiers = chord.menuModifierMask
        let currentRelevant = event.modifierFlags.intersection(relevantModifiers)

        if currentRelevant == targetModifiers,
           event.characters == targetEquivalent,
           event.charactersIgnoringModifiers == targetEquivalent
        {
            return event
        }

        let preservedFlags = event.modifierFlags.subtracting(relevantModifiers)
        let normalizedFlags = preservedFlags.union(targetModifiers)

        return NSEvent.keyEvent(
            with: .keyDown,
            location: event.locationInWindow,
            modifierFlags: normalizedFlags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: targetEquivalent,
            charactersIgnoringModifiers: targetEquivalent,
            isARepeat: event.isARepeat,
            keyCode: event.keyCode
        ) ?? event
    }

    private static func resolveKeyToken(
        charactersIgnoringModifiers: String?,
        characters: String?,
        keyCode: UInt16,
        includesShift: Bool
    ) -> String? {
        if let raw = charactersIgnoringModifiers, !raw.isEmpty {
            if let mapped = mapCharacterString(raw, includesShift: includesShift) {
                return mapped
            }
        }
        if let raw = characters, !raw.isEmpty {
            if let mapped = mapCharacterString(raw, includesShift: includesShift) {
                return mapped
            }
        }
        return mapUnambiguousKeyCode(keyCode)
    }

    private static func mapCharacterString(_ raw: String, includesShift: Bool) -> String? {
        guard let scalar = raw.unicodeScalars.first, raw.unicodeScalars.count == 1 else {
            return nil
        }
        let value = scalar.value

        if (0x61...0x7A).contains(value) {
            return raw
        }
        if (0x41...0x5A).contains(value) {
            return String(UnicodeScalar(value + 32)!)
        }
        if (0x30...0x39).contains(value) {
            return raw
        }

        switch value {
        case 0x0D, 0x03:
            return "return"
        case 0x1B:
            return "escape"
        case 0x09, 0x19:
            return "tab"
        case 0x20:
            return "space"
        case 0x08, 0x7F, 0xF728:
            return "delete"
        case 0xF700:
            return "up"
        case 0xF701:
            return "down"
        case 0xF702:
            return "left"
        case 0xF703:
            return "right"
        case 0xF704...0xF70F:
            return "f\(Int(value - 0xF704) + 1)"
        default:
            break
        }

        switch raw {
        case "\\", "[", "]", "/", ",", ".", ";", "'", "-", "=", "`", "+":
            return raw
        case "|":
            return "\\"
        case "{":
            return "["
        case "}":
            return "]"
        case "?":
            return "/"
        case "<":
            return ","
        case ">":
            return "."
        case ":":
            return ";"
        case "\"":
            return "'"
        case "_":
            return "-"
        case "~":
            return "`"
        default:
            break
        }

        if includesShift {
            switch raw {
            case "!": return "1"
            case "@": return "2"
            case "#": return "3"
            case "$": return "4"
            case "%": return "5"
            case "^": return "6"
            case "&": return "7"
            case "*": return "8"
            case "(": return "9"
            case ")": return "0"
            default: break
            }
        }

        return nil
    }

    private static func mapUnambiguousKeyCode(_ keyCode: UInt16) -> String? {
        switch keyCode {
        case 36, 76: return "return"
        case 53: return "escape"
        case 48: return "tab"
        case 49: return "space"
        case 51, 117: return "delete"
        case 123: return "left"
        case 124: return "right"
        case 125: return "down"
        case 126: return "up"
        case 122: return "f1"
        case 120: return "f2"
        case 99: return "f3"
        case 118: return "f4"
        case 96: return "f5"
        case 97: return "f6"
        case 98: return "f7"
        case 100: return "f8"
        case 101: return "f9"
        case 109: return "f10"
        case 103: return "f11"
        case 111: return "f12"
        default: return nil
        }
    }
}
