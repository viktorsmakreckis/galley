import Darwin
import Foundation
import XCTest
@testable import GalleyCore

final class CodecTests: XCTestCase {
    func testFileIdentitySHA256AndHex() throws {
        let emptyDigest = FileIdentity.sha256(of: Data())
        XCTAssertEqual(emptyDigest.count, 32)
        XCTAssertEqual(
            FileIdentity.hexString(for: emptyDigest),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )

        let abcDigest = FileIdentity.sha256(of: Data("abc".utf8))
        let identity = FileIdentity(inode: 42_000, sha256: abcDigest)
        XCTAssertEqual(
            identity.sha256Hex,
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )

        let encoded = try JSONEncoder().encode(identity)
        let decoded = try JSONDecoder().decode(FileIdentity.self, from: encoded)
        XCTAssertEqual(decoded, identity)
    }

    func testFileCodecUTF8AndBOMVariants() throws {
        let plain = Data("# Title\n\nEmoji 👩‍👩‍👧‍👦 and 日本語\n".utf8)
        let plainDoc = FileCodec.decode(plain, posixPermissions: 0o640)
        XCTAssertEqual(plainDoc.text, "# Title\n\nEmoji 👩‍👩‍👧‍👦 and 日本語\n")
        XCTAssertEqual(plainDoc.metadata.encoding, .utf8)
        XCTAssertFalse(plainDoc.metadata.hasUTF8BOM)
        XCTAssertEqual(plainDoc.metadata.lineEndingProfile, .lf)
        XCTAssertTrue(plainDoc.metadata.hasTrailingNewline)
        XCTAssertEqual(plainDoc.metadata.posixPermissions, 0o640)
        XCTAssertEqual(try FileCodec.encode(plainDoc.text, metadata: plainDoc.metadata), plain)

        let bomBytes = Data([0xEF, 0xBB, 0xBF]) + Data("Hello\nWorld".utf8)
        let bomDoc = FileCodec.decode(bomBytes)
        XCTAssertEqual(bomDoc.text, "Hello\nWorld")
        XCTAssertEqual(bomDoc.metadata.encoding, .utf8)
        XCTAssertTrue(bomDoc.metadata.hasUTF8BOM)
        XCTAssertEqual(bomDoc.metadata.lineEndingProfile, .lf)
        XCTAssertFalse(bomDoc.metadata.hasTrailingNewline)
        XCTAssertEqual(try FileCodec.encode(bomDoc.text, metadata: bomDoc.metadata), bomBytes)

        let emptyBOM = Data([0xEF, 0xBB, 0xBF])
        let emptyBOMDoc = FileCodec.decode(emptyBOM)
        XCTAssertEqual(emptyBOMDoc.text, "")
        XCTAssertEqual(emptyBOMDoc.metadata.encoding, .utf8)
        XCTAssertTrue(emptyBOMDoc.metadata.hasUTF8BOM)
        XCTAssertEqual(emptyBOMDoc.metadata.lineEndingProfile, .lf)
        XCTAssertFalse(emptyBOMDoc.metadata.hasTrailingNewline)
        XCTAssertEqual(try FileCodec.encode(emptyBOMDoc.text, metadata: emptyBOMDoc.metadata), emptyBOM)

        let doubleBOM = Data([0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF]) + Data("x".utf8)
        let doubleBOMDoc = FileCodec.decode(doubleBOM)
        XCTAssertEqual(doubleBOMDoc.text, "\u{FEFF}x")
        XCTAssertTrue(doubleBOMDoc.metadata.hasUTF8BOM)
        XCTAssertEqual(try FileCodec.encode(doubleBOMDoc.text, metadata: doubleBOMDoc.metadata), doubleBOM)

        let midFEFF = Data("a\u{FEFF}b\n".utf8)
        let midFEFFDoc = FileCodec.decode(midFEFF)
        XCTAssertEqual(midFEFFDoc.text, "a\u{FEFF}b\n")
        XCTAssertFalse(midFEFFDoc.metadata.hasUTF8BOM)
        XCTAssertEqual(try FileCodec.encode(midFEFFDoc.text, metadata: midFEFFDoc.metadata), midFEFF)
    }

    func testFileCodecUTF16LEAndBE() throws {
        let sample = "# Heading\r\nFamily 👩‍👩‍👧‍👦 🚀\r\n日本語\r\n"
        var leBytes = Data([0xFF, 0xFE])
        var beBytes = Data([0xFE, 0xFF])
        for unit in sample.utf16 {
            leBytes.append(UInt8(unit & 0xFF))
            leBytes.append(UInt8(unit >> 8))
            beBytes.append(UInt8(unit >> 8))
            beBytes.append(UInt8(unit & 0xFF))
        }

        let leDoc = FileCodec.decode(leBytes)
        XCTAssertEqual(leDoc.metadata.encoding, .utf16LittleEndian)
        XCTAssertFalse(leDoc.metadata.hasUTF8BOM)
        XCTAssertEqual(leDoc.metadata.lineEndingProfile, .crlf)
        XCTAssertTrue(leDoc.metadata.hasTrailingNewline)
        XCTAssertEqual(leDoc.text, "# Heading\nFamily 👩‍👩‍👧‍👦 🚀\n日本語\n")
        XCTAssertEqual(try FileCodec.encode(leDoc.text, metadata: leDoc.metadata), leBytes)

        let beDoc = FileCodec.decode(beBytes)
        XCTAssertEqual(beDoc.metadata.encoding, .utf16BigEndian)
        XCTAssertFalse(beDoc.metadata.hasUTF8BOM)
        XCTAssertEqual(beDoc.metadata.lineEndingProfile, .crlf)
        XCTAssertTrue(beDoc.metadata.hasTrailingNewline)
        XCTAssertEqual(beDoc.text, "# Heading\nFamily 👩‍👩‍👧‍👦 🚀\n日本語\n")
        XCTAssertEqual(try FileCodec.encode(beDoc.text, metadata: beDoc.metadata), beBytes)

        let emptyLE = Data([0xFF, 0xFE])
        let emptyLEDoc = FileCodec.decode(emptyLE)
        XCTAssertEqual(emptyLEDoc.metadata.encoding, .utf16LittleEndian)
        XCTAssertEqual(emptyLEDoc.text, "")
        XCTAssertFalse(emptyLEDoc.metadata.hasTrailingNewline)
        XCTAssertEqual(try FileCodec.encode(emptyLEDoc.text, metadata: emptyLEDoc.metadata), emptyLE)

        let emptyBE = Data([0xFE, 0xFF])
        let emptyBEDoc = FileCodec.decode(emptyBE)
        XCTAssertEqual(emptyBEDoc.metadata.encoding, .utf16BigEndian)
        XCTAssertEqual(emptyBEDoc.text, "")
        XCTAssertEqual(try FileCodec.encode(emptyBEDoc.text, metadata: emptyBEDoc.metadata), emptyBE)
    }

