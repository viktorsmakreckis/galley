import AppKit
import XCTest
@testable import GalleyApp
@testable import GalleyCore

@MainActor
private extension Reader {
    /// The column widths of every table row that has a layout, by line number.
    var columns: [Int: [CGFloat]] {
        let layoutManager = textView.galleyTextLayoutManager
        let storage = textView.galleyContentStorage
        var columns: [Int: [CGFloat]] = [:]
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: []) { fragment in
            guard fragment.state == .layoutAvailable,
                  case .pipeTable(let row) = (fragment as? GalleyLayoutFragment)?.decoration.blockSurface
            else {
                return true
            }
            let offset = storage.offset(from: storage.documentRange.location, to: fragment.rangeInElement.location)
            let line = UTF16CodeUnitOffset(exact: offset).flatMap { editor.documentState.engine.bridge.lineIndex(for: $0) }
            columns[line!.rawValue + 1] = row.columnWidths
            return true
        }
        return columns
    }

    func range(_ needle: String) -> NSRange {
        (textView.galleyTextStorage.string as NSString).range(of: needle)
    }

    func putCaret(in needle: String) {
        editor.setSelection(NSRange(location: range(needle).location + 1, length: 0))
        finishEvent()
    }

    func show(_ needle: String) {
        textView.scrollRangeToVisible(range(needle))
        finishEvent()
        finishEvent()
    }
}

