import AppKit
import Foundation
import GalleyCore
import QuartzCore
import XCTest
@testable import GalleyApp

@MainActor
final class OraclesTests: XCTestCase {
    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func firstEditableASCIIUTF16Offset(in text: String) throws -> (offset: Int, replacement: String) {
        var utf16Offset = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value >= 0x41 && value <= 0x59 {
                let nextScalar = try XCTUnwrap(UnicodeScalar(value + 1))
                return (utf16Offset, String(nextScalar))
            }
            if value >= 0x61 && value <= 0x79 {
                let nextScalar = try XCTUnwrap(UnicodeScalar(value + 1))
                return (utf16Offset, String(nextScalar))
            }
            utf16Offset += scalar.utf16.count
        }
        throw NSError(domain: "OraclesTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "No editable ASCII letter found"])
    }

    private func assertRichAttributedString(
        _ attributed: NSAttributedString,
        expectedLinkURL: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let fullText = attributed.string as NSString
        let boldRange = fullText.range(of: "bold text")
        let italicRange = fullText.range(of: "italic text")
        let linkRange = fullText.range(of: "Galley")

        XCTAssertNotEqual(boldRange.location, NSNotFound, "Missing bold prose", file: file, line: line)
        XCTAssertNotEqual(italicRange.location, NSNotFound, "Missing italic prose", file: file, line: line)
        XCTAssertNotEqual(linkRange.location, NSNotFound, "Missing link prose", file: file, line: line)

        let boldFont = attributed.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont
        let italicFont = attributed.attribute(.font, at: italicRange.location, effectiveRange: nil) as? NSFont

        XCTAssertTrue(
            boldFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } ?? false,
            "Missing bold trait",
            file: file,
            line: line
        )
        XCTAssertTrue(
            italicFont.map { NSFontManager.shared.traits(of: $0).contains(.italicFontMask) } ?? false,
            "Missing italic trait",
            file: file,
            line: line
        )

