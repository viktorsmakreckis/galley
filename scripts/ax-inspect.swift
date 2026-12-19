#!/usr/bin/env swift

import ApplicationServices
import Darwin
import Foundation

struct UTF16TextRange: Encodable, Equatable {
    let location: Int
    let length: Int

    var cfRange: CFRange {
        CFRange(location: location, length: length)
    }

    var formatted: String {
        "{location: \(location), length: \(length)}"
    }
}

struct InspectionConfig: Equatable {
    let pid: pid_t
    let jsonOutput: Bool
    let explicitRange: UTF16TextRange?
    let assertCleanProse: Bool
    let timeoutSeconds: Double
}

enum CLIAction: Equatable {
    case showHelp
    case inspect(InspectionConfig)
}

enum CLIParseError: Error, CustomStringConvertible {
    case missingPID
    case duplicatePID(String)
    case invalidPID(String)
    case missingFlagValue(String)
    case invalidRange(String)
    case invalidTimeout(String)
    case unknownFlag(String)

    var description: String {
        switch self {
        case .missingPID:
            return "Missing required <pid> argument."
        case .duplicatePID(let value):
            return "Unexpected extra positional argument '\(value)'."
        case .invalidPID(let value):
            return "Invalid <pid> '\(value)'. Expected a positive 32-bit process ID."
        case .missingFlagValue(let flag):
            return "Missing value for \(flag)."
        case .invalidRange(let value):
            return "Invalid --range value '\(value)'. Expected <loc>,<len> with non-negative integers."
        case .invalidTimeout(let value):
            return "Invalid --timeout value '\(value)'. Expected a finite non-negative number of seconds."
        case .unknownFlag(let flag):
            return "Unknown option '\(flag)'."
        }
    }
}

enum ExitCode: Int32 {
    case ok = 0
    case error = 1
    case untrustedAccessibility = 2
    case cleanProseAssertionFailed = 3
}

struct AXElementBox: Hashable {
    let element: AXUIElement

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }

    static func == (lhs: AXElementBox, rhs: AXElementBox) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

struct RangeStringQuery: Encodable {
    let range: UTF16TextRange
    let status: String
    let text: String?
}

struct TextAreaSnapshot: Encodable {
    let role: String?
    let subrole: String?
    let title: String?
    let description: String?
    let numberOfCharacters: Int?
    let selectedTextRange: UTF16TextRange?
    let visibleCharacterRange: UTF16TextRange?
    let valueStatus: String
    let value: String?
    let stringForFullRange: RangeStringQuery
    let stringForSampleRange: RangeStringQuery
    let attributedStringForSampleRange: RangeStringQuery
}

enum ProseSource: String, Encodable {
    case axValue = "AXValue"
    case axStringForFullRange = "AXStringForRange(full)"
    case axStringForSampleRange = "AXStringForRange(sample)"
    case axAttributedStringForSampleRange = "AXAttributedStringForRange(sample)"
}

struct DelimiterFinding: Encodable, Equatable {
    let source: ProseSource
    let rule: String
    let token: String
    let line: Int
    let utf16Offset: Int
    let excerpt: String
}

struct ProseAuditReport: Encodable {
    let passed: Bool
    let suspiciousMatches: [DelimiterFinding]
    let forbiddenTokenMatches: [DelimiterFinding]
    let unavailableSources: [String]
}

struct InspectionReport: Encodable {
    let pid: Int32
    let trusted: Bool
    let windowCount: Int
    let windowTitle: String?
    let discoveryElapsedMs: Double
    let textArea: TextAreaSnapshot
    let audit: ProseAuditReport
}

struct ErrorReport: Encodable {
    let pid: Int32?
    let trusted: Bool
    let errorCode: String
    let message: String
}

struct DiscoveryResult {
    let windowCount: Int
    let windowTitle: String?
    let textArea: AXUIElement
    let elapsedMs: Double
}

enum DiscoveryFailure: Error, CustomStringConvertible {
    case processExited(pid_t)
    case noWindows(timeoutSeconds: Double, lastError: AXError?)
    case noTextArea(windowCount: Int, timeoutSeconds: Double)

    var errorCode: String {
        switch self {
        case .processExited:
            return "process_not_found"
        case .noWindows:
            return "no_windows_found"
        case .noTextArea:
            return "no_text_area_found"
        }
    }

    var description: String {
        switch self {
        case .processExited(let pid):
            return "Target process \(pid) does not exist or exited."
        case .noWindows(let timeout, let lastError):
            let suffix = lastError.map { " (last AXError: \(axErrorName($0)))" } ?? ""
            return String(format: "No AXWindow appeared within %.2fs%@.", timeout, suffix)
        case .noTextArea(let windowCount, let timeout):
            return String(
                format: "Found %d window(s), but no AXTextArea appeared within %.2fs.",
                windowCount,
                timeout
            )
        }
    }
}