@MainActor
final class TableColumnStabilityTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("galley-columns-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func open(_ text: String, mode: EditorChromeMode = .technicalIDE) throws -> Reader {
        let file = folder.appendingPathComponent("\(UUID().uuidString).md")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let reader = try Reader(file, mode: mode)
        reader.textView.pasteboard = NSPasteboard(name: NSPasteboard.Name("galley-columns-\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in
            reader.textView.pasteboard.releaseGlobally()
            reader.close()
        }
        return reader
    }

    /// The first screen has short words. The rows after row 100 have Markdown that is far longer than what it shows.
    private static func table(rows count: Int = 300, replacing special: [Int: String] = [:]) -> String {
        let rows = (1...count).map { row -> String in
            if let text = special[row] {
                return text
            }
            guard row > 100 else {
                return "| Berth \(row) | Gull | Paint the hull |"
            }
            switch row % 4 {
            case 0: return "| Berth \(row) | **Heron and Tern** | Scrape the **whole** hull |"
            case 1: return "| Berth \(row) | `mooring --line` | Coil the rope |"
            case 2: return "| Berth \(row) | [Plover](https://example.com/boats/plover/history) | Oil the winch |"
            default: return "| Berth \(row) | Dunlin | Read ***all*** of `the log` |"
            }
        }
        return "| Place | Boat | Work |\n|---|:---:|---:|\n" + rows.joined(separator: "\n") + "\n"
    }

    private func assertOneSetOfColumns(
        _ reader: Reader, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let columns = reader.columns
        XCTAssertFalse(columns.isEmpty, message, file: file, line: line)
        XCTAssertEqual(Set(columns.values).count, 1, message, file: file, line: line)
    }

    func testScrollingMovesNoColumn() throws {
        for mode in [EditorChromeMode.technicalIDE, .monospaceWriter] {
            let reader = try open("# Harbour\n\n" + Self.table() + "\nThe end\n", mode: mode)
            let atTheTop = try XCTUnwrap(reader.columns[3])
            for part in [0.25, 0.5, 0.75, 1, 0.4, 0] as [CGFloat] {
                reader.jump(to: part)
                XCTAssertEqual(Set(reader.columns.values), [atTheTop], "\(mode) at \(part)")
            }
            for _ in 0..<40 {
                reader.turnWheel(by: 300)
            }
            XCTAssertEqual(Set(reader.columns.values), [atTheTop], "\(mode) after the wheel")
        }
    }

    func testADefinitionThatComesOrGoesMovesTheColumnsOfEveryRow() throws {
        let special = [2: "| Berth 2 | [Tern][the-long-label-of-a-boat] | Paint |"]
        let reader = try open(Self.table(replacing: special) + "\n[the-long-label-of-a-boat]: tern.md\n")
        let linked = try XCTUnwrap(reader.columns[1])
        reader.show("tern.md")
        reader.editor.setSelection(reader.range("tern.md"))
        reader.textView.deleteBackward(nil)
        reader.finishEvent()
        for place in ["Berth 300", "Berth 150", "Place"] {
            reader.show(place)
            assertOneSetOfColumns(reader, "without the definition, at \(place)")
        }
        XCTAssertGreaterThan(try XCTUnwrap(reader.columns[1])[1], linked[1] + 50, "the brackets need room now")
        reader.undo()
        for place in ["Berth 300", "Place"] {
            reader.show(place)
            XCTAssertEqual(Set(reader.columns.values), [linked], "with the definition again, at \(place)")
        }
    }

    func testOpeningARowMovesNoColumn() throws {
        // The widest text of each column has marks, so a row measured with its marks would be wider.
        let special = [
            4: "| **The long quay by the *old* lighthouse** | `mooring --line --with-a-name` | Paint |",
            6: "| Berth 6 | [Plover](https://example.com/boats/plover/history) | ~~Scrape~~ the ***whole*** hull and `oil` it |"
        ]
        let reader = try open(Self.table(replacing: special))
        let before = try XCTUnwrap(reader.columns[1])
        for place in ["Place", ":---:", "long quay", "old", "mooring --line --with", "Plover", "whole", "oil", "Berth 90 ", "Berth 201"] {
            reader.show(place)
            reader.putCaret(in: place)
            XCTAssertEqual(Set(reader.columns.values), [before], "caret in \(place)")
        }
        // A selection that grows out of the open row leaves it open.
        reader.show("Berth 201")
        let from = reader.range("Berth 201"), to = reader.range("Berth 205")
        reader.editor.setSelection(NSRange(location: from.location + 1, length: to.location - from.location))
        reader.finishEvent()
        XCTAssertEqual(Set(reader.columns.values), [before], "selected rows")
    }

    func testAnEditMovesEveryRowTogetherAndTheLineStays() throws {
        let reader = try open(Self.table())
        reader.jump(to: 1)
        reader.jump(to: 0.5)
        let before = try XCTUnwrap(reader.columns.values.first)
        reader.show("Berth 110 ")
        let end = NSMaxRange(reader.range("Berth 110"))
        reader.editor.setSelection(NSRange(location: end, length: 0))
        reader.finishEvent()
        let top = try reader.editor.heightOnScreen(ofLineAt: end)
        // Long enough to wrap the Markdown of the row, with either kind of scroll bar.
        for (count, letter) in " behind the old lighthouse on the long quay of the north harbour and the mill".enumerated() {
            reader.type(String(letter))
            XCTAssertEqual(
                try reader.editor.heightOnScreen(ofLineAt: end), top, accuracy: reader.rounding,
                "after \(count + 1) letters, columns \(reader.columns.values.first ?? []), page \(reader.lines.prefix(3))"
            )
        }
        assertOneSetOfColumns(reader, "after typing")
        XCTAssertGreaterThan(try XCTUnwrap(reader.columns.values.first)[0], before[0] + 40)
        let after = try XCTUnwrap(reader.columns.values.first)
        for part in [1, 0] as [CGFloat] {
            reader.jump(to: part)
            XCTAssertEqual(Set(reader.columns.values), [after], "at \(part)")
        }
        XCTAssertEqual(try open(reader.textView.galleyTextStorage.string).columns[1], after, "a fresh copy")
    }

    /// A wider first column leaves less room for the notes, so rows above the caret wrap into more lines.
    func testTheTypedLineStaysWhenRowsAboveItWrapAnew() throws {
        let words = "scrape the hull and coil the rope before the tide turns and the boats come home to the quay".split(separator: " ")
        let rows = (1...200).map { row in
            let note = (0..<(8 + row % 23)).map { String(words[$0 % words.count]) }.joined(separator: " ")
            return "| Berth \(row) | \(note) |"
        }
        let reader = try open("| Place | Notes |\n|---|---|\n" + rows.joined(separator: "\n") + "\n")
        reader.show("Berth 110 ")
        let end = NSMaxRange(reader.range("Berth 110"))
        reader.editor.setSelection(NSRange(location: end, length: 0))
        reader.finishEvent()
        let top = try reader.editor.heightOnScreen(ofLineAt: end)
        let first = try XCTUnwrap(reader.lines.first)
        for letter in " behind the old lighthouse on the quay" {
            reader.type(String(letter))
            XCTAssertEqual(try reader.editor.heightOnScreen(ofLineAt: end), top, accuracy: reader.rounding)
        }
        XCTAssertNotEqual(reader.lines.first, first, "no row above wrapped anew, so this test shows nothing")
        reader.undo()
        XCTAssertEqual(try reader.editor.heightOnScreen(ofLineAt: end), top, accuracy: reader.rounding, "after Undo")
        assertOneSetOfColumns(reader, "after Undo")
    }

    /// 128 rows count: the names of the columns, the line below them and 126 rows of text.
    func testAWideWordAfterRow128WrapsInItsColumn() throws {
        let address = "https://example.com/" + String(repeating: "harbour", count: 20)
        let columns = try XCTUnwrap(open(Self.table()).columns[1])
        let reader = try open(Self.table(replacing: [127: "| Berth 127 | \(address) | Paint |"]))
        XCTAssertEqual(reader.columns[1], columns)
        reader.show("Berth 127")
        XCTAssertEqual(Set(reader.columns.values), [columns])
        let row = try reader.editor.heightOnScreen(ofLineAt: reader.range("| Berth 127").location)
        let next = try reader.editor.heightOnScreen(ofLineAt: reader.range("| Berth 128").location)
        XCTAssertGreaterThan(next - row, 80, "the address takes several lines")

        let measured = try open(Self.table(replacing: [126: "| Berth 126 | \(address) | Paint |"]))
        XCTAssertNotEqual(measured.columns[1], columns)
    }

    func testOnlyAnEditInTheFirstRowsMeasuresThemAgain() throws {
        let reader = try open("Harbour\n\n" + Self.table() + "\nThe end\n")
        func measured() throws -> MeasuredTableColumns {
            try XCTUnwrap(reader.editor.documentState.tableColumnWidthsCache.values.first)
        }
        let first = try measured()
        reader.jump(to: 1)
        reader.jump(to: 0)
        reader.putCaret(in: "Berth 3 ")
        reader.putCaret(in: "Harbour")
        reader.type("s")
        reader.show("Berth 200")
        reader.putCaret(in: "Berth 200")
        reader.type("s")
        reader.jump(to: 0)
        reader.window.setContentSize(NSSize(width: 900, height: 800))
        reader.finishEvent()
        XCTAssertTrue(try measured() === first)
        assertOneSetOfColumns(reader, "in a narrower window")

        reader.putCaret(in: "Berth 3 ")
        reader.type("s")
        XCTAssertFalse(try measured() === first)
    }

    func testRowsAddedBelowAShortTableCount() throws {
        let reader = try open("| Boat | Work |\n|---|---|\n| Gull | Paint |\n\nThe end\n")
        reader.editor.setSelection(NSRange(location: NSMaxRange(reader.range("Paint |")) + 1, length: 0))
        for letter in "| The heron with the long name | Oil |" {
            reader.type(String(letter))
        }
        XCTAssertEqual(reader.columns[1], try open(reader.textView.galleyTextStorage.string).columns[1])
        assertOneSetOfColumns(reader, "with a new row")
    }

    func testAnotherViewModeMeasuresInItsOwnFont() throws {
        let reader = try open(Self.table())
        reader.controller.toggleViewMode(nil)
        reader.finishEvent()
        XCTAssertEqual(reader.columns[1], try open(Self.table(), mode: .monospaceWriter).columns[1])
        assertOneSetOfColumns(reader, "in the other mode")
    }
}
