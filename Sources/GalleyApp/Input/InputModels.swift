import AppKit
import Foundation
import GalleyCore

public struct ClipboardDocumentContext: Sendable, Equatable {
    public let fileURL: URL?
    public let worktreeRootURL: URL?
    public let fallbackTitle: String
    public let hasActiveDocument: Bool

    public init(
        fileURL: URL?,
        worktreeRootURL: URL?,
        fallbackTitle: String = "Untitled",
        hasActiveDocument: Bool
    ) {
        self.fileURL = fileURL
        self.worktreeRootURL = worktreeRootURL
        self.fallbackTitle = fallbackTitle.isEmpty ? "Untitled" : fallbackTitle
        self.hasActiveDocument = hasActiveDocument
    }

    public func resolveLocation() -> ClipboardDocumentLocation {
        if let fileURL {
            return ClipboardDocumentLocation.resolve(
                fileURL: fileURL,
                worktreeRootURL: worktreeRootURL
            )
        }
        return .standaloneFile(name: fallbackTitle)
    }
}

public enum ClipboardWriteResult: Sendable, Equatable {
    case wroteMarkdown(String)
    case wroteRichText(RenderedRichTextPayload)
    case wrotePathReference(String)
    case blockedByMarkedText
    case emptySelection
    case unavailable
}

public enum InputRouteDecision {
    case passThroughToTextInputContext
    case dispatchMenuCommand(CommandDescriptor, normalizedEvent: NSEvent)
    case consumeSupersededDefaultChord(CommandId)
    case passThroughToAppKit
}

@MainActor
public protocol GalleyPaletteFocusSource: AnyObject {
    var isPaletteActive: Bool { get }
    var paletteWindow: NSWindow? { get }
}

public extension GalleyPaletteFocusSource {
    var paletteWindow: NSWindow? { nil }
}

@MainActor
public protocol GalleyInputContextProviding: AnyObject {
    func currentFocusContext() -> FocusContext
    func currentClipboardDocumentContext() -> ClipboardDocumentContext
    func hasExplicitFocusContextOverride() -> Bool
    func validateCommand(_ commandId: CommandId) -> Bool
}

public extension KeyChord {
    var appKitModifierMask: NSEvent.ModifierFlags {
        var mask: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { mask.insert(.command) }
        if modifiers.contains(.shift) { mask.insert(.shift) }
        if modifiers.contains(.option) { mask.insert(.option) }
        if modifiers.contains(.control) { mask.insert(.control) }
        return mask
    }

    var menuKeyEquivalent: String {
        if modifiers.contains(.shift),
           key.count == 1,
           let scalar = key.unicodeScalars.first,
           (0x61...0x7A).contains(scalar.value)
        {
            return key.uppercased()
        }
        return keyEquivalent
    }

    var menuModifierMask: NSEvent.ModifierFlags {
        appKitModifierMask
    }
}