        let rawLink = attributed.attribute(.link, at: linkRange.location, effectiveRange: nil)
        let resolvedLink: String?
        if let url = rawLink as? URL {
            resolvedLink = url.absoluteString
        } else if let str = rawLink as? String {
            resolvedLink = str
        } else {
            resolvedLink = nil
        }
        XCTAssertEqual(resolvedLink, expectedLinkURL, file: file, line: line)
    }

    private func makeWorkspaceDocument(workspaceIndex: Int, lineCount: Int = 360) -> String {
        var lines: [String] = []
        lines.reserveCapacity(lineCount)
        lines.append("# Workspace \(workspaceIndex) Overview")
        lines.append("")
        for line in 3...lineCount {
            if line % 40 == 0 {
                lines.append("## Workspace \(workspaceIndex) Section \(line / 40)")
            } else if line % 20 == 0 {
                lines.append("> Workspace \(workspaceIndex) note at line \(line) with *italic* text.")
            } else if line % 6 == 0 {
                lines.append("")
            } else {
                lines.append(
                    "Workspace \(workspaceIndex) line \(line) with **bold**, `code_\(workspaceIndex)`, and [link](https://example.com/\(workspaceIndex)/\(line))."
                )
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func testOracle1LosslessGitEndToEndFlow() async throws {
        let fixtures = try OracleFixturePaths.resolve()
        let tempRoot = try makeTempDirectory(prefix: "galley-oracle1")
        let hostileRepo = try HostileGitFixtureRepo.create(using: fixtures, inside: tempRoot)

        let secondaryDir = tempRoot.appendingPathComponent("secondary-ws", isDirectory: true)
        try FileManager.default.createDirectory(at: secondaryDir, withIntermediateDirectories: true)
        let secondaryFileURL = secondaryDir.appendingPathComponent("notes.md")
        try Data("# Secondary Workspace\n\nBody with **bold** prose.\n".utf8).write(to: secondaryFileURL)

        let documentIO = CoordinatedDocumentIO()
        let app = try HostedOracleApp(
            initialMode: .technicalIDE,
            autoWatchFiles: true,
            documentIO: documentIO
        )
        defer { app.tearDown() }

        let controller = app.controller
        let ws1 = try controller.openWorkspace(at: hostileRepo.repoURL, initialFileURL: hostileRepo.receipts[0].url)
        let ws2 = try controller.openWorkspace(at: secondaryDir, initialFileURL: secondaryFileURL)
        controller.workspaceCoordinator.waitForPendingWatcherStartups()

        _ = try controller.selectWorkspace(id: ws1.id)
        app.refreshLayout()

        for receipt in hostileRepo.receipts {
            try controller.openFile(at: receipt.url)
            let editor = controller.editorController
            let textView = editor.textView
            app.window.makeFirstResponder(textView)
            editor.setSelection(NSRange(location: 0, length: 0))
            app.refreshLayout()

            let targetSpan = try XCTUnwrap(
                editor.documentState.currentPlan.concealedSpans.first,
                "Expected at least one concealed inline span in \(receipt.fileName)"
            )
            let collapsedLimit = max(0.05, 0.01 * CGFloat(targetSpan.range.length))
            let collapsedWidth = editor.concealedWidth(for: targetSpan.range.nsRange)
            XCTAssertLessThanOrEqual(collapsedWidth, collapsedLimit, "\(receipt.fileName): concealed width")

            let ownerMid = targetSpan.ownerNodeRange.lowerBound.rawValue + max(1, targetSpan.ownerNodeRange.length / 2)
            editor.setSelection(NSRange(location: ownerMid, length: 0))
            app.refreshLayout()
            let revealedWidth = editor.concealedWidth(for: targetSpan.range.nsRange)
            XCTAssertGreaterThan(revealedWidth, 1.0, "\(receipt.fileName): revealed width")
            XCTAssertTrue(
                editor.documentState.currentPlan.revealedDelimiterSpans.contains { $0.range == targetSpan.range },
                "\(receipt.fileName): expected span in revealedDelimiterSpans"
            )

            editor.setSelection(NSRange(location: 0, length: 0))
            app.refreshLayout()
            let reconcealedWidth = editor.concealedWidth(for: targetSpan.range.nsRange)
            XCTAssertLessThanOrEqual(reconcealedWidth, collapsedLimit, "\(receipt.fileName): re-concealed width")

            let originalText = textView.galleyTextStorage.string
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.insertText("TEMP ", replacementRange: NSRange(location: 0, length: 0))
            textView.breakUndoCoalescing()
            app.refreshLayout()
            XCTAssertTrue(controller.isDocumentDirty, "\(receipt.fileName): should become dirty after edit")

            let undoManager = try XCTUnwrap(editor.undoManager(for: textView))
            XCTAssertTrue(undoManager.canUndo, "\(receipt.fileName): undo should be available")
            undoManager.undo()
            app.refreshLayout()
            XCTAssertEqual(textView.galleyTextStorage.string, originalText, "\(receipt.fileName): undo restored text")
            XCTAssertFalse(controller.isDocumentDirty, "\(receipt.fileName): undo back to clean")

            XCTAssertEqual(controller.layoutState.mode, .technicalIDE)
            controller.toggleViewMode(nil)
            app.refreshLayout()
            XCTAssertEqual(controller.layoutState.mode, .monospaceWriter)
            controller.toggleViewMode(nil)
            app.refreshLayout()
            XCTAssertEqual(controller.layoutState.mode, .technicalIDE)

            _ = try controller.selectWorkspace(id: ws2.id)
            app.refreshLayout()
            XCTAssertEqual(controller.activeWorkspaceId, ws2.id)
            _ = try controller.selectWorkspace(id: ws1.id)
            app.refreshLayout()
            XCTAssertEqual(controller.activeWorkspaceId, ws1.id)
            app.window.makeFirstResponder(controller.editorController.textView)

            let inodeBeforeSave = try OracleProcessRunner.inodeNumber(of: receipt.url)
            let dispatched = try app.dispatchCommandS()
            XCTAssertTrue(dispatched, "\(receipt.fileName): Cmd+S dispatch failed")

            let saved = await oracleWaitUntil(timeout: 5.0) {
                (try? OracleProcessRunner.inodeNumber(of: receipt.url)) != inodeBeforeSave
                    && !controller.isDocumentDirty
                    && !ws1.isBeingSaved
            }
            XCTAssertTrue(saved, "\(receipt.fileName): atomic Cmd+S save did not complete")

            let digestAfter = try OracleProcessRunner.sha256Hex(of: receipt.url)
            XCTAssertEqual(digestAfter, receipt.originalSHA256, "\(receipt.fileName): SHA-256 mismatch")

            let modeAfter = try OracleProcessRunner.octalPermissions(of: receipt.url)
            XCTAssertEqual(modeAfter, HostileFileReceipt.expectedMode, "\(receipt.fileName): mode changed")

            let xattrAfter = try OracleProcessRunner.readXattr(name: HostileFileReceipt.xattrName, on: receipt.url)
            XCTAssertEqual(xattrAfter, receipt.xattrValue, "\(receipt.fileName): xattr changed")

            app.assertTextKit2Clean(context: "Oracle1 round-trip \(receipt.fileName)")
        }

        let cleanDiff = try OracleProcessRunner.runGit(["diff", "--exit-code"], in: hostileRepo.repoURL)
        XCTAssertEqual(cleanDiff.exitCode, 0, "Unexpected git diff after round-trip:\n\(cleanDiff.stdout)")
        XCTAssertEqual(documentIO.mainThreadIOBlockCount, 0)

        for receipt in hostileRepo.receipts {
            try controller.openFile(at: receipt.url)
            let editor = controller.editorController
            let textView = editor.textView
            app.window.makeFirstResponder(textView)
            app.refreshLayout()

            let (utf16Loc, replacementChar) = try firstEditableASCIIUTF16Offset(in: textView.galleyTextStorage.string)
            let replaceRange = NSRange(location: utf16Loc, length: 1)
            textView.setSelectedRange(replaceRange)
            textView.insertText(replacementChar, replacementRange: replaceRange)
            textView.breakUndoCoalescing()
            app.refreshLayout()
            XCTAssertTrue(controller.isDocumentDirty, "\(receipt.fileName): 1-char edit should mark dirty")

            let inodeBefore = try OracleProcessRunner.inodeNumber(of: receipt.url)
            let dispatched = try app.dispatchCommandS()
            XCTAssertTrue(dispatched, "\(receipt.fileName): Cmd+S dispatch after 1-char edit failed")

            let saved = await oracleWaitUntil(timeout: 5.0) {
                !controller.isDocumentDirty
                    && (try? OracleProcessRunner.inodeNumber(of: receipt.url)) != inodeBefore
                    && !ws1.isBeingSaved
            }
            XCTAssertTrue(saved, "\(receipt.fileName): 1-char edit save did not complete")

            let diffOut = try OracleProcessRunner.runGit(
                ["diff", "--unified=0", "--", receipt.fileName],
                in: hostileRepo.repoURL
            )
            XCTAssertEqual(diffOut.exitCode, 0, diffOut.stderr)
            let diffLines = diffOut.stdout.utf8
                .split(separator: 0x0A, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            let deletions = diffLines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
            let insertions = diffLines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count
            XCTAssertEqual(deletions, 1, "\(receipt.fileName): expected 1 deletion\n\(diffOut.stdout)")
            XCTAssertEqual(insertions, 1, "\(receipt.fileName): expected 1 insertion\n\(diffOut.stdout)")

            let editedBytes = try Data(contentsOf: receipt.url)
            XCTAssertEqual(editedBytes.count, receipt.originalBytes.count, "\(receipt.fileName): byte length changed")
            let byteDiffs = zip(receipt.originalBytes, editedBytes).filter { $0 != $1 }.count
            XCTAssertEqual(byteDiffs, 1, "\(receipt.fileName): expected 1 changed byte")

            let decodedAfter = FileCodec.decode(editedBytes)
            XCTAssertEqual(decodedAfter.metadata.hasUTF8BOM, receipt.originalMetadata.hasUTF8BOM, "\(receipt.fileName): BOM")
            XCTAssertEqual(decodedAfter.metadata.lineEndingProfile, receipt.originalMetadata.lineEndingProfile, "\(receipt.fileName): EOL")
            XCTAssertEqual(decodedAfter.metadata.hasTrailingNewline, receipt.originalMetadata.hasTrailingNewline, "\(receipt.fileName): trailing NL")

            let modeAfter = try OracleProcessRunner.octalPermissions(of: receipt.url)
            XCTAssertEqual(modeAfter, HostileFileReceipt.expectedMode, "\(receipt.fileName): mode after 1-char edit")
            let xattrAfter = try OracleProcessRunner.readXattr(name: HostileFileReceipt.xattrName, on: receipt.url)
            XCTAssertEqual(xattrAfter, receipt.xattrValue, "\(receipt.fileName): xattr after 1-char edit")

            app.assertTextKit2Clean(context: "Oracle1 1-char edit \(receipt.fileName)")
        }

        let repoEntries = try FileManager.default.contentsOfDirectory(atPath: hostileRepo.repoURL.path(percentEncoded: false))
        XCTAssertTrue(repoEntries.filter { $0.hasPrefix(".galley-tmp-") }.isEmpty)
        XCTAssertEqual(documentIO.mainThreadIOBlockCount, 0)
    }

    func testOracle2IncrementalCSTAndDocumentSymbolsParity() throws {
        let fixtures = try OracleFixturePaths.resolve()

        let specData = try Data(contentsOf: fixtures.commonMarkSpecURL)
        let examples = try JSONDecoder().decode([OracleCommonMarkExample].self, from: specData)
        XCTAssertEqual(examples.count, 652)

        var matchedCount = 0
        var mismatches: [(example: Int, expected: [Int], actual: [Int], hasFrontmatter: Bool)] = []
        for item in examples {
            let expectedLevels = OracleCommonMarkExample.extractHTMLHeadingLevels(from: item.html)
            let engine = DualGrammarEngine(item.markdown, stabilize: false)
            let actualLevels = DocumentSymbolExtractor.extract(from: engine).map(\.level)
            if actualLevels == expectedLevels {
                matchedCount += 1
            } else {
                mismatches.append((item.example, expectedLevels, actualLevels, engine.frontmatterRange != nil))
            }
        }
        XCTAssertEqual(matchedCount, 651, "Unexpected CommonMark mismatches: \(mismatches)")
        XCTAssertEqual(mismatches.count, 1)
        let onlyMismatch = try XCTUnwrap(mismatches.first)
        XCTAssertEqual(onlyMismatch.example, 96)
        XCTAssertTrue(onlyMismatch.hasFrontmatter)

        let app = try HostedOracleApp(initialMode: .technicalIDE, autoWatchFiles: false)
        defer { app.tearDown() }

        let controller = app.controller
        _ = try controller.openStandaloneFile(at: fixtures.gfmEdgeCasesURL, chromeMode: .technicalIDE)
        app.refreshLayout()
        controller.refreshMetadataImmediately()

        let expectedHeadings = try JSONDecoder().decode(
            [OracleExpectedGFMHeading].self,
            from: Data(contentsOf: fixtures.gfmExpectedHeadingsURL)
        )
        XCTAssertEqual(expectedHeadings.count, 7)
        XCTAssertEqual(controller.symbols.count, 7)
        for (idx, pair) in zip(expectedHeadings, controller.symbols).enumerated() {
            XCTAssertEqual(pair.1.level, pair.0.level, "GFM level mismatch at \(idx)")
            XCTAssertEqual(pair.1.title, pair.0.text, "GFM title mismatch at \(idx)")
            XCTAssertEqual(pair.1.line.oneBased, pair.0.line, "GFM line mismatch at \(idx)")
        }

        let seedDoc = """
        # Galley Cross-Subsystem Fuzz

        Intro with **bold**, *italic*, ~~strike~~, and `code`.

        > Quoted line with 日本語, cafe\u{0301}, and 👩‍👩‍👧‍👦 plus [link](https://galley.local).

        ```swift
        let x = 1
        ```

        Setext Heading
        --------------
        """
        _ = controller.openScratchDocument(text: seedDoc, title: "Fuzz", chromeMode: .monospaceWriter)
        let editor = controller.editorController
        let textView = editor.textView
        app.window.makeFirstResponder(textView)
        app.refreshLayout()

        var rng = OraclePRNG(seed: 0x6A11E7_02_2026)
        let snippets: [String] = [
            "a", " ", "\n", "\n\n",
            "**bold**", "*em*", "~~del~~", "`code`",
            "```\n", "```swift\n", "~~~\n",
            "# ", "## ", "### ", "> ", "- ",
            "---\n", "===\n", "[txt](https://x.test)",
            "日本語", "太字**強調**", "cafe\u{0301}",
            "👩‍👩‍👧‍👦", "🧑🏽‍💻", "🏳️‍🌈"
        ]
        let imeSequences: [[String]] = [
            ["k", "か", "かん", "漢字"],
            ["n", "に", "にほん", "日本語"],
            ["e", "´", "é"]
        ]

        var cstMismatches = 0
        let totalSteps = 250
        for step in 0..<totalSteps {
            let action = rng.nextInt(upperBound: 100)
            let storage = textView.galleyTextStorage
            let currentText = storage.string

            if action < 18, let undoManager = editor.undoManager(for: textView), undoManager.canUndo {
                undoManager.undo()
            } else if action < 28 && storage.length < 1_800 {
                let boundaries = validUTF16Boundaries(in: currentText)
                let pos = boundaries[rng.nextInt(upperBound: boundaries.count)]
                let seq = imeSequences[rng.nextInt(upperBound: imeSequences.count)]
                textView.setSelectedRange(NSRange(location: pos, length: 0))
                for mark in seq.dropLast() {
                    textView.setMarkedText(
                        mark,
                        selectedRange: NSRange(location: mark.utf16.count, length: 0),
                        replacementRange: NSRange(location: NSNotFound, length: 0)
                    )
                }
                if step % 2 == 0 {
                    textView.insertText(seq.last ?? "漢", replacementRange: NSRange(location: NSNotFound, length: 0))
                } else {
                    textView.unmarkText()
                }
                textView.breakUndoCoalescing()
            } else {
                let boundaries = validUTF16Boundaries(in: currentText)
                let startIdx = rng.nextInt(upperBound: boundaries.count)
                let startPos = boundaries[startIdx]
                let deleteHeavy = storage.length > 1_800
                let maxSpan = storage.length < 120
                    ? 0
                    : min(boundaries.count - 1 - startIdx, deleteHeavy ? 40 : 12)
                let spanCount = maxSpan == 0 ? 0 : rng.nextInt(upperBound: maxSpan + 1)
                let endPos = boundaries[startIdx + spanCount]
                let range = NSRange(location: startPos, length: endPos - startPos)

                let replacement: String
                if deleteHeavy && rng.nextInt(upperBound: 10) < 7 {
                    replacement = ""
                } else if rng.nextInt(upperBound: 10) < 2 && range.length > 0 {
                    replacement = ""
                } else {
                    replacement = snippets[rng.nextInt(upperBound: snippets.count)]
                }

                textView.setSelectedRange(range)
                textView.insertText(replacement, replacementRange: range)
                textView.breakUndoCoalescing()
            }

            if step % 10 == 0 {
                app.refreshLayout()
            }

            let engine = editor.documentState.engine
            let expectedBytes = Array(textView.galleyTextStorage.string.utf8)
            let engineBytes = engine.buffer.bytes(in: engine.buffer.fullRange) ?? []
            let cold = DualGrammarEngine(utf8Bytes: expectedBytes, stabilize: false)

            let blockMatch = (engineBytes == expectedBytes)
                && (engine.bridge == cold.bridge)
                && (engine.blockSExpression() == cold.blockSExpression())

            var inlineMatch = blockMatch
            if blockMatch {
                let incInlines = engine.allInlineSExpressions()
                let coldInlines = cold.allInlineSExpressions()
                if incInlines.count != coldInlines.count {
                    inlineMatch = false
                } else {
                    for (inc, cld) in zip(incInlines, coldInlines) {
                        if inc.descriptor != cld.descriptor || inc.sExpression != cld.sExpression {
                            inlineMatch = false
                            break
                        }
                    }
                }
            }

            if !inlineMatch {
                cstMismatches += 1
            }
        }

        XCTAssertEqual(cstMismatches, 0, "Expected 0 incremental vs cold CST mismatches across \(totalSteps) live editor edits")
        app.assertTextKit2Clean(context: "Oracle2 cross-subsystem fuzz")
    }

    func testOracle3TextKit2ConcealmentScrollJumpAndScoping() throws {
        let fixtures = try OracleFixturePaths.resolve()
        let app = try HostedOracleApp(initialMode: .monospaceWriter, autoWatchFiles: false)
        defer { app.tearDown() }

        let controller = app.controller

        _ = try controller.openStandaloneFile(at: fixtures.showcaseURL, chromeMode: .monospaceWriter)
        app.refreshLayout()
        app.assertTextKit2Clean(context: "Oracle3 showcase_sample.md")

        let showcaseTextView = controller.editorController.textView
        let showcaseProjection = controller.editorController.documentState.accessibilityProseProjection()
        let showcaseAXValue = try XCTUnwrap(showcaseTextView.accessibilityValue())
        XCTAssertEqual(showcaseAXValue, showcaseProjection.proseText)

        let sampleLen = min(256, showcaseAXValue.utf16.count)
        let sampleRange = NSRange(location: 0, length: sampleLen)
        let showcaseAXString = try XCTUnwrap(showcaseTextView.accessibilityString(for: sampleRange))
        let showcaseAXAttr = try XCTUnwrap(showcaseTextView.accessibilityAttributedString(for: sampleRange))
        XCTAssertEqual(showcaseAXString, (showcaseAXValue as NSString).substring(with: sampleRange))
        XCTAssertEqual(showcaseAXAttr.string, showcaseAXString)
        for forbidden in ["**plain-text Markdown**", "*quiet, readable prose*", "`NSTextLayoutManager`", "](https://"] {
            XCTAssertFalse(showcaseAXValue.contains(forbidden), "Leaked token \(forbidden) in showcase AXValue")
        }

        _ = try controller.openStandaloneFile(at: fixtures.hostileUnicodeURL, chromeMode: .monospaceWriter)
        app.refreshLayout()
        app.assertTextKit2Clean(context: "Oracle3 hostile_unicode.md")

        let unicodeTextView = controller.editorController.textView
        let unicodeProjection = controller.editorController.documentState.accessibilityProseProjection()
        let unicodeAXValue = try XCTUnwrap(unicodeTextView.accessibilityValue())
        XCTAssertEqual(unicodeAXValue, unicodeProjection.proseText)
        let uniSampleLen = min(256, unicodeAXValue.utf16.count)
        let uniSampleRange = NSRange(location: 0, length: uniSampleLen)
        XCTAssertEqual(
            unicodeTextView.accessibilityString(for: uniSampleRange),
            (unicodeAXValue as NSString).substring(with: uniSampleRange)
        )
        XCTAssertEqual(
            unicodeTextView.accessibilityAttributedString(for: uniSampleRange)?.string,
            unicodeTextView.accessibilityString(for: uniSampleRange)
        )
        for forbidden in ["**boldword**", "`token`", "](https://example.com)"] {
            XCTAssertFalse(unicodeAXValue.contains(forbidden), "Leaked token \(forbidden) in unicode AXValue")
        }

        _ = try controller.openStandaloneFile(at: fixtures.hostile50kURL, chromeMode: .monospaceWriter)
        let editor = controller.editorController
        let line25k = try XCTUnwrap(DocumentLineIndex(oneBased: 25_000))
        let lineUTF16 = try XCTUnwrap(editor.documentState.engine.bridge.lineUTF16Range(for: line25k))
        let backingNS = editor.textView.galleyTextStorage.string as NSString
        let lineText = backingNS.substring(with: lineUTF16.nsRange) as NSString
        let boldRangeInLine = lineText.range(of: "**TextKit 2**")
        XCTAssertNotEqual(boldRangeInLine.location, NSNotFound, "Expected **TextKit 2** on line 25,000")
        guard boldRangeInLine.location != NSNotFound else {
            return
        }

        editor.textView.scrollRangeToVisible(lineUTF16.nsRange)
        let outsideSel = NSRange(location: lineUTF16.lowerBound.rawValue, length: 0)
        let insideSel = NSRange(location: lineUTF16.lowerBound.rawValue + boldRangeInLine.location + 4, length: 0)
        editor.setSelection(outsideSel)
        app.refreshLayout()

        let theme = GalleyEditorTheme.theme(for: editor.documentState.chromeMode)
        let lineHeight = max(1.0, theme.bodyParagraphStyle.minimumLineHeight)
        let visibleLines = Int(ceil(editor.scrollView.contentSize.height / lineHeight))
        let fragmentCeiling = 3 * visibleLines
        let activeFragments = editor.layoutManagerDelegate.activeLayoutFragmentCount
        XCTAssertGreaterThan(activeFragments, 0)
        XCTAssertLessThanOrEqual(
            activeFragments,
            fragmentCeiling,
            "Active layout fragments \(activeFragments) exceeded viewport ceiling \(fragmentCeiling)"
        )

        let baselineScrollY = editor.scrollView.contentView.bounds.origin.y
        XCTAssertGreaterThan(baselineScrollY, 10_000.0)

        var maxScrollJump: CGFloat = 0
        for step in 0..<10 {
            let revealStep = (step % 2 == 0)
            editor.setSelection(revealStep ? insideSel : outsideSel)
            app.refreshLayout()

            let currentScrollY = editor.scrollView.contentView.bounds.origin.y
            maxScrollJump = max(maxScrollJump, abs(currentScrollY - baselineScrollY))

            let revealedCount = editor.documentState.currentPlan.revealedDelimiterSpans.count
            if revealStep {
                XCTAssertGreaterThanOrEqual(revealedCount, 2, "Expected revealed bold delimiters at step \(step)")
            } else {
                XCTAssertEqual(revealedCount, 0, "Expected concealed delimiters at step \(step)")
            }
        }

        XCTAssertEqual(maxScrollJump, 0.0, accuracy: 0.001, "Expected 0.00 pt vertical scroll jump on same-wrap toggles")
        XCTAssertLessThanOrEqual(editor.layoutManagerDelegate.activeLayoutFragmentCount, fragmentCeiling)
        app.assertTextKit2Clean(context: "Oracle3 hostile_50k.md")
    }

    func testOracle4WorktreeGitIgnoreSymlinksAndConflictBannerFlow() async throws {
        let fixtures = try OracleFixturePaths.resolve()
        let oracleData = try Data(contentsOf: fixtures.gitIgnoreOracleURL)
        let ignoreOracle = try JSONDecoder().decode([String: Bool].self, from: oracleData)
        XCTAssertEqual(ignoreOracle.count, 35)

        do {
            let tortureApp = try HostedOracleApp(
                initialMode: .technicalIDE,
                autoWatchFiles: false
            )
            defer { tortureApp.tearDown() }
            let tortureController = tortureApp.controller
            _ = try tortureController.openWorkspace(at: fixtures.gitTortureRepoURL)

            let snapshot = try XCTUnwrap(tortureController.worktreeSnapshot)
            XCTAssertEqual(
                snapshot.skippedCyclicSymlinks,
                [
                    "packages/symlink_loop/parent_loop",
                    "packages/symlink_loop/self_loop"
                ]
            )

            var parityMatched = 0
            for path in ignoreOracle.keys.sorted() {
                let liveGitIgnored = try OracleProcessRunner.gitCheckIgnore(
                    repoURL: fixtures.gitTortureRepoURL,
                    relativePath: path
                )
                XCTAssertEqual(ignoreOracle[path], liveGitIgnored, "Oracle mismatch for \(path)")
                XCTAssertEqual(
                    snapshot.ignoreMatcher.isIgnored(relativePath: path),
                    liveGitIgnored,
                    "MainWindowController worktree matcher mismatch for \(path)"
                )
                parityMatched += 1
            }
            XCTAssertEqual(parityMatched, 35)
        }

        let documentIO = CoordinatedDocumentIO()
        let app = try HostedOracleApp(
            initialMode: .technicalIDE,
            autoWatchFiles: true,
            documentIO: documentIO
        )
        defer { app.tearDown() }
        let controller = app.controller

        let tempRoot = try makeTempDirectory(prefix: "galley-oracle4-watch")
        let repoURL = tempRoot.appendingPathComponent("watched-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        let docURL = repoURL.appendingPathComponent("long_notes.md")
        let baseLines = (1...320).map { "Line \($0): **Watched** document content for live reload." }
        let baseText = baseLines.joined(separator: "\n") + "\n"
        try Data(baseText.utf8).write(to: docURL)

        XCTAssertEqual(try OracleProcessRunner.runGit(["init", "-b", "main"], in: repoURL).exitCode, 0)
        XCTAssertEqual(try OracleProcessRunner.runGit(["add", "."], in: repoURL).exitCode, 0)
        XCTAssertEqual(
            try OracleProcessRunner.runGit(
                ["-c", "user.name=Galley", "-c", "user.email=galley@local", "commit", "-m", "Init"],
                in: repoURL
            ).exitCode,
            0
        )

        _ = try controller.openWorkspace(at: repoURL, initialFileURL: docURL)
        controller.workspaceCoordinator.waitForPendingWatcherStartups()

        let editor = controller.editorController
        let textView = editor.textView
        XCTAssertTrue(app.window.makeFirstResponder(textView), "makeFirstResponder(textView) failed")

        let scrollLine = try XCTUnwrap(DocumentLineIndex(oneBased: 200))
        let scrollRange = try XCTUnwrap(editor.documentState.engine.bridge.lineUTF16Range(for: scrollLine))
        textView.scrollRangeToVisible(scrollRange.nsRange)
        editor.setSelection(NSRange(location: scrollRange.lowerBound.rawValue + 4, length: 0))
        app.refreshLayout()
        XCTAssertTrue(
            app.window.firstResponder === textView,
            "Lost focus after scroll: \(String(describing: app.window.firstResponder))"
        )

        let expectedScrollY = editor.scrollView.contentView.bounds.origin.y
        XCTAssertGreaterThan(expectedScrollY, 1_000.0)

        var cleanUpdatedLines = baseLines
        cleanUpdatedLines[4] = "Line 5: **Externally** updated clean line."
        let cleanUpdatedText = cleanUpdatedLines.joined(separator: "\n") + "\n"
        _ = try AtomicFileWriter.write(Data(cleanUpdatedText.utf8), to: docURL)

        let cleanReloaded = await oracleWaitUntil(timeout: 5.0) {
            textView.galleyTextStorage.string == cleanUpdatedText
        }
        XCTAssertTrue(cleanReloaded, "Expected silent auto-reload for clean watched file")
        XCTAssertEqual(editor.conflictBannerState, .hidden)
        XCTAssertTrue(editor.conflictBannerView.isHidden)
        XCTAssertEqual(editor.scrollView.contentView.bounds.origin.y, expectedScrollY, accuracy: 0.01)
        XCTAssertFalse(controller.isDocumentDirty)

        let endOffset = textView.galleyTextStorage.length
        textView.setSelectedRange(NSRange(location: endOffset, length: 0))
        textView.insertText("Local before ", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(controller.isDocumentDirty)

        var externalDirtyV1Lines = cleanUpdatedLines
        externalDirtyV1Lines[6] = "Line 7: Disk external conflict v1."
        let externalDirtyV1 = externalDirtyV1Lines.joined(separator: "\n") + "\n"
        _ = try AtomicFileWriter.write(Data(externalDirtyV1.utf8), to: docURL)

        for ch in "during " {
            textView.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        let bannerShown = await oracleWaitUntil(timeout: 5.0) {
            editor.conflictBannerState.isVisible
        }
        XCTAssertTrue(bannerShown, "Expected Variant A conflict banner on dirty external write")
        XCTAssertFalse(editor.conflictBannerView.isHidden)
        XCTAssertTrue(
            app.window.firstResponder === textView,
            "Conflict banner must not steal focus, firstResponder=\(String(describing: app.window.firstResponder)), textViewWindow=\(String(describing: textView.window))"
        )
        XCTAssertNil(app.window.attachedSheet)
        XCTAssertNil(NSApp.modalWindow)

        for ch in "after\n" {
            textView.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let expectedMemoryText = cleanUpdatedText + "Local before during after\n"
        XCTAssertEqual(textView.galleyTextStorage.string, expectedMemoryText)

        editor.conflictBannerView.viewDiffButton.performClick(nil)
        let diffSheet = try XCTUnwrap(editor.activeDiffSheet)
        let expectedDiff = BufferDiff.diff(diskText: externalDirtyV1, memoryText: expectedMemoryText)
        XCTAssertEqual(diffSheet.diffResult, expectedDiff)
        XCTAssertTrue(diffSheet.formattedUnifiedDiff.contains("-Line 7: Disk external conflict v1."))
        XCTAssertTrue(diffSheet.formattedUnifiedDiff.contains("+Local before during after"))
        diffSheet.closeButton.performClick(nil)
        XCTAssertNil(editor.activeDiffSheet)

        editor.conflictBannerView.keepButton.performClick(nil)
        XCTAssertEqual(editor.conflictBannerState, .hidden)
        XCTAssertTrue(editor.conflictBannerView.isHidden)
        XCTAssertTrue(controller.isDocumentDirty)
        XCTAssertEqual(textView.galleyTextStorage.string, expectedMemoryText)

        var externalDirtyV2Lines = cleanUpdatedLines
        externalDirtyV2Lines[6] = "Line 7: Disk external conflict v2."
        let externalDirtyV2 = externalDirtyV2Lines.joined(separator: "\n") + "\n"
        _ = try AtomicFileWriter.write(Data(externalDirtyV2.utf8), to: docURL)

        let secondBannerShown = await oracleWaitUntil(timeout: 5.0) {
            editor.conflictBannerState.details?.diskText == externalDirtyV2
        }
        XCTAssertTrue(secondBannerShown)

        editor.conflictBannerView.reloadButton.performClick(nil)
        let reloadedV2 = await oracleWaitUntil(timeout: 5.0) {
            textView.galleyTextStorage.string == externalDirtyV2
                && !controller.isDocumentDirty
        }
        XCTAssertTrue(reloadedV2)
        XCTAssertEqual(editor.conflictBannerState, .hidden)
        XCTAssertTrue(editor.conflictBannerView.isHidden)
        XCTAssertEqual(documentIO.mainThreadIOBlockCount, 0)
        app.assertTextKit2Clean(context: "Oracle4 conflict banner flow")
    }

    func testOracle5QuickSwitcherAndWorkspaceSwitchCrossSubsystemFlow() throws {
        let fixtures = try OracleFixturePaths.resolve()
        let pathsText = try String(contentsOf: fixtures.navPaths35kURL, encoding: .utf8)
        let paths = pathsText.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let queries = try JSONDecoder().decode([OracleNavQuery].self, from: Data(contentsOf: fixtures.navQueriesURL))
        XCTAssertEqual(paths.count, 35_000)
        XCTAssertEqual(queries.count, 80)

        let searchStore = WorkspaceFuzzySearchStore()
        let panel = QuickSwitcherPanel(searchStore: searchStore)
        panel.configureLayout(forParentFrame: NSRect(x: 0, y: 0, width: 1200, height: 760))
        let index = FuzzyIndex(paths: paths)
        let benchmarkNow: TimeInterval = 1_700_000_000.0

        var top3Hits = 0
        for item in queries {
            let (frecency, metadata) = item.makeFrecencyAndMetadata(now: benchmarkNow)
            panel.configureSearchSource(.directIndex(index: index, frecency: frecency, visitMetadata: metadata))
            let snap = panel.updateQuery(item.query, now: benchmarkNow, limit: 20)
            XCTAssertEqual(snap.totalIndexedPaths, 35_000)
            XCTAssertFalse(snap.rows.isEmpty, "Empty results for '\(item.query)'")
            if snap.rows.prefix(3).contains(where: { $0.relativePath == item.expected }) {
                top3Hits += 1
            }
            if let first = snap.rows.first {
                let fileUTF16Len = first.fileName.utf16.count
                let dirUTF16Len = first.directoryDisplay.utf16.count
                for r in first.fileNameUTF16HighlightRanges() {
                    XCTAssertGreaterThanOrEqual(r.location, 0)
                    XCTAssertGreaterThan(r.length, 0)
                    XCTAssertLessThanOrEqual(r.location + r.length, fileUTF16Len)
                }
                for r in first.directoryUTF16HighlightRanges() {
                    XCTAssertGreaterThanOrEqual(r.location, 0)
                    XCTAssertGreaterThan(r.length, 0)
                    XCTAssertLessThanOrEqual(r.location + r.length, dirUTF16Len)
                }
            }
        }
        let top3Rate = Double(top3Hits) * 100.0 / Double(queries.count)
        XCTAssertGreaterThanOrEqual(top3Rate, 85.0, "Top-3 rate \(top3Rate)% below 85%")

        let tempRoot = try makeTempDirectory(prefix: "galley-oracle5")
        let sharedSessionURL = tempRoot.appendingPathComponent("session.json")

        let app1 = try HostedOracleApp(
            initialMode: .technicalIDE,
            autoWatchFiles: false,
            warmCapacity: 6,
            sessionFileURL: sharedSessionURL
        )
        defer { app1.tearDown() }

        let controller1 = app1.controller
        var workspaceIDs: [WorkspaceID] = []
        var originalTexts: [WorkspaceID: String] = [:]
        var expectedTokens: [WorkspaceID: String] = [:]
        var expectedScrollYs: [WorkspaceID: CGFloat] = [:]
        var expectedSelections: [WorkspaceID: NSRange] = [:]
        var expectedFilePaths: [WorkspaceID: String] = [:]

        for idx in 1...8 {
            let wsDir = tempRoot.appendingPathComponent("ws-\(idx)", isDirectory: true)
            let docsDir = wsDir.appendingPathComponent("docs", isDirectory: true)
            let pkgDir = wsDir.appendingPathComponent("packages/editor", isDirectory: true)
            try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)

            let readmeURL = wsDir.appendingPathComponent("README.md")
            let docText = makeWorkspaceDocument(workspaceIndex: idx, lineCount: 360)
            try Data(docText.utf8).write(to: readmeURL)
            if idx == 1 {
                try Data("# Docs README\n".utf8).write(to: docsDir.appendingPathComponent("README.md"))
                try Data("# Editor Package README\n".utf8).write(to: pkgDir.appendingPathComponent("README.md"))
            }

            let session = try controller1.openWorkspace(at: wsDir, initialFileURL: readmeURL)
            if idx == 1 {
                let pc = controller1.panelCoordinator
                let switcher = pc.quickSwitcherPanel
                let t0: TimeInterval = 1_700_000_000.0
                pc.presentQuickSwitcher(now: t0)
                let beforeSnap = switcher.updateQuery("readme", now: t0)
                XCTAssertEqual(beforeSnap.rows.first?.relativePath, "README.md")
                let pkgRow = try XCTUnwrap(beforeSnap.rows.firstIndex { $0.relativePath == "packages/editor/README.md" })
                for _ in 0..<pkgRow {
                    switcher.moveSelection(delta: 1)
                }
                XCTAssertTrue(switcher.activateSelectedRow())
                XCTAssertEqual(controller1.activeRelativePath, "packages/editor/README.md")

                pc.presentQuickSwitcher(now: t0 + 300.0)
                let afterSnap = switcher.updateQuery("readme", now: t0 + 300.0)
                XCTAssertEqual(afterSnap.rows.first?.relativePath, "packages/editor/README.md")
                XCTAssertEqual(afterSnap.rows.first?.isFrecencyPromoted, true)
                pc.dismissActivePanel(restoreFocus: true)

                try controller1.openFile(at: readmeURL)
            }

            let editor = controller1.editorController
            let targetLine = try XCTUnwrap(DocumentLineIndex(oneBased: 60 + idx * 32))
            let lineRange = try XCTUnwrap(editor.documentState.engine.bridge.lineUTF16Range(for: targetLine))
            let caretLoc = lineRange.lowerBound.rawValue + 4
            editor.setSelection(NSRange(location: caretLoc, length: 0))
            editor.textView.scrollRangeToVisible(NSRange(location: caretLoc, length: 0))
            app1.refreshLayout()

            let token = "[ORACLE5_WS\(idx)] "
            editor.textView.insertText(token, replacementRange: NSRange(location: caretLoc, length: 0))
            editor.textView.breakUndoCoalescing()
            app1.refreshLayout()

            let scrollY = editor.scrollView.contentView.bounds.origin.y
            let selection = editor.textView.selectedRange()
            XCTAssertGreaterThan(scrollY, 200.0)

            workspaceIDs.append(session.id)
            originalTexts[session.id] = docText
            expectedTokens[session.id] = token
            expectedScrollYs[session.id] = scrollY
            expectedSelections[session.id] = selection
            expectedFilePaths[session.id] = CanonicalFilePath(url: readmeURL).path
        }

        XCTAssertEqual(controller1.workspaces.count, 8)
        XCTAssertEqual(controller1.warmCacheStats.warmCount, 6)
        XCTAssertTrue(controller1.workspaces[0].isDehydrated)
        XCTAssertTrue(controller1.workspaces[1].isDehydrated)

        let warmSlice = Array(workspaceIDs[2..<8])
        for step in 0..<24 {
            let targetId = warmSlice[step % warmSlice.count]
            let metrics = try controller1.selectWorkspace(id: targetId)
            app1.refreshLayout()
            XCTAssertTrue(metrics.wasWarmHit)
            let editor = controller1.editorController
            XCTAssertEqual(
                editor.scrollView.contentView.bounds.origin.y,
                try XCTUnwrap(expectedScrollYs[targetId]),
                accuracy: 0.5
            )
            XCTAssertEqual(editor.textView.selectedRange(), expectedSelections[targetId])
            XCTAssertTrue(editor.undoManager(for: editor.textView)?.canUndo ?? false)
        }

        for evictedIdx in [0, 1] {
            let targetId = workspaceIDs[evictedIdx]
            let metrics = try controller1.selectWorkspace(id: targetId)
            app1.refreshLayout()
            XCTAssertFalse(metrics.wasWarmHit)
            XCTAssertTrue(metrics.reusedPooledShell)

            let editor = controller1.editorController
            let targetScrollY = try XCTUnwrap(expectedScrollYs[targetId])
            XCTAssertEqual(editor.scrollView.contentView.bounds.origin.y, targetScrollY, accuracy: 0.5)
            XCTAssertEqual(editor.textView.selectedRange(), expectedSelections[targetId])
            XCTAssertTrue(editor.textView.galleyTextStorage.string.contains(try XCTUnwrap(expectedTokens[targetId])))

            let undoManager = try XCTUnwrap(editor.undoManager(for: editor.textView))
            undoManager.undo()
            XCTAssertEqual(editor.textView.galleyTextStorage.string, originalTexts[targetId])
            XCTAssertFalse(controller1.isDocumentDirty)
            undoManager.redo()
            XCTAssertTrue(editor.textView.galleyTextStorage.string.contains(try XCTUnwrap(expectedTokens[targetId])))
            XCTAssertTrue(controller1.isDocumentDirty)

            _ = WorkspaceScrollRestorer.restore(
                editorController: editor,
                window: app1.window,
                targetScrollY: targetScrollY,
                selectionUTF16Range: expectedSelections[targetId]
            )
            app1.refreshLayout()
        }

        XCTAssertGreaterThan(controller1.warmCacheStats.shellRecycles, 0)
        app1.assertTextKit2Clean(context: "Oracle5 pre-quit")

        controller1.setChromeMode(.monospaceWriter)
        controller1.setOutlineVisible(true)
        XCTAssertFalse(controller1.floatingOutlinePopoverView.isHidden)
        controller1.panelCoordinator.presentQuickSwitcher()
        XCTAssertTrue(controller1.panelCoordinator.isPaletteActive)

        let savedSnapshot = try controller1.saveSession()
        let savedActiveId = try XCTUnwrap(savedSnapshot.activeWorkspaceId)
        let savedScrollById = Dictionary(
            uniqueKeysWithValues: savedSnapshot.workspaces.compactMap { ws in
                ws.activeFile.map { (ws.id, $0.verticalScrollOffset) }
            }
        )
        app1.tearDown()

        let rawSessionData = try Data(contentsOf: sharedSessionURL)
        let rawSessionText = String(decoding: rawSessionData, as: UTF8.self).lowercased()
        XCTAssertFalse(rawSessionText.contains("frecency"))
        XCTAssertFalse(rawSessionText.contains("visit"))
        let rootJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: rawSessionData) as? [String: Any])
        XCTAssertEqual(Set(rootJSON.keys), Set(["workspaces", "activeWorkspaceId"]))
        let wsEntries = try XCTUnwrap(rootJSON["workspaces"] as? [[String: Any]])
        XCTAssertEqual(wsEntries.count, 8)
        for entry in wsEntries {
            XCTAssertEqual(Set(entry.keys), Set(["id", "rootPath", "activeFile"]))
            let af = try XCTUnwrap(entry["activeFile"] as? [String: Any])
            XCTAssertEqual(Set(af.keys), Set(["path", "verticalScrollOffset"]))
        }

        let app2 = try HostedOracleApp(
            initialMode: .technicalIDE,
            autoWatchFiles: false,
            warmCapacity: 6,
            sessionFileURL: sharedSessionURL
        )
        defer { app2.tearDown() }

        let controller2 = app2.controller
        let restoreOutcome = try controller2.restoreSession()
        app2.refreshLayout()

        XCTAssertEqual(restoreOutcome.activeWorkspaceId, savedActiveId)
        XCTAssertEqual(controller2.activeWorkspaceId, savedActiveId)
        XCTAssertEqual(controller2.workspaces.count, 8)
        XCTAssertTrue(controller2.floatingOutlinePopoverView.isHidden)
        XCTAssertFalse(controller2.panelCoordinator.isPaletteActive)

        for wsId in workspaceIDs {
            _ = try controller2.selectWorkspace(id: wsId)
            app2.refreshLayout()
            let observedFile = controller2.activeFileURL.map { CanonicalFilePath(url: $0).path }
            XCTAssertEqual(observedFile, expectedFilePaths[wsId])
            let expectedY = try XCTUnwrap(savedScrollById[wsId])
            XCTAssertEqual(
                Double(controller2.editorController.scrollView.contentView.bounds.origin.y),
                expectedY,
                accuracy: 0.5
            )
            XCTAssertTrue(controller2.floatingOutlinePopoverView.isHidden)
        }
        app2.assertTextKit2Clean(context: "Oracle5 post-relaunch")
    }

    func testOracle6NativeAppKitInputIMEAXAndCommandParity() throws {
        let tempRoot = try makeTempDirectory(prefix: "galley-oracle6")
        let repoDir = tempRoot.appendingPathComponent("repo", isDirectory: true)
        let docsDir = repoDir.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let richLine = "Body with **bold text**, *italic text*, `inline_code`, and [Galley](https://example.com/galley)."
        let archURL = docsDir.appendingPathComponent("arch.md")
        let archMarkdown = """
        Preamble above all headings.

        # Architecture

        ## Layout

        \(richLine)
        """
        try Data(archMarkdown.utf8).write(to: archURL)

        let standaloneURL = tempRoot.appendingPathComponent("standalone.md")
        let standaloneMarkdown = """
        Standalone preamble.

        # Section

        Standalone body line.
        """
        try Data(standaloneMarkdown.utf8).write(to: standaloneURL)

        let app = try HostedOracleApp(initialMode: .technicalIDE, autoWatchFiles: false)
        defer { app.tearDown() }

        let controller = app.controller
        let coordinator = app.coordinator
        let panelCoordinator = controller.panelCoordinator

        let sevenCoreCommands: [CommandId] = [
            .copyMarkdown,
            .copyRenderedRichText,
            .copyPathAndHeadingReference,
            .toggleOutline,
            .reloadFromDisk,
            .openQuickSwitcher,
            .openFile
        ]
        var coreParityMatches = 0
        var totalFullParityChecks = 0

        func assertParity(
            label: String,
            expectedFocus: FocusContext,
            evaluatePaletteContext: Bool = false,
            countCore: Bool = true
        ) {
            panelCoordinator.presentCommandPalette(evaluateCurrentActiveContext: evaluatePaletteContext)
            let snapshot = panelCoordinator.commandPalettePanel.validationSnapshot
            XCTAssertEqual(snapshot.focusContext, expectedFocus, "\(label): focusContext")

            if !evaluatePaletteContext {
                panelCoordinator.dismissActivePanel(restoreFocus: true)
            }

            let menuStates = panelCoordinator.validationEngine.validateMenuItems(
                coordinator.builtMainMenu,
                mainWindow: app.window,
                paletteWindow: evaluatePaletteContext ? panelCoordinator.paletteWindow : nil,
                isPaletteActive: evaluatePaletteContext
            )

            for cmd in CommandId.allCases {
                let paletteEnabled = snapshot.isEnabled(cmd)
                let menuEnabled = menuStates[cmd]
                let responderEnabled = coordinator.validateCommandViaResponderChain(cmd)
                XCTAssertEqual(paletteEnabled, menuEnabled, "\(label): NSMenu mismatch for \(cmd.rawValue)")
                XCTAssertEqual(paletteEnabled, responderEnabled, "\(label): responder mismatch for \(cmd.rawValue)")
                totalFullParityChecks += 1
            }

            if countCore {
                for cmd in sevenCoreCommands where snapshot.isEnabled(cmd) == menuStates[cmd] {
                    coreParityMatches += 1
                }
            }

            if evaluatePaletteContext {
                panelCoordinator.dismissActivePanel(restoreFocus: true)
            }
        }

        assertParity(label: "EmptyWorkspace", expectedFocus: .emptyWorkspace)

        _ = try controller.openWorkspace(at: repoDir, initialFileURL: archURL)
        let editor = controller.editorController
        let textView = editor.textView
        textView.pasteboard = app.pasteboard
        app.window.makeFirstResponder(textView)
        app.refreshLayout()

        let richRange = (textView.galleyTextStorage.string as NSString).range(of: richLine)
        XCTAssertNotEqual(richRange.location, NSNotFound)
        editor.setSelection(richRange)

        assertParity(label: "EditorSelection", expectedFocus: .editor)

        let cmdC = try app.synthesizeKeyEvent(characters: "c", modifiers: [.command], keyCode: 8)
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdC))
        XCTAssertEqual(app.pasteboard.string(forType: .string), richLine)

        let cmdShiftC = try app.synthesizeKeyEvent(characters: "C", charactersIgnoringModifiers: "C", modifiers: [.command, .shift], keyCode: 8)
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftC))
        let htmlData = try XCTUnwrap(app.pasteboard.data(forType: .html))
        let rtfData = try XCTUnwrap(app.pasteboard.data(forType: .rtf))
        let plainText = try XCTUnwrap(app.pasteboard.string(forType: .string))
        let htmlAttr = try XCTUnwrap(
            NSAttributedString(
                html: htmlData,
                options: [.characterEncoding: String.Encoding.utf8.rawValue, .timeout: 20],
                documentAttributes: nil
            )
        )
        let rtfAttr = try XCTUnwrap(NSAttributedString(rtf: rtfData, documentAttributes: nil))
        assertRichAttributedString(htmlAttr, expectedLinkURL: "https://example.com/galley")
        assertRichAttributedString(rtfAttr, expectedLinkURL: "https://example.com/galley")
        XCTAssertEqual(plainText, "Body with bold text, italic text, inline_code, and Galley.")

        let cmdShiftOptC = try app.synthesizeKeyEvent(
            characters: "Ç",
            charactersIgnoringModifiers: "C",
            modifiers: [.command, .shift, .option],
            keyCode: 8
        )
        editor.setSelection(NSRange(location: richRange.location + 2, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(app.pasteboard.string(forType: .string), "docs/arch.md#layout")

        editor.setSelection(NSRange(location: 0, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(app.pasteboard.string(forType: .string), "docs/arch.md")

        let standaloneWS = try controller.openStandaloneFile(at: standaloneURL)
        let standaloneTextView = controller.editorController.textView
        standaloneTextView.pasteboard = app.pasteboard
        app.window.makeFirstResponder(standaloneTextView)
        let standaloneBodyLoc = (standaloneTextView.galleyTextStorage.string as NSString).range(of: "Standalone body").location
        controller.editorController.setSelection(NSRange(location: standaloneBodyLoc, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(app.pasteboard.string(forType: .string), "standalone.md#section")

        controller.editorController.setSelection(NSRange(location: 0, length: 0))
        XCTAssertTrue(coordinator.dispatchKeyEvent(cmdShiftOptC))
        XCTAssertEqual(app.pasteboard.string(forType: .string), "standalone.md")
        _ = try controller.closeWorkspace(id: standaloneWS.id)

        let activeEditor = controller.editorController
        let activeTextView = activeEditor.textView
        activeTextView.pasteboard = app.pasteboard
        app.window.makeFirstResponder(activeTextView)
        activeEditor.setSelection(NSRange(location: 0, length: 0))
        app.refreshLayout()

        let axProjection = activeEditor.documentState.accessibilityProseProjection()
        let axValue = try XCTUnwrap(activeTextView.accessibilityValue())
        XCTAssertEqual(axValue, axProjection.proseText)
        XCTAssertFalse(axValue.contains("**bold text**"))
        XCTAssertFalse(axValue.contains("*italic text*"))
        XCTAssertFalse(axValue.contains("`inline_code`"))
        XCTAssertFalse(axValue.contains("](https://"))
        let axFullRange = NSRange(location: 0, length: axValue.utf16.count)
        XCTAssertEqual(activeTextView.accessibilityString(for: axFullRange), axValue)
        XCTAssertEqual(activeTextView.accessibilityAttributedString(for: axFullRange)?.string, axValue)

        let diskConflictText = "# Architecture\n\nExternal change.\n"
        let conflictIdentity = FileIdentity(inode: 999_123, sha256: FileIdentity.sha256(of: Data(diskConflictText.utf8)))
        activeEditor.handleWatcherEvent(
            .documentReloaded(
                url: archURL,
                outcome: .conflictDetected(
                    diskInode: conflictIdentity.inode,
                    diskSHA256: conflictIdentity.sha256,
                    diskText: diskConflictText
                ),
                state: .conflict(
                    baseInode: 1,
                    diskInode: conflictIdentity.inode,
                    diskSHA256: conflictIdentity.sha256
                )
            )
        )
        assertParity(label: "EditorConflict", expectedFocus: .editor)
        activeEditor.keepMyEdits()

        activeEditor.find.open(showingReplace: true)
        assertParity(label: "FindField", expectedFocus: .editor, countCore: false)
        XCTAssertFalse(app.window.firstResponder === activeTextView, "the find field has the focus")
        activeEditor.find.close()

        controller.setOutlineVisible(true)
        app.window.makeFirstResponder(controller.documentSymbolsView.tableView)
        assertParity(label: "Outline", expectedFocus: .outline)

        app.window.makeFirstResponder(activeTextView)
        assertParity(label: "Palette", expectedFocus: .palette, evaluatePaletteContext: true)

        activeTextView.setMarkedText(
            "かんじ",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        assertParity(label: "EditorIME", expectedFocus: .editor, countCore: false)
        activeTextView.unmarkText()

        XCTAssertEqual(coreParityMatches, 35)
        XCTAssertEqual(totalFullParityChecks, CommandId.allCases.count * 7)

        let imeWS = controller.openScratchDocument(text: "", title: "IME", chromeMode: .monospaceWriter)
        let imeTextView = controller.editorController.textView
        imeTextView.pasteboard = app.pasteboard
        app.window.makeFirstResponder(imeTextView)

        var imePassed = 0
        var stolenKeys = 0

        let internationalCases: [(chars: String, ign: String, mods: NSEvent.ModifierFlags, keyCode: UInt16)] = [
            ("#", "3", [.option], 20),
            ("[", "5", [.option], 23),
            ("]", "6", [.option], 22),
            ("|", "7", [.option], 26),
            ("\\", "7", [.option, .shift], 26),
            ("{", "8", [.option], 28),
            ("}", "9", [.option], 25)
        ]

        for entry in internationalCases {
            controller.editorController.loadDocument(text: "", stabilize: true)
            app.window.makeFirstResponder(imeTextView)
            let event = try app.synthesizeKeyEvent(
                characters: entry.chars,
                charactersIgnoringModifiers: entry.ign,
                modifiers: entry.mods,
                keyCode: entry.keyCode
            )
            if case .passThroughToTextInputContext = coordinator.router.route(event: event),
               !coordinator.dispatchKeyEvent(event),
               !imeTextView.performKeyEquivalent(with: event)
            {
                let handled = imeTextView.inputContext?.handleEvent(event) ?? false
                if handled && imeTextView.galleyTextStorage.string == entry.chars {
                    imePassed += 1
                }
            } else {
                stolenKeys += 1
            }
        }

        let deadKeyCases: [(deadKey: String, mark: String, vowel: String, composed: String)] = [
            ("e", "´", "e", "é"),
            ("u", "¨", "u", "ü"),
            ("i", "ˆ", "o", "ô"),
            ("n", "˜", "n", "ñ"),
            ("`", "`", "a", "à")
        ]

        for entry in deadKeyCases {
            controller.editorController.loadDocument(text: "", stabilize: true)
            app.window.makeFirstResponder(imeTextView)
            let deadEvent = try app.synthesizeKeyEvent(characters: "", charactersIgnoringModifiers: entry.deadKey, modifiers: [.option])
            let vowelEvent = try app.synthesizeKeyEvent(characters: entry.vowel, charactersIgnoringModifiers: entry.vowel, modifiers: [])
            if case .passThroughToTextInputContext = coordinator.router.route(event: deadEvent),
               case .passThroughToTextInputContext = coordinator.router.route(event: vowelEvent),
               !coordinator.dispatchKeyEvent(deadEvent),
               !imeTextView.performKeyEquivalent(with: deadEvent),
               !coordinator.dispatchKeyEvent(vowelEvent),
               !imeTextView.performKeyEquivalent(with: vowelEvent)
            {
                imeTextView.setMarkedText(
                    entry.mark,
                    selectedRange: NSRange(location: entry.mark.utf16.count, length: 0),
                    replacementRange: NSRange(location: NSNotFound, length: 0)
                )
                XCTAssertTrue(imeTextView.hasMarkedText())
                imeTextView.insertText(entry.composed, replacementRange: NSRange(location: NSNotFound, length: 0))
                if !imeTextView.hasMarkedText() && imeTextView.galleyTextStorage.string == entry.composed {
                    imePassed += 1
                }
            } else {
                stolenKeys += 1
            }
        }

        controller.editorController.loadDocument(text: "Prefix ", stabilize: true)
        app.window.makeFirstResponder(imeTextView)
        imeTextView.setSelectedRange(NSRange(location: 7, length: 0))
        imeTextView.setMarkedText(
            "かんじ",
            selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )
        XCTAssertTrue(imeTextView.hasMarkedText())
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyMarkdown))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyRenderedRichText))
        XCTAssertFalse(coordinator.validateCommandViaResponderChain(.copyPathAndHeadingReference))
        XCTAssertEqual(imeTextView.performCopyMarkdown(), .blockedByMarkedText)

        let cjkEscape = try app.synthesizeKeyEvent(characters: "\u{001B}", modifiers: [], keyCode: 53)
        let cjkReturn = try app.synthesizeKeyEvent(characters: "\r", modifiers: [], keyCode: 36)
        let cjkArrows = try [
            ("\u{F702}", UInt16(123)),
            ("\u{F703}", UInt16(124)),
            ("\u{F700}", UInt16(126)),
            ("\u{F701}", UInt16(125))
        ].map { char, keyCode in
            try app.synthesizeKeyEvent(characters: char, modifiers: [.numericPad, .function], keyCode: keyCode)
        }

        if case .passThroughToTextInputContext = coordinator.router.route(event: cjkEscape),
           !coordinator.dispatchKeyEvent(cjkEscape),
           !imeTextView.performKeyEquivalent(with: cjkEscape)
        {
            imePassed += 1
        } else {
            stolenKeys += 1
        }

        if case .passThroughToTextInputContext = coordinator.router.route(event: cjkReturn),
           !coordinator.dispatchKeyEvent(cjkReturn),
           !imeTextView.performKeyEquivalent(with: cjkReturn)
        {
            imePassed += 1
        } else {
            stolenKeys += 1
        }

        let allArrowsPass = cjkArrows.allSatisfy { arrow in
            if case .passThroughToTextInputContext = coordinator.router.route(event: arrow),
               !coordinator.dispatchKeyEvent(arrow),
               !imeTextView.performKeyEquivalent(with: arrow)
            {
                return true
            }
            stolenKeys += 1
            return false
        }
        if allArrowsPass {
            imePassed += 1
        }

        imeTextView.insertText("漢字", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(imeTextView.hasMarkedText())
        XCTAssertEqual(imeTextView.galleyTextStorage.string, "Prefix 漢字")

        XCTAssertEqual(imePassed, 15)
        XCTAssertEqual(stolenKeys, 0)

        _ = try controller.closeWorkspace(id: imeWS.id)
        app.assertTextKit2Clean(context: "Oracle6 complete")
    }

    private func validUTF16Boundaries(in text: String) -> [Int] {
        var boundaries: [Int] = [0]
        var offset = 0
        for scalar in text.unicodeScalars {
            offset += scalar.utf16.count
            boundaries.append(offset)
        }
        return boundaries
    }
}
