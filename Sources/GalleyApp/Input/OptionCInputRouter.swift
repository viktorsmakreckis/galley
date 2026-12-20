import AppKit
import GalleyCore

@MainActor
public final class OptionCInputRouter {
    public let activeRegistry: CommandRegistry
    public let defaultRegistry: CommandRegistry

    public init(
        activeRegistry: CommandRegistry,
        defaultRegistry: CommandRegistry = .default
    ) {
        self.activeRegistry = activeRegistry
        self.defaultRegistry = defaultRegistry
    }

    public func route(event: NSEvent) -> InputRouteDecision {
        guard event.type == .keyDown else {
            return .passThroughToAppKit
        }
        guard event.modifierFlags.contains(.command) else {
            return .passThroughToTextInputContext
        }
        guard let chord = KeyEventTranslator.keyChord(from: event) else {
            return .passThroughToAppKit
        }
        if let descriptor = activeRegistry.descriptor(forChord: chord) {
            let normalizedEvent = KeyEventTranslator.makeMenuMatchingEvent(from: event, matching: chord)
            return .dispatchMenuCommand(descriptor, normalizedEvent: normalizedEvent)
        }
        if let superseded = defaultRegistry.descriptor(forChord: chord) {
            return .consumeSupersededDefaultChord(superseded.id)
        }
        return .passThroughToAppKit
    }
}