let usageText = """
Usage: swift scripts/ax-inspect.swift <pid> [options]

Inspect a live running Galley.app process via macOS AXUIElement and audit
exposed AXTextArea prose for leaked raw Markdown delimiters.

Arguments:
  <pid>                     Target process ID (positive integer)

Options:
  --json                    Emit structured JSON report to stdout
  --range <loc>,<len>       UTF-16 range for AXStringForRange and AXAttributedStringForRange
  --assert-clean-prose      Exit non-zero (code 3) if leaked Markdown delimiters are found
  --timeout <seconds>       Max seconds to poll for window and AXTextArea (default: 3.0)
  -h, --help                Show this usage message

Exit codes:
  0  Inspection succeeded (and clean prose check passed if requested)
  1  Invalid arguments or target process/window/AXTextArea unavailable
  2  macOS TCC Accessibility permission not granted (AXIsProcessTrusted() == false)
  3  --assert-clean-prose failed (leaked delimiter tokens or unreadable AX prose)
"""

func parseRange(_ raw: String) -> UTF16TextRange? {
    let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
    guard parts.count == 2,
          let location = Int(parts[0]),
          let length = Int(parts[1]),
          location >= 0,
          length >= 0
    else {
        return nil
    }
    return UTF16TextRange(location: location, length: length)
}

func parseCLIArguments(_ arguments: [String]) -> Result<CLIAction, CLIParseError> {
    var pid: pid_t?
    var jsonOutput = false
    var explicitRange: UTF16TextRange?
    var assertCleanProse = false
    var timeoutSeconds = 3.0

    var index = 1
    while index < arguments.count {
        let arg = arguments[index]

        if arg == "-h" || arg == "--help" {
            return .success(.showHelp)
        } else if arg == "--json" {
            jsonOutput = true
            index += 1
        } else if arg == "--assert-clean-prose" {
            assertCleanProse = true
            index += 1
        } else if arg == "--range" {
            guard index + 1 < arguments.count else {
                return .failure(.missingFlagValue("--range"))
            }
            let raw = arguments[index + 1]
            guard let parsed = parseRange(raw) else {
                return .failure(.invalidRange(raw))
            }
            explicitRange = parsed
            index += 2
        } else if arg.hasPrefix("--range=") {
            let raw = String(arg.dropFirst("--range=".count))
            guard let parsed = parseRange(raw) else {
                return .failure(.invalidRange(raw))
            }
            explicitRange = parsed
            index += 1
        } else if arg == "--timeout" {
            guard index + 1 < arguments.count else {
                return .failure(.missingFlagValue("--timeout"))
            }
            let raw = arguments[index + 1]
            guard let parsed = Double(raw), parsed.isFinite, parsed >= 0 else {
                return .failure(.invalidTimeout(raw))
            }
            timeoutSeconds = parsed
            index += 2
        } else if arg.hasPrefix("--timeout=") {
            let raw = String(arg.dropFirst("--timeout=".count))
            guard let parsed = Double(raw), parsed.isFinite, parsed >= 0 else {
                return .failure(.invalidTimeout(raw))
            }
            timeoutSeconds = parsed
            index += 1
        } else if arg.hasPrefix("-") {
            return .failure(.unknownFlag(arg))
        } else {
            if pid != nil {
                return .failure(.duplicatePID(arg))
            }
            guard let parsed = Int32(arg), parsed > 0 else {
                return .failure(.invalidPID(arg))
            }
            pid = parsed
            index += 1
        }
    }

    guard let resolvedPID = pid else {
        return .failure(.missingPID)
    }

    return .success(
        .inspect(
            InspectionConfig(
                pid: resolvedPID,
                jsonOutput: jsonOutput,
                explicitRange: explicitRange,
                assertCleanProse: assertCleanProse,
                timeoutSeconds: timeoutSeconds
            )
        )
    )
}

func axErrorName(_ error: AXError) -> String {
    switch error {
    case .success:
        return "success"
    case .failure:
        return "failure"
    case .illegalArgument:
        return "illegalArgument"
    case .invalidUIElement:
        return "invalidUIElement"
    case .invalidUIElementObserver:
        return "invalidUIElementObserver"
    case .cannotComplete:
        return "cannotComplete"
    case .attributeUnsupported:
        return "attributeUnsupported"
    case .actionUnsupported:
        return "actionUnsupported"
    case .notificationUnsupported:
        return "notificationUnsupported"
    case .notImplemented:
        return "notImplemented"
    case .notificationAlreadyRegistered:
        return "notificationAlreadyRegistered"
    case .notificationNotRegistered:
        return "notificationNotRegistered"
    case .apiDisabled:
        return "apiDisabled"
    case .noValue:
        return "noValue"
    case .parameterizedAttributeUnsupported:
        return "parameterizedAttributeUnsupported"
    case .notEnoughPrecision:
        return "notEnoughPrecision"
    @unknown default:
        return "unknown(\(error.rawValue))"
    }
}

func copyRawAttribute(_ element: AXUIElement, attribute: String) -> (AXError, CFTypeRef?) {
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return (error, value)
}

func copyStringAttribute(_ element: AXUIElement, attribute: String) -> (AXError, String?) {
    let (error, raw) = copyRawAttribute(element, attribute: attribute)
    guard error == .success, let raw else {
        return (error, nil)
    }
    return (error, raw as? String)
}