    func testFileCodecWindows1252FallbackAndStrictRejection() throws {
        let hostileInputs: [Data] = [
            Data([0x63, 0x61, 0x66, 0xE9, 0x0A]),
            Data([0xEF, 0xBB, 0xBF, 0xFF, 0xFE]),
            Data([0xFF, 0xFE, 0x41]),
            Data([0xFE, 0xFF, 0x41]),
            Data([0xFF, 0xFE, 0x00, 0xD8]),
            Data([0xFF, 0xFE, 0x00, 0xD8, 0x41, 0x00]),
            Data([0xFF, 0xFE, 0x00, 0xDC]),
            Data([0xFE, 0xFF, 0xD8, 0x00]),
            Data([0xFE, 0xFF, 0xDC, 0x00]),
            Data([0xC0, 0xAF]),
            Data([0xE0, 0x80, 0xAF]),
            Data([0xED, 0xA0, 0x80]),
            Data([0xF0, 0x80, 0x80, 0xAF]),
            Data([0xF4, 0x90, 0x80, 0x80]),
            Data((0...255).map(UInt8.init))
        ]

        for raw in hostileInputs {
            let decoded = FileCodec.decode(raw)
            XCTAssertEqual(decoded.metadata.encoding, .windows1252)
            XCTAssertFalse(decoded.metadata.hasUTF8BOM)
            let roundTripped = try FileCodec.encode(decoded.text, metadata: decoded.metadata)
            XCTAssertEqual(roundTripped, raw)
        }

        let windowsMeta = DocumentMetadata(
            encoding: .windows1252,
            hasUTF8BOM: false,
            lineEndingProfile: .lf,
            hasTrailingNewline: false
        )
        XCTAssertThrowsError(try FileCodec.encode("ok 🚀", metadata: windowsMeta)) { error in
            XCTAssertEqual(
                error as? FileCodecError,
                .unrepresentableScalar(0x1F680, encoding: .windows1252)
            )
        }
        XCTAssertThrowsError(try FileCodec.encode("cafe\u{0301}", metadata: windowsMeta)) { error in
            XCTAssertEqual(
                error as? FileCodecError,
                .unrepresentableScalar(0x0301, encoding: .windows1252)
            )
        }
    }

    func testFileCodecLineEndingsUnicodeNormalizationAndSingleCharEdit() throws {
        let cases: [(Data, LineEndingProfile, Bool, String)] = [
            (Data(), .lf, false, ""),
            (Data("\n".utf8), .lf, true, "\n"),
            (Data("\r\n".utf8), .crlf, true, "\n"),
            (Data("\r".utf8), .cr, true, "\n"),
            (Data("a\r\nb\r\n".utf8), .crlf, true, "a\nb\n"),
            (Data("a\rb\r".utf8), .cr, true, "a\nb\n"),
            (Data("a\r\r\nb".utf8), .mixed([.cr, .crlf]), false, "a\n\nb"),
            (Data("a\n\rb".utf8), .mixed([.lf, .cr]), false, "a\n\nb"),
            (Data("one\r\ntwo\nthree\rfour\r\n".utf8), .mixed([.crlf, .lf, .cr, .crlf]), true, "one\ntwo\nthree\nfour\n")
        ]

        for (raw, expectedProfile, expectedTrailing, expectedText) in cases {
            let decoded = FileCodec.decode(raw)
            XCTAssertEqual(decoded.text, expectedText)
            XCTAssertEqual(decoded.metadata.lineEndingProfile, expectedProfile)
            XCTAssertEqual(decoded.metadata.hasTrailingNewline, expectedTrailing)
            XCTAssertEqual(try FileCodec.encode(decoded.text, metadata: decoded.metadata), raw)
        }

        let nfdBytes = Data("cafe\u{0301}\n".utf8)
        let nfcBytes = Data("caf\u{00E9}\n".utf8)
        XCTAssertNotEqual(nfdBytes, nfcBytes)
        let nfdDoc = FileCodec.decode(nfdBytes)
        let nfcDoc = FileCodec.decode(nfcBytes)
        XCTAssertEqual(try FileCodec.encode(nfdDoc.text, metadata: nfdDoc.metadata), nfdBytes)
        XCTAssertEqual(try FileCodec.encode(nfcDoc.text, metadata: nfcDoc.metadata), nfcBytes)

        let mixedOriginal = Data("one\r\ntwo\nthree\rfour\r\n".utf8)
        let mixedDoc = FileCodec.decode(mixedOriginal)
        let editedText = mixedDoc.text.replacingOccurrences(of: "two", with: "tWo")
        let encodedEdited = try FileCodec.encode(editedText, metadata: mixedDoc.metadata)
        XCTAssertEqual(encodedEdited, Data("one\r\ntWo\nthree\rfour\r\n".utf8))

        let lfMeta = DocumentMetadata(encoding: .utf8, hasUTF8BOM: false, lineEndingProfile: .lf)
        XCTAssertEqual(try FileCodec.encode("a\r\nb\rc\n", metadata: lfMeta), Data("a\nb\nc\n".utf8))

        let padded = Data([0x00]) + Data("slice\r\n".utf8)
        let slice = padded.subdata(in: 1..<padded.count)
        let sliceDoc = FileCodec.decode(slice)
        XCTAssertEqual(sliceDoc.text, "slice\n")
        XCTAssertEqual(sliceDoc.metadata.lineEndingProfile, .crlf)
    }

