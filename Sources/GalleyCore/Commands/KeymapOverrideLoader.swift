import Foundation

public enum KeymapDiagnosticSeverity: String, Sendable, Equatable, Hashable {
    case warning
    case error
}

public enum KeymapDiagnosticReason: Sendable, Equatable, Hashable {
    case ioFailure(message: String)
    case malformedJSON(message: String)
    case unknownCommand(key: String)
    case invalidBindingValue(command: CommandId)
    case nonCommandChordRejected(command: CommandId, rawChord: String)
    case invalidChordSyntax(command: CommandId, rawChord: String, error: KeyChordParseError)
    case duplicateChordOverride(command: CommandId, existingCommand: CommandId, chord: KeyChord)
    case displacedDefaultChord(displacedCommand: CommandId, claimedBy: CommandId, chord: KeyChord)
}

public struct KeymapDiagnostic: Sendable, Equatable, Hashable {
    public let severity: KeymapDiagnosticSeverity
    public let reason: KeymapDiagnosticReason

    public init(severity: KeymapDiagnosticSeverity, reason: KeymapDiagnosticReason) {
        self.severity = severity
        self.reason = reason
    }
}

public enum KeymapLoadSource: Sendable, Equatable, Hashable {
    case defaultMissingFile
    case loadedFile(processedEntries: Int, appliedOverrides: Int)
    case fallbackToDefaults
}

public struct KeymapLoadResult: Sendable, Equatable {
    public let source: KeymapLoadSource
    public let registry: CommandRegistry
    public let diagnostics: [KeymapDiagnostic]

    public init(
        source: KeymapLoadSource,
        registry: CommandRegistry,
        diagnostics: [KeymapDiagnostic]
    ) {
        self.source = source
        self.registry = registry
        self.diagnostics = diagnostics
    }
}

public struct KeymapOverrideLoader: Sendable {
    public static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("galley", isDirectory: true)
            .appendingPathComponent("keymap.json", isDirectory: false)
    }

    public let fileURL: URL
    public let baseRegistry: CommandRegistry

    public init(
        fileURL: URL = KeymapOverrideLoader.defaultFileURL,
        baseRegistry: CommandRegistry = .default
    ) {
        self.fileURL = fileURL
        self.baseRegistry = baseRegistry
    }

    public func load() -> KeymapLoadResult {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            if Self.isMissingFileError(error) {
                return KeymapLoadResult(
                    source: .defaultMissingFile,
                    registry: baseRegistry,
                    diagnostics: []
                )
            }
            return KeymapLoadResult(
                source: .fallbackToDefaults,
                registry: baseRegistry,
                diagnostics: [
                    KeymapDiagnostic(
                        severity: .error,
                        reason: .ioFailure(message: error.localizedDescription)
                    )
                ]
            )
        }
        return load(data: data)
    }

    public func load(data: Data) -> KeymapLoadResult {
        let decoded: [String: RawBindingValue]
        do {
            decoded = try JSONDecoder().decode([String: RawBindingValue].self, from: data)
        } catch {
            return KeymapLoadResult(
                source: .fallbackToDefaults,
                registry: baseRegistry,
                diagnostics: [
                    KeymapDiagnostic(
                        severity: .error,
                        reason: .malformedJSON(message: error.localizedDescription)
                    )
                ]
            )
        }

        var overrides: [CommandId: KeyChord?] = [:]
        var parseDiagnostics: [KeymapDiagnostic] = []

        for rawKey in decoded.keys.sorted() {
            guard let commandId = CommandId(rawValue: rawKey) else {
                parseDiagnostics.append(
                    KeymapDiagnostic(
                        severity: .warning,
                        reason: .unknownCommand(key: rawKey)
                    )
                )
                continue
            }

            switch decoded[rawKey]! {
            case .unbound:
                overrides[commandId] = .some(nil)
            case .invalidType:
                parseDiagnostics.append(
                    KeymapDiagnostic(
                        severity: .warning,
                        reason: .invalidBindingValue(command: commandId)
                    )
                )
            case .chord(let rawChord):
                switch KeyChord.parse(rawChord) {
                case .success(let chord):
                    overrides[commandId] = chord
                case .failure(.missingCommandModifier):
                    parseDiagnostics.append(
                        KeymapDiagnostic(
                            severity: .warning,
                            reason: .nonCommandChordRejected(
                                command: commandId,
                                rawChord: rawChord
                            )
                        )
                    )
                case .failure(let error):
                    parseDiagnostics.append(
                        KeymapDiagnostic(
                            severity: .warning,
                            reason: .invalidChordSyntax(
                                command: commandId,
                                rawChord: rawChord,
                                error: error
                            )
                        )
                    )
                }
            }
        }

        let (mergedRegistry, mergeDiagnostics) = baseRegistry.applying(overrides: overrides)
        let duplicateCount = mergeDiagnostics.reduce(into: 0) { count, diagnostic in
            if case .duplicateChordOverride = diagnostic.reason {
                count += 1
            }
        }
        let appliedOverrides = overrides.count - duplicateCount

        return KeymapLoadResult(
            source: .loadedFile(
                processedEntries: decoded.count,
                appliedOverrides: appliedOverrides
            ),
            registry: mergedRegistry,
            diagnostics: parseDiagnostics + mergeDiagnostics
        )
    }

    private static func isMissingFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            if underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT) {
                return true
            }
        }
        return false
    }

    private enum RawBindingValue: Decodable {
        case chord(String)
        case unbound
        case invalidType

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .unbound
            } else if let string = try? container.decode(String.self) {
                self = .chord(string)
            } else {
                self = .invalidType
            }
        }
    }
}