func copyIntAttribute(_ element: AXUIElement, attribute: String) -> (AXError, Int?) {
    let (error, raw) = copyRawAttribute(element, attribute: attribute)
    guard error == .success, let raw else {
        return (error, nil)
    }
    return (error, (raw as? NSNumber)?.intValue)
}

func copyRangeAttribute(_ element: AXUIElement, attribute: String) -> (AXError, UTF16TextRange?) {
    let (error, raw) = copyRawAttribute(element, attribute: attribute)
    guard error == .success, let raw, CFGetTypeID(raw) == AXValueGetTypeID() else {
        return (error, nil)
    }
    let axValue = unsafeDowncast(raw, to: AXValue.self)
    guard AXValueGetType(axValue) == .cfRange else {
        return (.failure, nil)
    }
    var range = CFRange(location: 0, length: 0)
    guard AXValueGetValue(axValue, .cfRange, &range) else {
        return (.failure, nil)
    }
    return (.success, UTF16TextRange(location: range.location, length: range.length))
}

func copyElementArrayAttribute(_ element: AXUIElement, attribute: String) -> (AXError, [AXUIElement]) {
    let (error, raw) = copyRawAttribute(element, attribute: attribute)
    guard error == .success, let raw, let items = raw as? [AnyObject] else {
        return (error, [])
    }
    var elements: [AXUIElement] = []
    elements.reserveCapacity(items.count)
    for item in items where CFGetTypeID(item) == AXUIElementGetTypeID() {
        elements.append(unsafeDowncast(item, to: AXUIElement.self))
    }
    return (.success, elements)
}

func copyElementAttribute(_ element: AXUIElement, attribute: String) -> (AXError, AXUIElement?) {
    let (error, raw) = copyRawAttribute(element, attribute: attribute)
    guard error == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
        return (error, nil)
    }
    return (.success, unsafeDowncast(raw, to: AXUIElement.self))
}

func copyParameterizedString(
    _ element: AXUIElement,
    attribute: String,
    range: UTF16TextRange,
    extractAttributed: Bool
) -> RangeStringQuery {
    var cfRange = range.cfRange
    guard let parameter = AXValueCreate(.cfRange, &cfRange) else {
        return RangeStringQuery(range: range, status: "failedToCreateCFRange", text: nil)
    }
    var raw: CFTypeRef?
    let error = AXUIElementCopyParameterizedAttributeValue(
        element,
        attribute as CFString,
        parameter,
        &raw
    )
    guard error == .success, let raw else {
        return RangeStringQuery(range: range, status: axErrorName(error), text: nil)
    }

    if extractAttributed {
        if let attributed = raw as? NSAttributedString {
            return RangeStringQuery(range: range, status: "success", text: attributed.string)
        }
        if let plain = raw as? String {
            return RangeStringQuery(range: range, status: "success", text: plain)
        }
        return RangeStringQuery(range: range, status: "unexpectedType", text: nil)
    }

    if let plain = raw as? String {
        return RangeStringQuery(range: range, status: "success", text: plain)
    }
    if let attributed = raw as? NSAttributedString {
        return RangeStringQuery(range: range, status: "success", text: attributed.string)
    }
    return RangeStringQuery(range: range, status: "unexpectedType", text: nil)
}

func isProcessAlive(_ pid: pid_t) -> Bool {
    if kill(pid, 0) == 0 {
        return true
    }
    return errno != ESRCH
}

func collectWindows(for appElement: AXUIElement) -> (windows: [AXUIElement], lastError: AXError?) {
    let (windowsError, list) = copyElementArrayAttribute(appElement, attribute: kAXWindowsAttribute)
    if !list.isEmpty {
        return (list, nil)
    }

    var fallback: [AXUIElement] = []
    var seen: Set<AXElementBox> = []
    for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
        let (_, element) = copyElementAttribute(appElement, attribute: attr)
        if let element, seen.insert(AXElementBox(element: element)).inserted {
            fallback.append(element)
        }
    }
    return (fallback, fallback.isEmpty ? windowsError : nil)
}

func findFirstTextArea(in root: AXUIElement, maxDepth: Int = 32, maxVisited: Int = 4096) -> AXUIElement? {
    var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
    var head = 0
    var visited: Set<AXElementBox> = [AXElementBox(element: root)]

    while head < queue.count && visited.count <= maxVisited {
        let current = queue[head]
        head += 1

        let (_, role) = copyStringAttribute(current.element, attribute: kAXRoleAttribute)
        if role == (kAXTextAreaRole as String) {
            return current.element
        }
        if current.depth >= maxDepth {
            continue
        }

        for attr in [kAXChildrenAttribute, kAXContentsAttribute] {
            let (_, children) = copyElementArrayAttribute(current.element, attribute: attr)
            for child in children {
                let box = AXElementBox(element: child)
                if visited.insert(box).inserted {
                    queue.append((child, current.depth + 1))
                }
            }
        }
    }

    return nil
}