    func testBufferSyncReducerFullStateMatrix() {
        let hashA = FileIdentity.sha256(of: Data("A".utf8))
        let hashB = FileIdentity.sha256(of: Data("B".utf8))
        let hashC = FileIdentity.sha256(of: Data("C".utf8))

        let idA1 = FileIdentity(inode: 100, sha256: hashA)
        let idA2 = FileIdentity(inode: 101, sha256: hashA)
        let idB1 = FileIdentity(inode: 100, sha256: hashB)
        let idB2 = FileIdentity(inode: 200, sha256: hashB)
        let idB3 = FileIdentity(inode: 201, sha256: hashB)
        let idC1 = FileIdentity(inode: 300, sha256: hashC)

        let clean = BufferSyncState.clean(inode: 100, sha256: hashA)
        let dirty = BufferSyncState.dirty(baseInode: 100, baseSHA256: hashA)
        let conflict = BufferSyncState.conflict(baseInode: 100, diskInode: 200, diskSHA256: hashB)

        let pendingClean = BufferSyncReducer.reduce(
            state: clean,
            event: .externalDiskChange(idB2),
            pendingSelfSaves: [idB2]
        )
        XCTAssertEqual(pendingClean.state, clean)
        XCTAssertEqual(pendingClean.effect, .echoIgnored)
        XCTAssertEqual(pendingClean.matchedPendingSelfSave, idB2)

        let pendingDirty = BufferSyncReducer.reduce(
            state: dirty,
            event: .externalDiskChange(idB2),
            pendingSelfSaves: [idB2]
        )
        XCTAssertEqual(pendingDirty.state, dirty)
        XCTAssertEqual(pendingDirty.effect, .echoIgnored)
        XCTAssertEqual(pendingDirty.matchedPendingSelfSave, idB2)

        let cleanSameHashNewInode = BufferSyncReducer.reduce(state: clean, event: .externalDiskChange(idA2))
        XCTAssertEqual(cleanSameHashNewInode.state, .clean(inode: 101, sha256: hashA))
        XCTAssertEqual(cleanSameHashNewInode.effect, .echoIgnored)
        XCTAssertNil(cleanSameHashNewInode.matchedPendingSelfSave)

        let cleanOverwrite = BufferSyncReducer.reduce(state: clean, event: .externalDiskChange(idB1))
        XCTAssertEqual(cleanOverwrite.state, .clean(inode: 100, sha256: hashB))
        XCTAssertEqual(cleanOverwrite.effect, .autoReload(idB1))

        let cleanAtomicReplace = BufferSyncReducer.reduce(state: clean, event: .externalDiskChange(idB2))
        XCTAssertEqual(cleanAtomicReplace.state, .clean(inode: 200, sha256: hashB))
        XCTAssertEqual(cleanAtomicReplace.effect, .autoReload(idB2))

        let dirtyEcho = BufferSyncReducer.reduce(state: dirty, event: .externalDiskChange(idA2))
        XCTAssertEqual(dirtyEcho.state, .dirty(baseInode: 101, baseSHA256: hashA))
        XCTAssertEqual(dirtyEcho.effect, .echoIgnored)

        let dirtyConflict = BufferSyncReducer.reduce(state: dirty, event: .externalDiskChange(idB2))
        XCTAssertEqual(dirtyConflict.state, conflict)
        XCTAssertEqual(dirtyConflict.effect, .conflictDetected(idB2))

        let conflictEcho = BufferSyncReducer.reduce(state: conflict, event: .externalDiskChange(idB3))
        XCTAssertEqual(conflictEcho.state, .conflict(baseInode: 100, diskInode: 201, diskSHA256: hashB))
        XCTAssertEqual(conflictEcho.effect, .echoIgnored)

        let conflictUpdated = BufferSyncReducer.reduce(state: conflict, event: .externalDiskChange(idC1))
        XCTAssertEqual(conflictUpdated.state, .conflict(baseInode: 100, diskInode: 300, diskSHA256: hashC))
        XCTAssertEqual(conflictUpdated.effect, .conflictDetected(idC1))

        XCTAssertEqual(
            BufferSyncReducer.reduce(state: clean, event: .bufferEdited),
            BufferSyncTransition(state: dirty, effect: .none)
        )
        XCTAssertEqual(
            BufferSyncReducer.reduce(state: dirty, event: .bufferEdited),
            BufferSyncTransition(state: dirty, effect: .none)
        )
        XCTAssertEqual(
            BufferSyncReducer.reduce(state: conflict, event: .bufferEdited),
            BufferSyncTransition(state: conflict, effect: .none)
        )

        XCTAssertEqual(
            BufferSyncReducer.reduce(state: dirty, event: .bufferRevertedToBase),
            BufferSyncTransition(state: clean, effect: .none)
        )
        XCTAssertEqual(
            BufferSyncReducer.reduce(state: clean, event: .bufferRevertedToBase),
            BufferSyncTransition(state: clean, effect: .none)
        )
        XCTAssertEqual(
            BufferSyncReducer.reduce(state: conflict, event: .bufferRevertedToBase),
            BufferSyncTransition(state: conflict, effect: .none)
        )

        for state in [clean, dirty, conflict] {
            let saved = BufferSyncReducer.reduce(state: state, event: .didSave(idC1))
            XCTAssertEqual(saved.state, .clean(inode: 300, sha256: hashC))
            XCTAssertEqual(saved.effect, .none)
        }

        let reloaded = BufferSyncReducer.reduce(state: conflict, event: .reloadFromDisk)
        XCTAssertEqual(reloaded.state, .clean(inode: 200, sha256: hashB))
        XCTAssertEqual(reloaded.effect, .reloadFromDisk(idB2))
        XCTAssertEqual(
            BufferSyncReducer.reduce(state: clean, event: .reloadFromDisk),
            BufferSyncTransition(state: clean, effect: .none)
        )
        XCTAssertEqual(
            BufferSyncReducer.reduce(state: dirty, event: .reloadFromDisk),
            BufferSyncTransition(state: dirty, effect: .none)
        )

        let kept = BufferSyncReducer.reduce(state: conflict, event: .keepMyEdits)
        XCTAssertEqual(kept.state, .dirty(baseInode: 200, baseSHA256: hashB))
        XCTAssertEqual(kept.effect, .conflictDismissed)

        let echoAfterKeep = BufferSyncReducer.reduce(state: kept.state, event: .externalDiskChange(idB3))
        XCTAssertEqual(echoAfterKeep.state, .dirty(baseInode: 201, baseSHA256: hashB))
        XCTAssertEqual(echoAfterKeep.effect, .echoIgnored)

        let newConflictAfterKeep = BufferSyncReducer.reduce(state: echoAfterKeep.state, event: .externalDiskChange(idC1))
        XCTAssertEqual(newConflictAfterKeep.state, .conflict(baseInode: 201, diskInode: 300, diskSHA256: hashC))
        XCTAssertEqual(newConflictAfterKeep.effect, .conflictDetected(idC1))

        XCTAssertEqual(
            BufferSyncReducer.reduce(state: clean, event: .keepMyEdits),
            BufferSyncTransition(state: clean, effect: .none)
        )
        XCTAssertEqual(
            BufferSyncReducer.reduce(state: dirty, event: .keepMyEdits),
            BufferSyncTransition(state: dirty, effect: .none)
        )
        XCTAssertEqual(
            BufferSyncReducer.reduce(state: clean, event: .externalDiskChange(idA1)).effect,
            .echoIgnored
        )
    }

