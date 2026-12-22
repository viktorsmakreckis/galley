#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

TRIALS=5
OUTPUT_JSON="$REPO_ROOT/.build/xctrace-summary.json"
OUTPUT_MD="$REPO_ROOT/.build/xctrace-summary.md"
APP_PATH=".build/release/Galley.app"
BUILD_FIRST=0

usage() {
    cat <<'EOF'
Usage: scripts/xctrace-audit.sh [options]

Record live xctrace Instruments traces (Time Profiler, os_signpost, Hitches)
against Release Galley.app across hostile_50k.md, 35,000-path Quick Switcher,
and 6-Workspace switches, then assert all four OSSignposter intervals, hitches,
scroll jump, phys_footprint drift, and open FD counts.

Options:
  --trials <N>           Number of measured trial sweeps per workload (default: 5)
  --output-json <path>   Summary JSON output path (default: .build/xctrace-summary.json)
  --output-md <path>     Summary Markdown output path (default: .build/xctrace-summary.md)
  --app <path>           Path to Release Galley.app (default: .build/release/Galley.app)
  --build                Rebuild Release Galley.app before running
  -h, --help             Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --trials)
            TRIALS="${2:?Missing value for --trials}"
            shift 2
            ;;
        --trials=*)
            TRIALS="${1#*=}"
            shift
            ;;
        --output-json)
            OUTPUT_JSON="${2:?Missing value for --output-json}"
            shift 2
            ;;
        --output-md)
            OUTPUT_MD="${2:?Missing value for --output-md}"
            shift 2
            ;;
        --app)
            APP_PATH="${2:?Missing value for --app}"
            shift 2
            ;;
        --build)
            BUILD_FIRST=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if ! [[ "$TRIALS" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid --trials value '$TRIALS': expected positive integer" >&2
    exit 2
fi

cd "$REPO_ROOT"

if [[ "$BUILD_FIRST" -eq 1 ]]; then
    "$REPO_ROOT/scripts/build-app.sh" release >/dev/null
fi

APP_BIN="$APP_PATH/Contents/MacOS/GalleyApp"
if [[ "$APP_BIN" == "$REPO_ROOT/"* ]]; then
    APP_BIN="./${APP_BIN#"$REPO_ROOT/"}"
elif [[ "$APP_BIN" != /* && "$APP_BIN" != ./* ]]; then
    APP_BIN="./$APP_BIN"
fi
if [[ ! -x "$APP_BIN" ]]; then
    echo "Missing Release GalleyApp binary at $APP_BIN (run ./scripts/build-app.sh release or pass --build)" >&2
    exit 1
fi

CORPUS_DIR="$REPO_ROOT/.build/test-corpus"
HOSTILE_50K="$CORPUS_DIR/markdown/hostile_50k.md"
PATHS_35K="$CORPUS_DIR/nav_benchmark/paths_35k.txt"
QUERIES_JSON="$CORPUS_DIR/nav_benchmark/queries_labeled.json"

if [[ ! -s "$HOSTILE_50K" || ! -s "$PATHS_35K" || ! -s "$QUERIES_JSON" ]]; then
    python3 "$REPO_ROOT/scripts/generate-corpus.py"
fi

AUDIT_DIR="$REPO_ROOT/.build/xctrace-audit"
TRACES_DIR="$AUDIT_DIR/traces"
RUN_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/galley-xctrace-run.XXXXXX")"
mkdir -p "$AUDIT_DIR" "$TRACES_DIR"

ACTIVE_APP_PID=""
ACTIVE_XC_PID=""

cleanup() {
    if [[ -n "$ACTIVE_XC_PID" ]] && kill -0 "$ACTIVE_XC_PID" 2>/dev/null; then
        kill -INT "$ACTIVE_XC_PID" 2>/dev/null || true
        wait "$ACTIVE_XC_PID" 2>/dev/null || true
    fi
    if [[ -n "$ACTIVE_APP_PID" ]] && kill -0 "$ACTIVE_APP_PID" 2>/dev/null; then
        kill -TERM "$ACTIVE_APP_PID" 2>/dev/null || true
        sleep 0.2
        kill -KILL "$ACTIVE_APP_PID" 2>/dev/null || true
        wait "$ACTIVE_APP_PID" 2>/dev/null || true
    fi
    rm -rf "$RUN_TMP_DIR"
}
trap cleanup EXIT INT TERM

DRIVER_SRC="$AUDIT_DIR/galley-ui-driver.swift"
DRIVER_BIN="$AUDIT_DIR/galley-ui-driver"
DRIVER_HASH_FILE="$AUDIT_DIR/galley-ui-driver.source.sha256"

cat > "$RUN_TMP_DIR/galley-ui-driver.swift" <<'SWIFT'
import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

struct AXElementBox: Hashable {
    let element: AXUIElement

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }

    static func == (lhs: AXElementBox, rhs: AXElementBox) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

struct NavQuery: Decodable {
    let query: String
    let expected: String
    let category: String
}

func fail(_ message: String) -> Never {
    fputs("galley-ui-driver error: \(message)\n", stderr)
    exit(1)
}

func copyRawAttr(_ el: AXUIElement, _ attr: String) -> (AXError, CFTypeRef?) {
    var val: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(el, attr as CFString, &val)
    return (err, val)
}

func copyStringAttr(_ el: AXUIElement, _ attr: String) -> String? {
    let (err, raw) = copyRawAttr(el, attr)
    guard err == .success, let s = raw as? String else { return nil }
    return s
}

func copyElementsAttr(_ el: AXUIElement, _ attr: String) -> [AXUIElement] {
    let (err, raw) = copyRawAttr(el, attr)
    guard err == .success, let arr = raw as? [AnyObject] else { return [] }
    return arr.compactMap { item in
        CFGetTypeID(item) == AXUIElementGetTypeID() ? unsafeDowncast(item, to: AXUIElement.self) : nil
    }
}

func copyPointAttr(_ el: AXUIElement, _ attr: String) -> CGPoint? {
    let (err, raw) = copyRawAttr(el, attr)
    guard err == .success, let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    let axVal = unsafeDowncast(raw, to: AXValue.self)
    guard AXValueGetType(axVal) == .cgPoint else { return nil }
    var pt = CGPoint.zero
    guard AXValueGetValue(axVal, .cgPoint, &pt) else { return nil }
    return pt
}

func copyRangeAttr(_ el: AXUIElement, _ attr: String) -> CFRange? {
    let (err, raw) = copyRawAttr(el, attr)
    guard err == .success, let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
    let axVal = unsafeDowncast(raw, to: AXValue.self)
    guard AXValueGetType(axVal) == .cfRange else { return nil }
    var range = CFRange(location: 0, length: 0)
    guard AXValueGetValue(axVal, .cfRange, &range) else { return nil }
    return range
}

func findElements(
    in roots: [AXUIElement],
    matching predicate: (AXUIElement) -> Bool,
    maxVisited: Int = 8192
) -> AXUIElement? {
    var queue: [AXUIElement] = roots
    var head = 0
    var visited: Set<AXElementBox> = Set(roots.map(AXElementBox.init))

    while head < queue.count && visited.count <= maxVisited {
        let cur = queue[head]
        head += 1
        if predicate(cur) {
            return cur
        }
        for attr in [kAXChildrenAttribute, kAXContentsAttribute] {
            for child in copyElementsAttr(cur, attr) {
                let box = AXElementBox(element: child)
                if visited.insert(box).inserted {
                    queue.append(child)
                }
            }
        }
    }
    return nil
}

func allWindows(for pid: pid_t) -> [AXUIElement] {
    let app = AXUIElementCreateApplication(pid)
    var results = copyElementsAttr(app, kAXWindowsAttribute)
    var seen = Set(results.map(AXElementBox.init))
    for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
        let (err, raw) = copyRawAttr(app, attr)
        if err == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let win = unsafeDowncast(raw, to: AXUIElement.self)
            if seen.insert(AXElementBox(element: win)).inserted {
                results.append(win)
            }
        }
    }
    return results
}

func activateApp(pid: pid_t) {
    if let running = NSRunningApplication(processIdentifier: pid) {
        _ = running.activate(options: [.activateAllWindows])
    }
}

func waitForElement(
    pid: pid_t,
    timeoutSeconds: Double,
    matching predicate: (AXUIElement) -> Bool
) -> AXUIElement? {
    let deadline = ContinuousClock.now + Duration.seconds(timeoutSeconds)
    while ContinuousClock.now < deadline {
        let wins = allWindows(for: pid)
        if !wins.isEmpty, let found = findElements(in: wins, matching: predicate) {
            return found
        }
        usleep(50_000)
    }
    return nil
}

func findTextAreaAndScrollArea(pid: pid_t, timeoutSeconds: Double = 8.0) -> (textArea: AXUIElement, scrollArea: AXUIElement?) {
    guard let textArea = waitForElement(pid: pid, timeoutSeconds: timeoutSeconds, matching: { el in
        copyStringAttr(el, kAXRoleAttribute) == (kAXTextAreaRole as String)
    }) else {
        fail("Timed out waiting for AXTextArea on pid \(pid)")
    }
    var parentEl: AXUIElement? = textArea
    var foundScroll: AXUIElement?
    for _ in 0..<8 {
        guard let current = parentEl else { break }
        let (err, raw) = copyRawAttr(current, kAXParentAttribute)
        guard err == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { break }
        let parent = unsafeDowncast(raw, to: AXUIElement.self)
        if copyStringAttr(parent, kAXRoleAttribute) == (kAXScrollAreaRole as String) {
            foundScroll = parent
            break
        }
        parentEl = parent
    }
    return (textArea, foundScroll)
}

func relativeScrollY(textArea: AXUIElement, scrollArea: AXUIElement?) -> Double {
    guard let textPos = copyPointAttr(textArea, kAXPositionAttribute) else {
        fail("Unable to read AXPosition for AXTextArea")
    }
    if let scrollArea, let scrollPos = copyPointAttr(scrollArea, kAXPositionAttribute) {
        return Double(scrollPos.y - textPos.y)
    }
    return Double(-textPos.y)
}

func postKey(pid: pid_t, keyCode: CGKeyCode, flags: CGEventFlags = []) {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
    else {
        fail("Failed to create CGEvent for keyCode \(keyCode)")
    }
    down.flags = flags
    up.flags = flags
    down.postToPid(pid)
    up.postToPid(pid)
}

func postScroll(pid: pid_t, pixelDeltaY: Int32) {
    guard let ev = CGEvent(
        scrollWheelEvent2Source: nil,
        units: .pixel,
        wheelCount: 1,
        wheel1: pixelDeltaY,
        wheel2: 0,
        wheel3: 0
    ) else {
        fail("Failed to create scroll CGEvent")
    }
    ev.postToPid(pid)
}

let asciiKeyMap: [Character: (CGKeyCode, CGEventFlags)] = [
    "a": (0, []), "s": (1, []), "d": (2, []), "f": (3, []), "h": (4, []),
    "g": (5, []), "z": (6, []), "x": (7, []), "c": (8, []), "v": (9, []),
    "b": (11, []), "q": (12, []), "w": (13, []), "e": (14, []), "r": (15, []),
    "y": (16, []), "t": (17, []), "1": (18, []), "2": (19, []), "3": (20, []),
    "4": (21, []), "6": (22, []), "5": (23, []), "=": (24, []), "9": (25, []),
    "7": (26, []), "-": (27, []), "8": (28, []), "0": (29, []), "]": (30, []),
    "o": (31, []), "u": (32, []), "[": (33, []), "i": (34, []), "p": (35, []),
    "l": (37, []), "j": (38, []), "'": (39, []), "k": (40, []), ";": (41, []),
    "\\": (42, []), ",": (43, []), "/": (44, []), "n": (45, []), "m": (46, []),
    ".": (47, []), " ": (49, []), "`": (50, []),
    "A": (0, [.maskShift]), "S": (1, [.maskShift]), "D": (2, [.maskShift]),
    "F": (3, [.maskShift]), "H": (4, [.maskShift]), "G": (5, [.maskShift]),
    "Z": (6, [.maskShift]), "X": (7, [.maskShift]), "C": (8, [.maskShift]),
    "V": (9, [.maskShift]), "B": (11, [.maskShift]), "Q": (12, [.maskShift]),
    "W": (13, [.maskShift]), "E": (14, [.maskShift]), "R": (15, [.maskShift]),
    "Y": (16, [.maskShift]), "T": (17, [.maskShift]), "O": (31, [.maskShift]),
    "U": (32, [.maskShift]), "I": (34, [.maskShift]), "P": (35, [.maskShift]),
    "L": (37, [.maskShift]), "J": (38, [.maskShift]), "K": (40, [.maskShift]),
    "N": (45, [.maskShift]), "M": (46, [.maskShift]), "_": (27, [.maskShift]),
    "+": (24, [.maskShift]), ":": (41, [.maskShift])
]

func typeASCIIString(pid: pid_t, text: String, charDelayUs: useconds_t = 8_000) {
    for ch in text {
        if let (code, flags) = asciiKeyMap[ch] {
            postKey(pid: pid, keyCode: code, flags: flags)
            usleep(charDelayUs)
        }
    }
}

func requireUnlockedScreen() {
    if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
       let locked = session["CGSSessionScreenIsLocked"] as? NSNumber,
       locked.boolValue
    {
        fail("macOS screen is locked (CGSSessionScreenIsLocked=1); unlock the display before running interactive xctrace-audit.sh")
    }
}

func cmdRusage(pid: pid_t) {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
            proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
        }
    }
    guard status == 0 else {
        fail("proc_pid_rusage(\(pid)) failed with errno \(errno)")
    }
    let bytes = info.ri_phys_footprint
    let mib = Double(bytes) / (1024.0 * 1024.0)
    print(String(format: "phys_footprint_bytes=%llu phys_footprint_mib=%.3f", bytes, mib))
}

/// Leaves the Find bar open, its matches highlighted, and the caret back in the line it was in.
func openFindBar(pid: pid_t, textArea: AXUIElement, query: String) {
    // The first requests can fail while the app still lays out the long document.
    let deadline = ContinuousClock.now + Duration.seconds(10)
    while copyRangeAttr(textArea, kAXSelectedTextRangeAttribute) == nil, ContinuousClock.now < deadline {
        usleep(100_000)
    }
    let (caretError, caretValue) = copyRawAttr(textArea, kAXSelectedTextRangeAttribute)
    guard caretError == .success, let caretValue else {
        fail("Unable to read the caret before opening the Find bar (AXError \(caretError.rawValue))")
    }
    func waitForFindBar(_ identifier: String, _ isReady: (AXUIElement) -> Bool = { _ in true }) {
        guard waitForElement(pid: pid, timeoutSeconds: 8.0, matching: { el in
            copyStringAttr(el, kAXIdentifierAttribute) == identifier && isReady(el)
        }) != nil else {
            fail("Timed out waiting for \(identifier)")
        }
    }
    postKey(pid: pid, keyCode: 3, flags: [.maskCommand])
    waitForFindBar("galley.findBar.query")
    typeASCIIString(pid: pid, text: query)
    waitForFindBar("galley.findBar.status") { (copyStringAttr($0, kAXValueAttribute) ?? "").contains(" of ") }
    AXUIElementSetAttributeValue(textArea, kAXSelectedTextRangeAttribute as CFString, caretValue)
    AXUIElementSetAttributeValue(textArea, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    usleep(300_000)
    waitForFindBar("galley.findBar.query")
    let (_, focused) = copyRawAttr(textArea, kAXFocusedAttribute)
    guard focused as? Bool == true else {
        fail("The editor did not get the focus back from the Find bar")
    }
}

func cmdHostile50kWarmup(pid: pid_t, watchFile: String) {
    activateApp(pid: pid)
    let (textArea, scrollArea) = findTextAreaAndScrollArea(pid: pid)
    usleep(150_000)
    openFindBar(pid: pid, textArea: textArea, query: "with")
    postKey(pid: pid, keyCode: 123, flags: [.maskCommand])
    usleep(50_000)
    for _ in 0..<20 {
        postKey(pid: pid, keyCode: 0)
        usleep(20_000)
        postKey(pid: pid, keyCode: 51)
        usleep(20_000)
    }
    _ = copyRangeAttr(textArea, kAXSelectedTextRangeAttribute)
    _ = relativeScrollY(textArea: textArea, scrollArea: scrollArea)
    for _ in 0..<30 {
        postKey(pid: pid, keyCode: 124)
        usleep(4_000)
    }
    usleep(50_000)
    _ = copyRangeAttr(textArea, kAXSelectedTextRangeAttribute)
    _ = relativeScrollY(textArea: textArea, scrollArea: scrollArea)
    postKey(pid: pid, keyCode: 123, flags: [.maskCommand])
    usleep(50_000)
    _ = copyRangeAttr(textArea, kAXSelectedTextRangeAttribute)
    _ = relativeScrollY(textArea: textArea, scrollArea: scrollArea)
    for _ in 0..<20 {
        postScroll(pid: pid, pixelDeltaY: -24)
        usleep(18_000)
    }
    for _ in 0..<20 {
        postScroll(pid: pid, pixelDeltaY: 24)
        usleep(18_000)
    }
    let watchURL = URL(fileURLWithPath: watchFile)
    let tmpURL = watchURL.deletingLastPathComponent()
        .appendingPathComponent(".watch-tmp-warmup-\(UUID().uuidString).md")
    if let _ = try? Data("# Watch Warmup\n".utf8).write(to: tmpURL) {
        if Darwin.rename(tmpURL.path, watchURL.path) != 0 {
            _ = Darwin.unlink(tmpURL.path)
        }
    }
    usleep(400_000)
    print("warmup=ok")
}

func cmdHostile50kSweep(pid: pid_t, watchFile: String, sweepIndex: Int) {
    activateApp(pid: pid)
    let (textArea, scrollArea) = findTextAreaAndScrollArea(pid: pid)

    postKey(pid: pid, keyCode: 123, flags: [.maskCommand])
    usleep(40_000)

    for _ in 0..<20 {
        postKey(pid: pid, keyCode: 0)
        usleep(22_000)
        postKey(pid: pid, keyCode: 51)
        usleep(22_000)
    }

    usleep(60_000)
    let rangeBefore = copyRangeAttr(textArea, kAXSelectedTextRangeAttribute)
    let yBefore = relativeScrollY(textArea: textArea, scrollArea: scrollArea)

    for _ in 0..<30 {
        postKey(pid: pid, keyCode: 124)
        usleep(4_000)
    }
    usleep(60_000)
    let rangeRevealed = copyRangeAttr(textArea, kAXSelectedTextRangeAttribute)
    let yRevealed = relativeScrollY(textArea: textArea, scrollArea: scrollArea)

    postKey(pid: pid, keyCode: 123, flags: [.maskCommand])
    usleep(60_000)
    let rangeAfter = copyRangeAttr(textArea, kAXSelectedTextRangeAttribute)
    let yAfter = relativeScrollY(textArea: textArea, scrollArea: scrollArea)

    let maxJump = max(abs(yRevealed - yBefore), abs(yAfter - yBefore))
    let movedForward = (rangeBefore != nil && rangeRevealed != nil && rangeRevealed!.location > rangeBefore!.location)
    let movedBack = (rangeBefore != nil && rangeAfter != nil && rangeAfter!.location == rangeBefore!.location)
    let toggleOK = movedForward && movedBack

    for _ in 0..<20 {
        postScroll(pid: pid, pixelDeltaY: -24)
        usleep(18_000)
    }
    for _ in 0..<20 {
        postScroll(pid: pid, pixelDeltaY: 24)
        usleep(18_000)
    }

    let watchURL = URL(fileURLWithPath: watchFile)
    let tmpURL = watchURL.deletingLastPathComponent()
        .appendingPathComponent(".watch-tmp-\(sweepIndex)-\(UUID().uuidString).md")
    let payload = Data("# Watch Update \(sweepIndex)\n\nTimestamp \(Date().timeIntervalSince1970)\n".utf8)
    do {
        try payload.write(to: tmpURL)
    } catch {
        fail("Failed writing watch temp file: \(error)")
    }
    if Darwin.rename(tmpURL.path, watchURL.path) != 0 {
        _ = Darwin.unlink(tmpURL.path)
        fail("rename() failed for \(watchURL.path) errno=\(errno)")
    }
    usleep(450_000)

    print(
        String(
            format: "sweep=%d max_scroll_jump_pt=%.4f toggle_ok=%@ y_before=%.2f y_revealed=%.2f y_after=%.2f",
            sweepIndex,
            maxJump,
            toggleOK ? "true" : "false",
            yBefore,
            yRevealed,
            yAfter
        )
    )
}

func loadRepresentativeQueries(path: String, count: Int) -> [String] {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let decoded = try? JSONDecoder().decode([NavQuery].self, from: data),
          !decoded.isEmpty
    else {
        fail("Unable to decode queries from \(path)")
    }
    let nonEmpty = decoded.map(\.query).filter { !$0.isEmpty }
    guard !nonEmpty.isEmpty else {
        fail("No non-empty queries in \(path)")
    }
    var selected: [String] = []
    selected.reserveCapacity(count)
    let step = max(1, nonEmpty.count / count)
    var idx = 0
    while selected.count < count {
        selected.append(nonEmpty[idx % nonEmpty.count])
        idx += step
    }
    return selected
}

func findSwitcherElements(pid: pid_t, timeoutSeconds: Double = 10.0) -> (searchField: AXUIElement, table: AXUIElement, telemetry: String) {
    let deadline = ContinuousClock.now + Duration.seconds(timeoutSeconds)
    while ContinuousClock.now < deadline {
        let wins = allWindows(for: pid)
        if !wins.isEmpty,
           let searchField = findElements(in: wins, matching: { copyStringAttr($0, kAXIdentifierAttribute) == "galley.panel.quickSwitcher.searchField" }),
           let table = findElements(in: wins, matching: { copyStringAttr($0, kAXIdentifierAttribute) == "galley.panel.quickSwitcher.table" }),
           let label = findElements(in: wins, matching: { copyStringAttr($0, kAXIdentifierAttribute) == "galley.panel.quickSwitcher.telemetry" }),
           let value = copyStringAttr(label, kAXValueAttribute),
           value.contains("35k")
        {
            return (searchField, table, value)
        }
        usleep(100_000)
    }
    fail("Timed out waiting for Quick Switcher searchField/table/telemetry showing 35k paths")
}

func clearSearchField(pid: pid_t, searchField: AXUIElement) {
    for _ in 0..<4 {
        let current = copyStringAttr(searchField, kAXValueAttribute) ?? ""
        if current.isEmpty {
            return
        }
        _ = AXUIElementSetAttributeValue(searchField, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        postKey(pid: pid, keyCode: 0, flags: [.maskCommand])
        usleep(14_000)
        postKey(pid: pid, keyCode: 51)
        usleep(16_000)
    }
    let remaining = copyStringAttr(searchField, kAXValueAttribute) ?? ""
    if !remaining.isEmpty {
        for _ in 0..<(remaining.count + 2) {
            postKey(pid: pid, keyCode: 51)
            usleep(4_000)
        }
        usleep(16_000)
    }
}

func cmdSwitcherWarmup(pid: pid_t, queriesPath: String) {
    activateApp(pid: pid)
    _ = findTextAreaAndScrollArea(pid: pid)
    usleep(150_000)
    postKey(pid: pid, keyCode: 17, flags: [.maskCommand])
    let (searchField, _, telemetry) = findSwitcherElements(pid: pid, timeoutSeconds: 12.0)

    let warmupQueries = loadRepresentativeQueries(path: queriesPath, count: 5)
    for q in warmupQueries {
        clearSearchField(pid: pid, searchField: searchField)
        typeASCIIString(pid: pid, text: q, charDelayUs: 8_000)
        usleep(30_000)
    }
    clearSearchField(pid: pid, searchField: searchField)
    usleep(150_000)
    print("switcher_warmup=ok telemetry=\(telemetry)")
}

func cmdSwitcherSweep(pid: pid_t, queriesPath: String, count: Int) {
    let (searchField, table, _) = findSwitcherElements(pid: pid, timeoutSeconds: 5.0)
    let queries = loadRepresentativeQueries(path: queriesPath, count: count)
    var verified = 0
    for q in queries {
        clearSearchField(pid: pid, searchField: searchField)
        typeASCIIString(pid: pid, text: q, charDelayUs: 8_000)
        usleep(30_000)
        let fieldVal = copyStringAttr(searchField, kAXValueAttribute) ?? ""
        let rows = copyElementsAttr(table, kAXRowsAttribute)
        if fieldVal == q && !rows.isEmpty {
            verified += 1
        }
    }
    let (_, _, telemetry) = findSwitcherElements(pid: pid, timeoutSeconds: 3.0)
    print("switcher_queries=\(queries.count) verified=\(verified) telemetry=\(telemetry)")
    if verified != queries.count {
        fail("Quick Switcher query verification failed: \(verified)/\(queries.count) matched expected field text and non-empty rows")
    }
}

func waitForWindow(pid: pid_t, timeoutSeconds: Double = 8.0) {
    let deadline = ContinuousClock.now + Duration.seconds(timeoutSeconds)
    while ContinuousClock.now < deadline {
        if !allWindows(for: pid).isEmpty {
            return
        }
        usleep(50_000)
    }
    fail("Timed out waiting for AXWindow on pid \(pid)")
}

func cmdWorkspacesWarmup(pid: pid_t) {
    activateApp(pid: pid)
    waitForWindow(pid: pid)
    usleep(200_000)

    let numKeys: [CGKeyCode] = [19, 20, 21, 23, 22, 18]
    for code in numKeys {
        postKey(pid: pid, keyCode: code, flags: [.maskCommand])
        usleep(320_000)
    }
    _ = findTextAreaAndScrollArea(pid: pid, timeoutSeconds: 5.0)
    for code in numKeys {
        postKey(pid: pid, keyCode: code, flags: [.maskCommand])
        usleep(60_000)
    }
    usleep(500_000)
    print("workspaces_warmup=ok")
}

func cmdWorkspacesSweep(pid: pid_t, count: Int) {
    activateApp(pid: pid)
    let numKeys: [CGKeyCode] = [18, 19, 20, 21, 23, 22]
    var currentIndex = 0
    for step in 0..<count {
        if step == count - 1 && currentIndex != 0 {
            postKey(pid: pid, keyCode: numKeys[0], flags: [.maskCommand])
            currentIndex = 0
        } else if step % 10 == 7 {
            postKey(pid: pid, keyCode: 33, flags: [.maskCommand, .maskShift])
            currentIndex = (currentIndex + 5) % 6
        } else if step % 10 == 8 {
            postKey(pid: pid, keyCode: 30, flags: [.maskCommand, .maskShift])
            currentIndex = (currentIndex + 1) % 6
        } else {
            var nextIndex = step % 6
            if nextIndex == currentIndex {
                nextIndex = (nextIndex + 1) % 6
            }
            postKey(pid: pid, keyCode: numKeys[nextIndex], flags: [.maskCommand])
            currentIndex = nextIndex
        }
        usleep(65_000)
    }
    usleep(80_000)
    print("workspace_switches_sent=\(count)")
}

let args = CommandLine.arguments
guard args.count >= 3 else {
    fail("Usage: galley-ui-driver <command> <pid> [args...]")
}
let command = args[1]
guard let pid = Int32(args[2]), pid > 0 else {
    fail("Invalid pid: \(args[2])")
}

switch command {
case "check-screen":
    requireUnlockedScreen()
    print("screen_unlocked=true")
case "rusage":
    cmdRusage(pid: pid)
case "hostile50k-warmup":
    requireUnlockedScreen()
    guard args.count >= 4 else {
        fail("hostile50k-warmup requires <pid> <watch_file>")
    }
    cmdHostile50kWarmup(pid: pid, watchFile: args[3])
case "hostile50k-sweep":
    requireUnlockedScreen()
    guard args.count >= 5, let sweepIdx = Int(args[4]) else {
        fail("hostile50k-sweep requires <pid> <watch_file> <sweep_index>")
    }
    cmdHostile50kSweep(pid: pid, watchFile: args[3], sweepIndex: sweepIdx)
case "switcher-warmup":
    requireUnlockedScreen()
    guard args.count >= 4 else {
        fail("switcher-warmup requires <pid> <queries_json>")
    }
    cmdSwitcherWarmup(pid: pid, queriesPath: args[3])
case "switcher-sweep":
    requireUnlockedScreen()
    guard args.count >= 5, let count = Int(args[4]) else {
        fail("switcher-sweep requires <pid> <queries_json> <count>")
    }
    cmdSwitcherSweep(pid: pid, queriesPath: args[3], count: count)
case "workspaces-warmup":
    requireUnlockedScreen()
    cmdWorkspacesWarmup(pid: pid)
case "workspaces-sweep":
    requireUnlockedScreen()
    guard args.count >= 4, let count = Int(args[3]) else {
        fail("workspaces-sweep requires <pid> <count>")
    }
    cmdWorkspacesSweep(pid: pid, count: count)
default:
    fail("Unknown command: \(command)")
}
SWIFT

SRC_SHA="$(shasum -a 256 "$RUN_TMP_DIR/galley-ui-driver.swift" | awk '{print $1}')"
CACHED_SHA=""
if [[ -f "$DRIVER_HASH_FILE" ]]; then
    CACHED_SHA="$(cat "$DRIVER_HASH_FILE")"
fi

if [[ ! -x "$DRIVER_BIN" || "$SRC_SHA" != "$CACHED_SHA" ]]; then
    cp "$RUN_TMP_DIR/galley-ui-driver.swift" "$DRIVER_SRC"
    swiftc -O \
        -framework AppKit \
        -framework ApplicationServices \
        -framework CoreGraphics \
        "$DRIVER_SRC" \
        -o "$DRIVER_BIN.tmp"
    mv "$DRIVER_BIN.tmp" "$DRIVER_BIN"
    printf '%s\n' "$SRC_SHA" > "$DRIVER_HASH_FILE.tmp"
    mv "$DRIVER_HASH_FILE.tmp" "$DRIVER_HASH_FILE"
fi

"$DRIVER_BIN" check-screen "$$" >/dev/null

REC_OPTS="$RUN_TMP_DIR/recording-options.json"
cat > "$REC_OPTS" <<'JSON'
{
  "os_signpost": {
    "dynamicTracingEnabledSubsystems": ["com.galley.app"],
    "recordAllProcessesInSingleProcessMode": false
  },
  "Hangs": {
    "detectPriorityInversions": false,
    "hangsThreshold": 33
  }
}
JSON

count_open_fds() {
    local pid="$1"
    lsof -p "$pid" 2>/dev/null | awk '$4 ~ /^[0-9]+[rwu]?$/ {c++} END {print c+0}'
}

sample_rusage_mib() {
    local pid="$1"
    "$DRIVER_BIN" rusage "$pid" | awk '{for(i=1;i<=NF;i++){if($i ~ /^phys_footprint_mib=/){sub(/^phys_footprint_mib=/,"",$i); print $i}}}'
}

wait_for_ready_pid() {
    local log_file="$1"
    local app_pid="$2"
    local max_iters=300
    for _ in $(seq 1 "$max_iters"); do
        if ! kill -0 "$app_pid" 2>/dev/null; then
            echo "GalleyApp exited prematurely before ready pid=:" >&2
            cat "$log_file" >&2 || true
            return 1
        fi
        if grep -q "ready pid=" "$log_file" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    echo "Timed out waiting for GalleyApp ready pid=:" >&2
    cat "$log_file" >&2 || true
    return 1
}

wait_for_xctrace_ready() {
    local xc_log="$1"
    local xc_pid="$2"
    local max_iters=300
    for _ in $(seq 1 "$max_iters"); do
        if ! kill -0 "$xc_pid" 2>/dev/null; then
            echo "xctrace exited prematurely:" >&2
            cat "$xc_log" >&2 || true
            return 1
        fi
        if grep -q "Ctrl-C to stop the recording" "$xc_log" 2>/dev/null; then
            sleep 0.3
            return 0
        fi
        sleep 0.1
    done
    echo "Timed out waiting for xctrace recording start:" >&2
    cat "$xc_log" >&2 || true
    return 1
}

stop_xctrace_cleanly() {
    local xc_pid="$1"
    local xc_log="$2"
    sleep 0.15
    kill -INT "$xc_pid"
    if ! wait "$xc_pid"; then
        echo "xctrace exited with non-zero status:" >&2
        cat "$xc_log" >&2 || true
        return 1
    fi
    ACTIVE_XC_PID=""
}

stop_app_cleanly() {
    local app_pid="$1"
    if kill -0 "$app_pid" 2>/dev/null; then
        kill -TERM "$app_pid" 2>/dev/null || true
        for _ in $(seq 1 50); do
            if ! kill -0 "$app_pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
        done
        if kill -0 "$app_pid" 2>/dev/null; then
            kill -KILL "$app_pid" 2>/dev/null || true
        fi
        wait "$app_pid" 2>/dev/null || true
    fi
    ACTIVE_APP_PID=""
}

LINE_25000_UTF16="$(python3 - "$HOSTILE_50K" <<'PY'
import sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    offset = 0
    for lineno, line in enumerate(f, 1):
        if lineno == 25000:
            print(offset)
            sys.exit(0)
        offset += len(line.encode("utf-16-le")) // 2
sys.exit(1)
PY
)"

echo "[xctrace-audit] Workload 1/3: hostile_50k (trials=$TRIALS, line 25000 caret=$LINE_25000_UTF16, Tier 1 Markdown and Find bar on screen)"
WS_50K="$RUN_TMP_DIR/ws-50k"
mkdir -p "$WS_50K"
python3 - "$HOSTILE_50K" "$WS_50K/hostile_50k.md" "$LINE_25000_UTF16" <<'PY'
import sys
source, target, caret = sys.argv[1], sys.argv[2], int(sys.argv[3])
tier1 = """- parent with **bold**
  - nested with `code`
    1. number with *italic*
- [ ] open task with <https://example.com>
- [x] done task with \\* an escape

---

| Key | Value |
| --- | --- |
| **with** | a \\| b |

"""
with open(source, "r", encoding="utf-8", newline="") as f:
    text = f.read().encode("utf-16-le")
heading = text.find("\n## ".encode("utf-16-le"), caret * 2)
while heading % 2:
    heading = text.find("\n## ".encode("utf-16-le"), heading + 1)
if heading < 0:
    sys.exit("No heading after line 25000")
split = heading + 2
text = text[:split] + tier1.encode("utf-16-le") + text[split:]
with open(target, "w", encoding="utf-8", newline="") as f:
    f.write(text.decode("utf-16-le"))
PY
printf '# Watch Target\n\nInitial state.\n' > "$WS_50K/watch.md"

TRACE_50K="$TRACES_DIR/hostile_50k.trace"
rm -rf "$TRACE_50K"
LOG_50K="$RUN_TMP_DIR/app-50k.log"
XC_LOG_50K="$RUN_TMP_DIR/xc-50k.log"

"$APP_BIN" \
    --open "$WS_50K" \
    --open-file "$WS_50K/hostile_50k.md" \
    --mode mono \
    --caret "$LINE_25000_UTF16" \
    --hold-seconds 180 > "$LOG_50K" 2>&1 &
ACTIVE_APP_PID=$!
wait_for_ready_pid "$LOG_50K" "$ACTIVE_APP_PID"

"$DRIVER_BIN" hostile50k-warmup "$ACTIVE_APP_PID" "$WS_50K/watch.md" >/dev/null
FD_50K_BASE="$(count_open_fds "$ACTIVE_APP_PID")"
PHYS_50K_BASE="$(sample_rusage_mib "$ACTIVE_APP_PID")"

xcrun xctrace record \
    --no-prompt \
    --template "Time Profiler" \
    --instrument "os_signpost" \
    --instrument "Hitches" \
    --recording-options "$REC_OPTS" \
    --attach "$ACTIVE_APP_PID" \
    --time-limit 120s \
    --output "$TRACE_50K" > "$XC_LOG_50K" 2>&1 &
ACTIVE_XC_PID=$!
wait_for_xctrace_ready "$XC_LOG_50K" "$ACTIVE_XC_PID"

SWEEP_50K_LOG="$RUN_TMP_DIR/sweeps-50k.log"
: > "$SWEEP_50K_LOG"
for t in $(seq 1 "$TRIALS"); do
    "$DRIVER_BIN" hostile50k-sweep "$ACTIVE_APP_PID" "$WS_50K/watch.md" "$t" | tee -a "$SWEEP_50K_LOG"
done

stop_xctrace_cleanly "$ACTIVE_XC_PID" "$XC_LOG_50K"
FD_50K_FINAL="$(count_open_fds "$ACTIVE_APP_PID")"
PHYS_50K_FINAL="$(sample_rusage_mib "$ACTIVE_APP_PID")"
PID_50K="$ACTIVE_APP_PID"
stop_app_cleanly "$ACTIVE_APP_PID"

echo "[xctrace-audit] Workload 2/3: quick_switcher_35k (trials=$TRIALS)"
WS_35K="$AUDIT_DIR/ws-35k"
WS_35K_MANIFEST="$AUDIT_DIR/ws-35k.manifest"

python3 - "$PATHS_35K" "$WS_35K" "$WS_35K_MANIFEST" <<'PY'
import hashlib, os, shutil, sys

paths_file, ws_dir, manifest_file = sys.argv[1], sys.argv[2], sys.argv[3]
with open(paths_file, "rb") as f:
    raw = f.read()
digest = hashlib.sha256(raw).hexdigest()
paths = [line for line in raw.decode("utf-8").splitlines() if line.strip()]
expected_stamp = f"{digest}:{len(paths)}\n"

if os.path.isfile(manifest_file) and os.path.isdir(ws_dir):
    with open(manifest_file, "r", encoding="utf-8") as f:
        if f.read() == expected_stamp:
            first_path = os.path.join(ws_dir, paths[0])
            last_path = os.path.join(ws_dir, paths[-1])
            if os.path.isfile(first_path) and os.path.isfile(last_path):
                print(f"reused_ws_35k={len(paths)}")
                sys.exit(0)

if os.path.exists(ws_dir):
    shutil.rmtree(ws_dir)
os.makedirs(ws_dir, exist_ok=True)

created_dirs = set()
for rel in paths:
    full = os.path.join(ws_dir, rel)
    parent = os.path.dirname(full)
    if parent not in created_dirs:
        os.makedirs(parent, exist_ok=True)
        created_dirs.add(parent)
    with open(full, "wb") as out:
        out.write(b"# File\n")

tmp_manifest = f"{manifest_file}.tmp.{os.getpid()}"
with open(tmp_manifest, "w", encoding="utf-8") as f:
    f.write(expected_stamp)
os.replace(tmp_manifest, manifest_file)
print(f"materialized_ws_35k={len(paths)}")
PY

TRACE_35K="$TRACES_DIR/quick_switcher_35k.trace"
rm -rf "$TRACE_35K"
LOG_35K="$RUN_TMP_DIR/app-35k.log"
XC_LOG_35K="$RUN_TMP_DIR/xc-35k.log"

"$APP_BIN" \
    --open "$WS_35K" \
    --hold-seconds 180 > "$LOG_35K" 2>&1 &
ACTIVE_APP_PID=$!
wait_for_ready_pid "$LOG_35K" "$ACTIVE_APP_PID"

"$DRIVER_BIN" switcher-warmup "$ACTIVE_APP_PID" "$QUERIES_JSON"
FD_35K_BASE="$(count_open_fds "$ACTIVE_APP_PID")"
PHYS_35K_BASE="$(sample_rusage_mib "$ACTIVE_APP_PID")"

xcrun xctrace record \
    --no-prompt \
    --template "Time Profiler" \
    --instrument "os_signpost" \
    --instrument "Hitches" \
    --recording-options "$REC_OPTS" \
    --attach "$ACTIVE_APP_PID" \
    --time-limit 120s \
    --output "$TRACE_35K" > "$XC_LOG_35K" 2>&1 &
ACTIVE_XC_PID=$!
wait_for_xctrace_ready "$XC_LOG_35K" "$ACTIVE_XC_PID"

SWEEP_35K_LOG="$RUN_TMP_DIR/sweeps-35k.log"
: > "$SWEEP_35K_LOG"
for t in $(seq 1 "$TRIALS"); do
    "$DRIVER_BIN" switcher-sweep "$ACTIVE_APP_PID" "$QUERIES_JSON" 20 | tee -a "$SWEEP_35K_LOG"
done

stop_xctrace_cleanly "$ACTIVE_XC_PID" "$XC_LOG_35K"
FD_35K_FINAL="$(count_open_fds "$ACTIVE_APP_PID")"
PHYS_35K_FINAL="$(sample_rusage_mib "$ACTIVE_APP_PID")"
PID_35K="$ACTIVE_APP_PID"
stop_app_cleanly "$ACTIVE_APP_PID"

echo "[xctrace-audit] Workload 3/3: workspace_switches (trials=$TRIALS x 50 switches over 6 workspaces)"
WS_SWITCH_ROOT="$AUDIT_DIR/ws-switches"
mkdir -p "$WS_SWITCH_ROOT"
SESSION_6WS="$RUN_TMP_DIR/session-6ws.json"

python3 - "$HOSTILE_50K" "$WS_SWITCH_ROOT" "$SESSION_6WS" <<'PY'
import json, os, shutil, sys

src_file, root_dir, session_file = sys.argv[1], sys.argv[2], sys.argv[3]
src_size = os.path.getsize(src_file)
scroll_lines = [10000, 15000, 20000, 25000, 30000, 35000]
workspaces = []

for idx, line in enumerate(scroll_lines, 1):
    ws_dir = os.path.realpath(os.path.join(root_dir, f"ws-{idx}"))
    os.makedirs(ws_dir, exist_ok=True)
    doc_path = os.path.join(ws_dir, "hostile_50k.md")
    if not os.path.isfile(doc_path) or os.path.getsize(doc_path) != src_size:
        shutil.copy2(src_file, doc_path)
    workspaces.append({
        "id": f"xctrace-ws-{idx}",
        "rootPath": ws_dir,
        "activeFile": {
            "path": os.path.realpath(doc_path),
            "verticalScrollOffset": float(line * 18.0)
        }
    })

payload = {
    "activeWorkspaceId": workspaces[0]["id"],
    "workspaces": workspaces
}
tmp_path = f"{session_file}.tmp"
with open(tmp_path, "w", encoding="utf-8") as f:
    json.dump(payload, f, indent=2, sort_keys=True)
os.replace(tmp_path, session_file)
PY

TRACE_WS="$TRACES_DIR/workspace_switches.trace"
rm -rf "$TRACE_WS"
LOG_WS="$RUN_TMP_DIR/app-ws.log"
XC_LOG_WS="$RUN_TMP_DIR/xc-ws.log"

"$APP_BIN" \
    --restore-session \
    --session-file "$SESSION_6WS" \
    --hold-seconds 180 > "$LOG_WS" 2>&1 &
ACTIVE_APP_PID=$!
wait_for_ready_pid "$LOG_WS" "$ACTIVE_APP_PID"

"$DRIVER_BIN" workspaces-warmup "$ACTIVE_APP_PID" >/dev/null
FD_WS_BASE="$(count_open_fds "$ACTIVE_APP_PID")"
PHYS_WS_BASE="$(sample_rusage_mib "$ACTIVE_APP_PID")"

xcrun xctrace record \
    --no-prompt \
    --template "Time Profiler" \
    --instrument "os_signpost" \
    --instrument "Hitches" \
    --recording-options "$REC_OPTS" \
    --attach "$ACTIVE_APP_PID" \
    --time-limit 120s \
    --output "$TRACE_WS" > "$XC_LOG_WS" 2>&1 &
ACTIVE_XC_PID=$!
wait_for_xctrace_ready "$XC_LOG_WS" "$ACTIVE_XC_PID"

SWEEP_WS_LOG="$RUN_TMP_DIR/sweeps-ws.log"
: > "$SWEEP_WS_LOG"
for t in $(seq 1 "$TRIALS"); do
    "$DRIVER_BIN" workspaces-sweep "$ACTIVE_APP_PID" 50 | tee -a "$SWEEP_WS_LOG"
done

stop_xctrace_cleanly "$ACTIVE_XC_PID" "$XC_LOG_WS"
FD_WS_FINAL="$(count_open_fds "$ACTIVE_APP_PID")"
PHYS_WS_FINAL="$(sample_rusage_mib "$ACTIVE_APP_PID")"
PID_WS="$ACTIVE_APP_PID"
stop_app_cleanly "$ACTIVE_APP_PID"

echo "[xctrace-audit] Parsing exported XML tables and evaluating performance gates..."

python3 - \
    "$TRIALS" \
    "$OUTPUT_JSON" \
    "$OUTPUT_MD" \
    "$TRACE_50K" "$PID_50K" "$FD_50K_BASE" "$FD_50K_FINAL" "$PHYS_50K_BASE" "$PHYS_50K_FINAL" "$SWEEP_50K_LOG" \
    "$TRACE_35K" "$PID_35K" "$FD_35K_BASE" "$FD_35K_FINAL" "$PHYS_35K_BASE" "$PHYS_35K_FINAL" "$SWEEP_35K_LOG" \
    "$TRACE_WS" "$PID_WS" "$FD_WS_BASE" "$FD_WS_FINAL" "$PHYS_WS_BASE" "$PHYS_WS_FINAL" "$SWEEP_WS_LOG" <<'PY'
import collections
import datetime
import json
import math
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

trials = int(sys.argv[1])
output_json_path = sys.argv[2]
output_md_path = sys.argv[3]

workload_specs = [
    ("hostile_50k", sys.argv[4], int(sys.argv[5]), int(sys.argv[6]), int(sys.argv[7]), float(sys.argv[8]), float(sys.argv[9]), sys.argv[10]),
    ("quick_switcher_35k", sys.argv[11], int(sys.argv[12]), int(sys.argv[13]), int(sys.argv[14]), float(sys.argv[15]), float(sys.argv[16]), sys.argv[17]),
    ("workspace_switches", sys.argv[18], int(sys.argv[19]), int(sys.argv[20]), int(sys.argv[21]), float(sys.argv[22]), float(sys.argv[23]), sys.argv[24]),
]

INTERVAL_EDIT = "edit -> parse -> layout -> frame"
INTERVAL_RELOAD = "FSEvents -> Worktree diff -> coordinated reload"
INTERVAL_SWITCHER = "Cmd+T query -> filter -> rank"
INTERVAL_WORKSPACE = "Workspace switch -> first interactive frame"

def xctrace_export(trace_path, args):
    cmd = ["xcrun", "xctrace", "export", "--input", trace_path] + args
    return subprocess.check_output(cmd, text=True)

def build_id_index(root):
    id_map = {}
    for elem in root.iter():
        el_id = elem.attrib.get("id")
        if el_id is not None:
            id_map[el_id] = elem
    return id_map

def resolve_el(elem, id_map):
    if elem is None:
        return None
    ref = elem.attrib.get("ref")
    if ref is not None:
        return id_map.get(ref, elem)
    return elem

def text_of(elem, id_map):
    r = resolve_el(elem, id_map)
    if r is None:
        return ""
    if r.text is not None and r.text.strip():
        return r.text.strip()
    return r.attrib.get("fmt", "").strip()

def percentile(sorted_vals, frac):
    if not sorted_vals:
        return 0.0
    if len(sorted_vals) == 1:
        return sorted_vals[0]
    rank = max(0.0, min(1.0, frac)) * (len(sorted_vals) - 1)
    lo = int(math.floor(rank))
    hi = int(math.ceil(rank))
    if lo == hi:
        return sorted_vals[lo]
    w = rank - lo
    return sorted_vals[lo] + w * (sorted_vals[hi] - sorted_vals[lo])

def summarize_ms(values):
    if not values:
        return {
            "count": 0,
            "min_ms": 0.0,
            "p50_ms": 0.0,
            "p95_ms": 0.0,
            "p99_ms": 0.0,
            "max_ms": 0.0,
        }
    s = sorted(values)
    return {
        "count": len(s),
        "min_ms": round(s[0], 4),
        "p50_ms": round(percentile(s, 0.50), 4),
        "p95_ms": round(percentile(s, 0.95), 4),
        "p99_ms": round(percentile(s, 0.99), 4),
        "max_ms": round(s[-1], 4),
    }

def parse_trace(trace_path, target_pid):
    toc_xml = xctrace_export(trace_path, ["--toc"])
    toc_root = ET.fromstring(toc_xml)
    tables = toc_root.findall(".//run[@number='1']/data/table")

    signpost_indices = []
    hitches_indices = []
    time_profile_indices = []

    for idx, tbl in enumerate(tables, 1):
        schema = tbl.attrib.get("schema", "")
        if schema == "OSSignpostIntervals":
            swift_table = tbl.attrib.get("swift-table", "")
            if "categories: Set([])" in swift_table:
                signpost_indices.insert(0, idx)
            else:
                signpost_indices.append(idx)
        elif schema == "hitches":
            hitches_indices.append(idx)
        elif schema == "time-profile":
            time_profile_indices.append(idx)

    intervals_by_name = collections.defaultdict(list)
    seen_signpost_keys = set()

    for idx in signpost_indices:
        xml_text = xctrace_export(trace_path, ["--xpath", f'/trace-toc/run[@number="1"]/data/table[{idx}]'])
        root = ET.fromstring(xml_text)
        id_map = build_id_index(root)
        for row in root.findall(".//row"):
            subsystem = text_of(row.find("subsystem"), id_map)
            if subsystem != "com.galley.app":
                continue
            name = text_of(row.find("signpost-name"), id_map)
            start_el = resolve_el(row.find("start-time"), id_map)
            dur_el = resolve_el(row.find("duration"), id_map)
            if dur_el is None or not (dur_el.text and dur_el.text.strip().isdigit()):
                continue
            start_ns = int(start_el.text.strip()) if (start_el is not None and start_el.text and start_el.text.strip().isdigit()) else 0
            dur_ns = int(dur_el.text.strip())
            dedupe_key = (start_ns, dur_ns, name)
            if dedupe_key in seen_signpost_keys:
                continue
            seen_signpost_keys.add(dedupe_key)
            intervals_by_name[name].append(dur_ns / 1_000_000.0)

    hitch_durations_ms = []
    for idx in hitches_indices:
        xml_text = xctrace_export(trace_path, ["--xpath", f'/trace-toc/run[@number="1"]/data/table[{idx}]'])
        root = ET.fromstring(xml_text)
        id_map = build_id_index(root)
        for row in root.findall(".//row"):
            proc_el = resolve_el(row.find("process"), id_map)
            if proc_el is None:
                continue
            proc_fmt = proc_el.attrib.get("fmt", "")
            pid_el = resolve_el(proc_el.find("pid"), id_map)
            pid_val = int(pid_el.text.strip()) if (pid_el is not None and pid_el.text and pid_el.text.strip().isdigit()) else -1
            if pid_val != target_pid and not proc_fmt.startswith("GalleyApp"):
                continue
            dur_el = resolve_el(row.find("duration"), id_map)
            if dur_el is None or not (dur_el.text and dur_el.text.strip().isdigit()):
                continue
            hitch_durations_ms.append(int(dur_el.text.strip()) / 1_000_000.0)

    symbol_counts = collections.Counter()
    app_symbol_counts = collections.Counter()
    total_samples = 0

    for idx in time_profile_indices:
        xml_text = xctrace_export(trace_path, ["--xpath", f'/trace-toc/run[@number="1"]/data/table[{idx}]'])
        root = ET.fromstring(xml_text)
        id_map = build_id_index(root)
        for row in root.findall(".//row"):
            total_samples += 1
            bt = resolve_el(row.find("tagged-backtrace"), id_map)
            if bt is None:
                bt = resolve_el(row.find("backtrace"), id_map)
            if bt is None:
                continue
            frames = bt.findall("frame")
            if not frames:
                continue
            top_frame = resolve_el(frames[0], id_map)
            if top_frame is not None:
                fname = top_frame.attrib.get("name", "<unknown>")
                symbol_counts[fname] += 1
            for f_ref in frames:
                f_el = resolve_el(f_ref, id_map)
                if f_el is None:
                    continue
                bin_el = resolve_el(f_el.find("binary"), id_map)
                bin_name = bin_el.attrib.get("name", "") if bin_el is not None else ""
                if bin_name == "GalleyApp":
                    sym_name = f_el.attrib.get("name", "<unknown>")
                    if (
                        sym_name == "main"
                        or "GalleyApplication." in sym_name
                        or "$main()" in sym_name
                        or "withExtendedLifetime" in sym_name
                    ):
                        continue
                    app_symbol_counts[sym_name] += 1
                    break

    top_symbols = [
        {"symbol": sym, "samples": cnt}
        for sym, cnt in symbol_counts.most_common(5)
    ]
    top_app_symbols = [
        {"symbol": sym, "samples": cnt}
        for sym, cnt in app_symbol_counts.most_common(5)
    ]

    return {
        "intervals": {k: summarize_ms(v) for k, v in intervals_by_name.items()},
        "hitches": {
            "total_count": len(hitch_durations_ms),
            "over_16_67_ms_count": sum(1 for d in hitch_durations_ms if d > 16.67),
            "max_hitch_ms": round(max(hitch_durations_ms), 4) if hitch_durations_ms else 0.0,
        },
        "time_profile": {
            "total_samples": total_samples,
            "top_symbols": top_symbols,
            "top_app_symbols": top_app_symbols,
            "limiter": (
                top_app_symbols[0]["symbol"]
                if top_app_symbols
                else (top_symbols[0]["symbol"] if top_symbols else "no_cpu_samples")
            ),
        },
    }

workloads_report = {}
combined_intervals = {}

max_scroll_jump_pt = 0.0
all_toggles_ok = True
toggle_sweeps_count = 0

for name, trace_path, pid, fd_base, fd_final, phys_base, phys_final, sweep_log in workload_specs:
    parsed = parse_trace(trace_path, pid)
    phys_drift = round(phys_final - phys_base, 3)
    fd_delta = fd_final - fd_base

    extra = {}
    if name == "hostile_50k":
        with open(sweep_log, "r", encoding="utf-8") as f:
            for line in f:
                m_jump = re.search(r"max_scroll_jump_pt=([0-9.]+)", line)
                m_tok = re.search(r"toggle_ok=(true|false)", line)
                if m_jump:
                    toggle_sweeps_count += 1
                    max_scroll_jump_pt = max(max_scroll_jump_pt, float(m_jump.group(1)))
                if m_tok and m_tok.group(1) != "true":
                    all_toggles_ok = False
        extra["scroll_jump_max_pt"] = round(max_scroll_jump_pt, 4)
        extra["toggle_sweeps_verified"] = toggle_sweeps_count
        extra["all_toggles_ok"] = all_toggles_ok
    elif name == "quick_switcher_35k":
        telemetry_samples = []
        with open(sweep_log, "r", encoding="utf-8") as f:
            for line in f:
                m = re.search(r"telemetry=(.+)$", line.strip())
                if m:
                    telemetry_samples.append(m.group(1))
        extra["telemetry_samples"] = telemetry_samples

    workloads_report[name] = {
        "trace_path": trace_path,
        "pid": pid,
        "trials": trials,
        "resources": {
            "fds_baseline": fd_base,
            "fds_final": fd_final,
            "fds_delta": fd_delta,
            "phys_footprint_baseline_mib": round(phys_base, 3),
            "phys_footprint_final_mib": round(phys_final, 3),
            "phys_footprint_drift_mib": phys_drift,
        },
        **parsed,
        **extra,
    }

edit_stats = workloads_report["hostile_50k"]["intervals"].get(INTERVAL_EDIT, summarize_ms([]))
reload_stats = workloads_report["hostile_50k"]["intervals"].get(INTERVAL_RELOAD, summarize_ms([]))
switcher_stats = workloads_report["quick_switcher_35k"]["intervals"].get(INTERVAL_SWITCHER, summarize_ms([]))
ws_stats = workloads_report["workspace_switches"]["intervals"].get(INTERVAL_WORKSPACE, summarize_ms([]))

combined_intervals = {
    INTERVAL_EDIT: edit_stats,
    INTERVAL_RELOAD: reload_stats,
    INTERVAL_SWITCHER: switcher_stats,
    INTERVAL_WORKSPACE: ws_stats,
}

hitches_50k_over_16_67 = workloads_report["hostile_50k"]["hitches"]["over_16_67_ms_count"]
total_hitches_over_16_67 = sum(
    w["hitches"]["over_16_67_ms_count"] for w in workloads_report.values()
)
ws_phys_drift = workloads_report["workspace_switches"]["resources"]["phys_footprint_drift_mib"]
ws_fd_delta = workloads_report["workspace_switches"]["resources"]["fds_delta"]
max_phys_drift = max(w["resources"]["phys_footprint_drift_mib"] for w in workloads_report.values())
max_fd_delta = max(w["resources"]["fds_delta"] for w in workloads_report.values())

gates = {
    "all_four_signpost_intervals_observed": (
        edit_stats["count"] >= trials
        and reload_stats["count"] >= trials
        and switcher_stats["count"] >= trials
        and ws_stats["count"] >= trials
    ),
    "hostile_50k_edit_p99_le_16ms": edit_stats["count"] >= trials and edit_stats["p99_ms"] <= 16.0,
    "hostile_50k_edit_p99_target_8_33ms_met": edit_stats["count"] >= trials and edit_stats["p99_ms"] <= 8.33,
    "hostile_50k_hitches_over_16_67ms_eq_0": hitches_50k_over_16_67 == 0,
    "all_workloads_hitches_over_16_67ms_eq_0": total_hitches_over_16_67 == 0,
    "same_wrap_scroll_jump_eq_0pt": toggle_sweeps_count == trials and all_toggles_ok and max_scroll_jump_pt <= 0.001,
    "quick_switcher_35k_p99_le_10ms": switcher_stats["count"] >= trials and switcher_stats["p99_ms"] <= 10.0,
    "workspace_switch_max_le_50ms": ws_stats["count"] >= trials and ws_stats["max_ms"] <= 50.0,
    "workspace_switch_warm_p99_target_8_33ms_met": ws_stats["count"] >= trials and ws_stats["p99_ms"] <= 8.33,
    "phys_footprint_drift_le_15mib": ws_phys_drift <= 15.0 and max_phys_drift <= 15.0,
    "open_fd_delta_le_0": ws_fd_delta <= 0 and max_fd_delta <= 0,
}

hard_gate_keys = [
    "all_four_signpost_intervals_observed",
    "hostile_50k_edit_p99_le_16ms",
    "hostile_50k_hitches_over_16_67ms_eq_0",
    "same_wrap_scroll_jump_eq_0pt",
    "quick_switcher_35k_p99_le_10ms",
    "workspace_switch_max_le_50ms",
    "phys_footprint_drift_le_15mib",
    "open_fd_delta_le_0",
]

overall_pass = all(gates[k] for k in hard_gate_keys)

summary = {
    "generated_at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "trials": trials,
    "overall_status": "PASS" if overall_pass else "FAIL",
    "gates": gates,
    "signpost_intervals": combined_intervals,
    "hitches": {
        "hostile_50k_over_16_67_ms": hitches_50k_over_16_67,
        "all_workloads_over_16_67_ms": total_hitches_over_16_67,
    },
    "scroll_jump_max_pt": round(max_scroll_jump_pt, 4),
    "resources_summary": {
        "workspace_switches_phys_drift_mib": ws_phys_drift,
        "max_phys_drift_mib": max_phys_drift,
        "workspace_switches_fd_delta": ws_fd_delta,
        "max_fd_delta": max_fd_delta,
    },
    "workloads": workloads_report,
}

os.makedirs(os.path.dirname(os.path.abspath(output_json_path)), exist_ok=True)
tmp_json = f"{output_json_path}.tmp.{os.getpid()}"
with open(tmp_json, "w", encoding="utf-8") as f:
    json.dump(summary, f, indent=2, sort_keys=True)
    f.write("\n")
os.replace(tmp_json, output_json_path)

md_lines = [
    "# Galley `xctrace` Instruments Audit Summary",
    "",
    f"- Status: **{summary['overall_status']}**",
    f"- Trials per workload: `{trials}`",
    f"- Generated (UTC): `{summary['generated_at_utc']}`",
    "",
    "## OSSignposter Intervals (`com.galley.app`)",
    "",
    "| Interval | Count | p50 (ms) | p95 (ms) | p99 (ms) | Max (ms) | Gate |",
    "| --- | ---: | ---: | ---: | ---: | ---: | --- |",
    f"| `{INTERVAL_EDIT}` | {edit_stats['count']} | {edit_stats['p50_ms']:.3f} | {edit_stats['p95_ms']:.3f} | {edit_stats['p99_ms']:.3f} | {edit_stats['max_ms']:.3f} | {'PASS' if gates['hostile_50k_edit_p99_le_16ms'] else 'FAIL'} (<= 16.0 ms; <= 8.33 ms target: {'MET' if gates['hostile_50k_edit_p99_target_8_33ms_met'] else 'MISSED'}) |",
    f"| `{INTERVAL_RELOAD}` | {reload_stats['count']} | {reload_stats['p50_ms']:.3f} | {reload_stats['p95_ms']:.3f} | {reload_stats['p99_ms']:.3f} | {reload_stats['max_ms']:.3f} | {'PASS' if reload_stats['count'] >= trials else 'FAIL'} (count >= {trials}) |",
    f"| `{INTERVAL_SWITCHER}` | {switcher_stats['count']} | {switcher_stats['p50_ms']:.3f} | {switcher_stats['p95_ms']:.3f} | {switcher_stats['p99_ms']:.3f} | {switcher_stats['max_ms']:.3f} | {'PASS' if gates['quick_switcher_35k_p99_le_10ms'] else 'FAIL'} (<= 10.0 ms p99) |",
    f"| `{INTERVAL_WORKSPACE}` | {ws_stats['count']} | {ws_stats['p50_ms']:.3f} | {ws_stats['p95_ms']:.3f} | {ws_stats['p99_ms']:.3f} | {ws_stats['max_ms']:.3f} | {'PASS' if gates['workspace_switch_max_le_50ms'] else 'FAIL'} (<= 50.0 ms max; <= 8.33 ms p99 target: {'MET' if gates['workspace_switch_warm_p99_target_8_33ms_met'] else 'MISSED'}) |",
    "",
    "## Hitches, Scroll Stability, Memory, and File Descriptors",
    "",
    "| Metric | Observed | Gate |",
    "| --- | --- | --- |",
    f"| `hostile_50k` hitches > 16.67 ms | `{hitches_50k_over_16_67}` (max `{workloads_report['hostile_50k']['hitches']['max_hitch_ms']:.2f} ms`) | {'PASS' if gates['hostile_50k_hitches_over_16_67ms_eq_0'] else 'FAIL'} |",
    f"| Same-wrap scroll jump | `{max_scroll_jump_pt:.4f} pt` (`{toggle_sweeps_count}/{trials}` sweeps) | {'PASS' if gates['same_wrap_scroll_jump_eq_0pt'] else 'FAIL'} |",
    f"| `phys_footprint` drift (6-Workspace switches / max) | `{ws_phys_drift:+.2f} MiB` / `{max_phys_drift:+.2f} MiB` | {'PASS' if gates['phys_footprint_drift_le_15mib'] else 'FAIL'} (<= 15.0 MiB) |",
    f"| `lsof` open FD delta (6-Workspace switches / max) | `{ws_fd_delta:+d}` / `{max_fd_delta:+d}` | {'PASS' if gates['open_fd_delta_le_0'] else 'FAIL'} (<= 0) |",
    "",
    "## Measured CPU Limiters (`time-profile`)",
    "",
]

for wname, wdata in workloads_report.items():
    tp = wdata["time_profile"]
    md_lines.append(f"- `{wname}` (`{tp['total_samples']}` samples): limiter `{tp['limiter']}`")

md_lines.append("")
os.makedirs(os.path.dirname(os.path.abspath(output_md_path)), exist_ok=True)
tmp_md = f"{output_md_path}.tmp.{os.getpid()}"
with open(tmp_md, "w", encoding="utf-8") as f:
    f.write("\n".join(md_lines))
os.replace(tmp_md, output_md_path)

print("\n".join(md_lines))
if not overall_pass:
    failed = [k for k in hard_gate_keys if not gates[k]]
    print(f"xctrace-audit FAILED gates: {failed}", file=sys.stderr)
    sys.exit(1)
PY