func discoverTextArea(pid: pid_t, timeoutSeconds: Double) -> Result<DiscoveryResult, DiscoveryFailure> {
    let appElement = AXUIElementCreateApplication(pid)
    let start = ContinuousClock.now
    let deadline = start + Duration.seconds(timeoutSeconds)

    var lastWindowCount = 0
    var lastWindowError: AXError?

    while true {
        if !isProcessAlive(pid) {
            return .failure(.processExited(pid))
        }

        let (windows, windowError) = collectWindows(for: appElement)
        lastWindowCount = windows.count
        lastWindowError = windowError

        for window in windows {
            if let textArea = findFirstTextArea(in: window) {
                let elapsed = start.duration(to: ContinuousClock.now)
                let elapsedMs =
                    Double(elapsed.components.seconds) * 1_000.0
                    + Double(elapsed.components.attoseconds) / 1e15
                let (_, title) = copyStringAttribute(window, attribute: kAXTitleAttribute)
                return .success(
                    DiscoveryResult(
                        windowCount: windows.count,
                        windowTitle: title,
                        textArea: textArea,
                        elapsedMs: elapsedMs
                    )
                )
            }
        }

        if ContinuousClock.now >= deadline {
            break
        }
        usleep(100_000)
    }

    if lastWindowCount == 0 {
        return .failure(.noWindows(timeoutSeconds: timeoutSeconds, lastError: lastWindowError))
    }
    return .failure(.noTextArea(windowCount: lastWindowCount, timeoutSeconds: timeoutSeconds))
}

func defaultSampleRange(fullLength: Int, value: String?) -> UTF16TextRange {
    guard fullLength > 0 else {
        return UTF16TextRange(location: 0, length: 0)
    }
    var length = min(fullLength, 512)
    if let value {
        let utf16 = Array(value.utf16)
        if length > 0 && length < utf16.count {
            let lastUnit = utf16[length - 1]
            if (0xD800...0xDBFF).contains(lastUnit) {
                length -= 1
            }
        }
    }
    return UTF16TextRange(location: 0, length: max(0, length))
}

func queryTextAreaSnapshot(_ element: AXUIElement, explicitRange: UTF16TextRange?) -> TextAreaSnapshot {
    let (_, role) = copyStringAttribute(element, attribute: kAXRoleAttribute)
    let (_, subrole) = copyStringAttribute(element, attribute: kAXSubroleAttribute)
    let (_, title) = copyStringAttribute(element, attribute: kAXTitleAttribute)
    let (_, description) = copyStringAttribute(element, attribute: kAXDescriptionAttribute)
    let (_, numberOfCharacters) = copyIntAttribute(element, attribute: kAXNumberOfCharactersAttribute)
    let (_, selectedRange) = copyRangeAttribute(element, attribute: kAXSelectedTextRangeAttribute)
    let (_, visibleRange) = copyRangeAttribute(element, attribute: kAXVisibleCharacterRangeAttribute)
    let (valueError, value) = copyStringAttribute(element, attribute: kAXValueAttribute)

    let fullLength = numberOfCharacters ?? value?.utf16.count ?? 0
    let fullRange = UTF16TextRange(location: 0, length: max(0, fullLength))
    let sampleRange = explicitRange ?? defaultSampleRange(fullLength: fullLength, value: value)

    let stringForFull = copyParameterizedString(
        element,
        attribute: kAXStringForRangeParameterizedAttribute,
        range: fullRange,
        extractAttributed: false
    )
    let stringForSample = copyParameterizedString(
        element,
        attribute: kAXStringForRangeParameterizedAttribute,
        range: sampleRange,
        extractAttributed: false
    )
    let attributedForSample = copyParameterizedString(
        element,
        attribute: kAXAttributedStringForRangeParameterizedAttribute,
        range: sampleRange,
        extractAttributed: true
    )

    return TextAreaSnapshot(
        role: role,
        subrole: subrole,
        title: title,
        description: description,
        numberOfCharacters: numberOfCharacters,
        selectedTextRange: selectedRange,
        visibleCharacterRange: visibleRange,
        valueStatus: axErrorName(valueError),
        value: value,
        stringForFullRange: stringForFull,
        stringForSampleRange: stringForSample,
        attributedStringForSampleRange: attributedForSample
    )
}

let forbiddenConcealedTokens: [String] = [
    "**plain-text Markdown**",
    "*quiet, readable prose*",
    "`NSTextLayoutManager`",
    "](https://",
    "**boldword**",
    "`token`",
]

struct IndexedLine {
    let lineNumber: Int
    let utf16Offset: Int
    let text: String
}

struct ScalarEntry {
    let scalar: UnicodeScalar
    let utf16Offset: Int
}

func splitIndexedLines(_ text: String) -> [IndexedLine] {
    var lines: [IndexedLine] = []
    let scalars = Array(text.unicodeScalars)
    var index = 0
    var lineNumber = 1
    var lineStartIndex = 0
    var lineStartUTF16 = 0
    var currentUTF16 = 0

    while index < scalars.count {
        let scalar = scalars[index]
        if scalar == "\r" || scalar == "\n" {
            let lineText = String(String.UnicodeScalarView(scalars[lineStartIndex..<index]))
            lines.append(
                IndexedLine(
                    lineNumber: lineNumber,
                    utf16Offset: lineStartUTF16,
                    text: lineText
                )
            )
            currentUTF16 += scalar.utf16.count
            index += 1
            if scalar == "\r", index < scalars.count, scalars[index] == "\n" {
                currentUTF16 += 1
                index += 1
            }
            lineNumber += 1
            lineStartIndex = index
            lineStartUTF16 = currentUTF16
        } else {
            currentUTF16 += scalar.utf16.count
            index += 1
        }
    }

    if lineStartIndex <= scalars.count {
        let lineText = String(String.UnicodeScalarView(scalars[lineStartIndex..<scalars.count]))
        lines.append(
            IndexedLine(
                lineNumber: lineNumber,
                utf16Offset: lineStartUTF16,
                text: lineText
            )
        )
    }

    return lines
}

