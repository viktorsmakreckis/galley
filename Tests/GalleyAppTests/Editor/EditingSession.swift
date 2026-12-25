import AppKit
import Darwin
@testable import GalleyApp

/// 150 random edits, undos, selections and scrolls in a made-up document of about 200 short paragraphs. With
/// `isLong` it has about 2,800 lines, more than are kept laid out.
/// The seed decides all of it, so a session that freezes once freezes again.
@MainActor
struct EditingSession {
    private static let blocks = [
        "",
        "Rain at the coast.",
        "Boats came home before dark.",
        "# Notes",
        "## Tide",
        "- wet rope",
        "- [ ] sail",
        "```\ntide\n```",
        "| x | y |\n|---|---|\n| 3 | 4 |",
        "> storm",
        String(repeating: "cold winds blow ", count: 30),
    ]

    let seed: Int
    private var random: SplitMix64
    private let editor: EditorHarness
    /// The steps that took over a second, without the time in which the machine itself stood still.
    private(set) var slowSteps: [String] = []

    private var length: Int { editor.textView.galleyTextStorage.length }
    private var undoManager: UndoManager { editor.textView.undoManager! }

    init(seed: Int, isLong: Bool = false) {
        self.seed = seed
        var random = SplitMix64(state: UInt64(seed))
        var text = "\n\n## Tide one\n\nBoats here."
        for _ in 0..<(25 + random.below(50)) {
            text += "\n\n" + Self.blocks[random.below(Self.blocks.count)]
        }
        for index in 0..<(20 + random.below(25) + (isLong ? 300 : 0)) {
            text += "\n\n\n\n## Tide nr\(index).\n\nBoats here.\n\nRain at the coast."
        }
        self.random = random
        editor = EditorHarness(text + "\n\n")
    }

    mutating func run(reporting report: (String) -> Void) {
        for step in 0..<150 {
            autoreleasepool {
                let name = "session \(seed), step \(step)"
                let watch = MachineWatch.shared
                watch.restart()
                let start = ContinuousClock.now
                defer {
                    let time = ContinuousClock.now - start
                    if time - watch.longestPause > .seconds(1) {
                        slowSteps.append("\(name): \(time), machine \(watch.longestPause)")
                    }
                }
                switch random.below(100) {
                case 0..<20:
                    report("\(name), caret")
                    select(upTo: 1)
                case 20..<34:
                    report("\(name), select")
                    select(upTo: 60)
                case 34..<44:
                    report("\(name), type")
                    editor.type(["a", "boat ", "\n", "- y"][random.below(4)])
                case 44..<54:
                    report("\(name), backspace")
                    editor.textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
                    editor.finishEvent()
                    editor.layout()
                case 54..<62:
                    report("\(name), delete")
                    select(upTo: 200)
                    if editor.textView.selectedRange().length > 0 {
                        editor.textView.delete(nil)
                        editor.finishEvent()
                        editor.layout()
                    }
                case 62..<74:
                    report("\(name), type a heading")
                    select(upTo: 1)
                    editor.type("\n\n## Tide log\(step).\n\nBoats here.\n\nRain at the coast.\n\n")
                case 74..<86:
                    report("\(name), undo")
                    for _ in 0..<(1 + random.below(6)) where undoManager.canUndo {
                        editor.undo()
                    }
                case 86..<92:
                    report("\(name), redo")
                    for _ in 0..<(1 + random.below(4)) where undoManager.canRedo {
                        editor.redo()
                    }
                default:
                    report("\(name), scroll")
                    let y = random.below(max(1, Int(editor.textView.frame.height)))
                    let scrollView = editor.controller.scrollView
                    scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                    editor.layout()
                }
            }
        }
        editor.window.close()
    }

    private mutating func select(upTo longest: Int) {
        let location = place()
        let range = NSRange(location: location, length: min(length - location, random.below(longest)))
        editor.controller.setSelection(range)
        editor.textView.scrollRangeToVisible(range)
        editor.controller.layoutVisibleViewport()
        editor.finishEvent()
    }

    /// Mostly near the end or the start, where the freezes were found.
    private mutating func place() -> Int {
        let edge = max(1, length / 7)
        switch random.below(10) {
        case 0..<4: return max(0, length - random.below(edge))
        case 4..<6: return random.below(edge)
        default: return random.below(length + 1)
        }
    }
}

private struct SplitMix64 {
    var state: UInt64

    mutating func below(_ bound: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(max(1, bound)))
    }
}

/// Knows for how long the machine let nothing run. CI machines do that for some hundred milliseconds now and then.
final class MachineWatch: @unchecked Sendable {
    static let shared = MachineWatch()

    private let lock = NSLock()
    private var pause = Duration.zero
    var longestPause: Duration { lock.withLock { pause } }

    private init() {
        Thread.detachNewThread { [self] in
            while true {
                let start = ContinuousClock.now
                usleep(10_000)
                let late = ContinuousClock.now - start - .milliseconds(10)
                lock.withLock { pause = max(pause, late) }
            }
        }
    }

    func restart() {
        lock.withLock { pause = .zero }
    }
}

/// Ends the test process as soon as it has grown by 900 MB. A frozen TextKit layout never returns and takes about
/// half a gigabyte per second, so no code on the main thread could stop it.
final class MemoryGuard: @unchecked Sendable {
    private static let allowedGrowth: UInt64 = 900_000_000

    private let lock = NSLock()
    private var baseline = MemoryGuard.footprint()
    private var activity = "start"
    private var isStopped = false

    init() {
        Thread.detachNewThread { [self] in
            while true {
                usleep(50_000)
                let (baseline, activity, isStopped) = lock.withLock { (self.baseline, self.activity, self.isStopped) }
                if isStopped {
                    return
                }
                let footprint = Self.footprint()
                if footprint > baseline + Self.allowedGrowth {
                    let growth = (footprint - baseline) / 1_000_000
                    FileHandle.standardError.write(Data("FROZEN after \(growth) MB of growth at \(activity)\n".utf8))
                    _exit(99)
                }
            }
        }
    }

    func note(_ activity: String) {
        lock.withLock { self.activity = activity }
    }

    func restart() {
        lock.withLock { baseline = Self.footprint() }
    }

    func stop() {
        lock.withLock { isStopped = true }
    }

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