    func testBufferDiffBasicCasesAndFormatting() {
        XCTAssertTrue(BufferDiff.diff(diskText: "", memoryText: "").isEmpty)
        XCTAssertEqual(BufferDiff.diff(diskText: "", memoryText: "").formattedUnifiedDiff(), "")
        XCTAssertTrue(BufferDiff.diff(diskText: "same\n", memoryText: "same\n").isEmpty)

        let pureInsert = BufferDiff.diff(diskText: "", memoryText: "a\nb\n")
        XCTAssertEqual(pureInsert.hunks.count, 1)
        XCTAssertEqual(pureInsert.hunks[0].header, "@@ -0,0 +1,2 @@")
        XCTAssertEqual(applyHunks(pureInsert.hunks, to: ""), "a\nb\n")

        let pureDelete = BufferDiff.diff(diskText: "a\nb\n", memoryText: "")
        XCTAssertEqual(pureDelete.hunks.count, 1)
        XCTAssertEqual(pureDelete.hunks[0].header, "@@ -1,2 +0,0 @@")
        XCTAssertEqual(applyHunks(pureDelete.hunks, to: "a\nb\n"), "")

        let trailingRemoved = BufferDiff.diff(diskText: "a\n", memoryText: "a")
        XCTAssertFalse(trailingRemoved.isEmpty)
        XCTAssertEqual(applyHunks(trailingRemoved.hunks, to: "a\n"), "a")
        XCTAssertEqual(
            trailingRemoved.formattedUnifiedDiff(diskLabel: "on-disk", memoryLabel: "unsaved"),
            """
            --- on-disk
            +++ unsaved
            @@ -1,1 +1,1 @@
            -a
            +a
            \\ No newline at end of file

            """
        )

        let trailingAdded = BufferDiff.diff(diskText: "a", memoryText: "a\n")
        XCTAssertFalse(trailingAdded.isEmpty)
        XCTAssertEqual(applyHunks(trailingAdded.hunks, to: "a"), "a\n")

        let baseSeparated = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"
        var separatedLines = (1...20).map { "line \($0)" }
        separatedLines[1] = "LINE 2"
        separatedLines[9] = "LINE 10"
        let separatedMem = separatedLines.joined(separator: "\n") + "\n"
        let twoHunks = BufferDiff.diff(diskText: baseSeparated, memoryText: separatedMem, contextLines: 3)
        XCTAssertEqual(twoHunks.hunks.count, 2)
        XCTAssertEqual(applyHunks(twoHunks.hunks, to: baseSeparated), separatedMem)

        var touchingLines = (1...20).map { "line \($0)" }
        touchingLines[1] = "LINE 2"
        touchingLines[8] = "LINE 9"
        let touchingMem = touchingLines.joined(separator: "\n") + "\n"
        let mergedHunk = BufferDiff.diff(diskText: baseSeparated, memoryText: touchingMem, contextLines: 3)
        XCTAssertEqual(mergedHunk.hunks.count, 1)
        XCTAssertEqual(applyHunks(mergedHunk.hunks, to: baseSeparated), touchingMem)

        let zeroContext = BufferDiff.diff(diskText: baseSeparated, memoryText: touchingMem, contextLines: 0)
        XCTAssertEqual(zeroContext.hunks.count, 2)
        XCTAssertEqual(applyHunks(zeroContext.hunks, to: baseSeparated), touchingMem)

        let negativeContext = BufferDiff.diff(diskText: baseSeparated, memoryText: touchingMem, contextLines: -5)
        XCTAssertEqual(negativeContext, zeroContext)
    }