struct ActiveFence {
    let marker: UnicodeScalar
    let length: Int
}

func detectFenceOpening(in line: String) -> ActiveFence? {
    let scalars = Array(line.unicodeScalars)
    var index = 0
    var leadingSpaces = 0
    while index < scalars.count && scalars[index] == " " && leadingSpaces < 3 {
        leadingSpaces += 1
        index += 1
    }
    guard index < scalars.count else {
        return nil
    }
    let marker = scalars[index]
    guard marker == "`" || marker == "~" else {
        return nil
    }
    var runLength = 0
    while index < scalars.count && scalars[index] == marker {
        runLength += 1
        index += 1
    }
    guard runLength >= 3 else {
        return nil
    }
    if marker == "`" {
        for rest in scalars[index...] where rest == "`" {
            return nil
        }
    }
    return ActiveFence(marker: marker, length: runLength)
}

func isFenceClosing(line: String, active: ActiveFence) -> Bool {
    let scalars = Array(line.unicodeScalars)
    var index = 0
    var leadingSpaces = 0
    while index < scalars.count && scalars[index] == " " && leadingSpaces < 3 {
        leadingSpaces += 1
        index += 1
    }
    var runLength = 0
    while index < scalars.count && scalars[index] == active.marker {
        runLength += 1
        index += 1
    }
    guard runLength >= active.length else {
        return false
    }
    while index < scalars.count {
        if scalars[index] != " " && scalars[index] != "\t" {
            return false
        }
        index += 1
    }
    return true
}

func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
    scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil
}

func isWhitespaceScalar(_ scalar: UnicodeScalar) -> Bool {
    scalar == " " || scalar == "\t" || scalar.properties.isWhitespace
}

func escapeForDisplay(_ text: String) -> String {
    var result = ""
    result.reserveCapacity(text.count)
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\n":
            result.append("\\n")
        case "\r":
            result.append("\\r")
        case "\t":
            result.append("\\t")
        default:
            result.unicodeScalars.append(scalar)
        }
    }
    return result
}

func makeExcerpt(in line: String, utf16OffsetInLine: Int, tokenUTF16Length: Int) -> String {
    let utf16 = line.utf16
    var startOffset = max(0, utf16OffsetInLine - 24)
    var endOffset = min(utf16.count, utf16OffsetInLine + tokenUTF16Length + 32)
    if startOffset > 0 && startOffset < utf16.count {
        let startIdx = utf16.index(utf16.startIndex, offsetBy: startOffset)
        if (0xDC00...0xDFFF).contains(utf16[startIdx]) {
            startOffset -= 1
        }
    }
    if endOffset > startOffset && endOffset < utf16.count {
        let lastIdx = utf16.index(utf16.startIndex, offsetBy: endOffset - 1)
        if (0xD800...0xDBFF).contains(utf16[lastIdx]) {
            endOffset -= 1
        }
    }
    let startIndex = utf16.index(utf16.startIndex, offsetBy: startOffset)
    let endIndex = utf16.index(utf16.startIndex, offsetBy: endOffset)
    let slice = String(decoding: utf16[startIndex..<endIndex], as: UTF16.self)
    let prefix = startOffset > 0 ? "..." : ""
    let suffix = endOffset < utf16.count ? "..." : ""
    return prefix + escapeForDisplay(slice) + suffix
}

func buildScalarEntries(for line: String) -> [ScalarEntry] {
    var entries: [ScalarEntry] = []
    entries.reserveCapacity(line.unicodeScalars.count)
    var offset = 0
    for scalar in line.unicodeScalars {
        entries.append(ScalarEntry(scalar: scalar, utf16Offset: offset))
        offset += scalar.utf16.count
    }
    return entries
}

func startsWithASCII(_ entries: [ScalarEntry], from index: Int, prefix: String) -> Bool {
    let target = Array(prefix.unicodeScalars)
    guard index + target.count <= entries.count else {
        return false
    }
    for offset in 0..<target.count {
        let candidate = entries[index + offset].scalar
        let lowered = candidate.value >= 65 && candidate.value <= 90
            ? UnicodeScalar(candidate.value + 32)!
            : candidate
        if lowered != target[offset] {
            return false
        }
    }
    return true
}

