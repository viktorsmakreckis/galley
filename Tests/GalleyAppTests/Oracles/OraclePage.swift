import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

/// What a person sees of a document while they read it. Heights are measured from the top edge of the editor, which
/// stays where it is when a bar opens.
@MainActor
struct OraclePage {
    struct Line {
        let number: Int
        let height: CGFloat

        func moved(by lines: Int) -> Line { Line(number: number + lines, height: height) }
    }

    static let documents = ["v1_SPEC.md", "v1.1_SPEC.md", "README.md"]
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    private(set) var reader: Reader
    let name: String
    private var clip: NSRect { reader.editor.scrollView.contentView.frame }

    init(_ file: URL, _ mode: EditorChromeMode, _ name: String) throws {
        self.name = name
        let session = file.deletingLastPathComponent().appendingPathComponent("session.json")
        reader = try Reader(session: session, mode: mode) { try $0.openStandaloneFile(at: file, chromeMode: mode) }
    }

    mutating func relaunch(meanwhile: () throws -> Void) throws {
        try reader.controller.saveSession()
        let size = reader.window.contentView!.frame.size
        let session = reader.controller.workspaceCoordinator.sessionStore.fileURL
        reader.close()
        try meanwhile()
        reader = try Reader(session: session, size: size) { _ = try $0.restoreSession() }
    }

    func setWidth(_ width: CGFloat) {
        reader.window.setContentSize(NSSize(width: width, height: reader.window.contentView!.frame.height))
        reader.finishEvent()
    }

    func turnWheel(toShare share: Double) {
        let steps = Int((reader.textView.frame.height - reader.pageHeight) * share / 90)
        for step in 0..<max(steps, 1) {
            let before = reader.lines
            reader.turnWheel(by: 90)
            let after = reader.lines
            assertShowsEveryLine("wheel step \(step)", pixels: step % 4 == 0)
            let moves = after.compactMap { line in before.first { $0.number == line.number }.map { $0.top - line.top } }
            XCTAssertFalse(moves.isEmpty, "\(name): wheel step \(step) skipped lines")
            XCTAssertTrue(moves.allSatisfy { abs($0 - 90) <= 1 }, "\(name): wheel step \(step) moved the text by \(moves)")
        }
    }

    func putALineAtTheTop() -> Line? {
        guard let line = line(below: 0) else {
            return nil
        }
        reader.turnWheel(by: Int(line.height.rounded(.down)))
        return self.line(below: 0)
    }

    /// The first line that starts at this height or below it.
    func line(below height: CGFloat) -> Line? {
        reader.lines.map { Line(number: $0.number, height: $0.top + clip.minY) }.first { $0.height >= height - 0.5 }
    }

    func assertStays(_ line: Line, _ moment: String, file: StaticString = #filePath, at place: UInt = #line) {
        assertShowsEveryLine(moment, file: file, at: place)
        guard let now = reader.lines.first(where: { $0.number == line.number }) else {
            let shown = reader.lines.first?.number ?? 0
            return XCTFail("\(name), \(moment): line \(line.number) left the page, which starts at \(shown)", file: file, line: place)
        }
        XCTAssertEqual(now.top + clip.minY, line.height, accuracy: 1, "\(name), \(moment): line \(line.number)", file: file, line: place)
    }

    /// No hole, no line left out, and each line with words in it shows something in its place.
    func assertShowsEveryLine(_ moment: String, pixels: Bool = true, file: StaticString = #filePath, at place: UInt = #line) {
        let lines = reader.lines
        guard let first = lines.first, let last = lines.last else {
            return XCTFail("\(name), \(moment): the page is empty", file: file, line: place)
        }
        XCTAssertEqual(lines.map(\.number), Array(first.number...last.number), "\(name), \(moment)", file: file, line: place)
        XCTAssertTrue(first.number == 1 || first.top <= 1, "\(name), \(moment): empty at the top", file: file, line: place)
        let isFull = last.number >= reader.lineCount || last.bottom >= reader.pageHeight - 1
        XCTAssertTrue(isFull, "\(name), \(moment): empty at the bottom", file: file, line: place)
        for (line, next) in zip(lines, lines.dropFirst()) {
            XCTAssertEqual(line.bottom, next.top, accuracy: 1, "\(name), \(moment): a hole", file: file, line: place)
        }
        guard pixels else {
            return
        }
        let shot = Shot(of: reader.editor.scrollView, scale: 1)
        let words = reader.textView.galleyTextStorage.string.components(separatedBy: "\n")
        let left = clip.minX + reader.textView.textContainerOrigin.x
        let blank = lines.filter { line in
            let text = words[line.number - 1]
            guard line.top >= 0, line.bottom <= reader.pageHeight, line.bottom - line.top >= 12,
                  text.contains(where: \.isLetter), !text.contains("```")
            else {
                return false
            }
            let box = CGRect(x: left, y: clip.minY + line.top, width: clip.maxX - left - 20, height: line.bottom - line.top)
            return shot.inkedPixels(in: shot.box(box)) < 3
        }
        XCTAssertEqual(blank.map(\.number), [], "\(name), \(moment): lines without ink", file: file, line: place)
    }
}

extension Shot {
    func commonColor(in box: Box) -> Color {
        var counts: [Color: Int] = [:]
        for y in box.minY...max(box.minY, box.maxY) {
            for x in box.minX...max(box.minX, box.maxX) {
                counts[color(x, y), default: 0] += 1
            }
        }
        return counts.max { $0.value < $1.value }!.key
    }

    /// Pixels that a person can tell from the ground. Fills and borders of cards are paler.
    func inkedPixels(in box: Box) -> Int {
        let ground = commonColor(in: box)
        var count = 0
        for y in box.minY...max(box.minY, box.maxY) {
            for x in box.minX...max(box.minX, box.maxX) {
                let color = color(x, y)
                if Self.differ(color, ground, by: 40), Self.contrast(color, ground) > 2 {
                    count += 1
                }
            }
        }
        return count
    }
}