    func testBufferDiffLarge50kEditFallbackAndReconstructionProperty() {
        var lines50k: [String] = []
        lines50k.reserveCapacity(50_000)
        for i in 1...50_000 {
            lines50k.append("Line number \(i) with markdown **bold** and `code`")
        }
        let disk50k = lines50k.joined(separator: "\n") + "\n"
        lines50k[24_999] = "Line number 25000 EDITED"
        let mem50k = lines50k.joined(separator: "\n") + "\n"

        let result50k = BufferDiff.diff(diskText: disk50k, memoryText: mem50k, contextLines: 3)
        XCTAssertEqual(result50k.hunks.count, 1)
        XCTAssertEqual(result50k.hunks[0].header, "@@ -24997,7 +24997,7 @@")
        XCTAssertEqual(applyHunks(result50k.hunks, to: disk50k), mem50k)

        let fallbackDisk = (0..<2_500).map { "disk-\($0)" }.joined(separator: "\n") + "\n"
        let fallbackMem = (0..<2_500).map { "mem-\($0)" }.joined(separator: "\n") + "\n"
        let fallbackDiff = BufferDiff.diff(diskText: fallbackDisk, memoryText: fallbackMem, contextLines: 2)
        XCTAssertFalse(fallbackDiff.isEmpty)
        XCTAssertEqual(applyHunks(fallbackDiff.hunks, to: fallbackDisk), fallbackMem)

        let vocabulary = ["alpha", "beta", "gamma", "delta", "", "emoji 👩‍👩‍👧‍👦", "café"]
        var rng = SplitMix64(seed: 0xC0DEC0DE_12345678)

        for _ in 0..<80 {
            let diskLen = Int(rng.next() % 18)
            let memLen = Int(rng.next() % 18)
            let diskArr = (0..<diskLen).map { _ in vocabulary[Int(rng.next() % UInt64(vocabulary.count))] }
            let memArr = (0..<memLen).map { _ in vocabulary[Int(rng.next() % UInt64(vocabulary.count))] }
            let diskTrailing = (rng.next() & 1) == 1
            let memTrailing = (rng.next() & 1) == 1

            let disk = diskArr.isEmpty ? "" : diskArr.joined(separator: "\n") + (diskTrailing ? "\n" : "")
            let mem = memArr.isEmpty ? "" : memArr.joined(separator: "\n") + (memTrailing ? "\n" : "")

            for context in [0, 1, 3] {
                let diffResult = BufferDiff.diff(diskText: disk, memoryText: mem, contextLines: context)
                XCTAssertEqual(diffResult.isEmpty, disk == mem)
                XCTAssertEqual(applyHunks(diffResult.hunks, to: disk), mem)
            }
        }
    }

    /// What stands at the place of `marked` in `new`. The bar marks the place in both.
    private func follow(_ marked: String, to new: String, line: UInt = #line) throws -> String {
        let offset = (marked as NSString).range(of: "|").location
        let old = marked.replacingOccurrences(of: "|", with: "")
        let place = try XCTUnwrap(BufferDiff.lineMap(from: old, to: new).place(of: offset), line: line)
        return (new as NSString).replacingCharacters(in: NSRange(location: place.new, length: 0), with: "|")
    }

    func testAPlaceStaysWithItsLine() throws {
        XCTAssertEqual(try follow("a\nb|b\nc\n", to: "a\nbb\nc\n"), "a\nb|b\nc\n")
        XCTAssertEqual(try follow("a\nb|b\nc\n", to: "new\n\na\nbb\nc\n"), "new\n\na\nb|b\nc\n", "lines added above")
        XCTAssertEqual(try follow("a\n|bb\nc\n", to: "a\nnew\nbb\nc\n"), "a\nnew\n|bb\nc\n", "added right above")
        XCTAssertEqual(try follow("a\nx\nb|b\nc\n", to: "bb\nd\n"), "b|b\nd\n", "removed above, changed below")
        XCTAssertEqual(try follow("é😀\nb|b\n", to: "😀😀é\né😀\nbb\n"), "😀😀é\né😀\nb|b\n", "counts UTF-16 units")
        XCTAssertEqual(try follow("a\nb\n|", to: "a\nb\nc\n"), "a\nb\n|c\n", "the end of a text that grew")
        XCTAssertEqual(try follow("a\nb|", to: "a\nb\nc"), "a\nb|\nc")
    }

    func testAPlaceStaysInALineThatWasEdited() throws {
        XCTAssertEqual(try follow("a\nThe quick| fox\nc\n", to: "a\nThe quick red fox\nc\n"), "a\nThe quick| red fox\nc\n")
        XCTAssertEqual(try follow("a\nThe quick f|ox\nc\n", to: "a\nThe slow old f|ox\nc\n".replacingOccurrences(of: "|", with: "")), "a\nThe slow old f|ox\nc\n")
        XCTAssertEqual(try follow("- [ ] sh|ip it\n", to: "# Plan\n- [x] ship it\n"), "# Plan\n- [x] sh|ip it\n")
    }

    func testAPlaceOnALineThatIsGone() throws {
        XCTAssertEqual(try follow("a\ngo|ne\nc\n", to: "a\nc\n"), "a\n|c\n", "the next line that is left")
        XCTAssertEqual(try follow("a\ngo|ne\nalso gone\nc\n", to: "a\nother words\nc\n"), "a\nother words\n|c\n")
        XCTAssertEqual(try follow("a\nb\ngo|ne\n", to: "a\nb\n"), "a\nb|\n", "the last line before it")
        XCTAssertNil(BufferDiff.lineMap(from: "a\n", to: "zzz\n").place(of: 0))
        XCTAssertNil(BufferDiff.lineMap(from: "a\n", to: "").place(of: 0))
        XCTAssertNil(BufferDiff.lineMap(from: "", to: "a\n").place(of: 0))
    }

    func testAPlaceInTextsTooDifferentToCompare() throws {
        let lines = (0..<9_000).map { "old \($0 * 7_919 % 9_000)" }
        let others = (0..<9_000).map { "new \($0 * 7_919 % 9_000)" }
        let old = (lines[..<6_000] + ["```", "The mark", "```"] + lines[6_000...]).joined(separator: "\n")
        let new = (["```", "x", "```"] + others[..<7_000] + ["The mark"] + others[7_000...]).joined(separator: "\n")
        let map = BufferDiff.lineMap(from: old, to: new)
        XCTAssertFalse(map.isComplete)
        let mark = (old: (old as NSString).range(of: "The mark").location, new: (new as NSString).range(of: "The mark").location)
        for (offset, shift) in [(mark.old + 3, 3), (mark.old - 4, 0), (mark.old + 9, 0)] {
            let place = try XCTUnwrap(map.place(of: offset))
            XCTAssertEqual(place.old, mark.old + shift)
            XCTAssertEqual(place.new, mark.new + shift)
        }

        let unrelated = BufferDiff.lineMap(from: lines.joined(separator: "\n"), to: others[..<4_500].joined(separator: "\n"))
        XCTAssertFalse(unrelated.isComplete)
        XCTAssertNil(unrelated.place(of: 0))
        let third = (lines[..<3_000].joined(separator: "\n") as NSString).length + 1
        XCTAssertEqual(unrelated.placeByShare(of: third), (others[..<1_500].joined(separator: "\n") as NSString).length + 1)
    }