func scanLineForSuspiciousDelimiters(
    _ line: IndexedLine,
    source: ProseSource
) -> [DelimiterFinding] {
    let entries = buildScalarEntries(for: line.text)
    let count = entries.count
    var findings: [DelimiterFinding] = []

    var index = 0
    while index < count {
        let scalar = entries[index].scalar

        if scalar == "*" && index + 1 < count && entries[index + 1].scalar == "*" {
            var end = index + 2
            while end < count && entries[end].scalar == "*" {
                end += 1
            }
            let token = String(repeating: "*", count: end - index)
            let localOffset = entries[index].utf16Offset
            findings.append(
                DelimiterFinding(
                    source: source,
                    rule: "strong-delimiter",
                    token: token,
                    line: line.lineNumber,
                    utf16Offset: line.utf16Offset + localOffset,
                    excerpt: makeExcerpt(in: line.text, utf16OffsetInLine: localOffset, tokenUTF16Length: token.utf16.count)
                )
            )
            index = end
            continue
        }

        if scalar == "`" {
            var end = index + 1
            while end < count && entries[end].scalar == "`" {
                end += 1
            }
            let token = String(repeating: "`", count: end - index)
            let localOffset = entries[index].utf16Offset
            findings.append(
                DelimiterFinding(
                    source: source,
                    rule: "code-span-delimiter",
                    token: token,
                    line: line.lineNumber,
                    utf16Offset: line.utf16Offset + localOffset,
                    excerpt: makeExcerpt(in: line.text, utf16OffsetInLine: localOffset, tokenUTF16Length: token.utf16.count)
                )
            )
            index = end
            continue
        }

        if scalar == "~" && index + 1 < count && entries[index + 1].scalar == "~" {
            var end = index + 2
            while end < count && entries[end].scalar == "~" {
                end += 1
            }
            let token = String(repeating: "~", count: end - index)
            let localOffset = entries[index].utf16Offset
            findings.append(
                DelimiterFinding(
                    source: source,
                    rule: "strikethrough-delimiter",
                    token: token,
                    line: line.lineNumber,
                    utf16Offset: line.utf16Offset + localOffset,
                    excerpt: makeExcerpt(in: line.text, utf16OffsetInLine: localOffset, tokenUTF16Length: token.utf16.count)
                )
            )
            index = end
            continue
        }

        if scalar == "]" && index + 1 < count && entries[index + 1].scalar == "(" {
            let token: String
            if startsWithASCII(entries, from: index + 2, prefix: "https") {
                token = "](https"
            } else if startsWithASCII(entries, from: index + 2, prefix: "http") {
                token = "](http"
            } else {
                token = "]("
            }
            let localOffset = entries[index].utf16Offset
            findings.append(
                DelimiterFinding(
                    source: source,
                    rule: "link-delimiter",
                    token: token,
                    line: line.lineNumber,
                    utf16Offset: line.utf16Offset + localOffset,
                    excerpt: makeExcerpt(in: line.text, utf16OffsetInLine: localOffset, tokenUTF16Length: token.utf16.count)
                )
            )
            index += 2
            continue
        }

        index += 1
    }

    var starIndex = 0
    while starIndex < count {
        let prevIsStar = starIndex > 0 && entries[starIndex - 1].scalar == "*"
        let nextIsStar = starIndex + 1 < count && entries[starIndex + 1].scalar == "*"
        if entries[starIndex].scalar == "*",
           !prevIsStar,
           !nextIsStar,
           starIndex + 1 < count,
           !isWhitespaceScalar(entries[starIndex + 1].scalar)
        {
            var close = starIndex + 2
            var matchedClose: Int?
            while close < count {
                if entries[close].scalar == "*" {
                    let closePrevIsStar = entries[close - 1].scalar == "*"
                    let closeNextIsStar = close + 1 < count && entries[close + 1].scalar == "*"
                    if closePrevIsStar || closeNextIsStar {
                        break
                    }
                    if !isWhitespaceScalar(entries[close - 1].scalar) {
                        matchedClose = close
                        break
                    }
                }
                close += 1
            }

            if let matchedClose {
                let tokenScalars = entries[starIndex...matchedClose].map(\.scalar)
                let token = String(String.UnicodeScalarView(tokenScalars))
                let localOffset = entries[starIndex].utf16Offset
                findings.append(
                    DelimiterFinding(
                        source: source,
                        rule: "emphasis-asterisk",
                        token: token,
                        line: line.lineNumber,
                        utf16Offset: line.utf16Offset + localOffset,
                        excerpt: makeExcerpt(in: line.text, utf16OffsetInLine: localOffset, tokenUTF16Length: token.utf16.count)
                    )
                )
                starIndex = matchedClose + 1
                continue
            }
        }
        starIndex += 1
    }

    var underIndex = 0
    while underIndex < count {
        let prevIsUnder = underIndex > 0 && entries[underIndex - 1].scalar == "_"
        let nextIsUnder = underIndex + 1 < count && entries[underIndex + 1].scalar == "_"
        let leftBoundaryOK = underIndex == 0 || !isWordScalar(entries[underIndex - 1].scalar)
        if entries[underIndex].scalar == "_",
           !prevIsUnder,
           !nextIsUnder,
           leftBoundaryOK,
           underIndex + 1 < count,
           !isWhitespaceScalar(entries[underIndex + 1].scalar)
        {
            var close = underIndex + 2
            var matchedClose: Int?
            while close < count {
                if entries[close].scalar == "_" {
                    let closePrevIsUnder = entries[close - 1].scalar == "_"
                    let closeNextIsUnder = close + 1 < count && entries[close + 1].scalar == "_"
                    if closePrevIsUnder || closeNextIsUnder {
                        break
                    }
                    let rightBoundaryOK = close + 1 == count || !isWordScalar(entries[close + 1].scalar)
                    if rightBoundaryOK && !isWhitespaceScalar(entries[close - 1].scalar) {
                        matchedClose = close
                        break
                    }
                }
                close += 1
            }

            if let matchedClose {
                let tokenScalars = entries[underIndex...matchedClose].map(\.scalar)
                let token = String(String.UnicodeScalarView(tokenScalars))
                let localOffset = entries[underIndex].utf16Offset
                findings.append(
                    DelimiterFinding(
                        source: source,
                        rule: "emphasis-underscore",
                        token: token,
                        line: line.lineNumber,
                        utf16Offset: line.utf16Offset + localOffset,
                        excerpt: makeExcerpt(in: line.text, utf16OffsetInLine: localOffset, tokenUTF16Length: token.utf16.count)
                    )
                )
                underIndex = matchedClose + 1
                continue
            }
        }
        underIndex += 1
    }

    return findings
}

