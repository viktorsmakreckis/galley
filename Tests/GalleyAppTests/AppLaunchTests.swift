import CTreeSitter
import CTreeSitterMarkdown
import CTreeSitterMarkdownInline
import XCTest
@testable import GalleyApp

final class AppLaunchTests: XCTestCase {
    func testTreeSitterBlockGrammarLinksAndParsesMarkdown() throws {
        let parser = try XCTUnwrap(ts_parser_new())
        defer { ts_parser_delete(parser) }

        let language = try XCTUnwrap(tree_sitter_markdown())
        XCTAssertTrue(ts_parser_set_language(parser, language))

        let source = "# Galley Heading\n\nParagraph with **bold** and `code`.\n"
        let bytes = Array(source.utf8)
        let tree = try XCTUnwrap(
            bytes.withUnsafeBufferPointer { buffer in
                buffer.baseAddress.flatMap { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: buffer.count) { cChars in
                        ts_parser_parse_string(parser, nil, cChars, UInt32(buffer.count))
                    }
                }
            }
        )
        defer { ts_tree_delete(tree) }

        let root = ts_tree_root_node(tree)
        let rootType = try XCTUnwrap(ts_node_type(root)).withMemoryRebound(to: CChar.self, capacity: 1) {
            String(cString: $0)
        }
        XCTAssertEqual(rootType, "document")
        XCTAssertFalse(ts_node_has_error(root))
        XCTAssertGreaterThan(ts_node_named_child_count(root), 0)
    }

    func testTreeSitterInlineGrammarLinksAndParsesMarkdown() throws {
        let parser = try XCTUnwrap(ts_parser_new())
        defer { ts_parser_delete(parser) }

        let language = try XCTUnwrap(tree_sitter_markdown_inline())
        XCTAssertTrue(ts_parser_set_language(parser, language))

        let source = "Text with **bold**, *italic*, `code`, and [link](https://example.com)."
        let bytes = Array(source.utf8)
        let tree = try XCTUnwrap(
            bytes.withUnsafeBufferPointer { buffer in
                buffer.baseAddress.flatMap { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: buffer.count) { cChars in
                        ts_parser_parse_string(parser, nil, cChars, UInt32(buffer.count))
                    }
                }
            }
        )
        defer { ts_tree_delete(tree) }

        let root = ts_tree_root_node(tree)
        let rootType = try XCTUnwrap(ts_node_type(root)).withMemoryRebound(to: CChar.self, capacity: 1) {
            String(cString: $0)
        }
        XCTAssertEqual(rootType, "inline")
        XCTAssertFalse(ts_node_has_error(root))
        XCTAssertGreaterThan(ts_node_named_child_count(root), 0)
    }

    func testLaunchConfigurationParsing() {
        XCTAssertEqual(
            LaunchConfiguration.parse(arguments: []),
            LaunchConfiguration(smokeExit: false, printLaunchMilliseconds: false)
        )
        XCTAssertEqual(
            LaunchConfiguration.parse(arguments: ["/Applications/Galley.app/Contents/MacOS/GalleyApp"]),
            LaunchConfiguration(smokeExit: false, printLaunchMilliseconds: false)
        )
        XCTAssertEqual(
            LaunchConfiguration.parse(arguments: ["GalleyApp", "--smoke-exit"]),
            LaunchConfiguration(smokeExit: true, printLaunchMilliseconds: false)
        )
        XCTAssertEqual(
            LaunchConfiguration.parse(arguments: ["GalleyApp", "--print-launch-ms"]),
            LaunchConfiguration(smokeExit: false, printLaunchMilliseconds: true)
        )
        XCTAssertEqual(
            LaunchConfiguration.parse(arguments: ["GalleyApp", "--print-launch-ms", "--smoke-exit", "--unknown"]),
            LaunchConfiguration(smokeExit: true, printLaunchMilliseconds: true)
        )
        XCTAssertEqual(
            LaunchConfiguration.parse(arguments: ["--smoke-exit", "--print-launch-ms"]),
            LaunchConfiguration(smokeExit: true, printLaunchMilliseconds: true)
        )
    }
}