    /// Mixed line endings will go by these ranges too.
    func testLinesOutsideTheChangesAreTheSame() {
        let vocabulary = ["alpha", "beta", "", "emoji 👩‍👩‍👧‍👦", "café"]
        var rng = SplitMix64(seed: 0x9)
        for _ in 0..<200 {
            let texts = (0..<2).map { _ in
                (0..<Int(rng.next() % 14)).map { _ in vocabulary[Int(rng.next() % 5)] }.joined(separator: "\n")
            }
            let map = BufferDiff.lineMap(from: texts[0], to: texts[1])
            var (old, new) = (0, 0)
            for change in map.changes + [LineMap.Change(old: map.old.lines.count..<map.old.lines.count, new: map.new.lines.count..<map.new.lines.count)] {
                XCTAssertEqual(map.old.lines[old..<change.old.lowerBound], map.new.lines[new..<change.new.lowerBound], "\(texts)")
                (old, new) = (change.old.upperBound, change.new.upperBound)
            }
            for offset in 0...texts[0].utf16.count {
                if let place = map.place(of: offset) {
                    XCTAssertLessThanOrEqual(place.new, texts[1].utf16.count, "\(texts), \(offset)")
                }
            }
        }
    }

    func testAtomicFileWriterReplacesOnlyWhatItMay() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-replace-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("file.md")
        let path = file.path(percentEncoded: false)
        func contents() throws -> String { try String(contentsOf: file, encoding: .utf8) }