func scanProseForSuspiciousDelimiters(_ text: String, source: ProseSource) -> [DelimiterFinding] {
    var findings: [DelimiterFinding] = []
    var activeFence: ActiveFence?

    for line in splitIndexedLines(text) {
        if let fence = activeFence {
            if isFenceClosing(line: line.text, active: fence) {
                activeFence = nil
            }
            continue
        }
        if let opening = detectFenceOpening(in: line.text) {
            activeFence = opening
            continue
        }
        findings.append(contentsOf: scanLineForSuspiciousDelimiters(line, source: source))
    }

    return findings
}

func scanProseForForbiddenTokens(_ text: String, source: ProseSource) -> [DelimiterFinding] {
    var findings: [DelimiterFinding] = []
    for line in splitIndexedLines(text) {
        for token in forbiddenConcealedTokens {
            var searchStart = line.text.startIndex
            while let range = line.text.range(of: token, range: searchStart..<line.text.endIndex) {
                let localOffset = line.text.utf16.distance(from: line.text.startIndex, to: range.lowerBound)
                findings.append(
                    DelimiterFinding(
                        source: source,
                        rule: "forbidden-concealed-token",
                        token: token,
                        line: line.lineNumber,
                        utf16Offset: line.utf16Offset + localOffset,
                        excerpt: makeExcerpt(in: line.text, utf16OffsetInLine: localOffset, tokenUTF16Length: token.utf16.count)
                    )
                )
                searchStart = range.upperBound
            }
        }
    }
    return findings
}

func auditSnapshot(_ snapshot: TextAreaSnapshot) -> ProseAuditReport {
    var suspicious: [DelimiterFinding] = []
    var forbidden: [DelimiterFinding] = []
    var unavailable: [String] = []

    let inputs: [(ProseSource, String?, String)] = [
        (.axValue, snapshot.value, snapshot.valueStatus),
        (.axStringForFullRange, snapshot.stringForFullRange.text, snapshot.stringForFullRange.status),
        (.axStringForSampleRange, snapshot.stringForSampleRange.text, snapshot.stringForSampleRange.status),
        (.axAttributedStringForSampleRange, snapshot.attributedStringForSampleRange.text, snapshot.attributedStringForSampleRange.status),
    ]

    for (source, text, status) in inputs {
        guard let text, status == "success" else {
            unavailable.append("\(source.rawValue) (\(status))")
            continue
        }
        suspicious.append(contentsOf: scanProseForSuspiciousDelimiters(text, source: source))
        forbidden.append(contentsOf: scanProseForForbiddenTokens(text, source: source))
    }

    let passed = suspicious.isEmpty && forbidden.isEmpty && unavailable.isEmpty
    return ProseAuditReport(
        passed: passed,
        suspiciousMatches: suspicious,
        forbiddenTokenMatches: forbidden,
        unavailableSources: unavailable
    )
}

func formatPreview(_ text: String?, maxLength: Int = 240) -> String {
    guard let text else {
        return "<unavailable>"
    }
    if text.isEmpty {
        return "\"\""
    }
    let escaped = escapeForDisplay(text)
    if escaped.count <= maxLength {
        return "\"\(escaped)\""
    }
    let prefix = escaped.prefix(maxLength)
    return "\"\(prefix)...\" (\(text.utf16.count) UTF-16 chars total)"
}

func encodeJSON<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value),
          let output = String(data: data, encoding: .utf8)
    else {
        return "{\"error\":\"failed_to_encode_json\"}"
    }
    return output
}

func printStderr(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func renderHumanReport(_ report: InspectionReport) -> String {
    let area = report.textArea
    let audit = report.audit
    var lines: [String] = []

    lines.append("PID: \(report.pid)")
    lines.append("AXIsProcessTrusted: \(report.trusted)")
    let titlePart = report.windowTitle.map { "\"\(escapeForDisplay($0))\"" } ?? "<untitled>"
    lines.append(
        String(
            format: "Windows: %d (matched window: %@, discovered in %.1f ms)",
            report.windowCount,
            titlePart,
            report.discoveryElapsedMs
        )
    )
    lines.append("")
    lines.append("AXTextArea:")
    lines.append("  AXRole: \(area.role ?? "<none>")")
    lines.append("  AXSubrole: \(area.subrole ?? "<none>")")
    lines.append("  AXTitle: \(area.title ?? "<none>")")
    lines.append("  AXDescription: \(area.description ?? "<none>")")
    lines.append("  AXNumberOfCharacters: \(area.numberOfCharacters.map(String.init) ?? "<none>")")
    lines.append("  AXSelectedTextRange: \(area.selectedTextRange?.formatted ?? "<none>")")
    lines.append("  AXVisibleCharacterRange: \(area.visibleCharacterRange?.formatted ?? "<none>")")
    lines.append("")

    let valueLength = area.value.map { "\($0.utf16.count) UTF-16 chars" } ?? "unavailable"
    lines.append("AXValue (\(valueLength), status: \(area.valueStatus)):")
    lines.append("  \(formatPreview(area.value))")
    lines.append("")

    let fullMatch: String
    if let value = area.value, let fullText = area.stringForFullRange.text {
        fullMatch = value == fullText ? "true" : "false"
    } else {
        fullMatch = "unavailable"
    }
    lines.append(
        "AXStringForRange full \(area.stringForFullRange.range.formatted) (status: \(area.stringForFullRange.status), matches AXValue: \(fullMatch)):"
    )
    lines.append("  \(formatPreview(area.stringForFullRange.text))")
    lines.append("")

    lines.append(
        "AXStringForRange sample \(area.stringForSampleRange.range.formatted) (status: \(area.stringForSampleRange.status)):"
    )
    lines.append("  \(formatPreview(area.stringForSampleRange.text))")
    lines.append("")

    lines.append(
        "AXAttributedStringForRange sample \(area.attributedStringForSampleRange.range.formatted) (status: \(area.attributedStringForSampleRange.status)):"
    )
    lines.append("  \(formatPreview(area.attributedStringForSampleRange.text))")
    lines.append("")

    let verdict = audit.passed ? "PASS" : "FAIL"
    lines.append(
        "Delimiter Audit: \(verdict) (\(audit.suspiciousMatches.count) suspicious, \(audit.forbiddenTokenMatches.count) forbidden, \(audit.unavailableSources.count) unavailable)"
    )

    for unavailable in audit.unavailableSources {
        lines.append("  [unavailable] \(unavailable)")
    }
    for finding in audit.forbiddenTokenMatches {
        lines.append(
            "  [forbidden] \(finding.source.rawValue) line \(finding.line) utf16 \(finding.utf16Offset) token \"\(escapeForDisplay(finding.token))\": \"\(finding.excerpt)\""
        )
    }
    for finding in audit.suspiciousMatches {
        lines.append(
            "  [suspicious] \(finding.source.rawValue) line \(finding.line) utf16 \(finding.utf16Offset) (\(finding.rule) \"\(escapeForDisplay(finding.token))\"): \"\(finding.excerpt)\""
        )
    }

    return lines.joined(separator: "\n")
}

func run() -> ExitCode {
    switch parseCLIArguments(CommandLine.arguments) {
    case .success(.showHelp):
        print(usageText)
        return .ok

    case .failure(let error):
        printStderr("Error: \(error)\n\n\(usageText)")
        return .error

    case .success(.inspect(let config)):
        let trusted = AXIsProcessTrusted()
        guard trusted else {
            let message = """
            macOS TCC Accessibility permission is not granted (AXIsProcessTrusted() == false). \
            Grant Accessibility access to your terminal or runner in System Settings > Privacy & Security > Accessibility, \
            or fall back to in-process NSAccessibility inspection in headless CI.
            """
            if config.jsonOutput {
                print(
                    encodeJSON(
                        ErrorReport(
                            pid: config.pid,
                            trusted: false,
                            errorCode: "accessibility_not_trusted",
                            message: message
                        )
                    )
                )
            } else {
                printStderr("Error: \(message)")
            }
            return .untrustedAccessibility
        }

        switch discoverTextArea(pid: config.pid, timeoutSeconds: config.timeoutSeconds) {
        case .failure(let failure):
            if config.jsonOutput {
                print(
                    encodeJSON(
                        ErrorReport(
                            pid: config.pid,
                            trusted: true,
                            errorCode: failure.errorCode,
                            message: failure.description
                        )
                    )
                )
            } else {
                printStderr("Error: \(failure.description)")
            }
            return .error

        case .success(let discovery):
            let snapshot = queryTextAreaSnapshot(discovery.textArea, explicitRange: config.explicitRange)
            let audit = auditSnapshot(snapshot)
            let report = InspectionReport(
                pid: config.pid,
                trusted: true,
                windowCount: discovery.windowCount,
                windowTitle: discovery.windowTitle,
                discoveryElapsedMs: (discovery.elapsedMs * 100.0).rounded() / 100.0,
                textArea: snapshot,
                audit: audit
            )

            if config.jsonOutput {
                print(encodeJSON(report))
            } else {
                print(renderHumanReport(report))
            }

            if config.assertCleanProse && !audit.passed {
                return .cleanProseAssertionFailed
            }
            return .ok
        }
    }
}

exit(run().rawValue)