        let nothingThere = ReplaceableFile(path: path)
        XCTAssertThrowsError(
            try AtomicFileWriter.write(Data("mine".utf8), to: file, replacing: nothingThere) { _ in
                try! Data("theirs".utf8).write(to: file)
            }
        ) { XCTAssertEqual($0 as? AtomicFileWriterError, .targetChanged(path: path)) }
        XCTAssertEqual(try contents(), "theirs", "it appeared just before the rename")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["file.md"])

        let theirs = ReplaceableFile(path: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        _ = try AtomicFileWriter.write(Data("mine".utf8), to: file, replacing: theirs)
        XCTAssertEqual(try contents(), "mine", "other permissions are no other version")
        XCTAssertThrowsError(try AtomicFileWriter.write(Data("again".utf8), to: file, replacing: theirs))

        let mine = ReplaceableFile(path: path)
        var info = stat()
        XCTAssertEqual(stat(path, &info), 0)
        let other = folder.appendingPathComponent("other.md")
        try Data("your".utf8).write(to: other)
        let times = [info.st_atimespec, info.st_mtimespec]
        XCTAssertEqual(utimensat(AT_FDCWD, other.path(percentEncoded: false), times, 0), 0)
        XCTAssertEqual(rename(other.path(percentEncoded: false), path), 0)
        XCTAssertThrowsError(try AtomicFileWriter.write(Data("again".utf8), to: file, replacing: mine))
        XCTAssertEqual(try contents(), "your", "another file with the same size and date")

        var known = ReplaceableFile()
        XCTAssertThrowsError(try AtomicFileWriter.write(Data("again".utf8), to: file, replacing: known))
        known.addKnownVersion(sha256: FileIdentity.sha256(of: Data("your".utf8)))
        _ = try AtomicFileWriter.write(Data("again".utf8), to: file, replacing: known)
        XCTAssertEqual(try contents(), "again")

        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try AtomicFileWriter.write(Data("mine".utf8), to: file, replacing: known)) {
            XCTAssertEqual($0 as? AtomicFileWriterError, .targetMissing(path: path))
        }
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: folder.appendingPathComponent("gone.md"))
        _ = try AtomicFileWriter.write(Data("mine".utf8), to: file, replacing: ReplaceableFile(path: path))
        XCTAssertEqual(try contents(), "mine", "a link to nothing is no file to protect")
    }

    func testAnyOtherSizeOrDateIsAnotherVersion() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-stamp-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("file.md")
        let path = file.path(percentEncoded: false)

        func write(_ text: String, modified: timespec) throws -> ino_t {
            try Data(text.utf8).write(to: file)
            XCTAssertEqual(utimensat(AT_FDCWD, path, [modified, modified], 0), 0)
            var info = stat()
            XCTAssertEqual(stat(path, &info), 0)
            return info.st_ino
        }
        let date = timespec(tv_sec: 1_700_000_000, tv_nsec: 500)
        for (theirs, modified) in [
            ("longer", date),
            ("your", timespec(tv_sec: date.tv_sec + 1, tv_nsec: date.tv_nsec)),
            ("your", timespec(tv_sec: date.tv_sec, tv_nsec: date.tv_nsec + 1))
        ] {
            let inode = try write("mine", modified: date)
            let mine = ReplaceableFile(path: path)
            XCTAssertEqual(try write(theirs, modified: modified), inode)
            XCTAssertThrowsError(try AtomicFileWriter.write(Data("again".utf8), to: file, replacing: mine)) {
                XCTAssertEqual($0 as? AtomicFileWriterError, .targetChanged(path: path))
            }
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), theirs)
        }
    }

    func testAPathThatCouldNotBeReadIsNotFree() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-locked-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folderPath = folder.path(percentEncoded: false)
        defer {
            _ = chmod(folderPath, 0o755)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = folder.appendingPathComponent("file.md")
        let path = file.path(percentEncoded: false)

        XCTAssertEqual(chmod(folderPath, 0), 0)
        let unknown = ReplaceableFile(path: path)
        XCTAssertEqual(chmod(folderPath, 0o755), 0)
        XCTAssertThrowsError(try AtomicFileWriter.write(Data("mine".utf8), to: file, replacing: unknown)) {
            XCTAssertEqual($0 as? AtomicFileWriterError, .targetMissing(path: path))
        }

        // Reads as an empty file, but is none.
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: "/dev/null")
        var known = ReplaceableFile()
        known.addKnownVersion(sha256: FileIdentity.sha256(of: Data()))
        XCTAssertThrowsError(try AtomicFileWriter.write(Data("mine".utf8), to: file, replacing: known)) {
            XCTAssertEqual($0 as? AtomicFileWriterError, .targetChanged(path: path))
        }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path), "/dev/null")
    }

    func testFollowingLinksFindsTheFileAndChangesNothing() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-link-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("a/b"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = String(cString: realpath(base.path(percentEncoded: false), nil))
        let links = [
            "one": "real.md", "two": "one", "gone": "missing.md", "folder": "a/b", "a/b/up": "../real.md",
            "noFolder": "x/y.md", "self": "self", "left": "right", "right": "left", "viaSelf": "self/x.md"
        ]
        for (name, target) in links {
            try FileManager.default.createSymbolicLink(atPath: "\(root)/\(name)", withDestinationPath: target)
        }
        for index in 1...33 {
            let target = index == 1 ? "real.md" : "chain\(index - 1)"
            try FileManager.default.createSymbolicLink(atPath: "\(root)/chain\(index)", withDestinationPath: target)
        }
        try Data("real".utf8).write(to: URL(fileURLWithPath: "\(root)/real.md"))

        func end(of name: String) throws -> String {
            try AtomicFileWriter.followingLinks(base.appendingPathComponent(name)).path(percentEncoded: false)
        }
        for name in ["real.md", "one", "two", "chain32"] {
            XCTAssertEqual(try end(of: name), "\(root)/real.md", name)
        }
        XCTAssertEqual(try end(of: "gone"), "\(root)/missing.md")
        XCTAssertEqual(try end(of: "new.md"), "\(root)/new.md")
        XCTAssertEqual(try end(of: "folder/up"), "\(root)/a/real.md", "“..” starts at the real folder")
        for name in ["self", "left", "viaSelf", "chain33"] {
            XCTAssertThrowsError(try end(of: name)) { error in
                guard case AtomicFileWriterError.linksInACircle = error else {
                    return XCTFail("\(name): \(error)")
                }
            }
        }
        for name in ["noFolder", "x/y.md"] {
            XCTAssertThrowsError(try end(of: name)) { error in
                guard case AtomicFileWriterError.folderMissing = error else {
                    return XCTFail("\(name): \(error)")
                }
            }
        }
        for (name, target) in links {
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: "\(root)/\(name)"), target)
        }
    }

    /// What a crash right before the rename leaves behind.
    func testUntilTheRenameTheOldFileIsWhole() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-crash-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("far"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appendingPathComponent("link.md")
        let real = folder.appendingPathComponent("far/real.md")
        try Data("old".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "far/real.md")

        var isChecked = false
        _ = try AtomicFileWriter.write(Data("new".utf8), to: AtomicFileWriter.followingLinks(link)) { _ in
            isChecked = true
            XCTAssertEqual(try? String(contentsOf: real, encoding: .utf8), "old")
            XCTAssertEqual(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path), "far/real.md")
        }
        XCTAssertTrue(isChecked)
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "new")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("far").path), ["real.md"])
    }

    func testAtomicFileWriterLifecyclePermissionsXattrsAndCleanup() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("galley-atomic-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let newFileURL = tempDir.appendingPathComponent("new.md")
        let initialData = Data("# New\n".utf8)
        let created = try AtomicFileWriter.write(initialData, to: newFileURL)
        XCTAssertEqual(created.bytesWritten, initialData.count)
        XCTAssertEqual(created.posixPermissions, 0o644)
        XCTAssertEqual(created.identity.sha256, FileIdentity.sha256(of: initialData))
        XCTAssertEqual(try Data(contentsOf: newFileURL), initialData)

        var st = stat()
        XCTAssertEqual(Darwin.lstat(newFileURL.path(percentEncoded: false), &st), 0)
        XCTAssertEqual(UInt64(st.st_ino), created.identity.inode)
        XCTAssertEqual(UInt16(st.st_mode & 0o7777), 0o644)

        XCTAssertEqual(Darwin.chmod(newFileURL.path(percentEncoded: false), mode_t(0o640)), 0)
        let xattrValue = Data("custom-attr-value".utf8)
        let setCustomStatus = xattrValue.withUnsafeBytes { buf in
            Darwin.setxattr(newFileURL.path(percentEncoded: false), "com.galley.test", buf.baseAddress, buf.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(setCustomStatus, 0)

        var emptyByte: UInt8 = 0
        let setEmptyStatus = Darwin.setxattr(newFileURL.path(percentEncoded: false), "com.galley.empty", &emptyByte, 0, 0, XATTR_NOFOLLOW)
        XCTAssertEqual(setEmptyStatus, 0)

        let updatedData = Data("# Updated\nWith more bytes\n".utf8)
        var hookIdentity: FileIdentity?
        var targetInodeDuringHook: UInt64 = 0

        let overwritten = try AtomicFileWriter.write(updatedData, to: newFileURL) { pending in
            hookIdentity = pending
            var preStat = stat()
            if Darwin.lstat(newFileURL.path(percentEncoded: false), &preStat) == 0 {
                targetInodeDuringHook = UInt64(preStat.st_ino)
            }
        }

        XCTAssertEqual(hookIdentity, overwritten.identity)
        XCTAssertEqual(targetInodeDuringHook, created.identity.inode)
        XCTAssertNotEqual(overwritten.identity.inode, created.identity.inode)
        XCTAssertEqual(overwritten.posixPermissions, 0o640)
        XCTAssertEqual(try Data(contentsOf: newFileURL), updatedData)

        var postStat = stat()
        XCTAssertEqual(Darwin.lstat(newFileURL.path(percentEncoded: false), &postStat), 0)
        XCTAssertEqual(UInt64(postStat.st_ino), overwritten.identity.inode)
        XCTAssertEqual(UInt16(postStat.st_mode & 0o7777), 0o640)

        let readSize = Darwin.getxattr(newFileURL.path(percentEncoded: false), "com.galley.test", nil, 0, 0, XATTR_NOFOLLOW)
        XCTAssertEqual(readSize, xattrValue.count)
        var readBuf = [UInt8](repeating: 0, count: readSize)
        XCTAssertEqual(
            readBuf.withUnsafeMutableBytes { buf in
                Darwin.getxattr(newFileURL.path(percentEncoded: false), "com.galley.test", buf.baseAddress, readSize, 0, XATTR_NOFOLLOW)
            },
            readSize
        )
        XCTAssertEqual(Data(readBuf), xattrValue)

        let emptySize = Darwin.getxattr(newFileURL.path(percentEncoded: false), "com.galley.empty", nil, 0, 0, XATTR_NOFOLLOW)
        XCTAssertEqual(emptySize, 0)

        let privateFileURL = tempDir.appendingPathComponent("private.md")
        for text in ["new", "again"] {
            let result = try AtomicFileWriter.write(Data(text.utf8), to: privateFileURL, permissionsOfNewFile: 0o600)
            XCTAssertEqual(result.posixPermissions, text == "new" ? 0o600 : 0o640, "an existing file keeps its own")
            XCTAssertEqual(Darwin.lstat(privateFileURL.path(percentEncoded: false), &postStat), 0)
            XCTAssertEqual(UInt16(postStat.st_mode & 0o7777), result.posixPermissions)
            XCTAssertEqual(Darwin.chmod(privateFileURL.path(percentEncoded: false), mode_t(0o640)), 0)
        }

        let blockingDir = tempDir.appendingPathComponent("existing-subdir")
        try FileManager.default.createDirectory(at: blockingDir, withIntermediateDirectories: true)
        let dirAsFileURL = URL(fileURLWithPath: blockingDir.path(percentEncoded: false), isDirectory: false)
        var dirHookCalled = false
        XCTAssertThrowsError(
            try AtomicFileWriter.write(Data("fail".utf8), to: dirAsFileURL) { _ in
                dirHookCalled = true
            }
        ) { error in
            guard case AtomicFileWriterError.posixError(operation: "lstat", code: EISDIR, path: _) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
        XCTAssertFalse(dirHookCalled)

        let missingParent = tempDir.appendingPathComponent("no-such-dir/file.md")
        XCTAssertThrowsError(try AtomicFileWriter.write(Data("fail".utf8), to: missingParent)) { error in
            guard case AtomicFileWriterError.posixError(operation: "open", code: ENOENT, path: _) = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }

        let nonFileURL = try XCTUnwrap(URL(string: "https://example.com/file.md"))
        XCTAssertThrowsError(try AtomicFileWriter.write(Data(), to: nonFileURL)) { error in
            XCTAssertEqual(error as? AtomicFileWriterError, .invalidDestinationURL(nonFileURL))
        }

        XCTAssertThrowsError(try AtomicFileWriter.write(Data(), to: tempDir)) { error in
            XCTAssertEqual(error as? AtomicFileWriterError, .invalidDestinationURL(tempDir))
        }

        let entries = try FileManager.default.contentsOfDirectory(atPath: tempDir.path(percentEncoded: false))
        let leftovers = entries.filter { $0.hasPrefix(".galley-tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "Unexpected temp files left behind: \(leftovers)")
    }

    private func applyHunks(_ hunks: [DiffHunk], to diskText: String) -> String {
        struct LineEntry: Equatable {
            let text: String
            let hasTrailingNewline: Bool
        }

        func split(_ input: String) -> [LineEntry] {
            guard !input.isEmpty else { return [] }
            var entries: [LineEntry] = []
            let utf8 = input.utf8
            var start = utf8.startIndex
            var idx = start
            let end = utf8.endIndex
            while idx < end {
                if utf8[idx] == 0x0A {
                    entries.append(LineEntry(text: String(input[start..<idx]), hasTrailingNewline: true))
                    idx = utf8.index(after: idx)
                    start = idx
                } else {
                    idx = utf8.index(after: idx)
                }
            }
            if start < end {
                entries.append(LineEntry(text: String(input[start..<end]), hasTrailingNewline: false))
            }
            return entries
        }

        let diskLines = split(diskText)
        var output: [LineEntry] = []
        var diskCursor = 0

        for hunk in hunks {
            let targetIndex = hunk.diskLineCount == 0 ? hunk.diskStartLine : hunk.diskStartLine - 1
            XCTAssertGreaterThanOrEqual(targetIndex, diskCursor)
            XCTAssertLessThanOrEqual(targetIndex + hunk.diskLineCount, diskLines.count)

            output.append(contentsOf: diskLines[diskCursor..<targetIndex])

            var verifyIndex = targetIndex
            for line in hunk.lines {
                switch line.kind {
                case .context:
                    XCTAssertEqual(
                        diskLines[verifyIndex],
                        LineEntry(text: line.text, hasTrailingNewline: line.hasTrailingNewline)
                    )
                    verifyIndex += 1
                    output.append(LineEntry(text: line.text, hasTrailingNewline: line.hasTrailingNewline))
                case .removed:
                    XCTAssertEqual(
                        diskLines[verifyIndex],
                        LineEntry(text: line.text, hasTrailingNewline: line.hasTrailingNewline)
                    )
                    verifyIndex += 1
                case .added:
                    output.append(LineEntry(text: line.text, hasTrailingNewline: line.hasTrailingNewline))
                }
            }
            XCTAssertEqual(verifyIndex, targetIndex + hunk.diskLineCount)
            diskCursor = targetIndex + hunk.diskLineCount
        }

        output.append(contentsOf: diskLines[diskCursor..<diskLines.count])

        var reconstructed = ""
        for entry in output {
            reconstructed.append(entry.text)
            if entry.hasTrailingNewline {
                reconstructed.append("\n")
            }
        }
        return reconstructed
    }

    private struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
